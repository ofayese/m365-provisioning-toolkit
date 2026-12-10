function Get-M365ProvisioningRollbackPlan {
    <#
    .SYNOPSIS
    Derives a rollback plan from an apply journal. Read-only; does not contact Microsoft 365.
    .DESCRIPTION
    Only resources the journal records as created or changed by this toolkit are considered; adopted resources that
    were not changed are never touched. Actions run in reverse order. Each restores the previous value (PATCH) or
    deletes what was created (DELETE). Folder deletes carry an EmptyFolder precondition. Steps Graph cannot perform
    (for example, deleting a site created through POST /sites) are listed under 'manual'.
    The digest binds an approval to exactly these actions.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$JournalPath,
        [Parameter(Mandatory, ParameterSetName = 'Journal')]$Journal
    )
    if ($PSCmdlet.ParameterSetName -eq 'Path') {
        if (-not (Test-Path -LiteralPath $JournalPath -PathType Leaf)) { throw "Journal not found: $JournalPath" }
        $Journal = Get-Content -LiteralPath $JournalPath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -Depth 50
    }
    if ("$($Journal.kind)" -ne 'journal' -or -not $Journal.tenantId) { throw 'The input is not an M365.Provisioning apply journal (InvalidJournal).' }

    $actions = [Collections.Generic.List[object]]::new()
    $manual = [Collections.Generic.List[object]]::new()
    $entries = @($Journal.entries | Where-Object { $_ -and $_.rollback })
    [array]::Reverse($entries)
    foreach ($entry in $entries) {
        $rollback = $entry.rollback
        if ($rollback.manual -and -not $rollback.method) {
            $manual.Add([pscustomobject][ordered]@{ actionId = $entry.actionId; resourceKey = $entry.resourceKey; instruction = $rollback.manual })
            continue
        }
        $verb = if ($rollback.method -eq 'DELETE') { 'Delete' } else { 'Restore' }
        $action = New-M365TkAction -ResourceKey $entry.resourceKey -Operation "Rollback$($entry.operation)" -Tier Destructive -Description "$verb the result of $($entry.actionId) ($($entry.description))" -Method $rollback.method -Uri $rollback.uri -Body $rollback.body
        $action | Add-Member -NotePropertyName precondition -NotePropertyValue $rollback.precondition
        $action | Add-Member -NotePropertyName sourceActionId -NotePropertyValue $entry.actionId
        $actions.Add($action)
    }
    for ($i = 0; $i -lt $actions.Count; $i++) { $actions[$i].id = 'R{0:D3}' -f ($i + 1) }

    $core = [ordered]@{
        schemaVersion        = $script:M365TkSchemaVersion
        toolVersion          = $script:M365TkToolVersion
        tenantId             = "$($Journal.tenantId)".ToLowerInvariant()
        journalCorrelationId = "$($Journal.correlationId)"
        actions              = $actions.ToArray()
        manual               = $manual.ToArray()
    }
    [pscustomobject][ordered]@{
        kind                 = 'rollbackPlan'
        schemaVersion        = $core.schemaVersion
        toolVersion          = $core.toolVersion
        tenantId             = $core.tenantId
        journalCorrelationId = $core.journalCorrelationId
        digest               = Get-M365TkDigest -InputObject $core
        status               = $(if ($actions.Count) { 'ChangesPending' } else { 'NoChanges' })
        requiredPermissions  = @(Get-M365TkScopeRequirementSet -Actions $actions)
        actions              = $actions.ToArray()
        manual               = $manual.ToArray()
    }
}

function Invoke-M365ProvisioningRollback {
    <#
    .SYNOPSIS
    Applies an approved rollback plan derived from a journal. Requires -Apply, -AllowDestructive and the digest.
    .DESCRIPTION
    Tenant binding is re-checked against the journal's tenant before anything is read or written. Group deletes are
    soft deletes (restorable for 30 days); list, column, permission and folder deletes are not. A folder is deleted
    only if it is still empty. The rollback journal is written to -JournalPath on every outcome.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Passes $PSCmdlet to Invoke-M365TkActionSet, which calls ShouldProcess for every action.')]
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$SourceJournalPath,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}$')][string]$ExpectedRollbackDigest,
        [switch]$Apply,
        [switch]$AllowDestructive,
        [string]$JournalPath
    )
    $correlationId = [guid]::NewGuid().ToString()
    $started = [DateTime]::UtcNow.ToString('o')
    $rollbackPlan = Get-M365ProvisioningRollbackPlan -JournalPath $SourceJournalPath
    $reasons = [Collections.Generic.List[string]]::new()
    $checks = [Collections.Generic.List[object]]::new()
    $status = $null

    foreach ($check in @(Test-M365TenantBinding -ExpectedTenantId $rollbackPlan.tenantId)) { $checks.Add($check) }
    if (@($checks | Where-Object status -eq 'FAIL').Count) { $status = 'PreconditionFailed'; $reasons.Add('Tenant binding failed for the journal tenant.') }
    elseif ($rollbackPlan.digest -ne $ExpectedRollbackDigest) { $status = 'AuthorizationRequired'; $reasons.Add("StalePlan: the rollback digest is $($rollbackPlan.digest).") }
    elseif (-not $rollbackPlan.actions.Count) { $status = 'NoChanges' }
    else {
        if (-not $AllowDestructive) { $reasons.Add('Rollback actions are Destructive and require -AllowDestructive.') }
        if (-not $Apply -and -not $WhatIfPreference) { $reasons.Add('ApplyNotRequested: pass -Apply to change the tenant, or -WhatIf to preview.') }
        if ($reasons.Count) { $status = 'AuthorizationRequired' }
        else {
            $session = Get-M365TkGraphContext
            foreach ($check in @(Test-M365TkSessionScope -Requirements $rollbackPlan.requiredPermissions -SessionScopes $session.scopes)) { $checks.Add($check) }
            if (@($checks | Where-Object { $_.status -in 'FAIL', 'NOT CHECKED' }).Count) { $status = 'PreconditionFailed'; $reasons.Add('The Graph session lacks a required permission; see checks.') }
        }
    }

    $journal = @()
    if (-not $status) {
        $script:M365TkWriteGate = if ($WhatIfPreference) { $null } else { @{ correlationId = $correlationId } }
        try { $journal = Invoke-M365TkActionSet -Actions $rollbackPlan.actions -Context @{} -Cmdlet $PSCmdlet }
        finally { $script:M365TkWriteGate = $null }
        $status = Get-M365TkRunStatus -Journal $journal
    }
    $verificationSummary = Get-M365TkVerificationSummary -Journal $journal -Reasons $reasons
    $result = [pscustomobject][ordered]@{
        kind           = 'rollbackJournal'
        schemaVersion  = $script:M365TkSchemaVersion
        toolVersion    = $script:M365TkToolVersion
        correlationId  = $correlationId
        tenantId       = $rollbackPlan.tenantId
        rollbackDigest = $rollbackPlan.digest
        status         = $status
        reasons        = $reasons.ToArray()
        verificationSummary = $verificationSummary
        checks         = $checks.ToArray()
        startedUtc     = $started
        completedUtc   = [DateTime]::UtcNow.ToString('o')
        entries        = @($journal)
        manual         = $rollbackPlan.manual
    }
    Write-M365TkJournal -Document $result -Path $JournalPath
    $result
}
