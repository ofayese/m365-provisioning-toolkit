#requires -Version 7.4
<#
.SYNOPSIS
Read-only validation of an owner-approved Microsoft 365 scope: tenant binding, applications, requested versus
granted permissions, sites, libraries, folders, OneDrive, configuration export and non-mutating planning. Proves,
from the module's request audit, that no write was sent.

.DESCRIPTION
This script never signs in. The operator signs in first with Connect-MgGraph in the same PowerShell session,
using read-only delegated scopes (docs/runbooks.md section F lists the exact commands).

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
  8. Dispositions: one row per item (PASS, FAIL, BLOCKED, NOT CHECKED, UNSUPPORTED, INCONCLUSIVE) with the reason,
     and their counts. A refused read is BLOCKED and a 404 is INCONCLUSIVE; neither is reported as "none".

  9. (0.5.0) Identities: each read resource is compared with scope.expectedIdentities (ResourceIdentity rows), and
     each scope.pending entry is reported BLOCKED on its own. validationComplete is true only when nothing is FAIL,
     BLOCKED or INCONCLUSIVE.

With -GrantedScope (the scopes in the session's access token), a step whose permission the token lacks is not
attempted and no request is sent for it: it is recorded as Blocked (ScopeNotInToken). A successful sign-in is never
taken as proof that the discovery permissions are available.

Each step is recorded; one failed read does not stop the others. Output, all under -OutputDirectory:
  validation.json   the run record (kind 'readOnlyValidation'), also written to stdout unless -Quiet
  export.json       the exported adoption configuration (step 6)
  plan.json         the plan of export.json (step 6)
  requests.json     every request sent: method and path only
These files name real tenants, users and resources: keep them under evidence/ (ignored by Git).

Exit codes: 0 every step succeeded and no write was sent; 2 invalid scope or arguments; 3 not connected or tenant
binding failed; 7 at least one read step failed or was not attempted for lack of a permission (no write was sent);
1 unexpected error, or any write was sent or attempted (treat as an incident).

.EXAMPLE
Connect-MgGraph -TenantId <tenant-id> -Scopes User.Read,Application.Read.All,Directory.Read.All,Sites.Read.All,Files.Read.All -NoWelcome
./scripts/Invoke-M365ReadOnlyValidation.ps1 -ScopePath ./config/b1-scope.json -OutputDirectory ./evidence/b1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ScopePath,
    [Parameter(Mandatory)][string]$OutputDirectory,
    # (0.5.0) The delegated scopes actually present in the session's access token (its 'scp' claim). When given,
    # a step whose required permission is absent is not attempted: it is recorded as Blocked (ScopeNotInToken)
    # and no request is sent for it. When omitted, every step is attempted, as before.
    [string[]]$GrantedScope,
    # (0.5.0) The signed-in account. Used only to accept Files.Read for that account's own OneDrive.
    [string]$SignedInUserPrincipalName,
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
    scope = $null; tenantBinding = @(); session = $null; grantedScopes = $null; steps = $steps; requestAudit = $null
    dispositions = @(); dispositionCounts = $null; validationComplete = $false; files = [ordered]@{}
}

# (0.5.0) Delegated permissions each step needs, as groups that must all be satisfied by at least one of their
# members (Microsoft Graph v1.0 permission tables; write-capable members are listed because they include read).
$directoryRead = 'Directory.Read.All', 'Directory.ReadWrite.All', 'Directory.AccessAsUser.All'
$scopeRequirement = @{
    Application = @(
        (@('Application.Read.All', 'Application.ReadWrite.All') + $directoryRead),
        (@('DelegatedPermissionGrant.Read.All', 'DelegatedPermissionGrant.ReadWrite.All') + $directoryRead))
    Site        = @(, @('Sites.Read.All', 'Sites.ReadWrite.All', 'Sites.Manage.All', 'Sites.FullControl.All'))
    OneDrive    = @(, @('Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All', 'Sites.Manage.All', 'Sites.FullControl.All'))
}

