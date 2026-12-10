# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    function script:Get-Base { Get-Content -LiteralPath (Get-TkExamplePath 'greenfield.example.json') -Raw | ConvertFrom-Json -AsHashtable }
    function script:Test-Mutated {
        param([scriptblock]$Mutation)
        $config = Get-Base
        & $Mutation $config
        @(Test-M365ProvisioningConfiguration -Json ($config | ConvertTo-Json -Depth 50))
    }
}

Describe 'Configuration validation' {
    It 'accepts the example <_>' -ForEach @('greenfield.example.json', 'brownfield-adoption.example.json') {
        $checks = @(Test-M365ProvisioningConfiguration -Path (Get-TkExamplePath $_))
        @($checks | Where-Object status -eq 'FAIL') | Should -BeNullOrEmpty
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'an unknown property'; Check = 'Configuration.Schema'; Mutation = { param($c) $c.unexpected = 1 } }
        @{ Name = 'a non-GUID tenant'; Check = 'Configuration.Schema'; Mutation = { param($c) $c.tenant.tenantId = 'contoso' } }
        @{ Name = 'a site outside SharePoint'; Check = 'Configuration.Schema'; Mutation = { param($c) $c.sites[0].url = 'https://example.com/sites/records' } }
        @{ Name = 'an unknown grant role'; Check = 'Configuration.Schema'; Mutation = { param($c) $c.oneDrive[0].folders[0].applicationGrants[0].roles = @('admin') } }
        @{ Name = 'AdoptExisting without appId'; Check = 'Configuration.Semantics'; Mutation = { param($c) $c.applications[0].adoption = 'AdoptExisting' } }
        @{ Name = 'duplicate application keys'; Check = 'Configuration.Semantics'; Mutation = { param($c) $c.applications += $c.applications[0] } }
        @{ Name = 'a grant to an undeclared application'; Check = 'Configuration.Semantics'; Mutation = { param($c) $c.oneDrive[0].folders[0].applicationGrants[0].applicationKey = 'missing-app' } }
        @{ Name = 'a folder path that climbs out of its library'; Check = 'Configuration.Semantics'; Mutation = { param($c) $c.oneDrive[0].folders[0].path = 'Connector/../Other' } }
        @{ Name = 'a group site without mailNickname'; Check = 'Configuration.Semantics'; Mutation = { param($c) $c.sites[0].create.Remove('mailNickname') } }
    ) {
        $checks = Test-Mutated -Mutation $Mutation
        ($checks | Where-Object check -eq $Check).status | Should -Be 'FAIL'
    }

    It 'reports unparseable JSON as a FAIL, not an exception' {
        $checks = @(Test-M365ProvisioningConfiguration -Json '{ not json')
        @($checks | Where-Object status -eq 'FAIL').Count | Should -BeGreaterThan 0
    }

    It 'refuses to import an invalid configuration' {
        $config = Get-Base
        $config.applications[0].adoption = 'AdoptExisting'
        $path = New-TkConfigFile -Configuration $config
        try { { Import-M365ProvisioningConfiguration -Path $path } | Should -Throw '*InvalidConfiguration*' }
        finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }

    It 'binds a digest to the configuration content, independent of key order and formatting' {
        $a = Import-M365ProvisioningConfiguration -Path (Get-TkExamplePath 'greenfield.example.json')
        $reordered = Get-Base
        $sorted = [ordered]@{}
        foreach ($k in @($reordered.Keys | Sort-Object -Descending)) { $sorted[$k] = $reordered[$k] }
        $b = Import-M365ProvisioningConfiguration -Json ($sorted | ConvertTo-Json -Depth 50 -Compress)
        $b._meta.digest | Should -Be $a._meta.digest
        $reordered.sites[0].libraries[0].name = 'Agreements'
        (Import-M365ProvisioningConfiguration -Json ($reordered | ConvertTo-Json -Depth 50))._meta.digest | Should -Not -Be $a._meta.digest
    }
}

Describe 'Canonical digest' {
    It 'is identical for a hashtable and the same data parsed from JSON' {
        InModuleScope M365.Provisioning {
            $table = [ordered]@{ b = 2; a = @(1, 'x', $true); c = @{ z = $null; y = 1.50 } }
            $parsed = '{"c":{"y":1.5,"z":null},"a":[1,"x",true],"b":2}' | ConvertFrom-Json
            Get-M365TkDigest -InputObject $table | Should -Be (Get-M365TkDigest -InputObject $parsed)
            Get-M365TkDigest -InputObject $table | Should -Match '^[0-9a-f]{64}$'
        }
    }

    It 'distinguishes array order, which is meaningful' {
        InModuleScope M365.Provisioning {
            Get-M365TkDigest -InputObject @{ a = @(1, 2) } | Should -Not -Be (Get-M365TkDigest -InputObject @{ a = @(2, 1) })
        }
    }

    It 'normalizes dates to UTC' {
        InModuleScope M365.Provisioning {
            $utc = [datetime]::new(2026, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)
            Get-M365TkDigest -InputObject @{ t = $utc } | Should -Be (Get-M365TkDigest -InputObject @{ t = $utc.ToLocalTime() })
        }
    }
}
