# SPDX-License-Identifier: Apache-2.0
function New-M365ProvisioningPlan {
    <#
    .SYNOPSIS
    Read-only: compares the desired-state configuration with the tenant and returns an ordered, digest-bound plan.
    .DESCRIPTION
    Tenant binding must PASS first; otherwise PreconditionFailed is thrown and nothing else is read. The plan lists
    executable actions (each with an authorization tier) and findings (NoChange, Drift, Blocked, Warning). Its
    digest covers the tool version, tenant, configuration digest, discovered references, actions and findings, so
    any change in the tenant or the configuration produces a different digest. Approve a plan by its digest.
    .EXAMPLE
    $plan = New-M365ProvisioningPlan -Path .\config\tenant.json
    $plan.digest; $plan.actions | Format-Table id, tier, description
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Read-only: plans from tenant reads and changes no system state; the write gate refuses any write here.')]
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Configuration')][Collections.IDictionary]$Configuration
    )

    $config = if ($PSCmdlet.ParameterSetName -eq 'Path') { Import-M365ProvisioningConfiguration -Path $Path } else { $Configuration }
    if (-not $config.Contains('_meta')) { throw 'Pass a configuration returned by Import-M365ProvisioningConfiguration (InvalidConfiguration).' }

    $bindingArgs = @{ ExpectedTenantId = $config.tenant.tenantId }
    if ($config.tenant.verifiedDomain) { $bindingArgs.VerifiedDomain = $config.tenant.verifiedDomain }
    $binding = @(Test-M365TenantBinding @bindingArgs)
    if (@($binding | Where-Object status -eq 'FAIL').Count) {
        $ex = [InvalidOperationException]::new("Tenant binding failed (PreconditionFailed): $((@($binding | Where-Object status -eq 'FAIL') | ForEach-Object { $_.message }) -join ' ')")
        $ex.Data['Classification'] = 'PreconditionFailed'
        $ex.Data['Checks'] = $binding
        throw $ex
    }

    $warnDays = if ($config.settings -and $config.settings.credentialExpiryWarningDays) { [int]$config.settings.credentialExpiryWarningDays } else { 30 }
    $resourceCache = @{}
    $known = @{}
    $applicationIndex = @{}
    foreach ($app in @($config.applications | Where-Object { $_ })) { $applicationIndex[$app.key] = $app }
    $actions = [Collections.Generic.List[object]]::new()
    $findings = [Collections.Generic.List[object]]::new()
    $ownership = [Collections.Generic.List[object]]::new()

    foreach ($app in @($config.applications | Where-Object { $_ })) {
        $part = New-M365TkApplicationPlan -App $app -ResourceCache $resourceCache -CredentialWarningDays $warnDays
        if ($app.adoption -eq 'ExternallyManaged') { Set-M365TkExternallyManaged -Part $part }
        $ownership.Add($part.Ownership)
        foreach ($k in $part.Known.Keys) { $known[$k] = $part.Known[$k] }
        $part.Actions | ForEach-Object { $actions.Add($_) }
        $part.Findings | ForEach-Object { $findings.Add($_) }
    }
    foreach ($site in @($config.sites | Where-Object { $_ })) {
        $part = New-M365TkSitePlan -Site $site -ApplicationIndex $applicationIndex -Known $known
        $siteLabel = "site:$($site.key)"
        $siteBlocked = @($part.Findings | Where-Object { $_.kind -eq 'Blocked' -and $_.resourceKey -eq $siteLabel }).Count
        $ownership.Add($(if ($site.adoption -eq 'ExternallyManaged') { New-M365TkOwnership -ResourceKey $siteLabel -Ownership ExternallyManaged -Basis 'Declared ExternallyManaged: compared, never changed.' }
                elseif ($siteBlocked) { New-M365TkOwnership -ResourceKey $siteLabel -Ownership Unknown -Basis 'The site plan is blocked.' }
                elseif (@($part.Actions | Where-Object { $_.operation -like 'Create*Site' }).Count) { New-M365TkOwnership -ResourceKey $siteLabel -Ownership ToolkitCreated -Basis 'Created by this plan (CreateIfMissing).' }
                elseif ($site.adoption -eq 'AdoptExisting') { New-M365TkOwnership -ResourceKey $siteLabel -Ownership Adopted -Basis 'Declared AdoptExisting (sites carry no management tag).' }
                else { New-M365TkOwnership -ResourceKey $siteLabel -Ownership Unknown -Basis 'The site exists and is declared CreateIfMissing; who created it is not recorded.' }))
        if ($site.adoption -eq 'ExternallyManaged') { Set-M365TkExternallyManaged -Part $part }
        $part.Actions | ForEach-Object { $actions.Add($_) }
        $part.Findings | ForEach-Object { $findings.Add($_) }
    }
    foreach ($drive in @($config.oneDrive | Where-Object { $_ })) {
        $part = New-M365TkOneDrivePlan -OneDrive $drive -ApplicationIndex $applicationIndex -Known $known
        $part.Actions | ForEach-Object { $actions.Add($_) }
        $part.Findings | ForEach-Object { $findings.Add($_) }
    }

    # Grants that target an application blocked by its own plan cannot be applied either.
    $blockedApps = @($findings | Where-Object { $_.kind -eq 'Blocked' -and $_.resourceKey -like 'application:*' } | ForEach-Object { $_.resourceKey.Substring(12) } | Sort-Object -Unique)
    foreach ($appKey in $blockedApps) {
        $dependent = @($actions | Where-Object { (ConvertTo-M365TkJson -InputObject $_.body) -match [regex]::Escape("{{app|$appKey|") })
        foreach ($action in $dependent) {
            $null = $actions.Remove($action)
            $findings.Add((New-M365TkFinding -ResourceKey $action.resourceKey -Kind Blocked -Message "Not planned: '$($action.description)' depends on application '$appKey', which is blocked." -Resolution "Resolve the blocker on application '$appKey'."))
        }
    }

    for ($i = 0; $i -lt $actions.Count; $i++) { $actions[$i].id = 'A{0:D3}' -f ($i + 1) }
    $references = [ordered]@{}
    foreach ($k in @($known.Keys | Sort-Object)) { $references[$k] = $known[$k] }

    $core = [ordered]@{
        schemaVersion       = $script:M365TkSchemaVersion
        toolVersion         = $script:M365TkToolVersion
        tenantId            = "$($config.tenant.tenantId)".ToLowerInvariant()
        configurationDigest = $config._meta.digest
        references          = $references
        actions             = $actions.ToArray()
        findings            = $findings.ToArray()
        ownership           = $ownership.ToArray()
    }
    # (0.6.0) A configuration that declares incomplete coverage (a partial export) plans as Partial. The excluded
    # categories were not discovered: nothing about them is known, so nothing about them is planned, and the plan is
    # never applied. Coverage is inside the digest, so it cannot be dropped from an approved plan unnoticed.
    $coverage = $null
    if ($config.Contains('coverage') -and $config.coverage) {
        $coverage = [ordered]@{
            complete = $false
            excluded = @($config.coverage.excluded | ForEach-Object { [ordered]@{ category = "$($_.category)"; reason = "$($_.reason)" } })
        }
        $core.coverage = $coverage
    }
    $status = if (@($findings | Where-Object kind -eq 'Blocked').Count) { 'Blocked' } elseif ($coverage) { 'Partial' } elseif ($actions.Count) { 'ChangesPending' } else { 'NoChanges' }
    $byTier = [ordered]@{}
    foreach ($group in @($actions | Group-Object tier | Sort-Object Name)) { $byTier[$group.Name] = $group.Count }

    [pscustomobject][ordered]@{
        kind                = 'plan'
        schemaVersion       = $core.schemaVersion
        toolVersion         = $core.toolVersion
        tenantId            = $core.tenantId
        configurationDigest = $core.configurationDigest
        digest              = Get-M365TkDigest -InputObject $core
        status              = $status
        coverage            = $(if ($coverage) { $coverage } else { [ordered]@{ complete = $true; excluded = @() } })
        summary             = [ordered]@{
            actions  = $actions.Count
            byTier   = $byTier
            blocked  = @($findings | Where-Object kind -eq 'Blocked').Count
            drift    = @($findings | Where-Object kind -eq 'Drift').Count
            warnings = @($findings | Where-Object kind -eq 'Warning').Count
        }
        requiredPermissions = @(Get-M365TkScopeRequirementSet -Configuration $config -Actions $actions)
        tenantBinding       = $binding
        references          = $references
        actions             = $actions.ToArray()
        findings            = $findings.ToArray()
        ownership           = $ownership.ToArray()
        createdUtc          = [DateTime]::UtcNow.ToString('o')
    }
}