function Get-MissingScopeGroup {
    # The requirement groups the token does not satisfy; empty when every group has a member in the token.
    param([object[]]$Requirement, [string[]]$Granted, [string[]]$AlsoAccepted = @())
    , @(foreach ($group in $Requirement) {
            $accepted = @($group) + @($AlsoAccepted)
            if (-not @($accepted | Where-Object { $Granted -contains $_ }).Count) { , @($group) }
        })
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

function Get-ValidationDisposition {
    <#
    One row per validated item: PASS, FAIL, BLOCKED, NOT CHECKED, UNSUPPORTED or INCONCLUSIVE, with the reason.
    A refused read is BLOCKED, never "none"; a 404 is INCONCLUSIVE, never proof of absence; a permission listing is
    PASS only as "what this caller could see" (complete = $false).
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Record, $Scope)
    $rows = [Collections.Generic.List[object]]::new()
    $add = { param($Item, $Target, $Disposition, $Reason, $Complete) $rows.Add([pscustomobject][ordered]@{ item = $Item; target = $Target; disposition = $Disposition; reason = $Reason; complete = $Complete }) }
    $permissionRow = {
        param($Target, $State)
        if ($State.permissionSummary) { & $add 'PermissionListing' $Target 'PASS' 'Listed as visible to this session; caller-dependent, not an effective-access inventory.' $false }
        elseif ($State.notChecked) { & $add 'PermissionListing' $Target 'NOT CHECKED' "$($State.notChecked)" $null }
    }
    foreach ($check in @($Record.tenantBinding)) { & $add 'TenantBinding' "$($check.check)" "$($check.status)" "$($check.message)" $null }
    $bound = $Record.tenantBinding -and -not @($Record.tenantBinding | Where-Object { $_.status -in 'FAIL', 'NOT CHECKED' }).Count
    if (-not $bound) {
        & $add 'ApprovedScope' 'all' 'BLOCKED' 'Tenant binding did not pass, so nothing in the scope was read.' $null
    }
    else {
        foreach ($pair in @(@{ Name = 'applications'; Item = 'ApplicationState' }, @{ Name = 'sites'; Item = 'SiteState' }, @{ Name = 'oneDrive'; Item = 'OneDriveState' })) {
            if (-not @($Scope.($pair.Name) | Where-Object { $_ }).Count) { & $add $pair.Item '(none approved)' 'BLOCKED' "The scope lists no approved $($pair.Name); the identifiers are missing." $null }
        }
        foreach ($item in @($Scope.pending | Where-Object { $_ })) {
            $pendingItem = @{ applications = 'ApplicationState'; sites = 'SiteState'; siteFolders = 'LibraryFolder'; oneDriveFolders = 'OneDriveFolder' }["$($item.category)"]
            & $add $pendingItem "$($item.name)" 'BLOCKED' "Identifier not supplied: $($item.reason)" $null
        }
        foreach ($site in @($Scope.sites | Where-Object { $_ -and -not @($_.folders | Where-Object { $_ }).Count -and -not @($_.libraries.folders | Where-Object { $_ }).Count })) {
            & $add 'LibraryFolder' "$($site.url)" 'BLOCKED' 'The scope lists no approved folder paths for this site (library name and exact folder paths not supplied); no folder was read.' $null
        }
        foreach ($step in @($Record.steps)) {
            if ($step.status -eq 'Blocked') { & $add $step.step $step.target 'BLOCKED' "$($step.message)" $null; continue }
            if ($step.status -eq 'Failed') {
                if ($step.classification -eq 'Authorization') { & $add $step.step $step.target 'BLOCKED' 'Refused for this session (missing scope or rights). Not evidence of absence.' $null }
                else { & $add $step.step $step.target 'FAIL' "$($step.classification) $($step.message)".Trim() $null }
                continue
            }
            if ($step.status -eq 'NotFound') { & $add $step.step $step.target 'INCONCLUSIVE' 'Not found by this session. Not proof of absence.' $null; continue }
            $result = $step.result
            switch ($step.step) {
                'SiteState' {
                    & $add 'SiteState' $step.target 'PASS' 'Site, libraries and columns read.' $null
                    if ($null -eq $result.applicationGrants) { & $add 'SiteApplicationGrants' $step.target 'NOT CHECKED' 'Needs Sites.FullControl.All, which this run does not request.' $null }
                    $unread = @($result.libraries | Where-Object { $null -eq $_.applicationGrants }).Count
                    if ($unread) { & $add 'LibraryApplicationGrants' $step.target 'NOT CHECKED' "$unread library grant listing(s) not readable by this session." $null }
                    foreach ($folder in @($result.folders)) {
                        $target = "$($step.target) :: $($folder.library)/$($folder.path)"
                        if (-not $folder.libraryExists) { & $add 'LibraryFolder' $target 'INCONCLUSIVE' 'Library not visible to this session.' $null }
                        elseif (-not $folder.exists) { & $add 'LibraryFolder' $target 'INCONCLUSIVE' 'Folder not found by this session.' $null }
                        else { & $add 'LibraryFolder' $target 'PASS' 'Folder read.' $null; & $permissionRow $target $folder }
                    }
                }
                'LibraryDrive' {
                    & $add 'LibraryDrive' $step.target 'PASS' "Drive read by its approved ID; library display name '$($result.name)'." $null
                    $siteUrl = ($step.target -split ' :: ')[0]
                    foreach ($folder in @($result.folders)) {
                        $target = "$siteUrl :: $($result.name)/$($folder.path)"
                        if (-not $folder.exists) { & $add 'LibraryFolder' $target 'INCONCLUSIVE' 'Folder not found by this session.' $null }
                        else { & $add 'LibraryFolder' $target 'PASS' 'Folder read.' $null; & $permissionRow $target $folder }
                    }
                }
                'OneDriveState' {
                    if (-not $result.provisioned) { & $add 'OneDriveState' $step.target 'INCONCLUSIVE' "$($result.note)" $null }
                    elseif ($step.target -match ':/' -and -not $result.folder) { & $add 'OneDriveFolder' $step.target 'INCONCLUSIVE' 'Folder not found by this session.' $null }
                    elseif ($result.folder) { & $add 'OneDriveFolder' $step.target 'PASS' 'Folder read.' $null; & $permissionRow $step.target $result.folder }
                    else { & $add 'OneDriveState' $step.target 'PASS' 'OneDrive metadata read; no document was listed.' $null }
                }
                default { & $add $step.step $step.target 'PASS' 'Read completed.' $null }
            }
        }
        $export = @($Record.steps | Where-Object step -eq 'ConfigurationExport') | Select-Object -First 1
        if ($export -and $export.status -in 'Blocked', 'Failed') { & $add 'ChangePlan' 'export.json' 'BLOCKED' 'Not planned: the configuration export did not complete.' $null }
        if ($Scope.exportAndPlan -eq $false) { & $add 'ChangePlan' 'export.json' 'NOT CHECKED' 'exportAndPlan is false in the scope.' $null }
        elseif (-not (@($Scope.applications).Count + @($Scope.sites).Count)) { & $add 'ChangePlan' 'export.json' 'BLOCKED' 'No approved application or site to export and plan.' $null }
        foreach ($row in @(Get-IdentityDisposition -Record $Record -Scope $Scope)) { $rows.Add($row) }
    }
    & $add 'SynchronizationValidation' 'consumer' 'UNSUPPORTED' 'Owned by the consumer with its runtime identity (contract section 11).' $null
    & $add 'EmployeeAuthorizationValidation' 'consumer' 'UNSUPPORTED' 'Owned by the consumer against an administrator view (contract section 11).' $null
    if ($Record.requestAudit) {
        $clean = -not $Record.requestAudit.writesSent -and -not $Record.requestAudit.writesRefused
        & $add 'NoRemoteMutation' 'request audit' $(if ($clean) { 'PASS' } else { 'FAIL' }) "Requests by method: $(($Record.requestAudit.byMethod | ConvertTo-Json -Compress)); writes sent $($Record.requestAudit.writesSent), refused $($Record.requestAudit.writesRefused)." $null
    }
    , $rows.ToArray()
}

