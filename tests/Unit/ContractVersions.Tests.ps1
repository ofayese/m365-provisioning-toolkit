# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:schemaDir = (Resolve-Path "$PSScriptRoot/../../src/M365.Provisioning/schemas").Path
    $script:v1 = Join-Path $script:schemaDir 'm365-provisioning.envelope.v1.schema.json'
    $script:v2 = Join-Path $script:schemaDir 'm365-provisioning.envelope.v2.schema.json'
    function Get-TkEnvelope {
        param([string]$Version, [string]$Status, [int]$ExitCode, [string]$Mode = 'Apply')
        [ordered]@{
            schemaVersion = $Version; tool = 'M365.Provisioning'; toolVersion = '0.0.0-test'; mode = $Mode
            status = $Status; exitCode = $ExitCode; correlationId = '00000000-0000-4000-8000-000000000000'
            startedUtc = '2026-01-01T00:00:00Z'; completedUtc = '2026-01-01T00:00:01Z'; message = $null; data = $null
        } | ConvertTo-Json -Depth 5
    }
}

Describe 'Setup envelope schema versions (0.7.0)' {
    It 'keeps schema 1.0 unchanged for historical envelopes: no AppliedUnverified and no exit 8 under 1.0' {
        $schema = Get-Content -LiteralPath $script:v1 -Raw | ConvertFrom-Json -AsHashtable
        $schema.properties.schemaVersion.const | Should -Be '1.0'
        $schema.properties.status.enum | Should -Not -Contain 'AppliedUnverified'
        $schema.properties.exitCode.maximum | Should -Be 7
    }

    It 'validates a historical 1.0 envelope under its original schema' {
        Test-Json -Json (Get-TkEnvelope '1.0' 'Succeeded' 0) -SchemaFile $script:v1 | Should -BeTrue
        Test-Json -Json (Get-TkEnvelope '1.0' 'PartiallyApplied' 7) -SchemaFile $script:v1 | Should -BeTrue
    }

    It 'accepts AppliedUnverified with exit 8 under 2.0 only' {
        Test-Json -Json (Get-TkEnvelope '2.0' 'AppliedUnverified' 8) -SchemaFile $script:v2 | Should -BeTrue
        Test-Json -Json (Get-TkEnvelope '1.0' 'AppliedUnverified' 8) -SchemaFile $script:v1 -ErrorAction SilentlyContinue | Should -BeFalse
        Test-Json -Json (Get-TkEnvelope '2.0' 'AppliedUnverified' 0) -SchemaFile $script:v2 -ErrorAction SilentlyContinue | Should -BeFalse
    }

    It 'does not let a 2.0 envelope pass as 1.0, nor a 1.0 envelope as 2.0' {
        Test-Json -Json (Get-TkEnvelope '2.0' 'Succeeded' 0) -SchemaFile $script:v1 -ErrorAction SilentlyContinue | Should -BeFalse
        Test-Json -Json (Get-TkEnvelope '1.0' 'Succeeded' 0) -SchemaFile $script:v2 -ErrorAction SilentlyContinue | Should -BeFalse
    }
}

Describe 'ConvertFrom-M365SetupEnvelope' {
    It 'reads a historical 1.0 envelope' {
        $r = Get-TkEnvelope '1.0' 'Succeeded' 0 | ConvertFrom-M365SetupEnvelope
        $r.schemaVersion | Should -Be '1.0'
        $r.outcome | Should -Be 'Completed'
        $r.succeeded | Should -BeTrue
    }

    It 'never reports AppliedUnverified as success' {
        $r = Get-TkEnvelope '2.0' 'AppliedUnverified' 8 | ConvertFrom-M365SetupEnvelope
        $r.outcome | Should -Be 'AppliedUnverified'
        $r.succeeded | Should -BeFalse
        $r.requiresReconciliation | Should -BeTrue
        $r.exitCode | Should -Be 8
    }

    It 'classifies failure and not-applied outcomes' {
        (Get-TkEnvelope '2.0' 'PartiallyApplied' 7 | ConvertFrom-M365SetupEnvelope).outcome | Should -Be 'Failed'
        (Get-TkEnvelope '2.0' 'AuthorizationRequired' 6 | ConvertFrom-M365SetupEnvelope).outcome | Should -Be 'NotApplied'
        (Get-TkEnvelope '2.0' 'UnexpectedError' 1 | ConvertFrom-M365SetupEnvelope).outcome | Should -Be 'Error'
    }

    It 'refuses an unsupported future version instead of guessing' {
        { Get-TkEnvelope '3.0' 'Succeeded' 0 | ConvertFrom-M365SetupEnvelope } | Should -Throw '*UnsupportedEnvelopeVersion*'
        { '{"tool":"M365.Provisioning"}' | ConvertFrom-M365SetupEnvelope } | Should -Throw '*UnsupportedEnvelopeVersion*'
    }

    It 'refuses an envelope whose content breaks its declared version' {
        { Get-TkEnvelope '1.0' 'AppliedUnverified' 8 | ConvertFrom-M365SetupEnvelope } | Should -Throw '*InvalidEnvelope*'
        { 'not json' | ConvertFrom-M365SetupEnvelope } | Should -Throw '*InvalidEnvelope*'
    }
}

