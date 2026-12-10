# Gate report — M365.Provisioning foundation (0.1.0)

Machine record: [gate-record.json](gate-record.json). Provenance: [../PROVENANCE.md](../PROVENANCE.md).

## State before

- `m365-collaboration-automation` at `1b1bca4` provided PnP-based workspace provisioning and validation helpers.
  It had no Entra application lifecycle, no consent, no Selected-scope grants, no OneDrive folder authorization,
  no export and no rollback.
- No general-purpose provisioning toolkit existed, and no stable contract existed for the LiZ installer to call.

## Objective

Deliver a working, tested, general-purpose provisioning toolkit, covering priorities 1–12 of the directive, in an
isolated repository, without touching the source repository, the LiZ environment or any Microsoft 365 tenant.

## Scope

- **Included:** `D:\src\Projects\m365-provisioning-toolkit` (new repository); read-only inspection of
  `D:\src\Projects\m365-collaboration-automation`; Microsoft Learn documentation of the Graph APIs.
- **Excluded:** every Microsoft 365 tenant (no sign-in, no request), the LiZ connector and Akole's environment,
  remote Git operations, package publication, and `D:\src\hyperv` / `hyper-v`.

## Material state delta

1. A module, `M365.Provisioning` (14 public functions), and a script, `Invoke-M365Setup.ps1` (8 modes, exit codes
   0–7). They cover discovery, binding, application create/adopt/update, admin consent, Selected grants (site,
   library, folder, OneDrive folder), group, communication and team sites, libraries, columns, folders, export,
   drift, digest-bound apply and journal-based rollback.
2. Versioned contracts: the configuration schema 1.0, the envelope schema 1.0, the document kinds, and
   `docs/integration-contract.md` for Akole.
3. Runbooks for greenfield, brownfield, OneDrive and rollback (`docs/runbooks.md`).
4. An offline test suite: 89 tests across 8 files, including executable fitness functions for the structural rules.

## Evidence and tests

| Check | Result | Evidence state |
|---|---|---|
| Pester 5.7.1, full suite | 89/89 passed | TESTED |
| Pester 6.2.0, full suite | 89/89 passed | TESTED |
| Public exports vs manifest | 14/14 | TESTED |
| PSScriptAnalyzer 1.25.0 gate | PASS. 30 files, 0 errors, 0 new. 75 accepted warnings, all in test files. 10 suppressions, all justified | TESTED |
| Workspace guard (`D:\src\scripts\workspace_guard.py`) | PASS, no issues | TESTED |
| Source repository unchanged | `git status` clean, HEAD `1b1bca4` | VERIFIED (read-only check) |
| Behavior against a real tenant | Not run: no tenant access was authorized | NOT ESTABLISHED |

Failure paths covered by tests:
- stale digest;
- each missing tier switch;
- missing `-Apply`;
- `-WhatIf`;
- scope FAIL and NOT CHECKED;
- wrong tenant (plan and rollback);
- not connected;
- write outside an apply (POST, PATCH, DELETE);
- absolute and unresolved URIs;
- throttling with bounded retry;
- partial failure stopping with NotRun entries;
- adoption by display name;
- duplicate management tag;
- mailNickname collision;
- missing appId;
- folder gained content before rollback;
- invalid journal;
- invalid configuration (9 cases);
- unparseable JSON;
- secret and decoy leakage in plan, journal, discovery and state;
- envelope schema conformance and exit-code equality, in every script test.

## Defects found and fixed in this gate (root causes)

