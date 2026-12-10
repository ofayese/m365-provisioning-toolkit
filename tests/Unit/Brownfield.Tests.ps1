# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:configPath = Get-TkExamplePath 'brownfield-adoption.example.json'
}

Describe 'Brownfield adoption' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
    }

    It 'reports NoChanges when the tenant already matches the desired state' {
        Add-TkBrownfieldRouteSet -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'NoChanges'
        @($plan.actions) | Should -BeNullOrEmpty
    }

    It 'treats the converged state as idempotent: apply with its digest sends no write' {
        Add-TkBrownfieldRouteSet -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $result = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $plan.digest -Apply -Confirm:$false
        $result.status | Should -Be 'NoChanges'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'adopts additively: tags the application (Adoption tier), consents, grants and adds the library' {
        Add-TkBrownfieldRouteSet
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.actions.operation) | Should -Be @('AdoptApplication', 'GrantApplicationPermission', 'CreateApplicationGrant', 'CreateLibrary')
        $update = $plan.actions[0]
        $update.tier | Should -Be 'Adoption'
        $update.method | Should -Be 'PATCH'
        @($update.body.Keys) | Should -Be @('tags')
        $update.body.tags | Should -Be @('m365prov:key:existing-reporting-app')
        $update.rollback.body.tags.Count | Should -Be 0
        # A site grant keeps the documented grantedToIdentities array (site-post-permissions).
        $plan.actions[2].body.grantedToIdentities[0].application.id | Should -Be '22222222-2222-2222-2222-222222222222'
        $plan.actions[2].body.Keys | Should -Not -Contain 'grantedToV2'
    }

    It 'never removes undeclared permissions; it reports them as drift' {
        Add-TkBrownfieldRouteSet -Converged -ExtraPermission
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'NoChanges'
        $drift = @($plan.findings | Where-Object kind -eq 'Drift')
        $drift.Count | Should -Be 1
        $drift[0].message | Should -Match 'not declared'
        $plan.summary.drift | Should -Be 1
    }

    It 'leaves a grant higher than desired in place and reports it as drift' {
        Add-TkBrownfieldRouteSet -Converged -GrantRole 'write'
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.actions) | Should -BeNullOrEmpty
        @($plan.findings | Where-Object { $_.kind -eq 'Drift' -and $_.message -match 'more than the desired' }).Count | Should -Be 1
    }

    It 'warns about an expiring credential without ever copying credential material' {
        Add-TkBrownfieldRouteSet -Converged
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.findings | Where-Object { $_.kind -eq 'Warning' -and $_.message -match 'expiring' }).Count | Should -Be 1
        $json = $plan | ConvertTo-Json -Depth 50
        $json | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $json | Should -Not -Match 'secretText'
    }

    It 'blocks adoption when the appId does not exist' {
        Add-TkBrownfieldRouteSet -Converged
        Add-TkRoute -Pattern ('^v1\.0/applications\?' + (Get-TkFilter "appId eq '22222222-2222-2222-2222-222222222222'")) -Response @{ value = @() }
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'Blocked'
        @($plan.findings | Where-Object kind -eq 'Blocked').resourceKey | Should -Contain 'application:existing-reporting-app'
    }
}

Describe 'Ownership safeguards' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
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

Describe 'Recovery after a partial apply' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        function Add-TkAdoptionWriteRouteSet {
            Add-TkRoute -Method PATCH -Pattern '^v1\.0/applications/app-object-2$' -Response @{}
            Add-TkRoute -Method POST -Pattern 'appRoleAssignedTo$' -Response { @{ id = (New-TkId) } }
            Add-TkGrantStoreRouteSet
            Add-TkRoute -Method POST -Pattern '^v1\.0/sites/site-fin/lists$' -Response @{ id = 'list-qr' }
        }
        $script:applyArgs = @{ Path = $script:configPath; Apply = $true; AllowAdminConsent = $true; AllowPermissionGrant = $true; AllowAdoption = $true; Confirm = $false }
    }

    It 'stops at the failed grant, then a fresh plan proposes only the work that is left and completes it' {
        Add-TkBrownfieldRouteSet
        Add-TkAdoptionWriteRouteSet
        Add-TkRoute -Method POST -Pattern '^v1\.0/sites/site-fin/permissions$' -Status 403
        $first = New-M365ProvisioningPlan -Path $script:configPath
        $partial = Invoke-M365ProvisioningPlan @script:applyArgs -ExpectedPlanDigest $first.digest
        $partial.status | Should -Be 'PartiallyApplied'
        @($partial.entries | ForEach-Object { "$($_.operation)=$($_.status)" }) | Should -Be @(
            'AdoptApplication=Succeeded', 'GrantApplicationPermission=Succeeded', 'CreateApplicationGrant=Failed', 'CreateLibrary=NotRun')

        # The tenant now holds what the succeeded actions created; nothing else.
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkBrownfieldRouteSet -Tagged -Consented
        Add-TkAdoptionWriteRouteSet

        # The approval of the first plan is stale: the state it was computed from no longer exists.
        $stale = Invoke-M365ProvisioningPlan @script:applyArgs -ExpectedPlanDigest $first.digest
        $stale.reasons -join ' ' | Should -Match 'StalePlan'
        Get-TkWriteCall | Should -BeNullOrEmpty

        $second = New-M365ProvisioningPlan -Path $script:configPath
        @($second.actions.operation) | Should -Be @('CreateApplicationGrant', 'CreateLibrary')
        $second.digest | Should -Not -Be $first.digest
        $done = Invoke-M365ProvisioningPlan @script:applyArgs -ExpectedPlanDigest $second.digest
        $done.status | Should -Be 'Succeeded'
        @(Get-TkWriteCall | ForEach-Object { "$($_.Method) $($_.Uri)" }) | Should -Be @(
            'POST v1.0/sites/site-fin/permissions', 'POST v1.0/sites/site-fin/lists')
        ($done.entries | Where-Object operation -eq 'CreateApplicationGrant').verification.status | Should -Be 'Verified'
    }

    It 'does not repeat succeeded identity changes when re-applied: no second PATCH or consent' {
        Add-TkBrownfieldRouteSet -Tagged -Consented
        Add-TkAdoptionWriteRouteSet
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        @($plan.actions.operation) | Should -Not -Contain 'AdoptApplication'
        @($plan.actions.operation) | Should -Not -Contain 'UpdateApplication'
        @($plan.actions.operation) | Should -Not -Contain 'GrantApplicationPermission'
    }
}
