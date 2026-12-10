# SPDX-License-Identifier: Apache-2.0
# Offline test harness. Nothing here authenticates or contacts Microsoft 365.
# Shims make the Graph commands resolvable without importing Microsoft.Graph.Authentication; each throws unless a
# test mocks it, so a missing mock can never reach a real command.
function global:Invoke-MgGraphRequest { [CmdletBinding()] param($Method, $Uri, $Body, $ContentType, $OutputType) throw "Invoke-MgGraphRequest must be mocked by tests (unmocked: $Method $Uri; body $([bool]$Body), $ContentType, $OutputType)." }
function global:Get-MgContext { [CmdletBinding()] param() throw 'Get-MgContext must be mocked by tests.' }
function global:Connect-MgGraph { [CmdletBinding()] param($TenantId, $Scopes, [switch]$NoWelcome) throw "Connect-MgGraph must not be called by tests (tenant $TenantId, scopes $($Scopes -join ' '), NoWelcome $NoWelcome)." }

# Synthetic identifiers only.
$global:TkTenant = '11111111-1111-1111-1111-111111111111'
$global:TkOtherTenant = '99999999-9999-9999-9999-999999999999'
$global:TkGraphAppId = '00000003-0000-0000-c000-000000000000'
$global:TkRole = @{
    'Sites.Selected'                    = 'aaaaaaaa-0000-0000-0000-000000000001'
    'Files.SelectedOperations.Selected' = 'aaaaaaaa-0000-0000-0000-000000000002'
    'Sites.Read.All'                    = 'aaaaaaaa-0000-0000-0000-000000000003'
}
$global:TkScope = @{ 'User.Read' = 'bbbbbbbb-0000-0000-0000-000000000001'; 'Files.Read' = 'bbbbbbbb-0000-0000-0000-000000000002' }
$global:TkAllScopes = @('Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'DelegatedPermissionGrant.ReadWrite.All',
    'Directory.Read.All', 'Group.ReadWrite.All', 'Sites.Read.All', 'Sites.FullControl.All', 'Files.ReadWrite.All', 'User.Read.All', 'User.Read')
# Token-shaped decoy assembled at run time; it must never appear in any output.
$global:TkDecoy = 'ey' + 'JhbGciOi' + '.decoy-secret.' + 'c2lnbmF0dXJl'

function global:New-TkContext {
    param([string]$TenantId = $global:TkTenant, [string[]]$Scopes = $global:TkAllScopes)
    [pscustomobject]@{ TenantId = $TenantId; ClientId = 'cccccccc-0000-0000-0000-000000000001'; AuthType = 'Delegated'; Scopes = $Scopes; Account = 'operator@contoso.com'; AccessToken = $global:TkDecoy; Environment = 'Global' }
}

function global:New-TkGraphError {
    # Shaped like a Graph SDK failure: the HTTP status sits in ErrorDetails; the message holds sensitive text.
    param([int]$Status)
    $record = [Management.Automation.ErrorRecord]::new([Exception]::new("sensitive-service-text $global:TkDecoy"), 'SyntheticGraphError', 'InvalidOperation', $null)
    $record.ErrorDetails = [Management.Automation.ErrorDetails]::new("sensitive-detail`n`nStatus: $Status (Synthetic)")
    $record
}

function global:Reset-TkGraph {
    $global:TkGraph = @{ Routes = [Collections.Generic.List[object]]::new(); Calls = [Collections.Generic.List[object]]::new(); Counter = 0; Grants = @{} }
}

function global:Add-TkRoute {
    # Later routes win. -Once routes answer a single time. Response may be a scriptblock: param($Uri, $Body).
    param([string]$Method = 'GET', [Parameter(Mandatory)][string]$Pattern, $Response, [int]$Status, [switch]$Once)
    $global:TkGraph.Routes.Insert(0, @{ Method = $Method; Pattern = $Pattern; Response = $Response; Status = $Status; Once = [bool]$Once; Used = 0 })
}

