# SPDX-License-Identifier: Apache-2.0
#requires -Version 7.4
<#
.SYNOPSIS
Primary orchestration entry point for M365.Provisioning. Emits one JSON envelope and a meaningful exit code.

.DESCRIPTION
Modes:
  Validate     Offline schema and semantic validation of -ConfigurationPath.
  Permissions  Offline: Graph permissions needed to plan and apply the configuration. With -TestSession, tests them.
  Discover     Read-only tenant discovery (organization, verified domains, session scopes).
  Plan         Read-only plan. Writes the plan to -OutputPath when given. Approve it by its digest.
  Drift        Read-only drift detection.
  Export       Read-only brownfield export of -ApplicationAppId / -SiteUrl to -OutputPath.
  Apply        Re-plans, then applies only with -Apply and -PlanDigest equal to the approved digest, plus the tier
               switches the plan needs (-AllowAdminConsent, -AllowPermissionGrant, -AllowBeta, -AllowAdoption).
  Rollback     Applies the rollback derived from -JournalPath, only with -Apply, -AllowDestructive and -PlanDigest
               equal to the approved rollback digest (shown by running Rollback without -Apply).

This script never connects on its own unless -Connect is given; then it calls Connect-MgGraph for -TenantId with the
scopes the mode needs (interactive sign-in by default).

Exit codes (stable contract, docs/integration-contract.md):
  0 Succeeded / NoChanges / WhatIf      4 ChangesPending or drift detected
  1 Unexpected error                     5 Blocked (plan has blocked findings)
  2 InvalidConfiguration                 6 AuthorizationRequired (missing -Apply, tier switch, or stale digest)
  3 PreconditionFailed (not connected,   7 PartiallyApplied or Failed apply (journal written)
    wrong tenant, missing permission)    8 AppliedUnverified (0.7.0): every write accepted, at least one could
                                           not be read back; journal written, do not re-apply or roll back on it

