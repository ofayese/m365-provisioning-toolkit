# Executes planned actions in order. Writes are possible only while $script:M365TkWriteGate is set by an
# authorized apply or rollback. The first failure stops the run; later actions are recorded as NotRun.

$script:M365TkPollAttempts = 18
$script:M365TkPollSeconds = 10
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

function Complete-M365TkAction {
    # Turns a response into the result registered for later references, including follow-up reads for resources
    # that Graph provisions asynchronously.
    param([Parameter(Mandatory)]$Action, $Response, [Parameter(Mandatory)][string]$Uri, $Body, [Parameter(Mandatory)][hashtable]$Context)
    $result = ConvertTo-M365TkHashtable -InputObject $Response
    switch ($Action.operation) {
        'CreateGroupSite' {
            $groupId = "$($result.id)"
            $site = Wait-M365TkResource -Uri "v1.0/groups/$groupId/sites/root?`$select=id,webUrl"
            if (-not $site) {
                $ex = [InvalidOperationException]::new("Group $groupId was created but its SharePoint site was not ready within the wait bound (SiteProvisioningPending). Plan again later to continue.")
                $ex.Data['Classification'] = 'SiteProvisioningPending'
                $ex.Data['PartialResult'] = @{ groupId = $groupId }
                throw $ex
            }
            return @{ id = "$($site.id)"; webUrl = "$($site.webUrl)"; groupId = $groupId }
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
            return @{ id = "$($site.id)"; webUrl = "$($site.webUrl)" }
        }
        'CreateLibrary' {
            $siteId = ($Uri -split '/')[2]
            $drive = Invoke-M365TkGraphRequest -Uri "v1.0/sites/$siteId/lists/$($result.id)/drive?`$select=id"
            $Context[$Action.produces -replace '^list\|', 'drive|'] = @{ id = "$($drive.id)" }
            return @{ id = "$($result.id)"; driveId = "$($drive.id)" }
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
            rollback = $null; classification = $null; message = $null; timeUtc = [DateTime]::UtcNow.ToString('o')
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
            if ($action.precondition -eq 'EmptyFolder') {
                $children = @(Invoke-M365TkGraphRequest -Uri "$uri/children?`$top=1&`$select=id").value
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
            $entry.resultId = "$($result.id)"
            $entry.status = 'Succeeded'
        }
        catch {
            $entry.status = 'Failed'
            $entry.classification = if ($_.Exception.Data['Classification']) { "$($_.Exception.Data['Classification'])" } else { 'Unclassified' }
            $entry.message = $_.Exception.Message
            if ($_.Exception.Data['PartialResult']) { $result = $_.Exception.Data['PartialResult'] }
            $stopped = $true
        }
        if ($result -and $action.rollback) {
            try {
                $entry.rollback = [ordered]@{
                    method       = $action.rollback.method
                    uri          = $(if ($action.rollback.uri) { Resolve-M365TkText -Text $action.rollback.uri -Context $Context -Result $result } else { $null })
                    body         = Resolve-M365TkObject -InputObject $action.rollback.body -Context $Context -Result $result
                    precondition = $action.rollback.precondition
                    manual       = $action.rollback.manual
                }
            }
            catch { $entry.rollback = [ordered]@{ manual = "Rollback could not be resolved automatically: $($_.Exception.Message)" } }
        }
        elseif ($action.rollback -and $action.rollback.manual -and $entry.status -ne 'NotRun' -and $entry.status -ne 'WhatIf') {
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

function Write-M365TkJournal {
    param([Parameter(Mandatory)]$Document, [string]$Path)
    if (-not $Path) { return }
    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) { $null = New-Item -ItemType Directory -Path $directory -Force -WhatIf:$false }
    Set-Content -LiteralPath $Path -Value (ConvertTo-M365TkJson -InputObject $Document -Indented) -Encoding utf8 -WhatIf:$false
}
