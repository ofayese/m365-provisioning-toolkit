# SPDX-License-Identifier: Apache-2.0
# Least-privilege Microsoft Graph permissions per capability. Each requirement passes when the session holds any
# one of its accepted permissions (listed least-privileged first). Sources: Microsoft Learn permission tables for
# each API used (applications, servicePrincipals, appRoleAssignedTo, oauth2PermissionGrants, groups, sites, lists,
# columns, driveItem children, site/list/driveItem permissions). Delegated sessions also need a directory role
# that allows the operation; Graph enforces that, not this table.

$script:M365TkScopeCatalog = [ordered]@{
    ReadOrganization       = @('User.Read', 'Organization.Read.All', 'Directory.Read.All')
    ReadApplications       = @('Application.Read.All', 'Application.ReadWrite.All', 'Directory.Read.All')
    ReadDelegatedGrants    = @('Directory.Read.All', 'DelegatedPermissionGrant.ReadWrite.All', 'Directory.ReadWrite.All')
    # (0.6.0) 'Get site' and 'List lists' document only these two; Sites.Manage.All and Sites.FullControl.All are not
    # assumed to include them (they were accepted before 0.6.0 without documentation).
    ReadSites              = @('Sites.Read.All', 'Sites.ReadWrite.All')
    ReadGroups             = @('Group.Read.All', 'Group.ReadWrite.All', 'Directory.Read.All')
    ReadUsers              = @('User.ReadBasic.All', 'User.Read.All', 'Directory.Read.All')
    ReadFiles              = @('Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All')
    ReadSelectedGrants     = @('Sites.FullControl.All')
    WriteApplications      = @('Application.ReadWrite.All')
    WriteAppRoleAssignment = @('AppRoleAssignment.ReadWrite.All')
    WriteDelegatedGrants   = @('DelegatedPermissionGrant.ReadWrite.All', 'Directory.ReadWrite.All')
    WriteGroups            = @('Group.Create', 'Group.ReadWrite.All', 'Directory.ReadWrite.All')
    DeleteGroups           = @('Group.ReadWrite.All', 'Directory.ReadWrite.All')
    CreateSites            = @('Sites.Create.All', 'Sites.FullControl.All')
    ManageLists            = @('Sites.Manage.All', 'Sites.FullControl.All')
    WriteFiles             = @('Files.ReadWrite.All', 'Sites.ReadWrite.All', 'Sites.Manage.All', 'Sites.FullControl.All')
    WriteSelectedGrants    = @('Sites.FullControl.All')
}

$script:M365TkOperationScope = @{
    CreateApplication              = 'WriteApplications'
    UpdateApplication              = 'WriteApplications'
    AdoptApplication               = 'WriteApplications'
    CreateServicePrincipal         = 'WriteApplications'
    GrantApplicationPermission     = 'WriteAppRoleAssignment'
    CreateDelegatedPermissionGrant = 'WriteDelegatedGrants'
    UpdateDelegatedPermissionGrant = 'WriteDelegatedGrants'
    CreateGroupSite                = 'WriteGroups'
    CreateSite                     = 'CreateSites'
    CreateLibrary                  = 'ManageLists'
    CreateColumn                   = 'ManageLists'
    CreateFolder                   = 'WriteFiles'
    CreateApplicationGrant         = 'WriteSelectedGrants'
    UpdateApplicationGrant         = 'WriteSelectedGrants'
}

function Get-M365TkReadRequirement {
    param([Parameter(Mandatory)][Collections.IDictionary]$Configuration)
    $names = [Collections.Generic.List[string]]::new()
    $names.Add('ReadOrganization')
    if (@($Configuration.applications).Where({ $_ }).Count) { $names.Add('ReadApplications'); $names.Add('ReadDelegatedGrants') }
    $sites = @($Configuration.sites | Where-Object { $_ })
    if ($sites) { $names.Add('ReadSites') }
    if (@($sites | Where-Object { (Get-M365TkMember $_ 'create', 'kind') -eq 'GroupTeamSite' }).Count) { $names.Add('ReadGroups') }
    if (@($sites | Where-Object { Get-M365TkMember $_ 'create', 'ownerUserPrincipalNames' }).Count) { $names.Add('ReadUsers') }
    # Explicit loops, not member enumeration: an empty collection or an absent member is no error under StrictMode.
    $libraries = @($sites | ForEach-Object { Get-M365TkMember $_ 'libraries' } | Where-Object { $_ })
    $libraryFolders = @($libraries | ForEach-Object { Get-M365TkMember $_ 'folders' } | Where-Object { $_ })
    $drives = @($Configuration.oneDrive | Where-Object { $_ })
    $driveFolders = @($drives | ForEach-Object { Get-M365TkMember $_ 'folders' } | Where-Object { $_ })
    if ($drives.Count -or $libraryFolders.Count) { $names.Add('ReadFiles') }
    $hasGrants = @(@($sites) + $libraries + $libraryFolders + $driveFolders | Where-Object { $_ } | ForEach-Object { Get-M365TkMember $_ 'applicationGrants' } | Where-Object { $_ })
    if ($hasGrants) { $names.Add('ReadSelectedGrants') }
    $names
}

