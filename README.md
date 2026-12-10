# m365-provisioning-toolkit

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

`M365.Provisioning` is a PowerShell 7.4+ module and script that prepare a Microsoft 365 tenant for applications and
connectors from a versioned, desired-state JSON configuration. It covers:

- Entra application registrations and their consent;
- Microsoft 365 group sites, communication sites and team sites;
- document libraries, columns and folders;
- Selected-scope (resource-specific) grants on sites, libraries, folders and OneDrive folders.

Everything is planned read-only first. Changes run only against an approved plan digest, and they are journaled so
they can be rolled back.

The toolkit is general purpose: it carries no tenant, application or connector specifics. The LiZ connector is one
consumer; its installer integrates through [docs/integration-contract.md](docs/integration-contract.md).

## Safety model

- **Read-only by default.** Discovery, validation, planning, drift detection and export never write. A module-wide
  write gate refuses any non-GET Graph request outside an authorized apply.
- **Approval is bound to a digest.** Apply re-plans and refuses if the plan's digest differs from the approved one.
- **Each tier needs its own switch.** `-AllowAdminConsent`, `-AllowPermissionGrant` and `-AllowBeta` gate their
  tiers. Destructive actions exist only in rollback plans, which need `-AllowDestructive`.
- **Fail closed.** A wrong tenant, a missing permission, or a permission set that cannot be read (`NOT CHECKED`)
  stops the run before any write.
- **Brownfield changes are additive.** Nothing undeclared is removed or lowered; differences are reported as drift.
  Applications are adopted by `appId` or management tag, never by display name.
- **No secrets.** Discovery output, plans and journals carry credential metadata only: no tokens, no credential
  values, no service response text.

## Quick start

```powershell
./scripts/Invoke-M365Setup.ps1 -Mode Validate -ConfigurationPath ./examples/greenfield.example.json
./scripts/Invoke-M365Setup.ps1 -Mode Plan -ConfigurationPath ./config/<tenant>.json -Connect -OutputPath ./evidence/plan.json
```

See [docs/runbooks.md](docs/runbooks.md) for the greenfield, brownfield, OneDrive, rollback and read-only
validation procedures. Consumers without a package feed use the local package
(`scripts/Build-M365ProvisioningPackage.ps1`, see [docs/integration-contract.md](docs/integration-contract.md) §10).

## Capability status (0.7.0)

Every row is TESTED offline against a fake Graph router. Against a real tenant, only read-only discovery has run:
two partial 0.5.0 runs on 2026-12-09, with 42 PASS rows each, site configuration BLOCKED and no write. 0.6.0 has
not run live, and no mutation has run live anywhere (see [docs/b1-tenant-validation.md](docs/b1-tenant-validation.md)).

**Repository visibility.** The GitHub repository `ofayese/m365-provisioning-toolkit` is **public**. Licensing is
described under [License](#license) at the end of this file.

| Capability | Status |
| --- | --- |
| Tenant discovery and binding | Implemented |
| Requested versus granted permission comparison | Implemented (0.2.0) |
| Read-only validation run over an approved scope, with a zero-write request audit | Implemented (0.2.0) |
| Library folder and OneDrive folder discovery, with application grants | Implemented |
| Application create, adopt and additive update (redirect URIs, required permissions, tag) | Implemented |
| Admin consent: application (app role assignments) and delegated (AllPrincipals grants) | Implemented |
| Selected grants on sites, libraries, folders and OneDrive folders (create, raise, drift) | Implemented; list and driveItem request bodies corrected in 0.2.0 |
| Grant read-back after create or raise, and revocation check after rollback | Implemented (0.3.0) |
| Pre-grant warnings: missing covering Selected consent, inheritance break | Implemented (0.3.0) |
| Sanitized, caller-dependent permission summary on folders | Implemented (0.3.0) |
| Per-item validation dispositions (PASS, FAIL, BLOCKED, NOT CHECKED, UNSUPPORTED, INCONCLUSIVE) | Implemented (0.4.0) |
| Recovery after a partial apply: stale approval refused, re-plan only what is left | Tested (0.4.0) |
| Validation gated on the scopes actually in the access token (no request without the permission) | Implemented (0.5.0) |
| Approved-identity comparison and per-item pending identifiers; `validationComplete` | Implemented (0.5.0) |
| One endpoint-level read-permission map for preflight and execution (`Get-M365ReadCapability`); permission write classification | Implemented (0.6.0) |
| Partial export and `Partial` plans that Apply refuses; drive-derived site identity; coverage record | Implemented (0.6.0); first live run partial (see `docs/b1-tenant-validation.md`) |
| StrictMode-safe entry scripts; `verificationSummary` and `VerificationInconclusive` in journals | Implemented (0.6.0, audit) |
| StrictMode inside the module; unconfirmed writes exit 8 (`AppliedUnverified`, contract 2.0, envelope schema 2.0; 1.0 kept) | Implemented (0.7.0) |
| Ownership records; export as `ExternallyManaged`; management tags on existing resources only via `AdoptApplication` with `-AllowAdoption` | Implemented (0.7.0), tested offline |
| Live mutation testing | Not performed: no operational-tenant mutation is authorized |
| Microsoft 365 group site; communication site or team site without a group (Graph beta) | Implemented |
| Libraries, columns (text, choice, dateTime, boolean, number), folders | Implemented |
| Configuration export (brownfield), drift detection, journal-based rollback | Implemented |
| Credential expiry reporting | Implemented (metadata only) |
| Certificate and secret rotation | Not implemented: rotate outside the toolkit (runbook E) |
| Site navigation, content types, SharePoint group/user permissions, group membership | Not implemented |
| OneDrive provisioning | Not possible through Graph: reported as Blocked with the resolution |

## Development

```powershell
pwsh -NoProfile -File tests/Invoke-CiPesterValidation.ps1 -PesterVersion 6.2.0   # also 5.7.1
pwsh -NoProfile -File tests/Invoke-CiAnalyzerGate.ps1                              # PSScriptAnalyzer 1.25.0
```

The tests run offline against a fake Graph router: a request with no route fails the test. Shims stop the real
Graph commands from running. Fitness tests enforce the structural rules: one transport, no sign-in in the module,
no tenant-specific GUIDs, no credential material, and the defect classes recorded in `docs/gate-report.md`.

Provenance of the code adapted from `m365-collaboration-automation` is recorded in [PROVENANCE.md](PROVENANCE.md).

## License

Licensed under the [Apache License, Version 2.0](LICENSE) (SPDX `Apache-2.0`), from 2026-12-10 and version 0.7.0
onward, except the portions adapted from `itechdc/m365-collaboration-automation`. Those keep their existing notice
"(c) ITECH Development Charities. All rights reserved." and are redistributed under their author's authorization; they
are not relicensed under Apache-2.0 until the owner confirms who legally holds their rights ([NOTICE](NOTICE),
[PROVENANCE.md](PROVENANCE.md)). Packages built while that is open are internal candidates, not public releases. Dependencies such as PowerShell and the Microsoft Graph
PowerShell SDK are not included and keep their own terms ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
Portable packages built before this change (0.2.0 to 0.6.0) contain no license file.

Contributions: [CONTRIBUTING.md](CONTRIBUTING.md) (DCO sign-off). Vulnerabilities: [SECURITY.md](SECURITY.md).
