# SPDX-License-Identifier: Apache-2.0
function Export-M365ProvisioningConfiguration {
    <#
    .SYNOPSIS
    Brownfield adoption: reads existing applications and sites and writes an equivalent desired-state configuration
    (schema 1.0) that adopts them as they are. Read-only.
    .DESCRIPTION
    (0.7.0) Export is discovery, not adoption: everything exports with adoption ExternallyManaged, which a plan
    compares but never changes. To manage an exported resource, change its adoption to AdoptExisting deliberately.
    Applications export with adoption ExternallyManaged, their permissions by name, redirect URIs and the admin consent
    that is already fully granted. Sites export with adoption ExternallyManaged, their visible document libraries,
    custom columns and application grants. Planning the exported file against the same tenant yields no change
    except the management tag added to each adopted application. The result is validated against the schema
    before it is returned or written; an export that does not validate is a defect and throws.
    .EXAMPLE
    Export-M365ProvisioningConfiguration -TenantId $tid -ApplicationAppId $appId -SiteUrl https://contoso.sharepoint.com/sites/hr -OutputPath .\config\adopted.json
    #>
    [CmdletBinding()]
    [OutputType([Collections.IDictionary])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$TenantId,
        [ValidatePattern('^[0-9a-fA-F-]{36}$')][string[]]$ApplicationAppId = @(),
        [string[]]$SiteUrl = @(),
        [string]$OutputPath,
        # (0.6.0) Categories deliberately not discovered, each with its reason (for example sites when the session
        # cannot read them). The export then carries coverage.complete = false: its plan is Partial and is never
        # applied. A category named here must not also be requested.
        [Collections.IDictionary]$ExcludedCategory
    )
    if ($ExcludedCategory) {
        foreach ($category in @($ExcludedCategory.Keys)) {
            if ($category -notin 'applications', 'sites', 'oneDrive') { throw "Unknown excluded category '$category' (InvalidArgument)." }
            if (($category -eq 'applications' -and $ApplicationAppId) -or ($category -eq 'sites' -and $SiteUrl)) { throw "Category '$category' is both excluded and requested (InvalidArgument)." }
        }
    }

    $binding = @(Test-M365TenantBinding -ExpectedTenantId $TenantId)
    if (@($binding | Where-Object status -eq 'FAIL').Count) { throw "Tenant binding failed (PreconditionFailed): $((@($binding | Where-Object status -eq 'FAIL') | ForEach-Object { $_.message }) -join ' ')" }

    $usedKeys = @{}
    $newKey = {
        param([string]$Name)
        $base = ($Name.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
        if (-not $base) { $base = 'item' }
        $base = $base.Substring(0, [Math]::Min(56, $base.Length)).Trim('-')
        $candidate = $base
        for ($n = 2; $usedKeys.ContainsKey($candidate); $n++) { $candidate = "$base-$n" }
        $usedKeys[$candidate] = $true
        $candidate
    }

    $cache = @{}
    $applications = foreach ($appId in $ApplicationAppId) {
        $snapshot = Get-M365TkApplicationSnapshot -AppId $appId
        if (-not $snapshot) { throw "No application with appId $appId exists (NotFound)." }
        $app = $snapshot.application
        $tagKey = @($app.tags | Where-Object { $_.StartsWith($script:M365TkTagPrefix) } | ForEach-Object { $_.Substring($script:M365TkTagPrefix.Length) }) | Select-Object -First 1
        $key = if ($tagKey -and -not $usedKeys.ContainsKey($tagKey)) { $usedKeys[$tagKey] = $true; $tagKey } else { & $newKey $app.displayName }
        $access = [Collections.Generic.List[object]]::new()
        $allRolesGranted = $true
        $allScopesGranted = $true
        $hasRoles = $false
        $hasScopes = $false
        foreach ($entry in $app.requiredResourceAccess) {
            $resourceSp = Get-M365TkResourceServicePrincipal -AppId $entry.resourceAppId -Cache $cache
            $alias = @($script:M365TkWellKnownResource.Keys | Where-Object { $script:M365TkWellKnownResource[$_] -eq $entry.resourceAppId }) | Select-Object -First 1
            $item = [ordered]@{ resource = $(if ($alias) { $alias } else { $entry.resourceAppId }) }
            $delegated = [Collections.Generic.List[string]]::new()
            $roles = [Collections.Generic.List[string]]::new()
            foreach ($permission in $entry.resourceAccess) {
                $type = if ($permission.type -eq 'Role') { 'Role' } else { 'Scope' }
                $resolved = if ($resourceSp) { Resolve-M365TkPermission -ResourceServicePrincipal $resourceSp -Name $permission.id -Type $type } else { $null }
                $name = if ($resolved) { $resolved.value } else { $permission.id }
                if ($type -eq 'Role') {
                    $roles.Add($name); $hasRoles = $true
                    if (-not ($resourceSp -and @($snapshot.appRoleAssignments | Where-Object { $_.resourceId -eq $resourceSp.id -and $_.appRoleId -ieq $permission.id }).Count)) { $allRolesGranted = $false }
                }
                else {
                    $delegated.Add($name); $hasScopes = $true
                    $grant = if ($resourceSp) { @($snapshot.delegatedPermissionGrants | Where-Object { $_.resourceId -eq $resourceSp.id -and $_.consentType -eq 'AllPrincipals' }) | Select-Object -First 1 }
                    if (-not ($grant -and $name -in $grant.scopes)) { $allScopesGranted = $false }
                }
            }
            if ($delegated.Count) { $item.delegated = @($delegated | Sort-Object -Unique) }
            if ($roles.Count) { $item.application = @($roles | Sort-Object -Unique) }
            $access.Add($item)
        }
        $exported = [ordered]@{ key = $key; displayName = $app.displayName; adoption = 'ExternallyManaged'; appId = $app.appId }
        if ($app.signInAudience -in 'AzureADMyOrg', 'AzureADMultipleOrgs') { $exported.signInAudience = $app.signInAudience }
        if ($app.publicClientRedirectUris) { $exported.publicClientRedirectUris = @($app.publicClientRedirectUris) }
        $webUris = @($app.webRedirectUris | Where-Object { $_ -like 'https://*' })
        if ($webUris) { $exported.webRedirectUris = $webUris }
        if ($access.Count) { $exported.requiredResourceAccess = $access.ToArray() }
        $consent = [ordered]@{}
        if ($hasRoles -and $allRolesGranted) { $consent.application = $true }
        if ($hasScopes -and $allScopesGranted) { $consent.delegated = $true }
        if ($consent.Count) { $exported.adminConsent = $consent }
        $exported
    }

    $toGrant = {
        param($Grants)
        @($Grants | Where-Object { $_ } | Sort-Object AppId | ForEach-Object {
                $self = $_
                $match = @($applications | Where-Object { "$($_.appId)" -ieq $self.AppId }) | Select-Object -First 1
                if ($match) { [ordered]@{ applicationKey = $match.key; roles = @($self.Roles | Sort-Object { $script:M365TkRoleRank[$_] }) } }
                else { [ordered]@{ appId = $self.AppId; displayName = $(if ($self.DisplayName) { $self.DisplayName } else { $self.AppId }); roles = @($self.Roles | Sort-Object { $script:M365TkRoleRank[$_] }) } }
            })
    }

    $sites = foreach ($url in $SiteUrl) {
        $state = Get-M365SiteState -Url $url
        if (-not $state) { throw "No site exists at $url (NotFound)." }
        $exported = [ordered]@{ key = & $newKey (($url.TrimEnd('/') -split '/')[-1]); url = $url.TrimEnd('/'); adoption = 'ExternallyManaged' }
        $siteGrants = @(& $toGrant @($state.applicationGrants | ForEach-Object { [pscustomobject]@{ AppId = $_.appId; DisplayName = $_.displayName; Roles = $_.roles } }))
        if ($siteGrants.Count) { $exported.applicationGrants = $siteGrants }
        $libraries = foreach ($library in $state.libraries) {
            $item = [ordered]@{ name = $library.name }
            $columns = @($library.columns | Where-Object { $_.type -ne 'other' -and $_.name -match '^[A-Za-z][A-Za-z0-9_]{0,63}$' } | ForEach-Object {
                    $column = [ordered]@{ name = $_.name; type = $_.type }
                    if ($_.type -eq 'choice' -and $_.choices) { $column.choices = @($_.choices) }
                    $column
                } | Where-Object { $_.type -ne 'choice' -or $_.choices })
            if ($columns.Count) { $item.columns = $columns }
            $grants = @(& $toGrant @($library.applicationGrants | ForEach-Object { [pscustomobject]@{ AppId = $_.appId; DisplayName = $_.displayName; Roles = $_.roles } }))
            if ($grants.Count) { $item.applicationGrants = $grants }
            $item
        }
        if ($libraries) { $exported.libraries = @($libraries) }
        $exported
    }

    $config = [ordered]@{
        schemaVersion = $script:M365TkSchemaVersion
        description   = "Exported by M365.Provisioning $script:M365TkToolVersion on $([DateTime]::UtcNow.ToString('yyyy-MM-dd')) for brownfield adoption."
        tenant        = [ordered]@{ tenantId = $TenantId.ToLowerInvariant() }
    }
    if ($ExcludedCategory -and $ExcludedCategory.Count) {
        $config.coverage = [ordered]@{
            complete = $false
            excluded = @($ExcludedCategory.Keys | Sort-Object | ForEach-Object { [ordered]@{ category = "$_"; reason = "$($ExcludedCategory[$_])" } })
        }
    }
    if ($applications) { $config.applications = @($applications) }
    if ($sites) { $config.sites = @($sites) }

    $json = ConvertTo-Json -InputObject $config -Depth 50
    $failed = @(Test-M365ProvisioningConfiguration -Json $json | Where-Object status -eq 'FAIL')
    if ($failed) { throw "The exported configuration does not validate (ExportDefect): $(($failed | ForEach-Object { $_.message }) -join ' ')" }
    if ($OutputPath) { Set-Content -LiteralPath $OutputPath -Value $json -Encoding utf8 }
    $config
}
