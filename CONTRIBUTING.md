# Contributing

Thank you for helping. This toolkit changes identity and access in Microsoft 365 tenants, so contributions are held
to its safety rules as much as to its style.

## License of contributions

The project is licensed under the Apache License, Version 2.0. Under section 5 of that license, any contribution you
intentionally submit is licensed under the same terms, without additional conditions (inbound = outbound).

**Developer Certificate of Origin.** Every commit must be signed off (`git commit -s`), which adds
`Signed-off-by: Your Name <address>` and certifies the [Developer Certificate of Origin 1.1](https://developercertificate.org/):
that you wrote the change, or otherwise have the right to submit it under the project license.

The project uses the DCO, not a Contributor License Agreement. A CLA (an assignment or broad license to the project
owner, signed once) would allow relicensing later, but it needs a signed legal document and a process to track it,
which this single-maintainer project does not have. The DCO with Apache-2.0 section 5 gives the project what it
needs: a per-commit statement of origin and the Apache license grant, including its patent grant. This can be
revisited if the project ever needs to relicense.

If a change contains code you did not write, say where it comes from and under which license, in the pull request
and in `THIRD_PARTY_NOTICES.md`. Code under a license incompatible with Apache-2.0 is not accepted. If you used an AI
assistant, you remain responsible for the origin of what you submit.

Every PowerShell source file starts with `# SPDX-License-Identifier: Apache-2.0`. Keep existing copyright and
attribution lines (the ITECH-derived files also carry `Portions Copyright (c) ITECH Development Charities`). Do not
copy the license text into files; `LICENSE` is authoritative.

## AI-assisted development (approved by the owner, 2026-12-10)

This toolkit is developed with AI assistance, directed by its human owner. That is permitted on these terms:

- Humans define the requirements and the architecture, review every change, and accept it before it is merged.
- Changes pass the automated gates (both Pester versions, PSScriptAnalyzer, the fitness tests) before acceptance.
- New dependencies get a provenance and license review (`THIRD_PARTY_NOTICES.md`).
- The human maintainers are accountable for the published source, its security and its licensing compliance.
- Third-party attribution and notices are preserved.
- License grants extend only to rights actually held or legitimately authorized.
- No AI agent is named as an author or copyright holder. No blanket copyright claim is made over purely AI-generated
  material, whatever the applicable law provides; the project license applies to the extent rights exist.

## Never commit tenant data

The repository is public. Do not commit or paste into issues or pull requests:

- tenant, application, user, site, drive or item identifiers, sharing links or verified domains of real tenants;
- raw Microsoft Graph responses, journals, plans or validation records from a real tenant (`evidence/` is ignored
  for this reason);
- real configuration files (`config/*.json` other than the shipped examples), credentials, tokens or certificates;
- employee or other personal information.

Use the synthetic identifiers in `tests/TestHarness.ps1` and the `contoso` examples.

## Before you open a pull request

1. Tests: `pwsh -File tests/Invoke-CiPesterValidation.ps1 -PesterVersion 5.7.1` passes (and 6.2.0 if you have it).
2. Analyzer: `pwsh -File tests/Invoke-CiAnalyzerGate.ps1` reports `New: 0`. Do not add findings to the accepted
   baseline to make it pass.
3. Behavior is tested, including the failure path. A change to a write path also shows that it is refused without
   the matching approval switch and digest.
4. A change to anything listed in `docs/integration-contract.md` is recorded in `CHANGELOG.md`. A breaking change
   raises the contract's major version.
5. No live tenant run is part of a contribution. Live validation happens only under the owner's separate approval.

## Reporting security issues

Do not open a public issue for a vulnerability. See `SECURITY.md`.
