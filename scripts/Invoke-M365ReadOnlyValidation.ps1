#requires -Version 7.4
<#
.SYNOPSIS
Read-only validation of an owner-approved Microsoft 365 scope: tenant binding, applications, requested versus
granted permissions, sites, libraries, folders, OneDrive, configuration export and non-mutating planning. Proves,
from the module's request audit, that no write was sent.

.DESCRIPTION
This script never signs in. The operator signs in first with Connect-MgGraph in the same PowerShell session,
using read-only delegated scopes (docs/b1-tenant-validation.md lists the exact command).

Order of work:
  1. Validate -ScopePath against schemas/m365-provisioning.validation-scope.v1.schema.json.
  2. Tenant binding against scope.tenantId (and verifiedDomain). Any FAIL stops the run before any other read.
  3. For each approved application: state (registration, service principal, consent, credential metadata) and
     the requested-versus-granted permission comparison.
  4. For each approved site: libraries, columns, application grants and the approved library folders.
  5. For each approved OneDrive: provisioning and the approved folders with their grants.
  6. Unless exportAndPlan is false: export the approved applications and sites as an adoption configuration, and
     plan it. Planning is read-only; its actions are what an apply would do, and nothing is applied here.
  7. Request audit: writesSent and writesRefused must both be 0.

Each step is recorded; one failed read does not stop the others. Output, all under -OutputDirectory:
  validation.json   the run record (kind 'readOnlyValidation'), also written to stdout unless -Quiet
  export.json       the exported adoption configuration (step 6)
  plan.json         the plan of export.json (step 6)
  requests.json     every request sent: method and path only
These files name real tenants, users and resources: keep them under evidence/ (ignored by Git).

Exit codes: 0 every step succeeded and no write was sent; 2 invalid scope or arguments; 3 not connected or tenant
binding failed; 7 at least one read step failed (no write was sent); 1 unexpected error, or any write was sent or
attempted (treat as an incident).

.EXAMPLE
Connect-MgGraph -TenantId <tenant-id> -Scopes User.Read,Application.Read.All,Directory.Read.All,Sites.Read.All,Files.Read.All -NoWelcome
./scripts/Invoke-M365ReadOnlyValidation.ps1 -ScopePath ./config/b1-scope.json -OutputDirectory ./evidence/b1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ScopePath,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$started = [DateTime]::UtcNow
$correlationId = [guid]::NewGuid().ToString()
$steps = [Collections.Generic.List[object]]::new()
$record = [ordered]@{
    schemaVersion = '1.0'; kind = 'readOnlyValidation'; tool = 'M365.Provisioning'; toolVersion = $null
    correlationId = $correlationId; status = 'UnexpectedError'; exitCode = 1; message = $null
    startedUtc = $started.ToString('o'); completedUtc = $null
    scope = $null; tenantBinding = @(); session = $null; steps = $steps; requestAudit = $null; files = [ordered]@{}
}

function Write-ValidationRecord {
    param([Parameter(Mandatory)][Collections.IDictionary]$Record, [Parameter(Mandatory)][string]$Directory, [switch]$NoOutput)
    $Record.completedUtc = [DateTime]::UtcNow.ToString('o')
    $json = ConvertTo-Json -InputObject $Record -Depth 60
    if (Test-Path -LiteralPath $Directory -PathType Container) {
        Set-Content -LiteralPath (Join-Path $Directory 'validation.json') -Value $json -Encoding utf8
    }
    if (-not $NoOutput) { $json }
}

function Invoke-ValidationStep {
    # Runs one read step and records it. NotFound is a result, not a failure.
    param([string]$Name, [string]$Target, [scriptblock]$Action)
    $entry = [ordered]@{ step = $Name; target = $Target; status = 'Succeeded'; classification = $null; message = $null; result = $null }
    try {
        $entry.result = & $Action
        if ($null -eq $entry.result) { $entry.status = 'NotFound' }
    }
    catch {
        $entry.status = 'Failed'
        $entry.classification = "$($_.Exception.Data['Classification'])"
        # Module exceptions never carry service text; other exceptions are reduced to their type.
        $entry.message = if ($_.Exception.Data.Contains('Classification')) { "$($_.Exception.Message)" } else { "$($_.Exception.GetType().Name)" }
    }
    $steps.Add([pscustomobject]$entry)
}

