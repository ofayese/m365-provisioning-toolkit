# SPDX-License-Identifier: Apache-2.0
function Get-M365ApplicationState {
    <#
    .SYNOPSIS
    Read-only discovery of one Entra application: registration, service principal, app role assignments,
    delegated grants and credential lifecycle (metadata only; secrets, hints and key material are never read).
    .OUTPUTS
    The snapshot, or $null when no application matches.
    #>
    [CmdletBinding(DefaultParameterSetName = 'AppId')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'AppId')][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$AppId,
        [Parameter(Mandatory, ParameterSetName = 'Key')][ValidatePattern('^[a-z0-9][a-z0-9-]{0,62}$')][string]$Key,
        [Parameter(Mandatory, ParameterSetName = 'DisplayName')][string]$DisplayName,
        [ValidateRange(1, 365)][int]$CredentialWarningDays = 30
    )
    switch ($PSCmdlet.ParameterSetName) {
        'AppId' { Get-M365TkApplicationSnapshot -AppId $AppId -CredentialWarningDays $CredentialWarningDays }
        'Key' { Get-M365TkApplicationSnapshot -Tag (Get-M365TkTag -Key $Key) -CredentialWarningDays $CredentialWarningDays }
        'DisplayName' { Get-M365TkApplicationSnapshot -DisplayName $DisplayName -CredentialWarningDays $CredentialWarningDays }
    }
}

function Get-M365SiteState {
    <#
    .SYNOPSIS
    Read-only discovery of one SharePoint site: document libraries (with drive IDs and custom columns) and
    application (Selected-scope) grants on the site and each library.
    .DESCRIPTION
    Permission listings need Sites.FullControl.All. When the session cannot read them, 'applicationGrants' is
    $null and 'notChecked' says so; absence of evidence is never reported as "no grants".
    -FolderPath takes '<library name>/<folder path>' entries. Each is reported under 'folders' with its item ID and
    application grants, or with exists = $false when the library or folder is absent.
    .OUTPUTS
    The state, or $null when no site exists at the URL.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^https://[^/]+/(sites|teams)/[^/]+/?$')][string]$Url,
        [ValidatePattern('^[^/]+/.+$')][string[]]$FolderPath = @()
    )

    $site = Get-M365TkSiteByUrl -Url $Url
    if (-not $site) { return $null }
    $notChecked = [Collections.Generic.List[string]]::new()
    $readGrants = {
        param($Uri, $Label)
        try { @(Get-M365TkApplicationPermission -PermissionsUri $Uri | ForEach-Object { [pscustomobject][ordered]@{ permissionId = $_.Id; appId = $_.AppId; displayName = $_.DisplayName; roles = $_.Roles } }) }
        catch {
            if ($_.Exception.Data['Classification'] -ne 'Authorization') { throw }
            $notChecked.Add("Application grants on $Label were not readable (Authorization).")
            $null
        }
    }
    $lists = @(Invoke-M365TkGraphRequest -Uri "v1.0/sites/$($site.id)/lists?`$select=id,displayName,name,list" -All |
            Where-Object { "$(Get-M365TkMember $_ 'list', 'template')" -eq 'documentLibrary' -and -not (Get-M365TkMember $_ 'list', 'hidden') } | Sort-Object { "$(Get-M365TkMember $_ 'displayName')" })
    $libraries = foreach ($list in $lists) {
        $drive = Invoke-M365TkGraphRequest -Uri "v1.0/sites/$($site.id)/lists/$($list.id)/drive?`$select=id"
        $columns = @(Invoke-M365TkGraphRequest -Uri "v1.0/sites/$($site.id)/lists/$($list.id)/columns" -All |
                Where-Object { "$(Get-M365TkMember $_ 'columnGroup')" -eq 'Custom Columns' -and -not (Get-M365TkMember $_ 'readOnly') } |
                ForEach-Object { [pscustomobject][ordered]@{ name = "$(Get-M365TkMember $_ 'name')"; type = Get-M365TkColumnType -Column $_; choices = @(Get-M365TkMember $_ 'choice', 'choices' | Where-Object { $_ }) } } | Sort-Object name)
        [pscustomobject][ordered]@{
            name              = "$(Get-M365TkMember $list 'displayName')"
            listId            = "$($list.id)"
            driveId           = "$($drive.id)"
            columns           = $columns
            applicationGrants = & $readGrants "v1.0/sites/$($site.id)/lists/$($list.id)/permissions" "library '$(Get-M365TkMember $list 'displayName')'"
        }
    }
    $folders = foreach ($entry in $FolderPath) {
        $libraryName, $path = $entry -split '/', 2
        $library = @($libraries | Where-Object name -eq $libraryName) | Select-Object -First 1
        $state = if ($library) { Get-M365TkDriveFolderState -DriveId $library.driveId -FolderPath $path } else { $null }
        [pscustomobject][ordered]@{
            library = $libraryName; libraryExists = [bool]$library; path = $path; exists = [bool]$state
            itemId = $(if ($state) { $state.itemId } else { $null }); isFolder = $(if ($state) { $state.isFolder } else { $null })
            applicationGrants = $(if ($state) { $state.applicationGrants } else { $null }); permissionSummary = $(if ($state) { $state.permissionSummary } else { $null }); notChecked = $(if ($state) { $state.notChecked } else { $null })
        }
    }
    [pscustomobject][ordered]@{
        id                = "$($site.id)"
        webUrl            = "$(Get-M365TkMember $site 'webUrl')"
        displayName       = "$(Get-M365TkMember $site 'displayName')"
        applicationGrants = & $readGrants "v1.0/sites/$($site.id)/permissions" 'the site'
        libraries         = @($libraries)
        folders           = @($folders)
        notChecked        = $notChecked.ToArray()
    }
}

