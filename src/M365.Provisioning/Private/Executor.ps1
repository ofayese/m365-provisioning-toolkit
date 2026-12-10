# SPDX-License-Identifier: Apache-2.0
# Executes planned actions in order. Writes are possible only while $script:M365TkWriteGate is set by an
# authorized apply or rollback. The first failure stops the run; later actions are recorded as NotRun.

$script:M365TkPollAttempts = 18
$script:M365TkPollSeconds = 10
$script:M365TkVerifyAttempts = 3
$script:M365TkVerifySeconds = 2
$script:M365TkReferencePattern = '\{\{([a-z]+)\|([^|}]+)\|([A-Za-z]+)\}\}'

function Resolve-M365TkText {
    param([AllowEmptyString()][string]$Text, [Parameter(Mandatory)][hashtable]$Context, [hashtable]$Result, [switch]$Tolerant)
    if ($Result) {
        $Text = [regex]::Replace($Text, '\{result\.([A-Za-z]+)\}', [Text.RegularExpressions.MatchEvaluator] {
                param($m)
                $value = $Result[$m.Groups[1].Value]
                if (-not $value) { throw "The rollback needs result property '$($m.Groups[1].Value)', which the action did not return (UnresolvedReference)." }
                "$value"
            })
    }
    $builder = [Text.StringBuilder]::new()
    $last = 0
    foreach ($match in [regex]::Matches($Text, $script:M365TkReferencePattern)) {
        $null = $builder.Append($Text, $last, $match.Index - $last)
        $ref = "$($match.Groups[1].Value)|$($match.Groups[2].Value)"
        $value = $null
        if ($Context.ContainsKey($ref)) { $value = $Context[$ref][$match.Groups[3].Value] }
        if (-not $value) {
            if (-not $Tolerant) { throw "Reference $ref.$($match.Groups[3].Value) is not available (UnresolvedReference)." }
            $value = $match.Value
        }
        $null = $builder.Append("$value")
        $last = $match.Index + $match.Length
    }
    $null = $builder.Append($Text, $last, $Text.Length - $last)
    $builder.ToString()
}

function Resolve-M365TkObject {
    param([AllowNull()]$InputObject, [Parameter(Mandatory)][hashtable]$Context, [hashtable]$Result, [switch]$Tolerant)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [string]) { return Resolve-M365TkText -Text $InputObject -Context $Context -Result $Result -Tolerant:$Tolerant }
    if ($InputObject -is [Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($key in $InputObject.Keys) { $copy[$key] = Resolve-M365TkObject -InputObject $InputObject[$key] -Context $Context -Result $Result -Tolerant:$Tolerant }
        return $copy
    }
    if ($InputObject -is [Management.Automation.PSCustomObject]) {
        $copy = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) { $copy[$p.Name] = Resolve-M365TkObject -InputObject $p.Value -Context $Context -Result $Result -Tolerant:$Tolerant }
        return $copy
    }
    if ($InputObject -is [Collections.IEnumerable]) {
        return , @(foreach ($item in $InputObject) { Resolve-M365TkObject -InputObject $item -Context $Context -Result $Result -Tolerant:$Tolerant })
    }
    $InputObject
}

function ConvertTo-M365TkHashtable {
    param($InputObject)
    $table = @{}
    if ($InputObject -is [Collections.IDictionary]) { foreach ($k in $InputObject.Keys) { $table["$k"] = $InputObject[$k] } }
    elseif ($InputObject) { foreach ($p in $InputObject.PSObject.Properties) { $table[$p.Name] = $p.Value } }
    $table
}

function Wait-M365TkResource {
    # Bounded wait for an asynchronously provisioned resource. Returns $null when it does not appear in time.
    param([Parameter(Mandatory)][string]$Uri)
    for ($attempt = 1; $attempt -le $script:M365TkPollAttempts; $attempt++) {
        $resource = Get-M365TkGraphResource -Uri $Uri
        if ($resource) { return $resource }
        if ($attempt -lt $script:M365TkPollAttempts) { Start-Sleep -Seconds $script:M365TkPollSeconds }
    }
    $null
}

