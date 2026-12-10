# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
    $script:configPath = Get-TkExamplePath 'greenfield.example.json'
}

Describe 'Greenfield planning' {
    BeforeEach {
        Reset-TkGraph
        Add-TkBaselineRouteSet
        Add-TkGreenfieldDiscoveryRouteSet
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Mock -ModuleName M365.Provisioning Get-MgContext { New-TkContext }
        Mock -ModuleName M365.Provisioning Start-Sleep { }
    }

    It 'plans every create in dependency order without sending a write' {
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $plan.status | Should -Be 'ChangesPending'
        @($plan.actions.operation) | Should -Be @(
            'CreateApplication', 'CreateServicePrincipal', 'GrantApplicationPermission', 'GrantApplicationPermission', 'CreateDelegatedPermissionGrant',
            'CreateGroupSite', 'CreateLibrary', 'CreateColumn', 'CreateColumn', 'CreateApplicationGrant',
            'CreateFolder', 'CreateFolder', 'CreateFolder',
            'CreateFolder', 'CreateFolder', 'CreateApplicationGrant')
        @($plan.actions.id)[0] | Should -Be 'A001'
        Get-TkWriteCall | Should -BeNullOrEmpty
    }

    It 'assigns the authorization tier each operation needs' {
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        ($plan.actions | Where-Object operation -eq 'CreateApplication').tier | Should -Be 'IdentityCreate'
        @($plan.actions | Where-Object operation -like 'Grant*Permission' | ForEach-Object tier | Sort-Object -Unique) | Should -Be 'AdminConsent'
        @($plan.actions | Where-Object operation -eq 'CreateApplicationGrant' | ForEach-Object tier | Sort-Object -Unique) | Should -Be 'PermissionGrant'
        ($plan.actions | Where-Object operation -eq 'CreateFolder')[0].tier | Should -Be 'ResourceCreate'
    }

    It 'resolves permission names to the IDs the tenant publishes, never to hard-coded values' {
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $create = $plan.actions | Where-Object operation -eq 'CreateApplication'
        $access = $create.body.requiredResourceAccess[0]
        $access.resourceAppId | Should -Be $global:TkGraphAppId
        @($access.resourceAccess | Where-Object type -eq 'Role' | ForEach-Object id) | Should -Be @($global:TkRole['Sites.Selected'], $global:TkRole['Files.SelectedOperations.Selected'] | Sort-Object)
        @($access.resourceAccess | Where-Object type -eq 'Scope' | ForEach-Object id) | Should -Be @($global:TkScope['User.Read'])
        $create.body.tags | Should -Be @('m365prov:key:document-connector')
    }

    It 'creates folder ancestors before descendants with conflictBehavior fail' {
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $folders = @($plan.actions | Where-Object operation -eq 'CreateFolder')
        @($folders.resourceKey) | Should -Be @(
            'site:records/library:Contracts/Inbound', 'site:records/library:Contracts/Processed', 'site:records/library:Contracts/Inbound/Unprocessed',
            'onedrive:analyst-drive/Connector', 'onedrive:analyst-drive/Connector/Shared')
        $folders[2].uri | Should -Be 'v1.0/drives/{{drive|records/Contracts|id}}/root:/Inbound:/children'
        @($folders.body | ForEach-Object { $_['@microsoft.graph.conflictBehavior'] } | Sort-Object -Unique) | Should -Be 'fail'
    }

    It 'produces the same digest for the same tenant state and a different digest when the state changes' {
        $first = New-M365ProvisioningPlan -Path $script:configPath
        $second = New-M365ProvisioningPlan -Path $script:configPath
        $second.digest | Should -Be $first.digest
        Add-TkRoute -Pattern '^v1\.0/users/analyst%40contoso\.onmicrosoft\.com/drive' -Response @{ id = 'od-drive-2'; driveType = 'business' }
        Add-TkRoute -Pattern '^v1\.0/drives/od-drive-2/root:/' -Status 404
        (New-M365ProvisioningPlan -Path $script:configPath).digest | Should -Not -Be $first.digest
    }

    It 'lists least-privilege permissions for every planned operation' {
        $plan = New-M365ProvisioningPlan -Path $script:configPath
        $names = @($plan.requiredPermissions.requirement)
        foreach ($expected in 'ReadApplications', 'WriteApplications', 'WriteAppRoleAssignment', 'WriteDelegatedGrants', 'WriteGroups', 'ManageLists', 'WriteFiles', 'WriteSelectedGrants') {
            $names | Should -Contain $expected
        }
        ($plan.requiredPermissions | Where-Object requirement -eq 'WriteGroups').anyOf[0] | Should -Be 'Group.Create'
    }
}

