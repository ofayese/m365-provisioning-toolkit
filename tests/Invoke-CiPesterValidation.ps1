# SPDX-License-Identifier: Apache-2.0
# Portions Copyright (c) ITECH Development Charities; licensed under Apache-2.0 with its authorization (see NOTICE).
#requires -Version 7.4
# Provenance: adapted from itechdc/m365-collaboration-automation tests/Invoke-CiPesterValidation.ps1 at 1b1bca4da5dce5ae95ec8873cc0b6ed9d4c2f341.
<#
.SYNOPSIS
Runs the full unit suite with one exact Pester version, as CI does. Use a new PowerShell process.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('5.7.1', '6.2.0')][string]$PesterVersion,
    [string]$SummaryPath,
    [ValidateSet('Normal', 'Detailed', 'None')][string]$Verbosity = 'Detailed'
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
Import-Module Pester -RequiredVersion $PesterVersion -Force
$loaded = "$((Get-Module Pester).Version)"
if ($loaded -ne $PesterVersion) { throw "Expected Pester $PesterVersion but loaded $loaded." }
Write-Output "PowerShell $($PSVersionTable.PSVersion); Pester $loaded"

. ./tests/TestHarness.ps1
$manifest = Import-PowerShellDataFile ./src/M365.Provisioning/M365.Provisioning.psd1
$exports = (Import-Module ./src/M365.Provisioning/M365.Provisioning.psd1 -Force -PassThru).ExportedFunctions.Count

New-Item -ItemType Directory -Path TestResults -Force | Out-Null
$configuration = [PesterConfiguration]::Default
$configuration.Run.Path = './tests/Unit'
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = $Verbosity
$configuration.TestResult.Enabled = $true
$configuration.TestResult.OutputFormat = 'NUnitXml'
$configuration.TestResult.OutputPath = "TestResults/Pester-$PesterVersion.xml"
$results = Invoke-Pester -Configuration $configuration

$passed = $results.Result -eq 'Passed' -and $results.FailedCount -eq 0 -and $results.TotalCount -gt 0 -and
    $exports -eq @($manifest.FunctionsToExport).Count
$report = @(
    "PowerShell $($PSVersionTable.PSVersion); Pester $loaded"
    "Total: $($results.TotalCount); Passed: $($results.PassedCount); Failed: $($results.FailedCount); Skipped: $($results.SkippedCount)"
    "Public exports: $exports of $(@($manifest.FunctionsToExport).Count) declared"
    "Pester validation: $(if ($passed) { 'PASS' } else { 'FAIL' })"
)
$report
if ($SummaryPath) { Add-Content -LiteralPath $SummaryPath -Value (@("## Pester $loaded", '', '```text') + $report + '```') }
if (-not $passed) { throw "Pester validation failed: $($results.FailedCount) failed test(s); result $($results.Result)." }
