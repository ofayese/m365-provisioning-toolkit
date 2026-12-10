# SPDX-License-Identifier: Apache-2.0
# Portions Copyright (c) ITECH Development Charities; licensed under Apache-2.0 with its authorization (see NOTICE).
#requires -Version 7.4
# Provenance: copied (unchanged apart from the comment lines at the top) from itechdc/m365-collaboration-automation tests/Invoke-CiAnalyzerGate.ps1 at 1b1bca4da5dce5ae95ec8873cc0b6ed9d4c2f341.
<#
.SYNOPSIS
Fails when PSScriptAnalyzer reports a finding that the reviewed baseline does not accept.
.DESCRIPTION
A finding is identified by file, rule, severity, message and the text of the source line, never by line
number. Errors and parse errors always fail. Warnings fail unless baselined. Information findings are
only counted. -UpdateBaseline rewrites the baseline for review in a diff; it is refused on a CI runner.
#>
[CmdletBinding()]
param(
    [string]$Path = (Split-Path -Parent $PSScriptRoot),
    [string]$BaselinePath = (Join-Path $PSScriptRoot 'analyzer-baseline.json'),
    [string]$SummaryPath,
    [switch]$UpdateBaseline
)

$ErrorActionPreference = 'Stop'
$analyzerVersion = '1.25.0'
# Loading the analyzer twice in one process can fail on its type data, so reuse a loaded pinned copy.
$loaded = @(Get-Module -Name PSScriptAnalyzer -All)
if (-not $loaded) { Import-Module PSScriptAnalyzer -RequiredVersion $analyzerVersion -Global }
elseif (@($loaded | Where-Object { "$($_.Version)" -ne $analyzerVersion })) { throw "PSScriptAnalyzer $analyzerVersion is required; another version is already loaded." }

if ($UpdateBaseline -and $env:GITHUB_ACTIONS -eq 'true') { throw 'Updating the analyzer baseline is not allowed on a CI runner.' }
if (-not $UpdateBaseline -and -not (Test-Path -LiteralPath $BaselinePath -PathType Leaf)) { throw "Analyzer baseline not found: $BaselinePath" }

$root = (Resolve-Path -LiteralPath $Path).Path
# Local-only and generated folders are not part of a CI checkout.
$skip = @('TestResults', 'config', 'evidence', 'logs')
$files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1' | Where-Object {
    $parts = [IO.Path]::GetRelativePath($root, $_.FullName) -split '[\\/]'
    $parts[0] -notin $skip -and -not @($parts | Where-Object { $_.StartsWith('.') })
})

# Explicit settings stop a settings file in the repository from switching rules off.
$settings = @{ IncludeDefaultRules = $true }
$findings = [Collections.Generic.List[object]]::new()
$suppressed = [Collections.Generic.List[object]]::new()
foreach ($file in $files) {
    $relative = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
    $lines = @(Get-Content -LiteralPath $file.FullName)
    foreach ($record in @(Invoke-ScriptAnalyzer -Path $file.FullName -Settings $settings)) {
        $code = if ($record.Line -ge 1 -and $record.Line -le $lines.Count) { ($lines[$record.Line - 1].Trim() -replace '\s+', ' ') } else { '' }
        $findings.Add([pscustomobject]@{ path = $relative; rule = $record.RuleName; severity = "$($record.Severity)"; code = $code; message = $record.Message; line = $record.Line })
    }
    foreach ($record in @(Invoke-ScriptAnalyzer -Path $file.FullName -Settings $settings -SuppressedOnly)) {
        $justification = @($record.Suppression | ForEach-Object Justification | Where-Object { $_ }) -join '; '
        $suppressed.Add([pscustomobject]@{ path = $relative; rule = $record.RuleName; justification = $justification })
    }
}

function Get-Identity($Item) { $Item.path, $Item.rule, $Item.severity, $Item.message, $Item.code -join [char]31 }

