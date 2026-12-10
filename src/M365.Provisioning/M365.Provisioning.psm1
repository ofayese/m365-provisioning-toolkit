# SPDX-License-Identifier: Apache-2.0
Set-StrictMode -Version Latest

$script:M365TkModuleRoot = $PSScriptRoot

foreach ($folder in @('Private', 'Public')) {
    $path = Join-Path -Path $PSScriptRoot -ChildPath $folder
    if (Test-Path -Path $path -PathType Container) {
        Get-ChildItem -Path $path -Filter '*.ps1' -File | Sort-Object Name | ForEach-Object { . $_.FullName }
    }
}

$script:M365TkToolVersion = "$((Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'M365.Provisioning.psd1')).ModuleVersion)"
