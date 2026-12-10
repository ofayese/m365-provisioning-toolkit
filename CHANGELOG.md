# Changelog — M365.Provisioning

Schema versions are listed separately from the module version. A breaking change to a schema raises its major
version. Consumers must ignore fields they do not know.

## 0.7.1 — licensing finalized (not published; package built locally)

No functional change. Integration contract **2.0**, envelope schema 2.0 (1.0 kept), exit code 8, module StrictMode,
the ownership and adoption controls and the package protections are exactly as in 0.7.0.

### Licensing

- **The ITECH-derived portions are now Apache-2.0.** The owner confirmed that ITECH Development Charities owns the
  relevant source and that the owner may license it under Apache-2.0 on its behalf, and that the owner operates and
  controls `svc-asoju` (declarations quoted in `PROVENANCE.md`). ITECH Development Charities stays their copyright
  holder (`NOTICE`: "Portions Copyright (c) ITECH Development Charities"); its historical "All rights reserved"
  notice is preserved as a record and superseded by the grant. No copyright is transferred.
- The package `license` and the SBOM become `Apache-2.0` (was `Apache-2.0 AND
  LicenseRef-ITECH-Authorized-Redistribution` in the 0.7.0 internal candidate, which is kept unchanged). The SBOM
  records each file's SPDX header (`licenseInfoInFiles`) and the ITECH copyright on the three derived module files.
- Every PowerShell source file starts with `# SPDX-License-Identifier: Apache-2.0`; the six ITECH-derived script and
  workflow files also carry the ITECH attribution line. `LICENSE` is unchanged and authoritative.
- `CONTRIBUTING.md` records the approved AI-assisted development policy.
- The build gains `-Distribution Release` (zip `M365.Provisioning-<version>.zip`); it still publishes nothing.
- Integration contract §10a: migration checklist from contract 1.x to 2.0.

## 0.7.0 — unreleased (internal candidate; merged into `feature/foundation`)

Integration contract **2.0** (breaking, one outcome). The immutable 0.6.0 package
(`artifacts/M365.Provisioning-0.6.0.zip`, contract 1.5) is not rebuilt or replaced. Akole stays on 0.3.0 (contract
1.2); nothing is transferred to a consumer by this version.

### Licensing
- **Apache License, Version 2.0.** Added `LICENSE` (official text), `NOTICE`, `THIRD_PARTY_NOTICES.md`,
  `CONTRIBUTING.md` (DCO sign-off) and `SECURITY.md`. The module manifest `Copyright` now names the license, and
  `PSData` gains `LicenseUri` and `ProjectUri`. Packages now include `LICENSE`, `NOTICE` and
  `THIRD_PARTY_NOTICES.md`. Packages 0.2.0 to 0.6.0 (including the immutable 0.6.0 archive, SHA-256 `f96bd525…`)
  contain no license file and are not rebuilt.
- **Correction (after e13c660).** The first licensing commit named "ITECH Development Charities" as copyright holder
  of the whole toolkit and put the ITECH-derived portions under Apache-2.0. Neither is supported by evidence yet:
  `NOTICE` and the manifest now name "the M365.Provisioning contributors (see the Git history)", the source's notice
  "(c) ITECH Development Charities. All rights reserved." is preserved for the ITECH-derived portions, and those
  portions are redistributed under their author's authorization, not relicensed, until the owner confirms their
  rights holder (SPDX `Apache-2.0 AND LicenseRef-ITECH-Authorized-Redistribution`).
- **Package.** `package-manifest.json` gains `license` (that expression), `distribution` (`InternalCandidate` by
  default; the zip is named `M365.Provisioning-<version>-internal.zip`), `envelopeSchemaVersion` and `sbom`. The zip
  carries `sbom.spdx.json` (SPDX 2.3, reproducible). The build refuses to overwrite an existing archive (it used to
  delete and rebuild one of the same name).

