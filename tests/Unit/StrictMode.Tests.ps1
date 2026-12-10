# SPDX-License-Identifier: Apache-2.0
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    Import-Module "$PSScriptRoot/../../src/M365.Provisioning/M365.Provisioning.psd1" -Force
}

# 0.7.0: the module runs under Set-StrictMode -Version Latest. A missing variable is an error; a genuinely optional
# member of a Graph response, journal or configuration is read through Get-M365TkMember (absent -> $null, as a
# non-strict read), and a required member is still read directly, so its absence still fails.

Describe 'Optional member reads under StrictMode (0.7.0)' {
    It 'reads an absent member, an absent path step and a null parent as $null instead of throwing' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            $o = @{ roles = @('read', 'write'); one = @('x'); empty = @(); nothing = $null; web = $null }
            Get-M365TkMember $o 'missing' | Should -BeNullOrEmpty
            Get-M365TkMember $o 'web', 'redirectUris' | Should -BeNullOrEmpty
            Get-M365TkMember $null 'id' | Should -BeNullOrEmpty
            Get-M365TkMember ([pscustomobject]@{ a = 1 }) 'b' | Should -BeNullOrEmpty
        }
    }

    It 'returns collections as a property read does: elements in @(...), joined in a string, enumerated across a collection' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            $o = @{ roles = @('read', 'write'); one = @('x'); empty = @() }
            @(Get-M365TkMember $o 'roles').Count | Should -Be 2
            "$(Get-M365TkMember $o 'roles')" | Should -Be 'read write'
            @(Get-M365TkMember $o 'one').Count | Should -Be 1
            @(Get-M365TkMember $o 'empty').Count | Should -Be 0
            $many = @([pscustomobject]@{ appId = 'a' }, @{ appId = 'b' }, @{ other = 1 })
            @(Get-M365TkMember $many 'appId') | Should -Be @('a', 'b')
            @(Get-M365TkMember @{ web = @{ redirectUris = @('u1', 'u2') } } 'web', 'redirectUris') | Should -Be @('u1', 'u2')
        }
    }
}

Describe 'Configuration normalization (0.7.0)' {
    It 'fills omitted optional properties with $null, keeps present values, and keeps the digest of the document as written' {
        $json = @{
            schemaVersion = '1.0'; tenant = @{ tenantId = '11111111-1111-1111-1111-111111111111' }
            sites         = @(@{ key = 'records'; url = 'https://contoso.sharepoint.com/sites/records'; adoption = 'AdoptExisting' })
        } | ConvertTo-Json -Depth 10
        $config = Import-M365ProvisioningConfiguration -Json $json
        $site = $config.sites[0]
        $site.Contains('libraries') | Should -BeTrue
        $site.libraries | Should -BeNullOrEmpty
        $site.Contains('applicationGrants') | Should -BeTrue
        $site.url | Should -Be 'https://contoso.sharepoint.com/sites/records'
        $config.Contains('applications') | Should -BeTrue
        $config.tenant.Contains('verifiedDomain') | Should -BeTrue
        InModuleScope M365.Provisioning -Parameters @{ Json = $json; Digest = $config._meta.digest } {
            param($Json, $Digest)
            $raw = $Json | ConvertFrom-Json -AsHashtable -Depth 50
            Get-M365TkDigest -InputObject $raw | Should -Be $Digest -Because 'normalization happens after the digest, so 0.6.0 digests are unchanged'
        }
    }

    It 'keeps the digest of each shipped example unchanged by normalization' {
        foreach ($name in 'greenfield.example.json', 'brownfield-adoption.example.json') {
            $json = Get-Content -LiteralPath (Get-TkExamplePath $name) -Raw
            $config = Import-M365ProvisioningConfiguration -Json $json
            InModuleScope M365.Provisioning -Parameters @{ Json = $json; Digest = $config._meta.digest } {
                param($Json, $Digest)
                $raw = $Json | ConvertFrom-Json -AsHashtable -Depth 50
                $raw.Remove('$schema')
                Get-M365TkDigest -InputObject $raw | Should -Be $Digest
            }
        }
    }

    It 'derives read requirements for zero sites, a site without libraries, and a library without folders' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            $none = ConvertTo-M365TkNormalizedConfiguration -Configuration ([ordered]@{ schemaVersion = '1.0'; tenant = [ordered]@{ tenantId = 't' } })
            @(Get-M365TkReadRequirement -Configuration $none) | Should -Be @('ReadOrganization')
            $bare = ConvertTo-M365TkNormalizedConfiguration -Configuration ([ordered]@{ schemaVersion = '1.0'; tenant = [ordered]@{ tenantId = 't' }; sites = @([ordered]@{ key = 's'; url = 'https://c.sharepoint.com/sites/s'; adoption = 'AdoptExisting' }) })
            @(Get-M365TkReadRequirement -Configuration $bare) | Should -Be @('ReadOrganization', 'ReadSites')
            $lib = ConvertTo-M365TkNormalizedConfiguration -Configuration ([ordered]@{ schemaVersion = '1.0'; tenant = [ordered]@{ tenantId = 't' }; sites = @([ordered]@{ key = 's'; url = 'https://c.sharepoint.com/sites/s'; adoption = 'AdoptExisting'; libraries = @([ordered]@{ name = 'Docs' }) }) })
            @(Get-M365TkReadRequirement -Configuration $lib) | Should -Be @('ReadOrganization', 'ReadSites')
        }
    }

    It 'lists write requirements offline for an application without adminConsent and a site without create or libraries' {
        $path = New-TkConfigFile -Configuration @{
            schemaVersion = '1.0'; tenant = @{ tenantId = '11111111-1111-1111-1111-111111111111' }
            applications  = @(@{ key = 'reader'; displayName = 'Reader'; adoption = 'CreateIfMissing' })
            sites         = @(@{ key = 's'; url = 'https://contoso.sharepoint.com/sites/s'; adoption = 'AdoptExisting' })
        }
        try {
            $requirements = @(Get-M365ProvisioningRequiredScope -Path $path -IncludeWrite)
            $requirements.Count | Should -BeGreaterThan 0
            @($requirements.requirement) | Should -Contain 'ReadSites'
        }
        finally { Remove-Item -LiteralPath $path -Force }
    }
}

