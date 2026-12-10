# SPDX-License-Identifier: Apache-2.0
# SharePoint site, library, column, folder and OneDrive planning. Read-only.

$script:M365TkRoleRank = @{ read = 1; write = 2; owner = 3; fullcontrol = 4 }

function Split-M365TkSiteUrl {
    param([Parameter(Mandatory)][string]$Url)
    $uri = [uri]$Url
    [pscustomobject]@{ Host = $uri.Host.ToLowerInvariant(); Path = $uri.AbsolutePath.TrimEnd('/'); GraphPath = "$($uri.Host.ToLowerInvariant()):$($uri.AbsolutePath.TrimEnd('/'))" }
}

function Get-M365TkSiteByUrl {
    param([Parameter(Mandatory)][string]$Url)
    $parts = Split-M365TkSiteUrl -Url $Url
    Get-M365TkGraphResource -Uri "v1.0/sites/$($parts.GraphPath)?`$select=id,webUrl,displayName"
}

function Get-M365TkGraphEndpoint {
    # Absolute Graph root for @odata.bind values, taken from the connected environment (national clouds included).
    $endpoint = 'https://graph.microsoft.com'
    if (Get-Command -Name Get-MgEnvironment -ErrorAction SilentlyContinue) {
        $context = Get-MgContext
        if ($context -and $context.Environment) {
            $environment = Get-MgEnvironment -Name $context.Environment -ErrorAction SilentlyContinue
            if ($environment -and $environment.GraphEndpoint) { $endpoint = "$($environment.GraphEndpoint)".TrimEnd('/') }
        }
    }
    $endpoint
}

function Resolve-M365TkGrantIdentity {
    # The application identity of a grant: a managed application (known now or created in this apply) or a fixed appId.
    param([Parameter(Mandatory)][Collections.IDictionary]$Grant, [Parameter(Mandatory)][hashtable]$ApplicationIndex, [Parameter(Mandatory)][hashtable]$Known)
    if ($Grant.applicationKey) {
        $ref = "app|$($Grant.applicationKey)"
        $appId = if ($Known.ContainsKey($ref)) { $Known[$ref].appId } else { "{{app|$($Grant.applicationKey)|appId}}" }
        return [pscustomobject]@{ AppId = $appId; DisplayName = $ApplicationIndex[$Grant.applicationKey].displayName; Label = $Grant.applicationKey; IsPending = -not $Known.ContainsKey($ref) }
    }
    [pscustomobject]@{ AppId = "$($Grant.appId)".ToLowerInvariant(); DisplayName = $Grant.displayName; Label = $Grant.appId; IsPending = $false }
}

function ConvertTo-M365TkApplicationGrant {
    # The application grants in one permission object, with roles (read individually when the list omits them).
    param([Parameter(Mandatory)]$Permission, [Parameter(Mandatory)][string]$PermissionsUri)
    $identities = @(Get-M365TkMember $Permission 'grantedToIdentitiesV2') + @(Get-M365TkMember $Permission 'grantedToIdentities') + @(Get-M365TkMember $Permission 'grantedToV2') + @(Get-M365TkMember $Permission 'grantedTo') | Where-Object { $_ }
    $appIds = @($identities | ForEach-Object { "$(Get-M365TkMember $_ 'application', 'id')".ToLowerInvariant() } | Where-Object { $_ } | Sort-Object -Unique)
    if (-not $appIds) { return }
    $roles = @(Get-M365TkMember $Permission 'roles' | Where-Object { $_ })
    if (-not $roles) { $roles = @(Get-M365TkMember (Invoke-M365TkGraphRequest -Uri "$PermissionsUri/$($Permission.id)") 'roles' | Where-Object { $_ }) }
    foreach ($appId in $appIds) {
        $name = @($identities | Where-Object { "$(Get-M365TkMember $_ 'application', 'id')" -ieq $appId } | ForEach-Object { "$(Get-M365TkMember $_ 'application', 'displayName')" } | Where-Object { $_ }) | Select-Object -First 1
        [pscustomobject]@{ Id = "$($Permission.id)"; AppId = $appId; DisplayName = $name; Roles = @($roles | ForEach-Object { "$_".ToLowerInvariant() }) }
    }
}

