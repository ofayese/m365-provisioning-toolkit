# Changelog — M365.Provisioning

Schema versions are listed separately from the module version. A breaking change to a schema raises its major
version. Consumers must ignore fields they do not know.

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
