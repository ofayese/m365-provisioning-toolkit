# Least-privilege Microsoft Graph permissions per capability. Each requirement passes when the session holds any
# one of its accepted permissions (listed least-privileged first). Sources: Microsoft Learn permission tables for
# each API used (applications, servicePrincipals, appRoleAssignedTo, oauth2PermissionGrants, groups, sites, lists,
# columns, driveItem children, site/list/driveItem permissions). Delegated sessions also need a directory role
# that allows the operation; Graph enforces that, not this table.

$script:M365TkScopeCatalog = [ordered]@{
    ReadOrganization       = @('User.Read', 'Organization.Read.All', 'Directory.Read.All')
    ReadApplications       = @('Application.Read.All', 'Application.ReadWrite.All', 'Directory.Read.All')
    ReadDelegatedGrants    = @('Directory.Read.All', 'DelegatedPermissionGrant.ReadWrite.All', 'Directory.ReadWrite.All')
    ReadSites              = @('Sites.Read.All', 'Sites.ReadWrite.All', 'Sites.Manage.All', 'Sites.FullControl.All')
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
    if (@($sites | Where-Object { $_.create.kind -eq 'GroupTeamSite' }).Count) { $names.Add('ReadGroups') }
    if (@($sites | Where-Object { $_.create.ownerUserPrincipalNames }).Count) { $names.Add('ReadUsers') }
    if (@($Configuration.oneDrive | Where-Object { $_ }).Count -or @($sites.libraries.folders | Where-Object { $_ }).Count) { $names.Add('ReadFiles') }
    $hasGrants = @($sites.applicationGrants) + @($sites.libraries.applicationGrants) + @($sites.libraries.folders.applicationGrants) + @($Configuration.oneDrive.folders.applicationGrants) | Where-Object { $_ }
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