function Get-M365TkApplicationPermission {
    # Existing application grants on a permissions collection.
    param([Parameter(Mandatory)][string]$PermissionsUri)
    foreach ($permission in @(Invoke-M365TkGraphRequest -Uri $PermissionsUri -All)) { ConvertTo-M365TkApplicationGrant -Permission $permission -PermissionsUri $PermissionsUri }
}

$script:M365TkPermissionVisibilityNote = 'Counts are only what this caller could list. Graph returns different permission sets to different callers (an app-only listing has omitted a sharing link that an administrator listing showed), so this is not an effective-access inventory. Compare an administrator run with the runtime identity''s view before relying on it.'

function Get-M365TkPermissionSummary {
    <#
    Sanitized counts of the permissions a caller can see on one item: by kind, sharing links by scope, and how many
    are inherited. No identities, names, IDs or URLs are returned, so two runs (administrator and runtime identity)
    can be compared and shared safely.
    #>
    param([AllowEmptyCollection()][object[]]$Permissions)
    $byKind = [ordered]@{ application = 0; user = 0; group = 0; siteUser = 0; siteGroup = 0; link = 0; other = 0 }
    $linkScopes = [ordered]@{ anonymous = 0; organization = 0; users = 0; existingAccess = 0; other = 0 }
    $inherited = 0
    foreach ($permission in @($Permissions | Where-Object { $_ })) {
        if (Get-M365TkMember $permission 'inheritedFrom') { $inherited++ }
        if (Get-M365TkMember $permission 'link') {
            $byKind.link++
            $scope = "$(Get-M365TkMember $permission 'link', 'scope')"
            if ($linkScopes.Contains($scope)) { $linkScopes[$scope]++ } else { $linkScopes.other++ }
            continue
        }
        $grantee = if (Get-M365TkMember $permission 'grantedToV2') { Get-M365TkMember $permission 'grantedToV2' } elseif (Get-M365TkMember $permission 'grantedTo') { Get-M365TkMember $permission 'grantedTo' } else { @(@(Get-M365TkMember $permission 'grantedToIdentitiesV2') + @(Get-M365TkMember $permission 'grantedToIdentities') | Where-Object { $_ }) | Select-Object -First 1 }
        $kind = 'other'
        if ($grantee) {
            foreach ($candidate in 'application', 'siteGroup', 'siteUser', 'group', 'user') {
                if (Get-M365TkMember $grantee $candidate) { $kind = $candidate; break }
            }
        }
        $byKind[$kind]++
    }
    [pscustomobject][ordered]@{ visibleTotal = @($Permissions | Where-Object { $_ }).Count; byKind = [pscustomobject]$byKind; linksByScope = [pscustomobject]$linkScopes; inherited = $inherited; visibility = 'CallerDependent'; note = $script:M365TkPermissionVisibilityNote }
}

function Get-M365TkDriveFolderState {
    # One folder in a drive and its application grants; $null when the path does not exist. Shared by OneDrive and
    # library folder discovery. A grant listing the session cannot read is reported in notChecked, never as "none".
    param([Parameter(Mandatory)][string]$DriveId, [Parameter(Mandatory)][string]$FolderPath)
    $item = Get-M365TkGraphResource -Uri "v1.0/drives/$DriveId/root:/$(ConvertTo-M365TkPathSegment $FolderPath)?`$select=id,name,folder,webUrl"
    if (-not $item) { return $null }
    $grants = $null
    $summary = $null
    $note = $null
    $permissionsUri = "v1.0/drives/$DriveId/items/$($item.id)/permissions"
    try {
        $permissions = @(Invoke-M365TkGraphRequest -Uri $permissionsUri -All)
        $grants = @($permissions | ForEach-Object { ConvertTo-M365TkApplicationGrant -Permission $_ -PermissionsUri $permissionsUri } | ForEach-Object { [pscustomobject][ordered]@{ permissionId = $_.Id; appId = $_.AppId; displayName = $_.DisplayName; roles = $_.Roles } })
        $summary = Get-M365TkPermissionSummary -Permissions $permissions
    }
    catch {
        if ($_.Exception.Data['Classification'] -ne 'Authorization') { throw }
        $note = 'Permissions were not readable by this caller (Authorization).'
    }
    [pscustomobject][ordered]@{ path = $FolderPath; itemId = "$($item.id)"; isFolder = [bool](Get-M365TkMember $item 'folder'); webUrl = "$(Get-M365TkMember $item 'webUrl')"; applicationGrants = $grants; permissionSummary = $summary; notChecked = $note }
}

