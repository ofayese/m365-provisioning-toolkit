# SPDX-License-Identifier: Apache-2.0
# B1 capabilities: grant request bodies per target, the request audit, requested-versus-granted permissions,
# library folder discovery, the read-only validation runner and the portable package. Offline only.
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:root = (Resolve-Path "$PSScriptRoot/../..").Path
    $script:appId = '22222222-2222-2222-2222-222222222222'

    function script:Add-TkGraphByObjectIdRoute {
        # The Microsoft Graph resource service principal read by object ID (for app role assignments and grants).
        Add-TkRoute -Pattern '^v1\.0/servicePrincipals/sp-graph\?' -Response @{
            id = 'sp-graph'; appId = $global:TkGraphAppId; displayName = 'Microsoft Graph'
            appRoles = @($global:TkRole.Keys | ForEach-Object { @{ id = $global:TkRole[$_]; value = $_; allowedMemberTypes = @('Application'); isEnabled = $true } })
            oauth2PermissionScopes = @($global:TkScope.Keys | ForEach-Object { @{ id = $global:TkScope[$_]; value = $_; isEnabled = $true } })
        }
    }
}

Describe 'Selected grant request bodies follow the documented shape for each target' {
    It '<target> uses <property>' -ForEach @(
        @{ target = 'site'; uri = 'v1.0/sites/site-1/permissions'; property = 'grantedToIdentities' }
        @{ target = 'unresolved site'; uri = 'v1.0/sites/{{site|records|id}}/permissions'; property = 'grantedToIdentities' }
        @{ target = 'list'; uri = 'v1.0/sites/site-1/lists/list-1/permissions'; property = 'grantedToV2' }
        @{ target = 'unresolved list'; uri = 'v1.0/sites/{{site|records|id}}/lists/{{list|records/Contracts|id}}/permissions'; property = 'grantedToV2' }
        @{ target = 'driveItem'; uri = 'v1.0/drives/drive-1/items/item-1/permissions'; property = 'grantedToV2' }
        @{ target = 'unresolved driveItem'; uri = 'v1.0/drives/{{drive|onedrive:analyst|id}}/items/{{item|onedrive:analyst/Connector/Shared|id}}/permissions'; property = 'grantedToV2' }
    ) {
        $body = InModuleScope M365.Provisioning -Parameters @{ Uri = $uri } { param($Uri) New-M365TkGrantBody -PermissionsUri $Uri -Roles @('read') -AppId 'app-x' -DisplayName 'X' }
        $body.Keys | Should -Contain $property
        $body.roles | Should -Be @('read')
        if ($property -eq 'grantedToV2') { $body.grantedToV2.application.id | Should -Be 'app-x' }
        else { $body.grantedToIdentities[0].application.id | Should -Be 'app-x' }
    }

    It 'refuses a target it has no documented body for' {
        { InModuleScope M365.Provisioning { New-M365TkGrantBody -PermissionsUri 'v1.0/groups/g-1/permissions' -Roles @('read') -AppId 'a' } } | Should -Throw '*UnsupportedGrantTarget*'
    }
}

Describe 'Request audit' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        $null = Get-M365ProvisioningRequestAudit -Reset
    }

    It 'records read requests by method and path, without the query string' {
        $null = Get-M365TenantDiscovery
        $audit = Get-M365ProvisioningRequestAudit
        $audit.total | Should -Be 1
        $audit.byMethod.GET | Should -Be 1
        $audit.writesSent | Should -Be 0
        $audit.requests[0].path | Should -Be 'v1.0/organization'
    }

    It 'counts writes the gate refused, and the writes an authorized apply sent' {
        { InModuleScope M365.Provisioning { Invoke-M365TkGraphRequest -Method POST -Uri 'v1.0/applications' -Body @{} } } | Should -Throw '*MutationNotAuthorized*'
        (Get-M365ProvisioningRequestAudit).writesRefused | Should -Be 1
        (Get-M365ProvisioningRequestAudit).writesSent | Should -Be 0

        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        $config = Get-TkExamplePath 'greenfield.example.json'
        $plan = New-M365ProvisioningPlan -Path $config
        $null = Invoke-M365ProvisioningPlan -Path $config -ExpectedPlanDigest $plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -Confirm:$false
        $audit = Get-M365ProvisioningRequestAudit -Reset
        $audit.writesSent | Should -Be @(Get-TkWriteCall).Count
        $audit.writesSent | Should -BeGreaterThan 0
        (Get-M365ProvisioningRequestAudit).total | Should -Be 0 -Because '-Reset clears the audit'
    }
}

Describe 'Requested versus granted permissions' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGraphByObjectIdRoute
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }
    AfterEach { Get-TkWriteCall | Should -BeNullOrEmpty }

    It 'reports a requested application permission without admin consent as RequestedNotGranted' {
        Add-TkBrownfieldRouteSet
        $result = Compare-M365ApplicationPermission -AppId $script:appId
        $row = @($result.rows | Where-Object permission -eq 'Sites.Selected')
        $row.Count | Should -Be 1
        $row[0].status | Should -Be 'RequestedNotGranted'
        $row[0].type | Should -Be 'Application'
        $result.summary.requestedNotGranted | Should -Be 1
    }

    It 'classifies granted, missing and left-over permissions, and counts per-user grants without user IDs' {
        Add-TkBrownfieldRouteSet -Converged -ExtraPermission
        # Left over: an assignment of Files.SelectedOperations.Selected and tenant-wide User.Read, neither requested.
        Add-TkRoute -Pattern '^v1\.0/servicePrincipals/sp-client-2/appRoleAssignments' -Response @{ value = @(
                @{ id = 'ara-1'; resourceId = 'sp-graph'; appRoleId = $global:TkRole['Sites.Selected'] }
                @{ id = 'ara-2'; resourceId = 'sp-graph'; appRoleId = $global:TkRole['Files.SelectedOperations.Selected'] }) }
        Add-TkRoute -Pattern ('^v1\.0/oauth2PermissionGrants\?' + (Get-TkFilter "clientId eq 'sp-client-2'")) -Response @{ value = @(
                @{ id = 'g-1'; resourceId = 'sp-graph'; consentType = 'AllPrincipals'; scope = 'User.Read' }
                @{ id = 'g-2'; resourceId = 'sp-graph'; consentType = 'Principal'; principalId = 'user-object-secret-id'; scope = 'Files.Read' }) }

        $result = Compare-M365ApplicationPermission -AppId $script:appId
        $status = @{}
        foreach ($r in $result.rows) { $status[$r.permission] = $r.status }
        $status['Sites.Selected'] | Should -Be 'Granted'
        $status['Sites.Read.All'] | Should -Be 'RequestedNotGranted'
        $status['Files.SelectedOperations.Selected'] | Should -Be 'GrantedNotRequested'
        $status['User.Read'] | Should -Be 'GrantedNotRequested'
        $perUser = @($result.rows | Where-Object permission -eq 'Files.Read')
        $perUser[0].perUserGrants | Should -Be 1
        $perUser[0].granted | Should -BeFalse
        $result.summary.unresolved | Should -Be 0
        ($result | ConvertTo-Json -Depth 10) | Should -Not -Match 'user-object-secret-id'
    }

    It 'returns $null for an application that does not exist' {
        Add-TkRoute -Pattern '^v1\.0/applications\?' -Response @{ value = @() }
        Compare-M365ApplicationPermission -AppId '33333333-3333-3333-3333-333333333333' | Should -BeNullOrEmpty
    }
}

