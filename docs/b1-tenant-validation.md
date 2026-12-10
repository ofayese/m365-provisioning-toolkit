# Stage report - B1 controlled tenant validation, 0.2.0 to 0.6.0 (first live runs: partial)

For the toolkit owner and the Akole integration owner. This is the one report for this stage, updated in place.
Raw evidence from a tenant run goes under `evidence/` (ignored by Git); the run record format is described in §5.

## 1. State before

- 0.1.0 foundation at `93f1cbd` on `feature/foundation`: TESTED offline (89 tests), never run against a tenant.
- No approved test tenant identified. No requested-versus-granted permission report, no library-folder discovery,
  no proof mechanism that a read-only run sent no writes, no local package for consumers.
- Before 0.3.0: 0.2.0 committed locally at `ef66000`; package `M365.Provisioning-0.2.0.zip`, SHA-256
  `21f22de38318c4866ae5eab9981abeb4637aee10d4c1e95ba23512ba8ebb18c8`. The owner accepted it for isolated integration
  testing only, not for operational mutations. Akole supplied sanitized live evidence of a manual OneDrive folder
  grant (§7.1). The owner chose tenant option B (§4).
- Before 0.4.0: 0.3.0 committed locally at `11b6e0d`; package `M365.Provisioning-0.3.0.zip`, SHA-256
  `18682bb65f849e72f5f67a5dc63205203d6b5244acbe847004f41e738dd2e516`, contract 1.2. The owner accepted it as the
  current local development candidate, superseding 0.2.0 for the Akole handoff. It is not live-validated and not
  production-ready.
- Before 0.5.0: 0.4.0 committed locally at `8972998` (contract 1.3), accepted by the owner as the current independent
  development candidate; Akole's installed package stays 0.3.0 (contract 1.2) for the current OneDrive acceptance
  session. The owner supplied the LiZ resource identifiers and corrected the B1 authentication assumption: a
  `User.Read` sign-in is not proof that discovery permissions are available.
- Before this update (2026-12-09): 0.6.0 committed at `6f8af0d` (contract 1.5) and already on the public remote
  (§9); not packaged. The owner had transferred the 0.4.0 package to Akole, which verified and staged it (§10). Two
  partial live runs of 0.5.0 existed (§5.6), documented as one run with 51 rows.

## 2. Objective and scope

**Authorized:** prepare and, once a tenant is approved and the owner signs in, run read-only discovery and
non-mutating planning in an approved test environment; prepare (not run) an isolated mutation test plan; verify
the OneDrive Selected grant workflow; assess provenance and licensing; propose repository and versioning strategy;
provide a local package for Akole.

**Not authorized and not done:** any sign-in or request to a tenant by the agent; any consent; any apply; the
operational LiZ folder grant; any publication, release, tag or license selection. Akole's operational LiZ
environment was not read or touched. Pushes: authorized on 2026-12-09 for ordinary reviewed commits to the existing
repository **only if** it is private, under the owner's control, and the outgoing history carries no protected
information and no unauthorized third-party source. The repository is public, so no push was made (§9).

## 3. Material state delta (0.2.0, local, uncommitted until owner review)

| # | Change | Why it matters |
| --- | --- | --- |
| 1 | **Defect fixed.** Selected grants on libraries (lists) and folders (driveItems, including OneDrive folders) used the site body `grantedToIdentities`. Microsoft Graph documents `grantedToV2` for both. Each target now gets its documented body | This is the exact path for folder-scoped OneDrive access. A 0.1.0 apply could have failed, or behaved differently from the documentation, on its first real grant |
| 2 | `Compare-M365ApplicationPermission` | Requested versus granted permission discovery (B1 item), with names resolved and per-user grants counted without user IDs |
| 3 | `Get-M365SiteState -FolderPath` | Approved library folder discovery with grants (B1 item) |
| 4 | `Get-M365ProvisioningRequestAudit`, and a bounded audit in the single Graph transport | Turns "discovery is read-only" from a design claim into a per-run measurement (`writesSent`, `writesRefused`) |
| 5 | `scripts/Invoke-M365ReadOnlyValidation.ps1` with schema `validation-scope` 1.0 | One run over an owner-approved scope: binding first, every authorized discovery item, export, plan, evidence files, zero-write proof. Requires an approval record in the scope file |
| 6 | OneDrive 404 is no longer reported as proof of absence | A delegated administrator usually cannot see another user's OneDrive; a 404 then means "not visible", not "not provisioned" |
| 7 | `scripts/Build-M365ProvisioningPackage.ps1` | Reproducible local zip with a SHA-256 manifest, so Akole can integrate without a feed or a push |
| 8 | Contract 1.1, changelog, provenance and licensing assessment, runbook F | §7 of the directive; B2 inputs |

**0.3.0 (this update, local; supersedes 0.2.0 as the integration candidate once committed and packaged):**

| # | Change | Why it matters |
| --- | --- | --- |
| 9 | **Post-grant verification.** After creating or raising a grant, the executor reads the permission back and compares the application and highest role. The result is recorded as `verification` in the journal. A mismatch, or a grant that cannot be found, fails the entry (`GrantVerificationFailed`), and the entry keeps its rollback | An accepted create does not by itself prove the intended grant exists. The live response carried the application in both `grantedToV2` and `grantedTo`, so the read-back accepts either |
| 10 | **Revocation verification.** After a rollback deletes a grant, it must read 404, otherwise `RevocationNotVerified` | Rollback is part of the feature; a delete that leaves access in place is now visible |
| 11 | **Pre-grant checks** (plan Warnings, no tenant read): the grantee declares no Selected permission covering the target level; consent of an unmanaged appId cannot be confirmed; list and folder grants break inheritance | The live pre-grant runtime probe (403 until the grant) shows a grant needs consent *and* assignment. The inheritance effect is now stated before approval |
| 12 | **Target-specific request schemas** documented per target (contract §6). A golden test pins the driveItem body to the live-accepted shape | The toolkit's body is now checked against evidence, not only against documentation |
| 13 | **Caller-dependent visibility.** Folder discovery returns a sanitized `permissionSummary` (counts only), marked `CallerDependent` | The live finding that an app-only listing omitted a sharing link the administrator saw (§7.1) |
| 14 | Contract §11 separates toolkit grant validation from synchronization validation and employee authorization validation | Keeps the toolkit from claiming what only the connector and an access review can prove |
| 15 | Option B scope file `config/b1-scope.json` (local, fails closed) and **one** authentication and validation procedure (runbook F). The validation-scope schema now requires an approval `reference` for `OperationalReadOnly` | Ready for the owner's sign-in |

**0.4.0 (local; 0.3.0 stays the Akole handoff package):**

| # | Change | Why it matters |
| --- | --- | --- |
| 16 | The validation record gains per-item `dispositions` (PASS, FAIL, BLOCKED, NOT CHECKED, UNSUPPORTED, INCONCLUSIVE) with reasons and `complete` (contract 1.3) | The run's outcome is decided by the toolkit, not by reading raw steps. A refused or missing inventory can no longer be read as an empty one |
| 17 | Option B scope file completed with every verified value; the categories still without identifiers are `BLOCKED` in the run rather than skipped | A partial run is possible now, and its gaps are explicit |
| 18 | One copy-ready local procedure `config/b1-run.ps1` (ignored): local checks, scope validation, one tenant-bound process-scoped sign-in requesting only `User.Read`, consent read from the token, the batch, sign-out in every case, zero-write verification, evidence manifest with SHA-256, sanitized summary | Implements runbook F as one batch; asks for no consent by construction |
| 19 | Recovery tests after a partial apply; harness and analyzer cleanup (94 → 76 accepted findings, all `PSAvoidGlobalVars`) | Partial-failure recovery is TESTED: stale approval refused, re-plan only what is left, complete it |

**0.5.0 (local; contract 1.4, additive):**

| # | Change | Why it matters |
| --- | --- | --- |
| 20 | `-GrantedScope`: the runner takes the scopes actually in the access token and does not attempt any step the token cannot support (`Blocked`, `ScopeNotInToken`, no request sent). `Files.Read` counts only for the signed-in user's own OneDrive | A sign-in is never taken as proof of permission, and no OneDrive or site is read with `User.Read` alone |
| 21 | `expectedIdentities` in the scope: application object IDs, site ID, approved library drive ID, OneDrive drive ID and folder item ID are compared with what is read (`ResourceIdentity` PASS / FAIL / INCONCLUSIVE / NOT CHECKED); a matched drive names its library | Proves the run reached the approved resources, and resolves the library display name from the approved drive identity without guessing it |
| 22 | `pending[]` in the scope, `LibraryFolder: BLOCKED` for a site without folder paths, and `validationComplete` | One missing identifier is BLOCKED on its own and stops nothing else; a partial run can no longer be presented as complete |
| 23 | `config/b1-run.ps1` reads the token's `scp` claim (one recorded preflight GET), stops on an unexpected account, shows configured / consented / in-token / required separately, passes the token scopes to the runner, and records them in the evidence | Implements the corrected authentication procedure (§5.1) |

**0.6.0 (contract 1.5, additive; committed at `6f8af0d`, then audited before packaging):**

| # | Change | Why it matters |
| --- | --- | --- |
| 24 | One endpoint-level read map (`Get-M365ReadCapability`) for preflight, runner and record; permission classification by operation segment | Preflight and execution can no longer disagree; undocumented permissions are no longer accepted |
| 25 | Partial export and `Partial` plan; apply refuses it (`PartialCoverage`); drive-derived site identity; `coverage` record; OneDrive drive read once | The live run's BLOCKED export and plan become a declared partial result instead of nothing |
| 26 | **Audit fix.** Both entry scripts run under `Set-StrictMode -Version Latest`. The runner normalizes the scope once (every optional property gets an explicit default), enumerates empty lists safely, reads a partial export by key, and always writes its record | Under a StrictMode caller, 16 of 78 script scenarios exited 1 (`UnexpectedError`) and a partial export was recorded as FAIL. This is the same failure class as the LiZ helper's StrictMode `Count` exception |
| 27 | **Audit addition.** `verificationSummary` and a `VerificationInconclusive` reason in apply and rollback journals | An accepted but unconfirmed grant was visible only inside its entry; exit 0 alone could be read as verified, the same class as the LiZ helper's false `APPLIED` verdict |
| 28 | The record's `capability[]` applies the own-OneDrive rule used by preflight and the steps | Keeps "preflight agrees with the run" true when the token holds `Files.Read` only |

