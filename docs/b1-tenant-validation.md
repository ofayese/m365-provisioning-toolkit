# Stage report — B1 controlled tenant validation (preparation) and 0.2.0

For the toolkit owner and the Akole integration owner. This is the one report for this stage. Raw evidence from a
tenant run goes under `evidence/` (ignored by Git); the run record format is described in §5.

## 1. State before

- 0.1.0 foundation at `93f1cbd` on `feature/foundation`: TESTED offline (89 tests), never run against a tenant.
- No approved test tenant identified. No requested-versus-granted permission report, no library-folder discovery,
  no proof mechanism that a read-only run sent no writes, no local package for consumers.

## 2. Objective and scope

**Authorized:** prepare and, once a tenant is approved and the owner signs in, run read-only discovery and
non-mutating planning in an approved test environment; prepare (not run) an isolated mutation test plan; verify
the OneDrive Selected grant workflow; assess provenance and licensing; propose repository and versioning strategy;
provide a local package for Akole.

**Not authorized and not done:** any sign-in or request to a tenant by the agent; any consent; any apply; the
operational LiZ folder grant; any push, publication, release or license selection. Akole's operational LiZ
environment was not read or touched.

## 3. Material state delta (0.2.0, local, uncommitted until owner review)

| # | Change | Why it matters |
|---|---|---|
| 1 | **Defect fixed.** Selected grants on libraries (lists) and folders (driveItems, including OneDrive folders) used the site body `grantedToIdentities`. Microsoft Graph documents `grantedToV2` for both. Each target now gets its documented body | This is the exact path for folder-scoped OneDrive access. A 0.1.0 apply could have failed, or behaved differently from the documentation, on its first real grant |
| 2 | `Compare-M365ApplicationPermission` | Requested versus granted permission discovery (B1 item), with names resolved and per-user grants counted without user IDs |
| 3 | `Get-M365SiteState -FolderPath` | Approved library folder discovery with grants (B1 item) |
| 4 | `Get-M365ProvisioningRequestAudit`, and a bounded audit in the single Graph transport | Turns "discovery is read-only" from a design claim into a per-run measurement (`writesSent`, `writesRefused`) |
| 5 | `scripts/Invoke-M365ReadOnlyValidation.ps1` with schema `validation-scope` 1.0 | One run over an owner-approved scope: binding first, every authorized discovery item, export, plan, evidence files, zero-write proof. Requires an approval record in the scope file |
| 6 | OneDrive 404 is no longer reported as proof of absence | A delegated administrator usually cannot see another user's OneDrive; a 404 then means "not visible", not "not provisioned" |
| 7 | `scripts/Build-M365ProvisioningPackage.ps1` | Reproducible local zip with a SHA-256 manifest, so Akole can integrate without a feed or a push |
| 8 | Contract 1.1, changelog, provenance and licensing assessment, runbook F | §7 of the directive; B2 inputs |

## 4. Proposed tenant and administrative identity — OPEN, owner decision required

`CONTROLLING_VALUE = NOT_ESTABLISHED`. The agent found no evidence that identifies a test tenant, and did not assume
the operational Olutech Systems tenant is one. The agent did not sign in anywhere to find out.

| Option | Tenant | Fit | Risk |
|---|---|---|---|
| **A (recommended)** | A dedicated test tenant: a Microsoft 365 Developer Program sandbox if the account is eligible, otherwise a separate trial or low-cost tenant owned by the organization | Read-only B1 and all of §7 (mutations) | None to operations. Needs a test user with a provisioned OneDrive |
| B | The operational Olutech Systems tenant, **read-only only**, limited to an explicit allowlist (applications, sites, folders) | B1 discovery only; never §7 | Reads real data; the sign-in needs admin-consented read scopes (§6). All of §7 must still happen in A |

