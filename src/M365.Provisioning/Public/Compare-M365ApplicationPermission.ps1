# SPDX-License-Identifier: Apache-2.0
function Compare-M365ApplicationPermission {
    <#
    .SYNOPSIS
    Read-only comparison of the permissions an Entra application requests (requiredResourceAccess) with the
    permissions actually granted to its service principal (app role assignments and delegated grants).
    .DESCRIPTION
    One row per permission, with status:
      Granted              requested and granted (application: app role assigned; delegated: tenant-wide consent)
      RequestedNotGranted  requested, not granted. Delegated rows report how many per-user grants exist instead
      GrantedNotRequested  granted, but not in requiredResourceAccess (often consent left over from an older version)
    Permission IDs are resolved to names through each resource's service principal in the tenant. When a name
    cannot be resolved, the ID is shown and 'resolved' is false. Per-user delegated grants are counted; user IDs
    are not returned. Secrets and credential values are never read.
    .OUTPUTS
    [pscustomobject] with application, servicePrincipalId, summary and rows; $null when no application has -AppId.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$AppId)

    $snapshot = Get-M365TkApplicationSnapshot -AppId $AppId
    if (-not $snapshot) { return $null }

    $byAppId = @{}
    $byObjectId = @{}
    $remember = {
        param($ServicePrincipal)
        if ($ServicePrincipal) { $byAppId["$(Get-M365TkMember $ServicePrincipal 'appId')".ToLowerInvariant()] = $ServicePrincipal; $byObjectId["$($ServicePrincipal.id)"] = $ServicePrincipal }
    }
    $select = '$select=id,appId,displayName,appRoles,oauth2PermissionScopes'
    $resourceByAppId = {
        param([string]$ResourceAppId)
        if (-not $byAppId.ContainsKey($ResourceAppId)) {
            $filter = New-M365TkFilter -Expression "appId eq $(ConvertTo-M365TkODataString $ResourceAppId)"
            $found = @(Invoke-M365TkGraphRequest -Uri "v1.0/servicePrincipals?$filter&$select" -All)
            if ($found.Count -eq 1) { & $remember $found[0] } else { $byAppId[$ResourceAppId] = $null }
        }
        $byAppId[$ResourceAppId]
    }
    $resourceByObjectId = {
        param([string]$ObjectId)
        if (-not $byObjectId.ContainsKey($ObjectId)) {
            $found = Get-M365TkGraphResource -Uri "v1.0/servicePrincipals/$([uri]::EscapeDataString($ObjectId))?$select"
            if ($found) { & $remember $found } else { $byObjectId[$ObjectId] = $null }
        }
        $byObjectId[$ObjectId]
    }
    $nameOf = {
        param($Resource, [string]$Id, [string]$Type)
        $catalog = if ($Type -eq 'Application') { @(Get-M365TkMember $Resource 'appRoles') } else { @(Get-M365TkMember $Resource 'oauth2PermissionScopes') }
        @($catalog | Where-Object { $_ -and "$($_.id)" -ieq $Id } | ForEach-Object { "$(Get-M365TkMember $_ 'value')" }) | Select-Object -First 1
    }

    # Keyed by resource appId, type and permission ID (lower case).
    $rows = [ordered]@{}
    $row = {
        param($Resource, [string]$ResourceAppId, [string]$Type, [string]$Id, [string]$Name)
        $key = "$ResourceAppId|$Type|$($Id.ToLowerInvariant())"
        if (-not $rows.Contains($key)) {
            $rows[$key] = [ordered]@{
                resourceAppId = $ResourceAppId; resourceDisplayName = $(if ($Resource) { "$(Get-M365TkMember $Resource 'displayName')" } else { $null })
                type = $Type; permission = $(if ($Name) { $Name } else { $Id }); permissionId = $Id.ToLowerInvariant(); resolved = [bool]$Name
                requested = $false; granted = $false; perUserGrants = 0
            }
        }
        $rows[$key]
    }

    foreach ($entry in @($snapshot.application.requiredResourceAccess)) {
        $resource = & $resourceByAppId $entry.resourceAppId
        foreach ($access in @($entry.resourceAccess)) {
            $type = if ($access.type -eq 'Role') { 'Application' } else { 'Delegated' }
            $name = if ($resource) { & $nameOf $resource $access.id $type } else { $null }
            (& $row $resource $entry.resourceAppId $type $access.id $name).requested = $true
        }
    }
    foreach ($assignment in @($snapshot.appRoleAssignments)) {
        $resource = & $resourceByObjectId $assignment.resourceId
        $resourceAppId = if ($resource) { "$(Get-M365TkMember $resource 'appId')".ToLowerInvariant() } else { "unknown:$($assignment.resourceId)" }
        $name = if ($resource) { & $nameOf $resource $assignment.appRoleId 'Application' } else { $null }
        (& $row $resource $resourceAppId 'Application' $assignment.appRoleId $name).granted = $true
    }
    foreach ($grant in @($snapshot.delegatedPermissionGrants)) {
        $resource = & $resourceByObjectId $grant.resourceId
        $resourceAppId = if ($resource) { "$(Get-M365TkMember $resource 'appId')".ToLowerInvariant() } else { "unknown:$($grant.resourceId)" }
        foreach ($scope in @($grant.scopes)) {
            $match = if ($resource) { @(Get-M365TkMember $resource 'oauth2PermissionScopes' | Where-Object { $_ -and "$(Get-M365TkMember $_ 'value')" -ceq $scope }) | Select-Object -First 1 } else { $null }
            $id = if ($match) { "$($match.id)" } else { "name:$scope" }
            $target = & $row $resource $resourceAppId 'Delegated' $id $scope
            if (-not $match) { $target.resolved = $false }
            if ($grant.consentType -eq 'AllPrincipals') { $target.granted = $true } else { $target.perUserGrants++ }
        }
    }
    # A delegated row may be keyed by ID (requested) and by name (granted, unresolved): both stay visible.

    $result = @(foreach ($r in $rows.Values) {
            $r.status = if ($r.requested -and $r.granted) { 'Granted' } elseif ($r.requested) { 'RequestedNotGranted' } else { 'GrantedNotRequested' }
            [pscustomobject]$r
        }) | Sort-Object resourceAppId, type, permission

    $count = { param($Status) @($result | Where-Object status -eq $Status).Count }
    [pscustomobject][ordered]@{
        application        = [pscustomobject][ordered]@{ appId = $snapshot.application.appId; displayName = $snapshot.application.displayName }
        servicePrincipalId = $(if ($snapshot.servicePrincipal) { $snapshot.servicePrincipal.id } else { $null })
        summary            = [pscustomobject][ordered]@{
            granted = & $count 'Granted'; requestedNotGranted = & $count 'RequestedNotGranted'; grantedNotRequested = & $count 'GrantedNotRequested'
            unresolved = @($result | Where-Object { -not $_.resolved }).Count
        }
        rows               = @($result)
    }
}
