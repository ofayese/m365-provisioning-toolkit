BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:configPath = Get-TkExamplePath 'brownfield-adoption.example.json'
}

Describe 'Brownfield adoption' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRoutes
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
    }

    It 'reports NoChanges when the tenant already matches the desired state' {
        Add-TkBrownfieldRoutes -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'NoChanges'
        @($plan.actions) | Should -BeNullOrEmpty
    }

    It 'treats the converged state as idempotent: apply with its digest sends no write' {
        Add-TkBrownfieldRoutes -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $result = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $plan.digest -Apply -Confirm:$false
        $result.status | Should -Be 'NoChanges'
        Get-TkWrites | Should -BeNullOrEmpty
    }

    It 'adopts additively: tags the application, consents, grants and adds the library' {
        Add-TkBrownfieldRoutes
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.actions.operation) | Should -Be @('UpdateApplication', 'GrantApplicationPermission', 'CreateApplicationGrant', 'CreateLibrary')
        $update = $plan.actions[0]
        $update.method | Should -Be 'PATCH'
        @($update.body.Keys) | Should -Be @('tags')
        $update.body.tags | Should -Be @('m365prov:key:existing-reporting-app')
        $update.rollback.body.tags.Count | Should -Be 0
        # A site grant keeps the documented grantedToIdentities array (site-post-permissions).
        $plan.actions[2].body.grantedToIdentities[0].application.id | Should -Be '22222222-2222-2222-2222-222222222222'
        $plan.actions[2].body.Keys | Should -Not -Contain 'grantedToV2'
    }

    It 'never removes undeclared permissions; it reports them as drift' {
        Add-TkBrownfieldRoutes -Converged -ExtraPermission
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'NoChanges'
        $drift = @($plan.findings | Where-Object kind -eq 'Drift')
        $drift.Count | Should -Be 1
        $drift[0].message | Should -Match 'not declared'
        $plan.summary.drift | Should -Be 1
    }

    It 'leaves a grant higher than desired in place and reports it as drift' {
        Add-TkBrownfieldRoutes -Converged -GrantRole 'write'
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.actions) | Should -BeNullOrEmpty
        @($plan.findings | Where-Object { $_.kind -eq 'Drift' -and $_.message -match 'more than the desired' }).Count | Should -Be 1
    }

    It 'warns about an expiring credential without ever copying credential material' {
        Add-TkBrownfieldRoutes -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.findings | Where-Object { $_.kind -eq 'Warning' -and $_.message -match 'expiring' }).Count | Should -Be 1
        $json = $plan | ConvertTo-Json -Depth 50
        $json | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $json | Should -Not -Match 'secretText'
    }

    It 'blocks adoption when the appId does not exist' {
        Add-TkBrownfieldRoutes -Converged
        Add-TkRoute -Pattern ('^v1\.0/applications\?' + (Get-TkFilter "appId eq '22222222-2222-2222-2222-222222222222'")) -Response @{ value = @() }
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'Blocked'
        @($plan.findings | Where-Object kind -eq 'Blocked').resourceKey | Should -Contain 'application:existing-reporting-app'
    }
}

Describe 'Ownership safeguards' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRoutes
        Add-TkGreenfieldDiscoveryRoutes
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }

    It 'never adopts an application by display name alone, and drops every action that depends on it' {
        Add-TkRoute -Pattern (Get-TkFilter "displayName eq 'Contoso Document Connector'") -Response @{ value = @(@{ id = 'app-x'; appId = 'eeeeeeee-0000-0000-0000-000000000001'; displayName = 'Contoso Document Connector' }) }
        Add-TkRoute -Pattern (Get-TkFilter "appId eq 'eeeeeeee-0000-0000-0000-000000000001'") -Response @{ value = @() }
        $plan = New-M365ProvisioningPlan -Path (Get-TkExamplePath 'greenfield.example.json')
        $plan.status | Should -Be 'Blocked'
        @($plan.actions | Where-Object { ($_ | ConvertTo-Json -Depth 20) -match '\{\{(app|sp)\|document-connector' }) | Should -BeNullOrEmpty
        @($plan.actions.operation) | Should -Not -Contain 'CreateApplication'
        @($plan.actions.operation) | Should -Not -Contain 'CreateApplicationGrant'
        @($plan.actions.operation) | Should -Contain 'CreateGroupSite'
    }

    It 'blocks when two applications carry the same management tag' {
        $twin = @{ id = 'app-a'; appId = 'eeeeeeee-0000-0000-0000-00000000000a'; displayName = 'A' }
        Add-TkRoute -Pattern (Get-TkFilter "tags/any(t:t eq 'm365prov:key:document-connector')") -Response @{ value = @($twin, @{ id = 'app-b'; appId = 'eeeeeeee-0000-0000-0000-00000000000b'; displayName = 'B' }) }
        $plan = New-M365ProvisioningPlan -Path (Get-TkExamplePath 'greenfield.example.json')
        $plan.status | Should -Be 'Blocked'
        (@($plan.findings | Where-Object kind -eq 'Blocked')[0].message) | Should -Match 'AmbiguousApplication'
    }

    It 'blocks a group site whose mailNickname already belongs to another group' {
        Add-TkRoute -Pattern (Get-TkFilter "mailNickname eq 'records'") -Response @{ value = @(@{ id = 'group-old'; displayName = 'Records'; groupTypes = @('Unified') }) }
        Add-TkRoute -Pattern '^v1\.0/groups/group-old/sites/root' -Response @{ id = 'site-old'; webUrl = 'https://contoso.sharepoint.com/sites/records2' }
        $plan = New-M365ProvisioningPlan -Path (Get-TkExamplePath 'greenfield.example.json')
        $plan.status | Should -Be 'Blocked'
        @($plan.actions.operation) | Should -Not -Contain 'CreateGroupSite'
    }
}