## 4. Tenant and administrative identity - DECIDED: Option B (owner, 2026-12-08)

**Owner decision (recorded, active):** restricted read-only validation against the identified operational tenant
and explicitly approved resources. No new consent and no tenant mutation is authorized. This is not a disposable
test environment; nothing in §6 may run there.

| Option | Tenant | Fit | Status |
| --- | --- | --- | --- |
| A | A dedicated test tenant | Read-only B1 and all of §6 (mutations) | Not chosen for B1. Still the only allowed home for §6; no tenant identified (`NOT_ESTABLISHED`) |
| **B** | The operational tenant, **read-only**, limited to the approved resources in `config/b1-scope.json` | B1 discovery only; never §6 | **Chosen** |

**Scope file status (0.5.0, identifiers complete).** `config/b1-scope.json` (ignored by Git) validates against the
schema. Values are kept out of this report. From the owner's directives and Akole's authoritative identifiers it holds:
three application registrations with their registration object IDs, one of which serves two responsibilities (LiZ API
and LiZ SharePoint Sync share one registration under Option 3; there is no fourth registration, and the identity row
names both responsibilities); the LiZ site URL with its composite site ID; the approved library by its canonical drive
ID only, with the exact eight-folder allowlist 01-08 relative to the library root (Archives excluded); the
administrative account's OneDrive with its drive ID, the LiZ Enterprise Knowledge folder with its item ID and four
subfolders by path. The library display name is not in the file: the run reads it with one GET on the drive ID.
Offline checks (TESTED, decoding only): the OneDrive drive ID decodes to exactly the supplied personal-site, web and
list IDs; the canonical SharePoint drive ID decodes to the supplied site and web IDs, and its list GUID is confirmed
only by the live run; the truncated SharePoint variant (40 bytes instead of 48) is rejected. Excluded: Archives, the
negative-control sibling (not a knowledge source) and the synthetic gate folder (acceptance-test resource only).
`pending[]` is empty.

Still missing: only the exact historical approval time, which was not recorded; `approvedUtc` carries the directive
date and the reference says so.

The signing-in account needs, at least, **Global Reader** for the Entra reads, and
access to the approved site to see its libraries; application grants on sites stay `NOT CHECKED` (§5.1).

## 5. Read-only validation plan

### 5.1 Permissions (delegated, read-only)

| Scope | Used for | Admin consent required (Microsoft Learn) | Requested by default |
| --- | --- | --- | --- |
| `User.Read` | Sign-in; organization record for binding | No | **Only this one** |
| `Application.Read.All` | Applications, service principals, app role assignments | Yes (directory read) | No: used only if already in the token |
| `Directory.Read.All` (or `DelegatedPermissionGrant.Read.All`) | Delegated grants (`oauth2PermissionGrants`); permission names | Yes | No: used only if already in the token |
| `Sites.Read.All` | Sites, libraries, columns, drives | No | No: used only if already in the token |
| `Files.Read.All` (`Files.Read`: own OneDrive only) | Library folders, OneDrive, driveItem permissions | No | No: used only if already in the token |
| `Sites.FullControl.All` | Reading application grants on **sites and lists** | Yes, and a high privilege | **No.** Without it, those grants are reported `NOT CHECKED`, never "none" |

**Consent requirements.** `Connect-MgGraph` signs in through the *Microsoft Graph Command Line Tools* client. If
that client does not already hold a scope in the tenant, sign-in shows a consent prompt. Accepting it creates a
grant (with "on behalf of your organization", tenant-wide admin consent), and that is a tenant change. **New
consent is not authorized: cancel any prompt** and report which scope it asked for. Check first (step 0).

**Authentication determination (0.5.0; REVIEWED against Microsoft Learn, not yet TESTED in this tenant).** Four things
are kept apart: permissions configured on a client (Microsoft Graph Command Line Tools has none fixed; it requests
per sign-in), permissions previously consented (consent records, not read: `NOT CHECKED`), permissions **in the
current access token** (its `scp` claim), and permissions each step requires (contract §4). The scopes a token
carries depend on the token request, the consent already granted and Conditional Access; no rule is assumed that a
token holds every previously granted permission, and a request naming an unconsented scope shows a consent page.
Therefore the **acquired** scopes alone decide what runs: the run requests `User.Read` only (no-new-consent policy),
reads the token's `scp` claim, and the runner does not attempt any step the token cannot support (`BLOCKED`, no
request sent). A scope that was granted but is absent from the token stays `BLOCKED` and is reported as a finding;
it is not requested. A successful sign-in is never treated as successful resource validation.

### 5.2 Procedure and scope file

The one authentication and validation procedure is `docs/runbooks.md` section F (F0 local checks, F1 consent check
in the browser, F2 completing the scope, F3 owner sign-in with MFA, F4 run, F5 checks, F6 sign-out, F7 hand-back).
It is not repeated here.

`config/b1-scope.json` is prepared for Option B and Git ignores it. It is now complete except for the values listed in
§4, and validates. An earlier placeholder version was TESTED to fail closed (exit 2, 0 requests, no files). The
copy-ready batch is `config/b1-run.ps1` (also ignored; it names the tenant). It was rehearsed against the fake Graph
with a synthetic tenant: exit 0, 3 GET requests, 0 writes, dispositions PASS 5, BLOCKED 3 (applications, site, plan:
no identifiers), UNSUPPORTED 2. 0.5.0 rehearsal with the completed scope's structure (synthetic tenant and domain) and a
token holding only `User.Read`: exit 7, 2 GET requests (both the organization record), 0 writes; PASS 4 (binding 3,
no mutation), BLOCKED 17 (every application, site, OneDrive and folder step, export, plan, both pending items, site
folders), NOT CHECKED 7 (identities not read), UNSUPPORTED 2; `validationComplete` false. It requires a clean, committed working tree. The `config/` directory was created inside the project, at the location the project's `.gitignore` and
runbooks already designate; no new workspace root was created.

### 5.3 What can create or modify anything

| Operation | Effect on the tenant |
| --- | --- |
| `Invoke-M365ReadOnlyValidation.ps1`, `-Mode Discover`, `Export`, `Plan` | None. GET only; the transport refuses other methods, and the run proves it (`requestAudit.writesSent = 0`, `writesRefused = 0`) |
| `Connect-MgGraph` accepting a consent prompt | **Creates a delegated permission grant.** Not authorized: cancel |
| First-ever sign-in with Microsoft Graph Command Line Tools | May register that Microsoft client's service principal in the tenant (DISCOVERED, not verified). Step 0 checks it |
| Any sign-in | Sign-in and audit log entries (not resource changes) |
| `Export` | Writes one local file (`export.json`); nothing remote |

The plan in `plan.json` lists what an apply *would* do. For an adopted application the expected action is one
`UpdateApplication` that adds the management tag. Nothing in B1 applies it.

### 5.4 Coverage of the authorized B1 items

| B1 item | Step in the run | Output |
| --- | --- | --- |
| Tenant discovery | binding + session | `tenantBinding`, `session` |
| Existing application discovery | `ApplicationState` | registration, redirect URIs, credential metadata |
| Service principal discovery | `ApplicationState` | `servicePrincipal`, app role assignments, delegated grants |
| Requested versus granted permissions | `PermissionComparison` | rows with `Granted`, `RequestedNotGranted`, `GrantedNotRequested` |
| SharePoint site discovery | `SiteState` | site, libraries, columns, site and library grants |
| Approved library and folder discovery | `SiteState -FolderPath` | `folders[]` with item IDs and grants |
| OneDrive verification and approved folders | `OneDriveState` | `provisioned`, `note`, folder, folder grants |
| Configuration export | `ConfigurationExport` | `export.json` |
| Non-mutating change planning | `ChangePlan` | `plan.json`, its digest and actions |
| No remote mutation | request audit | `requestAudit`, `requests.json` |

### 5.5 Results

*Historical (before 2026-12-09; superseded by §5.6, two partial runs, and §13, the 0.6.0 follow-up).* **NOT RUN.** Every identifier is in place; the run waits only for the owner's sign-in. `config/b1-run.ps1` now covers tenant binding, the
actual account, the token's actual permissions, three LiZ applications (state, requested versus granted, object ID
identity, with the shared API and SharePoint Sync registration labelled), the LiZ site (libraries, columns, site ID,
approved drive identity, the library display name from GET on the drive ID, the eight allowlisted folders), the
OneDrive and the LiZ Enterprise Knowledge folder with four subfolders (drive and item identity, caller-dependent
permission summaries), export and plan, and the zero-write proof. What actually runs depends on the scopes in the
token: anything it cannot support is `BLOCKED` with no request sent. A run with any `BLOCKED`, `FAIL` or `INCONCLUSIVE` item reports
`validationComplete: false` and is a partial B1 run, not a complete validation. Exit codes (v0.5.0): 0 means every
step ran without error; 7 (`PartiallyCompleted`) now also covers steps that were not attempted (`BLOCKED`, including
`ScopeNotInToken`), so a run that sent no request for a blocked step still exits 7. Exit 0 alone is not completeness:
read `validationComplete`, which is true only with exit 0 and no `FAIL`, `BLOCKED` or `INCONCLUSIVE` row. Before
§5.6, every toolkit result in this report was TESTED offline only.

### 5.6 First live runs (2026-12-09): two partial, read-only runs of 0.5.0. Sanitized