Describe 'Greenfield apply' {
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
        $script:journalPath = Join-Path ([IO.Path]::GetTempPath()) ("m365prov-journal-{0}.json" -f [guid]::NewGuid().ToString('N'))
    }
    AfterEach { Remove-Item -LiteralPath $script:journalPath -ErrorAction SilentlyContinue }

    It 'applies every action in order and resolves references to resources created earlier in the run' {
        $result = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $script:plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath $script:journalPath -Confirm:$false
        $result.status | Should -Be 'Succeeded'
        @($result.entries | Where-Object status -ne 'Succeeded') | Should -BeNullOrEmpty

        $writes = Get-TkWriteCall
        ($writes | Where-Object Uri -eq 'v1.0/servicePrincipals').Body.appId | Should -Be 'dddddddd-0000-0000-0000-000000000001'
        @($writes | Where-Object Uri -like '*appRoleAssignedTo').Body.principalId | Sort-Object -Unique | Should -Be 'sp-client-1'
        ($writes | Where-Object Uri -eq 'v1.0/oauth2PermissionGrants').Body.scope | Should -Be 'User.Read'
        # Body shapes as Microsoft Learn documents them: list and driveItem grants use grantedToV2 (one identity set).
        $listGrant = ($writes | Where-Object Uri -eq 'v1.0/sites/site-1/lists/list-1/permissions').Body
        $listGrant.grantedToV2.application.id | Should -Be 'dddddddd-0000-0000-0000-000000000001'
        $listGrant.Keys | Should -Not -Contain 'grantedToIdentities'
        $folderGrant = @($writes | Where-Object Uri -match '^v1\.0/drives/od-drive-1/items/[^/{]+/permissions$')
        $folderGrant.Count | Should -Be 1
        $folderGrant[0].Body.grantedToV2.application.id | Should -Be 'dddddddd-0000-0000-0000-000000000001'
        $folderGrant[0].Body.roles | Should -Be @('read')
        $folderGrant[0].Body.Keys | Should -Not -Contain 'grantedToIdentities'
        @($writes | Where-Object Uri -eq 'v1.0/drives/drive-1/root:/Inbound:/children').Count | Should -Be 1
        @($writes | Where-Object Uri -match '\{\{') | Should -BeNullOrEmpty
    }

    It 'waits a bounded time for the group site and continues once it exists' {
        $result = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $script:plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -Confirm:$false
        ($result.entries | Where-Object operation -eq 'CreateGroupSite').resultId | Should -Be 'site-1'
        Should -Invoke -ModuleName M365.Provisioning Start-Sleep -Times 1 -Exactly
    }

    It 'records a resolved rollback for every created resource and writes the journal' {
        $result = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $script:plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath $script:journalPath -Confirm:$false
        ($result.entries | Where-Object operation -eq 'CreateApplication').rollback.uri | Should -Be 'v1.0/applications/app-object-1'
        ($result.entries | Where-Object operation -eq 'CreateGroupSite').rollback.uri | Should -Be 'v1.0/groups/group-1'
        $folder = $result.entries | Where-Object operation -eq 'CreateFolder' | Select-Object -First 1
        $folder.rollback.uri | Should -Match '^v1\.0/drives/drive-1/items/id-\d{4}$'
        $folder.rollback.precondition | Should -Be 'EmptyFolder'
        $saved = Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json
        $saved.kind | Should -Be 'journal'
        $saved.planDigest | Should -Be $script:plan.digest
        @($saved.entries).Count | Should -Be @($script:plan.actions).Count
    }

    It 'never writes a token or service exception text to the journal' {
        Add-TkRoute -Method POST -Pattern '^v1\.0/sites/site-1/lists$' -Status 403
        $null = Invoke-M365ProvisioningPlan -Path $script:configPath -ExpectedPlanDigest $script:plan.digest -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath $script:journalPath -Confirm:$false
        $text = Get-Content -LiteralPath $script:journalPath -Raw
        $text | Should -Not -Match ([regex]::Escape($global:TkDecoy))
        $text | Should -Not -Match 'sensitive'
    }
}