**What the owner provides** (written into `config/b1-scope.json`, which Git ignores):
1. Tenant ID and one verified domain, and the environment class (`Test` or `OperationalReadOnly`).
2. The administrative account that will sign in. Least privilege for B1: **Global Reader** covers the Entra reads.
   SharePoint and OneDrive reads are limited to what that account can itself access. To see application grants on
   a site, the account also needs access to that site (site collection administrator or SharePoint Administrator).
3. The approved application IDs, site URLs, library folders and OneDrive folders.

## 5. Read-only validation plan

### 5.1 Permissions (delegated, read-only)

| Scope | Used for | Admin consent required (Microsoft Learn) | Requested by default |
|---|---|---|---|
| `User.Read` | Sign-in; organization record for binding | No | Yes |
| `Application.Read.All` | Applications, service principals, app role assignments | Yes (directory read) | Yes |
| `Directory.Read.All` | Delegated grants (`oauth2PermissionGrants`); permission names | Yes | Yes |
| `Sites.Read.All` | Sites, libraries, columns, drives | No | Yes |
| `Files.Read.All` | Library folders, OneDrive, driveItem permissions | No | Yes |
| `Sites.FullControl.All` | Reading application grants on **sites and lists** | Yes, and a high privilege | **No.** Without it, those grants are reported `NOT CHECKED`, never "none" |

**Consent requirements.** `Connect-MgGraph` signs in through the *Microsoft Graph Command Line Tools* client. If
that client does not already hold a scope in the tenant, sign-in shows a consent prompt. Accepting it creates a
grant (with "on behalf of your organization", tenant-wide admin consent), and that is a tenant change. **New
consent is not authorized: cancel any prompt** and report which scope it asked for. Check first (step 0).

### 5.2 Exact commands

Step 0. Owner, in the browser, read-only: Entra admin center → Enterprise applications → *Microsoft Graph Command
Line Tools* → Permissions. Note which of the scopes in §5.1 are already granted (admin consent or your own user
consent). If the application is absent, the first sign-in will register it in the tenant; treat that as a tenant
change and decide before step 2.

Step 1. Prepare the scope (local only):
```powershell
Set-Location D:\src\Projects\m365-provisioning-toolkit
Copy-Item .\examples\validation-scope.example.json .\config\b1-scope.json
# Edit config\b1-scope.json: tenantId, verifiedDomain, approval{approvedBy, approvedUtc, environment}, and the
# approved applications, sites (with "<library>/<path>" folders) and oneDrive entries. List nothing else.
```

Step 2. Owner signs in (interactive, MFA by the owner). The token stays in this process only:
```powershell
pwsh -NoProfile
Import-Module Microsoft.Graph.Authentication -RequiredVersion 2.41.2
Connect-MgGraph -TenantId <tenant-id> -ContextScope Process -NoWelcome `
    -Scopes User.Read, Application.Read.All, Directory.Read.All, Sites.Read.All, Files.Read.All