function New-M365TkGrantBody {
    <#
    Request body for creating an application (Selected-scope) grant. The shape depends on the target, as Microsoft
    Graph v1.0 documents it (Microsoft Learn, reviewed 2026-12-08):
      site       POST sites/{id}/permissions                 grantedToIdentities: [ { application } ]  (site-post-permissions)
      list       POST sites/{id}/lists/{id}/permissions      grantedToV2: { application: { id, displayName } }  (list-post-permissions)
      driveItem  POST drives/{id}/items/{id}/permissions     grantedToV2: { application: { id } }  (driveitem-post-permissions)
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds a request body; changes no system state.')]
    param([Parameter(Mandatory)][string]$PermissionsUri, [Parameter(Mandatory)][string[]]$Roles, [Parameter(Mandatory)][string]$AppId, [string]$DisplayName)
    # Unresolved references ({{item|<drive>/<path>|id}}) may contain '/', so classify by prefix and the 'lists' segment.
    if ($PermissionsUri -notmatch '/permissions$') { throw "Not a permissions collection: '$PermissionsUri' (UnsupportedGrantTarget)." }
    if ($PermissionsUri -match '^v1\.0/drives/.+/items/') {
        return [ordered]@{ roles = $Roles; grantedToV2 = [ordered]@{ application = [ordered]@{ id = $AppId } } }
    }
    if ($PermissionsUri -match '^v1\.0/sites/.+/lists/') {
        return [ordered]@{ roles = $Roles; grantedToV2 = [ordered]@{ application = [ordered]@{ id = $AppId; displayName = $DisplayName } } }
    }
    if ($PermissionsUri -match '^v1\.0/sites/[^/]+/permissions$' -or $PermissionsUri -match '^v1\.0/sites/\{\{[^}]+\}\}/permissions$') {
        return [ordered]@{ roles = $Roles; grantedToIdentities = @([ordered]@{ application = [ordered]@{ id = $AppId; displayName = $DisplayName } }) }
    }
    throw "No documented grant body for '$PermissionsUri' (UnsupportedGrantTarget)."
}

# Selected scopes that let a grantee use a grant on each target kind. A higher-level scope covers lower-level grants,
# never the reverse (permissions-selected-overview, consent behavior note 4).
$script:M365TkSelectedScopesByTarget = @{
    Site      = @('Sites.Selected')
    List      = @('Sites.Selected', 'Lists.SelectedOperations.Selected')
    DriveItem = @('Sites.Selected', 'Lists.SelectedOperations.Selected', 'ListItems.SelectedOperations.Selected', 'Files.SelectedOperations.Selected')
}

function Get-M365TkGrantTargetKind {
    param([Parameter(Mandatory)][string]$PermissionsUri)
    if ($PermissionsUri -match '^v1\.0/drives/.+/items/') { return 'DriveItem' }
    if ($PermissionsUri -match '^v1\.0/sites/.+/lists/') { return 'List' }
    'Site'
}

