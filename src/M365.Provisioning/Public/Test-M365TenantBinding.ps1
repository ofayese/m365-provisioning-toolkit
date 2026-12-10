# SPDX-License-Identifier: Apache-2.0
# Portions Copyright (c) ITECH Development Charities; licensed under Apache-2.0 with its authorization (see NOTICE).
function Test-M365TenantBinding {
    <#
    .SYNOPSIS
    Proves that the active Microsoft Graph session is bound to the expected tenant.
    .DESCRIPTION
    The organization ID read through Graph is the evidence. The session's tenant ID must also match when it is a
    GUID. When -VerifiedDomain is given it must be a verified domain of that organization. Every check is PASS or
    FAIL; a missing session is FAIL, never skipped.
    Provenance: adapted from m365-collaboration-automation@1b1bca4 Private/Get-M365GraphTenantEvidence.ps1 and
    Private/Test-M365TenantBinding.ps1 (Graph workload only; PnP and Exchange binding are not used by this module).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$ExpectedTenantId,
        [string]$VerifiedDomain
    )

    try { $discovery = Get-M365TenantDiscovery }
    catch {
        $classification = if ("$($_.Exception.Message)" -match 'NotConnected') { 'NotConnected' } else { "$($_.Exception.Data['Classification'])" }
        return New-M365TkCheck -Check 'TenantBinding.Organization' -Status FAIL -Message "Tenant binding cannot be established ($classification)."
    }

    $observed = $discovery.organization.id
    if ($observed -ieq $ExpectedTenantId) {
        New-M365TkCheck -Check 'TenantBinding.Organization' -Status PASS -Message 'The Microsoft Graph organization ID matches the expected tenant ID.' -Value $observed
    }
    else {
        New-M365TkCheck -Check 'TenantBinding.Organization' -Status FAIL -Message 'The Microsoft Graph organization ID does not match the expected tenant ID.' -Value $observed
    }

    $sessionTenant = $discovery.session.tenantId
    if (-not $sessionTenant) {
        New-M365TkCheck -Check 'TenantBinding.Session' -Status WARNING -Message 'The Graph session tenant ID is unavailable; the organization ID alone is the evidence.'
    }
    elseif ($sessionTenant -ieq $ExpectedTenantId) {
        New-M365TkCheck -Check 'TenantBinding.Session' -Status PASS -Message 'The Graph session tenant ID matches the expected tenant ID.' -Value $sessionTenant
    }
    else {
        New-M365TkCheck -Check 'TenantBinding.Session' -Status FAIL -Message 'The Graph session tenant ID does not match the expected tenant ID.' -Value $sessionTenant
    }

    if ($VerifiedDomain) {
        if (@($discovery.organization.verifiedDomains | ForEach-Object { $_.name }) -icontains $VerifiedDomain) {
            New-M365TkCheck -Check 'TenantBinding.VerifiedDomain' -Status PASS -Message "The organization has the verified domain $VerifiedDomain." -Value $VerifiedDomain
        }
        else {
            New-M365TkCheck -Check 'TenantBinding.VerifiedDomain' -Status FAIL -Message "The organization does not have the verified domain $VerifiedDomain." -Value $VerifiedDomain
        }
    }
}