function Get-ObjectProperty {
    # The properties of a JSON object, or nothing when the object is absent.
    param($InputObject)
    if ($null -ne $InputObject) { @($InputObject.PSObject.Properties) }
}

function Get-IdentityDisposition {
    <#
    (0.5.0) Compares what was read with scope.expectedIdentities. PASS: the approved identifier matches. FAIL: the
    scope reached a different resource than the one approved. INCONCLUSIVE: the approved library is not among those
    visible to this session. NOT CHECKED: the resource was not read in this run, so nothing could be compared.
    #>
    param([Parameter(Mandatory)][Collections.IDictionary]$Record, $Scope)
    $expected = $Scope.expectedIdentities
    if (-not $expected) { return }
    $row = { param($Target, $Disposition, $Reason) [pscustomobject][ordered]@{ item = 'ResourceIdentity'; target = $Target; disposition = $Disposition; reason = $Reason; complete = $null } }
    $readStep = { param($Name, $Target) @($Record.steps | Where-Object { $_.step -eq $Name -and $_.target -eq $Target -and $_.status -eq 'Succeeded' }) | Select-Object -First 1 }
    $same = { param($A, $B) "$A".Trim().ToLowerInvariant() -eq "$B".Trim().ToLowerInvariant() }

    foreach ($property in @(Get-ObjectProperty $expected.applications)) {
        $roles = @($property.Value.responsibilities | Where-Object { $_ })
        $target = "application $($property.Name)$(if ($roles) { ' (' + ($roles -join ' + ') + ')' }) registration object"
        $step = & $readStep 'ApplicationState' $property.Name
        if (-not $step) { & $row $target 'NOT CHECKED' 'The application was not read in this run.'; continue }
        if (& $same $step.result.application.id $property.Value.objectId) { & $row $target 'PASS' 'Registration object ID matches the approved value.' }
        else { & $row $target 'FAIL' 'Registration object ID differs from the approved value: a different registration was reached.' }
    }
    foreach ($property in @(Get-ObjectProperty $expected.sites)) {
        $step = & $readStep 'SiteState' $property.Name
        if ($property.Value.siteId) {
            $target = "$($property.Name) site ID"
            if (-not $step) { & $row $target 'NOT CHECKED' 'The site was not read in this run.' }
            elseif (& $same $step.result.id $property.Value.siteId) { & $row $target 'PASS' 'Site ID matches the approved value.' }
            else { & $row $target 'FAIL' 'Site ID differs from the approved value: a different site was reached.' }
        }
        foreach ($driveId in @($property.Value.driveIds | Where-Object { $_ })) {
            $target = "$($property.Name) approved library (drive $($driveId.Substring(0, [Math]::Min(8, $driveId.Length)))...)"
            if (-not $step) { & $row $target 'NOT CHECKED' 'The site was not read in this run.'; continue }
            $library = @($step.result.libraries | Where-Object { & $same $_.driveId $driveId }) | Select-Object -First 1
            if ($library) { & $row $target 'PASS' "Approved drive found; library display name '$($library.name)'." }
            else { & $row $target 'INCONCLUSIVE' 'The approved drive is not among the libraries visible to this session. Not proof that it is absent.' }
        }
    }
    foreach ($property in @(Get-ObjectProperty $expected.oneDrive)) {
        $upn = $property.Name
        $steps = @($Record.steps | Where-Object { $_.step -eq 'OneDriveState' -and ($_.target -eq $upn -or $_.target.StartsWith("${upn}:/")) -and $_.status -eq 'Succeeded' -and $_.result.provisioned })
        if ($property.Value.driveId) {
            $target = "$upn OneDrive drive ID"
            if (-not $steps) { & $row $target 'NOT CHECKED' 'The OneDrive was not read in this run.' }
            elseif (@($steps | Where-Object { -not (& $same $_.result.driveId $property.Value.driveId) }).Count) { & $row $target 'FAIL' 'Drive ID differs from the approved value: a different OneDrive was reached.' }
            else { & $row $target 'PASS' 'Drive ID matches the approved value.' }
        }
        foreach ($folder in @(Get-ObjectProperty $property.Value.folderItemIds)) {
            $target = "${upn}:/$($folder.Name) item ID"
            $step = @($steps | Where-Object target -eq "${upn}:/$($folder.Name)") | Select-Object -First 1
            if (-not $step -or -not $step.result.folder) { & $row $target 'NOT CHECKED' 'The folder was not read in this run.' }
            elseif (& $same $step.result.folder.itemId $folder.Value) { & $row $target 'PASS' 'Folder item ID matches the approved value.' }
            else { & $row $target 'FAIL' 'Folder item ID differs from the approved value: a different folder was reached.' }
        }
    }
}

