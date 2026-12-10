# Third-party notices and component inventory

The toolkit is licensed under the Apache License, Version 2.0 (`LICENSE`, `NOTICE`): the owner-controlled original
source and, from 0.7.1, the ITECH-derived portions, which remain Copyright (c) ITECH Development Charities and are
licensed under Apache-2.0 with its authorization (`PROVENANCE.md`). That license does not relicense any of the
dependencies below, which stay under their own terms. It does not relicense any of the
dependencies below, which stay under their own terms.

Inventory date: 2026-12-10. Terms are taken from each installed module's own manifest and license files on the
build machine, not assumed.

## 1. What the repository and the package contain

| Class | Items | Rights | Distributed in the package |
| --- | --- | --- | --- |
| Owner-controlled original source | Everything not listed in the next row: the module, schemas, scripts, tests, documentation and examples (written with AI assistance at the owner's direction) | The contributors (Git history); Apache-2.0 | Module, schemas, the two entry scripts, `docs/integration-contract.md`, `docs/runbooks.md`, examples |
| Owner-authorized ITECH-derived source | `Private/Graph.ps1` (status, classification, retry), `Public/Test-M365TenantBinding.ps1`, `Private/Common.ps1` (`New-M365TkCheck`), `tests/Invoke-CiPesterValidation.ps1`, `tests/Invoke-CiAnalyzerGate.ps1`, `.github/workflows/pester.yml`, `.gitignore` | Adapted from `itechdc/m365-collaboration-automation@1b1bca4`; Copyright (c) ITECH Development Charities; licensed under Apache-2.0 on its behalf by the owner (2026-12-10, `PROVENANCE.md`); historical notice "(c) ITECH Development Charities. All rights reserved." preserved in `NOTICE`. (The 0.7.0 internal candidate recorded them as `LicenseRef-ITECH-Authorized-Redistribution`; superseded.) | The three module files only |
| Third-party code copied in | None found. Microsoft Graph request shapes follow the published API reference as facts; no sample code is copied | - | - |

## 2. Dependencies (not bundled)

None of these is copied into the repository or the package. Whoever runs the toolkit installs them, under their own
terms.

| Component | Role | Version tested | Terms, as the installed component declares them |
| --- | --- | --- | --- |
| PowerShell | Runtime | 7.6.11 (7.4 or later required) | MIT (PowerShell project) |
| .NET runtime | Runtime of PowerShell | 10.0.16 | MIT (.NET project), shipped with PowerShell |
| Microsoft.Graph.Authentication | Run time: `Connect-MgGraph`, `Invoke-MgGraphRequest` | 2.41.2 | Manifest `LicenseUri`: https://aka.ms/devservicesagreement (Microsoft terms). No license file in the installed module. **Not** relicensed by this project; review its terms before ever bundling it |
| Pester | Tests only | 5.7.1, 6.2.0 | Apache-2.0 (manifest `LicenseUri`); 6.2.0 ships its own `ThirdPartyNotices.txt` |
| PSScriptAnalyzer | Analyzer gate only | 1.25.0 | MIT, Copyright (c) Microsoft Corporation (its `LICENSE` file); ships its own `ThirdPartyNotices.txt` |
| actions/checkout, actions/upload-artifact | CI workflow | Pinned commit SHAs | Their own licenses; referenced by SHA, not copied |

## 3. If this changes

Bundling any dependency (for example an offline installer that includes Microsoft.Graph.Authentication) needs a
fresh review of its terms first, and its notices added here and to `NOTICE` as its license requires.
