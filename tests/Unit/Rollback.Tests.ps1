# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
}

Describe 'Rollback from an apply journal' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        $config = Get-TkExamplePath 'greenfield.example.json'
        $plan = New-M365ProvisioningPlan -Path $config
        $script:journalPath = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-apply-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:rollbackJournal = $script:journalPath -replace 'apply', 'rollback'
        $applied = Invoke-M365ProvisioningPlan -Path $config -ExpectedPlanDigest $plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath $script:journalPath -Confirm:$false
        $applied.status | Should -Be 'Succeeded'
        $global:TkGraph.Calls.Clear()
        Add-TkRoute -Method DELETE -Pattern '.' -Response $null
        Add-TkGrantStoreRouteSet
        Add-TkRoute -Pattern '/items/id-\d{4}/children\?' -Response @{ value = @() }
    }
    AfterEach { Remove-Item -LiteralPath $script:journalPath, $script:rollbackJournal -ErrorAction SilentlyContinue }

    It 'derives a reverse-order, destructive-tier plan without contacting Microsoft 365' {
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $global:TkGraph.Calls.Count | Should -Be 0
        $rollback.kind | Should -Be 'rollbackPlan'
        @($rollback.actions.tier | Sort-Object -Unique) | Should -Be 'Destructive'
        @($rollback.actions.method | Sort-Object -Unique) | Should -Be 'DELETE'
        $rollback.actions[0].sourceActionId | Should -Be 'A016'
        $rollback.actions[-1].uri | Should -Be 'v1.0/applications/app-object-1'
        @($rollback.actions | Where-Object operation -eq 'RollbackCreateFolder' | ForEach-Object { $_.precondition } | Sort-Object -Unique) | Should -Be 'EmptyFolder'
        ($rollback.actions | Where-Object operation -eq 'RollbackCreateGroupSite').uri | Should -Be 'v1.0/groups/group-1'
        (Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath).digest | Should -Be $rollback.digest
    }

    It 'requires -AllowDestructive and the rollback digest' {
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -Confirm:$false
        $result.status | Should -Be 'AuthorizationRequired'
        $result.reasons -join ' ' | Should -Match 'AllowDestructive'
        $stale = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest ('0' * 64) -Apply -AllowDestructive -Confirm:$false
        $stale.status | Should -Be 'AuthorizationRequired'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'deletes what the apply created, newest first, once authorized' {
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -JournalPath $script:rollbackJournal -Confirm:$false
        $result.status | Should -Be 'Succeeded'
        $deletes = @(Get-TkWriteCall)
        $deletes.Count | Should -Be @($rollback.actions).Count
        $deletes[-1].Uri | Should -Be 'v1.0/applications/app-object-1'
        (Get-Content -LiteralPath $script:rollbackJournal -Raw | ConvertFrom-Json).kind | Should -Be 'rollbackJournal'
    }

    It 'never deletes a folder that has gained content' {
        Add-TkRoute -Pattern '/items/id-\d{4}/children\?' -Response @{ value = @(@{ id = 'user-file' }) }
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -Confirm:$false
        $result.status | Should -Be 'PartiallyApplied'
        $blocked = @($result.entries | Where-Object status -eq 'Blocked')
        $blocked.Count | Should -Be 1
        $blocked[0].classification | Should -Be 'FolderNotEmpty'
        @(Get-TkWriteCall | Where-Object Uri -match '/items/') | Where-Object Uri -notmatch '/permissions/' | Should -BeNullOrEmpty
    }

    It 'refuses to roll back in a different tenant than the journal recorded' {
        Reset-TkGraph
        Add-TkBaselineRouteSet -OrganizationId $global:TkOtherTenant
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext -TenantId $global:TkOtherTenant }
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -Confirm:$false
        $result.status | Should -Be 'PreconditionFailed'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'rejects input that is not an apply journal' {
        $bogus = New-TkConfigFile -Configuration @{ kind = 'plan'; tenantId = $global:TkTenant }
        try { { Get-M365ProvisioningRollbackPlan -JournalPath $bogus } | Should -Throw '*InvalidJournal*' }
        finally { Remove-Item -LiteralPath $bogus -ErrorAction SilentlyContinue }
    }
}