function Add-M365TkGrantPrecheckFinding {
    <#
    Pre-grant verification, from the configuration alone (no tenant read). A grant is useless unless the grantee also
    holds a Selected application permission that covers the target level, so a managed application that does not
    declare one gets a Warning. For an application the configuration does not manage, the check cannot be made here;
    Compare-M365ApplicationPermission reads it from the tenant. List and folder grants also break inheritance.
    #>
    param([Parameter(Mandatory)][string]$Label, [Parameter(Mandatory)][string]$PermissionsUri, [Parameter(Mandatory)][Collections.IDictionary]$Grant, [Parameter(Mandatory)][hashtable]$ApplicationIndex, [Parameter(Mandatory)]$Findings, [switch]$Creates)
    $kind = Get-M365TkGrantTargetKind -PermissionsUri $PermissionsUri
    $accepted = $script:M365TkSelectedScopesByTarget[$kind]
    if ($Grant.applicationKey -and $ApplicationIndex.ContainsKey($Grant.applicationKey)) {
        $declared = @(foreach ($access in @($ApplicationIndex[$Grant.applicationKey].requiredResourceAccess | Where-Object { $_ })) {
                if ((Resolve-M365TkResourceAppId -Resource $access.resource) -ieq $script:M365TkWellKnownResource.MicrosoftGraph) { @($access.application | Where-Object { $_ }) }
            })
        if (-not @($declared | Where-Object { $accepted -contains $_ })) {
            $Findings.Add((New-M365TkFinding -ResourceKey $Label -Kind Warning -Message "$($Grant.applicationKey) declares no application permission that covers a $kind grant; the grant would give it no access." -Resolution "Declare one of $($accepted -join ', ') for Microsoft Graph, or remove the grant."))
        }
    }
    elseif ($Grant.appId) {
        $Findings.Add((New-M365TkFinding -ResourceKey $Label -Kind Warning -Message "Consent for $($Grant.appId) is not managed by this configuration, so the plan cannot confirm it holds one of $($accepted -join ', ')." -Resolution 'Run Compare-M365ApplicationPermission for that application before applying.'))
    }
    if ($Creates -and $kind -ne 'Site') {
        $Findings.Add((New-M365TkFinding -ResourceKey $Label -Kind Warning -Message "A $kind grant breaks permission inheritance on the target; access then flows down to its children, and the target counts toward the unique-permission limits of its list." -Resolution 'Confirm the effect on existing sharing on this target before applying.'))
    }
}

function Add-M365TkGrantPlan {
    # Plans Selected-scope grants on one target (site, library or folder).
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$PermissionsUri,
        [bool]$TargetExists,
        $Grants,
        [Parameter(Mandatory)][hashtable]$ApplicationIndex,
        [Parameter(Mandatory)][hashtable]$Known,
        [Parameter(Mandatory)]$Actions,
        [Parameter(Mandatory)]$Findings
    )
    $grantList = @($Grants | Where-Object { $_ })
    if (-not $grantList) { return }
    $existing = if ($TargetExists) { @(Get-M365TkApplicationPermission -PermissionsUri $PermissionsUri) } else { @() }
    foreach ($grant in $grantList) {
        $identity = Resolve-M365TkGrantIdentity -Grant $grant -ApplicationIndex $ApplicationIndex -Known $Known
        $roles = @($grant.roles | ForEach-Object { "$_".ToLowerInvariant() } | Sort-Object { $script:M365TkRoleRank[$_] })
        $desiredRank = ($roles | ForEach-Object { $script:M365TkRoleRank[$_] } | Measure-Object -Maximum).Maximum
        $current = if ($identity.IsPending) { $null } else { @($existing | Where-Object AppId -eq $identity.AppId) | Select-Object -First 1 }
        if ($current) {
            $currentRank = ($current.Roles | ForEach-Object { $script:M365TkRoleRank[$_] } | Measure-Object -Maximum).Maximum
            if ($currentRank -ge $desiredRank) {
                $kind = if ($currentRank -gt $desiredRank) { 'Drift' } else { 'NoChange' }
                $message = if ($kind -eq 'Drift') { "$($identity.Label) holds $($current.Roles -join ',') on $Label, more than the desired $($roles -join ','); not reduced automatically." } else { "$($identity.Label) already holds $($current.Roles -join ',') on $Label." }
                $Findings.Add((New-M365TkFinding -ResourceKey $Label -Kind $kind -Message $message))
                continue
            }
            Add-M365TkGrantPrecheckFinding -Label $Label -PermissionsUri $PermissionsUri -Grant $grant -ApplicationIndex $ApplicationIndex -Findings $Findings
            $Actions.Add((New-M365TkAction -ResourceKey $Label -Operation UpdateApplicationGrant -Tier PermissionGrant -Description "Raise $($identity.Label) from $($current.Roles -join ',') to $($roles -join ',') on $Label." -Method PATCH -Uri "$PermissionsUri/$($current.Id)" -Body ([ordered]@{ roles = $roles }) -Previous @{ roles = $current.Roles; appId = $identity.AppId } -Rollback @{ method = 'PATCH'; uri = "$PermissionsUri/$($current.Id)"; body = @{ roles = $current.Roles } }))
            continue
        }
        Add-M365TkGrantPrecheckFinding -Label $Label -PermissionsUri $PermissionsUri -Grant $grant -ApplicationIndex $ApplicationIndex -Findings $Findings -Creates
        $body = New-M365TkGrantBody -PermissionsUri $PermissionsUri -Roles $roles -AppId $identity.AppId -DisplayName $identity.DisplayName
        $Actions.Add((New-M365TkAction -ResourceKey $Label -Operation CreateApplicationGrant -Tier PermissionGrant -Description "Grant $($identity.Label) $($roles -join ',') on $Label (Selected scope)." -Method POST -Uri $PermissionsUri -Body $body -Rollback @{ method = 'DELETE'; uri = "$PermissionsUri/{result.id}" }))
    }
}

