# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
}

Describe 'Grant request shape against live-accepted evidence' {
    It 'builds the driveItem grant body with exactly the shape Graph accepted live' {
        # Sanitized live evidence (docs/b1-tenant-validation.md section 7): POST /drives/{id}/items/{id}/permissions
        # was accepted with {"roles":["read"],"grantedToV2":{"application":{"id":"<appId>"}}}. Nothing else was sent.
        InModuleScope M365.Provisioning {
            $body = New-M365TkGrantBody -PermissionsUri 'v1.0/drives/d1/items/i1/permissions' -Roles @('read') -AppId '22222222-2222-2222-2222-222222222222' -DisplayName 'Ignored For Drive Items'
            @($body.Keys) | Should -Be @('roles', 'grantedToV2')
            @($body.roles) | Should -Be @('read')
            @($body.grantedToV2.Keys) | Should -Be @('application')
            @($body.grantedToV2.application.Keys) | Should -Be @('id')
            $body.grantedToV2.application.id | Should -Be '22222222-2222-2222-2222-222222222222'
        }
    }
}

Describe 'Post-grant and revocation verification' {
    BeforeAll {
        function Invoke-TkApply {
            Invoke-M365ProvisioningPlan -Path $script:config -ExpectedPlanDigest $script:plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath $script:journalPath -Confirm:$false
        }
    }
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
        Add-TkCreateRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
        $script:config = Get-TkExamplePath 'greenfield.example.json'
        $script:plan = New-M365ProvisioningPlan -Path $script:config
        $script:journalPath = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-verify-{0}.json" -f [guid]::NewGuid().ToString('N'))
    }
    AfterEach { Remove-Item -LiteralPath $script:journalPath -ErrorAction SilentlyContinue }


    It 'reads every created grant back and records the result in the journal' {
        $applied = Invoke-TkApply
        $applied.status | Should -Be 'Succeeded'
        $grants = @($applied.entries | Where-Object operation -eq 'CreateApplicationGrant')
        $grants.Count | Should -Be 2
        foreach ($grant in $grants) {
            $grant.verification.status | Should -Be 'Verified'
            $grant.verification.appIdMatched | Should -BeTrue
            @($grant.verification.observedRoles) | Should -Be @('read')
            @($global:TkGraph.Calls | Where-Object { $_.Method -eq 'GET' -and $_.Uri -eq "$($grant.uri)/$($grant.resultId)" }).Count | Should -BeGreaterThan 0
        }
        $journal = Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json
        @($journal.entries | Where-Object operation -eq 'CreateApplicationGrant' | ForEach-Object { $_.verification.status } | Sort-Object -Unique) | Should -Be 'Verified'
    }

    It 'stops and keeps the rollback when the read-back shows different roles' {
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Response @{ id = 'x'; roles = @('write'); grantedToV2 = @{ application = @{ id = 'dddddddd-0000-0000-0000-000000000001' } } }
        $applied = Invoke-TkApply
        $applied.status | Should -Be 'PartiallyApplied'
        $failed = @($applied.entries | Where-Object status -eq 'Failed')
        $failed.Count | Should -Be 1
        $failed[0].operation | Should -Be 'CreateApplicationGrant'
        $failed[0].classification | Should -Be 'GrantVerificationFailed'
        $failed[0].verification.status | Should -Be 'Mismatch'
        $failed[0].rollback.method | Should -Be 'DELETE'
        $failed[0].rollback.uri | Should -Match '/permissions/id-\d{4}$'
    }

    It 'stops when the read-back names a different application' {
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Response @{ id = 'x'; roles = @('read'); grantedToV2 = @{ application = @{ id = 'eeeeeeee-0000-0000-0000-000000000009' } } }
        $applied = Invoke-TkApply
        $failed = @($applied.entries | Where-Object status -eq 'Failed')
        $failed[0].classification | Should -Be 'GrantVerificationFailed'
        $failed[0].verification.appIdMatched | Should -BeFalse
    }

    It 'records an unreadable grant as Inconclusive, never as Verified' {
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Status 403
        $applied = Invoke-TkApply
        # (0.7.0) Accepted but unconfirmed is AppliedUnverified (exit 8), no longer Succeeded (exit 0).
        $applied.status | Should -Be 'AppliedUnverified'
        @($applied.entries | Where-Object operation -eq 'CreateApplicationGrant' | ForEach-Object { $_.verification.status } | Sort-Object -Unique) | Should -Be 'Inconclusive'
        # (0.6.0) Accepted is not confirmed: the run says so outside the entries, not only inside them.
        $applied.verificationSummary.inconclusive | Should -Be 2
        $applied.verificationSummary.verified | Should -Be 0
        @($applied.verificationSummary.unconfirmedActions).Count | Should -Be 2
        @($applied.reasons | Where-Object { $_ -match '^VerificationInconclusive: 2 ' }).Count | Should -Be 1
        (Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json).verificationSummary.inconclusive | Should -Be 2
    }

    It 'sends each write once and neither retries nor rolls back when verification is inconclusive (0.7.0)' {
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Status 403
        $applied = Invoke-TkApply
        $writes = @(Get-TkWriteCall)
        @($writes | Where-Object Method -eq 'DELETE') | Should -BeNullOrEmpty -Because 'an unconfirmed write is never rolled back automatically'
        $grantPosts = @($writes | Where-Object { $_.Method -eq 'POST' -and $_.Uri -match '/permissions$' })
        $grantPosts.Count | Should -Be 2 -Because 'two grant actions, each sent exactly once'
        @($grantPosts.Uri | Sort-Object -Unique).Count | Should -Be 2
        @($applied.entries | Where-Object status -ne 'Succeeded') | Should -BeNullOrEmpty -Because 'the entries record what was sent: every write was accepted'
        @($applied.entries | ForEach-Object { $_.rollback } | Where-Object { $_ }).Count | Should -BeGreaterThan 0 -Because 'the journal keeps each rollback for a reviewed rollback later'
        @($applied.reasons | Where-Object { $_ -match '^AppliedUnverified: .*do not apply them again.*do not roll back' }).Count | Should -Be 1
        $journal = Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json
        $journal.status | Should -Be 'AppliedUnverified'
        @($journal.entries).Count | Should -Be @($applied.entries).Count
    }

    It 'keeps PartiallyApplied when one grant fails verification and another is inconclusive (0.7.0)' {
        # Later routes win: the first read-back is refused (Inconclusive), the next shows different roles (Mismatch).
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Response @{ id = 'x'; roles = @('write'); grantedToV2 = @{ application = @{ id = 'dddddddd-0000-0000-0000-000000000001' } } }
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Status 403 -Once
        $applied = Invoke-TkApply
        $applied.status | Should -Be 'PartiallyApplied'
        $applied.verificationSummary.inconclusive | Should -BeGreaterThan 0
        $applied.verificationSummary.failed | Should -BeGreaterThan 0
    }

    It 'adds no verification reason when every grant is read back as Verified (0.6.0)' {
        $applied = Invoke-TkApply
        $applied.verificationSummary.checked | Should -Be 2
        $applied.verificationSummary.verified | Should -Be 2
        $applied.verificationSummary.inconclusive | Should -Be 0
        @($applied.reasons | Where-Object { $_ -match 'VerificationInconclusive' }) | Should -BeNullOrEmpty
    }

    It 'confirms a rolled-back grant is gone' {
        (Invoke-TkApply).status | Should -Be 'Succeeded'
        Add-TkRoute -Method DELETE -Pattern '.' -Response $null
        Add-TkGrantStoreRouteSet
        Add-TkRoute -Pattern '/items/id-\d{4}/children\?' -Response @{ value = @() }
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -Confirm:$false
        $result.status | Should -Be 'Succeeded'
        $revoked = @($result.entries | Where-Object operation -eq 'RollbackCreateApplicationGrant')
        $revoked.Count | Should -Be 2
        @($revoked | ForEach-Object { $_.verification.status } | Sort-Object -Unique) | Should -Be 'Verified'
    }

    It 'reports an accepted revocation that cannot be read back as AppliedUnverified, sending each delete once (0.7.0)' {
        (Invoke-TkApply).status | Should -Be 'Succeeded'
        Add-TkRoute -Method DELETE -Pattern '.' -Response $null
        Add-TkRoute -Pattern '/items/id-\d{4}/children\?' -Response @{ value = @() }
        Add-TkRoute -Pattern '/permissions/[^/?]+$' -Status 403
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $before = @(Get-TkWriteCall).Count
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -Confirm:$false
        $result.status | Should -Be 'AppliedUnverified'
        $result.verificationSummary.inconclusive | Should -Be 2
        @(Get-TkWriteCall).Count - $before | Should -Be @($result.entries | Where-Object status -eq 'Succeeded').Count
    }

    It 'reports RevocationNotVerified when the delete is accepted but the grant remains' {
        (Invoke-TkApply).status | Should -Be 'Succeeded'
        Add-TkRoute -Method DELETE -Pattern '.' -Response $null
        Add-TkRoute -Pattern '/items/id-\d{4}/children\?' -Response @{ value = @() }
        $rollback = Get-M365ProvisioningRollbackPlan -JournalPath $script:journalPath
        $result = Invoke-M365ProvisioningRollback -SourceJournalPath $script:journalPath -ExpectedRollbackDigest $rollback.digest -Apply -AllowDestructive -Confirm:$false
        $result.status | Should -BeIn @('Failed', 'PartiallyApplied')
        $failed = @($result.entries | Where-Object status -eq 'Failed')
        $failed[0].operation | Should -Be 'RollbackCreateApplicationGrant'
        $failed[0].classification | Should -Be 'RevocationNotVerified'
    }
}

