# SPDX-License-Identifier: Apache-2.0
# Portions Copyright (c) ITECH Development Charities; licensed under Apache-2.0 with its authorization (see NOTICE).
# Microsoft Graph transport. Every tenant call in this module goes through Invoke-M365TkGraphRequest.
#
# Provenance: status parsing, fixed-word error classification, bounded retry and Retry-After handling are adapted
# from m365-collaboration-automation@1b1bca4 (Private/Invoke-M365GraphRetry.ps1, Private/Get-M365ErrorClassification.ps1).
# Changes: one transport for Invoke-MgGraphRequest instead of per-cmdlet wrappers; writes retry only on 429 (the
# request was not processed) so a non-idempotent POST is never repeated; a write gate refuses every non-GET call
# outside an authorized apply.

# Set only by Invoke-M365TkAction while an authorized apply runs. $null means "read-only".
$script:M365TkWriteGate = $null

# Every request handed to Invoke-MgGraphRequest (each attempt and each page), as method and path only: no query
# string, body or response. Read through Get-M365ProvisioningRequestAudit; it proves what a run sent.
# Counts per method are exact; detailed entries stop at M365TkRequestAuditLimit and set 'truncated'.
$script:M365TkRequestAudit = [Collections.Generic.List[object]]::new()
$script:M365TkRequestCount = @{}
$script:M365TkRequestAuditLimit = 10000
$script:M365TkRefusedWrites = 0

function Get-M365TkHttpStatus {
    # Returns the HTTP status of a Graph failure, or 0 when none is recognized (never retried).
    param([Parameter(Mandatory)][Management.Automation.ErrorRecord]$ErrorRecord)
    $exception = $ErrorRecord.Exception
    if ($exception.Data -and $exception.Data.Contains('HttpStatus')) { return [int]$exception.Data['HttpStatus'] }
    $response = $exception.PSObject.Properties['Response']
    if ($response -and $response.Value -and $response.Value.PSObject.Properties['StatusCode']) {
        try { return [int]$response.Value.StatusCode } catch { Write-Debug 'StatusCode was not numeric.' }
    }
    if ("$(Get-M365TkMember $ErrorRecord 'ErrorDetails', 'Message')" -match '(?m)^Status:\s*(\d{3})\b') { return [int]$Matches[1] }
    if ("$($exception.Message)" -match 'does not indicate success:\s*(\w+)') {
        try { return [int][Net.HttpStatusCode]$Matches[1] } catch { Write-Debug 'Unrecognized status name.' }
    }
    0
}

function Get-M365TkErrorClassification {
    # Reduces a status to one fixed word. Service exception text is never returned.
    param([int]$Status)
    switch ($Status) {
        { $_ -in 401, 403 } { return 'Authorization' }
        404 { return 'NotFound' }
        409 { return 'Conflict' }
        400 { return 'BadRequest' }
        429 { return 'Throttled' }
        { $_ -in 500, 502, 503, 504 } { return 'ServiceUnavailable' }
    }
    'Unclassified'
}

function Assert-M365TkGraphUri {
    # Only relative, versioned Graph paths are accepted, so a request can never be sent to another host.
    # Invoke-MgGraphRequest resolves them against the connected cloud (global or national).
    param([Parameter(Mandatory)][string]$Uri)
    if ($Uri -notmatch '^(v1\.0|beta)/[^\s]+$' -or $Uri -match '\{\{') {
        throw "Graph request URI must be relative, versioned (v1.0/ or beta/) and fully resolved: '$Uri'."
    }
}