$errors = @($findings | Where-Object severity -in 'Error', 'ParseError')
$warnings = @($findings | Where-Object severity -eq 'Warning')
$information = @($findings | Where-Object severity -eq 'Information')
$current = @{}
foreach ($group in @($warnings | Group-Object { Get-Identity $_ } -CaseSensitive)) { $current[$group.Name] = $group.Group }

if ($UpdateBaseline) {
    if ($errors.Count) { throw "Errors and parse errors cannot be baselined: $($errors.Count) found." }
    $entries = @($current.Values | ForEach-Object {
        [ordered]@{ path = $_[0].path; rule = $_[0].rule; severity = $_[0].severity; code = $_[0].code; message = $_[0].message; count = @($_).Count } |
            ConvertTo-Json -Compress
    } | Sort-Object -CaseSensitive)
    # One entry per line keeps a baseline change readable in review.
    $json = "{`n  `"analyzer`": `"$analyzerVersion`",`n  `"findings`": [`n    " + ($entries -join ",`n    ") + "`n  ]`n}"
    Set-Content -LiteralPath $BaselinePath -Value $json -Encoding utf8
    "Baseline written: $($warnings.Count) warnings in $($entries.Count) entries."
    return
}

$baseline = Get-Content -LiteralPath $BaselinePath -Raw | ConvertFrom-Json
if ($baseline.analyzer -ne $analyzerVersion) { throw "Analyzer baseline was written with $($baseline.analyzer); expected $analyzerVersion." }
$accepted = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
foreach ($entry in @($baseline.findings)) { $accepted[(Get-Identity $entry)] = $entry.count }

$new = [Collections.Generic.List[string]]::new()
$newCount = 0
$acceptedCount = 0
foreach ($identity in $current.Keys) {
    $items = @($current[$identity])
    $allowed = if ($accepted.ContainsKey($identity)) { $accepted[$identity] } else { 0 }
    $acceptedCount += [Math]::Min($items.Count, $allowed)
    if ($items.Count -gt $allowed) {
        $newCount += $items.Count - $allowed
        $new.Add("$($items[0].path) [$($items[0].rule)] line(s) $(@($items.line) -join ', '): $($items.Count) found, $allowed accepted")
    }
}
$resolved = 0
foreach ($entry in @($baseline.findings)) {
    $identity = Get-Identity $entry
    $found = if ($current.ContainsKey($identity)) { @($current[$identity]).Count } else { 0 }
    $resolved += [Math]::Max($entry.count - $found, 0)
}
$unjustified = @($suppressed | Where-Object { -not $_.justification })
$passed = -not ($newCount -or $errors.Count -or $unjustified.Count)

$report = @(
    "PowerShell $($PSVersionTable.PSVersion); PSScriptAnalyzer $analyzerVersion; files analyzed: $($files.Count)"
    "Findings: $($findings.Count); errors: $($errors.Count); warnings: $($warnings.Count); information: $($information.Count)"
    "Accepted: $acceptedCount; New: $newCount; Resolved: $resolved"
    "Suppressed: $($suppressed.Count); without justification: $($unjustified.Count)"
    $new | Sort-Object | ForEach-Object { "NEW $_" }
    $errors | ForEach-Object { "ERROR $($_.path):$($_.line) [$($_.rule)]" }
    $suppressed | ForEach-Object { "SUPPRESSED $($_.path) [$($_.rule)] $($_.justification)" }
    if ($resolved) { 'Resolved findings remain accepted until the baseline is updated.' }
    $warnings | Group-Object rule | Sort-Object Name | ForEach-Object { "Warnings by rule: $($_.Name) = $($_.Count)" }
    "Analyzer gate: $(if ($passed) { 'PASS' } else { 'FAIL' })"
)
$report
if ($SummaryPath) { Add-Content -LiteralPath $SummaryPath -Value (@('## PSScriptAnalyzer', '', '```text') + $report + '```') }
if (-not $passed) { throw 'PSScriptAnalyzer gate failed.' }