**Two runs, recorded separately (corrected 2026-12-09).** Earlier versions of this section described one run. The
evidence holds two separate runs of the same procedure and scope. Neither is merged into the other:

| Run (evidence folder) | Source | Started → completed (UTC) | Exit | Requests | Disposition rows | Manifest checksums |
| --- | --- | --- | --- | --- | --- | --- |
| `b1-20261209-142624` | `4fcff26`, 0.5.0, Graph auth 2.41.2 | 14:27:41 → 14:27:58 | 7 `PartiallyCompleted` | 63 GET, 0 writes sent or refused, not truncated | 49 | `requests.json`, `validation.json` match |
| `b1-20261209-143527` | `4fcff26`, 0.5.0, Graph auth 2.41.2 | 14:36:19 → 14:36:35 | 7 `PartiallyCompleted` | 63 GET, 0 writes sent or refused, not truncated | 49 | `requests.json`, `validation.json` match |

Both runs have the same disposition rows in the same order and the same counts. Each `sanitized-summary.json` repeats
its own run's counts; neither manifest covers its summary (fixed in the procedure). The tables below hold for each
run on its own.

**Disposition.** Accepted by the owner as the first successful **partial** live B1 validation. It is not a complete
B1 validation, and the toolkit is not live mutation-tested. Raw evidence stays on the owner's machine under
`evidence/` (ignored by Git), and none of it is reproduced here: no tenant, application, site, drive, item or user
identifiers, URLs, sharing links or credentials.

