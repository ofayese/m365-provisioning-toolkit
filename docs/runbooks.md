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
prints credential values. Rotation (`addKey` / `addPassword`) is not automated (0.2.0): rotate in the Entra admin
center or with your secret-management process, then plan again to confirm the warning is gone.

## F. Read-only validation of an approved scope

Use this before any apply in a tenant the toolkit has not touched yet. It reads, exports and plans; it changes
nothing. The full procedure, permissions and consent cautions are in `docs/b1-tenant-validation.md`.

1. Copy `examples/validation-scope.example.json` to `config/<name>.json` (ignored by Git). List only the
   owner-approved tenant, application IDs, site URLs, library folders (`<library>/<path>`) and OneDrive folders,
   and fill in `approval`.
2. Sign in yourself, in a new PowerShell 7 session, with read scopes only and no token cache on disk:
   ```powershell
   Connect-MgGraph -TenantId <tenant-id> -ContextScope Process -NoWelcome `
       -Scopes User.Read, Application.Read.All, Directory.Read.All, Sites.Read.All, Files.Read.All
   ```
   If the sign-in asks for consent, cancel it: a consent prompt means a new grant, which needs its own approval.
3. Run:
   ```powershell
   ./scripts/Invoke-M365ReadOnlyValidation.ps1 -ScopePath ./config/<name>.json -OutputDirectory ./evidence/<run>
   ```
   Exit 0: everything was read. Exit 7: some reads failed (see `steps`). Exit 3: wrong tenant or not signed in; nothing
   else was read. Exit 1 with `MutationDetected`: stop and report it as an incident.
4. Check `validation.json`: `requestAudit.writesSent` and `writesRefused` must be 0. Then `Disconnect-MgGraph`.