function Get-M365TkGrantExpectation {
    # The application and roles a grant action is meant to leave in place. AppId is $null when the action does not
    # name one (a rollback restore), in which case only the roles are compared.
    param([Parameter(Mandatory)]$Action, $Body)
    $appId = $null
    if ($Body) {
        $identity = $null
        if (Get-M365TkMember $Body 'grantedToV2') { $identity = Get-M365TkMember $Body 'grantedToV2' }
        elseif (Get-M365TkMember $Body 'grantedToIdentities') { $identity = @(Get-M365TkMember $Body 'grantedToIdentities') | Select-Object -First 1 }
        if ($identity -and (Get-M365TkMember $identity 'application')) { $appId = "$(Get-M365TkMember $identity 'application', 'id')" }
    }
    if (-not $appId -and (Get-M365TkMember $Action 'previous', 'appId')) { $appId = "$(Get-M365TkMember $Action 'previous', 'appId')" }
    $roles = if ($Body -and (Get-M365TkMember $Body 'roles')) { @(Get-M365TkMember $Body 'roles') } else { @() }
    @{ AppId = $(if ($appId) { $appId.ToLowerInvariant() } else { $null }); Roles = @($roles | ForEach-Object { "$_".ToLowerInvariant() }) }
}

function Test-M365TkGrantReadBack {
    <#
    Post-grant verification. Reads the permission back and compares its application and highest role with what was
    sent. Verified and Mismatch are definite; Inconclusive means the read itself failed (for example the caller may
    not list permissions), which is recorded and not treated as success. A read that cannot see the permission
    reports NotFound. Nothing here writes.
    #>
    param([Parameter(Mandatory)][string]$PermissionUri, [Parameter(Mandatory)][hashtable]$Expected)
    $record = [ordered]@{ check = 'GrantReadBack'; status = $null; expectedRoles = $Expected.Roles; observedRoles = @(); appIdMatched = $null; message = $null; timeUtc = $null }
    $permission = $null
    try {
        for ($attempt = 1; $attempt -le $script:M365TkVerifyAttempts; $attempt++) {
            $permission = Get-M365TkGraphResource -Uri $PermissionUri
            if ($permission) { break }
            if ($attempt -lt $script:M365TkVerifyAttempts) { Start-Sleep -Seconds $script:M365TkVerifySeconds }
        }
    }
    catch {
        $record.status = 'Inconclusive'
        $record.message = "The permission could not be read back ($(if ($_.Exception.Data['Classification']) { $_.Exception.Data['Classification'] } else { 'Unclassified' }))."
        $record.timeUtc = [DateTime]::UtcNow.ToString('o')
        return $record
    }
    $record.timeUtc = [DateTime]::UtcNow.ToString('o')
    if (-not $permission) {
        $record.status = 'NotFound'
        $record.message = 'The permission was not found when read back.'
        return $record
    }
    $observed = @(@(Get-M365TkMember $permission 'roles') | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() } | Where-Object { $_ })
    $record.observedRoles = $observed
    $identities = @(Get-M365TkMember $permission 'grantedToIdentitiesV2') + @(Get-M365TkMember $permission 'grantedToIdentities') + @(Get-M365TkMember $permission 'grantedToV2') + @(Get-M365TkMember $permission 'grantedTo') | Where-Object { $_ }
    $appIds = @($identities | ForEach-Object { "$(Get-M365TkMember $_ 'application', 'id')".ToLowerInvariant() } | Where-Object { $_ })
    if ($Expected.AppId) { $record.appIdMatched = $appIds -contains $Expected.AppId }
    $rank = { param($set) ($set | ForEach-Object { $script:M365TkRoleRank[$_] } | Measure-Object -Maximum).Maximum }
    $rolesMatch = (& $rank $observed) -eq (& $rank $Expected.Roles)
    $appMatch = (-not $Expected.AppId) -or $record.appIdMatched
    $record.status = if ($rolesMatch -and $appMatch) { 'Verified' } else { 'Mismatch' }
    if ($record.status -eq 'Mismatch') {
        $record.message = "Read back roles '$($observed -join ',')' (expected '$($Expected.Roles -join ',')'); application matched: $($record.appIdMatched)."
    }
    $record
}