function Add-M365TkFolderPlan {
    <#
    Plans a folder hierarchy in one drive. Every missing ancestor is created in depth order with
    conflictBehavior=fail, so an existing folder is never replaced. Grants are planned per declared folder.
    #>
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$DriveRef,
        [string]$DriveId,
        $Folders,
        [bool]$AllowCreate = $true,
        [Parameter(Mandatory)][hashtable]$ApplicationIndex,
        [Parameter(Mandatory)][hashtable]$Known,
        [Parameter(Mandatory)]$Actions,
        [Parameter(Mandatory)]$Findings
    )
    $folderList = @($Folders | Where-Object { $_ })
    if (-not $folderList) { return }
    $driveToken = if ($DriveId) { $DriveId } else { "{{drive|$DriveRef|id}}" }

    $paths = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($folder in $folderList) {
        $segments = @($folder.path.Trim('/') -split '/+' | Where-Object { $_ })
        for ($i = 1; $i -le $segments.Count; $i++) { $null = $paths.Add(($segments[0..($i - 1)] -join '/')) }
    }
    $state = @{}
    foreach ($path in @($paths | Sort-Object { ($_ -split '/').Count }, { $_ })) {
        $itemRef = "item|$DriveRef/$path"
        $parent = ($path -split '/' | Select-Object -SkipLast 1) -join '/'
        $exists = $false
        if ($DriveId -and -not ($parent -and $state[$parent] -eq 'Pending')) {
            $item = Get-M365TkGraphResource -Uri "v1.0/drives/$DriveId/root:/$(ConvertTo-M365TkPathSegment $path)?`$select=id,name,folder"
            if ($item -and -not (Get-M365TkMember $item 'folder')) {
                $Findings.Add((New-M365TkFinding -ResourceKey "$Label/$path" -Kind Blocked -Message "'$path' exists but is a file, not a folder." -Resolution 'Rename or move the file, or change the folder path.'))
                $state[$path] = 'Blocked'
                continue
            }
            if ($item) { $exists = $true; $Known[$itemRef] = @{ id = "$($item.id)" } }
        }
        if ($exists) { $state[$path] = 'Exists'; continue }
        if ($parent -and $state[$parent] -eq 'Blocked') { $state[$path] = 'Blocked'; continue }
        if (-not $AllowCreate) {
            $Findings.Add((New-M365TkFinding -ResourceKey "$Label/$path" -Kind Blocked -Message "Folder '$path' does not exist and folder creation is not enabled." -Resolution 'Create the folder, or set createMissingFolders to true.'))
            $state[$path] = 'Blocked'
            continue
        }
        $uri = if ($parent) { "v1.0/drives/$driveToken/root:/$(ConvertTo-M365TkPathSegment $parent):/children" } else { "v1.0/drives/$driveToken/root/children" }
        $name = ($path -split '/')[-1]
        $body = [ordered]@{ name = $name; folder = [ordered]@{}; '@microsoft.graph.conflictBehavior' = 'fail' }
        $Actions.Add((New-M365TkAction -ResourceKey "$Label/$path" -Operation CreateFolder -Tier ResourceCreate -Description "Create folder '$path' in $Label." -Method POST -Uri $uri -Body $body -Produces $itemRef -Rollback @{ method = 'DELETE'; uri = "v1.0/drives/$driveToken/items/{result.id}"; precondition = 'EmptyFolder' }))
        $state[$path] = 'Pending'
    }
    foreach ($folder in $folderList) {
        $path = ($folder.path.Trim('/') -split '/+' | Where-Object { $_ }) -join '/'
        if ($state[$path] -eq 'Blocked') { continue }
        $itemRef = "item|$DriveRef/$path"
        $itemToken = if ($Known.ContainsKey($itemRef)) { $Known[$itemRef].id } else { "{{$itemRef|id}}" }
        Add-M365TkGrantPlan -Label "$Label/$path" -PermissionsUri "v1.0/drives/$driveToken/items/$itemToken/permissions" -TargetExists ($state[$path] -eq 'Exists') -Grants $folder.applicationGrants -ApplicationIndex $ApplicationIndex -Known $Known -Actions $Actions -Findings $Findings
    }
}