### Changed (breaking)
- **Unconfirmed writes exit nonzero.** An apply or rollback whose writes were all accepted, but at least one of which
  could not be read back (`verification.status` `Inconclusive`), is now `AppliedUnverified`, exit **8**. It was
  `Succeeded`, exit 0. `reasons[]` gains an `AppliedUnverified: ...` line: do not apply again and do not roll back on
  this result alone; keep the journal; re-run `Plan` or `Drift` with a session that can read the permission.
  `PartiallyApplied` and `Failed` (exit 7) still take precedence. Nothing is retried and no rollback starts
  automatically. **Envelope schema 2.0** (`m365-provisioning.envelope.v2.schema.json`, `schemaVersion` `"2.0"`) adds
  the status and exit code 8; envelope schema 1.0 stays byte-for-byte as in 0.6.0, so historical envelopes keep
  validating and no new value appears under the 1.0 identifier. Consumer impact: a caller that treated exit 0 as
  success now sees 8 for this case and must handle it; a caller must validate each envelope against the schema of its
  own `schemaVersion` (integration contract §3a). New `ConvertFrom-M365SetupEnvelope` reads both versions, refuses
  unknown ones, and never reports `AppliedUnverified` as success.
- **Export is discovery, not adoption.** `Export-M365ProvisioningConfiguration` writes adoption `ExternallyManaged`
  (was `AdoptExisting`). A plan never changes or tags an `ExternallyManaged` resource; differences become Drift
  findings. The management tag on an existing application moved out of `UpdateApplication` into a separate
  `AdoptApplication` action (tier `Adoption`), proposed only for `AdoptExisting` and applied only with the new
  `-AllowAdoption` switch. Plans gain `ownership[]` (`ToolkitCreated`, `Adopted`, `ExternallyManaged`, `Unknown`),
  bound into the digest. Configuration schema 1.0 gains the adoption value `ExternallyManaged` (additive). Consumer
  impact: a 0.6.0 export re-planned with 0.7.0 still proposes the tag as `AdoptApplication`, which now needs
  `-AllowAdoption`; a new export proposes nothing.

### Fixed
- **StrictMode inside the module.** The module now runs under `Set-StrictMode -Version Latest` (0.6.0 applied it only
  to the entry scripts). Optional members of Graph responses, journals and configuration are read through one
  accessor, `Get-M365TkMember`, which keeps the non-strict semantics the code relied on (an absent member is `$null`,
  a collection enumerates its members, `@()` unrolls). Required members are still read directly, so their absence
  still fails. Loaded configurations are normalized with `$null` for omitted schema properties after the digest is
  computed, so 0.6.0 configuration and plan digests are unchanged. Defects found: an uninitialized schema cache,
  `@(...)[0]` on empty permission lists, and member enumeration over libraries and drives without folders. No input
  validation or exception handling was relaxed.

### Added
- Tests for zero, one and many permissions; permissions without identities; columns without a type facet; collection
  responses without `value` or `nextLink`; read and write requirements for minimal configurations; digest
  preservation; the exit-8 path in a child process (one write per journal entry, no DELETE, journal kept); and the
  status-to-exit-code map against the envelope schema.

## 0.6.0 — unreleased (local branch `feature/foundation`)

Integration contract 1.5. Follows the first live B1 run (partial). Additive schema changes: the configuration schema
1.0 gains an optional `coverage` (only `complete: false` can be declared); the validation-scope schema 1.0 gains
`sites[].libraries[].expectedName`. 0.3.0 remains Akole's installed package (contract 1.2); 0.4.0 and 0.5.0 are not
replaced on any consumer.

### Fixed
- **Preflight and execution disagreed.** The B1 procedure's preflight table was typed by hand, the runner had its own
  permission groups, and planning had a third table. The live preflight reported the library and OneDrive steps as
  unsupported while the runner (correctly) read them with `Files.ReadWrite.All`. There is now one endpoint-level map,
  `Get-M365ReadCapability`, used by preflight, the runner and the record (`capability[]`).
