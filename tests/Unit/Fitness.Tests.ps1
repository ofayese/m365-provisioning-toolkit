# SPDX-License-Identifier: Apache-2.0
# Architecture fitness functions: executable checks for the toolkit's structural rules.
BeforeDiscovery {
    $script:root = (Resolve-Path "$PSScriptRoot/../..").Path
    $script:moduleRoot = Join-Path $script:root 'src/M365.Provisioning'
    $script:shipped = @(Get-ChildItem -LiteralPath (Join-Path $script:root 'src'), (Join-Path $script:root 'scripts') -Recurse -File -Include '*.ps1', '*.psm1')
}

BeforeAll {
    $script:root = (Resolve-Path "$PSScriptRoot/../..").Path
    $script:moduleRoot = Join-Path $script:root 'src/M365.Provisioning'
    $script:shipped = @(Get-ChildItem -LiteralPath (Join-Path $script:root 'src'), (Join-Path $script:root 'scripts') -Recurse -File -Include '*.ps1', '*.psm1')
    function script:Get-Ast { param($Path) [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null) }
    function script:Get-CommandUse {
        param([string[]]$Name)
        foreach ($file in $script:shipped) {
            foreach ($command in (Get-Ast $file.FullName).FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true)) {
                if ($command.GetCommandName() -in $Name) { [pscustomobject]@{ File = $file.Name; Line = $command.Extent.StartLineNumber; Command = $command.GetCommandName(); Ast = $command } }
            }
        }
    }
}

Describe 'Fitness: one controlled path to Microsoft 365' {
    It 'calls Invoke-MgGraphRequest only from the transport (Graph.ps1)' {
        @(Get-CommandUse -Name 'Invoke-MgGraphRequest' | Where-Object File -ne 'Graph.ps1') | Should -BeNullOrEmpty
    }

    It 'never connects from the module; only the setup script may, and only behind -Connect' {
        $uses = @(Get-CommandUse -Name 'Connect-MgGraph')
        @($uses | Where-Object File -ne 'Invoke-M365Setup.ps1') | Should -BeNullOrEmpty
        @($uses).Count | Should -BeLessOrEqual 1
    }

    It 'contains no tenant- or application-specific GUIDs' {
        $allowed = @('00000003-0000-0000-c000-000000000000', '00000003-0000-0ff1-ce00-000000000000', (Import-PowerShellDataFile (Join-Path $script:moduleRoot 'M365.Provisioning.psd1')).GUID)
        $found = foreach ($file in @($script:shipped) + @(Get-ChildItem -LiteralPath $script:moduleRoot -Recurse -File -Include '*.psd1', '*.json')) {
            [regex]::Matches((Get-Content -LiteralPath $file.FullName -Raw), '(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b') |
                Where-Object { $_.Value.ToLowerInvariant() -notin $allowed } | ForEach-Object { "$($file.Name): $($_.Value)" }
        }
        @($found) | Should -BeNullOrEmpty
    }

    It 'commits no credential material' {
        $suspect = @(Get-ChildItem -LiteralPath $script:root -Recurse -File -Force -Include '*.pfx', '*.p12', '*.pem', '*.key', '*.cer', '*.snk', '.env', '*secret*' |
                Where-Object { $_.FullName -notmatch '[\\/](\.git|TestResults)[\\/]' })
        $suspect | Should -BeNullOrEmpty
        $text = @(Get-ChildItem -LiteralPath $script:root -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1', '*.json', '*.md', '*.yml' |
                Where-Object { $_.FullName -notmatch '[\\/](\.git|TestResults)[\\/]' } |
                Select-String -Pattern 'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}', '-----BEGIN [A-Z ]*PRIVATE KEY-----', '(?i)client_?secret\s*[=:]\s*["''][^"'']{8,}')
        $text | Should -BeNullOrEmpty
    }
}