function Get-M365TkScopeRequirementSet {
    # Requirement objects for reading the configuration plus every operation in the actions.
    param([Collections.IDictionary]$Configuration, $Actions)
    $names = [Collections.Generic.List[string]]::new()
    if ($Configuration) { foreach ($name in (Get-M365TkReadRequirement -Configuration $Configuration)) { $names.Add($name) } }
    foreach ($action in @($Actions | Where-Object { $_ })) {
        $operation = $action.operation -replace '^Rollback', ''
        $name = if ($action.operation -eq 'RollbackCreateGroupSite') { 'DeleteGroups' } else { $script:M365TkOperationScope[$operation] }
        if (-not $name) { throw "No permission requirement is defined for operation '$($action.operation)'." }
        $names.Add($name)
    }
    foreach ($name in @($names | Select-Object -Unique)) {
        [pscustomobject][ordered]@{ requirement = $name; anyOf = @($script:M365TkScopeCatalog[$name]) }
    }
}

function Test-M365TkSessionScope {
    # PASS when the session holds an accepted permission for every requirement. An empty scope list is NOT CHECKED,
    # which blocks writes like a FAIL.
    param($Requirements, [string[]]$SessionScopes)
    if (-not @($SessionScopes).Count) {
        return New-M365TkCheck -Check 'Permission.Session' -Status 'NOT CHECKED' -Message 'The Graph session reports no scopes or roles; permissions cannot be verified.'
    }
    foreach ($requirement in @($Requirements)) {
        $held = @($requirement.anyOf | Where-Object { $SessionScopes -icontains $_ })
        if ($held) { New-M365TkCheck -Check "Permission.$($requirement.requirement)" -Status PASS -Message "Held: $($held -join ', ')." -Value $held }
        else { New-M365TkCheck -Check "Permission.$($requirement.requirement)" -Status FAIL -Message "Requires one of: $($requirement.anyOf -join ', ')." -Value @($requirement.anyOf) }
    }
}

# (0.6.0) The one endpoint-level read-permission map. Preflight reporting (Get-M365ReadCapability) and the read-only
# runner's gating both read it, so they cannot disagree. Each endpoint lists the delegated (work or school)
# permissions its Microsoft Learn page documents for that request, and nothing else: a write-capable permission is
# accepted only where the page lists it, never because its name looks broader. Every listed endpoint of an operation
# must be satisfied. 'ownDrive' permissions count only for the signed-in user's own OneDrive.
$script:M365TkReadEndpoint = [ordered]@{
    'organization.get'         = @{ request = 'GET organization'; anyOf = @('User.Read', 'Organization.Read.All', 'Directory.Read.All', 'Organization.ReadWrite.All', 'Directory.ReadWrite.All'); source = 'graph/api/organization-get' }
    'application.list'         = @{ request = 'GET applications'; anyOf = @('Application.Read.All', 'Application.ReadWrite.All', 'Directory.Read.All', 'Directory.ReadWrite.All'); source = 'graph/api/application-list' }
    'servicePrincipal.list'    = @{ request = 'GET servicePrincipals'; anyOf = @('Application.Read.All', 'Application.ReadWrite.All', 'Directory.Read.All', 'Directory.ReadWrite.All'); source = 'graph/api/serviceprincipal-list' }
    'appRoleAssignment.list'   = @{ request = 'GET servicePrincipals/{id}/appRoleAssignments'; anyOf = @('Application.Read.All', 'Application.ReadWrite.All', 'Directory.Read.All', 'Directory.ReadWrite.All'); source = 'graph/api/serviceprincipal-list-approleassignments' }
    'oauth2PermissionGrant.list' = @{ request = 'GET oauth2PermissionGrants'; anyOf = @('Directory.Read.All', 'DelegatedPermissionGrant.ReadWrite.All', 'Directory.ReadWrite.All'); source = 'graph/api/oauth2permissiongrant-list' }
    'site.get'                 = @{ request = 'GET sites/{host}:/{path}'; anyOf = @('Sites.Read.All', 'Sites.ReadWrite.All'); source = 'graph/api/site-get' }
    'list.list'                = @{ request = 'GET sites/{id}/lists'; anyOf = @('Sites.Read.All', 'Sites.ReadWrite.All'); source = 'graph/api/list-list' }
    'column.list'              = @{ request = 'GET sites/{id}/lists/{id}/columns'; anyOf = @('Sites.Read.All', 'Sites.ReadWrite.All', 'Sites.Manage.All', 'Sites.FullControl.All'); source = 'graph/api/list-list-columns' }
    'drive.get'                = @{ request = 'GET drives/{id}'; anyOf = @('Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All'); ownDrive = @('Files.Read', 'Files.ReadWrite'); source = 'graph/api/drive-get' }
    'driveItem.get'            = @{ request = 'GET drives/{id}/root:/{path}'; anyOf = @('Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All'); ownDrive = @('Files.Read', 'Files.ReadWrite'); source = 'graph/api/driveitem-get' }
    'driveItem.permissions'    = @{ request = 'GET drives/{id}/items/{id}/permissions'; anyOf = @('Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All'); ownDrive = @('Files.Read', 'Files.ReadWrite'); source = 'graph/api/driveitem-list-permissions' }
}