function Test-M365TkRevocation {
    # Revocation verification after a grant is deleted: the permission must no longer be readable (404).
    param([Parameter(Mandatory)][string]$PermissionUri)
    $record = [ordered]@{ check = 'RevocationReadBack'; status = $null; message = $null; timeUtc = $null }
    $permission = $null
    try {
        for ($attempt = 1; $attempt -le $script:M365TkVerifyAttempts; $attempt++) {
            $permission = Get-M365TkGraphResource -Uri $PermissionUri
            if (-not $permission) { break }
            if ($attempt -lt $script:M365TkVerifyAttempts) { Start-Sleep -Seconds $script:M365TkVerifySeconds }
        }
        $record.status = if ($permission) { 'StillPresent' } else { 'Verified' }
        if ($permission) { $record.message = 'The permission is still readable after the delete.' }
    }
    catch {
        $record.status = 'Inconclusive'
        $record.message = "Revocation could not be confirmed ($(if ($_.Exception.Data['Classification']) { $_.Exception.Data['Classification'] } else { 'Unclassified' }))."
    }
    $record.timeUtc = [DateTime]::UtcNow.ToString('o')
    $record
}

function Complete-M365TkAction {
    # Turns a response into the result registered for later references, including follow-up reads for resources
    # that Graph provisions asynchronously.
    param([Parameter(Mandatory)]$Action, $Response, [Parameter(Mandatory)][string]$Uri, $Body, [Parameter(Mandatory)][hashtable]$Context)
    $result = ConvertTo-M365TkHashtable -InputObject $Response
    switch ($Action.operation) {
        'CreateGroupSite' {
            $groupId = "$(Get-M365TkMember $result 'id')"
            $site = Wait-M365TkResource -Uri "v1.0/groups/$groupId/sites/root?`$select=id,webUrl"
            if (-not $site) {
                $ex = [InvalidOperationException]::new("Group $groupId was created but its SharePoint site was not ready within the wait bound (SiteProvisioningPending). Plan again later to continue.")
                $ex.Data['Classification'] = 'SiteProvisioningPending'
                $ex.Data['PartialResult'] = @{ groupId = $groupId }
                throw $ex
            }
            return @{ id = "$($site.id)"; webUrl = "$(Get-M365TkMember $site 'webUrl')"; groupId = $groupId }
        }
        'CreateSite' {
            $parts = Split-M365TkSiteUrl -Url $Body.webUrl
            $site = Wait-M365TkResource -Uri "v1.0/sites/$($parts.GraphPath)?`$select=id,webUrl"
            if (-not $site) {
                $ex = [InvalidOperationException]::new("Site creation for $($Body.webUrl) was accepted but the site was not ready within the wait bound (SiteProvisioningPending). Plan again later to continue.")
                $ex.Data['Classification'] = 'SiteProvisioningPending'
                $ex.Data['PartialResult'] = @{}
                throw $ex
            }
            return @{ id = "$($site.id)"; webUrl = "$(Get-M365TkMember $site 'webUrl')" }
        }
        'CreateLibrary' {
            $siteId = ($Uri -split '/')[2]
            $drive = Invoke-M365TkGraphRequest -Uri "v1.0/sites/$siteId/lists/$($result.id)/drive?`$select=id"
            $Context[$Action.produces -replace '^list\|', 'drive|'] = @{ id = "$($drive.id)" }
            return @{ id = "$($result.id)"; driveId = "$($drive.id)" }
        }
        { $_ -in 'CreateApplicationGrant', 'UpdateApplicationGrant', 'RollbackUpdateApplicationGrant' } {
            if (-not $result.ContainsKey('id') -and $Action.operation -eq 'CreateApplicationGrant') { throw "$($Action.operation) returned no resource ID (UnexpectedResponse)." }
            $permissionUri = if ($Action.operation -eq 'CreateApplicationGrant') { "$Uri/$($result.id)" } else { $Uri }
            if (-not $result.ContainsKey('id')) { $result.id = ($Uri -split '/')[-1] }
            $result.verification = Test-M365TkGrantReadBack -PermissionUri $permissionUri -Expected (Get-M365TkGrantExpectation -Action $Action -Body $Body)
            if ($result.verification.status -in 'Mismatch', 'NotFound') {
                $ex = [InvalidOperationException]::new("$($Action.operation) was accepted but the read-back did not match (GrantVerificationFailed): $($result.verification.message)")
                $ex.Data['Classification'] = 'GrantVerificationFailed'
                $ex.Data['PartialResult'] = $result
                throw $ex
            }
            return $result
        }
        'RollbackCreateApplicationGrant' {
            $result.verification = Test-M365TkRevocation -PermissionUri $Uri
            if ($result.verification.status -eq 'StillPresent') {
                $ex = [InvalidOperationException]::new("The grant delete was accepted but the permission is still readable (RevocationNotVerified).")
                $ex.Data['Classification'] = 'RevocationNotVerified'
                throw $ex
            }
            return $result
        }
    }
    if (-not $result.ContainsKey('id') -and $Action.method -ne 'DELETE' -and $Action.method -ne 'PATCH') {
        throw "$($Action.operation) returned no resource ID (UnexpectedResponse)."
    }
    $result
}