Describe 'Fitness: public surface' {
    It 'exports exactly the functions the manifest declares, one per public file' {
        $manifest = Import-PowerShellDataFile (Join-Path $script:moduleRoot 'M365.Provisioning.psd1')
        $module = Import-Module (Join-Path $script:moduleRoot 'M365.Provisioning.psd1') -Force -PassThru
        @($module.ExportedFunctions.Keys | Sort-Object) | Should -Be @($manifest.FunctionsToExport | Sort-Object)
        $defined = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:moduleRoot 'Public') -Filter '*.ps1') {
            (Get-Ast $file.FullName).FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Parent.Parent -is [Management.Automation.Language.ScriptBlockAst] }, $false).Name
        }
        @($manifest.FunctionsToExport | Where-Object { $_ -notin $defined }) | Should -BeNullOrEmpty
    }

    It 'documents every exported function with a synopsis' {
        Import-Module (Join-Path $script:moduleRoot 'M365.Provisioning.psd1') -Force
        $missing = @((Get-Module M365.Provisioning).ExportedFunctions.Keys | Where-Object { -not "$((Get-Help $_).Synopsis)".Trim() -or "$((Get-Help $_).Synopsis)" -match '^\s*\S+ \[' })
        $missing | Should -BeNullOrEmpty
    }

    It 'marks every tenant-changing public function as ShouldProcess with high impact' {
        foreach ($name in 'Invoke-M365ProvisioningPlan', 'Invoke-M365ProvisioningRollback') {
            $info = Get-Command $name
            $info.Parameters.ContainsKey('WhatIf') | Should -BeTrue
            $info.ScriptBlock.Attributes.Where({ $_ -is [System.Management.Automation.CmdletBindingAttribute] })[0].ConfirmImpact | Should -Be 'High'
        }
    }
}

Describe 'Fitness: defect classes found while building this toolkit' {
    It 'never uses member-name ForEach-Object, which honors -WhatIf and silently returns nothing' {
        $hits = @(Get-CommandUse -Name 'ForEach-Object', '%', 'foreach' | Where-Object {
                $elements = $_.Ast.CommandElements
                $elements.Count -ge 2 -and $elements[1] -is [Management.Automation.Language.StringConstantExpressionAst]
            } | ForEach-Object { "$($_.File):$($_.Line)" })
        $hits | Should -BeNullOrEmpty
    }

    It 'never assigns a parameter under different letter case (PowerShell variables are case-insensitive)' {
        $hits = foreach ($file in $script:shipped) {
            foreach ($fn in (Get-Ast $file.FullName).FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
                $params = @($fn.Body.ParamBlock.Parameters.Name.VariablePath.UserPath)
                if (-not $params) { continue }
                $targets = $fn.Body.FindAll({
                        ($args[0] -is [Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left -is [Management.Automation.Language.VariableExpressionAst]) -or
                        $args[0] -is [Management.Automation.Language.ForEachStatementAst] }, $false)
                foreach ($t in $targets) {
                    $name = if ($t -is [Management.Automation.Language.ForEachStatementAst]) { $t.Variable.VariablePath.UserPath } else { $t.Left.VariablePath.UserPath }
                    $param = $params | Where-Object { $_ -ieq $name }
                    if ($param -and $param -cne $name) { "$($file.Name):$($t.Extent.StartLineNumber) `$$name shadows `$$param in $($fn.Name)" }
                }
            }
        }
        @($hits) | Should -BeNullOrEmpty
    }

    It 'runs both entry scripts under StrictMode, so their tests prove strict-caller safety (0.6.0)' {
        foreach ($name in 'Invoke-M365Setup.ps1', 'Invoke-M365ReadOnlyValidation.ps1') {
            $text = Get-Content -LiteralPath (Join-Path $script:root "scripts/$name") -Raw
            $text | Should -Match '(?m)^Set-StrictMode -Version Latest\s*$' -Because "$name must fail on a missing property or variable"
        }
    }

    It 'loads the module under StrictMode, so a missing property or variable inside it is an error (0.7.0)' {
        $text = Get-Content -LiteralPath (Join-Path $script:moduleRoot 'M365.Provisioning.psm1') -Raw
        # Only comment lines (the SPDX header, 0.7.1) may precede it: it is the first statement.
        $text | Should -Match '\A(#[^\r\n]*\r?\n)*Set-StrictMode -Version Latest\r?\n'
    }

    It 'carries the unmodified Apache-2.0 text, its notices and matching manifest metadata (0.7.0)' {
        $root = $script:root
        $text = [IO.File]::ReadAllText((Join-Path $root 'LICENSE')).Replace("`r`n", "`n")
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes($text))).ToLowerInvariant()
        $hash | Should -Be 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30' -Because 'LICENSE must be the official text from apache.org'
        foreach ($name in 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'CONTRIBUTING.md', 'SECURITY.md') { Join-Path $root $name | Should -Exist }
        $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $script:moduleRoot 'M365.Provisioning.psd1')
        $manifest.PrivateData.PSData.LicenseUri | Should -Match '/LICENSE$'
        $manifest.Copyright | Should -Match 'Apache License, Version 2\.0'
        $manifest.Copyright | Should -Not -Match 'All rights reserved'
        # No legal entity is named as holder of the whole toolkit (corrected after e13c660). From 0.7.1 the
        # ITECH-derived portions are Apache-2.0 with ITECH Development Charities kept as their copyright holder, and
        # the source's historical notice is preserved as a record.
        $manifest.Copyright | Should -Match 'contributors; portions \(c\) ITECH Development Charities'
        $notice = Get-Content -LiteralPath (Join-Path $root 'NOTICE') -Raw
        $notice | Should -Not -Match '(?m)^Copyright \d{4} ITECH'
        $notice | Should -Match '(?m)^Portions Copyright \(c\) ITECH Development Charities\.'
        $notice | Should -Match ([regex]::Escape('(c) ITECH Development Charities. All rights reserved.'))
        $notice | Should -Not -Match 'LicenseRef|not relicensed'
        $build = Get-Content -LiteralPath (Join-Path $root 'scripts/Build-M365ProvisioningPackage.ps1') -Raw
        foreach ($name in 'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md') { $build | Should -Match "Path = '$([regex]::Escape($name))'" }
    }

    It 'never wraps paged results in a single-element array (comma operator on -All output)' {
        $graph = Get-Content -LiteralPath (Join-Path $script:moduleRoot 'Private/Graph.ps1') -Raw
        $graph | Should -Not -Match '(?m)^\s*,\s*\$items'
    }
}