function global:Invoke-TkFakeGraph {
    param($Method, $Uri, $Body)
    if (-not $Method) { $Method = 'GET' }
    $parsed = if ($Body) { $Body | ConvertFrom-Json -AsHashtable -Depth 50 } else { $null }
    $global:TkGraph.Calls.Add([pscustomobject]@{ Method = $Method; Uri = $Uri; Body = $parsed; RawBody = $Body })
    foreach ($route in $global:TkGraph.Routes) {
        if ($route.Method -ne $Method -or $Uri -notmatch $route.Pattern) { continue }
        if ($route.Once -and $route.Used) { continue }
        $route.Used++
        if ($route.Status) { throw (New-TkGraphError -Status $route.Status) }
        if ($route.Response -is [scriptblock]) { return & $route.Response $Uri $parsed }
        return $route.Response
    }
    throw "UNROUTED $Method $Uri"
}

function global:Get-TkWriteCall { @($global:TkGraph.Calls | Where-Object Method -ne 'GET') }

function global:Get-TkFilter {
    # Regex for a $filter expression as the module escapes it.
    param([Parameter(Mandatory)][string]$Expression)
    [regex]::Escape('$filter=' + [uri]::EscapeDataString($Expression))
}

function global:New-TkId { $global:TkGraph.Counter++; 'id-{0:D4}' -f $global:TkGraph.Counter }

function global:Add-TkBaselineRouteSet {
    # Organization, the Microsoft Graph resource service principal, and a default 404 for anything unknown under sites/users.
    param([string]$OrganizationId = $global:TkTenant)
    Add-TkRoute -Pattern '^v1\.0/organization' -Response @{ value = @(@{ id = $OrganizationId; displayName = 'Contoso'; verifiedDomains = @(@{ name = 'contoso.onmicrosoft.com'; isDefault = $true; isInitial = $true }) }) }
    Add-TkRoute -Pattern (Get-TkFilter "appId eq '$global:TkGraphAppId'") -Response @{ value = @(@{
                id = 'sp-graph'; appId = $global:TkGraphAppId; displayName = 'Microsoft Graph'
                appRoles = @($global:TkRole.Keys | ForEach-Object { @{ id = $global:TkRole[$_]; value = $_; allowedMemberTypes = @('Application'); isEnabled = $true } })
                oauth2PermissionScopes = @($global:TkScope.Keys | ForEach-Object { @{ id = $global:TkScope[$_]; value = $_; isEnabled = $true } })
            }) }
}

function global:Add-TkCreateRouteSet {
    # Successful responses for every create the greenfield example needs. IDs are deterministic per test.
    Add-TkRoute -Method POST -Pattern '^v1\.0/applications$' -Response { @{ id = 'app-object-1'; appId = 'dddddddd-0000-0000-0000-000000000001'; displayName = $args[1].displayName } }
    Add-TkRoute -Method POST -Pattern '^v1\.0/servicePrincipals$' -Response { @{ id = 'sp-client-1'; appId = $args[1].appId } }
    Add-TkRoute -Method POST -Pattern 'appRoleAssignedTo$' -Response { @{ id = (New-TkId) } }
    Add-TkRoute -Method POST -Pattern '^v1\.0/oauth2PermissionGrants$' -Response { @{ id = (New-TkId) } }
    Add-TkRoute -Method POST -Pattern '^v1\.0/groups$' -Response @{ id = 'group-1' }
    Add-TkRoute -Pattern '^v1\.0/groups/group-1/sites/root' -Response @{ id = 'site-1'; webUrl = 'https://contoso.sharepoint.com/sites/records' }
    Add-TkRoute -Pattern '^v1\.0/groups/group-1/sites/root' -Status 404 -Once
    Add-TkRoute -Method POST -Pattern '^v1\.0/sites/site-1/lists$' -Response @{ id = 'list-1' }
    Add-TkRoute -Pattern '^v1\.0/sites/site-1/lists/list-1/drive' -Response @{ id = 'drive-1' }
    Add-TkRoute -Method POST -Pattern '/columns$' -Response { @{ id = (New-TkId) } }
    Add-TkGrantStoreRouteSet
    Add-TkRoute -Method POST -Pattern '/children$' -Response { @{ id = (New-TkId) } }
}