function Invoke-ValidationStep {
    # Runs one read step and records it. NotFound is a result, not a failure. With -GrantedScope, a step whose
    # requirement the token does not meet is recorded as Blocked and its action never runs (no request is sent).
    param([string]$Name, [string]$Target, [scriptblock]$Action, [object[]]$Requires, [string[]]$AlsoAccepted = @())
    $entry = [ordered]@{ step = $Name; target = $Target; status = 'Succeeded'; classification = $null; message = $null; result = $null }
    if ($null -ne $script:grantedScopeSet -and $Requires) {
        $missing = Get-MissingScopeGroup -Requirement $Requires -Granted $script:grantedScopeSet -AlsoAccepted $AlsoAccepted
        if ($missing.Count) {
            $entry.status = 'Blocked'; $entry.classification = 'ScopeNotInToken'
            $entry.message = 'Not attempted: the session token carries none of ' + (($missing | ForEach-Object { '(' + ($_ -join ' | ') + ')' }) -join ' and ') + '. No request was sent.'
            $steps.Add([pscustomobject]$entry)
            return
        }
    }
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
    $script:grantedScopeSet = if ($PSBoundParameters.ContainsKey('GrantedScope')) { [string[]]@($GrantedScope | Where-Object { $_ } | Sort-Object -Unique) } else { $null }
    if ($null -ne $script:grantedScopeSet) { $record.grantedScopes = [ordered]@{ source = 'caller (access token scp claim)'; scopes = $script:grantedScopeSet } }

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
        $appRequirement = $scopeRequirement.Application
        $siteRequirement = $scopeRequirement.Site
        foreach ($appId in @($scope.applications | Where-Object { $_ })) {
            Invoke-ValidationStep -Name 'ApplicationState' -Target $appId -Requires $appRequirement -Action { Get-M365ApplicationState -AppId $appId }
            Invoke-ValidationStep -Name 'PermissionComparison' -Target $appId -Requires $appRequirement -Action { Compare-M365ApplicationPermission -AppId $appId }
        }
        foreach ($site in @($scope.sites | Where-Object { $_ })) {
            Invoke-ValidationStep -Name 'SiteState' -Target $site.url -Requires $siteRequirement -Action { Get-M365SiteState -Url $site.url -FolderPath @($site.folders | Where-Object { $_ }) }
            # Approved libraries by drive ID: one GET on the drive resolves its display name; folders are read by path.
            foreach ($library in @($site.libraries | Where-Object { $_ })) {
                Invoke-ValidationStep -Name 'LibraryDrive' -Target "$($site.url) :: drive $($library.driveId)" -Requires $scopeRequirement.OneDrive -Action { Get-M365DriveState -DriveId $library.driveId -FolderPath @($library.folders | Where-Object { $_ }) }
            }
        }
        foreach ($drive in @($scope.oneDrive | Where-Object { $_ })) {
            $folders = @($drive.folders | Where-Object { $_ })
            if (-not $folders) { $folders = @($null) }
            # Files.Read covers the signed-in user's own OneDrive only (Microsoft Graph 'Get drive').
            $own = $SignedInUserPrincipalName -and $drive.userPrincipalName -ieq $SignedInUserPrincipalName
            $alsoAccepted = if ($own) { @('Files.Read', 'Files.ReadWrite') } else { @() }
            foreach ($folder in $folders) {
                $target = if ($folder) { "$($drive.userPrincipalName):/$folder" } else { $drive.userPrincipalName }
                Invoke-ValidationStep -Name 'OneDriveState' -Target $target -Requires $scopeRequirement.OneDrive -AlsoAccepted $alsoAccepted -Action {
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
            $exportRequirement = @(if (@($scope.applications).Count) { $appRequirement }) + @(if (@($scope.sites).Count) { $siteRequirement })
            Invoke-ValidationStep -Name 'ConfigurationExport' -Target 'approved applications and sites' -Requires $exportRequirement -Action {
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
        $blocked = @($steps | Where-Object status -eq 'Blocked').Count
        if ($failed -or $blocked) { $record.status = 'PartiallyCompleted'; $record.exitCode = 7; $record.message = "$failed read step(s) failed and $blocked not attempted (permission not in the token); see steps." }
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

if ($record.scope) {
    $record.dispositions = Get-ValidationDisposition -Record $record -Scope $scope
    $counts = [ordered]@{}
    foreach ($name in 'PASS', 'FAIL', 'BLOCKED', 'NOT CHECKED', 'UNSUPPORTED', 'INCONCLUSIVE') { $counts[$name] = @($record.dispositions | Where-Object disposition -eq $name).Count }
    $record.dispositionCounts = $counts
    # Complete only when nothing is FAIL, BLOCKED or INCONCLUSIVE. NOT CHECKED and UNSUPPORTED rows are declared
    # exclusions of this run (for example site grants without Sites.FullControl.All) and stay listed.
    $record.validationComplete = ($record.exitCode -eq 0) -and -not ($counts.FAIL + $counts.BLOCKED + $counts.INCONCLUSIVE)
}

Write-ValidationRecord -Record $record -Directory $OutputDirectory -NoOutput:$Quiet
exit $record.exitCode