function Invoke-M365TkActionSet {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Calls ShouldProcess on the calling cmdlet ($Cmdlet), which declares SupportsShouldProcess.')]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()]$Actions,
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][Management.Automation.PSCmdlet]$Cmdlet
    )
    $journal = [Collections.Generic.List[object]]::new()
    $stopped = $false
    $whatIf = $false
    foreach ($action in @($Actions)) {
        $entry = [ordered]@{
            actionId = $action.id; resourceKey = $action.resourceKey; operation = $action.operation; tier = $action.tier
            description = $action.description; status = 'NotRun'; method = $action.method; uri = $null; resultId = $null
            rollback = $null; verification = $null; classification = $null; message = $null; timeUtc = [DateTime]::UtcNow.ToString('o')
        }
        if ($stopped) {
            $entry.message = 'Not run because an earlier action failed or was blocked.'
            $journal.Add([pscustomobject]$entry)
            continue
        }
        $result = $null
        try {
            $uri = Resolve-M365TkText -Text $action.uri -Context $Context -Tolerant:$whatIf
            $body = Resolve-M365TkObject -InputObject $action.body -Context $Context -Tolerant:$whatIf
            $entry.uri = $uri
            if (-not $Cmdlet.ShouldProcess($uri, "$($action.operation): $($action.description)")) {
                $entry.status = 'WhatIf'
                $whatIf = $true
                $journal.Add([pscustomobject]$entry)
                continue
            }
            if ((Get-M365TkMember $action 'precondition') -eq 'EmptyFolder') {
                $children = @(Get-M365TkMember (Invoke-M365TkGraphRequest -Uri "$uri/children?`$top=1&`$select=id") 'value')
                if (@($children | Where-Object { $_ }).Count) {
                    $entry.status = 'Blocked'
                    $entry.classification = 'FolderNotEmpty'
                    $entry.message = 'The folder now holds content; it is not deleted. Remove or move the content deliberately first.'
                    $stopped = $true
                    $journal.Add([pscustomobject]$entry)
                    continue
                }
            }
            $response = Invoke-M365TkGraphRequest -Method $action.method -Uri $uri -Body $body
            $result = Complete-M365TkAction -Action $action -Response $response -Uri $uri -Body $body -Context $Context
            if ($action.produces) { $Context[$action.produces] = $result }
            $entry.resultId = "$(Get-M365TkMember $result 'id')"
            if (Get-M365TkMember $result 'verification') { $entry.verification = $result.verification }
            $entry.status = 'Succeeded'
        }
        catch {
            $entry.status = 'Failed'
            $entry.classification = if ($_.Exception.Data['Classification']) { "$($_.Exception.Data['Classification'])" } else { 'Unclassified' }
            $entry.message = $_.Exception.Message
            if ($_.Exception.Data['PartialResult']) {
                $result = $_.Exception.Data['PartialResult']
                if (Get-M365TkMember $result 'verification') { $entry.verification = $result.verification }
                if (Get-M365TkMember $result 'id') { $entry.resultId = "$($result.id)" }
            }
            $stopped = $true
        }
        if ($result -and $action.rollback) {
            try {
                $entry.rollback = [ordered]@{
                    method       = Get-M365TkMember $action.rollback 'method'
                    uri          = $(if (Get-M365TkMember $action.rollback 'uri') { Resolve-M365TkText -Text $action.rollback.uri -Context $Context -Result $result } else { $null })
                    body         = Resolve-M365TkObject -InputObject (Get-M365TkMember $action.rollback 'body') -Context $Context -Result $result
                    precondition = Get-M365TkMember $action.rollback 'precondition'
                    manual       = Get-M365TkMember $action.rollback 'manual'
                }
            }
            catch { $entry.rollback = [ordered]@{ manual = "Rollback could not be resolved automatically: $($_.Exception.Message)" } }
        }
        elseif ($action.rollback -and (Get-M365TkMember $action.rollback 'manual') -and $entry.status -ne 'NotRun' -and $entry.status -ne 'WhatIf') {
            $entry.rollback = [ordered]@{ manual = $action.rollback.manual }
        }
        $entry.timeUtc = [DateTime]::UtcNow.ToString('o')
        $journal.Add([pscustomobject]$entry)
    }
    , $journal.ToArray()
}

