# SPDX-License-Identifier: Apache-2.0
@{
    RootModule        = 'M365.Provisioning.psm1'
    ModuleVersion     = '0.7.1'
    GUID              = '8d0f4b7e-3a52-4c51-9d0e-6f1f6c2b9a41'
    Author            = 'ITECH Development Charities'
    CompanyName       = 'ITECH Development Charities'
    Copyright         = '(c) 2026 the M365.Provisioning contributors; portions (c) ITECH Development Charities. Licensed under the Apache License, Version 2.0.'
    Description       = 'General-purpose Microsoft 365 provisioning and administration: discovery, desired-state planning, digest-bound apply, export, drift detection and rollback for Entra applications, consent, SharePoint and OneDrive.'
    PowerShellVersion = '7.4'
    # Microsoft.Graph.Authentication supplies Invoke-MgGraphRequest and Get-MgContext. It is not declared in
    # RequiredModules so that offline validation and unit tests run without it; commands that reach the tenant
    # check for it at run time.
    FunctionsToExport = @(
        'Compare-M365ApplicationPermission',
        'ConvertFrom-M365SetupEnvelope',
        'Export-M365ProvisioningConfiguration',
        'Get-M365ApplicationState',
        'Get-M365DriveState',
        'Get-M365OneDriveFolderState',
        'Get-M365PermissionClassification',
        'Get-M365ProvisioningRequestAudit',
        'Get-M365ProvisioningRequiredScope',
        'Get-M365ProvisioningRollbackPlan',
        'Get-M365ReadCapability',
        'Get-M365SiteState',
        'Get-M365TenantDiscovery',
        'Import-M365ProvisioningConfiguration',
        'Invoke-M365ProvisioningPlan',
        'Invoke-M365ProvisioningRollback',
        'New-M365ProvisioningPlan',
        'Test-M365ProvisioningConfiguration',
        'Test-M365ProvisioningDrift',
        'Test-M365TenantBinding'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Microsoft365', 'Graph', 'Entra', 'SharePoint', 'OneDrive', 'Provisioning', 'DesiredState')
            LicenseUri = 'https://github.com/ofayese/m365-provisioning-toolkit/blob/feature/foundation/LICENSE'
            ProjectUri = 'https://github.com/ofayese/m365-provisioning-toolkit'
        }
    }
}
