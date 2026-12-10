# Integration contract - M365.Provisioning 0.7.1

For installers and other tools that call this toolkit (for example the LiZ unified installer). It defines what is
stable: the script interface, exit codes, JSON documents and module functions. Anything not listed here is internal
and may change without notice.

Contract version: **2.0** (0.7.0; unchanged in 0.7.1, which changes licensing only). The major version changed because one outcome now exits differently: an apply or
rollback whose writes were all accepted, but at least one of which could not be read back, used to exit 0
(`Succeeded`) and now exits 8 (`AppliedUnverified`). Nothing else changed incompatibly; 1.0 to 1.5 were additive (see
`CHANGELOG.md`). The new status value lives only in **envelope schema 2.0**: 0.7.0 writes `schemaVersion` `"2.0"`,
and envelope schema 1.0 is kept unchanged for historical envelopes, so no incompatible value appears under the 1.0
identifier (§3a). Consumers pinned to an earlier package (for example 0.3.0, contract 1.2) are unaffected until they
upgrade. It covers the configuration schema 1.0 (0.7.0 adds the adoption value `ExternallyManaged`, §4b),
the envelope schemas 1.0 and 2.0, the validation-scope schema 1.0 and the document kinds `plan`, `journal`, `rollbackPlan`,
`rollbackJournal`, `drift` and `readOnlyValidation`. The toolkit is application-independent: nothing in it names a
consumer, tenant or application; a consumer supplies all of that in its configuration. A breaking change raises the major version of the
affected schema and is listed in the changelog. Additive fields are not breaking changes, so consumers must ignore
fields they do not know.

## 1. How to call it

Use the script when you need a process boundary and an exit code. Use the module when you are already in PowerShell
and want objects.

```powershell
pwsh -NoProfile -File scripts/Invoke-M365Setup.ps1 -Mode <Mode> [options]
```

The script writes exactly one JSON envelope to stdout. With `-OutputPath`, it also writes the envelope to that
file. `-Quiet` suppresses stdout. The process exit code always equals the envelope's `exitCode`.

(1.5) Both scripts (`Invoke-M365Setup.ps1`, `Invoke-M365ReadOnlyValidation.ps1`) run under
`Set-StrictMode -Version Latest`, and their tests run them that way, so a caller that uses StrictMode gets the same
behavior. Module functions run in the module's own scope and are not affected by a caller's StrictMode. (2.0) The
module itself also runs under `Set-StrictMode -Version Latest`; its behavior for absent optional members is unchanged.

| Mode | Contacts Microsoft 365 | Changes the tenant | Required options |
| --- | --- | --- | --- |
| `Validate` | no | no | `-ConfigurationPath` |
| `Permissions` | only with `-TestSession` | no | `-ConfigurationPath` |
| `Discover` | read | no | optional `-TenantId` (adds a binding check) |
| `Plan` | read | no | `-ConfigurationPath` |
| `Drift` | read | no | `-ConfigurationPath` |
| `Export` | read | no | `-TenantId`, `-OutputPath`, `-ApplicationAppId` and/or `-SiteUrl` |
| `Apply` | read + write | **yes**, only with `-Apply` and the approved `-PlanDigest` | `-ConfigurationPath`, `-PlanDigest` |
| `Rollback` | read + write | **yes**, only with `-Apply`, `-AllowDestructive` and the approved `-PlanDigest` | `-JournalPath` |

The script never signs in on its own. The caller either:

- connects first with `Connect-MgGraph` in the same process (module use), or
- passes `-Connect`, which signs in interactively for the tenant in the configuration (or `-TenantId`) and requests
  the least-privileged scopes the mode needs. `Apply` requests write scopes; every other mode requests read scopes.

## 2. Exit codes

| Code | Status | What the caller should do |
| --- | --- | --- |
| 0 | `Succeeded`, `NoChanges`, `WhatIf` | Continue. |
| 1 | `UnexpectedError` | Stop. Report `message` and `correlationId`. |
| 2 | `InvalidConfiguration` | Fix the configuration or arguments; `data.checks` lists the failures. |
| 3 | `PreconditionFailed` | Not connected, wrong tenant, or the session lacks a permission (`data.checks`). |
| 4 | `ChangesPending`, `DriftDetected` | Show the plan for approval, or report the drift. |
| 5 | `Blocked` | The plan has blocked findings (`data.findings` with `kind = Blocked` and a `resolution`). |
| 6 | `AuthorizationRequired` | A human approval is missing: `-Apply`, a tier switch, or a fresh digest (`message` says which). |
| 7 | `PartiallyApplied`, `Failed` | The journal is written. Show it, and offer the rollback plan. |
| 8 | (2.0) `AppliedUnverified` | Every write was sent and accepted, but at least one could not be read back. The journal is written. Do not apply again and do not roll back on this result alone: re-run `Plan` or `Drift` with a session that can read the permission (`NoChanges` confirms the state), then decide. |

