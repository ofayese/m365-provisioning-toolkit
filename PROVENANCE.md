# Provenance

Source repository: `itechdc/m365-collaboration-automation` at commit
`1b1bca4da5dce5ae95ec8873cc0b6ed9d4c2f341` (`main`, local clone `D:\src\Projects\m365-collaboration-automation`).
The source was only read; it was not modified.

## Licensing

The source repository has no license file. This is a bounded finding (NOT_FOUND_IN_DECLARED_SCOPE): its root and
full file listing at the commit above. Both repositories belong to the same owner (itechdc), and reuse here is
internal to that owner. **This repository also carries no license.** Choosing one, or publishing the toolkit, is an
open owner decision. Until the owner decides, neither repository should be published or redistributed.

## Reused and adapted items

| Destination | Source (at 1b1bca4) | Source SHA-256 (first 16 hex) | Transformation |
|---|---|---|---|
| `src/M365.Provisioning/Private/Graph.ps1` (`Get-M365TkHttpStatus`, `Get-M365TkErrorClassification`, retry loop in `Invoke-M365TkGraphSingle`) | `src/M365.Collaboration/Private/Invoke-M365GraphRetry.ps1`, `Get-M365ErrorClassification.ps1` | `0a8e9172c93f67d0`, `b206f572597a9cb4` | Status parsing, fixed-word classification and bounded Retry-After retry kept. Added: only GETs retry 503/504, writes retry only 429; versioned relative URIs; paging bound; write gate; messages never carry service text. |
| `src/M365.Provisioning/Public/Test-M365TenantBinding.ps1` | `Private/Get-M365GraphTenantEvidence.ps1`, `Private/Test-M365TenantBinding.ps1` | `37be6cd6e3a60f58`, `857b9db335949ace` | Same binding checks (organization ID, session tenant, verified domain). Rewritten on the shared transport; public; returns check records. |
| `src/M365.Provisioning/Private/Common.ps1` (`New-M365TkCheck`) | `Private/New-M365ValidationResult.ps1` | `85b6b1e03db690b4` | Same parameters and status vocabulary; camelCase output properties for JSON. |
| `tests/Invoke-CiPesterValidation.ps1` | `tests/Invoke-CiPesterValidation.ps1` | `1601ea8f5d17ca16` | Module path changed; provenance line added. |
| `tests/Invoke-CiAnalyzerGate.ps1` | `tests/Invoke-CiAnalyzerGate.ps1` | `be5c89ba745a0fe9` | Unchanged except for the provenance line and LF line endings. |
| `.github/workflows/pester.yml` | `.github/workflows/pester.yml` | `42d902f1acf12b6c` | Unchanged except for the provenance line (pinned action SHAs kept). Not pushed. |
| `.gitignore` | `.gitignore` | `19de7a2e8d4aae6a` | Adapted: JSON configurations, journals and rollback journals are ignored. |

Full SHA-256 values are in `docs/gate-record.json`.

## Not reused, and why

The source's SharePoint provisioning uses PnP.PowerShell (`Invoke-M365WorkspaceDeployment`,
`Register-M365CollaborationPnPApp`) and its workspace and pilot model. This toolkit uses Microsoft Graph only, so
that one transport, one write gate and one permission model cover applications, consent, sites and grants. The PnP
paths were not copied. The source keeps them, and they are unchanged.

Nothing was taken from the LiZ connector or its environment.
