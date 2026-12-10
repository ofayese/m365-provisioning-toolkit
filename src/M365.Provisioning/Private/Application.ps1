# SPDX-License-Identifier: Apache-2.0
# Entra application discovery and planning. Read-only: planning produces actions, it never sends writes.

$script:M365TkApplicationSelect = 'id,appId,displayName,signInAudience,tags,web,publicClient,requiredResourceAccess,keyCredentials,passwordCredentials'

function Resolve-M365TkResourceAppId {
    param([Parameter(Mandatory)][string]$Resource)
    if ($script:M365TkWellKnownResource.ContainsKey($Resource)) { return $script:M365TkWellKnownResource[$Resource] }
    $Resource
}

function Get-M365TkResourceServicePrincipal {
    # The resource API's service principal in this tenant, with its app roles and delegated scopes. Cached per plan.
    param([Parameter(Mandatory)][string]$AppId, [Parameter(Mandatory)][hashtable]$Cache)
    if ($Cache.ContainsKey($AppId)) { return $Cache[$AppId] }
    $filter = New-M365TkFilter -Expression "appId eq $(ConvertTo-M365TkODataString $AppId)"
    $found = @(Invoke-M365TkGraphRequest -Uri "v1.0/servicePrincipals?$filter&`$select=id,appId,displayName,appRoles,oauth2PermissionScopes" -All)
    $Cache[$AppId] = if ($found.Count -eq 1) { $found[0] } else { $null }
    $Cache[$AppId]
}

function Resolve-M365TkPermission {
    # Maps a permission value (or its ID) to the enabled app role or delegated scope that the resource publishes.
    param([Parameter(Mandatory)]$ResourceServicePrincipal, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][ValidateSet('Scope', 'Role')][string]$Type)
    $candidates = if ($Type -eq 'Role') {
        @((Get-M365TkMember $ResourceServicePrincipal 'appRoles') | Where-Object { $_ -and (Get-M365TkMember $_ 'isEnabled') -ne $false -and @(Get-M365TkMember $_ 'allowedMemberTypes') -contains 'Application' })
    }
    else { @((Get-M365TkMember $ResourceServicePrincipal 'oauth2PermissionScopes') | Where-Object { $_ -and (Get-M365TkMember $_ 'isEnabled') -ne $false }) }
    $match = @($candidates | Where-Object { "$(Get-M365TkMember $_ 'value')" -ceq $Name -or "$($_.id)" -ieq $Name })
    if ($match.Count -eq 1) { return [pscustomobject]@{ id = "$($match[0].id)"; value = "$(Get-M365TkMember $match[0] 'value')" } }
    $null
}

