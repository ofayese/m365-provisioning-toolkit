# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:configPath = Get-TkExamplePath 'greenfield.example.json'
}

Describe 'Apply authorization' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        $script:plan = New-M365ProvisioningPlan -Path $script:configPath
        $global:TkGraph.Calls.Clear()
        $script:full = @{ Path = $script:configPath; ExpectedPlanDigest = $script:plan.digest; AllowAdminConsent = $true; AllowPermissionGrant = $true; Confirm = $false }
    }

    It 'changes nothing without -Apply' {
        $p = $script:full.Clone(); $p.Remove('Confirm')
        $result = Invoke-M365ProvisioningPlan @p
        $result.status | Should -Be 'AuthorizationRequired'
        $result.reasons -join ' ' | Should -Match 'ApplyNotRequested'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'refuses a stale approval when the tenant changed after the plan was reviewed' {
        Add-TkRoute -Pattern (Get-TkFilter "mailNickname eq 'records'") -Response @{ value = @(@{ id = 'group-new'; displayName = 'Records'; groupTypes = @('Unified') }) }
        Add-TkRoute -Pattern '^v1\.0/groups/group-new/sites/root' -Status 404
        $result = Invoke-M365ProvisioningPlan @script:full -Apply
        $result.status | Should -Be 'AuthorizationRequired'
        $result.reasons[0] | Should -Match '^StalePlan'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'requires <Switch> for <Tier> actions' -ForEach @(
        @{ Switch = 'AllowAdminConsent'; Tier = 'AdminConsent' }
        @{ Switch = 'AllowPermissionGrant'; Tier = 'PermissionGrant' }
    ) {
        $p = $script:full.Clone(); $p.Remove($Switch)
        $result = Invoke-M365ProvisioningPlan @p -Apply
        $result.status | Should -Be 'AuthorizationRequired'
        $result.reasons -join ' ' | Should -Match "-$Switch"
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'previews with -WhatIf and sends no write' {
        $p = $script:full.Clone(); $p.Remove('Confirm')
        $journal = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-whatif-{0}.json" -f [guid]::NewGuid().ToString('N'))
        try {
            $result = Invoke-M365ProvisioningPlan @p -WhatIf -JournalPath $journal
            $result.status | Should -Be 'WhatIf'
            @($result.entries.status | Sort-Object -Unique) | Should -Be 'WhatIf'
            Get-TkWriteCall | Should -BeNullOrEmpty
            (Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json).status | Should -Be 'WhatIf'
        }
        finally { Remove-Item -LiteralPath $journal -ErrorAction SilentlyContinue }
    }

    It 'fails closed when the session lacks a required permission' {
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext -Scopes @('User.Read', 'Application.ReadWrite.All') }
        $result = Invoke-M365ProvisioningPlan @script:full -Apply
        $result.status | Should -Be 'PreconditionFailed'
        @($result.checks | Where-Object status -eq 'FAIL').Count | Should -BeGreaterThan 0
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'treats an unreadable scope list (app-only session) as NOT CHECKED and fails closed' {
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext -Scopes @() }
        $result = Invoke-M365ProvisioningPlan @script:full -Apply
        $result.status | Should -Be 'PreconditionFailed'
        @($result.checks | Where-Object status -eq 'NOT CHECKED').Count | Should -BeGreaterThan 0
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'stops at the first failure, marks the rest NotRun and reports PartiallyApplied' {
        Add-TkRoute -Method POST -Pattern '^v1\.0/sites/site-1/lists$' -Status 403
        $result = Invoke-M365ProvisioningPlan @script:full -Apply
        $result.status | Should -Be 'PartiallyApplied'
        $failed = @($result.entries | Where-Object status -eq 'Failed')
        $failed.Count | Should -Be 1
        $failed[0].operation | Should -Be 'CreateLibrary'
        $failed[0].classification | Should -Not -BeNullOrEmpty
        $failed[0].message | Should -Not -Match 'sensitive'
        $after = [array]::IndexOf(@($result.entries.actionId), $failed[0].actionId)
        @($result.entries[($after + 1)..(@($result.entries).Count - 1)].status | Sort-Object -Unique) | Should -Be 'NotRun'
    }

    It 'never reports success when the first write is refused with 403 (0.6.0 audit)' {
        Add-TkRoute -Method POST -Pattern '.' -Status 403
        Add-TkRoute -Method PATCH -Pattern '.' -Status 403
        $journal = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-403-{0}.json" -f [guid]::NewGuid().ToString('N'))
        try {
            $result = Invoke-M365ProvisioningPlan @script:full -Apply -JournalPath $journal
            $result.status | Should -Be 'Failed'
            @($result.entries | Where-Object status -eq 'Succeeded') | Should -BeNullOrEmpty
            $first = @($result.entries)[0]
            $first.status | Should -Be 'Failed'
            $first.classification | Should -Be 'Authorization'
            $first.verification | Should -BeNullOrEmpty
            $first.rollback | Should -BeNullOrEmpty -Because 'nothing was created, so there is nothing to roll back'
            @($result.entries | Select-Object -Skip 1 | ForEach-Object { $_.status } | Sort-Object -Unique) | Should -Be 'NotRun'
            @(Get-TkWriteCall).Count | Should -Be 1 -Because 'a refused write is not retried and stops the run'
            (Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json).status | Should -Be 'Failed'
        }
        finally { Remove-Item -LiteralPath $journal -ErrorAction SilentlyContinue }
    }

    It 'requires -AllowBeta for sites created through the beta endpoint' {
        $config = Get-Content -LiteralPath $script:configPath -Raw | ConvertFrom-Json -AsHashtable
        $config.sites[0].create = @{ kind = 'CommunicationSite'; displayName = 'Records'; ownerUserPrincipalNames = @('records.owner@contoso.onmicrosoft.com') }
        $config.sites[0].libraries = @()
        $path = New-TkConfigFile -Configuration $config
        try {
            $plan = New-M365ProvisioningPlan -Path $path
            ($plan.actions | Where-Object operation -eq 'CreateSite').beta | Should -BeTrue
            $result = Invoke-M365ProvisioningPlan -Path $path -ExpectedPlanDigest $plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -Confirm:$false
            $result.status | Should -Be 'AuthorizationRequired'
            $result.reasons -join ' ' | Should -Match '-AllowBeta'
            Get-TkWriteCall | Should -BeNullOrEmpty
        }
        finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }
}

Describe 'Tenant binding and the write gate' {
    BeforeEach {
        Reset-TkGraph
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }

    It 'refuses to plan against a different tenant than the configuration names' {
        Add-TkBaselineRouteSet -OrganizationId $global:TkOtherTenant
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext -TenantId $global:TkOtherTenant }
        $err = { New-M365ProvisioningPlan -Path (Get-TkExamplePath 'greenfield.example.json') } | Should -Throw -PassThru
        $err.Exception.Data['Classification'] | Should -Be 'PreconditionFailed'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'reports NotConnected when there is no Graph session' {
        Mock -ModuleName M365.Provisioning Get-MgContext { $null }
        $checks = @(Test-M365TenantBinding -ExpectedTenantId $global:TkTenant)
        ($checks | Where-Object check -eq 'TenantBinding.Organization').status | Should -Be 'FAIL'
    }

    It 'passes binding for the expected tenant and verified domain' {
        Add-TkBaselineRouteSet
        $checks = @(Test-M365TenantBinding -ExpectedTenantId $global:TkTenant -VerifiedDomain 'contoso.onmicrosoft.com')
        @($checks | Where-Object status -eq 'FAIL') | Should -BeNullOrEmpty
    }

    It 'refuses every write outside an authorized apply' -ForEach @('POST', 'PATCH', 'DELETE') {
        $method = $_
        InModuleScope M365.Provisioning -Parameters @{ Method = $method } {
            param($Method)
            $err = $null
            try { $null = Invoke-M365TkGraphRequest -Method $Method -Uri 'v1.0/applications' -Body @{} } catch { $err = $_ }
            $err | Should -Not -BeNullOrEmpty -Because 'a write outside an authorized apply must throw'
            $err.Exception.Data['Classification'] | Should -Be 'MutationNotAuthorized'
        }
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'rejects absolute URIs and unresolved references before sending' -ForEach @('https://graph.microsoft.com/v1.0/me', 'v1.0/sites/{{site|x|id}}', 'v2.0/me') {
        $uri = $_
        InModuleScope M365.Provisioning -Parameters @{ Target = $uri } {
            param($Target)
            $err = $null
            try { $null = Invoke-M365TkGraphRequest -Uri $Target } catch { $err = $_ }
            $err | Should -Not -BeNullOrEmpty -Because 'the URI must be rejected'
        }
        $global:TkGraph.Calls.Count | Should -Be 0
    }

    It 'returns classified errors without service text' {
        Add-TkRoute -Pattern '^v1\.0/organization' -Status 403
        $err = InModuleScope M365.Provisioning { try { Invoke-M365TkGraphRequest -Uri 'v1.0/organization' } catch { $_ } }
        $err.Exception.Message | Should -Match 'HTTP 403'
        $err.Exception.Message | Should -Not -Match 'sensitive'
        $err.Exception.Message | Should -Not -Match ([regex]::Escape($global:TkDecoy))
    }

    It 'retries a throttled read a bounded number of times' {
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        Add-TkRoute -Pattern '^v1\.0/organization' -Status 429
        InModuleScope M365.Provisioning { { Invoke-M365TkGraphRequest -Uri 'v1.0/organization' -RetryCount 3 } | Should -Throw }
        $global:TkGraph.Calls.Count | Should -Be 3
    }
}

Describe 'Grant upgrade' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkBrownfieldRouteSet -Converged
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }

    It 'raises a lower grant with PATCH and records the previous roles for rollback' {
        $config = Get-Content -LiteralPath (Get-TkExamplePath 'brownfield-adoption.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $config.sites[0].applicationGrants[0].roles = @('write')
        $path = New-TkConfigFile -Configuration $config
        try {
            $plan = New-M365ProvisioningPlan -Path $path
            @($plan.actions.operation) | Should -Be @('UpdateApplicationGrant')
            $plan.actions[0].method | Should -Be 'PATCH'
            $plan.actions[0].uri | Should -Be 'v1.0/sites/site-fin/permissions/perm-1'
            $plan.actions[0].body.roles | Should -Be @('write')
            $plan.actions[0].rollback.body.roles | Should -Be @('read')
        }
        finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }
}
