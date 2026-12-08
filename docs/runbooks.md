# Runbooks — M365.Provisioning

For Microsoft 365 administrators who prepare a tenant for an application or connector. Every step that changes the
tenant needs an explicit approval, and every approval is bound to a plan digest. Keep plans, journals and envelopes
under `evidence/`: it is ignored by Git, because these files name real tenants and resources.

Prerequisites: PowerShell 7.4 or later, `Microsoft.Graph.Authentication` 2.x, and an administrator who holds the
directory roles the plan needs.

## A. Greenfield: create an application, a site and scoped access

1. **Write the configuration.** Copy `examples/greenfield.example.json` to `config/<tenant>.json`. Replace the
   tenant ID, URLs, owners and keys.
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Validate -ConfigurationPath ./config/<tenant>.json
   ```
2. **See what permissions you will need.**
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Permissions -ConfigurationPath ./config/<tenant>.json
   ```
3. **Plan (read-only).**
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Plan -ConfigurationPath ./config/<tenant>.json -Connect -OutputPath ./evidence/plan.json
   ```
   Exit 4 means the plan has changes. Review `data.actions` by tier, and `data.findings`. Exit 5 means something
   blocks the plan: each Blocked finding has a `resolution`. Record `data.digest`.
4. **Approve.** The approver checks the plan's actions, the tiers involved (`AdminConsent`, `PermissionGrant`,
   beta) and the digest. Record who approved, when, and which digest.
5. **Apply.**
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Apply -ConfigurationPath ./config/<tenant>.json -Connect `
       -PlanDigest <digest> -Apply -AllowAdminConsent -AllowPermissionGrant -JournalPath ./evidence/journal.json
   ```
   - Pass only the switches that were approved. Without them the run stops with exit 6 and changes nothing.
   - If the tenant changed after the review, the digest no longer matches. The run stops with exit 6
     (`StalePlan`), and you plan and approve again.
   - A Microsoft 365 group site can take minutes to provision. The apply waits up to about three minutes.
     If the site is still not ready, the action fails as `SiteProvisioningPending` and the group's ID is recorded
     for rollback. Wait, then plan and apply again: completed steps show as no change.
6. **Verify.** Run `-Mode Drift`. Exit 0 means the tenant matches the configuration.

## B. Brownfield: adopt what exists, then extend it

1. **Export** the existing application(s) and site(s). This step is read-only:
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Export -TenantId <tenant-id> -Connect `
       -ApplicationAppId <appId> -SiteUrl https://<tenant>.sharepoint.com/sites/<site> -OutputPath ./config/<tenant>.json
   ```
   The export is validated before it is written. Every resource has `adoption: AdoptExisting`.
2. **Plan the export unchanged.** Each adopted application normally shows one `UpdateApplication` action, which
   adds the management tag `m365prov:key:<key>`. Nothing else should change. If anything else appears, stop and
   investigate before going further.
3. **Edit the desired state.** You can add a library, a folder, a grant or a permission. Changes are additive:
   - Permissions the configuration does not declare are reported as Drift. They are never removed.
   - Grants higher than desired are reported as Drift. They are never lowered.
   - Column type differences are reported as Drift. They are never changed.
   - An application is never adopted by display name alone. A same-named, untagged application blocks the plan,
     so adopt it explicitly by `appId`.
4. Plan, approve, apply and verify, as in A.3–A.6.

## C. OneDrive folder access for an application

1. The user's OneDrive must already exist: a plan reports a missing OneDrive as Blocked. Graph cannot provision
   one. Either have the user sign in once, or pre-provision it with `Request-SPOPersonalSite`.
2. Declare the folder under `oneDrive[]`. Set `createMissingFolders` to `true` only if the toolkit may create the
   folder. Add `applicationGrants` with the least role needed (`read` or `write`).
3. Plan, approve, then apply with `-AllowPermissionGrant`.
4. Check the result read-only:
   `Get-M365OneDriveFolderState -UserPrincipalName <upn> -FolderPath <path>`.

> A Selected grant on a folder (driveItem) is applied through the Graph `driveItem` permissions API. Microsoft
> documents application grants on items. Tenant results depend on the tenant's sharing settings; verify with step 4.

## D. Roll back an apply

1. **Derive the rollback plan.** This is offline and changes nothing:
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Rollback -JournalPath ./evidence/journal.json
   ```
   Exit 6 shows the plan: destructive actions in reverse order, `manual[]` steps, and the rollback digest.
2. **Approve the rollback digest.** Group deletes are soft deletes and can be restored for 30 days. Deleted
   applications can be restored for 30 days. List, column, permission and folder deletes are permanent.