function Get-M365TkApplicationSnapshot {
    <#
    Reads one application by appId, management tag or display name. Returns $null when none matches and throws
    AmbiguousApplication when several do. The snapshot holds metadata only: credential secrets, hints and key
    material are never copied.
    #>
    param([string]$AppId, [string]$Tag, [string]$DisplayName, [int]$CredentialWarningDays = 30)
    $expression = if ($AppId) { "appId eq $(ConvertTo-M365TkODataString $AppId)" }
    elseif ($Tag) { "tags/any(t:t eq $(ConvertTo-M365TkODataString $Tag))" }
    else { "displayName eq $(ConvertTo-M365TkODataString $DisplayName)" }
    $found = @(Invoke-M365TkGraphRequest -Uri "v1.0/applications?$(New-M365TkFilter -Expression $expression)&`$select=$script:M365TkApplicationSelect" -All)
    if ($found.Count -eq 0) { return $null }
    if ($found.Count -gt 1) {
        $ex = [InvalidOperationException]::new("$($found.Count) applications match $expression (AmbiguousApplication).")
        $ex.Data['Classification'] = 'AmbiguousApplication'
        throw $ex
    }
    $app = $found[0]

    $spFilter = New-M365TkFilter -Expression "appId eq $(ConvertTo-M365TkODataString "$($app.appId)")"
    $sp = @(Invoke-M365TkGraphRequest -Uri "v1.0/servicePrincipals?$spFilter&`$select=id,appId,displayName" -All) | Select-Object -First 1
    $assignments = @()
    $grants = @()
    if ($sp) {
        $assignments = @(Invoke-M365TkGraphRequest -Uri "v1.0/servicePrincipals/$($sp.id)/appRoleAssignments" -All | ForEach-Object {
                [pscustomobject][ordered]@{ id = "$($_.id)"; resourceId = "$(Get-M365TkMember $_ 'resourceId')"; appRoleId = "$(Get-M365TkMember $_ 'appRoleId')" }
            } | Sort-Object resourceId, appRoleId)
        $grantFilter = New-M365TkFilter -Expression "clientId eq $(ConvertTo-M365TkODataString "$($sp.id)")"
        $grants = @(Invoke-M365TkGraphRequest -Uri "v1.0/oauth2PermissionGrants?$grantFilter" -All | ForEach-Object {
                [pscustomobject][ordered]@{
                    id = "$($_.id)"; resourceId = "$(Get-M365TkMember $_ 'resourceId')"; consentType = "$(Get-M365TkMember $_ 'consentType')"; principalId = "$(Get-M365TkMember $_ 'principalId')"
                    scopes = @("$(Get-M365TkMember $_ 'scope')" -split '\s+' | Where-Object { $_ } | Sort-Object -Unique)
                }
            } | Sort-Object resourceId, consentType)
    }

    $now = [DateTime]::UtcNow
    $credentials = @(
        foreach ($set in @(@{ Type = 'certificate'; Items = (Get-M365TkMember $app 'keyCredentials') }, @{ Type = 'password'; Items = (Get-M365TkMember $app 'passwordCredentials') })) {
            foreach ($credential in @($set.Items | Where-Object { $_ })) {
                $endText = Get-M365TkMember $credential 'endDateTime'
                $end = if ($endText) { ([datetime]$endText).ToUniversalTime() } else { $null }
                $state = if (-not $end) { 'Unknown' } elseif ($end -le $now) { 'Expired' } elseif ($end -le $now.AddDays($CredentialWarningDays)) { 'Expiring' } else { 'Valid' }
                [pscustomobject][ordered]@{
                    type = $set.Type; keyId = "$(Get-M365TkMember $credential 'keyId')"; displayName = "$(Get-M365TkMember $credential 'displayName')"
                    endDateTime = $(if ($end) { $end.ToString('o') } else { $null }); state = $state
                }
            }
        }) | Sort-Object type, keyId

    [pscustomobject][ordered]@{
        application            = [pscustomobject][ordered]@{
            id                       = "$($app.id)"
            appId                    = "$($app.appId)"
            displayName              = "$(Get-M365TkMember $app 'displayName')"
            signInAudience           = "$(Get-M365TkMember $app 'signInAudience')"
            tags                     = @(@(Get-M365TkMember $app 'tags') | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object)
            webRedirectUris          = @(@(Get-M365TkMember $app 'web', 'redirectUris') | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object)
            publicClientRedirectUris = @(@(Get-M365TkMember $app 'publicClient', 'redirectUris') | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object)
            requiredResourceAccess   = @(ConvertTo-M365TkResourceAccessList -InputObject (Get-M365TkMember $app 'requiredResourceAccess'))
        }
        servicePrincipal       = $(if ($sp) { [pscustomobject][ordered]@{ id = "$($sp.id)"; appId = "$($sp.appId)" } } else { $null })
        appRoleAssignments     = $assignments
        delegatedPermissionGrants = $grants
        credentials            = $credentials
    }
}

function ConvertTo-M365TkResourceAccessList {
    # Normalized, sorted requiredResourceAccess so comparisons and digests are stable.
    param($InputObject)
    @($InputObject | Where-Object { $_ } | ForEach-Object {
            [ordered]@{
                resourceAppId  = "$(Get-M365TkMember $_ 'resourceAppId')".ToLowerInvariant()
                resourceAccess = @(@(Get-M365TkMember $_ 'resourceAccess') | Where-Object { $_ } | ForEach-Object {
                        [ordered]@{ id = "$(Get-M365TkMember $_ 'id')".ToLowerInvariant(); type = "$(Get-M365TkMember $_ 'type')" }
                    } | Sort-Object { $_.type }, { $_.id })
            }
        } | Sort-Object { $_.resourceAppId })
}

