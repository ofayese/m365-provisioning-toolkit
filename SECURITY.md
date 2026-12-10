# Security policy

## Supported versions

Only the latest version on the default branch receives fixes. Portable packages built from earlier revisions
(0.3.0 to 0.6.0) are not patched in place: a fix is delivered as a new version.

## Reporting a vulnerability

Report privately through GitHub: on the repository page, open **Security**, then **Report a vulnerability**. Private
vulnerability reporting is enabled for this repository. Please do not open a public issue, discussion or pull
request for a suspected vulnerability.

Include what you found, the version or commit, and steps to reproduce with synthetic data. **Do not send real tenant
identifiers, tokens, credentials, Graph responses or personal data**, even privately. If you cannot reproduce
without them, describe them instead.

You should receive an acknowledgment within 7 days. Fixes are coordinated with you before any public disclosure.

## What counts

In scope, for example:

- a write sent without its approval switch, matching plan digest or `-Apply`;
- a write sent during read-only discovery, export, planning, drift or validation;
- a tenant binding check that can be bypassed, so a run acts on the wrong tenant;
- tokens, credentials, service response text or identifiers that the documentation says are never written, appearing
  in output, journals, records or logs;
- a rollback that deletes something it did not create;
- a partial (incomplete-coverage) plan that can be applied.

Out of scope: weaknesses in Microsoft 365, Microsoft Graph or the Microsoft Graph PowerShell SDK themselves (report
those to Microsoft), and the permissions an administrator chooses to grant.

## Handling of evidence

The toolkit's own evidence files can contain tenant identifiers. They are written locally, ignored by Git, and must
never be attached to a report.