Describe 'Package build (0.7.0)' {
    It 'writes an SPDX 2.3 bill of materials matching the manifest, marks the distribution, and never overwrites' {
        $out = Join-Path $TestDrive 'pkg'
        $result = & (Join-Path $script:root 'scripts/Build-M365ProvisioningPackage.ps1') -OutputDirectory $out -AllowDirty
        $result.distribution | Should -Be 'InternalCandidate'
        Split-Path -Leaf $result.package | Should -Match '-internal\.zip$'
        $release = & (Join-Path $script:root 'scripts/Build-M365ProvisioningPackage.ps1') -OutputDirectory (Join-Path $TestDrive 'rel') -Distribution Release -AllowDirty
        Split-Path -Leaf $release.package | Should -Be "M365.Provisioning-$($release.version).zip"
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($result.package)
        try {
            $read = { param($name) $r = [IO.StreamReader]::new($zip.GetEntry($name).Open()); try { $r.ReadToEnd() } finally { $r.Dispose() } }
            $manifest = (& $read 'package-manifest.json') | ConvertFrom-Json
            $sbomText = & $read 'sbom.spdx.json'
        }
        finally { $zip.Dispose() }
        $sbom = $sbomText | ConvertFrom-Json
        $sbom.spdxVersion | Should -Be 'SPDX-2.3'
        $manifest.envelopeSchemaVersion | Should -Be '2.0'
        $manifest.license | Should -Be 'Apache-2.0'
        $sbomText | Should -Not -Match 'LicenseRef'
        $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($sbomText))).ToLowerInvariant()
        $manifest.sbom.sha256 | Should -Be $sha
        @($sbom.files.fileName | ForEach-Object { $_.Substring(2) } | Sort-Object) | Should -Be @($manifest.files.path | Sort-Object)
        $binding = $sbom.files | Where-Object fileName -eq './src/M365.Provisioning/Public/Test-M365TenantBinding.ps1'
        $binding.licenseConcluded | Should -Be 'Apache-2.0'
        $binding.licenseInfoInFiles | Should -Be @('Apache-2.0')
        $binding.copyrightText | Should -Match 'ITECH Development Charities'
        @($sbom.files.licenseConcluded | Sort-Object -Unique) | Should -Be @('Apache-2.0')
        { & (Join-Path $script:root 'scripts/Build-M365ProvisioningPackage.ps1') -OutputDirectory $out -AllowDirty } | Should -Throw '*immutable*'
    }
}

Describe 'Source license headers (0.7.1)' {
    It 'starts every PowerShell source file with the Apache-2.0 SPDX identifier, and keeps ITECH attribution' {
        $files = @(Get-ChildItem -LiteralPath (Join-Path $script:root 'src'), (Join-Path $script:root 'scripts'), (Join-Path $script:root 'tests') -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1')
        $files.Count | Should -BeGreaterThan 30
        foreach ($file in $files) {
            (Get-Content -LiteralPath $file.FullName -TotalCount 1) | Should -Be '# SPDX-License-Identifier: Apache-2.0' -Because $file.Name
        }
        foreach ($relative in 'src/M365.Provisioning/Private/Graph.ps1', 'src/M365.Provisioning/Private/Common.ps1', 'src/M365.Provisioning/Public/Test-M365TenantBinding.ps1', 'tests/Invoke-CiPesterValidation.ps1', 'tests/Invoke-CiAnalyzerGate.ps1', '.github/workflows/pester.yml') {
            (Get-Content -LiteralPath (Join-Path $script:root $relative) -TotalCount 2)[1] | Should -Match '^# Portions Copyright \(c\) ITECH Development Charities' -Because $relative
        }
    }
}