- **Undocumented permissions were accepted.** Removed from the read map: `DelegatedPermissionGrant.Read.All` and
  `Directory.AccessAsUser.All` for application reads; `Sites.Manage.All` and `Sites.FullControl.All` for site get, list
  lists and drive reads. Plan-time `ReadSites` is now `Sites.Read.All` or `Sites.ReadWrite.All` only. A session that
  holds only `Sites.FullControl.All` (or `Sites.Manage.All`) no longer passes the site-read precheck of an apply.
- **Write classification by substring.** "ReadWrite|FullControl|Manage|Create" flagged `DeviceManagement*.Read.All` as
  write-capable and missed `AddRemoveCreds` and `UpdateAuthProperties`. `Get-M365PermissionClassification` classifies
  by the documented operation segment; unknown operations are `Unclassified`, never read-only.
- **Duplicate OneDrive reads.** The OneDrive drive was read once per approved folder; it is now resolved once per run.
- The local evidence manifest did not cover `sanitized-summary.json`; the B1 procedure now writes the summary first.

### Added
- **Partial export and plan.** `Export-M365ProvisioningConfiguration -ExcludedCategory` writes `coverage`. A
  configuration with `coverage` plans as `Partial` (coverage inside the digest), and `Invoke-M365ProvisioningPlan`
  returns `Blocked` (`PartialCoverage`) for it with any switches. The runner exports the categories the token can read
  and excludes the rest with the reason. `Invoke-M365Setup.ps1 -Mode Plan` reports a `Partial` plan as `Blocked`
  (exit 5).
- **Drive-derived site identity.** `Get-M365DriveState` returns `site { siteId, siteUrl, source }` from the drive's
  `sharepointIds`. Without `SiteState`, site ID and approved-drive identity rows compare against it, labelled
  `(drive-derived)`; a drive in another site is `FAIL`. `SiteState` is unaffected and stays `BLOCKED` without its
  permission.
- Scope `sites[].libraries[].expectedName`: display-name row; the drive ID stays the identity.
- Record `coverage`: verified, blocked, not checked, inconclusive, unsupported, missing prerequisites, site
  configuration not discovered, caller-dependent observations, identity comparisons with their source.
- `Get-M365OneDriveFolderState -DriveId` reads only the folder in an already resolved drive.

### Changed
- `OneDriveState` with folders produces one step for the user's OneDrive and one per folder (previously one per
  folder). A folder step whose OneDrive did not resolve is `Blocked` (`DependencyNotMet`).

### Fixed (administrative error-handling audit, before packaging)
- **The read-only runner failed under a StrictMode caller.** Optional scope properties (`libraries`, `folders`,
  `pending`, `expectedIdentities`, ...) and member enumeration over empty lists threw, which produced exit 1
  (`UnexpectedError`) in 16 of 78 script scenarios, and a partial export's absent `sites` key failed the export
  step. The scope is now normalized once after schema validation (every optional property gets an explicit
  default), empty lists are enumerated with `ForEach-Object`, and a partial export is read by key. Both entry
  scripts now declare `Set-StrictMode -Version Latest`, so the existing suite tests them that way.
- A failure while evaluating dispositions ended the runner before `validation.json` was written. The record is now
  always written, with `validationComplete: false`, status `UnexpectedError` and exit 1.
- The record's `capability[]` did not apply the own-OneDrive rule that preflight and the `OneDriveState` steps use,
  so with `Files.Read` alone the record and preflight would disagree. It now does.

### Added (contract 1.5, additive)
- Journal and rollback journal `verificationSummary { checked, verified, inconclusive, failed, unconfirmedActions[] }`
  and a `VerificationInconclusive` reason when an accepted write could not be read back. The status and exit code are
  unchanged: `Succeeded` means accepted, and it confirms grants only when `inconclusive` is 0.