```
Only if step 0 showed that `Sites.FullControl.All` is **already** consented for this client: add it to `-Scopes`.

Step 3. Read-only validation run, in the same session:
```powershell
.\scripts\Invoke-M365ReadOnlyValidation.ps1 -ScopePath .\config\b1-scope.json -OutputDirectory .\evidence\b1-<yyyymmdd>
$LASTEXITCODE
```
Optional cross-check through the stable installer interface (the same session, read-only):
```powershell
.\scripts\Invoke-M365Setup.ps1 -Mode Discover -TenantId <tenant-id> -OutputPath .\evidence\b1-<yyyymmdd>\discover.json
```

Step 4. `Disconnect-MgGraph`, then close the PowerShell window.

### 5.3 What can create or modify anything

| Operation | Effect on the tenant |
|---|---|
| `Invoke-M365ReadOnlyValidation.ps1`, `-Mode Discover`, `Export`, `Plan` | None. GET only; the transport refuses other methods, and the run proves it (`requestAudit.writesSent = 0`, `writesRefused = 0`) |
| `Connect-MgGraph` accepting a consent prompt | **Creates a delegated permission grant.** Not authorized: cancel |
| First-ever sign-in with Microsoft Graph Command Line Tools | May register that Microsoft client's service principal in the tenant (DISCOVERED, not verified). Step 0 checks it |
| Any sign-in | Sign-in and audit log entries (not resource changes) |
| `Export` | Writes one local file (`export.json`); nothing remote |

The plan in `plan.json` lists what an apply *would* do. For an adopted application the expected action is one
`UpdateApplication` that adds the management tag. Nothing in B1 applies it.

### 5.4 Coverage of the authorized B1 items

| B1 item | Step in the run | Output |
|---|---|---|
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

**NOT RUN. Status BLOCKED**, waiting on two owner prerequisites: (1) the tenant and scope decision in §4, and (2)
the owner's interactive sign-in (§5.2 step 2). Smallest resolving action: fill in `config/b1-scope.json`, run steps
0–3, and return `evidence/b1-<date>/validation.json`. Every result in this report is therefore TESTED offline and
nothing is VERIFIED against a tenant.

## 6. Isolated mutation test plan (prepared, not approved, not run)

Preconditions: tenant option A only; B1 passed there; an operator with Cloud Application Administrator (or
Privileged Role Administrator for the consent cases) and SharePoint Administrator; one test user with a provisioned
OneDrive. Every resource name starts with `zz-m365prov-test-<yyyymmdd>-`, so every test resource is identifiable and
nothing operational can match. Each step is its own plan → digest → approval → apply → `Drift` (exit 0) → rerun
`Plan` (`NoChanges`). The final step rolls everything back from the journals.

| # | Case | Configuration change | Expected plan actions (tier) | Switches |
|---|---|---|---|---|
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
| T11 | Selected-resource grants | site `read`; library `write`; library folder `read`; OneDrive folder `read`, all for T1 | `CreateApplicationGrant` ×4 (PermissionGrant); checks the 0.2.0 body shapes against a real tenant | `-AllowPermissionGrant` |
| T12 | Idempotent reruns | rerun every plan after its apply | `NoChanges`, and apply with that digest sends no write | — |
| T13 | Permission revocation | rollback of T11, then T5 | `DELETE` permissions; `DELETE` app role assignments and grants (Destructive) | rollback `-AllowDestructive` |
| T14 | Journaled rollback of everything | rollback T10 → T1 in reverse order | deletes per journal; `manual[]` steps; folders that have gained content are `Blocked` | `-AllowDestructive` |

Extra negative cases in the same tenant: stale digest (change the configuration after planning → exit 6
`StalePlan`); missing tier switch (exit 6); wrong tenant ID (exit 3); a non-empty folder at rollback (Blocked). Stop
conditions: any unexpected action in a plan, any write outside the listed URIs, any `Failed` entry that is not an
expected negative case. Evidence per step: plan, approval record, journal, drift output, request audit. This plan
needs its own explicit approval before T1.

## 7. OneDrive Selected-resource compatibility (reference for Akole; nothing executed)

Status of LiZ, as stated by the owner: `Files.SelectedOperations.Selected` has admin consent; the folder is
identified; no grant exists. **Akole owns that grant; this toolkit did not execute it.**

Verified from Microsoft Learn (REVIEWED, 2026-12-08; not yet TESTED against a tenant):

| Question | Answer | Source |
|---|---|---|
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
**Recommendation to Akole:** if the LiZ integration sends its own grant request, check that it uses `grantedToV2`
on the driveItem endpoint. The toolkit's 0.1.0 shape (`grantedToIdentities`) was wrong for this target.

## 8. Provenance and licensing (B2)

See `PROVENANCE.md` (Classification, Third-party dependencies, Unresolved, Licensing options). Summary:
- Original: `m365-collaboration-automation` at `1b1bca4` (verified unchanged). Directly reused: 2 files. Adapted: 5
  items. Everything else was developed independently in this repository. No third-party code is copied in.
- Dependencies (PowerShell, `Microsoft.Graph.Authentication`, Pester, PSScriptAnalyzer) are **not bundled**, so they
  place no redistribution obligation on this repository. Note: the installed `Microsoft.Graph.Authentication` manifest
  declares the Microsoft Developer Services Agreement, not an open-source license. Review it before ever bundling.
- The absence of a license in the source is not permission. Both repositories stay unpublished until the owner
  confirms ownership (itechdc = ITECH Development Charities; contributor rights; the owner's position on AI-assisted
  authorship) and chooses among options A–D. No license was selected.

## 9. Repository and versioning proposal (B3, for later approval; nothing pushed)

- **Remote:** a new **private** repository under the owner's organization account, for example
  `itechdc/m365-provisioning-toolkit`. Branch protection on `main` (pull requests, required CI: both Pester jobs and
  the analyzer). `feature/foundation` arrives as the first pull request. No public visibility until B2 is closed.
- **Versions:** SemVer, `0.x` until T1–T14 pass in a test tenant. `0.2.0` is this candidate; `1.0.0` means the
  contract is stable and tenant-verified. Contract and schema versions move independently (`CHANGELOG.md`).
- **Release identity:** annotated (preferably signed) tag `v<version>` on the reviewed commit. The release artifact is
  the zip from `Build-M365ProvisioningPackage.ps1`, built from a clean tree, identified by its SHA-256 and attached to
  a private release. No PowerShell Gallery publication.
- **Consumers:** pin version and hash (contract §10). A private feed can come later; integration never depends on one.

## 10. Akole integration (portable, local)

Contract §10: build the package from a committed revision, then pin the version and SHA-256, verify
`package-manifest.json`, extract it to a versioned vendor directory, and call `scripts/Invoke-M365Setup.ps1` or import
the module. No remote publication is needed. The toolkit stays application-independent: LiZ appears only in Akole's
configuration.

## 11. Tests and gates (this working tree)

| Check | Result | Evidence state |
|---|---|---|
| Pester 5.7.1, full suite | 109/109 passed (89 before; 20 new or changed) | TESTED |
| Pester 6.2.0, full suite | 109/109 passed | TESTED |
| PSScriptAnalyzer 1.25.0 gate | PASS: 0 errors, 0 new, 85 accepted. The baseline gains 8 test-file `PSAvoidGlobalVars` entries (reviewable diff); no shipped-code finding was baselined | TESTED |
| Public exports versus manifest | 16/16 | TESTED |
| Documented OneDrive configuration fragment (§7) | Passes `Test-M365ProvisioningConfiguration` | TESTED |
| Mutation check of the zero-write proof | An injected write in the runner makes its success test fail | TESTED |
| Workspace guard (`D:\src\scripts\workspace_guard.py`) | PASS before and after the changes | TESTED |
| Behavior against a real tenant | Not run | NOT ESTABLISHED |

## 12. Remaining limitations

1. Nothing is VERIFIED against a tenant. Every Graph shape is DISCOVERED from Microsoft Learn and TESTED against the
   fake router only.
2. Application grants on sites and lists are unreadable without `Sites.FullControl.All` (reported as NOT CHECKED).
3. A delegated session may not see other users' OneDrives (reported with a note, never as absence).
4. Requested-versus-granted covers app role assignments and delegated grants, not directory role assignments of the
   service principal.
5. The validation runner and the package are not part of CI on a remote (no remote exists).
6. Known exclusions from 0.1.0 still apply (rotation, content types, navigation, SharePoint groups, membership,
   OneDrive provisioning).
7. The package's reproducibility is claimed for the same commit and .NET runtime only.

## 13. Decision and next authorized boundary

- **Decision:** 0.2.0 is a local candidate. B1 execution is BLOCKED on the owner's tenant decision and sign-in.
- **Next boundary:** the owner (1) chooses option A or B and fills in `config/b1-scope.json`, (2) runs §5.2, and (3)
  returns `validation.json`. Then the plan in §6 needs its own approval. B2 (license) and B3 (remote) remain open
  owner decisions.