function Get-M365TkRunStatus {
    param($Journal)
    $statuses = @($Journal | ForEach-Object { $_.status })
    if (-not $statuses) { return 'NoChanges' }
    if ($statuses -contains 'Failed' -or $statuses -contains 'Blocked') {
        if ($statuses -contains 'Succeeded') { return 'PartiallyApplied' }
        return 'Failed'
    }
    if (@($statuses | Where-Object { $_ -ne 'WhatIf' }).Count -eq 0) { return 'WhatIf' }
    'Succeeded'
}

function Get-M365TkVerificationSummary {
    <#
    (0.6.0) Post-write verification across a journal: counts per verification status and the actions whose write was
    accepted but not confirmed (Inconclusive). A Succeeded entry means Graph accepted the write; only 'Verified'
    confirms it. Adds a VerificationInconclusive reason when any confirmation is missing, so the run is never
    reported as confirmed on its exit code alone.
    #>
    param($Journal, [Collections.Generic.List[string]]$Reasons)
    $checked = @(@($Journal) | Where-Object { $_ -and $_.verification })
    $summary = [ordered]@{ checked = $checked.Count; verified = 0; inconclusive = 0; failed = 0; unconfirmedActions = @() }
    foreach ($entry in $checked) {
        switch ("$($entry.verification.status)") {
            'Verified' { $summary.verified++ }
            'Inconclusive' { $summary.inconclusive++; $summary.unconfirmedActions += "$($entry.actionId)" }
            default { $summary.failed++ }
        }
    }
    if ($summary.inconclusive -and $null -ne $Reasons) {
        $Reasons.Add("VerificationInconclusive: $($summary.inconclusive) accepted write(s) could not be read back by this session ($($summary.unconfirmedActions -join ', ')); they are not confirmed. Confirm them with a session that can read the permission, or with the consumer's runtime probe.")
    }
    $summary
}

function Resolve-M365TkVerifiedRunStatus {
    <#
    (0.7.0) A run whose writes were all accepted but at least one could not be read back is AppliedUnverified
    (exit 8), not Succeeded (exit 0). Every other status is returned unchanged: PartiallyApplied and Failed already
    exit nonzero and outrank it. Nothing is retried or rolled back here; the journal records what was sent.
    #>
    param([string]$Status, $Summary, [Collections.Generic.List[string]]$Reasons)
    if ($Status -ne 'Succeeded' -or -not $Summary -or -not $Summary.inconclusive) { return $Status }
    if ($null -ne $Reasons) {
        $Reasons.Add('AppliedUnverified: the writes were sent and accepted, so do not apply them again and do not roll back on this result alone. Keep this journal. Re-run Plan or Drift with a session that can read the permission: NoChanges confirms the state; ChangesPending or DriftDetected shows what differs. Roll back only after reviewing that result.')
    }
    'AppliedUnverified'
}

function Write-M365TkJournal {
    param([Parameter(Mandatory)]$Document, [string]$Path)
    if (-not $Path) { return }
    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) { $null = New-Item -ItemType Directory -Path $directory -Force -WhatIf:$false }
    Set-Content -LiteralPath $Path -Value (ConvertTo-M365TkJson -InputObject $Document -Indented) -Encoding utf8 -WhatIf:$false
}