- Regression tests: a 403 on the first write produces `Failed`, no `Succeeded` entry, no rollback, one write call
  and a `Failed` journal; inconclusive and verified summaries; both entry scripts declare StrictMode.

## 0.5.0 — unreleased (local branch `feature/foundation`)

Integration contract 1.4 (additive). Configuration and envelope schemas are unchanged; the validation-scope schema
1.0 gains two optional properties. Module functions are unchanged. 0.3.0 remains Akole's installed package; 0.4.0 is
packaged locally for verification only.

### Added
- **Token-gated validation.** `Invoke-M365ReadOnlyValidation.ps1 -GrantedScope` takes the scopes actually present in
  the access token. A step whose delegated permission is not in the token is not attempted and no request is sent for
  it: the step is `Blocked` (`ScopeNotInToken`) and its disposition `BLOCKED`. A successful sign-in is never taken as
  proof that discovery permissions are available. `-SignedInUserPrincipalName` lets `Files.Read` cover the signed-in
  user's own OneDrive only. The record gains `grantedScopes`.
- **Approved identities.** Scope property `expectedIdentities` (application registration object IDs; site ID and
  approved library drive IDs; OneDrive drive ID and folder item IDs). Each read resource is compared: `PASS` on a
  match, `FAIL` when the scope reached a different resource, `INCONCLUSIVE` when an approved library is not visible,
  `NOT CHECKED` when the resource was not read. A matched library drive reports its display name.
- **Pending identifiers.** Scope property `pending[]` (`category`, `name`, `reason`): each is reported `BLOCKED` on
  its own, so one missing identifier neither hides nor stops the other reads. A site with no approved folder paths is
  reported `LibraryFolder: BLOCKED`.
- `validationComplete`: true only when no disposition is `FAIL`, `BLOCKED` or `INCONCLUSIVE`. A partial run is never
  presented as a complete validation.
- **Libraries by drive ID.** New read-only function `Get-M365DriveState -DriveId [-FolderPath]` (GET `drives/{id}`;
  the drive `name` is the library display name, so it is resolved, never supplied). Scope `sites[].libraries[]`
  (`driveId`, `folders` relative to the library root) runs a `LibraryDrive` step: `PASS` naming the library, and one
  `LibraryFolder` row per allowlisted path. Folder contents are never listed.
- `expectedIdentities.applications.*.responsibilities`: the roles one registration serves (for example two
  responsibilities sharing one registration), shown in its `ResourceIdentity` row.

### Fixed
- An `expectedIdentities` without one of its categories no longer produces a stray identity row.

### Changed
- Exit 7 of the validation runner now also covers steps not attempted for lack of a permission (status
  `PartiallyCompleted`). A consumer that treated a run with missing permissions as exit 0 now sees 7.

## 0.4.0 — unreleased (local branch `feature/foundation`, commit `8972998`)

Integration contract 1.3 (additive). Every schema is unchanged. 0.3.0 remains the package handed to Akole; 0.4.0 is
not packaged for handoff without the owner's approval.

### Added
- **Validation dispositions.** The `readOnlyValidation` record gains `dispositions[]` and `dispositionCounts`: one row
  per validated item with `PASS`, `FAIL`, `BLOCKED`, `NOT CHECKED`, `UNSUPPORTED` or `INCONCLUSIVE`, a reason and
  `complete`. A refused read is `BLOCKED`, a 404 `INCONCLUSIVE`, a permission listing `PASS` with `complete: false`;
  an approved-scope category with no identifiers is `BLOCKED` instead of being skipped silently. Synchronization and
  employee authorization validation are listed as `UNSUPPORTED` (contract §11).
- Tests for recovery after a partial apply: the old approval is refused as stale, a fresh plan contains only the
  remaining actions, and re-applying it completes them (with the grant read back as `Verified`) without repeating
  succeeded identity changes.