function Invoke-M365TkGraphRequest {
    <#
    .SYNOPSIS
    Sends one Graph request (or follows a collection's pages) with bounded retry and the write gate.
    .DESCRIPTION
    GET retries 429, 503 and 504. Writes retry 429 only. Failures throw an exception whose message holds the method,
    path, classification and status, never service text; Data['HttpStatus'] and Data['Classification'] are set.
    With -All, a collection's 'value' items are returned across @odata.nextLink pages, up to -MaxPages.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('GET', 'POST', 'PATCH', 'DELETE')][string]$Method = 'GET',
        [Parameter(Mandatory)][string]$Uri,
        [object]$Body,
        [switch]$All,
        [ValidateRange(1, 500)][int]$MaxPages = 50,
        [ValidateRange(1, 10)][int]$RetryCount = 4,
        [ValidateRange(0, 60)][int]$RetryIntervalSeconds = 2
    )

    Assert-M365TkGraphUri -Uri $Uri
    if ($Method -ne 'GET' -and -not $script:M365TkWriteGate) {
        $script:M365TkRefusedWrites++
        $ex =[InvalidOperationException]::new("M365.Provisioning refused $Method $Uri outside an authorized apply (MutationNotAuthorized).")
        $ex.Data['Classification'] = 'MutationNotAuthorized'
        throw $ex
    }
    $retryable = if ($Method -eq 'GET') { @(429, 503, 504) } else { @(429) }

    if (-not $All) {
        return Invoke-M365TkGraphSingle -Method $Method -Uri $Uri -Body $Body -Retryable $retryable -RetryCount $RetryCount -RetryIntervalSeconds $RetryIntervalSeconds
    }

    $items = [Collections.Generic.List[object]]::new()
    $next = $Uri
    for ($page = 1; $next; $page++) {
        if ($page -gt $MaxPages) { throw "GET $Uri exceeded the bound of $MaxPages pages (ResultTooLarge)." }
        $response = Invoke-M365TkGraphSingle -Method GET -Uri $next -Retryable $retryable -RetryCount $RetryCount -RetryIntervalSeconds $RetryIntervalSeconds
        foreach ($item in @(Get-M365TkMember $response 'value')) { if ($null -ne $item) { $items.Add($item) } }
        $next = $null
        $link = "$(Get-M365TkMember $response '@odata.nextLink')"
        if ($link) {
            # Keep the request on the connected cloud: strip scheme and host, then re-validate.
            $next = $link -replace '^https://[^/]+/', ''
            Assert-M365TkGraphUri -Uri $next
        }
    }
    # Stream the items: callers collect with @(). A wrapped array would make @() count an empty result as one.
    $items.ToArray()
}

function Invoke-M365TkGraphSingle {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [object]$Body,
        [int[]]$Retryable,
        [int]$RetryCount,
        [int]$RetryIntervalSeconds
    )
    for ($attempt = 1; ; $attempt++) {
        try {
            $request = @{ Method = $Method; Uri = $Uri; ErrorAction = 'Stop' }
            if ($null -ne $Body) {
                $request.Body = ConvertTo-M365TkJson -InputObject $Body
                $request.ContentType = 'application/json'
            }
            $script:M365TkRequestCount[$Method] = 1 + [int]$script:M365TkRequestCount[$Method]
            if ($script:M365TkRequestAudit.Count -lt $script:M365TkRequestAuditLimit) {
                $script:M365TkRequestAudit.Add([pscustomobject][ordered]@{ method = $Method; path = ($Uri -split '\?', 2)[0]; attempt = $attempt })
            }
            return Invoke-MgGraphRequest @request
        }
        catch {
            $status = Get-M365TkHttpStatus -ErrorRecord $_
            if ($status -in $Retryable -and $attempt -lt $RetryCount) {
                $wait = $RetryIntervalSeconds * $attempt
                $retryAfter = $_.Exception.PSObject.Properties['Response']
                $delta = Get-M365TkMember $retryAfter 'Value', 'Headers', 'RetryAfter', 'Delta'
                if ($delta) {
                    $wait = [Math]::Max($wait, [Math]::Min([int]$delta.TotalSeconds, 120))
                }
                Start-Sleep -Seconds $wait
                continue
            }
            $classification = Get-M365TkErrorClassification -Status $status
            $detail = if ($status) { "$classification, HTTP $status" } else { 'Unclassified, no recognized HTTP status' }
            $ex = [InvalidOperationException]::new("$Method $Uri failed ($detail).")
            $ex.Data['HttpStatus'] = $status
            $ex.Data['Classification'] = $classification
            throw $ex
        }
    }
}

function Get-M365TkGraphResource {
    # Reads one resource. Returns $null on 404 so callers can tell "absent" from "failed"; every other failure throws.
    param([Parameter(Mandatory)][string]$Uri)
    try { Invoke-M365TkGraphRequest -Uri $Uri }
    catch {
        if ($_.Exception.Data['HttpStatus'] -eq 404) { return $null }
        throw
    }
}

function ConvertTo-M365TkPathSegment {
    # Escapes each segment of a slash-separated path for use inside a Graph URL.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Path)
    (($Path.Trim('/') -split '/') | Where-Object { $_ } | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
}

function ConvertTo-M365TkODataString {
    # Quotes a value as an OData string literal (single quotes doubled).
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    "'" + $Value.Replace("'", "''") + "'"
}

function New-M365TkFilter {
    # Returns '$filter=<expression>' with the whole expression escaped for the query string.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an OData query string; changes no system state.')]
    param([Parameter(Mandatory)][string]$Expression)
    '$filter=' + [uri]::EscapeDataString($Expression)
}