function Merge-M365TkResourceAccess {
    # Additive merge: existing entries are kept, desired entries are added. Nothing is removed.
    param($Existing, $Desired)
    $map = [ordered]@{}
    foreach ($entry in @(@($Existing) + @($Desired) | Where-Object { $_ })) {
        if (-not $map.Contains($entry.resourceAppId)) { $map[$entry.resourceAppId] = [Collections.Generic.List[object]]::new() }
        foreach ($access in @($entry.resourceAccess)) {
            if (-not @($map[$entry.resourceAppId] | Where-Object { $_.id -eq $access.id -and $_.type -eq $access.type }).Count) {
                $map[$entry.resourceAppId].Add([ordered]@{ id = $access.id; type = $access.type })
            }
        }
    }
    ConvertTo-M365TkResourceAccessList -InputObject @($map.Keys | ForEach-Object { @{ resourceAppId = $_; resourceAccess = $map[$_].ToArray() } })
}

function New-M365TkApplicationPlan {
    <#
    Plans one configured application: locate (appId, management tag, display-name collision), resolve permission
    names against the tenant's resource service principals, then create or additively update the application,
    its service principal and the requested admin consent. Returns @{ Actions; Findings; Known }.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan; changes no system state.')]
    param([Parameter(Mandatory)][Collections.IDictionary]$App, [Parameter(Mandatory)][hashtable]$ResourceCache, [int]$CredentialWarningDays = 30)

    $key = $App.key
    $label = "application:$key"
    $tag = Get-M365TkTag -Key $key
    $actions = [Collections.Generic.List[object]]::new()
    $findings = [Collections.Generic.List[object]]::new()
    $known = @{}
    $result = @{ Actions = $actions; Findings = $findings; Known = $known; Ownership = (New-M365TkOwnership -ResourceKey $label -Ownership Unknown -Basis 'The application was not located.') }

    # 1. Locate. Never adopt by display name alone.  (0.7.0) ExternallyManaged is located by appId, like AdoptExisting.
    $snapshot = $null
    try {
        if ($App.adoption -in 'AdoptExisting', 'ExternallyManaged') {
            $snapshot = Get-M365TkApplicationSnapshot -AppId $App.appId -CredentialWarningDays $CredentialWarningDays
            if (-not $snapshot) {
                $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "No application with appId $($App.appId) exists in the tenant." -Resolution 'Correct appId, or use adoption CreateIfMissing.'))
                return $result
            }
        }
        else {
            $snapshot = Get-M365TkApplicationSnapshot -Tag $tag -CredentialWarningDays $CredentialWarningDays
            if (-not $snapshot) {
                $collision = Get-M365TkApplicationSnapshot -DisplayName $App.displayName -CredentialWarningDays $CredentialWarningDays
                if ($collision) {
                    $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "An unmanaged application named '$($App.displayName)' already exists (appId $($collision.application.appId))." -Resolution 'Adopt it with adoption AdoptExisting and its appId, or choose another displayName.'))
                    return $result
                }
            }
        }
    }
    catch {
        if ($_.Exception.Data['Classification'] -ne 'AmbiguousApplication') { throw }
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message $_.Exception.Message -Resolution 'Remove the duplicate tag or adopt one application explicitly by appId.'))
        return $result
    }

    # 2. Resolve every declared permission against the tenant. Unknown names block the application.
    $desiredAccess = [Collections.Generic.List[object]]::new()
    $consents = [Collections.Generic.List[object]]::new()
    foreach ($access in @($App.requiredResourceAccess | Where-Object { $_ })) {
        $resourceAppId = (Resolve-M365TkResourceAppId -Resource $access.resource).ToLowerInvariant()
        $resourceSp = Get-M365TkResourceServicePrincipal -AppId $resourceAppId -Cache $ResourceCache
        if (-not $resourceSp) {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "The resource API $($access.resource) ($resourceAppId) has no service principal in this tenant." -Resolution 'Provision the resource API service principal, or correct the resource.'))
            continue
        }
        $entries = [Collections.Generic.List[object]]::new()
        foreach ($pair in @(@{ Names = $access.delegated; Type = 'Scope' }, @{ Names = $access.application; Type = 'Role' })) {
            foreach ($name in @($pair.Names | Where-Object { $_ })) {
                $permission = Resolve-M365TkPermission -ResourceServicePrincipal $resourceSp -Name $name -Type $pair.Type
                if (-not $permission) {
                    $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Blocked -Message "'$name' is not an enabled $(if ($pair.Type -eq 'Role') { 'application' } else { 'delegated' }) permission of $(Get-M365TkMember $resourceSp 'displayName')." -Resolution 'Correct the permission name.'))
                    continue
                }
                $entries.Add([ordered]@{ id = $permission.id.ToLowerInvariant(); type = $pair.Type })
                $consents.Add([pscustomobject]@{ Type = $pair.Type; ResourceSpId = "$($resourceSp.id)"; ResourceName = "$(Get-M365TkMember $resourceSp 'displayName')"; Id = $permission.id.ToLowerInvariant(); Value = $permission.value })
            }
        }
        if ($entries.Count) { $desiredAccess.Add(@{ resourceAppId = $resourceAppId; resourceAccess = $entries.ToArray() }) }
    }
    if (@($findings | Where-Object kind -eq 'Blocked').Count) { return $result }
    $desiredAccess = @(ConvertTo-M365TkResourceAccessList -InputObject $desiredAccess)

    # 3. Application and service principal.
    $appRef = "app|$key"
    $spRef = "sp|$key"
    $spIdValue = "{{sp|$key|id}}"
    $existingAssignments = @()
    $existingGrants = @()
    if (-not $snapshot) {
        $body = [ordered]@{
            displayName            = $App.displayName
            signInAudience         = $(if ($App.signInAudience) { $App.signInAudience } else { 'AzureADMyOrg' })
            tags                   = @($tag)
            requiredResourceAccess = $desiredAccess
        }
        if ($App.publicClientRedirectUris) { $body.publicClient = [ordered]@{ redirectUris = @($App.publicClientRedirectUris | Sort-Object) } }
        if ($App.webRedirectUris) { $body.web = [ordered]@{ redirectUris = @($App.webRedirectUris | Sort-Object) } }
        $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateApplication -Tier IdentityCreate -Description "Create application registration '$($App.displayName)'." -Method POST -Uri 'v1.0/applications' -Body $body -Produces $appRef -Rollback @{ method = 'DELETE'; uri = 'v1.0/applications/{result.id}' }))
        $result.Ownership = New-M365TkOwnership -ResourceKey $label -Ownership ToolkitCreated -Basis 'Created by this plan (CreateIfMissing), with the management tag.'
        $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateServicePrincipal -Tier IdentityCreate -Description "Create the service principal for '$($App.displayName)'." -Method POST -Uri 'v1.0/servicePrincipals' -Body ([ordered]@{ appId = "{{app|$key|appId}}" }) -Produces $spRef -Rollback @{ method = 'DELETE'; uri = 'v1.0/servicePrincipals/{result.id}' }))
    }
    else {
        $current = $snapshot.application
        $known[$appRef] = @{ id = $current.id; appId = $current.appId; displayName = $current.displayName }
        $patch = [ordered]@{}
        $previous = [ordered]@{}

        $merged = @(Merge-M365TkResourceAccess -Existing $current.requiredResourceAccess -Desired $desiredAccess)
        if ((Get-M365TkDigest $merged) -ne (Get-M365TkDigest @($current.requiredResourceAccess))) {
            $patch.requiredResourceAccess = $merged
            $previous.requiredResourceAccess = @($current.requiredResourceAccess)
        }
        $declared = @($desiredAccess | ForEach-Object { $r = $_.resourceAppId; $_.resourceAccess | ForEach-Object { "$r/$($_.type)/$($_.id)" } })
        $undeclared = @($current.requiredResourceAccess | ForEach-Object { $r = $_.resourceAppId; $_.resourceAccess | ForEach-Object { "$r/$($_.type)/$($_.id)" } } | Where-Object { $_ -notin $declared })
        if ($undeclared) {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Drift -Message "$($undeclared.Count) configured permission(s) are not declared in the desired state and are left unchanged: $($undeclared -join ', ')." -Resolution 'Declare them, or remove them deliberately outside this toolkit.'))
        }
        foreach ($uriSet in @(@{ Property = 'publicClient'; Current = $current.publicClientRedirectUris; Desired = $App.publicClientRedirectUris }, @{ Property = 'web'; Current = $current.webRedirectUris; Desired = $App.webRedirectUris })) {
            $missing = @($uriSet.Desired | Where-Object { $_ -and $_ -notin $uriSet.Current })
            if ($missing) {
                $patch[$uriSet.Property] = [ordered]@{ redirectUris = @(@($uriSet.Current) + $missing | Sort-Object -Unique) }
                $previous[$uriSet.Property] = [ordered]@{ redirectUris = @($uriSet.Current) }
            }
        }
        # (0.7.0) The management tag is never part of an ordinary update. Only an explicit adoption (AdoptExisting)
        # proposes it, as its own AdoptApplication action that the apply runs only with -AllowAdoption.
        $adoptAction = $null
        $tagged = $tag -in $current.tags
        if (-not $tagged -and $App.adoption -eq 'AdoptExisting') {
            $adoptAction = New-M365TkAction -ResourceKey $label -Operation AdoptApplication -Tier Adoption -Description "Adopt application '$($current.displayName)': add the management tag $tag." -Method PATCH -Uri "v1.0/applications/$($current.id)" -Body ([ordered]@{ tags = @(@($current.tags) + $tag | Sort-Object -Unique) }) -Previous ([ordered]@{ tags = @($current.tags) }) -Rollback @{ method = 'PATCH'; uri = "v1.0/applications/$($current.id)"; body = [ordered]@{ tags = @($current.tags) } }
        }
        elseif (-not $tagged -and $App.adoption -eq 'ExternallyManaged') {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "Application '$($current.displayName)' is externally managed: it is not adopted and no management tag is proposed."))
        }
        $result.Ownership = switch ($App.adoption) {
            'ExternallyManaged' { New-M365TkOwnership -ResourceKey $label -Ownership ExternallyManaged -Basis 'Declared ExternallyManaged: compared, never changed.' }
            'AdoptExisting' { New-M365TkOwnership -ResourceKey $label -Ownership Adopted -Basis $(if ($tagged) { 'Declared AdoptExisting; the management tag is present.' } else { 'Declared AdoptExisting; adoption is proposed (AdoptApplication, requires -AllowAdoption).' }) }
            default { New-M365TkOwnership -ResourceKey $label -Ownership ToolkitCreated -Basis 'Found by its management tag.' }
        }
        if ($App.signInAudience -and $App.signInAudience -ne $current.signInAudience) {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Drift -Message "signInAudience is '$($current.signInAudience)', desired '$($App.signInAudience)'. Audience changes are not applied automatically." -Resolution 'Change the audience deliberately after reviewing its impact.'))
        }
        if ($patch.Count) {
            $actions.Add((New-M365TkAction -ResourceKey $label -Operation UpdateApplication -Tier IdentityModify -Description "Update application '$($current.displayName)': $(@($patch.Keys) -join ', ') (additive)." -Method PATCH -Uri "v1.0/applications/$($current.id)" -Body $patch -Previous $previous -Rollback @{ method = 'PATCH'; uri = "v1.0/applications/$($current.id)"; body = $previous }))
        }
        if ($adoptAction) { $actions.Add($adoptAction) }
        else {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "Application '$($current.displayName)' matches the desired registration."))
        }
        foreach ($credential in @($snapshot.credentials | Where-Object state -in 'Expired', 'Expiring')) {
            $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Warning -Message "A $($credential.type) credential ($($credential.keyId)) is $($credential.state.ToLowerInvariant()) (ends $($credential.endDateTime))." -Resolution 'Rotate the credential.'))
        }

        if ($snapshot.servicePrincipal) {
            $known[$spRef] = @{ id = $snapshot.servicePrincipal.id }
            $spIdValue = $snapshot.servicePrincipal.id
            $existingAssignments = @($snapshot.appRoleAssignments)
            $existingGrants = @($snapshot.delegatedPermissionGrants)
        }
        else {
            $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateServicePrincipal -Tier IdentityCreate -Description "Create the missing service principal for '$($current.displayName)'." -Method POST -Uri 'v1.0/servicePrincipals' -Body ([ordered]@{ appId = $current.appId }) -Produces $spRef -Rollback @{ method = 'DELETE'; uri = 'v1.0/servicePrincipals/{result.id}' }))
        }
    }

    # 4. Admin consent. Application permissions: one app role assignment each. Delegated: one AllPrincipals grant per resource.
    $wantApplication = [bool]($App.adminConsent -and $App.adminConsent.application)
    $wantDelegated = [bool]($App.adminConsent -and $App.adminConsent.delegated)
    $roleConsents = @($consents | Where-Object Type -eq 'Role')
    $scopeConsents = @($consents | Where-Object Type -eq 'Scope')
    if ($roleConsents -and -not $wantApplication) {
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Warning -Message 'Application permissions are declared but adminConsent.application is not requested; they stay inactive until an administrator consents.'))
    }
    if ($scopeConsents -and -not $wantDelegated) {
        $findings.Add((New-M365TkFinding -ResourceKey $label -Kind Warning -Message 'Delegated permissions are declared but adminConsent.delegated is not requested; users or an administrator must consent interactively.'))
    }
    if ($wantApplication) {
        foreach ($role in $roleConsents) {
            if (@($existingAssignments | Where-Object { $_.resourceId -eq $role.ResourceSpId -and $_.appRoleId -ieq $role.Id }).Count) {
                $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "Application permission $($role.Value) on $($role.ResourceName) is already granted."))
                continue
            }
            $uri = "v1.0/servicePrincipals/$($role.ResourceSpId)/appRoleAssignedTo"
            $actions.Add((New-M365TkAction -ResourceKey $label -Operation GrantApplicationPermission -Tier AdminConsent -Description "Grant tenant-wide admin consent for application permission $($role.Value) on $($role.ResourceName)." -Method POST -Uri $uri -Body ([ordered]@{ principalId = $spIdValue; resourceId = $role.ResourceSpId; appRoleId = $role.Id }) -Rollback @{ method = 'DELETE'; uri = "$uri/{result.id}" }))
        }
    }
    if ($wantDelegated) {
        foreach ($group in @($scopeConsents | Group-Object ResourceSpId)) {
            $resourceSpId = $group.Name
            $desiredScopes = @($group.Group.Value | Sort-Object -Unique)
            $grant = @($existingGrants | Where-Object { $_.resourceId -eq $resourceSpId -and $_.consentType -eq 'AllPrincipals' }) | Select-Object -First 1
            $resourceName = $group.Group[0].ResourceName
            if ($grant) {
                $missing = @($desiredScopes | Where-Object { $_ -notin $grant.scopes })
                if (-not $missing) {
                    $findings.Add((New-M365TkFinding -ResourceKey $label -Kind NoChange -Message "Delegated consent on $resourceName already covers $($desiredScopes -join ' ')."))
                    continue
                }
                $union = (@($grant.scopes) + $missing | Sort-Object -Unique) -join ' '
                $previousScope = $grant.scopes -join ' '
                $actions.Add((New-M365TkAction -ResourceKey $label -Operation UpdateDelegatedPermissionGrant -Tier AdminConsent -Description "Extend tenant-wide delegated consent on $resourceName with $($missing -join ' ')." -Method PATCH -Uri "v1.0/oauth2PermissionGrants/$($grant.id)" -Body ([ordered]@{ scope = $union }) -Previous @{ scope = $previousScope } -Rollback @{ method = 'PATCH'; uri = "v1.0/oauth2PermissionGrants/$($grant.id)"; body = @{ scope = $previousScope } }))
            }
            else {
                $actions.Add((New-M365TkAction -ResourceKey $label -Operation CreateDelegatedPermissionGrant -Tier AdminConsent -Description "Grant tenant-wide delegated consent on $resourceName for $($desiredScopes -join ' ')." -Method POST -Uri 'v1.0/oauth2PermissionGrants' -Body ([ordered]@{ clientId = $spIdValue; consentType = 'AllPrincipals'; resourceId = $resourceSpId; scope = ($desiredScopes -join ' ') }) -Rollback @{ method = 'DELETE'; uri = 'v1.0/oauth2PermissionGrants/{result.id}' }))
            }
        }
    }
    $result
}
