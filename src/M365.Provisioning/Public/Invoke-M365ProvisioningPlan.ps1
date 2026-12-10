# SPDX-License-Identifier: Apache-2.0
function Invoke-M365ProvisioningPlan {
    <#
    .SYNOPSIS
    Applies an approved plan. The tenant is changed only with -Apply, a matching -ExpectedPlanDigest, and the
    switch each action tier requires.
    .DESCRIPTION
    The plan is rebuilt from the configuration and the tenant's current state (tenant binding included). If its
    digest differs from -ExpectedPlanDigest, the approval is stale and nothing is written. Blocked findings, missing
    session permissions, or a missing tier switch also stop the run before any write:
      AdminConsent    -> -AllowAdminConsent       PermissionGrant -> -AllowPermissionGrant
      beta endpoints  -> -AllowBeta               Destructive     -> never (use Invoke-M365ProvisioningRollback)
      Adoption        -> -AllowAdoption (0.7.0: adds the management tag to an existing resource declared AdoptExisting)
    Actions run in plan order with ShouldProcess; the first failure stops the run. The journal (written to
    -JournalPath on every outcome) records each action with the resolved request needed to roll it back.
    .EXAMPLE
    $plan = New-M365ProvisioningPlan -Path .\config\tenant.json
    Invoke-M365ProvisioningPlan -Path .\config\tenant.json -ExpectedPlanDigest $plan.digest -Apply -JournalPath .\evidence\journal.json
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Configuration')][Collections.IDictionary]$Configuration,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$ExpectedPlanDigest,
        [switch]$Apply,
        [switch]$AllowAdminConsent,
        [switch]$AllowPermissionGrant,
        [switch]$AllowBeta,
        [switch]$AllowAdoption,
        [string]$JournalPath
    )

    $correlationId = [guid]::NewGuid().ToString()
    $started = [DateTime]::UtcNow.ToString('o')
    $config = if ($PSCmdlet.ParameterSetName -eq 'Path') { Import-M365ProvisioningConfiguration -Path $Path } else { $Configuration }
    $plan = New-M365ProvisioningPlan -Configuration $config

    $reasons = [Collections.Generic.List[string]]::new()
    $checks = [Collections.Generic.List[object]]::new()
    $status = $null
    if ($plan.digest -ne $ExpectedPlanDigest) {
        $status = 'AuthorizationRequired'
        $reasons.Add("StalePlan: the current plan digest is $($plan.digest); the approved digest was $ExpectedPlanDigest. Review the new plan and approve its digest.")
    }
    elseif ($plan.status -eq 'Blocked') {
        $status = 'Blocked'
        $reasons.Add('The plan has blocked findings; nothing is applied until they are resolved.')
    }
    elseif ($plan.status -eq 'Partial' -or ($plan.coverage -and $plan.coverage.complete -eq $false)) {
        # (0.6.0) Never applied, whatever switches are passed: the excluded categories were not discovered.
        $status = 'Blocked'
        $reasons.Add("PartialCoverage: the configuration declares incomplete discovery ($(@($plan.coverage.excluded | ForEach-Object { $_.category }) -join ', ') not discovered). A partial plan is never applied.")
    }
    elseif ($plan.status -eq 'NoChanges') {
        $status = 'NoChanges'
    }
    else {
        $tiers = @($plan.actions | ForEach-Object { $_.tier } | Sort-Object -Unique)
        if ('AdminConsent' -in $tiers -and -not $AllowAdminConsent) { $reasons.Add('AdminConsent actions require -AllowAdminConsent.') }
        if ('PermissionGrant' -in $tiers -and -not $AllowPermissionGrant) { $reasons.Add('PermissionGrant actions require -AllowPermissionGrant.') }
        if ('Destructive' -in $tiers) { $reasons.Add('Destructive actions are never applied from a plan.') }
        if ('Adoption' -in $tiers -and -not $AllowAdoption) { $reasons.Add('Adoption actions (management tag on an existing resource) require -AllowAdoption.') }
        if (@($plan.actions | Where-Object beta).Count -and -not $AllowBeta) { $reasons.Add('Actions on Microsoft Graph beta endpoints require -AllowBeta.') }
        if (-not $Apply -and -not $WhatIfPreference) { $reasons.Add('ApplyNotRequested: pass -Apply to change the tenant, or -WhatIf to preview.') }
        if ($reasons.Count) { $status = 'AuthorizationRequired' }
        else {
            $session = Get-M365TkGraphContext
            foreach ($check in @(Test-M365TkSessionScope -Requirements $plan.requiredPermissions -SessionScopes $session.scopes)) { $checks.Add($check) }
            if (@($checks | Where-Object { $_.status -in 'FAIL', 'NOT CHECKED' }).Count) {
                $status = 'PreconditionFailed'
                $reasons.Add('The Graph session lacks a required permission; see checks.')
            }
        }
    }

    $journal = @()
    if (-not $status) {
        $context = @{}
        foreach ($k in $plan.references.Keys) { $context[$k] = ConvertTo-M365TkHashtable -InputObject $plan.references[$k] }
        $script:M365TkWriteGate = if ($WhatIfPreference) { $null } else { @{ correlationId = $correlationId } }
        try { $journal = Invoke-M365TkActionSet -Actions $plan.actions -Context $context -Cmdlet $PSCmdlet }
        finally { $script:M365TkWriteGate = $null }
        $status = Get-M365TkRunStatus -Journal $journal
    }
    $verificationSummary = Get-M365TkVerificationSummary -Journal $journal -Reasons $reasons
    $status = Resolve-M365TkVerifiedRunStatus -Status $status -Summary $verificationSummary -Reasons $reasons

    $result = [pscustomobject][ordered]@{
        kind          = 'journal'
        schemaVersion = $script:M365TkSchemaVersion
        toolVersion   = $script:M365TkToolVersion
        correlationId = $correlationId
        tenantId      = $plan.tenantId
        planDigest    = $plan.digest
        status        = $status
        reasons       = $reasons.ToArray()
        verificationSummary = $verificationSummary
        checks        = $checks.ToArray()
        startedUtc    = $started
        completedUtc  = [DateTime]::UtcNow.ToString('o')
        entries       = @($journal)
        plan          = $plan
    }
    Write-M365TkJournal -Document $result -Path $JournalPath
    $result
}