Run outcomes are kept distinct. **Not attempted**: exit 2, 3, 5 or 6, and no write was sent (entries are absent or
`NotRun`). **Failed**: exit 7, with the failed entry and its classification. **Executed and accepted**: entry
`Succeeded`. **Verified**: entry `verification.status` `Verified`. **Inconclusive**: `Inconclusive`, and the run exits 8
when nothing else failed. **Mismatched**: `Mismatch`, `NotFound` or `StillPresent`, which fail the entry (exit 7). A run
that is both partial and inconclusive exits 7. The toolkit never repeats a write or starts a rollback by itself.

`scripts/Invoke-M365ReadOnlyValidation.ps1` (1.1) uses the same codes for its `readOnlyValidation` record: 0
`Succeeded`; 1 `UnexpectedError` or `MutationDetected` (a write was sent or attempted: treat it as an incident); 2
`InvalidScope`; 3 `PreconditionFailed` (not connected, or bound to another tenant; nothing else was read); 7
`PartiallyCompleted` (some reads failed, or (1.4) were not attempted because the token lacks their permission; no
write was sent).

## 3. Envelope (schema `src/M365.Provisioning/schemas/m365-provisioning.envelope.v2.schema.json`)

```json
{
  "schemaVersion": "2.0", "tool": "M365.Provisioning", "toolVersion": "0.7.0",
  "mode": "Plan", "status": "ChangesPending", "exitCode": 4,
  "correlationId": "4f0c…", "startedUtc": "…", "completedUtc": "…",
  "message": "Plan digest 9a1e…: 16 action(s), 0 blocked.",
  "data": { "kind": "plan", "...": "..." }
}
```

`data` by mode:

| Mode | `data` |
| --- | --- |
| Validate | `{ checks[] }` |
| Permissions | `{ requirements[], session[]? }` |
| Discover | discovery `{ session, organization }`, or `{ discovery, tenantBinding[] }` with `-TenantId` |
| Plan | plan document (§4) |
| Drift | drift document (§4) |
| Export | `{ outputPath, applications, sites }`. The configuration is written to `outputPath`. |
| Apply | journal document (§4) |
| Rollback | rollback plan (without `-PlanDigest`), or rollback journal |

A **check** is `{ check, status, message, value }`, where `status` is one of `PASS`, `FAIL`, `WARNING` or
`NOT CHECKED`. `NOT CHECKED` never counts as success: the toolkit blocks on it exactly as it blocks on `FAIL`.

### 3a. Envelope versions and consumer migration (0.7.0)

| | Envelope 1.0 | Envelope 2.0 |
| --- | --- | --- |
| Written by | 0.6.0 and earlier (contract 1.x) | 0.7.0 and later (contract 2.0) |
| Schema file | `m365-provisioning.envelope.v1.schema.json` (unchanged, kept) | `m365-provisioning.envelope.v2.schema.json` |
| `schemaVersion` | `"1.0"` | `"2.0"` |
| `status` | 12 values | the same 12 plus `AppliedUnverified` |
| `exitCode` | 0 to 7 | 0 to 8; `AppliedUnverified` must be 8 |
| Writes accepted, one or more not read back | `Succeeded`, exit 0 | `AppliedUnverified`, exit 8 |

**Reading envelopes.** Pick the schema by the envelope's own `schemaVersion`, never by the toolkit version you
expect. A historical 1.0 envelope stays valid under 1.0 and is read as before. `ConvertFrom-M365SetupEnvelope` (§5)
does this: it validates against the declared version and returns `outcome` (`Completed`, `AppliedUnverified`,
`NotApplied`, `Failed`, `Error`), `succeeded` (true only for `Completed`) and `requiresReconciliation`.

**Unsupported versions.** A `schemaVersion` the consumer does not know (for example a future `3.0`) must be refused,
not guessed: treat the run as not confirmed, keep the evidence, and stop. `ConvertFrom-M365SetupEnvelope` throws
`UnsupportedEnvelopeVersion`; an envelope that breaks its declared version's schema throws `InvalidEnvelope`.

**Migrating a consumer from contract 1.x to 2.0.**

1. Accept exit code 8 and status `AppliedUnverified`. Never map either to success: an unknown non-zero exit is
   already a failure, and 8 must stay one.
2. On 8: keep the journal, do not apply the same plan again, and do not roll back on this result alone. Re-run `Plan`
   or `Drift` with a session that can read the permissions; `NoChanges` confirms the state.
3. Validate each envelope against the schema of its own `schemaVersion` (1.0 or 2.0), or call
   `ConvertFrom-M365SetupEnvelope`.
4. Pass `-AllowAdoption` only when a reviewed plan contains `AdoptApplication` actions that the resource owner
   approved (§4b).
A consumer that stays on a 1.x package (for example Akole on 0.3.0, contract 1.2) needs no change until it upgrades.

## 4. Documents

**Plan** (`kind: "plan"`). Fields: `schemaVersion`, `toolVersion`, `tenantId`, `configurationDigest`, `digest`,
`status` (`ChangesPending` | `NoChanges` | `Blocked` | (1.5) `Partial`), (1.5) `coverage { complete, excluded[] }`,
`summary { actions, byTier, blocked, drift, warnings }`,
`requiredPermissions[]`, `tenantBinding[]`, `references`, `actions[]`, `findings[]` and `createdUtc`.