function Get-M365TkColumnType {
    param($Column)
    foreach ($type in 'text', 'choice', 'dateTime', 'boolean', 'number') { if ($null -ne (Get-M365TkMember $Column $type)) { return $type } }
    'other'
}

function New-M365TkSitePlan {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan from reads; changes no system state.')]
    param([Parameter(Mandatory)][Collections.IDictionary]$Site, [Parameter(Mandatory)][hashtable]$ApplicationIndex, [Parameter(Mandatory)][hashtable]$Known)

    $key = $Site.key
    $label = "site:$key"
    $siteRef = "site|$key"
    $actions = [Collections.Generic.List[object]]::new()
    $findings = [Collections.Generic.List[object]]::new()
    $result = @{ Actions = $actions; Findings = $findings }

    $liveSite = Get-M365TkSiteByUrl -Url $Site.url
    if (-not $liveSite -and $Site.adoption -in 'AdoptExisting', 'ExternallyManaged') {
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "No site exists at $($Site.url)." -Resolution 'Correct the URL, or use adoption CreateIfMissing with a create block.'))
        return $result
    }
    if (-not $liveSite) {
        $create = $Site.create
        if ($create.kind -eq 'GroupTeamSite') {
            $groupFilter = New-M365TkFilter -Expression "mailNickname eq $(ConvertTo-M365TkODataString $create.mailNickname)"
            $group = @(Invoke-M365TkGraphRequest -Uri "v1.0/groups?$groupFilter&`$select=id,displayName,groupTypes" -All) | Select-Object -First 1
            if ($group) {
                $root = Get-M365TkGraphResource -Uri "v1.0/groups/$($group.id)/sites/root?`$select=id,webUrl"
                $message = if ($root) { "Group '$($create.mailNickname)' already exists with site $(Get-M365TkMember $root 'webUrl'), not $($Site.url)." } else { "Group '$($create.mailNickname)' already exists but its site is not provisioned yet." }
                $resolution = if ($root) { 'Set url to the group site URL and adoption to AdoptExisting.' } else { 'Wait for SharePoint to provision the group site, then plan again.' }
                $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message $message -Resolution $resolution))
                return $result
            }
            $body = [ordered]@{
                displayName     = $create.displayName
                description     = $(if ($create.description) { $create.description } else { $create.displayName })
                mailNickname    = $create.mailNickname
                mailEnabled     = $true
                securityEnabled = $false
                groupTypes      = @('Unified')
                visibility      = $(if ($create.visibility) { $create.visibility } else { 'Private' })
            }
            $owners = @($create.ownerUserPrincipalNames | Where-Object { $_ })
            if ($owners) {
                $endpoint = Get-M365TkGraphEndpoint
                $ownerIds = foreach ($upn in $owners) {
                    $user = Get-M365TkGraphResource -Uri "v1.0/users/$([uri]::EscapeDataString($upn))?`$select=id"
                    if (-not $user) {
                        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "Owner $upn was not found." -Resolution 'Correct ownerUserPrincipalNames.'))
                        continue
                    }
                    "$endpoint/v1.0/users/$($user.id)"
                }
                if (@($findings | Where-Object kind -eq 'Blocked').Count) { return $result }
                $body['owners@odata.bind'] = @($ownerIds | Sort-Object)
            }
            $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateGroupSite -Tier ResourceCreate -Description "Create Microsoft 365 group '$($create.mailNickname)' and its team site." -Method POST -Uri 'v1.0/groups' -Body $body -Produces $siteRef -Rollback @{ method = 'DELETE'; uri = 'v1.0/groups/{result.groupId}' }))
        }
        else {
            $body = [ordered]@{
                name                = $create.displayName
                webUrl              = $Site.url
                template            = $(if ($create.kind -eq 'CommunicationSite') { 'sitepagepublishing' } else { 'sts' })
                shareByEmailEnabled = $false
            }
            if ($create.description) { $body.description = $create.description }
            if ($create.locale) { $body.locale = $create.locale }
            $owner = @($create.ownerUserPrincipalNames | Where-Object { $_ }) | Select-Object -First 1
            if ($owner) { $body.ownerIdentityToResolve = [ordered]@{ email = $owner } }
            $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateSite -Tier ResourceCreate -Beta -Description "Create $($create.kind) $($Site.url) (Microsoft Graph beta)." -Method POST -Uri 'beta/sites' -Body $body -Produces $siteRef -Rollback @{ manual = "Microsoft Graph cannot delete sites. Delete $($Site.url) in the SharePoint admin center if it must be rolled back." }))
        }
    }
    else {
        $Known[$siteRef] = @{ id = "$($liveSite.id)"; webUrl = "$(Get-M365TkMember $liveSite 'webUrl')" }
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "Site $(Get-M365TkMember $liveSite 'webUrl') exists."))
    }

    $siteId = if ($liveSite) { "$($liveSite.id)" } else { "{{$siteRef|id}}" }
    Add-M365TkGrantPlan -Label $label -PermissionsUri "v1.0/sites/$siteId/permissions" -TargetExists ([bool]$liveSite) -Grants $Site.applicationGrants -ApplicationIndex $ApplicationIndex -Known $Known -Actions $actions -Findings $findings

    $lists = if ($liveSite) { @(Invoke-M365TkGraphRequest -Uri "v1.0/sites/$siteId/lists?`$select=id,displayName,name,list" -All) } else { @() }
    foreach ($library in @($Site.libraries | Where-Object { $_ })) {
        $libLabel = "$label/library:$($library.name)"
        $libRef = "$key/$($library.name)"
        $match = @($lists | Where-Object { "$(Get-M365TkMember $_ 'displayName')" -ieq $library.name })
        $existing = @($match | Where-Object { "$(Get-M365TkMember $_ 'list', 'template')" -eq 'documentLibrary' }) | Select-Object -First 1
        if ($match -and -not $existing) {
            $findings.Add((New-M365TkFinding -ResourceKey $libLabel -Kind Blocked -Message "A list named '$($library.name)' exists but is not a document library." -Resolution 'Rename the list or choose another library name.'))
            continue
        }
        $driveId = $null
        if ($existing) {
            $Known["list|$libRef"] = @{ id = "$($existing.id)" }
            $drive = Invoke-M365TkGraphRequest -Uri "v1.0/sites/$siteId/lists/$($existing.id)/drive?`$select=id"
            $driveId = "$($drive.id)"
            $Known["drive|$libRef"] = @{ id = $driveId }
            $findings.Add((New-M365TkFinding -ResourceKey $libLabel -Kind NoChange -Message "Library '$($library.name)' exists."))
        }
        else {
            $body = [ordered]@{ displayName = $library.name; list = [ordered]@{ template = 'documentLibrary' } }
            if ($library.description) { $body.description = $library.description }
            $actions.Add((New-M365TkAction -ResourceKey $libLabel -Operation CreateLibrary -Tier ResourceCreate -Description "Create document library '$($library.name)' in $($Site.url)." -Method POST -Uri "v1.0/sites/$siteId/lists" -Body $body -Produces "list|$libRef" -Rollback @{ method = 'DELETE'; uri = "v1.0/sites/$siteId/lists/{result.id}" }))
        }
        $listId = if ($existing) { "$($existing.id)" } else { "{{list|$libRef|id}}" }

        $columns = if ($existing) { @(Invoke-M365TkGraphRequest -Uri "v1.0/sites/$siteId/lists/$listId/columns" -All) } else { @() }
        foreach ($column in @($library.columns | Where-Object { $_ })) {
            $colLabel = "$libLabel/column:$($column.name)"
            $found = @($columns | Where-Object { "$(Get-M365TkMember $_ 'name')" -ieq $column.name }) | Select-Object -First 1
            if ($found) {
                $type = Get-M365TkColumnType -Column $found
                if ($type -ne $column.type) {
                    $findings.Add((New-M365TkFinding -ResourceKey $colLabel -Kind Drift -Message "Column '$($column.name)' is $type, desired $($column.type); column types are not changed automatically." -Resolution 'Use a new column name, or change the column deliberately.'))
                }
                elseif ($column.type -eq 'choice') {
                    $missing = @($column.choices | Where-Object { $_ -notin @(Get-M365TkMember $found 'choice', 'choices') })
                    $kind = if ($missing) { 'Drift' } else { 'NoChange' }
                    $message = if ($missing) { "Choice column '$($column.name)' lacks choice(s): $($missing -join ', ')." } else { "Column '$($column.name)' matches." }
                    $findings.Add((New-M365TkFinding -ResourceKey $colLabel -Kind $kind -Message $message))
                }
                else { $findings.Add((New-M365TkFinding -ResourceKey $colLabel -Kind NoChange -Message "Column '$($column.name)' matches.")) }
                continue
            }
            $facet = if ($column.type -eq 'choice') { [ordered]@{ choices = @($column.choices); displayAs = 'dropDownMenu' } } else { [ordered]@{} }
            $body = [ordered]@{ name = $column.name; displayName = $(if ($column.displayName) { $column.displayName } else { $column.name }); $column.type = $facet }
            $actions.Add((New-M365TkAction -ResourceKey $colLabel -Operation CreateColumn -Tier ResourceCreate -Description "Create $($column.type) column '$($column.name)' in library '$($library.name)'." -Method POST -Uri "v1.0/sites/$siteId/lists/$listId/columns" -Body $body -Rollback @{ method = 'DELETE'; uri = "v1.0/sites/$siteId/lists/$listId/columns/{result.id}" }))
        }

        Add-M365TkGrantPlan -Label $libLabel -PermissionsUri "v1.0/sites/$siteId/lists/$listId/permissions" -TargetExists ([bool]$existing) -Grants $library.applicationGrants -ApplicationIndex $ApplicationIndex -Known $Known -Actions $actions -Findings $findings
        Add-M365TkFolderPlan -Label $libLabel -DriveRef $libRef -DriveId $driveId -Folders $library.folders -ApplicationIndex $ApplicationIndex -Known $Known -Actions $actions -Findings $findings
    }
    $result
}