# Operations of the read-only runner and the endpoints each one calls. 'optional' endpoints are attempted inside the
# operation and reported NOT CHECKED when refused (site and library application grants need Sites.FullControl.All,
# which validation never requests); they do not gate the operation.
$script:M365TkReadOperation = [ordered]@{
    TenantBinding        = @{ endpoints = @('organization.get') }
    ApplicationState     = @{ endpoints = @('application.list', 'servicePrincipal.list', 'appRoleAssignment.list', 'oauth2PermissionGrant.list') }
    PermissionComparison = @{ endpoints = @('application.list', 'servicePrincipal.list', 'appRoleAssignment.list', 'oauth2PermissionGrant.list') }
    SiteState            = @{ endpoints = @('site.get', 'list.list', 'drive.get', 'column.list'); optional = @('site permissions', 'list permissions') }
    LibraryDrive         = @{ endpoints = @('drive.get', 'driveItem.get', 'driveItem.permissions') }
    OneDriveState        = @{ endpoints = @('drive.get', 'driveItem.get', 'driveItem.permissions') }
    ExportApplications   = @{ endpoints = @('organization.get', 'application.list', 'servicePrincipal.list', 'appRoleAssignment.list', 'oauth2PermissionGrant.list') }
    ExportSites          = @{ endpoints = @('organization.get', 'site.get', 'list.list', 'drive.get', 'column.list') }
}

function Get-M365TkReadOperationRequirement {
    # One requirement group (accepted permissions) per endpoint of the operation, own-drive extras included only for
    # the signed-in user's own OneDrive.
    param([Parameter(Mandatory)][string]$Operation, [switch]$OwnDrive)
    $definition = $script:M365TkReadOperation[$Operation]
    if (-not $definition) { throw "No read capability is defined for operation '$Operation'." }
    foreach ($name in $definition.endpoints) {
        $endpoint = $script:M365TkReadEndpoint[$name]
        $anyOf = @($endpoint.anyOf) + @(if ($OwnDrive -and $endpoint.ownDrive) { $endpoint.ownDrive })
        [pscustomobject][ordered]@{ endpoint = $name; request = $endpoint.request; anyOf = $anyOf; source = "https://learn.microsoft.com/$($endpoint.source)" }
    }
}

# (0.6.0) Permission write capability from the operation segment of the Microsoft Graph permission name
# ({resource}.{operation}[.{constraint}], graph/permissions-overview). Only Read and ReadBasic are read-only; known
# write-granting operations are WriteCapable; anything else (for example Sites.Selected, whose granted role decides)
# is Unclassified: not established as read-only.
$script:M365TkReadOnlyOperation = @('Read', 'ReadBasic')
$script:M365TkWriteOperation = @('ReadWrite', 'Create', 'Manage', 'FullControl', 'AccessAsUser', 'AddRemoveCreds', 'UpdateAuthProperties',
    'UpdateBranding', 'EnableDisable', 'Send', 'Migrate', 'Write', 'Delete', 'DeleteRestore', 'Import', 'Export', 'Invite', 'Restore')
$script:M365TkOidcScope = @('openid', 'profile', 'email', 'offline_access')

function Get-M365TkPermissionClass {
    param([Parameter(Mandatory)][string]$Name)
    if ($Name -in $script:M365TkOidcScope) { return [pscustomobject][ordered]@{ permission = $Name; operation = $null; classification = 'Authentication'; reason = 'OpenID Connect scope: sign-in and token issuance, no resource access.' } }
    $parts = $Name -split '\.'
    $operation = if ($parts.Count -ge 2) { $parts[1] } else { $null }
    if ($operation -in $script:M365TkReadOnlyOperation) { $class = 'ReadOnly'; $reason = "Operation '$operation' grants read access only." }
    elseif ($operation -in $script:M365TkWriteOperation) { $class = 'WriteCapable'; $reason = "Operation '$operation' can change data or configuration." }
    else { $class = 'Unclassified'; $reason = "Operation '$operation' is not a known read-only operation; not established as read-only." }
    [pscustomobject][ordered]@{ permission = $Name; operation = $operation; classification = $class; reason = $reason }
}