| Evidence check | Result | State |
| --- | --- | --- |
| Run provenance | Commit `4fcff26`, toolkit 0.5.0, Microsoft.Graph.Authentication 2.41.2, exit 7 `PartiallyCompleted`, `validationComplete: false` | REVIEWED |
| Checksums | `requests.json` and `validation.json` match their SHA-256 in `evidence-manifest.json`. `sanitized-summary.json` was not in the manifest because it was written after it; fixed in the procedure (§11) | VERIFIED (by recomputation) |
| Request audit against the outcomes | 63 GET, 0 other methods, 0 writes sent, 0 refused, not truncated. `requests.json` has 63 entries and the audit total is 63. Breakdown: organization 2, applications 6, service principals 11, app role assignments 6, delegated grants 6, drive by ID 1, OneDrive drive 5, folder items 13, folder permissions 13. Each count matches the steps that ran (3 application and 3 comparison steps; 1 library drive with 8 folders; 5 OneDrive folders) | VERIFIED |
| Outside the toolkit | 1 preflight GET (`v1.0/me`, to read the token's scope names) and the interactive sign-in and sign-out | REVIEWED |
| Resource boundary | Every request path names an approved application, the approved library drive, the approved OneDrive owner, or an allowlisted folder path. No site, list, `children` or other user's path was requested | VERIFIED |
| Duplicate requests | The OneDrive drive was read 5 times (once per folder) where 1 is needed: fixed in 0.6.0. Application, service principal, role and grant reads repeat across `ApplicationState` and `PermissionComparison` (each step stands alone): about 12 redundant GETs for 3 applications. Kept, and recorded as a known cost | REVIEWED |

**Dispositions (49 rows per run; corrected from 51).** PASS 42, FAIL 0, BLOCKED 3, NOT CHECKED 2, UNSUPPORTED 2,
INCONCLUSIVE 0. The total stated earlier was wrong: no row was omitted. `validation.json` and `sanitized-summary.json`
each hold 49 rows in both runs, and their counts match. Rows by item: TenantBinding 3, ApplicationState 3,
PermissionComparison 3, SiteState 1, LibraryDrive 1, LibraryFolder 8, PermissionListing 13, OneDriveFolder 5,
ConfigurationExport 1, ChangePlan 1, ResourceIdentity 7, SynchronizationValidation 1, EmployeeAuthorizationValidation
1, NoRemoteMutation 1.

| Capability | Live result | State |
| --- | --- | --- |
| Tenant binding (tenant identity, session tenant, verified domain) | 3 PASS | VERIFIED (live) |
| Application discovery | 3 PASS (shared registration shown with both responsibilities) | VERIFIED (live) |
| Requested versus granted permissions | 3 PASS | VERIFIED (live) |
| Application registration object IDs | 3 PASS (match the approved values) | VERIFIED (live) |
| Approved library read by its canonical drive ID | PASS; display name "Documents" (now recorded as `expectedName` in the local scope; the drive ID stays the identity) | VERIFIED (live) |
| Library folders 01-08 and their permission listings | 8 + 8 PASS (caller-dependent, `complete: false`) | VERIFIED (live) |
| OneDrive folder and 4 subfolders, with permission listings | 5 + 5 PASS (caller-dependent) | VERIFIED (live) |
| OneDrive drive ID and folder item ID | 2 PASS | VERIFIED (live) |
| Read-only enforcement (`NoRemoteMutation`) | PASS: 0 writes | VERIFIED (live) |
| Site state (site, libraries, columns) | BLOCKED: the token had no `Sites.Read.All` or `Sites.ReadWrite.All`; no request sent | BLOCKED |
| Configuration export, change plan | BLOCKED (0.5.0 required the site permission for the whole export) | BLOCKED |
| Site ID and approved drive IDs against the site | NOT CHECKED (needed `SiteState`) | NOT CHECKED |
| Synchronization, employee authorization | UNSUPPORTED (consumer responsibilities, contract §11) | UNSUPPORTED |

**Permission listings are caller-visible only.** The 13 listings are what the administrative session could see. They
are not employee access-control lists or effective access. Synchronization and employee authorization belong to the
consumer.

**Preflight inconsistency: root cause (0.5.0).** Three permission mappings existed: a hand-typed table in the local
procedure, separate requirement groups in the runner, and planning's `$script:M365TkScopeCatalog`. The procedure's
table left out `Files.ReadWrite.All`, so preflight reported the library and OneDrive operations as unsupported, while
the runner (correctly) accepted the `Files.ReadWrite.All` the token carried and read them. The runner also accepted
four permissions that Microsoft Learn does not document for those requests: `DelegatedPermissionGrant.Read.All` and
`Directory.AccessAsUser.All` for application reads, and `Sites.Manage.All` and `Sites.FullControl.All` for site and
drive reads.

**Corrected mapping (0.6.0).** `Get-M365ReadCapability` is the one endpoint-level map (Microsoft Learn permission
tables, delegated work or school). Preflight, runner gating and the record's `capability[]` all use it. A regression
test runs the live-shaped token through both and requires the same decision for every gated step.

| Operation | Endpoints: accepted delegated permissions |
| --- | --- |
| Tenant binding | organization: `User.Read`, `Organization.Read.All`, `Directory.Read.All`, `Organization.ReadWrite.All`, `Directory.ReadWrite.All` |
| Applications, comparison | applications, servicePrincipals, appRoleAssignments: `Application.Read.All`, `Application.ReadWrite.All`, `Directory.Read.All`, `Directory.ReadWrite.All`. oauth2PermissionGrants: `Directory.Read.All`, `DelegatedPermissionGrant.ReadWrite.All`, `Directory.ReadWrite.All` |
| Site state | site get and list lists: `Sites.Read.All`, `Sites.ReadWrite.All`. Columns: those two plus `Sites.Manage.All`, `Sites.FullControl.All`. Library drive: as drive get |
| Library drive, OneDrive | drive get, driveItem get, driveItem permissions: `Files.Read.All`, `Files.ReadWrite.All`, `Sites.Read.All`, `Sites.ReadWrite.All`. `Files.Read` and `Files.ReadWrite` count only for the signed-in user's own OneDrive |

With the live token's scope names, 0.6.0 evaluates: tenant binding, applications, comparison, library drive,
OneDrive and application export supported; site state and site export not supported. This matches what the live run
executed.

**Administrative token.** These four are kept distinct:

- *Requested:* `User.Read` only.
- *Consented:* not read (NOT CHECKED).
- *Acquired:* the token carried 23 scope names, including previously consented write-capable ones.
- *Executed:* 63 GET plus 1 preflight GET, and no write.

The token itself was not read-only. Classified by the documented operation segment (0.6.0), its write-capable
permissions are: `AgentIdentityBlueprint.AddRemoveCreds.All`, `AgentIdentityBlueprint.Create`,
`AgentIdentityBlueprint.UpdateAuthProperties.All`, `AgentIdentityBlueprintPrincipal.Create`,
`Application.ReadWrite.All`, `Files.ReadWrite.All` and `Group.ReadWrite.All`. Its OpenID Connect scopes are `openid`,
`profile` and `email`; the rest are read-only.

The 0.5.0 substring rule produced both false positives (the `DeviceManagement*.Read.All` permissions) and misses
(`AddRemoveCreds`, `UpdateAuthProperties`). Read-only behaviour comes from the toolkit's write gate and is evidenced
by the request audit, not by the token. No consent was revoked or requested.

*Optional future architecture, not proposed for now:* a dedicated validation app registration with only
`User.Read`, `Application.Read.All`, `Directory.Read.All`, `Files.Read.All` and `Sites.Read.All`. Its tokens would
carry no write-capable permission, removing the need to rely on the write gate. It needs its own registration and
admin consent: a separate owner decision.

**Remaining blocked site operation.** Site metadata, the list of libraries and the column definitions are documented
only for `Sites.Read.All` or `Sites.ReadWrite.All` (columns also for `Sites.Manage.All` and `Sites.FullControl.All`,
which are broader still). No permission in the live token is documented for them, so `SiteState` and the site part of
the export stay BLOCKED.

0.6.0 adds a supported alternative for *identity only*: the drive read by ID returns `sharepointIds`, from which the
site ID and site URL are derived and compared with the approved values, labelled `(drive-derived)`. This proves which
site the approved library belongs to. It does not establish the site's configuration, its libraries or its columns,
and the record lists those under `coverage.siteConfigurationNotDiscovered`.

**Owner decision (2026-12-09, active):** `Sites.Read.All` is not requested or granted, and `Sites.FullControl.All`
is not requested. Full site configuration discovery stays a documented limitation. Drive-derived site identity is
reported separately and is never presented as site metadata, library inventory or column discovery.

| Option for site configuration | Permission | Operations it unlocks | Scope and security | New consent |
| --- | --- | --- | --- | --- |
| Keep as a documented limitation (recommended until a site-configuration need is concrete) | none | none | none | no |
| Add `Sites.Read.All` to the sign-in | `Sites.Read.All` (delegated) | site get, list lists, columns: `SiteState`, site export | Read of every site the signed-in user can access; no write | Yes, if not already consented: an admin consent decision. Not requested |
| `Sites.Selected` (delegated) on the one site | `Sites.Selected` plus a per-site grant | the same, for that site only | Narrowest, but needs a grant written to the site: a tenant change | Yes, and a mutation. Not proposed |

`Sites.FullControl.All` is not requested in any option.

### 5.7 Follow-up run (2026-12-10): 0.6.0, read-only, partial as designed. Sanitized

Run by the owner with `config/b1-run.ps1`, same sign-in, no new consent. Analyzed from the files in the ignored
evidence directory; no identifier, URL or folder name is reproduced here.

| Run | Source, tool, Graph module | Exit | Requests | Rows | Manifest |
| --- | --- | --- | --- | --- | --- |
| `b1-20261210-152654` | `61eab88`, 0.6.0, Graph auth 2.41.2 | 7 `PartiallyCompleted`, `validationComplete: false` | 89 GET, 0 writes sent or refused, not truncated; 1 preflight GET outside the toolkit | 53: PASS 48, FAIL 0, BLOCKED 3, NOT CHECKED 0, UNSUPPORTED 2, INCONCLUSIVE 0 | all 5 files, including `sanitized-summary.json`, match their SHA-256 |

| # | Result | State |
| --- | --- | --- |
| A1 | `preflightMatchesRun: true` | VERIFIED |
| A2 | 1 OneDrive drive GET (was 5) | VERIFIED |
| A3 | 3 ApplicationState and 3 PermissionComparison PASS; 8 identity comparisons PASS | VERIFIED |
| A4 | LibraryDrive PASS and 8 LibraryFolder PASS | VERIFIED |
| A5 | 5 OneDriveFolder PASS | VERIFIED |
| A6 | 2 identity rows PASS, labelled drive-derived (were NOT CHECKED) | VERIFIED |
| A7 | SiteState BLOCKED; 0 `sites/` requests; `coverage.siteConfigurationNotDiscovered` has 1 entry | VERIFIED |
| A8 | ConfigurationExport PASS (`complete: false`) plus BLOCKED (`sites`); ChangePlan PASS (`complete: false`) plus BLOCKED (`sites`); export has 3 applications and no sites | VERIFIED |
| A9 | `plan.json` status `Partial`, coverage excludes `sites`; no apply ran (0 writes) | VERIFIED (refusal itself TESTED offline) |
| A10 | `validationComplete: false`, exit 7 | VERIFIED |
| A11 | Manifest lists `sanitized-summary.json`; hash matches on recomputation | VERIFIED |
| A12 | 0 writes; request paths fall in the approved categories (organization, the 3 applications and their service principals, role assignments and grants, the approved library drive, the owner's OneDrive, allowlisted folder paths) | VERIFIED (counts); REVIEWED (path categories) |
| A13 | The owner supplied the run's console output, which ends "== Signed out." (directive "B1 closure, v0.7.0 consolidation and Apache-2.0 licensing", 2026-12-10). Console output, not one of the evidence files | PASS (owner-supplied console evidence) |

**Checks: 13/13 PASS** (A1-A12 verified from the evidence files, A13 from the owner-supplied console output).
Validation result, kept distinct from the checks: 48 PASS, 0 FAIL, 3 BLOCKED, 0 NOT CHECKED, 2 UNSUPPORTED,
0 INCONCLUSIVE (53 rows), 89 GET requests, 0 mutations. The 3 tag proposals in the partial plan (the three LiZ
applications) are not applied: those applications stay externally managed, and 0.7.0 would record them as
`ExternallyManaged` and propose no tag (integration contract §4b).

**Export and plan checked offline (2026-12-10, from the evidence files only).** `export.json` is valid against the
configuration schema 1.0. Its `configurationDigest`, recomputed by importing `export.json`, equals the plan's. The plan
digest, recomputed from `plan.json`, matches, and it no longer matches when `coverage.excluded` is emptied: coverage is
inside the digest. The export holds 3 applications and no `sites` key at all (not an empty list), and `coverage`
names `sites` as not discovered, with the missing permission: unknown is not written as absent. Apply refuses a
`Partial` plan (TESTED offline); it was not run against the tenant.

**Package versus live source.** The 0.6.0 package was built from `a73e9fb`; the run used `61eab88`. Between them only
`docs/b1-tenant-validation.md` changed (`git diff a73e9fb 61eab88`: 1 file; no change under `src`, `scripts`,
`config`, `examples` or `tests`). The run's runtime code is therefore byte-identical to the package's
(**functionally equivalent**), but the run did not load the extracted zip: the package archive itself was not what
ran live.

**Duplicate reads (measured, not changed).** 54 of the 89 GETs repeat an identical path; 35 paths are distinct; no
request was a retry (`attempt` 1 everywhere). Repeats: service principals 20, applications 11, delegated grants 11,
app role assignments 9, organization 3. Each of the four application steps (state, comparison, export, plan) reads
its own copy, and resource service principals are resolved once per application. This is a cost, not a correctness
defect. Sharing reads across steps would change what each step independently proves, and could only be validated by
another live run, which is not scheduled; it is recorded as an opportunity (`OUT_OF_SCOPE_OPPORTUNITY`), not done.

**Request delta, 63 to 89 (+26), fully explained.** Organization +2, applications +6, service principals +10, app role
assignments +6, delegated grants +6 (the export and plan reads for the 3 applications), OneDrive drive −4 (A2).
Library drive, folder items and folder permissions are unchanged (1, 13, 13).

**The partial plan's 3 actions.** Each is `UpdateApplication` (`IdentityModify`) adding the toolkit's management tag
to an adopted application; requested access, consent and audience show no change (6 `NoChange` findings, 0 drift).
This is the documented adoption behavior (§5.3), not a defect, and the `Partial` status means it can never be applied.
The three applications belong to Akole's LiZ integration; tagging them would need its own decision.

**Disposition: `B1_FOLLOWUP_PARTIAL_READ_ONLY_VERIFIED`** (owner directive, 2026-12-10; supersedes the interim label
`B1_FOLLOWUP_ACCEPTED_PARTIAL`). 0.6.0 is live-validated for read-only discovery within the approved
scope, with site configuration a documented limitation (no `Sites.Read.All`). Not complete B1, not mutation testing.
**B1 is closed** (owner directive, 2026-12-10): no identical B1 run is scheduled and no broader permission (such as
`Sites.Read.All`) is requested.

## 6. Live mutation test proposal (non-operational tenant; prepared, not approved, not run)

This is the one consolidated proposal. Executing any part of it needs a separate owner approval that names the
tenant, the operator and the candidate commit and package digest; a changed candidate invalidates the approval.

**Environment.** A non-operational tenant only (option A). The Option B tenant and every existing LiZ application,
site, library, permission and credential are excluded from every step. No such tenant is identified yet
(`NOT_ESTABLISHED`). Required there: an operator with Cloud Application Administrator, Privileged Role Administrator
for T5 only, and SharePoint Administrator; one test user with a provisioned OneDrive; the B1 read-only run passing
first.

**Matrix (reconciled 2026-12-09).** The documented matrix has 16 rows. T1-T15 change tenant state: T1-T14 are the
provisioning, grant, idempotence, revocation and rollback cases, and T15 is partial-failure recovery. T16 sends no
write: it compares one folder's caller-visible `permissionSummary` between the operator and the consumer's runtime
probe, and it needs T11's grant to exist. Earlier text that said "T1-T14" predates T15 and T16; the matrix below is
the one to approve. It may never run in the Option B (operational) tenant.

**Prerequisites before any approval request (all `NOT_ESTABLISHED`):**

| # | Prerequisite | Evidence required |
| --- | --- | --- |
| P1 | A non-operational tenant, named by the owner, holding no LiZ or production data | Tenant ID, verified domain, owner statement that it is disposable |
| P2 | An operator account there with Cloud Application Administrator and SharePoint Administrator, plus Privileged Role Administrator for T5 only | Role assignments read back before T1 |
| P3 | One test user with a provisioned OneDrive (T11 OneDrive folder grant, T16) | OneDrive drive read by the operator |
| P4 | A B1 read-only run in that tenant with exit 0 or a reviewed partial result | Its evidence folder and manifest |
| P5 | A configuration per step using only `zz-m365prov-test-<yyyymmdd>-` names, kept with its digest | Configuration files and plan digests |
| P6 | An approval record naming tenant, operator, candidate commit and package SHA-256 | Owner approval; a changed candidate invalidates it |
| P7 | Evidence folder per step and a stop rule | §6 stop conditions; rollback journals |

**Isolation and identity.** Every resource name starts with `zz-m365prov-test-<yyyymmdd>-`, so every test resource
is identifiable and nothing else can match. The configuration file and every plan digest are kept as evidence.

**Loop per step.** Plan → review → digest approval → apply with the narrowest switches → `Drift` (exit 0) → rerun
`Plan` (`NoChanges`). The final steps roll everything back from the journals and check revocation.

| # | Case | Configuration change | Expected plan actions (tier) | Switches |
| --- | --- | --- | --- | --- |
| T1 | New disposable application | `applications[]` with `CreateIfMissing`, no permissions | `CreateApplication`, `CreateServicePrincipal` (IdentityCreate) | `-Apply` |
| T2 | Existing application adoption | An application created by hand in the portal (`…-adopt`), exported with `Export` | `UpdateApplication` (tag only) | `-Apply` |
| T3 | Approved application modification | Add a redirect URI to T1 | `UpdateApplication` (IdentityModify) | `-Apply` |
| T4 | Requested API permissions | T1 requests `Sites.Selected`, `Files.SelectedOperations.Selected` (application), `User.Read` (delegated) | `UpdateApplication` | `-Apply` |
| T5 | Administrator consent | `adminConsent: { application: true, delegated: true }` | `GrantApplicationPermission` ×2, delegated AllPrincipals grant (AdminConsent) | `-AllowAdminConsent` |
| T6 | New SharePoint test site | `sites[]` `CreateIfMissing`, `GroupTeamSite` `…-site` | group and site creation (ResourceCreate) | `-Apply` |
| T7 | Existing test site modification | A second site created by hand (`…-existing`), adopted; add a library | `CreateLibrary` | `-Apply` |
| T8 | Library creation and modification | Library with description, then add a column in a second plan | `CreateLibrary`, then `CreateColumn` | `-Apply` |
| T9 | Nested folders | `Inbound/Unprocessed/2026` | three `CreateFolder` actions in depth order, `conflictBehavior=fail` | `-Apply` |
| T10 | Metadata and columns | text, choice, dateTime, boolean, number columns | `CreateColumn` ×5; a later type change is reported as Drift and never applied | `-Apply` |
| T11 | Selected-resource grants | site `read`; library `write`; library folder `read`; OneDrive folder `read`, all for T1 | `CreateApplicationGrant` ×4 (PermissionGrant) with journal `verification = Verified` for each; checks the body shapes and the read-back against a real tenant; plan shows the inheritance Warnings | `-AllowPermissionGrant` |
| T12 | Idempotent reruns | rerun every plan after its apply | `NoChanges`, and apply with that digest sends no write | - |
| T13 | Permission revocation | rollback of T11, then T5 | `DELETE` permissions with journal `RevocationReadBack = Verified`; `DELETE` app role assignments and grants (Destructive) | rollback `-AllowDestructive` |
| T14 | Journaled rollback of everything | rollback T10 → T1 in reverse order | deletes per journal; `manual[]` steps; folders that have gained content are `Blocked` | `-AllowDestructive` |
| T15 | Partial-failure recovery | Remove the operator's site access before an apply that grants then creates a library | `PartiallyApplied`; the old digest is refused as `StalePlan`; a fresh plan holds only the remaining actions; after access is restored, its apply completes | `-AllowPermissionGrant` |
| T16 | Caller-dependent visibility | Read one folder's `permissionSummary` as the operator and through the runtime identity's probe | Counts compared and recorded; a difference is a finding, not a failure (contract §11) | - |

Extra negative cases in the same tenant: stale digest (change the configuration after planning → exit 6
`StalePlan`); missing tier switch (exit 6); wrong tenant ID (exit 3); a non-empty folder at rollback (Blocked). Stop
conditions: any unexpected action in a plan, any write outside the listed URIs, any `Failed` entry that is not an
expected negative case. Evidence per step: plan, approval record, journal, drift output, request audit. This plan
needs its own explicit approval before T1.

**Rollback and exit.** Each apply's journal is the rollback source; T13-T14 must finish with revocation `Verified`
for every grant. If a stop condition fires, run the rollback plan for what was applied, record the state, and stop.
Resources a rollback cannot remove (`manual[]`, a folder with content) are listed for manual cleanup by name.

**Evidence package per step.** Configuration digest, plan and its digest, the approval record, journal (with
`verification`), drift output, request audit, and for T15-T16 the recovery and visibility comparisons. Only
sanitized results are reported outside the machine.

## 7. OneDrive Selected-resource compatibility (the toolkit executed nothing)

### 7.1 Live evidence supplied by Akole (sanitized)

Source: the owner's directive relaying Akole's sanitized evidence of the operational LiZ folder grant, which Akole
performed manually with its own request. Recorded as supplied; no URL, share ID, tenant, application, user or resource
identifier is reproduced here. The agent has not seen the raw evidence, so these items are `REVIEWED` claims from
the integration owner, not toolkit results.

| Item | Supplied result |
| --- | --- |
| Request | Graph v1.0 `POST /drives/{redacted}/items/{redacted}/permissions` with body `{"roles":["read"],"grantedToV2":{"application":{"id":"<redacted>"}}}`. Accepted |
| Creation response | Contained `id`, `roles: ["read"]`, `grantedToV2.application.id` and `grantedTo.application.id`. **The HTTP status of the creation response was not recorded** |
| Runtime before the grant | App-only (client credentials); token roles `Files.SelectedOperations.Selected` only; no tenant-wide roles; probe 403 |
| Runtime after the grant | Probe 200 |
| Runtime capability on the granted folder | metadata 200; children 200; nested item 200; download 302 then 200; folder delta 200 with a deltaLink; folder permission listing 200; file permission listing 200 |
| Containment | Unapproved sibling 404; write probes 403; delete probe 412 (**inconclusive**: a precondition failure is not proof that deletes are refused) |
| Critical limitation | The app-only permission listing omitted a sharing permission that an administrator's delegated listing showed. Permission visibility depends on the caller; the endpoint is not a complete effective-access inventory. The anonymous link has since been removed; a fresh administrator-versus-runtime comparison is still required |

**What this proves and what it does not.** It shows that Graph accepted the documented driveItem request format
(`grantedToV2` with an application `id` and `roles`) in the operational tenant, and that in the probes run the runtime identity could read
the folder and its contents, could not reach the probed sibling, and was refused writes. It validates the **manual request format, not the toolkit's implementation**. The
toolkit sends the same body (`TESTED` offline: a golden test pins it to this exact shape) but has not sent it to a
tenant, so the toolkit's grant path stays `NOT VERIFIED`. The 412 delete result and the caller-dependent listing are
open items for Akole's synchronization validation, not for the toolkit (contract §11).

How 0.3.0 uses it: the read-back accepts the application in either `grantedToV2` or `grantedTo`; the pre-grant
plan check reflects that consent and assignment are both required (the 403 → 200 transition); folder discovery
reports a sanitized, caller-dependent `permissionSummary` that can be compared with the runtime view.

### 7.2 Documented workflow (Microsoft Learn)

Status of LiZ, as stated by the owner: `Files.SelectedOperations.Selected` has admin consent; the folder is
identified; no grant exists. **Akole owns that grant; this toolkit did not execute it.**

Reviewed from Microsoft Learn (REVIEWED, 2026-12-08). The body row is now also live-demonstrated for a manual request (§7.1):

| Question | Answer | Source |
| --- | --- | --- |
| Endpoint | `POST https://graph.microsoft.com/v1.0/drives/{drive-id}/items/{item-id}/permissions` (also `/users/{id}/drive/items/{id}/permissions`) | driveitem-post-permissions |
| Body | `{ "roles": ["read"] or ["write"], "grantedToV2": { "application": { "id": "<client appId>" } } }` | driveitem-post-permissions, example 1 |
| For OneDrive and SharePoint | This method creates **application** permissions only. User sharing uses `invite` | same page, restriction 1 |
| Roles | `read`, `write`, `owner`, `fullcontrol`; use the least one needed | permissions-selected-overview |
| Granting identity | A **separate administrative identity**, not the connector. Required: `Sites.FullControl.All`, or `Sites.Selected`/`Lists.SelectedOperations.Selected` with FullControl or Owner on the parent. A delegated user must also have enough rights on the resource itself. For another user's OneDrive, that means being a site collection administrator of that OneDrive (or using SharePoint Administrator) | permissions-selected-overview; Microsoft Q&A report of 403 for a Global Administrator without site rights |
| Inheritance | A grant on a folder **breaks inheritance on that folder**. Access applies to items beneath it, because access is found on the resource or a hierarchical parent. Keep the number of uniquely permissioned items within the SharePoint limits | permissions-selected-overview |
| All three steps | consent of the Selected scope; the grant on the folder; a token that carries the scope. Missing any one means no access | permissions-selected-overview |
| Revocation | `DELETE …/items/{item-id}/permissions/{perm-id}` (this folder), or remove consent (everywhere) | permissions-selected-overview |
| Documentation conflict, preserved | The driveItem page lists `Files.ReadWrite.All` as the least-privileged permission for creating permissions; the Selected overview requires `Sites.FullControl.All` (or Selected plus FullControl/Owner) for application grants on files. The toolkit follows the stricter overview. T11 settles it in a test tenant | both pages |

General-purpose configuration for any future application (nothing LiZ-specific in the toolkit):

```json
"oneDrive": [ {
  "key": "<owner>-drive",
  "userPrincipalName": "<owner UPN>",
  "createMissingFolders": false,
  "folders": [ { "path": "<approved/folder/path>",
                 "applicationGrants": [ { "appId": "<client appId>", "displayName": "<client name>", "roles": ["write"] } ] } ]
} ]
```

Plan it, review the single `CreateApplicationGrant` action (tier `PermissionGrant`, body as above), and apply with
`-Apply -AllowPermissionGrant -PlanDigest <digest>`. Rollback is the journaled `DELETE` of that one permission.
**Akole's request already uses `grantedToV2` on the driveItem endpoint (§7.1).** The toolkit's 0.1.0 shape
(`grantedToIdentities`) was wrong for this target and was fixed in 0.2.0.

## 8. Provenance and licensing (B2)

See `PROVENANCE.md` (Classification, Third-party dependencies, Unresolved, Licensing options). Summary:

- Original: `m365-collaboration-automation` at `1b1bca4` (verified unchanged). Directly reused: 2 files. Adapted: 5
  items. Everything else was developed independently in this repository. No third-party code is copied in.
- Dependencies (PowerShell, `Microsoft.Graph.Authentication`, Pester, PSScriptAnalyzer) are **not bundled**, so they
  place no redistribution obligation on this repository. Note: the installed `Microsoft.Graph.Authentication` manifest
  declares the Microsoft Developer Services Agreement, not an open-source license. Review it before ever bundling.
- The absence of a license in the source is not permission. No license was selected. The plan was to keep both
  repositories unpublished until the owner confirmed ownership (itechdc = ITECH Development Charities; contributor
  rights; the owner's position on AI-assisted authorship) and chose among options A-D. *Superseded fact
  (2026-12-09):* this repository is already public (§9), including the items adapted from
  `itechdc/m365-collaboration-automation`. Publication is not a license, and it does not settle the right to
  distribute ITECH Development Charities material (`NOT_ESTABLISHED`). B2 remains open.
- *Update 2026-12-10:* the owner, who created the ITECH repository, explicitly authorized redistribution of the
  ITECH-derived material (PROVENANCE, "Owner authorization to redistribute"). The distribution right is resolved;
  the project license (B2) is still open and no license file is added.
- *Update 2026-12-10 (later):* the owner applied **Apache-2.0** (`LICENSE`, `NOTICE`, `THIRD_PARTY_NOTICES.md`).
  B2 is resolved; the copyright holder named in `NOTICE` awaits the owner's confirmation (PROVENANCE).

## 9. Repository: actual state, push authorization, and governance proposal (B3)

**Actual state (inspected 2026-12-09 through the GitHub API; corrects every earlier "no remote" or "nothing pushed"
statement in this repository).**

| Property | Observed | State |
| --- | --- | --- |
| Remote | `origin` = `https://github.com/ofayese/m365-provisioning-toolkit.git` (fetch and push) | VERIFIED |
| Ownership | User account `ofayese`; the signed-in GitHub CLI account is `ofayese` with `ADMIN` permission; only collaborator `ofayese` | VERIFIED |
| Visibility | **PUBLIC** (`isPrivate: false`) | VERIFIED |
| Created | 2026-12-09 14:37:22 UTC, about one minute after the second B1 run | VERIFIED |
| Published history | `93f1cbd` … `4fcff26` (first push, CI run 14:37 UTC), then `6f8af0d` (0.6.0; push and CI run 2026-12-10 03:51 UTC). The push actor beyond "an account with push rights" is not recorded (the events API returned nothing) | REVIEWED |
| Default and upstream branch | `feature/foundation` (`origin/feature/foundation`); remote HEAD `6f8af0d` before this update | VERIFIED |
| Branch protection | None on `feature/foundation` (API: "Branch not protected") | VERIFIED |
| Releases, tags, forks, stars, watchers | 0, 0, 0, 0, 0 | VERIFIED |
| Traffic | 0 views and 0 clones reported (GitHub traffic data can lag) | REVIEWED |
| CI | `.github/workflows/pester.yml` ran on both pushes: success | VERIFIED |
| Access restriction | Not restricted: anyone can read and clone a public repository | VERIFIED |

**Content review of the published history (all commits, all files).** No secret, token, private key, password,
client secret, real tenant, application, site, drive, item or user identifier, real tenant domain, sharing link,
evidence file, local scope or configuration, or package. The identifiers present are synthetic (`contoso`, patterned
GUIDs), the module manifest GUID, and the well-known Microsoft Graph and SharePoint application IDs. Present by
design: the organization name "Olutech Systems" in this report, the names Akole, Agbara, LiZ and itechdc, the author
name and e-mail in commit metadata, and the items adapted from `itechdc/m365-collaboration-automation` (PROVENANCE).

**Push authorization (owner, 2026-12-09) and its result.** Ordinary reviewed commits may be pushed to this
repository only if it is verified (yes), private (**no**), under the owner's control (yes), and the outgoing history
holds no protected information (none found) and no unauthorized third-party source (adapted ITECH Development
Charities material whose distribution right is `NOT_ESTABLISHED`). Two conditions fail, so nothing was pushed: the
new commits stay local. Visibility, history and protection were not changed. Smallest resolving action (owner): make
the repository private, or confirm that public distribution of this code is authorized, and decide B2.

*Superseded 2026-12-10:* the owner authorized redistribution of the ITECH-derived material and normal reviewed pushes
to this repository (public hygiene applies; visibility unchanged; no force-push, no history rewrite, no tags or
releases). `a73e9fb` and `61eab88` reached the remote on 2026-12-10 15:06 UTC (not pushed by this session);
remote HEAD equals local HEAD after that.

**Governance proposal (future option, not the current repository):**

- **Remote:** a new **private** repository under the owner's organization account, for example
  `itechdc/m365-provisioning-toolkit`. Branch protection on `main` (pull requests, required CI: both Pester jobs and
  the analyzer). `feature/foundation` arrives as the first pull request. No public visibility until B2 is closed.
- **Versions:** SemVer, `0.x` until T1-T16 pass in a non-operational tenant. `0.2.0` is this candidate; `1.0.0` means the
  contract is stable and tenant-verified. Contract and schema versions move independently (`CHANGELOG.md`).
- **Release identity:** annotated (preferably signed) tag `v<version>` on the reviewed commit. The release artifact is
  the zip from `Build-M365ProvisioningPackage.ps1`, built from a clean tree, identified by its SHA-256 and attached to
  a private release. No PowerShell Gallery publication.
- **Consumers:** pin version and hash (contract §10). A private feed can come later; integration never depends on one.

## 10. Akole integration (portable, local)

**Package inventory (corrected 2026-12-09).**

| Package | Contract | Where | Akole status |
| --- | --- | --- | --- |
| 0.3.0 (`11b6e0d`, SHA-256 `18682bb6…e516`) | 1.2 | Agbara `artifacts\`; installed on Akole | **Active integration** |
| 0.4.0 (`8972998`, SHA-256 `8bcf1d4b…3f`) | 1.3 | Agbara `artifacts\`; the owner transferred it to Akole `C:\src\M365.Provisioning-0.4.0.zip`, staged at `C:\src\liz-installer\vendor\m365-provisioning\0.4.0\` | **Transferred, verified and staged; not active.** Akole verified independently: 87,628 bytes, the SHA-256 below, manifest 32/32, source `8972998…`, `SourceClean=true`, contract 1.3, module import, consumer disposition tests. No further transfer is requested |
| 0.5.0 | 1.4 | not packaged | - |
| 0.6.0 (`a73e9fb`, SHA-256 `f96bd525…5700`) | 1.5 | Agbara `artifacts\` only (record below) | **Not transferred**; Akole is not asked to upgrade |
| 0.7.0 internal candidate (`8eaf803`, SHA-256 `9dcf6ad5…e97b`) | 2.0 | Agbara `artifacts\` only (record below) | Preserved; superseded by 0.7.1 for licensing; not transferred |
| 0.7.1 (`aa8268f`, SHA-256 `33c3042c…8051`) | 2.0 | Agbara `artifacts\` only (record below) | **Prepared for a future, separately authorized integration checkpoint; not transferred, not activated, not published.** Checklist: integration contract §10a |

**Package record, 0.7.1 (licensing finalized; built on Agbara 2026-12-10; retained there, not transferred, not published).**

| Field | Value |
| --- | --- |
| Path | `D:\src\Projects\m365-provisioning-toolkit\artifacts\M365.Provisioning-0.7.1.zip` (ignored by Git), with `.sha256` |
| Size | 135,473 bytes |
| SHA-256 | `33c3042ca6a67e32cd233f25b01055c5eba2b0a133a5675d7b1b982c468a8051` |
| Source commit | `aa8268f5bdf9fe54e8ad021aff0a43489ae8b99b`, built from a fresh clone (`sourceClean: true`), `-Distribution Release`; version 0.7.1, contract 2.0, envelope schema 2.0, runtime .NET 10.0.16 |
| Licensing | `license: "Apache-2.0"`; SBOM (SPDX 2.3) package and all 38 files `Apache-2.0`, no `LicenseRef`; the three ITECH-derived module files carry the ITECH Development Charities copyright in the SBOM and in their headers; `LICENSE` canonical (TESTED) |
| Reproducibility | Two builds into separate directories gave the same SHA-256 (TESTED) |
| Manifest and SBOM | 38 files plus `package-manifest.json` and `sbom.spdx.json`; every SHA-256 matches after an independent extraction, no unlisted file; SBOM file list equals the manifest and its hash matches (TESTED) |
| Extraction and import | Imports as 0.7.1 with 20 exports, including `ConvertFrom-M365SetupEnvelope`; `Invoke-M365Setup.ps1 -Mode Validate` exits 0 on both example configurations with envelope `schemaVersion` 2.0. The packaged envelope 1.0 schema equals the 0.6.0 package's (TESTED) |
| Content review | No configuration, evidence, credentials or archives; GUIDs are Microsoft well-known application IDs, synthetic values and the module GUID; the only addresses are synthetic `contoso` examples (REVIEWED) |
| Differences from the 0.7.0 internal candidate | Same 38 paths. 23 files differ only by the SPDX (and ITECH attribution) header lines; the others changed are `NOTICE`, `PROVENANCE.md`, `THIRD_PARTY_NOTICES.md`, `CHANGELOG.md`, `docs/integration-contract.md` and the module manifest (version and copyright line). No functional change |

**Package record, 0.7.0 internal candidate (built on Agbara 2026-12-10; retained there, not transferred, not published).**

| Field | Value |
| --- | --- |
| Path | `D:\src\Projects\m365-provisioning-toolkit\artifacts\M365.Provisioning-0.7.0-internal.zip` (ignored by Git), with `.sha256` |
| Size | 132,608 bytes |
| SHA-256 | `9dcf6ad5b05f4003f397211a6033729a2ddc98d2e463d7332685124e1b70e97b` |
| Source commit | `8eaf803163ec2b002e25ceb815790a5b229e319b`, built from a fresh clone of that commit (`sourceClean: true`); version 0.7.0, contract 2.0, envelope schema 2.0 (1.0 included unchanged), runtime .NET 10.0.16 |
| Distribution | `InternalCandidate`. License expression `Apache-2.0 AND LicenseRef-ITECH-Authorized-Redistribution`: the ITECH-derived portions are not relicensed until their rights holder is confirmed, so this is not a public release and no release asset exists |
| Reproducibility | Two builds into separate directories gave the same SHA-256 (TESTED) |
| Manifest and SBOM | 38 files plus `package-manifest.json` and `sbom.spdx.json` (SPDX 2.3, hash recorded in the manifest); every SHA-256 matches after an independent extraction, no unlisted file (TESTED) |
| Extraction and import | Module imports from the extracted copy as 0.7.0 with 20 exports (adds `ConvertFrom-M365SetupEnvelope`); `Invoke-M365Setup.ps1 -Mode Validate` exits 0 on both example configurations and writes envelope `schemaVersion` 2.0 (TESTED) |
| License files | `LICENSE` (canonical Apache-2.0 text, hash matches after line-ending normalization), `NOTICE`, `THIRD_PARTY_NOTICES.md` (TESTED) |
| Content review | No configuration, evidence, test results or archives; GUIDs are only Microsoft well-known application IDs, synthetic test values and the module GUID (REVIEWED) |
| Differences from the candidates | Versus `M365.Provisioning-0.7.0.zip` (`e13c660`, SHA-256 `c219f93f…0a80`, kept unchanged): adds `ConvertFrom-M365SetupEnvelope.ps1` and `envelope.v2.schema.json`; content changes in 18 files (envelope 1.0 restored, adoption semantics, licensing correction, docs); 7 further files differ only in line endings (fresh checkout). Its manifest says `license: "Apache-2.0"` for everything, which is withdrawn. Versus `M365.Provisioning-0.7.0-candidate-9b94e40.zip` (`9b94e40`, SHA-256 `34982b4f…ee50`, copied unchanged from the scratchpad build): adds the license files, the reader and the 2.0 schema |

**Package record, 0.6.0 (built on Agbara 2026-12-10; retained there, not transferred).**

| Field | Value |
| --- | --- |
| Path | `D:\src\Projects\m365-provisioning-toolkit\artifacts\M365.Provisioning-0.6.0.zip` (ignored by Git), with `M365.Provisioning-0.6.0.zip.sha256` |
| Size | 106,601 bytes |
| SHA-256 | `f96bd52564355131b0af53132da83172f0ea488e6b572d3ed86f1e715d605700` |
| Source commit | `a73e9fbb1f3a3d738dd58b7f336b08b2dd1b8bd5` (clean tree, `sourceClean: true`); version 0.6.0, contract 1.5, runtime .NET 10.0.16 |
| Reproducibility | A second build into another directory gave the same SHA-256 (TESTED) |
| Manifest | 33 files (0.4.0 had 32: `Get-M365ReadCapability.ps1` added); every SHA-256 and size matches after an independent extraction, no unlisted file (TESTED) |
| Extraction and import | Module imports from the extracted copy as 0.6.0 with 19 exports; `Invoke-M365Setup.ps1 -Mode Validate` exits 0 on both example configurations from the extracted copy (TESTED) |
| Content review | No configuration, evidence, test results or archives; no tenant domain, credential or token; GUIDs are only Microsoft well-known application IDs, synthetic test values and the module GUID (REVIEWED) |
| Third-party material | 2 files carry `Provenance: adapted from m365-collaboration-automation@1b1bca4` (`Private/Common.ps1`, `Public/Test-M365TenantBinding.ps1`), as in 0.3.0 and 0.4.0. Redistribution authorized by the owner on 2026-12-10 (PROVENANCE); the package may go to authorized integrations such as Akole when the owner chooses. No project license (B2) |
| Compatibility | Additive over contract 1.4 and 1.3: new `verificationSummary` on apply and rollback results and journals, new `Get-M365ReadCapability`, `coverage` on exports, `Partial` plan status refused by apply. Configuration and validation-scope schemas unchanged in shape for existing documents; both examples validate. Exit codes unchanged |
| Partial behavior | Partial export (`coverage.complete: false`), partial plan (`Partial`), apply refusal with `PartialCoverage` and 0 writes: TESTED at `a73e9fb` (§11) |

Later documentation commits change only this report, which the package does not contain; the module, scripts and
schemas at HEAD are the packaged bytes.

**Package record, 0.4.0 (built on Agbara; transferred by the owner and verified by Akole).**

| Field | Value |
| --- | --- |
| Path | `D:\src\Projects\m365-provisioning-toolkit\artifacts\M365.Provisioning-0.4.0.zip` (ignored by Git) |
| Size | 87,628 bytes |
| SHA-256 | `8bcf1d4b7be11f9aea59599e4e4980c8075ea053f1916b9bf3cecedc4f0ffb3f` |
| Source commit | `8972998430ee02c2d1816e1e15c79057ce1372f1` (clean tree) |
| Contract | 1.3 |
| Reproducibility | A second build into another directory gave the same SHA-256 (TESTED) |
| Manifest | 32 files, every SHA-256 matches, no unlisted file (TESTED); same check passes for 0.3.0 |
| Compatibility with 0.3.0 | Same 32 paths. Module code (`Public`, `Private`) and all schemas byte-identical. Changed: `scripts/Invoke-M365ReadOnlyValidation.ps1` (adds `dispositions`, `dispositionCounts`), `M365.Provisioning.psd1` (version), `CHANGELOG.md`, `docs/integration-contract.md`, `docs/runbooks.md`. No breaking change for a module consumer |

Akole keeps 0.3.0 active until the current OneDrive and initial LiZ acceptance session ends; 0.4.0 is staged
beside it. 0.5.0 (contract 1.4) is not packaged. B1 runs use the committed working tree, not a package.

Contract §10: build the package from a committed revision, then pin the version and SHA-256, verify
`package-manifest.json`, extract it to a versioned vendor directory, and call `scripts/Invoke-M365Setup.ps1` or import
the module. No remote publication is needed. The toolkit stays application-independent: LiZ appears only in Akole's
configuration.

## 11. Tests and gates (this working tree)

| Check | Result | Evidence state |
| --- | --- | --- |
| Pester 5.7.1, full suite | 129/129 passed (0.2.0: 109; 0.3.0: 121; 0.4.0: 124; 0.5.0: 5 new runner tests) | TESTED |
| Pester 6.2.0, full suite | 129/129 passed | TESTED |
| Token gating (0.5.0) | Steps the token cannot support send no request (0 calls to applications, service principals, grants or sites); `User.Read` alone reads no OneDrive; `Files.Read` accepted only for the signed-in account's own OneDrive | TESTED |
| Identity comparison (0.5.0) | Matches PASS (5), invisible library INCONCLUSIVE, wrong registration and wrong drive FAIL; library name reported from the drive ID | TESTED |
| Pending identifiers (0.5.0) | Each pending item and each site without folder paths BLOCKED on its own; other steps still read; `validationComplete` false | TESTED |
| Library by drive ID (0.5.0) | Display name read from the drive; allowlisted folders PASS or INCONCLUSIVE; unknown drive INCONCLUSIVE; no other path and no folder contents read; shared registration shows both responsibilities | TESTED |
| PSScriptAnalyzer 1.25.0 gate | PASS: 0 errors, 0 new, 76 accepted (was 94; 0.5.0: one new non-ASCII character finding fixed in the source, not baselined). The 18 avoidable findings were fixed, not suppressed: plural helper nouns renamed, unused shim and route parameters used or removed, nested `Should -Throw` blocks replaced. All 76 remaining are `PSAvoidGlobalVars` in tests; no shipped-code finding is baselined | TESTED |
| Disposition logic of the validation runner | Success, wrong tenant, refused site, empty categories → expected PASS / BLOCKED / UNSUPPORTED rows | TESTED |
| Partial-failure recovery | Failed grant → `PartiallyApplied`; stale digest refused with 0 writes; re-plan = 2 remaining actions; re-apply sends exactly those 2 writes; grant `Verified` | TESTED |
| `config/b1-run.ps1` | Parses (0 errors); rehearsed against the fake Graph: exit 0, 3 GET, 0 writes | TESTED (rehearsal only) |
| Public exports versus manifest | 19/19 (0.6.0) | TESTED |
| Golden driveItem body versus the live-accepted shape (§7.1) | Keys and values match exactly | TESTED |
| Read-back failure paths | Wrong roles, wrong application, unreadable grant (Inconclusive, never Verified), grant still present after delete | TESTED |
| Mutation check of the verification | Forcing every check to `Verified` makes 3 tests fail | TESTED |
| Mutation check of the zero-write proof (0.2.0) | An injected write in the runner makes its success test fail | TESTED |
| Option B scope file fails closed | Placeholder scope → exit 2, 0 requests, no files | TESTED |
| Workspace guard (`D:\src\scripts\workspace_guard.py`) | PASS before and after the changes | TESTED |
| Behavior of the toolkit against a real tenant | Read-only discovery: first live run partial (§5.6). Mutation: not run | VERIFIED for the 42 PASS rows of §5.6; mutation NOT ESTABLISHED |
| Pester 5.7.1 and 6.2.0, full suite (0.6.0) | 169/169 each (40 new: capability map 18, classification 12, partial coverage 5, live-shaped runner 6, minus 1 replaced) | TESTED |
| One capability map (0.6.0) | Live-shaped token through preflight and the runner: the same decision for every gated step; `Sites.FullControl.All`, `Sites.Manage.All` and `Files.ReadWrite.All` alone do not satisfy a site read; `DelegatedPermissionGrant.Read.All` and `Directory.AccessAsUser.All` do not satisfy application reads; plan-time `ReadSites` equals the map | TESTED |
| Partial export and plan (0.6.0) | Applications exported, sites excluded with the reason, no site fabricated; plan `Partial`; apply with the exact digest and every switch → `Blocked` (`PartialCoverage`), 0 writes; removing `coverage` → stale digest, 0 writes; `complete: true` cannot be declared | TESTED |
| Live response shapes (0.6.0, sanitized fixtures) | Library `Documents` (`documentLibrary`) with `sharepointIds`; caller-visible link, user and inherited site-group permissions summarized without identifiers; drive-derived site ID PASS, drive in another site FAIL | TESTED |
| Audit consistency and resource boundary (0.6.0) | `requests.json` entries = audit total = transport calls; only approved paths; no `sites`, no `children`; OneDrive drive read once | TESTED |
| **Fresh gates, 0.6.0 after the audit (2026-12-09, PowerShell 7.6.11)** | Pester 5.7.1: 172/172. Pester 6.2.0: 172/172 (169 before, plus 3 new tests and 2 extended). PSScriptAnalyzer 1.25.0: PASS, 0 errors, 0 new, 76 accepted (unchanged baseline). Public exports 19/19. Workspace guard PASS before and after the changes | TESTED |
| **Commit and package gates (2026-12-10, `a73e9fb`)** | Pester 5.7.1 172/172 and 6.2.0 172/172 rerun after the last doc edit; analyzer PASS (76 accepted, 0 new); `Invoke-M365Setup.ps1 -Mode Validate` exit 0 on both example configurations; validation-scope example and the local `config/b1-scope.json` valid against the v1 schema (`Test-Json`); secret review of the added lines: no GUID, e-mail, token or tenant domain; package build twice, same SHA-256; manifest 33/33; extracted import 0.6.0 | TESTED |
| StrictMode probe (audit) | Module run under `Set-StrictMode -Version Latest` in its own scope: 109/169 tests fail. A caller's StrictMode was shown **not** to reach module scope, so this is not caller exposure; recorded as a limitation (§12). Entry scripts under StrictMode before the fix: 16/78 script scenarios exit 1; after: 78/78 | TESTED |
| 403 on the first write (audit) | Run `Failed`, no `Succeeded` entry, no rollback, no verification, exactly 1 write call, journal on disk `Failed`. Passed without a code change: the toolkit did not have the LiZ helper's false-success defect | TESTED |
| Inconclusive verification (audit) | Unreadable grant: entries `Inconclusive`, `verificationSummary.inconclusive = 2`, `VerificationInconclusive` reason, also in the journal file; all verified: no reason | TESTED |
| Already-compliant configuration (audit) | Existing tests: converged state plans `NoChanges`, and apply with its digest sends no write | TESTED |
| Partial plan cannot be applied (audit) | Existing test: exact digest plus every switch gives `Blocked` (`PartialCoverage`), 0 writes; `Invoke-M365Setup.ps1 -Mode Plan` maps `Partial` to exit 5 | TESTED |

## 12. Remaining limitations

1. The toolkit has run against one tenant, read-only and partially (§5.6). Site state, export and plan with sites
   have not run live. No mutation has run anywhere live. The 0.6.0 changes are TESTED offline only. The driveItem
   request body is consistent with Akole's live manual request (§7.1), which is evidence about the format, not
   about this code.
2. Application grants on sites and lists are unreadable without `Sites.FullControl.All` (reported as NOT CHECKED).
   Option B does not request it.
3. A delegated session may not see other users' OneDrives (reported with a note, never as absence).
4. Requested-versus-granted covers app role assignments and delegated grants, not directory role assignments of the
   service principal.
5. Post-grant and revocation checks read with the operator's own session. If that session cannot list the
   permission, the check is `Inconclusive`, not passed. Because permission visibility depends on the caller, a 404
   after a delete proves the grant is gone from the operator's view. Runtime confirmation is the consumer's probe.
6. The pre-grant consent check reads the configuration, not the tenant. Confirm actual consent with
   `Compare-M365ApplicationPermission`.
7. `permissionSummary` is a count of what one caller could list, not effective access. Employee authorization
   validation remains with the consumer (contract §11).
8. CI runs on the public GitHub repository (Pester workflow, both pushes succeeded), but the package build and the
   validation runner's live procedure are not part of CI. *(Corrected: earlier text said no remote exists.)*
9. Known exclusions from 0.1.0 still apply (rotation, content types, navigation, SharePoint groups, membership,
   OneDrive provisioning).
10. The package's reproducibility is claimed for the same commit and .NET runtime only.
11. Site configuration (site metadata, lists, columns) is not discovered without `Sites.Read.All` (§5.6). The
    drive-derived site identity does not replace it.
12. Application reads repeat across `ApplicationState` and `PermissionComparison` (about 4 GET per application).
13. *(Resolved in 0.7.0: the module runs under StrictMode Latest.)* Module functions do not run under StrictMode themselves (109 of 169 tests fail when it is forced on in the
    module scope, mostly optional-property reads). A caller's StrictMode does not reach them (TESTED), so consumers
    are not exposed. Making the module strict is a separate change with its own risk, not done during this audit.
14. *(Resolved in 0.7.0: exit 8, contract 2.0.)* `Succeeded` with `verificationSummary.inconclusive > 0` still exits 0, which is additive and keeps contract 1.5.
    Changing the exit code for unconfirmed grants would be a breaking contract change and needs an owner decision.
15. *(Resolved 2026-12-10: Apache-2.0.)* The repository is public and had no license (B2). The distribution right for the ITECH-derived items was
    resolved by the owner on 2026-12-10 (PROVENANCE).

## 13. Decision and next authorized boundary

- **Decision:** 0.3.0 (`11b6e0d`, contract 1.2) stays Akole's active integration. 0.4.0 (`8972998`, contract 1.3)
  is transferred, verified and staged on Akole, not active (§10). 0.5.0 (contract 1.4) ran live twice on 2026-12-09
  (§5.6): 49 rows each, accepted as partial read-only validation, not complete B1 and not mutation testing. 0.6.0
  (contract 1.5, additive) adds the single capability map, partial export and plan, drive-derived identity, and the
  audit fixes (StrictMode-safe scripts, verification summary). It is TESTED offline, packaged on Agbara only (§10),
  not transferred, and **not live-validated** until its own follow-up run completes. `Sites.Read.All` and
  `Sites.FullControl.All` are not requested (owner decision, §5.6). Nothing is approved for tenant mutations.
- **Remote:** the repository is public, so the conditional push authorization is not met; new commits stay local
  (§9). B2 (license and distribution right) and the repository's visibility are owner decisions.
- **Next boundary (authorized by the owner on 2026-12-09):** one consolidated read-only follow-up with
  `config/b1-run.ps1`, same sign-in, no new consent (cancel any consent prompt), no new resources. Acceptance
  criteria:

| # | Criterion | Expected evidence |
| --- | --- | --- |
| A1 | Preflight and execution agree | `sanitized-summary.json` `preflightMatchesRun: true`; record `capability[]` equals preflight |
| A2 | OneDrive drive resolved once | 1 `v1.0/users/<owner>/drive` GET in `requests.json` (was 5) |
| A3 | Applications still discovered and compared | 3 ApplicationState and 3 PermissionComparison PASS; 3 registration object IDs PASS |
| A4 | Library drive and its 8 folders | LibraryDrive PASS, 8 LibraryFolder PASS, display name row PASS |
| A5 | 5 OneDrive folders | 5 OneDriveFolder PASS; drive ID and folder item ID PASS |
| A6 | Drive-derived identities | Site ID and approved drive ID rows PASS, labelled `(drive-derived)` (were NOT CHECKED) |
| A7 | Site configuration stays BLOCKED | SiteState BLOCKED, no `sites/` request; `coverage.siteConfigurationNotDiscovered` lists the site |
| A8 | Partial export and plan | ConfigurationExport PASS `complete: false` with `sites` BLOCKED; ChangePlan PASS `Partial` with `sites` BLOCKED |
| A9 | Partial artifacts cannot authorize apply | `plan.json` status `Partial`; apply refusal is TESTED offline (§11). No apply is run live |
| A10 | Overall validation incomplete | `validationComplete: false`, exit 7 |
| A11 | Manifest covers the summary | `evidence-manifest.json` lists `sanitized-summary.json` with a matching SHA-256 |
| A12 | Read-only and bounded | 0 writes sent or refused; only approved paths; 1 preflight GET outside the toolkit |
| A13 | Sign-out | "Signed out." printed; the process-scoped context is disconnected in `finally` |

  The request count is expected to drop by 4 (one OneDrive drive GET instead of 5) and to rise by the export and
  plan reads for applications; no exact total is required, and differences are explained from `requests.json`. §6
  needs a non-operational tenant (P1-P7) and its own approval. A dedicated validation identity is an optional future
  decision.

- **State: B1_FOLLOWUP_READY (2026-12-10).** Clean tree, scope valid against the schema, toolkit 0.6.0, PowerShell
  7.6.11, Microsoft.Graph.Authentication 2.41.2 (the tested version), evidence directory ignored by Git. The owner runs,
  signs in personally and cancels any consent prompt:
  `pwsh -NoProfile -File D:\src\Projects\m365-provisioning-toolkit\config\b1-run.ps1`
- **Update (2026-12-10): State B1_FOLLOWUP_PARTIAL_READ_ONLY_VERIFIED.** The owner ran it (`b1-20261210-152654`,
  §5.7). 13/13 checks PASS: A1–A12 from the evidence, A13 from the owner-supplied console output ("== Signed out.").
  B1 is closed. Not complete B1, and the toolkit
  is not live mutation-tested. No identical re-run is scheduled to reach COMPLETE; site configuration stays a
  documented limitation (no `Sites.Read.All`). The 0.7.0 safety work (module StrictMode, exit 8 for unconfirmed
  writes, contract 2.0) was done after this run and merged into this branch afterwards; it is TESTED offline, not
  live-validated. Live mutation testing stays deferred to a separately approved non-operational tenant.