| # | Defect | Effect before the fix | Fix | Prevention |
|---|---|---|---|---|
| 1 | Paged reads returned `, $items.ToArray()`, so `@()` counted an empty result as one item | Every not-found lookup looked like a match: greenfield planning crashed | Stream the items | Fitness test; every greenfield test |
| 2 | A local `$site` overwrote the `$Site` parameter (PowerShell variables are case-insensitive) | A group-site configuration was planned as a beta site with no libraries | Renamed; 3 latent same-pattern names renamed too | AST fitness test (assignments and loop variables) |
| 3 | `ForEach-Object <member>` honors `-WhatIf` and returns nothing | `-WhatIf` reported `NoChanges` and skipped the tier checks (no write was possible, but the preview was false) | 10 uses converted to scriptblocks | AST fitness test, verified against a seeded sample |
| 4 | The journal file was skipped under `-WhatIf` (`Set-Content` honors it) | A preview left no record | Local journal writes exempt from WhatIf | WhatIf test asserts the journal exists |
| 5 | Export returned a single grant as an object, not an array | Brownfield export failed its own schema check (`ExportDefect`) | Results forced to arrays | Export → plan round-trip test (NoChanges) |
| 6 | Schema `$id` values named an organization domain | An organization-specific value in a general-purpose contract | Neutral URNs | — |

Lesson worth promoting (§69–70): *in PowerShell, a pipeline-shaped helper can silently change meaning under
preference variables (`-WhatIf`) or under unrolling (`@()` versus the comma operator). Test the empty, single-item
and `-WhatIf` cases of any collection-returning or ShouldProcess-reachable code.* It is enforced here by fitness
tests.

## Risk

| Risk | Status | Mitigation |
|---|---|---|
| Graph request and response shapes come from Microsoft Learn and are exercised only against the fake router | DISCOVERED, TESTED offline; COMPOSED_PENDING_INTEGRATION_VALIDATION | A read-only `Discover`/`Plan` against a test tenant first, then apply in a non-production tenant |
| Selected grants on lists and driveItems may be refused in some tenants (403); reports exist | DISCOVERED | Failure is classified and journaled; runbook C step 4 verifies |
| Site creation without a group uses Graph beta | DISCOVERED | Needs `-AllowBeta`; rollback is manual and listed |
| Group site provisioning can exceed the 3-minute wait | DISCOVERED | `SiteProvisioningPending`, group ID journaled, rerun converges |
| Delegated consent needs directory roles that the toolkit cannot pre-check | DISCOVERED | Graph refuses; classified failure; documented in the contract |

## Known exclusions (not implemented in 0.1.0)

- certificate and secret rotation (expiry is reported);
- SharePoint navigation;
- content types;
- SharePoint group and user permissions;
- Microsoft 365 group membership;
- OneDrive provisioning (not possible through Graph; reported as Blocked).

## Remaining blockers

- **B1. Tenant validation.** No real tenant has been touched. An owner must authorize a named test tenant and a
  session. Smallest resolving action: run `Discover` and `Plan` read-only against it.
- **B2. License.** Neither repository has a license. An owner decision is needed before any publication.
  *Update 2026-12-10:* redistribution of the ITECH-derived material is authorized by the owner (PROVENANCE); the
  license choice itself remains open. *Resolved 2026-12-10:* the owner applied Apache-2.0 (`LICENSE`, `NOTICE`,
  PROVENANCE). Residual: confirm the copyright holder named in `NOTICE`.
- **B3. Remote.** Nothing is pushed. Pushing to a remote, and choosing which remote, needs explicit approval.
  *Superseded 2026-12-09 (historical statement kept):* the branch was later pushed to the **public** repository
  `ofayese/m365-provisioning-toolkit`. The actual state and the conditional push authorization are in
  `docs/b1-tenant-validation.md` §9.

## Decision

Accept the foundation as a local candidate on branch `feature/foundation`: one reviewed local commit, not pushed.
It is TESTED offline, not VERIFIED against a tenant.

## Authorized next boundary

1. Owner review of the commit.
2. If authorized: read-only `Discover`/`Plan` in a test tenant (B1).
3. Akole consumes `docs/integration-contract.md` from the installer side.

Tenant mutation, push, publication and licensing each need a separate owner approval.