.EXAMPLE
./scripts/Invoke-M365Setup.ps1 -Mode Plan -ConfigurationPath ./config/tenant.json -OutputPath ./evidence/plan.json
./scripts/Invoke-M365Setup.ps1 -Mode Apply -ConfigurationPath ./config/tenant.json -PlanDigest <digest> -Apply -AllowPermissionGrant -JournalPath ./evidence/journal.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Validate', 'Permissions', 'Discover', 'Plan', 'Drift', 'Export', 'Apply', 'Rollback')][string]$Mode,
    [string]$ConfigurationPath,
    [string]$OutputPath,
    [string]$JournalPath,
    [ValidatePattern('^[0-9a-f]{64}$')][string]$PlanDigest,
    [ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$TenantId,
    [string[]]$ApplicationAppId = @(),
    [string[]]$SiteUrl = @(),
    [switch]$Apply,
    [switch]$AllowAdminConsent,
    [switch]$AllowPermissionGrant,
    [switch]$AllowBeta,
    [switch]$AllowAdoption,
    [switch]$AllowDestructive,
    [switch]$TestSession,
    [switch]$Connect,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
# A missing property or variable is an error here, as under a strict caller; the suite runs with it.
Set-StrictMode -Version Latest
$exitCodes = [ordered]@{
    Succeeded = 0; NoChanges = 0; WhatIf = 0; UnexpectedError = 1; InvalidConfiguration = 2; PreconditionFailed = 3
    ChangesPending = 4; DriftDetected = 4; Blocked = 5; AuthorizationRequired = 6; PartiallyApplied = 7; Failed = 7
    AppliedUnverified = 8
}
$started = [DateTime]::UtcNow.ToString('o')
$correlationId = [guid]::NewGuid().ToString()
$status = 'UnexpectedError'
$data = $null
$message = $null

function Write-SetupEnvelope {
    param([string]$Status, $Data, [string]$Message, [switch]$Quiet)
    $envelope = [ordered]@{
        schemaVersion = '2.0'
        tool          = 'M365.Provisioning'
        toolVersion   = "$((Get-Module M365.Provisioning).Version)"
        mode          = $Mode
        status        = $Status
        exitCode      = $exitCodes[$Status]
        correlationId = $correlationId
        startedUtc    = $started
        completedUtc  = [DateTime]::UtcNow.ToString('o')
        message       = $Message
        data          = $Data
    }
    $json = ConvertTo-Json -InputObject $envelope -Depth 50
    if ($OutputPath -and $Mode -notin 'Export') { Set-Content -LiteralPath $OutputPath -Value $json -Encoding utf8 }
    if (-not $Quiet) { $json }
}

try {
    Import-Module (Join-Path $PSScriptRoot '../src/M365.Provisioning/M365.Provisioning.psd1') -Force
    $needsConfig = $Mode -in 'Validate', 'Permissions', 'Plan', 'Drift', 'Apply'
    if ($needsConfig -and -not $ConfigurationPath) { throw [ArgumentException]::new("-ConfigurationPath is required for mode $Mode.") }

    if ($needsConfig) {
        $checks = @(Test-M365ProvisioningConfiguration -Path $ConfigurationPath)
        if (@($checks | Where-Object status -eq 'FAIL').Count) {
            $status = 'InvalidConfiguration'; $data = [ordered]@{ checks = $checks }
            $message = 'The configuration is invalid; see data.checks.'
            Write-SetupEnvelope -Status $status -Data $data -Message $message -Quiet:$Quiet
            exit $exitCodes[$status]
        }
        if ($Mode -eq 'Validate') {
            $status = 'Succeeded'; $data = [ordered]@{ checks = $checks }
            Write-SetupEnvelope -Status $status -Data $data -Message 'The configuration is valid.' -Quiet:$Quiet
            exit 0
        }
    }

    if ($Connect) {
        $connectTenant = if ($TenantId) { $TenantId } elseif ($ConfigurationPath) { (Get-Content -LiteralPath $ConfigurationPath -Raw | ConvertFrom-Json).tenant.tenantId } else { $null }
        if (-not $connectTenant) { throw [ArgumentException]::new('-Connect needs -TenantId or a configuration with tenant.tenantId.') }
        $scopes = @('User.Read')
        if ($ConfigurationPath) {
            $scopes += @(Get-M365ProvisioningRequiredScope -Path $ConfigurationPath -IncludeWrite:($Mode -eq 'Apply') | ForEach-Object { $_.anyOf[0] })
        }
        Connect-MgGraph -TenantId $connectTenant -Scopes ($scopes | Sort-Object -Unique) -NoWelcome
    }

    switch ($Mode) {
        'Permissions' {
            $data = [ordered]@{ requirements = @(Get-M365ProvisioningRequiredScope -Path $ConfigurationPath -IncludeWrite) }
            $status = 'Succeeded'
            if ($TestSession) {
                $data.session = @(Get-M365ProvisioningRequiredScope -Path $ConfigurationPath -IncludeWrite -TestSession)
                if (@($data.session | Where-Object { $_.status -in 'FAIL', 'NOT CHECKED' }).Count) { $status = 'PreconditionFailed'; $message = 'The session lacks required permissions.' }
            }
        }
        'Discover' {
            $data = Get-M365TenantDiscovery
            if ($TenantId) {
                $data = [ordered]@{ discovery = $data; tenantBinding = @(Test-M365TenantBinding -ExpectedTenantId $TenantId) }
                if (@($data.tenantBinding | Where-Object status -eq 'FAIL').Count) { $status = 'PreconditionFailed'; $message = 'The session is not bound to -TenantId.' }
                else { $status = 'Succeeded' }
            }
            else { $status = 'Succeeded' }
        }
        'Plan' {
            $data = New-M365ProvisioningPlan -Path $ConfigurationPath
            # (0.6.0) A Partial plan (partial-coverage export) is reported as Blocked: it is never applied.
            $status = if ($data.status -eq 'Partial') { 'Blocked' } else { $data.status }
            $message = "Plan digest $($data.digest): $($data.summary.actions) action(s), $($data.summary.blocked) blocked.$(if ($data.status -eq 'Partial') { ' Partial coverage: ' + (@($data.coverage.excluded | ForEach-Object { $_.category }) -join ', ') + ' not discovered; never applied.' })"
        }
        'Drift' {
            $data = Test-M365ProvisioningDrift -Path $ConfigurationPath
            $status = if ($data.plan.status -eq 'Blocked') { 'Blocked' } elseif ($data.driftDetected) { 'DriftDetected' } else { 'NoChanges' }
        }
        'Export' {
            if (-not $TenantId -or -not $OutputPath) { throw [ArgumentException]::new('Export needs -TenantId and -OutputPath.') }
            $config = Export-M365ProvisioningConfiguration -TenantId $TenantId -ApplicationAppId $ApplicationAppId -SiteUrl $SiteUrl -OutputPath $OutputPath
            $data = [ordered]@{ outputPath = $OutputPath; applications = @($config['applications'] | Where-Object { $_ }).Count; sites = @($config['sites'] | Where-Object { $_ }).Count }
            $status = 'Succeeded'
        }
        'Apply' {
            if (-not $PlanDigest) { throw [ArgumentException]::new('Apply needs -PlanDigest (the digest of the approved plan).') }
            $applyArgs = @{
                Path = $ConfigurationPath; ExpectedPlanDigest = $PlanDigest; Apply = $Apply
                AllowAdminConsent = $AllowAdminConsent; AllowPermissionGrant = $AllowPermissionGrant; AllowBeta = $AllowBeta
                AllowAdoption = $AllowAdoption
                Confirm = $false
            }
            if ($JournalPath) { $applyArgs.JournalPath = $JournalPath }
            $data = Invoke-M365ProvisioningPlan @applyArgs
            $status = $data.status
            $message = ($data.reasons -join ' ')
        }
        'Rollback' {
            if (-not $JournalPath) { throw [ArgumentException]::new('Rollback needs -JournalPath (the apply journal to undo).') }
            if (-not $PlanDigest) {
                $data = Get-M365ProvisioningRollbackPlan -JournalPath $JournalPath
                $status = if ($data.status -eq 'NoChanges') { 'NoChanges' } else { 'AuthorizationRequired' }
                $message = "Review the rollback plan, then rerun with -PlanDigest $($data.digest) -Apply -AllowDestructive."
            }
            else {
                $rollbackJournal = [IO.Path]::ChangeExtension($JournalPath, '.rollback.json')
                $data = Invoke-M365ProvisioningRollback -SourceJournalPath $JournalPath -ExpectedRollbackDigest $PlanDigest -Apply:$Apply -AllowDestructive:$AllowDestructive -JournalPath $rollbackJournal -Confirm:$false
                $status = $data.status
                $message = ($data.reasons -join ' ')
            }
        }
    }
}
catch {
    $classification = "$($_.Exception.Data['Classification'])"
    $text = "$($_.Exception.Message)"
    $status = if ($classification -eq 'PreconditionFailed' -or $text -match '\((NotConnected|PreconditionFailed)\)') { 'PreconditionFailed' }
    elseif ($text -match '\(InvalidConfiguration\)' -or $_.Exception -is [ArgumentException]) { 'InvalidConfiguration' }
    else { 'UnexpectedError' }
    $message = $text
    if ($_.Exception.Data['Checks']) { $data = [ordered]@{ checks = $_.Exception.Data['Checks'] } }
}

if (-not $exitCodes.Contains($status)) { $message = "Unrecognized status '$status'. $message"; $status = 'UnexpectedError' }
Write-SetupEnvelope -Status $status -Data $data -Message $message -Quiet:$Quiet
exit $exitCodes[$status]
