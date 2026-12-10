# SPDX-License-Identifier: Apache-2.0
function Get-M365ProvisioningRequestAudit {
    <#
    .SYNOPSIS
    Reports the Microsoft Graph requests this module sent in the current session: counts per method, writes sent,
    writes refused by the write gate, and each request's method and path.
    .DESCRIPTION
    Use it to prove that a read-only run (discovery, export, planning) sent no writes: 'writesSent' must be 0. Only
    the method and the path (without query string) are recorded. Bodies, responses, headers and tokens are not.
    Paths can name users and resources, so keep the output with other tenant evidence. Detailed entries stop after
    10,000 ('truncated' is then true); the counts stay exact. -Reset clears the audit after reading it.
    .OUTPUTS
    [pscustomobject] with total, byMethod, writesSent, writesRefused, truncated and requests.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([switch]$Reset)

    $byMethod = [ordered]@{}
    foreach ($method in @($script:M365TkRequestCount.Keys | Sort-Object)) { $byMethod[$method] = [int]$script:M365TkRequestCount[$method] }
    $total = 0
    foreach ($count in $byMethod.Values) { $total += $count }
    $result = [pscustomobject][ordered]@{
        total         = $total
        byMethod      = [pscustomobject]$byMethod
        writesSent    = $total - [int]$byMethod['GET']
        writesRefused = [int]$script:M365TkRefusedWrites
        truncated     = $script:M365TkRequestAudit.Count -lt $total
        requests      = $script:M365TkRequestAudit.ToArray()
    }
    if ($Reset) {
        $script:M365TkRequestAudit.Clear()
        $script:M365TkRequestCount.Clear()
        $script:M365TkRefusedWrites = 0
    }
    $result
}