try {
    Import-Module (Join-Path $PSScriptRoot '../src/M365.Provisioning/M365.Provisioning.psd1') -Force
    $record.toolVersion = "$((Get-Module M365.Provisioning).Version)"
    $null = Get-M365ProvisioningRequestAudit -Reset

    # 1. Scope.
    $schema = Join-Path $PSScriptRoot '../src/M365.Provisioning/schemas/m365-provisioning.validation-scope.v1.schema.json'
    if (-not (Test-Path -LiteralPath $ScopePath -PathType Leaf)) { throw [ArgumentException]::new("Scope file not found: $ScopePath") }
    $scopeJson = Get-Content -LiteralPath $ScopePath -Raw
    $valid = $false
    try { $valid = Test-Json -Json $scopeJson -SchemaFile $schema -ErrorAction Stop } catch { $valid = $false }
    if (-not $valid) { throw [ArgumentException]::new('The scope file does not match the validation-scope 1.0 schema.') }
    $scope = $scopeJson | ConvertFrom-Json
    $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
    $record.scope = [ordered]@{
        tenantId = $scope.tenantId; verifiedDomain = $scope.verifiedDomain; approval = $scope.approval
        scopeDigest = (Get-FileHash -LiteralPath $ScopePath -Algorithm SHA256).Hash.ToLowerInvariant()
        applications = @($scope.applications).Count; sites = @($scope.sites).Count; oneDrive = @($scope.oneDrive).Count
    }

    # 2. Binding first: nothing else is read unless the session is bound to the approved tenant.
    $bindingArgs = @{ ExpectedTenantId = $scope.tenantId }
    if ($scope.verifiedDomain) { $bindingArgs.VerifiedDomain = $scope.verifiedDomain }
    $record.tenantBinding = @(Test-M365TenantBinding @bindingArgs)
    if (@($record.tenantBinding | Where-Object { $_.status -in 'FAIL', 'NOT CHECKED' }).Count) {
        $record.status = 'PreconditionFailed'; $record.exitCode = 3
        $record.message = 'Not connected, or the session is not bound to the approved tenant. Nothing else was read.'
    }
    else {
        $record.session = (Get-M365TenantDiscovery).session

        # 3-5. Approved targets only.
        foreach ($appId in @($scope.applications | Where-Object { $_ })) {
            Invoke-ValidationStep -Name 'ApplicationState' -Target $appId -Action { Get-M365ApplicationState -AppId $appId }
            Invoke-ValidationStep -Name 'PermissionComparison' -Target $appId -Action { Compare-M365ApplicationPermission -AppId $appId }
        }
        foreach ($site in @($scope.sites | Where-Object { $_ })) {
            Invoke-ValidationStep -Name 'SiteState' -Target $site.url -Action { Get-M365SiteState -Url $site.url -FolderPath @($site.folders | Where-Object { $_ }) }
        }
        foreach ($drive in @($scope.oneDrive | Where-Object { $_ })) {
            $folders = @($drive.folders | Where-Object { $_ })
            if (-not $folders) { $folders = @($null) }
            foreach ($folder in $folders) {
                $target = if ($folder) { "$($drive.userPrincipalName):/$folder" } else { $drive.userPrincipalName }
                Invoke-ValidationStep -Name 'OneDriveState' -Target $target -Action {
                    if ($folder) { Get-M365OneDriveFolderState -UserPrincipalName $drive.userPrincipalName -FolderPath $folder }
                    else { Get-M365OneDriveFolderState -UserPrincipalName $drive.userPrincipalName }
                }
            }
        }

        # 6. Export and plan: read-only. The plan lists what an apply would do; nothing is applied.
        $exportable = @($scope.applications).Count + @($scope.sites).Count
        if ($scope.exportAndPlan -ne $false -and $exportable) {
            $exportPath = Join-Path $OutputDirectory 'export.json'
            $planPath = Join-Path $OutputDirectory 'plan.json'
            Invoke-ValidationStep -Name 'ConfigurationExport' -Target 'approved applications and sites' -Action {
                $config = Export-M365ProvisioningConfiguration -TenantId $scope.tenantId -ApplicationAppId @($scope.applications | Where-Object { $_ }) -SiteUrl @($scope.sites.url | Where-Object { $_ }) -OutputPath $exportPath
                $record.files.export = $exportPath
                [ordered]@{ applications = @($config.applications).Count; sites = @($config.sites).Count }
            }
            if ($record.files.Contains('export')) {
                Invoke-ValidationStep -Name 'ChangePlan' -Target 'export.json' -Action {
                    $plan = New-M365ProvisioningPlan -Path $exportPath
                    Set-Content -LiteralPath $planPath -Value (ConvertTo-Json -InputObject $plan -Depth 60) -Encoding utf8
                    $record.files.plan = $planPath
                    [ordered]@{
                        status = $plan.status; digest = $plan.digest; summary = $plan.summary
                        actions = @($plan.actions | ForEach-Object { [ordered]@{ id = $_.id; operation = $_.operation; tier = $_.tier; resourceKey = $_.resourceKey; description = $_.description } })
                        findings = @($plan.findings | Where-Object { $_.kind -ne 'NoChange' } | ForEach-Object { [ordered]@{ resourceKey = $_.resourceKey; kind = $_.kind; message = $_.message } })
                    }
                }
            }
        }

        $failed = @($steps | Where-Object status -eq 'Failed').Count
        if ($failed) { $record.status = 'PartiallyCompleted'; $record.exitCode = 7; $record.message = "$failed read step(s) failed; see steps." }
        else { $record.status = 'Succeeded'; $record.exitCode = 0; $record.message = 'Every read step completed.' }
    }
}
catch {
    $record.status = if ($_.Exception -is [ArgumentException]) { 'InvalidScope' } else { 'UnexpectedError' }
    $record.exitCode = if ($_.Exception -is [ArgumentException]) { 2 } else { 1 }
    $record.message = "$($_.Exception.Message)"
}

# 7. Proof of no mutation, from the module's own transport.
if (Get-Command Get-M365ProvisioningRequestAudit -ErrorAction SilentlyContinue) {
    $audit = Get-M365ProvisioningRequestAudit
    $record.requestAudit = [ordered]@{ total = $audit.total; byMethod = $audit.byMethod; writesSent = $audit.writesSent; writesRefused = $audit.writesRefused; truncated = $audit.truncated }
    if (Test-Path -LiteralPath $OutputDirectory -PathType Container) {
        $requestsPath = Join-Path $OutputDirectory 'requests.json'
        Set-Content -LiteralPath $requestsPath -Value (ConvertTo-Json -InputObject @($audit.requests) -Depth 5) -Encoding utf8
        $record.files.requests = $requestsPath
    }
    if ($audit.writesSent -or $audit.writesRefused) {
        $record.status = 'MutationDetected'; $record.exitCode = 1
        $record.message = "Read-only run sent $($audit.writesSent) and attempted $($audit.writesRefused) write(s). Treat as an incident."
    }
}

Write-ValidationRecord -Record $record -Directory $OutputDirectory -NoOutput:$Quiet
exit $record.exitCode