Describe 'Pre-grant checks in the plan' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
    }

    It 'warns that library and folder grants break inheritance, and finds the declared consent sufficient' {
        $plan = New-M365ProvisioningPlan -Path (Get-TkExamplePath 'greenfield.example.json')
        $warnings = @($plan.findings | Where-Object kind -eq 'Warning')
        @($warnings | Where-Object message -match 'breaks permission inheritance').Count | Should -Be 2
        @($warnings | Where-Object message -match 'declares no application permission') | Should -BeNullOrEmpty
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'warns when the grantee declares no Selected permission that covers the target level' {
        $config = Get-Content -LiteralPath (Get-TkExamplePath 'greenfield.example.json') -Raw | ConvertFrom-Json -AsHashtable -Depth 50
        $config.applications[0].requiredResourceAccess[0].application = @('Files.SelectedOperations.Selected')
        $path = New-TkConfigFile -Configuration $config
        try {
            $plan = New-M365ProvisioningPlan -Path $path
            $consent = @($plan.findings | Where-Object { $_.kind -eq 'Warning' -and $_.message -match 'declares no application permission' })
            # Files.SelectedOperations.Selected covers the OneDrive folder grant but not the library (list) grant.
            $consent.Count | Should -Be 1
            $consent[0].message | Should -Match 'List grant'
            $consent[0].resolution | Should -Match 'Lists\.SelectedOperations\.Selected'
        }
        finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }
}