function global:Add-TkGrantStoreRouteSet {
    # Grants behave like Graph's: a POST is readable at .../permissions/{id} (echoing the application in grantedToV2 and,
    # for site grants, grantedToIdentitiesV2), a PATCH changes its roles and a DELETE makes it 404.
    Add-TkRoute -Method POST -Pattern '/permissions$' -Response {
        param($u, $b)
        $id = New-TkId
        $app = if ($b.grantedToV2) { $b.grantedToV2.application } else { @($b.grantedToIdentities)[0].application }
        $global:TkGraph.Grants["$u/$id"] = @{ id = $id; roles = @($b.roles); grantedToV2 = @{ application = @{ id = $app.id } }; grantedToIdentitiesV2 = @(@{ application = @{ id = $app.id } }) }
        @{ id = $id; roles = @($b.roles) }
    }
    Add-TkRoute -Pattern '/permissions/[^/?]+$' -Response {
        param($u)
        if ($global:TkGraph.Grants.ContainsKey($u)) { return $global:TkGraph.Grants[$u] }
        throw (New-TkGraphError -Status 404)
    }
    Add-TkRoute -Method PATCH -Pattern '/permissions/[^/?]+$' -Response {
        param($u, $b)
        if (-not $global:TkGraph.Grants.ContainsKey($u)) { throw (New-TkGraphError -Status 404) }
        $global:TkGraph.Grants[$u].roles = @($b.roles)
        $global:TkGraph.Grants[$u]
    }
    Add-TkRoute -Method DELETE -Pattern '/permissions/[^/?]+$' -Response { param($u) $global:TkGraph.Grants.Remove($u); $null }
}

function global:Add-TkGreenfieldDiscoveryRouteSet {
    # Nothing in the greenfield example exists yet; the OneDrive is provisioned but empty.
    Add-TkRoute -Pattern (Get-TkFilter "tags/any(t:t eq 'm365prov:key:document-connector')") -Response @{ value = @() }
    Add-TkRoute -Pattern (Get-TkFilter "displayName eq 'Contoso Document Connector'") -Response @{ value = @() }
    Add-TkRoute -Pattern '^v1\.0/sites/contoso\.sharepoint\.com:/sites/records' -Status 404
    Add-TkRoute -Pattern (Get-TkFilter "mailNickname eq 'records'") -Response @{ value = @() }
    Add-TkRoute -Pattern '^v1\.0/users/records\.owner%40contoso\.onmicrosoft\.com\?' -Response @{ id = 'user-owner-1' }
    Add-TkRoute -Pattern '^v1\.0/users/analyst%40contoso\.onmicrosoft\.com/drive' -Response @{ id = 'od-drive-1'; driveType = 'business' }
    Add-TkRoute -Pattern '^v1\.0/drives/od-drive-1/root:/' -Status 404
}

