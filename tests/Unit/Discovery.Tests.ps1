# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
}

Describe 'Read-only discovery, state, export and drift' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }
    AfterEach { Get-TkWriteCall | Should -BeNullOrEmpty -Because 'discovery never writes' }

    It 'describes the session and organization without exposing the token or account' {
        $discovery = Get-M365TenantDiscovery
        $discovery.organization.id | Should -Be $global:TkTenant
        $discovery.session.tenantId | Should -Be $global:TkTenant
        $json = $discovery | ConvertTo-Json -Depth 20
        $json | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $json | Should -Not -Match 'operator@contoso.com'
    }

    It 'reports an application with consent state and credential metadata only' {
        Add-TkBrownfieldRouteSet -Converged
        $state = Get-M365ApplicationState -AppId '22222222-2222-2222-2222-222222222222'
        $state | Should -Not -BeNullOrEmpty
        $json = $state | ConvertTo-Json -Depth 20
        $json | Should -Match 'sp-client-2'
        $json | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $json | Should -Not -Match '"hint"'
    }

    It 'reports a site with its libraries and Selected grants' {
        Add-TkBrownfieldRouteSet -Converged
        $state = Get-M365SiteState -Url 'https://contoso.sharepoint.com/sites/finance'
        $library = @($state.libraries | Where-Object name -eq 'Quarterly Reports')
        $library.Count | Should -Be 1
        $library[0].driveId | Should -Be 'drive-qr'
        @($state.applicationGrants).Count | Should -Be 1
        $state.applicationGrants[0].roles | Should -Be @('read')
    }

    It 'exports adopted state that validates against the schema and re-plans to NoChanges' {
        Add-TkBrownfieldRouteSet -Converged
        $out = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-export-{0}.json" -f [guid]::NewGuid().ToString('N'))
        try {
            $null = Export-M365ProvisioningConfiguration -TenantId $global:TkTenant -ApplicationAppId '22222222-2222-2222-2222-222222222222' -SiteUrl 'https://contoso.sharepoint.com/sites/finance' -OutputPath $out
            @(Test-M365ProvisioningConfiguration -Path $out | Where-Object status -eq 'FAIL') | Should -BeNullOrEmpty
            $exported = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json -AsHashtable
            # 0.7.0: export is discovery, not adoption.
            $exported.applications[0].adoption | Should -Be 'ExternallyManaged'
            $exported.sites[0].adoption | Should -Be 'ExternallyManaged'
            $exported.sites[0].applicationGrants[0].applicationKey | Should -Be $exported.applications[0].key
            (New-M365ProvisioningPlan -Path $out).status | Should -Be 'NoChanges'
        }
        finally { Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue }
    }

    It 'detects drift when the tenant differs from the desired state, and none when it matches' {
        $config = Get-TkExamplePath 'brownfield-adoption.example.json'
        Add-TkBrownfieldRouteSet
        $drift = Test-M365ProvisioningDrift -Path $config
        $drift.driftDetected | Should -BeTrue
        @($drift.missing).Count | Should -BeGreaterThan 0
        Reset-TkGraph; Add-TkBaselineRouteSet; Add-TkBrownfieldRouteSet -Converged
        (Test-M365ProvisioningDrift -Path $config).driftDetected | Should -BeFalse
    }

    It 'lists required permissions from a configuration without contacting Microsoft 365' {
        $global:TkGraph.Calls.Clear()
        $required = @(Get-M365ProvisioningRequiredScope -Path (Get-TkExamplePath 'greenfield.example.json') -IncludeWrite)
        $global:TkGraph.Calls.Count | Should -Be 0
        @($required.requirement) | Should -Contain 'WriteSelectedGrants'
        @($required | Where-Object { -not $_.anyOf }) | Should -BeNullOrEmpty
    }
}