Describe 'Approved library folder discovery' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkBrownfieldRouteSet -Converged
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }
    AfterEach { Get-TkWriteCall | Should -BeNullOrEmpty }

    It 'reports an existing folder with its grants, a missing folder and a missing library' {
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/' -Status 404
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/2026\?' -Response @{ id = 'item-2026'; name = '2026'; folder = @{ childCount = 0 } }
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/items/item-2026/permissions$' -Response @{ value = @(@{ id = 'p-9'; roles = @('read'); grantedToV2 = @{ application = @{ id = $script:appId; displayName = 'Contoso Reporting' } } }) }
        $state = Get-M365SiteState -Url 'https://contoso.sharepoint.com/sites/finance' -FolderPath 'Quarterly Reports/2026', 'Quarterly Reports/Missing', 'No Such Library/x'
        $state.folders.Count | Should -Be 3
        $state.folders[0].exists | Should -BeTrue
        $state.folders[0].itemId | Should -Be 'item-2026'
        $state.folders[0].applicationGrants[0].appId | Should -Be $script:appId
        $state.folders[0].applicationGrants[0].roles | Should -Be @('read')
        $state.folders[1].exists | Should -BeFalse
        $state.folders[1].libraryExists | Should -BeTrue
        $state.folders[2].libraryExists | Should -BeFalse
    }

    It 'summarizes the visible permissions without identities or URLs, and marks the view as caller-dependent' {
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/2026\?' -Response @{ id = 'item-2026'; name = '2026'; folder = @{ childCount = 0 } }
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/items/item-2026/permissions$' -Response @{ value = @(
                @{ id = 'p-app'; roles = @('read'); grantedToV2 = @{ application = @{ id = $script:appId; displayName = 'Contoso Reporting' } } }
                @{ id = 'p-anon'; roles = @('read'); link = @{ scope = 'anonymous'; type = 'view'; webUrl = 'https://contoso-my.sharepoint.com/:f:/secret-share' }; shareId = 'secret-share-id' }
                @{ id = 'p-org'; roles = @('write'); link = @{ scope = 'organization'; type = 'edit' } }
                @{ id = 'p-user'; roles = @('write'); grantedToV2 = @{ user = @{ id = 'user-guid-x'; email = 'person@contoso.com'; displayName = 'Person X' } } }
                @{ id = 'p-owners'; roles = @('owner'); grantedToV2 = @{ siteGroup = @{ id = '3'; displayName = 'Finance Owners' } }; inheritedFrom = @{ id = 'parent-item' } }
            ) }
        $state = Get-M365SiteState -Url 'https://contoso.sharepoint.com/sites/finance' -FolderPath 'Quarterly Reports/2026'
        $summary = $state.folders[0].permissionSummary
        $summary.visibleTotal | Should -Be 5
        $summary.byKind.application | Should -Be 1
        $summary.byKind.link | Should -Be 2
        $summary.byKind.user | Should -Be 1
        $summary.byKind.siteGroup | Should -Be 1
        $summary.linksByScope.anonymous | Should -Be 1
        $summary.linksByScope.organization | Should -Be 1
        $summary.inherited | Should -Be 1
        $summary.visibility | Should -Be 'CallerDependent'
        $summary.note | Should -Match 'not an effective-access inventory'
        $json = $summary | ConvertTo-Json -Depth 10
        foreach ($secret in 'secret-share', 'person@contoso.com', 'Person X', 'user-guid-x', 'Finance Owners', 'p-anon', 'parent-item') { $json | Should -Not -Match ([regex]::Escape($secret)) }
    }

    It 'reports unreadable permissions as not checked, with no summary' {
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/2026\?' -Response @{ id = 'item-2026'; name = '2026'; folder = @{ childCount = 0 } }
        Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/items/item-2026/permissions$' -Status 403
        $state = Get-M365SiteState -Url 'https://contoso.sharepoint.com/sites/finance' -FolderPath 'Quarterly Reports/2026'
        $state.folders[0].permissionSummary | Should -BeNullOrEmpty
        $state.folders[0].notChecked | Should -Match 'Authorization'
    }

    It 'never presents a OneDrive 404 as proof that the OneDrive does not exist' {
        Add-TkRoute -Pattern '^v1\.0/users/other%40contoso\.onmicrosoft\.com/drive' -Status 404
        $state = Get-M365OneDriveFolderState -UserPrincipalName 'other@contoso.onmicrosoft.com' -FolderPath 'Connector'
        $state.provisioned | Should -BeFalse
        $state.note | Should -Match 'cannot see it'
    }

    It 'throws on a OneDrive the session is refused, rather than reporting it absent' {
        Add-TkRoute -Pattern '^v1\.0/users/other%40contoso\.onmicrosoft\.com/drive' -Status 403
        { Get-M365OneDriveFolderState -UserPrincipalName 'other@contoso.onmicrosoft.com' } | Should -Throw '*Authorization*'
    }
}