Describe 'Zero, one and many resources, and malformed Graph responses, under StrictMode (0.7.0)' {
    It 'summarizes zero, one and many permissions, with absent optional members' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            (Get-M365TkPermissionSummary -Permissions @()).visibleTotal | Should -Be 0
            $one = Get-M365TkPermissionSummary -Permissions @(@{ id = 'p1'; roles = @('read') })
            $one.visibleTotal | Should -Be 1
            $one.byKind.other | Should -Be 1
            $many = Get-M365TkPermissionSummary -Permissions @(
                @{ id = 'p1'; link = @{ type = 'view' } }
                @{ id = 'p2'; grantedToV2 = @{ application = @{ id = 'a1' } }; inheritedFrom = @{ id = 'parent' } }
                @{ id = 'p3'; grantedToIdentitiesV2 = @(@{ siteGroup = @{ id = '3' } }) }
            )
            $many.visibleTotal | Should -Be 3
            $many.byKind.link | Should -Be 1
            $many.linksByScope.other | Should -Be 1 -Because 'a link without a scope is counted, not an error'
            $many.byKind.application | Should -Be 1
            $many.byKind.siteGroup | Should -Be 1
            $many.inherited | Should -Be 1
        }
    }

    It 'yields no application grant, and no error, for a permission without identities' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            @(ConvertTo-M365TkApplicationGrant -Permission @{ id = 'p1'; roles = @('read') } -PermissionsUri 'v1.0/sites/s1/permissions').Count | Should -Be 0
        }
    }

    It 'reports a column without a type facet as other' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            Get-M365TkColumnType -Column @{ name = 'Custom' } | Should -Be 'other'
            Get-M365TkColumnType -Column @{ name = 'Status'; choice = @{ choices = @('A') } } | Should -Be 'choice'
        }
    }

    It 'reads a collection response without value or nextLink as empty, and a single page as one item' {
        Reset-TkGraph
        Mock -ModuleName M365.Provisioning Invoke-MgGraphRequest { Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
        Add-TkRoute -Pattern '^v1\.0/sites/s1/lists' -Response @{}
        Add-TkRoute -Pattern '^v1\.0/sites/s2/lists' -Response @{ value = @(@{ id = 'l1' }) }
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            @(Invoke-M365TkGraphRequest -Uri 'v1.0/sites/s1/lists' -All).Count | Should -Be 0
            @(Invoke-M365TkGraphRequest -Uri 'v1.0/sites/s2/lists' -All).Count | Should -Be 1
        }
    }

    It 'fails on a missing required member: a created resource without an ID is an UnexpectedResponse' {
        InModuleScope M365.Provisioning {
            Set-StrictMode -Version Latest
            $action = [pscustomobject]@{ operation = 'CreateFolder'; method = 'POST'; produces = $null }
            { Complete-M365TkAction -Action $action -Response @{ name = 'x' } -Uri 'v1.0/drives/d/root/children' -Context @{} } | Should -Throw '*UnexpectedResponse*'
        }
    }
}