- Each action has `id` (A001…), `resourceKey`, `operation`, `tier`, `beta`, `description`, `method`, `uri`,
  `body`, `produces`, `previous` and `rollback`.
- Each finding has `resourceKey`, `kind` (`NoChange` | `Drift` | `Blocked` | `Warning` | `NotImplemented`),
  `message` and `resolution`.
- `digest` is SHA-256 over canonical JSON of the tool version, tenant, configuration digest, references, actions and
  findings. **Approval is bound to this digest.** Apply re-plans and refuses (`AuthorizationRequired`, reason
  `StalePlan`) if anything changed in between.

**Tiers.** Each tier needs its own switch on `Apply`:

| Tier | Meaning | Switch |
| --- | --- | --- |
| `ResourceCreate`, `ResourceModify`, `IdentityCreate`, `IdentityModify` | Create or additively update | `-Apply` only |
| `AdminConsent` | Tenant-wide consent (app role assignments, AllPrincipals delegated grants) | `-AllowAdminConsent` |
| `PermissionGrant` | Selected-scope grants on sites, libraries, folders | `-AllowPermissionGrant` |
| any action with `beta: true` | Microsoft Graph beta endpoint (site creation without a group) | `-AllowBeta` |
| (0.7.0) `Adoption` | `AdoptApplication`: adds the management tag to an existing application declared `AdoptExisting` | `-AllowAdoption` |
| `Destructive` | Only in rollback plans | `-AllowDestructive` |

### 4b. Ownership and adoption (0.7.0)

Each plan carries `ownership[]`, one record per declared application and site: `{ resourceKey, ownership, basis }`.
It is part of the plan digest.

| `ownership` | Meaning | What the toolkit may change |
| --- | --- | --- |
| `ToolkitCreated` | Created by this plan (`CreateIfMissing`), or found by the toolkit's management tag | As declared; the tag is written at creation |
| `Adopted` | Declared `AdoptExisting`, and tagged or proposed for tagging | As declared, after the `AdoptApplication` action is approved with `-AllowAdoption` |
| `ExternallyManaged` | Declared `ExternallyManaged` | Nothing. Differences become `Drift` findings, never actions; no tag is proposed |
| `Unknown` | Not located, blocked, or not established (for example an existing site declared `CreateIfMissing`) | Nothing it did not create |

Discovered-only resources (read by `Discover`, `Export` or the read-only validation) are never changed and never
tagged. Discovery, export, validation and a partial plan are not adoption: `Export` writes `ExternallyManaged`. To
manage an existing resource, an owner changes its adoption to `AdoptExisting` deliberately, reviews a complete plan,
and applies it with `-AllowAdoption`. The configuration value `ExternallyManaged` requires `appId` (applications) or
`url` (sites), like `AdoptExisting`.

**Journal** (`kind: "journal"`). Fields: `correlationId`, `tenantId`, `planDigest`, `status`, `reasons[]`,
(1.5) `verificationSummary`, `checks[]`, `entries[]` and `plan`. The rollback journal (`kind: "rollbackJournal"`)
carries the same `verificationSummary`.

- (1.5) `verificationSummary { checked, verified, inconclusive, failed, unconfirmedActions[] }` counts the post-write
  verifications in `entries[]`. When `inconclusive` > 0, `reasons[]` also holds one `VerificationInconclusive: ...`
  line naming the unconfirmed action IDs, and the setup envelope's `message` carries it. (2.0) A run that would
  otherwise be `Succeeded` is then `AppliedUnverified` (exit 8) and `reasons[]` gains an `AppliedUnverified: ...` line
  with the reconciliation steps; before 2.0 it was `Succeeded` (exit 0). `PartiallyApplied` and `Failed` are kept.
- Each entry has `actionId`, `operation`, `status` (`Succeeded` | `Failed` | `Blocked` | `NotRun` | `WhatIf`),
  `uri`, `resultId`, `rollback` (with IDs already resolved), `verification` (1.2), `classification` and `message`.
- `verification` (1.2) is set on grant actions. After `CreateApplicationGrant` or `UpdateApplicationGrant` it is
  `{ check: "GrantReadBack", status, expectedRoles, observedRoles, appIdMatched, message, timeUtc }`, where `status` is
  `Verified`, `Mismatch`, `NotFound` or `Inconclusive`. `Mismatch` and `NotFound` fail the entry
  (`GrantVerificationFailed`) and keep its rollback. `Inconclusive` means the read-back itself was refused; the entry
  stays `Succeeded` (the write was accepted) and the run is `AppliedUnverified` (2.0). After a rollback deletes a grant it is
  `{ check: "RevocationReadBack", status }` with `Verified`, `StillPresent` (entry fails, `RevocationNotVerified`)
  or `Inconclusive`. Roles are compared by their highest rank (`read` < `write` < `owner` < `fullcontrol`).
- Execution stops at the first failure. Later entries are `NotRun`.
- Messages never contain service response text, tokens or credential material.

**Rollback plan** (`kind: "rollbackPlan"`) is derived from a journal offline: the journal's actions in reverse
order, all with tier `Destructive`. It has its own `digest`. `manual[]` lists steps Graph cannot perform, such as
deleting a site created through `POST /sites`.