Describe 'Invoke-M365ReadOnlyValidation.ps1' {
    BeforeAll {
        $script:runner = Join-Path $script:root 'scripts/Invoke-M365ReadOnlyValidation.ps1'
        # Child process: the fake transport is a global function, which takes precedence over the Graph SDK
        # cmdlet, so no run can authenticate or reach Microsoft 365.
        $script:wrapper = Join-Path $TestDrive 'Invoke-Runner.ps1'
        Set-Content -LiteralPath $script:wrapper -Encoding utf8 -Value @'
param([string]$Scenario, [string]$ScopePath, [string]$OutputDirectory, [string]$GrantedScope, [string]$SignedIn)
. $env:TK_HARNESS
Reset-TkGraph
Add-TkBaselineRouteSet
Add-TkBrownfieldRouteSet -Converged
Add-TkRoute -Pattern '^v1\.0/servicePrincipals/sp-graph\?' -Response @{ id = 'sp-graph'; appId = $global:TkGraphAppId; displayName = 'Microsoft Graph'; appRoles = @(@{ id = $global:TkRole['Sites.Selected']; value = 'Sites.Selected'; allowedMemberTypes = @('Application') }); oauth2PermissionScopes = @() }
Add-TkRoute -Pattern '^v1\.0/users/analyst%40contoso\.onmicrosoft\.com/drive' -Response @{ id = 'od-1'; driveType = 'business' }
Add-TkRoute -Pattern '^v1\.0/drives/(od-1|drive-qr)/root:/' -Status 404
if ($Scenario -eq 'SiteForbidden') { Add-TkRoute -Pattern '^v1\.0/sites/site-fin/lists\?' -Status 403 }
if ($Scenario -eq 'LibraryDrive') {
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr\?' -Response @{ id = 'drive-qr'; name = 'Quarterly Reports'; driveType = 'documentLibrary' }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/01%20-%20Finance\?' -Response @{ id = 'item-fin'; name = '01 - Finance'; folder = @{ childCount = 3 } }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/items/item-fin/permissions$' -Response @{ value = @() }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-unknown\?' -Status 404
}
if ($Scenario -eq 'LiveShape') {
    # Sanitized from the first live B1 run: a document library named 'Documents' read by drive ID, its sharepointIds,
    # and a folder whose caller-visible permissions include a sharing link, a user and an inherited site group.
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr\?' -Response @{ id = 'drive-qr'; name = 'Documents'; driveType = 'documentLibrary'; sharepointIds = @{ siteId = 'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa'; webId = 'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'; siteUrl = 'https://contoso.sharepoint.com/sites/finance' } }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-other\?' -Response @{ id = 'drive-other'; name = 'Documents'; driveType = 'documentLibrary'; sharepointIds = @{ siteId = 'cccccccc-3333-4333-8333-cccccccccccc'; webId = 'dddddddd-4444-4444-8444-dddddddddddd'; siteUrl = 'https://contoso.sharepoint.com/sites/other' } }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/root:/01%20-%20Finance\?' -Response @{ id = 'item-fin'; name = '01 - Finance'; folder = @{ childCount = 3 } }
    Add-TkRoute -Pattern '^v1\.0/drives/drive-qr/items/item-fin/permissions$' -Response @{ value = @(
            @{ id = 'p-link'; roles = @('read'); link = @{ scope = 'organization'; type = 'view'; webUrl = 'https://contoso.sharepoint.com/:f:/secret-link' }; shareId = 'secret-share-id' }
            @{ id = 'p-user'; roles = @('write'); grantedToV2 = @{ user = @{ id = 'user-guid-x'; email = 'person@contoso.com'; displayName = 'Person X' } } }
            @{ id = 'p-owners'; roles = @('owner'); grantedToV2 = @{ siteGroup = @{ id = '3'; displayName = 'Finance Owners' } }; inheritedFrom = @{ id = 'parent' } }) }
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/root:/Connector\?' -Response @{ id = 'item-c'; name = 'Connector'; folder = @{ childCount = 1 } }
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/items/item-c/permissions$' -Response @{ value = @() }
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/root:/Connector/Shared\?' -Response @{ id = 'item-cs'; name = 'Shared'; folder = @{ childCount = 0 } }
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/items/item-cs/permissions$' -Response @{ value = @() }
}
if ($Scenario -eq 'OneDriveFolder') {
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/root:/Connector/Shared\?' -Response @{ id = 'item-cs'; name = 'Shared'; folder = @{ childCount = 0 } }
    Add-TkRoute -Pattern '^v1\.0/drives/od-1/items/item-cs/permissions$' -Response @{ value = @() }
}
function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $ErrorAction) Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
function global:Get-MgContext { New-TkContext }
function global:Connect-MgGraph { throw 'Connect-MgGraph is not allowed in tests.' }
$extra = @{}
if ($PSBoundParameters.ContainsKey('GrantedScope')) { $extra.GrantedScope = @($GrantedScope -split ',' | Where-Object { $_ }) }
if ($SignedIn) { $extra.SignedInUserPrincipalName = $SignedIn }
& $env:TK_RUNNER -ScopePath $ScopePath -OutputDirectory $OutputDirectory -Quiet @extra
$code = $LASTEXITCODE
Set-Content -LiteralPath (Join-Path $OutputDirectory 'fake-calls.json') -Value (ConvertTo-Json -InputObject @($global:TkGraph.Calls | ForEach-Object { @{ method = $_.Method; uri = $_.Uri } }) -Depth 5)
exit $code
'@
        function script:Invoke-Runner {
            param([hashtable]$Scope, [string]$Scenario = 'Default', [string[]]$GrantedScope, [string]$SignedIn)
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $dir
            $scopePath = Join-Path $dir 'scope.json'
            Set-Content -LiteralPath $scopePath -Value ($Scope | ConvertTo-Json -Depth 10) -Encoding utf8
            $out = Join-Path $dir 'out'
            $env:TK_HARNESS = (Resolve-Path "$PSScriptRoot/../TestHarness.ps1").Path
            $env:TK_RUNNER = $script:runner
            $extra = @()
            if ($PSBoundParameters.ContainsKey('GrantedScope')) { $extra += '-GrantedScope', ($GrantedScope -join ',') }
            if ($SignedIn) { $extra += '-SignedIn', $SignedIn }
            $null = & pwsh -NoProfile -NonInteractive -File $script:wrapper -Scenario $Scenario -ScopePath $scopePath -OutputDirectory $out @extra 2>&1
            $code = $LASTEXITCODE
            $record = if (Test-Path (Join-Path $out 'validation.json')) { Get-Content (Join-Path $out 'validation.json') -Raw | ConvertFrom-Json } else { $null }
            $calls = if (Test-Path (Join-Path $out 'fake-calls.json')) { @(Get-Content (Join-Path $out 'fake-calls.json') -Raw | ConvertFrom-Json) } else { @() }
            [pscustomobject]@{ ExitCode = $code; Record = $record; Calls = $calls; Out = $out }
        }
        function script:New-Scope {
            param([string]$TenantId = $global:TkTenant)
            $scope = Get-Content -LiteralPath (Get-TkExamplePath 'validation-scope.example.json') -Raw | ConvertFrom-Json -AsHashtable
            $scope.tenantId = $TenantId
            $scope.sites[0].folders = @('Quarterly Reports/2026')
            $scope
        }
    }

    It 'reads only the approved scope, exports, plans, writes evidence and proves no write was sent' {
        $r = Invoke-Runner -Scope (New-Scope)
        $r.ExitCode | Should -Be 0
        $r.Record.status | Should -Be 'Succeeded'
        $r.Record.requestAudit.writesSent | Should -Be 0
        $r.Record.requestAudit.writesRefused | Should -Be 0
        @($r.Calls | Where-Object method -ne 'GET') | Should -BeNullOrEmpty
        @($r.Record.steps.step) | Should -Contain 'PermissionComparison'
        @($r.Record.steps.step) | Should -Contain 'ChangePlan'
        ($r.Record.steps | Where-Object step -eq 'ChangePlan').result.status | Should -Be 'NoChanges'
        ($r.Record.steps | Where-Object step -eq 'OneDriveState').result.provisioned | Should -BeTrue
        foreach ($file in 'validation.json', 'export.json', 'plan.json', 'requests.json') { Join-Path $r.Out $file | Should -Exist }
        $r.Record.requestAudit.total | Should -Be @($r.Calls).Count -Because 'the audit accounts for every request the transport sent'
        (Get-ChildItem $r.Out -File | Get-Content -Raw) -join "`n" | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $allowed = 'PASS', 'FAIL', 'BLOCKED', 'NOT CHECKED', 'UNSUPPORTED', 'INCONCLUSIVE'
        @($r.Record.dispositions | Where-Object { $_.disposition -notin $allowed }) | Should -BeNullOrEmpty
        $r.Record.dispositionCounts.FAIL | Should -Be 0
        ($r.Record.dispositions | Where-Object item -eq 'NoRemoteMutation').disposition | Should -Be 'PASS'
        @($r.Record.dispositions | Where-Object disposition -eq 'UNSUPPORTED' | ForEach-Object { $_.item }) | Should -Contain 'SynchronizationValidation'
        @($r.Record.dispositions | Where-Object { $_.item -eq 'PermissionListing' -and $_.disposition -eq 'PASS' -and $_.complete -ne $false }) | Should -BeNullOrEmpty
    }

    It 'marks categories without approved identifiers as BLOCKED instead of skipping them silently' {
        $scope = New-Scope
        $scope.sites = @()
        $scope.applications = @()
        $r = Invoke-Runner -Scope $scope
        $r.ExitCode | Should -Be 0
        ($r.Record.dispositions | Where-Object item -eq 'SiteState').disposition | Should -Be 'BLOCKED'
        ($r.Record.dispositions | Where-Object item -eq 'ApplicationState').disposition | Should -Be 'BLOCKED'
        ($r.Record.dispositions | Where-Object item -eq 'ChangePlan').disposition | Should -Be 'BLOCKED'
        @($r.Calls | Where-Object method -ne 'GET') | Should -BeNullOrEmpty
    }

    It 'stops after the binding check when the session belongs to another tenant' {
        $r = Invoke-Runner -Scope (New-Scope -TenantId $global:TkOtherTenant)
        $r.ExitCode | Should -Be 3
        $r.Record.status | Should -Be 'PreconditionFailed'
        @($r.Record.steps) | Should -BeNullOrEmpty
        @($r.Calls | Where-Object { $_.uri -notmatch '^v1\.0/organization' }) | Should -BeNullOrEmpty -Because 'nothing but the organization is read before binding passes'
        ($r.Record.dispositions | Where-Object item -eq 'ApprovedScope').disposition | Should -Be 'BLOCKED'
    }

    It 'rejects a scope without an owner approval record (exit 2) and contacts nothing' {
        $scope = New-Scope
        $scope.Remove('approval')
        $r = Invoke-Runner -Scope $scope
        $r.ExitCode | Should -Be 2
        @($r.Calls) | Should -BeNullOrEmpty
    }

    It 'requires an approval reference for a read-only run in an operational tenant (exit 2) and contacts nothing' {
        $scope = New-Scope
        $scope.approval.environment = 'OperationalReadOnly'
        $scope.approval.Remove('reference')
        $r = Invoke-Runner -Scope $scope
        $r.ExitCode | Should -Be 2
        @($r.Calls) | Should -BeNullOrEmpty
        $scope.approval.reference = 'Owner directive: restricted read-only validation, Option B'
        (Invoke-Runner -Scope $scope).ExitCode | Should -Be 0
    }

    It 'records a failed read, continues with the others, and exits 7 with no write sent' {
        $r = Invoke-Runner -Scope (New-Scope) -Scenario SiteForbidden
        $r.ExitCode | Should -Be 7
        $site = $r.Record.steps | Where-Object step -eq 'SiteState'
        $site.status | Should -Be 'Failed'
        $site.classification | Should -Be 'Authorization'
        ($r.Record.steps | Where-Object step -eq 'PermissionComparison').status | Should -Be 'Succeeded'
        $r.Record.requestAudit.writesSent | Should -Be 0
        ($r.Record.dispositions | Where-Object item -eq 'SiteState').disposition | Should -Be 'BLOCKED' -Because 'a refused read is never reported as absent or empty'
    }

    It 'sends no request for a step whose permission is not in the token, and records it BLOCKED (0.5.0)' {
        $r = Invoke-Runner -Scope (New-Scope) -GrantedScope 'User.Read', 'Files.Read.All'
        $r.ExitCode | Should -Be 7
        $r.Record.status | Should -Be 'PartiallyCompleted'
        $r.Record.validationComplete | Should -BeFalse
        @($r.Record.grantedScopes.scopes) | Should -Be @('Files.Read.All', 'User.Read')
        foreach ($name in 'ApplicationState', 'PermissionComparison', 'SiteState', 'ConfigurationExport') {
            $step = @($r.Record.steps | Where-Object step -eq $name)[0]
            $step.status | Should -Be 'Blocked'
            $step.classification | Should -Be 'ScopeNotInToken'
            ($r.Record.dispositions | Where-Object { $_.item -eq $name -and $_.disposition -eq 'BLOCKED' }) | Should -Not -BeNullOrEmpty
        }
        ($r.Record.dispositions | Where-Object item -eq 'ChangePlan').disposition | Should -Be 'BLOCKED'
        @($r.Calls | Where-Object { $_.uri -match '^v1\.0/(applications|servicePrincipals|oauth2PermissionGrants|sites)' }) | Should -BeNullOrEmpty -Because 'a step the token cannot support is never attempted'
        @($r.Record.steps | Where-Object step -eq 'OneDriveState' | ForEach-Object { $_.status } | Sort-Object -Unique) | Should -Be @('Succeeded')
        ($r.Record.dispositions | Where-Object item -eq 'NoRemoteMutation').disposition | Should -Be 'PASS'
    }

    It 'does not read a OneDrive with User.Read alone, and accepts Files.Read only for the signed-in account (0.5.0)' {
        $scope = New-Scope
        $scope.applications = @(); $scope.sites = @()
        $scope.oneDrive[0].folders = @()
        $r = Invoke-Runner -Scope $scope -GrantedScope 'User.Read'
        ($r.Record.steps | Where-Object step -eq 'OneDriveState').status | Should -Be 'Blocked'
        @($r.Calls | Where-Object uri -match '/drive') | Should -BeNullOrEmpty
        $r = Invoke-Runner -Scope $scope -GrantedScope 'User.Read', 'Files.Read' -SignedIn 'someone.else@contoso.onmicrosoft.com'
        ($r.Record.steps | Where-Object step -eq 'OneDriveState').status | Should -Be 'Blocked'
        (@($r.Record.capability | Where-Object operation -eq 'OneDriveState')[0]).satisfied | Should -BeFalse
        $r = Invoke-Runner -Scope $scope -GrantedScope 'User.Read', 'Files.Read' -SignedIn 'Analyst@contoso.onmicrosoft.com'
        ($r.Record.steps | Where-Object step -eq 'OneDriveState').status | Should -Be 'Succeeded'
        # (0.6.0) The record's capability applies the same own-OneDrive rule as preflight (config/b1-run.ps1) and the step.
        $preflight = @(Get-M365ReadCapability -GrantedScope 'User.Read', 'Files.Read' -OwnOneDrive | Where-Object operation -eq 'OneDriveState')[0]
        (@($r.Record.capability | Where-Object operation -eq 'OneDriveState')[0]).satisfied | Should -Be $preflight.satisfied
        $preflight.satisfied | Should -BeTrue
    }

    It 'compares read resources with the approved identities: match PASS, mismatch FAIL, invisible INCONCLUSIVE (0.5.0)' {
        $scope = New-Scope
        $scope.oneDrive[0].folders = @('Connector/Shared')
        $scope.expectedIdentities = @{
            applications = @{ $script:appId = @{ objectId = 'app-object-2' } }
            sites        = @{ 'https://contoso.sharepoint.com/sites/finance' = @{ siteId = 'site-fin'; driveIds = @('drive-qr', 'drive-not-visible') } }
            oneDrive     = @{ 'analyst@contoso.onmicrosoft.com' = @{ driveId = 'od-1'; folderItemIds = @{ 'Connector/Shared' = 'item-cs' } } }
        }
        $r = Invoke-Runner -Scope $scope -Scenario OneDriveFolder
        $identity = @($r.Record.dispositions | Where-Object item -eq 'ResourceIdentity')
        $identity.Count | Should -Be 6
        @($identity | Where-Object disposition -eq 'PASS').Count | Should -Be 5
        ($identity | Where-Object target -match 'drive-no').disposition | Should -Be 'INCONCLUSIVE'
        ($identity | Where-Object { $_.target -match 'approved library' -and $_.disposition -eq 'PASS' }).reason | Should -Match "Quarterly Reports"

        $scope.expectedIdentities.applications[$script:appId].objectId = 'another-object'
        $scope.expectedIdentities.oneDrive['analyst@contoso.onmicrosoft.com'].driveId = 'od-other'
        $r = Invoke-Runner -Scope $scope -Scenario OneDriveFolder
        $identity = @($r.Record.dispositions | Where-Object item -eq 'ResourceIdentity')
        ($identity | Where-Object target -match 'registration object').disposition | Should -Be 'FAIL'
        ($identity | Where-Object target -match 'OneDrive drive ID').disposition | Should -Be 'FAIL'
        $r.Record.validationComplete | Should -BeFalse
        @($r.Calls | Where-Object method -ne 'GET') | Should -BeNullOrEmpty
    }

    It 'resolves the library name from the approved drive ID and reads only the allowlisted folders (0.5.0)' {
        $scope = New-Scope
        $scope.sites[0].folders = @()
        $scope.sites[0].libraries = @(
            @{ driveId = 'drive-qr'; folders = @('01 - Finance', '02 - Missing') }
            @{ driveId = 'drive-unknown'; folders = @('01 - Finance') })
        $scope.expectedIdentities = @{ applications = @{ $script:appId = @{ objectId = 'app-object-2'; responsibilities = @('API', 'SharePoint Sync') } } }
        $r = Invoke-Runner -Scope $scope -Scenario LibraryDrive
        @($r.Calls | Where-Object method -ne 'GET') | Should -BeNullOrEmpty
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryDrive' -and $_.disposition -eq 'PASS' }).reason | Should -Match "'Quarterly Reports'"
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryDrive' -and $_.target -match 'drive-unknown' }).disposition | Should -Be 'INCONCLUSIVE'
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryFolder' -and $_.target -match 'Quarterly Reports/01 - Finance$' }).disposition | Should -Be 'PASS'
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryFolder' -and $_.target -match '02 - Missing$' }).disposition | Should -Be 'INCONCLUSIVE'
        @($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryFolder' -and $_.disposition -eq 'BLOCKED' }) | Should -BeNullOrEmpty -Because 'the site has approved folder paths through its library'
        ($r.Record.dispositions | Where-Object item -eq 'ResourceIdentity').target | Should -Match '\(API \+ SharePoint Sync\)'
        @($r.Calls | Where-Object { $_.uri -match '^v1\.0/drives/drive-qr/root:/' -and $_.uri -notmatch '0[12]%20-%20' }) | Should -BeNullOrEmpty -Because 'only allowlisted folder paths are read'
        @($r.Calls | Where-Object { $_.uri -match '/children' }) | Should -BeNullOrEmpty -Because 'folder contents are never listed'
    }

    Context '(0.6.0) live-shaped token: one capability map, partial export, drive-derived site identity' {
        BeforeAll {
            # Scope names from the first live B1 token (names only, no identifiers): broad administrative scopes,
            # Files.ReadWrite.All, no Sites.* permission.
            $script:liveToken = @('AgentIdentityBlueprint.AddRemoveCreds.All', 'AgentIdentityBlueprint.Create', 'AgentIdentityBlueprint.UpdateAuthProperties.All',
                'AgentIdentityBlueprintPrincipal.Create', 'Application.Read.All', 'Application.ReadWrite.All', 'Device.Read.All', 'DeviceManagementApps.Read.All',
                'DeviceManagementConfiguration.Read.All', 'DeviceManagementManagedDevices.Read.All', 'DeviceManagementServiceConfig.Read.All', 'Directory.Read.All',
                'email', 'Files.ReadWrite.All', 'Group.Read.All', 'Group.ReadWrite.All', 'GroupMember.Read.All', 'openid', 'Organization.Read.All', 'Policy.Read.All',
                'profile', 'User.Read', 'User.Read.All')
            $scope = New-Scope
            $scope.sites[0].folders = @()
            $scope.sites[0].libraries = @(@{ driveId = 'drive-qr'; expectedName = 'Documents'; folders = @('01 - Finance') })
            $scope.oneDrive[0].folders = @('Connector', 'Connector/Shared')
            $scope.expectedIdentities = @{
                applications = @{ $script:appId = @{ objectId = 'app-object-2' } }
                sites        = @{ 'https://contoso.sharepoint.com/sites/finance' = @{ siteId = 'contoso.sharepoint.com,aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa,bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'; driveIds = @('drive-qr') } }
                oneDrive     = @{ 'analyst@contoso.onmicrosoft.com' = @{ driveId = 'od-1'; folderItemIds = @{ 'Connector' = 'item-c'; 'Connector/Shared' = 'item-cs' } } }
            }
            $script:liveScope = $scope
            $script:live = Invoke-Runner -Scope $scope -Scenario LiveShape -GrantedScope $script:liveToken -SignedIn 'operator@contoso.com'
        }

        It 'agrees with the preflight capability report for every gated step' {
            $preflight = @(Get-M365ReadCapability -GrantedScope $script:liveToken)
            foreach ($row in $preflight) {
                $recorded = @($script:live.Record.capability | Where-Object operation -eq $row.operation)[0]
                $recorded.satisfied | Should -Be $row.satisfied -Because "the record and preflight use one map ($($row.operation))"
            }
            ($preflight | Where-Object operation -eq 'LibraryDrive').satisfied | Should -BeTrue -Because 'Files.ReadWrite.All is documented for drive and driveItem reads'
            ($preflight | Where-Object operation -eq 'SiteState').satisfied | Should -BeFalse
            foreach ($step in @($script:live.Record.steps | Where-Object { $_.step -in 'ApplicationState', 'PermissionComparison', 'SiteState', 'LibraryDrive', 'OneDriveState' })) {
                $expected = ($preflight | Where-Object operation -eq $step.step).satisfied
                ($step.status -ne 'Blocked') | Should -Be $expected -Because "$($step.step) is attempted exactly when preflight says the token supports it"
            }
        }

        It 'keeps the site BLOCKED and never reads it, while the library, folders and OneDrive are read' {
            $r = $script:live
            $r.ExitCode | Should -Be 7
            $r.Record.validationComplete | Should -BeFalse
            ($r.Record.steps | Where-Object step -eq 'SiteState').classification | Should -Be 'ScopeNotInToken'
            @($r.Calls | Where-Object uri -match '^v1\.0/sites') | Should -BeNullOrEmpty
            ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryDrive' }).disposition | Should -Be 'PASS'
            ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryDrive' }).reason | Should -Match "'Documents'"
            @($r.Record.dispositions | Where-Object { $_.item -eq 'OneDriveFolder' -and $_.disposition -eq 'PASS' }).Count | Should -Be 2
            @($r.Calls | Where-Object uri -match '^v1\.0/users/analyst%40contoso\.onmicrosoft\.com/drive').Count | Should -Be 1 -Because 'each OneDrive is resolved once, not once per folder'
            @($r.Record.coverage.siteConfigurationNotDiscovered).Count | Should -Be 1
        }

        It 'confirms site and library identity from the drive, labelled drive-derived, and checks the approved display name' {
            $identity = @($script:live.Record.dispositions | Where-Object item -eq 'ResourceIdentity')
            ($identity | Where-Object target -match 'site ID \(drive-derived\)').disposition | Should -Be 'PASS'
            ($identity | Where-Object target -match 'site ID \(drive-derived\)').reason | Should -Match 'not read'
            ($identity | Where-Object target -match 'approved library .*\(drive-derived\)').disposition | Should -Be 'PASS'
            ($identity | Where-Object target -match 'display name').disposition | Should -Be 'PASS'
            @($identity | Where-Object disposition -ne 'PASS') | Should -BeNullOrEmpty
            @($script:live.Record.coverage.identityComparisons | Where-Object source -match 'drive-derived').Count | Should -Be 2
        }

        It 'exports and plans only the readable category, marked partial, with the site category BLOCKED' {
            $r = $script:live
            $export = Get-Content (Join-Path $r.Out 'export.json') -Raw | ConvertFrom-Json
            $export.coverage.complete | Should -BeFalse
            $export.coverage.excluded.category | Should -Be 'sites'
            @($export.sites) | Should -BeNullOrEmpty -Because 'nothing is fabricated for a category that was not discovered'
            @($export.applications).Count | Should -Be 1
            (Test-M365ProvisioningConfiguration -Path (Join-Path $r.Out 'export.json') | Where-Object status -eq 'FAIL') | Should -BeNullOrEmpty
            $plan = Get-Content (Join-Path $r.Out 'plan.json') -Raw | ConvertFrom-Json
            $plan.status | Should -Be 'Partial'
            $plan.coverage.complete | Should -BeFalse
            ($r.Record.dispositions | Where-Object { $_.item -eq 'ConfigurationExport' -and $_.target -eq 'sites' }).disposition | Should -Be 'BLOCKED'
            ($r.Record.dispositions | Where-Object { $_.item -eq 'ChangePlan' -and $_.target -eq 'sites' }).disposition | Should -Be 'BLOCKED'
            ($r.Record.dispositions | Where-Object { $_.item -eq 'ChangePlan' -and $_.target -eq 'export.json' }).complete | Should -BeFalse
        }

        It 'sends only GET requests to approved resources, and the audit matches requests.json and the transport' {
            $r = $script:live
            @($r.Calls | Where-Object method -ne 'GET') | Should -BeNullOrEmpty
            $r.Record.requestAudit.writesSent + $r.Record.requestAudit.writesRefused | Should -Be 0
            $requests = @(Get-Content (Join-Path $r.Out 'requests.json') -Raw | ConvertFrom-Json)
            $requests.Count | Should -Be $r.Record.requestAudit.total
            $requests.Count | Should -Be @($r.Calls).Count
            $allowed = '^v1\.0/(organization|applications|servicePrincipals|oauth2PermissionGrants)|^v1\.0/drives/(drive-qr|od-1)[/?]|^v1\.0/users/analyst%40contoso\.onmicrosoft\.com/drive'
            @($r.Calls | Where-Object { $_.uri -notmatch $allowed }) | Should -BeNullOrEmpty -Because 'only approved resources are read'
            @($r.Calls | Where-Object uri -match '/children') | Should -BeNullOrEmpty
            $all = (Get-ChildItem $r.Out -File | Get-Content -Raw) -join "`n"
            foreach ($secret in 'secret-link', 'secret-share-id', 'person@contoso.com', 'user-guid-x', 'Finance Owners', (New-TkContext).AccessToken) { $all | Should -Not -Match ([regex]::Escape($secret)) }
        }

        It 'reports FAIL when an approved drive ID resolves into a different site' {
            $scope = $script:liveScope
            $scope.sites[0].libraries = @(@{ driveId = 'drive-other'; expectedName = 'Documents' })
            $scope.expectedIdentities.sites['https://contoso.sharepoint.com/sites/finance'].driveIds = @('drive-other')
            $r = Invoke-Runner -Scope $scope -Scenario LiveShape -GrantedScope $script:liveToken
            $identity = @($r.Record.dispositions | Where-Object item -eq 'ResourceIdentity')
            ($identity | Where-Object target -match 'site ID \(drive-derived\)').disposition | Should -Be 'FAIL'
            ($identity | Where-Object target -match 'approved library .*\(drive-derived\)').disposition | Should -Be 'FAIL'
        }
    }

    It 'reports each pending identifier and each site without folder paths as BLOCKED, and still reads the rest (0.5.0)' {
        $scope = New-Scope
        $scope.sites[0].folders = @()
        $scope.pending = @(
            @{ category = 'applications'; name = 'Sync application'; reason = 'client ID not supplied' }
            @{ category = 'siteFolders'; name = 'Knowledge folders 01-08'; reason = 'exact folder paths not supplied' })
        $r = Invoke-Runner -Scope $scope
        $r.ExitCode | Should -Be 0
        $r.Record.validationComplete | Should -BeFalse -Because 'a run with blocked items is not a complete validation'
        ($r.Record.dispositions | Where-Object { $_.item -eq 'ApplicationState' -and $_.target -eq 'Sync application' }).disposition | Should -Be 'BLOCKED'
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryFolder' -and $_.target -eq 'Knowledge folders 01-08' }).disposition | Should -Be 'BLOCKED'
        ($r.Record.dispositions | Where-Object { $_.item -eq 'LibraryFolder' -and $_.target -match 'sites/finance' }).disposition | Should -Be 'BLOCKED'
        ($r.Record.steps | Where-Object step -eq 'PermissionComparison').status | Should -Be 'Succeeded'
    }
}