### Changed
- Test harness: helper names are singular (`Add-Tk…RouteSet`, `Get-TkWriteCall`), Graph shims name the unmocked call
  in their error, and two tests assert errors without nested script blocks. Accepted analyzer findings fell from 94
  to 76; the rest are `PSAvoidGlobalVars` in tests, which the fake Graph needs because mocks run in module scope.

## 0.3.0 — unreleased (local branch `feature/foundation`)

Integration contract 1.2 (additive). Configuration schema 1.0 and envelope schema 1.0 are unchanged. The
validation-scope schema 1.0 gains one rule: an `OperationalReadOnly` approval must carry a `reference`.

### Added
- **Post-grant verification.** After `CreateApplicationGrant` or `UpdateApplicationGrant`, the executor reads the
  permission back and compares its application ID and highest role with what was sent. The journal entry gains
  `verification` (`Verified`, `Mismatch`, `NotFound` or `Inconclusive`). `Mismatch` and `NotFound` stop the run with
  classification `GrantVerificationFailed`, and the entry keeps its rollback. `Inconclusive` (the read itself was
  refused) is recorded and is never reported as verified.
- **Revocation verification.** After a rollback deletes a grant, the permission must return 404. If it is still
  readable, the entry fails with `RevocationNotVerified`.
- **Pre-grant checks in the plan** (Warning findings, no tenant read): a managed application that declares no
  Selected application permission covering the target level (site: `Sites.Selected`; list: also
  `Lists.SelectedOperations.Selected`; file or folder: also `ListItems.` or `Files.SelectedOperations.Selected`);
  consent of an unmanaged appId cannot be confirmed by the plan; a list or folder grant breaks inheritance.
- **Caller-dependent permission visibility.** Folder discovery (`Get-M365SiteState -FolderPath`,
  `Get-M365OneDriveFolderState`) returns `permissionSummary`: counts by grantee kind, sharing links by scope and
  inherited entries, with no identities, names, IDs or URLs, marked `visibility: CallerDependent`. It supports
  comparing an administrator view with a runtime identity's view.

### Changed
- Plans that update a grant record the application ID in `previous`. Plan digests change for such plans.
- The fake Graph used by the tests keeps created grants, so read-back and revocation are tested for real.

## 0.2.0 — local candidate (commit ef66000, package SHA-256 21f22de3…b18c8)

Integration contract 1.1. Configuration schema 1.0 and envelope schema 1.0 are unchanged.

### Fixed
- **Selected grants on lists and driveItems (library folders, OneDrive folders) used the site request body.**
  Plans sent `grantedToIdentities` (an array) to every permissions collection. Microsoft Graph v1.0 documents
  `grantedToV2` (one identity set) for `POST sites/{id}/lists/{id}/permissions` and
  `POST drives/{id}/items/{id}/permissions`, and `grantedToIdentities` only for `POST sites/{id}/permissions`.
  Each target now gets its documented shape. Plans that contain list or folder grants have new digests, so a
  0.1.0 plan digest is not valid for a 0.2.0 apply (the tool version is part of the digest in any case).

### Added
- `Compare-M365ApplicationPermission`: requested versus granted permissions for one application (read-only).
- `Get-M365ProvisioningRequestAudit`: the requests this module sent (method and path only), the number of writes
  sent and the number refused by the write gate. It proves that a read-only run sent no write.
- `Get-M365SiteState -FolderPath '<library>/<path>'`: approved library folders and their application grants.
- `scripts/Invoke-M365ReadOnlyValidation.ps1` and schema `validation-scope` 1.0: one read-only run over an
  owner-approved scope (binding first, then applications, permissions, sites, folders, OneDrive, export and
  plan), with evidence files and a zero-write proof.
- `scripts/Build-M365ProvisioningPackage.ps1`: a reproducible local zip with a SHA-256 manifest, for consumers
  that integrate without a package feed.

## 0.1.0 — foundation (commit 93f1cbd)

Initial local candidate. See `docs/gate-report.md`.
