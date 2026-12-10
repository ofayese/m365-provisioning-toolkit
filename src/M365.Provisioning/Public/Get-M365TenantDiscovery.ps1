# SPDX-License-Identifier: Apache-2.0
function Get-M365TenantDiscovery {
    <#
    .SYNOPSIS
    Read-only discovery of the connected tenant and the current Microsoft Graph session.
    .DESCRIPTION
    Returns the organization ID, display name and verified domains, and the session's authentication type,
    client ID, tenant ID and granted scopes. Tokens and the signed-in account name are never read or returned.
    Throws NotConnected when there is no Microsoft Graph session.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $context = Get-M365TkGraphContext
    $org = @(Invoke-M365TkGraphRequest -Uri 'v1.0/organization?$select=id,displayName,verifiedDomains' -All)
    if ($org.Count -ne 1) { throw "Expected exactly one organization from Microsoft Graph, received $($org.Count) (UnexpectedOrganizationCount)." }
    $organization = $org[0]

    [pscustomobject][ordered]@{
        session      = $context
        organization = [pscustomobject][ordered]@{
            id              = "$($organization.id)"
            displayName     = "$(Get-M365TkMember $organization 'displayName')"
            verifiedDomains = @(@(Get-M365TkMember $organization 'verifiedDomains') | Where-Object { $_ } | Sort-Object { "$(Get-M365TkMember $_ 'name')" } | ForEach-Object {
                    [pscustomobject][ordered]@{ name = "$(Get-M365TkMember $_ 'name')"; isDefault = [bool](Get-M365TkMember $_ 'isDefault'); isInitial = [bool](Get-M365TkMember $_ 'isInitial') }
                })
        }
    }
}

function Get-M365TkGraphContext {
    # Copies only the non-secret members of the Microsoft Graph context.
    if (-not (Get-Command -Name Get-MgContext -ErrorAction SilentlyContinue)) {
        throw 'Microsoft.Graph.Authentication is not available. Install it and run Connect-MgGraph (NotConnected).'
    }
    $context = Get-MgContext
    if (-not $context) { throw 'There is no Microsoft Graph session. Run Connect-MgGraph against the target tenant first (NotConnected).' }
    $tenantId = "$($context.TenantId)"
    [pscustomobject][ordered]@{
        authType = "$($context.AuthType)"
        clientId = "$($context.ClientId)"
        tenantId = $(if ($tenantId -as [guid]) { $tenantId } else { $null })
        scopes   = @(@($context.Scopes) | Where-Object { $_ } | ForEach-Object { "$_" } | Sort-Object -Unique)
    }
}
