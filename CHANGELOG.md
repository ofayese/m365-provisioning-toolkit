# Changelog — M365.Provisioning

Schema versions are listed separately from the module version. A breaking change to a schema raises its major
version. Consumers must ignore fields they do not know.

## 0.2.0 — unreleased (local branch `feature/foundation`)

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