3. **Apply.**
   ```powershell
   ./scripts/Invoke-M365Setup.ps1 -Mode Rollback -JournalPath ./evidence/journal.json -Connect `
       -PlanDigest <rollback-digest> -Apply -AllowDestructive
   ```
   - A folder that has gained content is not deleted. The entry is `Blocked` (`FolderNotEmpty`), and the rollback
     stops there.
   - The binding check runs against the journal's tenant before anything is touched.
4. Carry out the `manual[]` steps, for example deleting a site created through the beta endpoint in the
   SharePoint admin center.

## E. Credential hygiene

Plans report expiring or expired client secrets and certificates as Warning findings. The toolkit never reads or
prints credential values. Rotation (`addKey` / `addPassword`) is not automated (0.3.0): rotate in the Entra admin
center or with your secret-management process, then plan again to confirm the warning is gone.

## F. Read-only validation of an approved scope (authentication and validation procedure)

This is the single procedure for signing in and running a read-only validation. It covers the B1 decision
(Option B): the identified **operational** tenant, read-only, approved resources only. The same steps serve a test
tenant with `environment: Test`.

**Boundaries.** No new consent, no tenant change, no grant, no apply. The owner signs in and completes MFA; no one
else and no script does. If anything below would change the tenant, stop instead.

**Roles.** The owner approves the scope, signs in, runs steps 3–6 and keeps the evidence. The toolkit owner-agent
prepares the scope file and reads the evidence afterwards. It never signs in.

### F0. Local checks (no tenant contact)

```powershell
Set-Location D:\src\Projects\m365-provisioning-toolkit
git status --short; git log -1 --format=%H        # clean tree; note the commit
(Import-PowerShellDataFile .\src\M365.Provisioning\M365.Provisioning.psd1).ModuleVersion
Get-Module -ListAvailable Microsoft.Graph.Authentication | Select-Object Version   # 2.41.2 tested
```

### F1. Consent check in the browser (read-only)

Entra admin center → Enterprise applications → *Microsoft Graph Command Line Tools* → Permissions. Note which of
these delegated scopes are already granted, by admin consent or by your own user consent:

| Scope | Needed for | If not already granted |
|---|---|---|
| `User.Read` | Sign-in; tenant binding | Do not run |
| `Application.Read.All` | Applications, service principals, requested versus granted | Leave out; those steps fail (exit 7) |
| `Directory.Read.All` | Delegated grants, permission names | Leave out; the permission comparison is incomplete |
| `Sites.Read.All` | Sites, libraries, library folders | Leave out; site steps fail |
| `Files.Read.All` | Library and OneDrive folders and their permissions | Leave out; folder and OneDrive steps fail |

Do not add `Sites.FullControl.All`. Without it, application grants on sites and libraries are reported as
`NOT CHECKED`, never as "none". Folder permissions are read with `Files.Read.All`.

If the application is not listed at all, the first sign-in would register it in the tenant. That is a tenant
change: stop and decide first.

### F2. Complete the approved scope

Edit `config\b1-scope.json` (ignored by Git; prepared with placeholders that fail validation on purpose). Replace
every `REPLACE` value: the tenant ID, one verified domain, `approvedBy`, `approvedUtc` (for example
`2026-12-09T09:00:00Z`), and only the approved application client IDs, site URLs, `<library>/<path>` folders and
OneDrive owners with folders. Delete any entry type that is not approved. Keep `environment: OperationalReadOnly`
and the `reference`. Then validate it locally:

```powershell
Test-Json -Json (Get-Content .\config\b1-scope.json -Raw) `
    -SchemaFile .\src\M365.Provisioning\schemas\m365-provisioning.validation-scope.v1.schema.json   # must be True
```

### F3. Sign in (owner, interactive, MFA)

Open a new window so that the token lives only in this process and no cache is written to disk:

```powershell
pwsh -NoProfile
Set-Location D:\src\Projects\m365-provisioning-toolkit
Import-Module Microsoft.Graph.Authentication -RequiredVersion 2.41.2
Connect-MgGraph -TenantId <tenant-id> -ContextScope Process -NoWelcome `
    -Scopes User.Read, Application.Read.All, Directory.Read.All, Sites.Read.All, Files.Read.All
```

Leave out any scope F1 showed as not granted. **If a consent prompt appears, cancel it**, note which scope it asked
for, and stop: accepting it would create a permission grant. Then check, on screen only:
`(Get-MgContext).TenantId` is the approved tenant, and `(Get-MgContext).Scopes` lists nothing beyond the requested
scopes.

### F4. Run the validation (same window)

```powershell
.\scripts\Invoke-M365ReadOnlyValidation.ps1 -ScopePath .\config\b1-scope.json -OutputDirectory .\evidence\b1-<yyyymmdd>
$LASTEXITCODE
```

| Exit | Meaning | Action |
|---|---|---|
| 0 | Every step read successfully | Continue |
| 7 | Some reads failed (usually Authorization); the others completed | Continue; the failures are findings |
| 2 | The scope file is invalid; nothing was contacted | Fix F2 |
| 3 | Wrong tenant or no session; nothing beyond the organization record was read | Stop; check F3 |
| 1 with `MutationDetected` | A write was sent or refused | **Stop.** Report it as an incident; do not rerun |

The run binds to the tenant first, then reads only the scope. It writes `validation.json`, `requests.json` and,
with `exportAndPlan`, `export.json` and `plan.json`. The plan shows what an apply *would* do; nothing applies it.

### F5. Check before disconnecting

```powershell
$v = Get-Content .\evidence\b1-<yyyymmdd>\validation.json -Raw | ConvertFrom-Json
$v.status; $v.requestAudit.writesSent; $v.requestAudit.writesRefused     # both counts must be 0
$v.tenantBinding | Format-Table check, status
$v.steps | Format-Table step, status, classification
```

### F6. Sign out

`Disconnect-MgGraph`, then close the window.

### F7. Hand back

The files under `evidence\b1-<yyyymmdd>\` name the tenant, users and resources. They stay on this machine (Git ignores
`evidence/`). Tell the toolkit owner-agent the folder name; it reads the files locally and reports only sanitized
results: statuses, exit code, counts and the `permissionSummary` of each folder. It reports no IDs, URLs or user
names. Do not paste the files into a chat or a ticket.

**Caller-dependent visibility.** A folder's `permissionSummary` is the administrator's view. To compare it with the
runtime identity's view (for LiZ, Akole's runtime probe), the runtime side reports the same counts. A difference is
a finding to investigate, not proof of either view (contract §11).