Describe 'Build-M365ProvisioningPackage.ps1' {
    It 'builds a reproducible zip whose manifest matches every packaged file' {
        $script = Join-Path $script:root 'scripts/Build-M365ProvisioningPackage.ps1'
        $a = & pwsh -NoProfile -NonInteractive -Command "& '$script' -OutputDirectory '$(Join-Path $TestDrive 'a')' -AllowDirty | ConvertTo-Json" | ConvertFrom-Json
        $b = & pwsh -NoProfile -NonInteractive -Command "& '$script' -OutputDirectory '$(Join-Path $TestDrive 'b')' -AllowDirty | ConvertTo-Json" | ConvertFrom-Json
        $a.sha256 | Should -Match '^[0-9a-f]{64}$'
        $b.sha256 | Should -Be $a.sha256 -Because 'the same source and runtime give the same bytes'

        $extract = Join-Path $TestDrive 'x'
        Expand-Archive -LiteralPath $a.package -DestinationPath $extract
        $manifest = Get-Content (Join-Path $extract 'package-manifest.json') -Raw | ConvertFrom-Json
        $manifest.version | Should -Be (Import-PowerShellDataFile (Join-Path $script:root 'src/M365.Provisioning/M365.Provisioning.psd1')).ModuleVersion
        foreach ($file in $manifest.files) {
            (Get-FileHash -LiteralPath (Join-Path $extract $file.path) -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $file.sha256
        }
        @($manifest.files.path) | Should -Contain 'scripts/Invoke-M365Setup.ps1'
        @($manifest.files.path) | Should -Contain 'src/M365.Provisioning/M365.Provisioning.psd1'
        @($manifest.files.path) | Should -Contain 'docs/integration-contract.md'
        # package-manifest.json and (0.7.0) sbom.spdx.json are the two entries outside the file list.
        @(Get-ChildItem $extract -Recurse -File).Count | Should -Be (@($manifest.files).Count + 2)
        (Get-Content "$($a.package).sha256" -Raw) | Should -Match "^$($a.sha256)  "
    }
}

Describe '(0.6.0) Read capability map: documented permissions only' {
    It '<operation> with <token> is <expected>' -ForEach @(
        @{ operation = 'SiteState'; token = @('Sites.FullControl.All'); expected = $false; own = $false }
        @{ operation = 'SiteState'; token = @('Sites.Manage.All'); expected = $false; own = $false }
        @{ operation = 'SiteState'; token = @('Files.ReadWrite.All'); expected = $false; own = $false }
        @{ operation = 'SiteState'; token = @('Sites.Read.All'); expected = $true; own = $false }
        @{ operation = 'LibraryDrive'; token = @('Files.ReadWrite.All'); expected = $true; own = $false }
        @{ operation = 'LibraryDrive'; token = @('Sites.FullControl.All'); expected = $false; own = $false }
        @{ operation = 'LibraryDrive'; token = @('Files.Read'); expected = $false; own = $false }
        @{ operation = 'OneDriveState'; token = @('Files.Read'); expected = $false; own = $false }
        @{ operation = 'OneDriveState'; token = @('Files.Read'); expected = $true; own = $true }
        @{ operation = 'ApplicationState'; token = @('Application.Read.All', 'DelegatedPermissionGrant.Read.All'); expected = $false; own = $false }
        @{ operation = 'ApplicationState'; token = @('Directory.AccessAsUser.All'); expected = $false; own = $false }
        @{ operation = 'ApplicationState'; token = @('Application.Read.All', 'Directory.Read.All'); expected = $true; own = $false }
        @{ operation = 'ApplicationState'; token = @('Directory.Read.All'); expected = $true; own = $false }
        @{ operation = 'TenantBinding'; token = @('User.Read'); expected = $true; own = $false }
        @{ operation = 'ExportSites'; token = @('Files.ReadWrite.All', 'User.Read'); expected = $false; own = $false }
    ) {
        (Get-M365ReadCapability -Operation $operation -GrantedScope $token -OwnOneDrive:$own).satisfied | Should -Be $expected
    }

    It 'names each missing endpoint with its documented permissions, and evaluates nothing without a token' {
        $row = Get-M365ReadCapability -Operation SiteState -GrantedScope @('Files.ReadWrite.All')
        @($row.missing.endpoint) | Should -Be @('site.get', 'list.list', 'column.list')
        @($row.missing | Where-Object endpoint -eq 'site.get').anyOf | Should -Be @('Sites.Read.All', 'Sites.ReadWrite.All')
        $unevaluated = Get-M365ReadCapability -Operation SiteState
        $unevaluated.satisfied | Should -BeNullOrEmpty
        @($unevaluated.endpoints | Where-Object { $_.source -notmatch '^https://learn\.microsoft\.com/graph/api/' }) | Should -BeNullOrEmpty
    }

    It 'aligns plan-time read requirements with the map: a site read needs Sites.Read.All or Sites.ReadWrite.All' {
        $requirement = InModuleScope M365.Provisioning { $script:M365TkScopeCatalog.ReadSites }
        @($requirement) | Should -Be @((Get-M365ReadCapability -Operation SiteState).endpoints[0].anyOf)
    }
}

Describe '(0.6.0) Permission write classification' {
    It '<permission> is <classification>' -ForEach @(
        @{ permission = 'User.Read'; classification = 'ReadOnly' }
        @{ permission = 'User.ReadBasic.All'; classification = 'ReadOnly' }
        @{ permission = 'DeviceManagementApps.Read.All'; classification = 'ReadOnly' }
        @{ permission = 'Files.ReadWrite.All'; classification = 'WriteCapable' }
        @{ permission = 'Directory.AccessAsUser.All'; classification = 'WriteCapable' }
        @{ permission = 'AgentIdentityBlueprint.AddRemoveCreds.All'; classification = 'WriteCapable' }
        @{ permission = 'AgentIdentityBlueprint.UpdateAuthProperties.All'; classification = 'WriteCapable' }
        @{ permission = 'AgentIdentityBlueprint.Create'; classification = 'WriteCapable' }
        @{ permission = 'Sites.FullControl.All'; classification = 'WriteCapable' }
        @{ permission = 'Sites.Selected'; classification = 'Unclassified' }
        @{ permission = 'openid'; classification = 'Authentication' }
    ) {
        (Get-M365PermissionClassification -Permission $permission).classification | Should -Be $classification
    }

    It 'does not match on substrings: a Read permission whose resource name contains Manage is read-only' {
        @(Get-M365PermissionClassification -Permission 'DeviceManagementConfiguration.Read.All', 'Group.Read.All' | Where-Object classification -ne 'ReadOnly') | Should -BeNullOrEmpty
    }
}

Describe '(0.6.0) Partial coverage: export, plan and apply' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGraphByObjectIdRoute
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        function script:New-PartialConfig {
            param([switch]$Complete)
            $config = Get-Content -LiteralPath (Get-TkExamplePath 'greenfield.example.json') -Raw | ConvertFrom-Json -AsHashtable
            if (-not $Complete) { $config.coverage = @{ complete = $false; excluded = @(@{ category = 'sites'; reason = 'Not discovered: no Sites.Read.All in the token.' }) } }
            $path = Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).json"
            Set-Content -LiteralPath $path -Value ($config | ConvertTo-Json -Depth 30) -Encoding utf8
            $path
        }
    }
    AfterEach { Get-TkWriteCall | Should -BeNullOrEmpty -Because 'a partial plan never becomes a write' }

    It 'plans a partial configuration as Partial with its coverage inside the digest' {
        Add-TkGreenfieldDiscoveryRouteSet
        $partial = New-M365ProvisioningPlan -Path (New-PartialConfig)
        $partial.status | Should -Be 'Partial'
        $partial.coverage.complete | Should -BeFalse
        $partial.coverage.excluded[0].category | Should -Be 'sites'
        $full = New-M365ProvisioningPlan -Path (New-PartialConfig -Complete)
        $full.coverage.complete | Should -BeTrue
        $full.digest | Should -Not -Be $partial.digest
    }

    It 'refuses to apply a partial plan even with its exact digest and every authorization switch' {
        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        $path = New-PartialConfig
        $plan = New-M365ProvisioningPlan -Path $path
        $result = Invoke-M365ProvisioningPlan -Path $path -ExpectedPlanDigest $plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -AllowBeta -Confirm:$false
        $result.status | Should -Be 'Blocked'
        $result.reasons -join ' ' | Should -Match 'PartialCoverage'
        @($result.entries) | Should -BeNullOrEmpty
    }

    It 'treats removing the coverage declaration as a different plan: the approved partial digest is stale' {
        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        $partialPath = New-PartialConfig
        $approved = (New-M365ProvisioningPlan -Path $partialPath).digest
        $config = Get-Content -LiteralPath $partialPath -Raw | ConvertFrom-Json -AsHashtable
        $config.Remove('coverage')
        Set-Content -LiteralPath $partialPath -Value ($config | ConvertTo-Json -Depth 30) -Encoding utf8
        $result = Invoke-M365ProvisioningPlan -Path $partialPath -ExpectedPlanDigest $approved -Apply -AllowAdminConsent -AllowPermissionGrant -Confirm:$false
        $result.status | Should -Be 'AuthorizationRequired'
        $result.reasons -join ' ' | Should -Match 'StalePlan'
    }

    It 'rejects a configuration that claims coverage.complete = true (only incompleteness can be declared)' {
        $config = Get-Content -LiteralPath (Get-TkExamplePath 'greenfield.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $config.coverage = @{ complete = $true; excluded = @(@{ category = 'sites'; reason = 'x' }) }
        @(Test-M365ProvisioningConfiguration -Json ($config | ConvertTo-Json -Depth 30) | Where-Object status -eq 'FAIL').Count | Should -BeGreaterThan 0
    }

    It 'exports only requested categories and records the excluded ones; excluding a requested category is refused' {
        Add-TkBrownfieldRouteSet -Converged
        $config = Export-M365ProvisioningConfiguration -TenantId (New-TkContext).TenantId -ApplicationAppId $script:appId -ExcludedCategory @{ sites = 'Not discovered.' }
        $config.coverage.complete | Should -BeFalse
        $config.coverage.excluded[0].category | Should -Be 'sites'
        $config.Contains('sites') | Should -BeFalse
        { Export-M365ProvisioningConfiguration -TenantId (New-TkContext).TenantId -SiteUrl 'https://contoso.sharepoint.com/sites/finance' -ExcludedCategory @{ sites = 'x' } } | Should -Throw '*both excluded and requested*'
    }
}