function Get-M365OneDriveFolderState {
    <#
    .SYNOPSIS
    Read-only discovery of a user's OneDrive and, optionally, one folder and its application grants.
    .OUTPUTS
    State with provisioned = $false when Graph returns 404 for the user's drive; folder = $null when the folder is
    absent. A 404 also comes back when a delegated session cannot see that user's OneDrive (the signed-in
    administrator is not one of its site collection administrators), so 'note' says that provisioned = $false is
    not proof of absence. An Authorization failure throws.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[^@\s]+@[^@\s]+$')][string]$UserPrincipalName,
        [string]$FolderPath,
        # (0.6.0) The drive ID this user's OneDrive already resolved to in the same run. When given, the drive is not
        # read again; only the folder is read.
        [ValidatePattern('^[A-Za-z0-9!_-]+$')][string]$DriveId
    )
    $drive = if ($DriveId) { [pscustomobject]@{ id = $DriveId; driveType = 'business' } }
    else { Get-M365TkGraphResource -Uri "v1.0/users/$([uri]::EscapeDataString($UserPrincipalName))/drive?`$select=id,driveType" }
    if (-not $drive) {
        return [pscustomobject][ordered]@{
            userPrincipalName = $UserPrincipalName; provisioned = $false; driveId = $null; folder = $null
            note = 'Graph returned 404 for this OneDrive: it is not provisioned, or this session cannot see it. Confirm in the SharePoint admin center before treating it as absent.'
        }
    }
    $folder = if ($FolderPath) { Get-M365TkDriveFolderState -DriveId "$($drive.id)" -FolderPath $FolderPath } else { $null }
    [pscustomobject][ordered]@{ userPrincipalName = $UserPrincipalName; provisioned = $true; driveId = "$($drive.id)"; driveType = "$(Get-M365TkMember $drive 'driveType')"; folder = $folder }
}

function Get-M365DriveState {
    <#
    .SYNOPSIS
    (0.5.0) Read-only discovery of one drive by its ID and, optionally, approved folders in it with their grants.
    .DESCRIPTION
    Reads GET drives/{id} (id, name, driveType, sharepointIds). For a SharePoint document library, 'name' is the library display
    name, so an approved drive ID resolves the name without guessing it. -FolderPath entries are paths relative to the
    drive root; each is reported with exists = $false when not found (not proof of absence for other callers).
    Folder contents are never listed.
    .OUTPUTS
    The state, or $null when Graph returns 404 for the drive (absent, or not visible to this session).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # Drive IDs are URL-safe as issued ('b!' plus base64url, or hex); anything else is refused, so the ID goes
        # into the path unescaped, as Graph returns and accepts it.
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9!_-]+$')][string]$DriveId,
        [string[]]$FolderPath = @()
    )
    $drive = Get-M365TkGraphResource -Uri "v1.0/drives/$DriveId`?`$select=id,name,driveType,sharepointIds"
    if (-not $drive) { return $null }
    # (0.6.0) The site this drive belongs to, from its sharepointIds (Graph site ID: {hostname},{siteId},{webId}).
    # Drive-derived identity only: it does not read the site, its lists or its configuration.
    $site = $null
    $ids = Get-M365TkMember $drive 'sharepointIds'
    $idSite = Get-M365TkMember $ids 'siteId'; $idWeb = Get-M365TkMember $ids 'webId'; $idUrl = Get-M365TkMember $ids 'siteUrl'
    if ($ids -and $idSite -and $idWeb -and $idUrl) {
        $site = [pscustomobject][ordered]@{ siteId = '{0},{1},{2}' -f ([uri]"$idUrl").Host, $idSite, $idWeb; siteUrl = "$idUrl"; source = 'drive.sharepointIds' }
    }
    $folders = foreach ($path in @($FolderPath | Where-Object { $_ })) {
        $state = Get-M365TkDriveFolderState -DriveId "$($drive.id)" -FolderPath $path
        [pscustomobject][ordered]@{
            path = $path; exists = [bool]$state; itemId = $(if ($state) { $state.itemId } else { $null }); isFolder = $(if ($state) { $state.isFolder } else { $null })
            applicationGrants = $(if ($state) { $state.applicationGrants } else { $null }); permissionSummary = $(if ($state) { $state.permissionSummary } else { $null }); notChecked = $(if ($state) { $state.notChecked } else { $null })
        }
    }
    [pscustomobject][ordered]@{ driveId = "$($drive.id)"; name = "$(Get-M365TkMember $drive 'name')"; driveType = "$(Get-M365TkMember $drive 'driveType')"; site = $site; folders = @($folders) }
}
