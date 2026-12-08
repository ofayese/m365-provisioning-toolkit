# Integration contract — M365.Provisioning 0.1.0

For installers and other tools that call this toolkit (for example the LiZ unified installer). It defines what is
stable: the script interface, exit codes, JSON documents and module functions. Anything not listed here is internal
and may change without notice.

Contract version: **1.0**. It covers the configuration schema 1.0, the envelope schema 1.0 and the document kinds
`plan`, `journal`, `rollbackPlan`, `rollbackJournal` and `drift`. A breaking change raises the major version of the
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

| Mode | Contacts Microsoft 365 | Changes the tenant | Required options |
|---|---|---|---|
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
|---|---|---|
| 0 | `Succeeded`, `NoChanges`, `WhatIf` | Continue. |
| 1 | `UnexpectedError` | Stop. Report `message` and `correlationId`. |
| 2 | `InvalidConfiguration` | Fix the configuration or arguments; `data.checks` lists the failures. |
| 3 | `PreconditionFailed` | Not connected, wrong tenant, or the session lacks a permission (`data.checks`). |
| 4 | `ChangesPending`, `DriftDetected` | Show the plan for approval, or report the drift. |
| 5 | `Blocked` | The plan has blocked findings (`data.findings` with `kind = Blocked` and a `resolution`). |
| 6 | `AuthorizationRequired` | A human approval is missing: `-Apply`, a tier switch, or a fresh digest (`message` says which). |
| 7 | `PartiallyApplied`, `Failed` | The journal is written. Show it, and offer the rollback plan. |

## 3. Envelope (schema `src/M365.Provisioning/schemas/m365-provisioning.envelope.v1.schema.json`)

```json
{
  "schemaVersion": "1.0", "tool": "M365.Provisioning", "toolVersion": "0.1.0",
  "mode": "Plan", "status": "ChangesPending", "exitCode": 4,
  "correlationId": "4f0c…", "startedUtc": "…", "completedUtc": "…",
  "message": "Plan digest 9a1e…: 16 action(s), 0 blocked.",
  "data": { "kind": "plan", "...": "..." }
}
```

`data` by mode:

| Mode | `data` |
|---|---|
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

## 4. Documents

**Plan** (`kind: "plan"`). Fields: `schemaVersion`, `toolVersion`, `tenantId`, `configurationDigest`, `digest`,
`status` (`ChangesPending` | `NoChanges` | `Blocked`), `summary { actions, byTier, blocked, drift, warnings }`,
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
|---|---|---|
| `ResourceCreate`, `ResourceModify`, `IdentityCreate`, `IdentityModify` | Create or additively update | `-Apply` only |
| `AdminConsent` | Tenant-wide consent (app role assignments, AllPrincipals delegated grants) | `-AllowAdminConsent` |
| `PermissionGrant` | Selected-scope grants on sites, libraries, folders | `-AllowPermissionGrant` |
| any action with `beta: true` | Microsoft Graph beta endpoint (site creation without a group) | `-AllowBeta` |
| `Destructive` | Only in rollback plans | `-AllowDestructive` |

**Journal** (`kind: "journal"`). Fields: `correlationId`, `tenantId`, `planDigest`, `status`, `reasons[]`,
`checks[]`, `entries[]` and `plan`.
- Each entry has `actionId`, `operation`, `status` (`Succeeded` | `Failed` | `Blocked` | `NotRun` | `WhatIf`),
  `uri`, `resultId`, `rollback` (with IDs already resolved), `classification` and `message`.
- Execution stops at the first failure. Later entries are `NotRun`.
- Messages never contain service response text, tokens or credential material.

**Rollback plan** (`kind: "rollbackPlan"`) is derived from a journal offline: the journal's actions in reverse
order, all with tier `Destructive`. It has its own `digest`. `manual[]` lists steps Graph cannot perform, such as
deleting a site created through `POST /sites`.

**Drift** (`kind: "drift"`) has `driftDetected`, `missing[]` (actions a plan would take), `differing[]` (Drift
findings) and `plan`.

## 5. Module functions

| Function | Purpose | Reads | Writes |
|---|---|---|---|
| `Test-M365ProvisioningConfiguration -Path / -Json` | Schema plus semantic validation → checks | — | — |
| `Import-M365ProvisioningConfiguration -Path / -Json` | Validated configuration with `_meta.digest`; throws `InvalidConfiguration` | — | — |
| `Get-M365ProvisioningRequiredScope -Path [-IncludeWrite] / -Plan [-TestSession]` | Least-privilege permission requirements | — / session | — |
| `Get-M365TenantDiscovery` | Session (no token, no account) and organization | Graph | — |
| `Test-M365TenantBinding -ExpectedTenantId [-VerifiedDomain]` | Binding checks | Graph | — |
| `Get-M365ApplicationState -AppId / -Key / -DisplayName` | Registration, service principal, consent, credential metadata | Graph | — |
| `Get-M365SiteState -Url` | Libraries (list and drive IDs, custom columns) and Selected grants | Graph | — |
| `Get-M365OneDriveFolderState -UserPrincipalName [-FolderPath]` | OneDrive, folder and folder grants | Graph | — |
| `New-M365ProvisioningPlan -Path / -Configuration` | Plan document | Graph | — |
| `Test-M365ProvisioningDrift -Path / -Configuration` | Drift document | Graph | — |
| `Export-M365ProvisioningConfiguration` | Brownfield configuration that adopts what exists; validated before return | Graph | local file |
| `Invoke-M365ProvisioningPlan -ExpectedPlanDigest -Apply [...]` | Apply an approved plan → journal | Graph | **tenant** |
| `Get-M365ProvisioningRollbackPlan -JournalPath / -Journal` | Rollback plan (offline) | — | — |
| `Invoke-M365ProvisioningRollback -ExpectedRollbackDigest -Apply -AllowDestructive` | Apply a rollback → rollback journal | Graph | **tenant** |

Both tenant-changing functions support `-WhatIf` and declare `ConfirmImpact = High`. Non-interactive callers pass
`-Confirm:$false` together with the explicit switches above.

## 6. Microsoft Graph permissions

A requirement passes when the session holds **any one** of its permissions. The list is ordered least-privileged
first, and `-Connect` requests the first.

| Requirement | Used for | Accepted permissions |
|---|---|---|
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

Delegated sessions also need a directory role that allows the operation; Graph enforces that, not this table. For
example, granting admin consent needs Privileged Role Administrator or Cloud Application Administrator, depending on
the permission. Reading or writing Selected grants requires `Sites.FullControl.All` on the **operator's** session.
The application that receives the grant still holds only `Sites.Selected` or `Files.SelectedOperations.Selected`.

## 7. Division of responsibility with the LiZ connector

This toolkit prepares the tenant: the application registration, its consent, the sites, libraries, folders and the
Selected grants. It does not authenticate as the connector, read or write content, run acceptance tests, or manage
recording baselines; those stay with the connector. A typical installer sequence:

1. `Validate` → 2. `Permissions` → 3. `Plan` (present it; record its digest and the operator's approval) →
4. `Apply -PlanDigest <digest> -Apply` with only the tier switches the operator approved →
5. connector-side acceptance → 6. on failure, `Rollback` (plan, approve its digest, then apply).
