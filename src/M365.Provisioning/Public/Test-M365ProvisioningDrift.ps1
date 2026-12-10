# SPDX-License-Identifier: Apache-2.0
function Test-M365ProvisioningDrift {
    <#
    .SYNOPSIS
    Read-only drift detection: plans the configuration and reports whether the tenant differs from it.
    .DESCRIPTION
    driftDetected is true when the plan has any action (something is missing or below the desired state), or any
    Drift or Blocked finding (something differs in a way the toolkit reports but does not change).
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Configuration')][Collections.IDictionary]$Configuration
    )
    $plan = if ($PSCmdlet.ParameterSetName -eq 'Path') { New-M365ProvisioningPlan -Path $Path } else { New-M365ProvisioningPlan -Configuration $Configuration }
    $driftFindings = @($plan.findings | Where-Object { $_.kind -in 'Drift', 'Blocked' })
    [pscustomobject][ordered]@{
        kind          = 'drift'
        driftDetected = [bool]($plan.actions.Count -or $driftFindings.Count)
        missing       = $plan.actions.Count
        differing     = $driftFindings.Count
        plan          = $plan
    }
}

function Get-M365ProvisioningRequiredScope {
    <#
    .SYNOPSIS
    Lists the Microsoft Graph permissions an operator session needs: to read a configuration (offline, from the
    configuration alone) or to apply a plan (from its actions). Optionally tests the current session.
    .EXAMPLE
    Get-M365ProvisioningRequiredScope -Path .\config\tenant.json -IncludeWrite | Format-Table
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Plan')]$Plan,
        [Parameter(ParameterSetName = 'Path')][switch]$IncludeWrite,
        [switch]$TestSession
    )
    $requirements = if ($PSCmdlet.ParameterSetName -eq 'Plan') { @($Plan.requiredPermissions) }
    else {
        $config = Import-M365ProvisioningConfiguration -Path $Path
        $hypothetical = @()
        if ($IncludeWrite) {
            # Every write the configuration could need, without contacting the tenant.
            $operations = [Collections.Generic.List[string]]::new()
            foreach ($app in @($config.applications | Where-Object { $_ })) {
                $operations.AddRange([string[]]@('CreateApplication', 'CreateServicePrincipal'))
                if (Get-M365TkMember $app 'adminConsent', 'application') { $operations.Add('GrantApplicationPermission') }
                if (Get-M365TkMember $app 'adminConsent', 'delegated') { $operations.Add('CreateDelegatedPermissionGrant') }
            }
            foreach ($site in @($config.sites | Where-Object { $_ })) {
                if ((Get-M365TkMember $site 'create', 'kind') -eq 'GroupTeamSite') { $operations.Add('CreateGroupSite') } elseif (Get-M365TkMember $site 'create') { $operations.Add('CreateSite') }
                if (Get-M365TkMember $site 'libraries') { $operations.Add('CreateLibrary') }
                if (Get-M365TkMember $site 'libraries', 'columns') { $operations.Add('CreateColumn') }
                if (Get-M365TkMember $site 'libraries', 'folders') { $operations.Add('CreateFolder') }
            }
            if (@($config.oneDrive | Where-Object { $_ -and (Get-M365TkMember $_ 'createMissingFolders') }).Count) { $operations.Add('CreateFolder') }
            $hasGrants = @(Get-M365TkMember $config 'sites', 'applicationGrants') + @(Get-M365TkMember $config 'sites', 'libraries', 'applicationGrants') + @(Get-M365TkMember $config 'sites', 'libraries', 'folders', 'applicationGrants') + @(Get-M365TkMember $config 'oneDrive', 'folders', 'applicationGrants') | Where-Object { $_ }
            if ($hasGrants) { $operations.Add('CreateApplicationGrant') }
            $hypothetical = @($operations | Select-Object -Unique | ForEach-Object { [pscustomobject]@{ operation = $_ } })
        }
        @(Get-M365TkScopeRequirementSet -Configuration $config -Actions $hypothetical)
    }
    if (-not $TestSession) { return $requirements }
    $session = Get-M365TkGraphContext
    Test-M365TkSessionScope -Requirements $requirements -SessionScopes $session.scopes
}