Describe 'Ownership and adoption (0.7.0)' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        $config = Get-Content -LiteralPath (Get-TkExamplePath 'brownfield-adoption.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $script:adoptPath = Join-Path $TestDrive 'adopt.json'
        Set-Content -LiteralPath $script:adoptPath -Value ($config | ConvertTo-Json -Depth 50) -Encoding utf8
        $config.applications[0].adoption = 'ExternallyManaged'
        $config.sites[0].adoption = 'ExternallyManaged'
        $script:externalPath = Join-Path $TestDrive 'external.json'
        Set-Content -LiteralPath $script:externalPath -Value ($config | ConvertTo-Json -Depth 50) -Encoding utf8
    }

    It 'never proposes a management tag, or any change, for an externally managed resource' {
        Add-TkBrownfieldRouteSet
        $plan = New-M365ProvisioningPlan -Path $script:externalPath
        @($plan.actions) | Should -BeNullOrEmpty
        @($plan.actions | Where-Object { $_.body -and $_.body.Contains('tags') }) | Should -BeNullOrEmpty
        @($plan.findings | Where-Object { $_.kind -eq 'Drift' -and $_.message -match 'externally managed' }).Count | Should -BeGreaterThan 0
        ($plan.ownership | Where-Object resourceKey -eq 'application:existing-reporting-app').ownership | Should -Be 'ExternallyManaged'
        ($plan.ownership | Where-Object resourceKey -eq 'site:finance').ownership | Should -Be 'ExternallyManaged'
    }

    It 'treats export as discovery: an exported untagged application re-plans to no tag proposal' {
        Add-TkBrownfieldRouteSet
        $out = Join-Path $TestDrive 'exported.json'
        $null = Export-M365ProvisioningConfiguration -TenantId '11111111-1111-1111-1111-111111111111' -ApplicationAppId '22222222-2222-2222-2222-222222222222' -SiteUrl 'https://contoso.sharepoint.com/sites/finance' -OutputPath $out
        $plan = New-M365ProvisioningPlan -Path $out
        @($plan.actions.operation) | Should -Not -Contain 'AdoptApplication'
        @($plan.actions) | Should -BeNullOrEmpty
    }

    It 'proposes adoption only for AdoptExisting, as an Adoption-tier action recorded as Adopted' {
        Add-TkBrownfieldRouteSet
        $plan = New-M365ProvisioningPlan -Path $script:adoptPath
        $adopt = @($plan.actions | Where-Object operation -eq 'AdoptApplication')
        $adopt.Count | Should -Be 1
        $adopt[0].tier | Should -Be 'Adoption'
        ($plan.ownership | Where-Object resourceKey -eq 'application:existing-reporting-app').ownership | Should -Be 'Adopted'
    }

    It 'refuses to apply an adoption without -AllowAdoption and sends no write' {
        Add-TkBrownfieldRouteSet
        $plan = New-M365ProvisioningPlan -Path $script:adoptPath
        $r = Invoke-M365ProvisioningPlan -Path $script:adoptPath -ExpectedPlanDigest $plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -Confirm:$false
        $r.status | Should -Be 'AuthorizationRequired'
        $r.reasons -join ' ' | Should -Match 'AllowAdoption'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'binds ownership records into the plan digest' {
        Add-TkBrownfieldRouteSet
        $a = New-M365ProvisioningPlan -Path $script:adoptPath
        $e = New-M365ProvisioningPlan -Path $script:externalPath
        $a.digest | Should -Not -Be $e.digest
    }

    It 'requires appId for ExternallyManaged' {
        $config = Get-Content -LiteralPath $script:externalPath -Raw | ConvertFrom-Json -AsHashtable
        $config.applications[0].Remove('appId')
        $path = Join-Path $TestDrive 'no-appid.json'
        Set-Content -LiteralPath $path -Value ($config | ConvertTo-Json -Depth 50) -Encoding utf8
        @(Test-M365ProvisioningConfiguration -Path $path | Where-Object { $_.status -eq 'FAIL' -and $_.message -match 'ExternallyManaged requires appId' }).Count | Should -Be 1
    }
}