function New-M365TkOneDrivePlan {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan from reads; changes no system state.')]
    param([Parameter(Mandatory)][Collections.IDictionary]$OneDrive, [Parameter(Mandatory)][hashtable]$ApplicationIndex, [Parameter(Mandatory)][hashtable]$Known)
    $label = "onedrive:$($OneDrive.key)"
    $actions = [Collections.Generic.List[object]]::new()
    $findings = [Collections.Generic.List[object]]::new()
    $drive = Get-M365TkGraphResource -Uri "v1.0/users/$([uri]::EscapeDataString($OneDrive.userPrincipalName))/drive?`$select=id,driveType,webUrl"
    if (-not $drive) {
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "No OneDrive is provisioned for $($OneDrive.userPrincipalName), or the user does not exist." -Resolution 'Have the user sign in to OneDrive once, or pre-provision it as a SharePoint administrator (Request-SPOPersonalSite); Microsoft Graph cannot provision it.'))
        return @{ Actions = $actions; Findings = $findings }
    }
    $driveRef = "onedrive:$($OneDrive.key)"
    $Known["drive|$driveRef"] = @{ id = "$($drive.id)" }
    $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "OneDrive for $($OneDrive.userPrincipalName) exists."))
    Add-M365TkFolderPlan -Label $label -DriveRef $driveRef -DriveId "$($drive.id)" -Folders $OneDrive.folders -AllowCreate ([bool]$OneDrive.createMissingFolders) -ApplicationIndex $ApplicationIndex -Known $Known -Actions $actions -Findings $findings
    @{ Actions = $actions; Findings = $findings }
}