function global:Add-TkBrownfieldRouteSet {
    <#
    The brownfield example's existing application (appId 2222...) and site (finance). Switches shape the state:
    -Converged: already tagged, consented, granted read, and the library exists, so the plan has no changes.
    -ExtraPermission: the application also holds Sites.Read.All, which the configuration does not declare.
    -GrantRole: the role the application currently holds on the site ('' for none).
    -Tagged / -Consented: only the identity half of the adoption has happened (the state a partial apply leaves).
    #>
    param([switch]$Converged, [switch]$ExtraPermission, [string]$GrantRole, [switch]$Tagged, [switch]$Consented)
    $appId = '22222222-2222-2222-2222-222222222222'
    $access = @(@{ id = $global:TkRole['Sites.Selected']; type = 'Role' })
    if ($ExtraPermission) { $access += @{ id = $global:TkRole['Sites.Read.All']; type = 'Role' } }
    $tags = if ($Converged -or $Tagged) { @('m365prov:key:existing-reporting-app') } else { @() }
    Add-TkRoute -Pattern ('^v1\.0/applications\?' + (Get-TkFilter "appId eq '$appId'")) -Response @{ value = @(@{
                id = 'app-object-2'; appId = $appId; displayName = 'Contoso Reporting'; signInAudience = 'AzureADMyOrg'; tags = $tags
                requiredResourceAccess = @(@{ resourceAppId = $global:TkGraphAppId; resourceAccess = $access })
                passwordCredentials = @(@{ keyId = 'key-1'; displayName = 'ops'; endDateTime = [DateTime]::UtcNow.AddDays(5).ToString('o'); secretText = $global:TkDecoy; hint = 'ey' })
                keyCredentials = @()
            }) }
    Add-TkRoute -Pattern ('^v1\.0/servicePrincipals\?' + (Get-TkFilter "appId eq '$appId'")) -Response @{ value = @(@{ id = 'sp-client-2'; appId = $appId; displayName = 'Contoso Reporting' }) }
    $assigned = if ($Converged -or $Consented) { @(@{ id = 'ara-1'; resourceId = 'sp-graph'; appRoleId = $global:TkRole['Sites.Selected'] }) } else { @() }
    Add-TkRoute -Pattern '^v1\.0/servicePrincipals/sp-client-2/appRoleAssignments' -Response @{ value = $assigned }
    Add-TkRoute -Pattern ('^v1\.0/oauth2PermissionGrants\?' + (Get-TkFilter "clientId eq 'sp-client-2'")) -Response @{ value = @() }

    Add-TkRoute -Pattern '^v1\.0/sites/contoso\.sharepoint\.com:/sites/finance' -Response @{ id = 'site-fin'; webUrl = 'https://contoso.sharepoint.com/sites/finance'; displayName = 'Finance' }
    if (-not $PSBoundParameters.ContainsKey('GrantRole')) { $GrantRole = if ($Converged) { 'read' } else { '' } }
    $permissions = if ($GrantRole) { @(@{ id = 'perm-1'; roles = @($GrantRole); grantedToIdentitiesV2 = @(@{ application = @{ id = $appId; displayName = 'Contoso Reporting' } }) }) } else { @() }
    Add-TkRoute -Pattern '^v1\.0/sites/site-fin/permissions$' -Response @{ value = $permissions }
    $lists = if ($Converged) { @(@{ id = 'list-qr'; displayName = 'Quarterly Reports'; name = 'Quarterly Reports'; list = @{ template = 'documentLibrary' } }) } else { @() }
    Add-TkRoute -Pattern '^v1\.0/sites/site-fin/lists\?' -Response @{ value = $lists }
    Add-TkRoute -Pattern '^v1\.0/sites/site-fin/lists/list-qr/drive' -Response @{ id = 'drive-qr' }
    Add-TkRoute -Pattern '^v1\.0/sites/site-fin/lists/list-qr/columns' -Response @{ value = @() }
    Add-TkRoute -Pattern '^v1\.0/sites/site-fin/lists/list-qr/permissions$' -Response @{ value = @() }
}

function global:Get-TkExamplePath { param([string]$Name) Join-Path $PSScriptRoot "../examples/$Name" }

function global:New-TkConfigFile {
    # Writes a configuration to a uniquely named temp file and returns its path.
    param([Parameter(Mandatory)]$Configuration)
    $path = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-tests-{0}.json" -f [guid]::NewGuid().ToString('N'))
    Set-Content -LiteralPath $path -Value ($Configuration | ConvertTo-Json -Depth 50) -Encoding utf8
    $path
}