**Drift** (`kind: "drift"`) has `driftDetected`, `missing[]` (actions a plan would take), `differing[]` (Drift
findings) and `plan`.

**Read-only validation record** (`kind: "readOnlyValidation"`, written by `scripts/Invoke-M365ReadOnlyValidation.ps1`
as `validation.json`, with `requests.json` beside it). Fields: `schemaVersion`, `toolVersion`, `correlationId`,
`status`, `exitCode`, `message`, `startedUtc`, `completedUtc`, `scope` (the approved scope as read),
`tenantBinding[]`, `session`, `steps[]` (`step`, `target`, `status`, `classification`, `message`, `result`),
`requestAudit` (`total`, `byMethod`, `writesSent`, `writesRefused`, `truncated`), `files`, and (1.3) `dispositions[]` and
`dispositionCounts`. An invalid scope (exit 2) writes no record.

- Each disposition (1.3) is `{ item, target, disposition, reason, complete }`. `disposition` is one of:

  | Value | Meaning |
  | --- | --- |
  | `PASS` | The item was read and the check holds. `complete: false` marks a caller-dependent or partial view (for example a folder's permission listing) that must not be read as a full inventory |
  | `FAIL` | The read failed for a reason other than authorization, or a write was sent or refused (`NoRemoteMutation`) |
  | `BLOCKED` | A prerequisite is missing: the scope names no approved identifiers for the category, the binding did not pass, or the session was refused (`Authorization`). Never evidence of absence |
  | `NOT CHECKED` | Not attempted in this run (for example application grants on a site without `Sites.FullControl.All`, or planning not requested) |
  | `UNSUPPORTED` | Outside the toolkit by design: `SynchronizationValidation` and `EmployeeAuthorizationValidation` (§11) |
  | `INCONCLUSIVE` | Read, but the result cannot decide the question (a 404 that may mean "not visible to this caller", an unprovisioned or invisible OneDrive) |

- An empty or failed inventory is never reported as an empty one: a refused listing is `BLOCKED` or `NOT CHECKED`,
  and a readable listing is `PASS` with `complete: false`.
- `NoRemoteMutation` is `PASS` only when `writesSent` and `writesRefused` are both 0; `requests.json` lists every
  request with its method and path (no query string).
- (1.4, mapping replaced in 1.5) `-GrantedScope <scopes in the access token>` gates each step on the delegated
  permissions it needs. (1.5) The requirement comes from one endpoint-level map, `Get-M365ReadCapability`, which is
  also what preflight reports: every endpoint the step calls must have one of the permissions its Microsoft Learn page
  documents. A write-capable permission counts only where the page lists it.

  | Step (operation) | Endpoints and accepted delegated permissions |
  | --- | --- |
  | `ApplicationState`, `PermissionComparison` | applications, servicePrincipals, appRoleAssignments: `Application.Read.All`, `Application.ReadWrite.All`, `Directory.Read.All`, `Directory.ReadWrite.All`; oauth2PermissionGrants: `Directory.Read.All`, `DelegatedPermissionGrant.ReadWrite.All`, `Directory.ReadWrite.All` |
  | `SiteState` | site get, list lists: `Sites.Read.All`, `Sites.ReadWrite.All`; columns: also `Sites.Manage.All`, `Sites.FullControl.All`; library drive: as drive get |
  | `LibraryDrive`, `OneDriveState` | drive get, driveItem get, driveItem permissions: `Files.Read.All`, `Files.ReadWrite.All`, `Sites.Read.All`, `Sites.ReadWrite.All`; `Files.Read`, `Files.ReadWrite` only for `-SignedInUserPrincipalName`'s own OneDrive |
  | `ConfigurationExport` | per category: applications as `ApplicationState`; sites as `SiteState` (plus organization get) |

  1.5 no longer accepts `DelegatedPermissionGrant.Read.All` or `Directory.AccessAsUser.All` for application steps,
  nor `Sites.Manage.All` or `Sites.FullControl.All` for site get and drive reads: none of them is documented for those
  requests. A step the token cannot support gets step `status: "Blocked"`, `classification: "ScopeNotInToken"`,
  disposition `BLOCKED`, and no request is sent for it. The record gains `grantedScopes { source, scopes }` and (1.5)
  `capability[]` (`operation`, `satisfied`, `missing[] { endpoint, anyOf }`): the same evaluation preflight shows.
  Without `-GrantedScope` every step is attempted, as in 1.3.
- (1.5) **Partial export and plan.** When the token supports some export categories but not others, the readable
  categories are exported and the rest are excluded, never guessed: `export.json` carries
  `coverage { complete: false, excluded[] { category, reason } }`. Its plan has `status: "Partial"` and `coverage`
  inside the digest; `Invoke-M365ProvisioningPlan` returns `Blocked` (reason `PartialCoverage`) for it whatever
  switches are passed. Nothing is planned for an excluded category: unknown is not absent. Removing `coverage` from
  the file changes the plan digest, so an approval of the partial plan is stale. Rows: `ConfigurationExport` `PASS`
  (`complete: false`) plus one `BLOCKED` row per excluded category; `ChangePlan` likewise.
- (1.5) Each OneDrive is resolved once per run (one `OneDriveState` step for the user, then one per approved folder).
  A folder step that depends on a OneDrive that did not resolve is `Blocked` (`DependencyNotMet`).
- (1.5) `LibraryDrive` results carry `site { siteId, siteUrl, source: "drive.sharepointIds" }` (from the drive's
  `sharepointIds`). Without a `SiteState` read, the site ID and approved-drive identity rows are compared against it
  and labelled `(drive-derived)`. This establishes which site the drive belongs to; it does not read the site, its
  lists, columns or grants, and `SiteState` stays `BLOCKED` when its permission is missing. Scope
  `sites[].libraries[].expectedName` (optional) adds a display-name row; the drive ID remains the identity.
- (1.5) `coverage` in the record: `complete`, `verified[] { item, count }`, `blocked[]`, `notChecked[]`,
  `inconclusive[]` (`item`, `target`, `reason`), `unsupported[]`, `missingPrerequisites[]`,
  `siteConfigurationNotDiscovered[]`, `callerDependent { permissionListings, note }` and `identityComparisons[]`
  (`target`, `disposition`, `source`).
- (1.4) The scope may carry `expectedIdentities` (application `objectId`; site `siteId` and library `driveIds`;
  OneDrive `driveId` and `folderItemIds` by path) and `pending[]` (`category`: `applications`, `sites`,
  `siteFolders`, `oneDriveFolders`; `name`; `reason`), and per site `libraries[]` (`driveId`; `folders` relative to the
  library root): a `LibraryDrive` row is `PASS` with the library display name read from the drive, and each folder a
  `LibraryFolder` row. An application identity may list `responsibilities` (one registration serving several roles). Identities produce `ResourceIdentity` rows: `PASS` on a match
  (a matched library names its display name), `FAIL` when a different resource was reached, `INCONCLUSIVE` when an
  approved library is not visible, `NOT CHECKED` when the resource was not read. Each pending entry, and each site
  without folder paths, is a `BLOCKED` row of its own.
- (1.4) `validationComplete` is `true` only when the exit code is 0 and no disposition is `FAIL`, `BLOCKED` or
  `INCONCLUSIVE`. `NOT CHECKED` and `UNSUPPORTED` rows are declared exclusions and stay listed. Do not present a run
  with `validationComplete: false` as a complete validation.

## 5. Module functions

| Function | Purpose | Reads | Writes |
| --- | --- | --- | --- |
| `Test-M365ProvisioningConfiguration -Path / -Json` | Schema plus semantic validation → checks | - | - |
| `Import-M365ProvisioningConfiguration -Path / -Json` | Validated configuration with `_meta.digest`; throws `InvalidConfiguration` | - | - |
| `Get-M365ProvisioningRequiredScope -Path [-IncludeWrite] / -Plan [-TestSession]` | Least-privilege permission requirements | - / session | - |
| `Get-M365TenantDiscovery` | Session (no token, no account) and organization | Graph | - |
| `Test-M365TenantBinding -ExpectedTenantId [-VerifiedDomain]` | Binding checks | Graph | - |
| `Get-M365ApplicationState -AppId / -Key / -DisplayName` | Registration, service principal, consent, credential metadata | Graph | - |
| `Get-M365SiteState -Url` | Libraries (list and drive IDs, custom columns) and Selected grants | Graph | - |
| `Get-M365SiteState -Url -FolderPath '<library>/<path>'` (1.1) | Also the approved library folders and their grants; `permissionSummary` per folder (1.2, §11) | Graph | - |
| `Get-M365OneDriveFolderState -UserPrincipalName [-FolderPath]` | OneDrive, folder and folder grants; `folder.permissionSummary` (1.2, §11) | Graph | - |
| `Get-M365DriveState -DriveId [-FolderPath]` (1.4) | One drive by ID (`name` = library display name; (1.5) `site` from `sharepointIds`) and approved folders with their grants and `permissionSummary`; no folder contents | Graph | - |
| `Get-M365OneDriveFolderState ... -DriveId` (1.5) | Reads only the folder in an already resolved OneDrive | Graph | - |
| `Get-M365ReadCapability [-Operation] [-GrantedScope] [-OwnOneDrive]` (1.5) | Endpoint-level read permissions per validation operation, and whether a token satisfies them | - | - |
| `Get-M365PermissionClassification -Permission` (1.5) | `ReadOnly`, `WriteCapable`, `Authentication` or `Unclassified`, from the permission name's operation segment | - | - |
| `Export-M365ProvisioningConfiguration ... -ExcludedCategory @{ <category> = <reason> }` (1.5) | Partial export with `coverage.complete = false` | Graph | local file |
| `Compare-M365ApplicationPermission -AppId` (1.1) | Requested versus granted permissions: `Granted`, `RequestedNotGranted`, `GrantedNotRequested` | Graph | - |
| `Get-M365ProvisioningRequestAudit [-Reset]` (1.1) | Requests sent in this session (method and path), `writesSent`, `writesRefused` | - | - |
| `New-M365ProvisioningPlan -Path / -Configuration` | Plan document | Graph | - |
| `Test-M365ProvisioningDrift -Path / -Configuration` | Drift document | Graph | - |
| `Export-M365ProvisioningConfiguration` | Brownfield configuration describing what exists, with adoption `ExternallyManaged` (0.7.0; discovery, not adoption); validated before return | Graph | local file |
| `ConvertFrom-M365SetupEnvelope -Json` (0.7.0) | Version-aware envelope reader (§3a): `outcome`, `succeeded`, `requiresReconciliation`; refuses unknown versions | - | - |
| `Invoke-M365ProvisioningPlan -ExpectedPlanDigest -Apply [...]` | Apply an approved plan → journal | Graph | **tenant** |
| `Get-M365ProvisioningRollbackPlan -JournalPath / -Journal` | Rollback plan (offline) | - | - |
| `Invoke-M365ProvisioningRollback -ExpectedRollbackDigest -Apply -AllowDestructive` | Apply a rollback → rollback journal | Graph | **tenant** |

Both tenant-changing functions support `-WhatIf` and declare `ConfirmImpact = High`. Non-interactive callers pass
`-Confirm:$false` together with the explicit switches above.

## 6. Microsoft Graph permissions

A requirement passes when the session holds **any one** of its permissions. The list is ordered least-privileged
first, and `-Connect` requests the first.

| Requirement | Used for | Accepted permissions |
| --- | --- | --- |
| ReadOrganization | tenant binding | User.Read, Organization.Read.All, Directory.Read.All |
| ReadApplications | application discovery | Application.Read.All, Application.ReadWrite.All, Directory.Read.All |
| ReadDelegatedGrants | consent discovery | Directory.Read.All, DelegatedPermissionGrant.ReadWrite.All, Directory.ReadWrite.All |
| ReadSites / ReadFiles | site, library, folder discovery | Sites.Read.All, … / Files.Read.All, … |
| ReadGroups / ReadUsers | group-site collision, owners, OneDrive | Group.Read.All, … / User.ReadBasic.All, … |
| ReadSelectedGrants | reading application grants on sites, lists and items | Sites.FullControl.All |
| WriteApplications | create or update applications and service principals | Application.ReadWrite.All |
| WriteAppRoleAssignment | application-permission admin consent | AppRoleAssignment.ReadWrite.All |
| WriteDelegatedGrants | delegated admin consent | DelegatedPermissionGrant.ReadWrite.All, Directory.ReadWrite.All |
| WriteGroups / DeleteGroups | group team site; its rollback | Group.Create, … / Group.ReadWrite.All, … |
| CreateSites | communication site or team site without a group (beta) | Sites.Create.All, Sites.FullControl.All |
| ManageLists | libraries and columns | Sites.Manage.All, Sites.FullControl.All |
| WriteFiles | folders | Files.ReadWrite.All, Sites.ReadWrite.All, … |
| WriteSelectedGrants | Selected-scope grants | Sites.FullControl.All |

Selected grant request bodies follow Microsoft Graph v1.0 as documented: `grantedToIdentities` (array) for a site,
`grantedToV2` (one identity set) for a list and for a driveItem (library folder, OneDrive folder). 0.1.0 sent the
site shape to every target; see `CHANGELOG.md`.

**Pre-grant checks (1.2).** The plan adds `Warning` findings, without reading the tenant, when a grant cannot work
or has side effects. A grantee needs a consented Selected application permission at or above the target's level;
a lower-level scope never reaches a higher-level resource:

| Target | Request | Body | Grantee scopes that cover it |
| --- | --- | --- | --- |
| Site | `POST sites/{id}/permissions` | `{ roles, grantedToIdentities: [ { application: { id, displayName } } ] }` | `Sites.Selected` |
| List (library) | `POST sites/{id}/lists/{id}/permissions` | `{ roles, grantedToV2: { application: { id, displayName } } }` | `Sites.Selected`, `Lists.SelectedOperations.Selected` |
| DriveItem (library or OneDrive folder) | `POST drives/{id}/items/{id}/permissions` | `{ roles, grantedToV2: { application: { id } } }` | the two above, `ListItems.SelectedOperations.Selected`, `Files.SelectedOperations.Selected` |

A managed application that declares none of them gets a Warning; for an appId the configuration does not manage,
the Warning says the plan cannot confirm consent (use `Compare-M365ApplicationPermission`). Every planned list or
folder grant also gets a Warning that it breaks inheritance on the target.

Delegated sessions also need a directory role that allows the operation; Graph enforces that, not this table. For
example, granting admin consent needs Privileged Role Administrator or Cloud Application Administrator, depending on
the permission. Reading or writing Selected grants requires `Sites.FullControl.All` on the **operator's** session.
The application that receives the grant still holds only `Sites.Selected` or `Files.SelectedOperations.Selected`.

## 7. Division of responsibility with the LiZ connector

This toolkit prepares the tenant: the application registration, its consent, the sites, libraries, folders and the
Selected grants. It does not authenticate as the connector, read or write content, run acceptance tests, or manage
recording baselines; those stay with the connector. A typical installer sequence:

1.`Validate` → 2.`Permissions` → 3.`Plan` (present it; record its digest and the operator's approval) →
4.`Apply -PlanDigest <digest> -Apply` with only the tier switches the operator approved →
5.connector-side acceptance → 6.on failure, `Rollback` (plan, approve its digest, then apply).

## 8. Authentication, approval and boundaries

**Authentication.** The toolkit never stores, reads or prints credentials or tokens. It uses the Microsoft Graph
session of the calling process (`Connect-MgGraph`), or signs in interactively with `-Connect` (setup script only).
Delegated sign-in by an administrator is the supported mode. App-only sessions work through the same transport, but
no run has used one; the consumer owns the client credential if it uses one. Multi-factor authentication is
completed by the person who signs in; the toolkit never automates it.

**Approval.** Each change is approved by a human, and the approval is bound to an exact digest:

| What changes | Needed on the call | Approved by |
| --- | --- | --- |
| Any write | `-Mode Apply`, `-Apply`, `-PlanDigest <digest of the reviewed plan>` | Operator who reviewed the plan |
| Tenant-wide consent | plus `-AllowAdminConsent` | An administrator allowed to consent |
| Selected grants | plus `-AllowPermissionGrant` | The owner of the resource being granted |
| Graph beta site creation | plus `-AllowBeta` | Operator |
| (0.7.0) Management tag on an existing resource (`AdoptApplication`) | plus `-AllowAdoption` | The resource's owner, as an explicit adoption decision |
| Any delete | `-Mode Rollback`, `-Apply`, `-AllowDestructive`, `-PlanDigest <rollback digest>` | Operator; deletes of lists, columns, folders and grants are permanent |

A consumer must show the plan and record who approved which digest. It must never pass a digest it did not show.

**Read-only guarantees.** `Validate`, `Permissions`, `Discover`, `Plan`, `Drift` and `Export`, every `Get-*`,
`Test-*`, `Compare-*` and `New-M365ProvisioningPlan` function, and `scripts/Invoke-M365ReadOnlyValidation.ps1` send
only GET requests. This is enforced in one place: the transport refuses any other method unless an authorized apply
is running (`MutationNotAuthorized`). `Get-M365ProvisioningRequestAudit` counts what was sent, so a consumer can
prove a run was read-only (`writesSent = 0`). `Export` writes one local file and nothing remotely.

**Mutation boundaries.** An apply changes only what its approved plan lists, in the plan's order, and stops at the
first failure. It never removes undeclared permissions, never lowers a grant, never changes a column's type, never
replaces an existing folder (`conflictBehavior=fail`), never adopts an application by display name, and never deletes
outside a rollback.

**Error handling.** Every failure is classified with one fixed word (`Authorization`, `NotFound`, `Conflict`,
`BadRequest`, `Throttled`, `ServiceUnavailable`, `MutationNotAuthorized`, `GrantVerificationFailed`,
`RevocationNotVerified`, `Unclassified`, …) and mapped to an exit
code (§2). Reads retry 429, 503 and 504; writes retry only 429, because the request was not processed. Retries are
bounded (4 attempts, honoring `Retry-After` up to 120 s). A failed apply writes its journal; the consumer shows it
and offers the rollback plan.

**Secret-free JSON.** Envelopes, plans, journals, discovery output, validation records and request audits contain
no tokens, no credential values or hints, no signed-in account name and no service response text. Credentials
appear only as metadata (type, key ID, display name, expiry). Tests assert this with a token-shaped decoy. Outputs do
name real tenants, users and resources: store them as evidence, not in source control.

## 9. Supported and unsupported operations

Supported: tenant discovery and binding; application create, adopt and additive update; service principal
creation; requested versus granted permissions; admin consent (application and delegated, tenant-wide); Selected
grants on sites, libraries, library folders and OneDrive folders (create, raise, report drift); Microsoft 365
group sites; communication sites and team sites without a group (Graph beta); libraries; columns (text, choice,
dateTime, boolean, number); folders; export; drift; journaled rollback.

Not supported: credential creation or rotation; revoking consent or grants outside a rollback (a grant the toolkit
did not create is reported, never removed); per-user delegated consent; OneDrive provisioning (Graph cannot do it);
site deletion through Graph for beta-created sites (manual rollback step); content types; navigation; SharePoint
group and user permissions; group membership; file content of any kind; Selected grants on individual list items
or files (folders only). A request for one of these is rejected by the configuration schema or reported as a
`Blocked` or `NotImplemented` finding; it is never attempted silently.

## 10. Consuming the toolkit locally (no package feed)

Integration does not need a published module. Build a package from a committed revision:

```powershell
./scripts/Build-M365ProvisioningPackage.ps1 -Distribution Release   # -> artifacts/M365.Provisioning-<version>.zip and .zip.sha256
```

The zip keeps the repository layout and contains `package-manifest.json` (version, contract version, (0.7.0)
`envelopeSchemaVersion`, `license`, `distribution`, `sbom`, source commit, `sourceClean`, and the SHA-256 and size of
every file) and (0.7.0) `sbom.spdx.json` (SPDX 2.3). It is reproducible for the same commit and .NET runtime. Without
`-Distribution Release` the build writes `M365.Provisioning-<version>-internal.zip` (`InternalCandidate`). An
existing archive is never overwritten.

The consumer:

1. pins the version **and** the zip's SHA-256, and checks the hash before extracting;
2. extracts to a private, versioned directory, for example `<consumer>/vendor/M365.Provisioning/<version>/`;
3. checks every file against `package-manifest.json`, and refuses a package with `sourceClean = false`;
4. calls `pwsh -NoProfile -File <dir>/scripts/Invoke-M365Setup.ps1 …`, or imports
   `<dir>/src/M365.Provisioning/M365.Provisioning.psd1`;
5. needs PowerShell 7.4+ and `Microsoft.Graph.Authentication` 2.x (2.41.x tested locally), installed by the consumer.

An upgrade is a new pinned version and hash. Plans and digests do not carry over between tool versions.

### 10a. Migration checklist: contract 1.x to 2.0 (for a future, separately authorized integration checkpoint)

Prepared for consumers such as Akole's LiZ installer, which stays on 0.3.0 (contract 1.2) until the owner authorizes
the checkpoint. Nothing here transfers or activates a package.

| # | Item | What the consumer does | Verified by |
|---|---|---|---|
| 1 | Envelope schema negotiation | Read `schemaVersion` first; validate 1.0 envelopes against the 1.0 schema and 2.0 against 2.0; refuse any other version (§3a). Or call `ConvertFrom-M365SetupEnvelope` | Consumer test with a 1.0, a 2.0 and a `3.0` envelope |
| 2 | Exit code 8 | Treat 8 as not successful; never map an unknown or new exit code to success | Consumer test: exit 8 stops the install step |
| 3 | `AppliedUnverified` | Keep the journal; do not re-apply the same plan; do not roll back on this alone; re-run `Plan` or `Drift` with a session that can read the permissions, and accept only `NoChanges` | Consumer test plus runbook step |
| 4 | `ExternallyManaged` | Expect exports to declare `ExternallyManaged` and plans to propose no change or tag for those resources; differences arrive as `Drift` findings, not actions | Plan of an unchanged export has no actions |
| 5 | Explicit adoption | Pass `-AllowAdoption` only for a reviewed, complete plan whose `AdoptApplication` actions the resource owner approved; record who approved which digest | Apply without the switch returns `AuthorizationRequired` and writes nothing |
| 6 | Ownership records | Show `ownership[]` with the plan; it is part of the digest | Digest changes when ownership changes |
| 7 | Partial plans | Never apply a `Partial` plan; Apply refuses it (`PartialCoverage`) | Apply of a partial plan writes nothing |
| 8 | Package license and provenance | Pin version and SHA-256; check `package-manifest.json` (`sourceClean: true`, `contractVersion` 2.0, `envelopeSchemaVersion` 2.0, `license`); check `sbom.spdx.json` against its manifest hash; keep `LICENSE`, `NOTICE`, `THIRD_PARTY_NOTICES.md` with the vendored copy | Hash and manifest checks before extraction |

## 11. What a grant check proves, and what it does not (1.2)

Three questions are separate, and the toolkit answers only the first:

| Question | Who answers it | Evidence |
| --- | --- | --- |
| **Toolkit grant validation.** Was the requested grant created on the intended target, for the intended application, with the intended role, and was it removed again on rollback? | This toolkit | Journal `verification` (`GrantReadBack`, `RevocationReadBack`), plan findings, request audit |
| **Synchronization validation.** Can the connector, with its own runtime token, enumerate, read, download and track changes (delta) inside the granted folder, and is it refused outside it and for writes? | The consumer (for LiZ: Akole), with the runtime identity | The consumer's runtime probes: before the grant refused, after it allowed, siblings not visible, writes refused |
| **Employee authorization validation.** Does what the connector synchronizes match what each person is allowed to see? | The consumer, against an administrator's view | A comparison of the effective sharing on the source items with the connector's output |

**Caller-dependent visibility.** The permissions collection of a driveItem is not a complete effective-access list.
Different callers can see different entries: in sanitized live evidence an app-only listing omitted a sharing link
that an administrator listing showed. So `permissionSummary` reports only what the calling session could list:
`visibleTotal`, `byKind` (`application`, `user`, `group`, `siteUser`, `siteGroup`, `link`, `other`), `linksByScope`
(`anonymous`, `organization`, `users`, `existingAccess`, `other`), `inherited`, and `visibility: "CallerDependent"`.
It contains no identities, names, IDs, share IDs or URLs, so an administrator run and a runtime-identity run can be
compared and exchanged. A difference between the two is a finding to investigate, not proof of either view. When
the listing is refused, `permissionSummary` is null and `notChecked` says why; it is never reported as "no
permissions".

**Inheritance.** A grant on a list or folder breaks inheritance on that target. Access then reaches the items below
it, and the target counts toward the list's unique-permission limits. The toolkit does not restore inheritance on
rollback; it deletes only the permission it created.
