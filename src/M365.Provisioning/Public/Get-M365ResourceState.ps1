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
    .OUTPUTS
    The state, or $null when no site exists at the URL.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][ValidatePattern('^https://[^/]+/(sites|teams)/[^/]+/?$')][string]$Url)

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
            Where-Object { "$($_.list.template)" -eq 'documentLibrary' -and -not $_.list.hidden } | Sort-Object { "$($_.displayName)" })
    $libraries = foreach ($list in $lists) {
        $drive = Invoke-M365TkGraphRequest -Uri "v1.0/sites/$($site.id)/lists/$($list.id)/drive?`$select=id"
        $columns = @(Invoke-M365TkGraphRequest -Uri "v1.0/sites/$($site.id)/lists/$($list.id)/columns" -All |
                Where-Object { "$($_.columnGroup)" -eq 'Custom Columns' -and -not $_.readOnly } |
                ForEach-Object { [pscustomobject][ordered]@{ name = "$($_.name)"; type = Get-M365TkColumnType -Column $_; choices = @($_.choice.choices | Where-Object { $_ }) } } | Sort-Object name)
        [pscustomobject][ordered]@{
            name              = "$($list.displayName)"
            listId            = "$($list.id)"
            driveId           = "$($drive.id)"
            columns           = $columns
            applicationGrants = & $readGrants "v1.0/sites/$($site.id)/lists/$($list.id)/permissions" "library '$($list.displayName)'"
        }
    }
    [pscustomobject][ordered]@{
        id                = "$($site.id)"
        webUrl            = "$($site.webUrl)"
        displayName       = "$($site.displayName)"
        applicationGrants = & $readGrants "v1.0/sites/$($site.id)/permissions" 'the site'
        libraries         = @($libraries)
        notChecked        = $notChecked.ToArray()
    }
}

function Get-M365OneDriveFolderState {
    <#
    .SYNOPSIS
    Read-only discovery of a user's OneDrive and, optionally, one folder and its application grants.
    .OUTPUTS
    State with provisioned = $false when the user has no OneDrive; folder = $null when the folder is absent.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[^@\s]+@[^@\s]+$')][string]$UserPrincipalName,
        [string]$FolderPath
    )
    $drive = Get-M365TkGraphResource -Uri "v1.0/users/$([uri]::EscapeDataString($UserPrincipalName))/drive?`$select=id,driveType,webUrl"
    if (-not $drive) { return [pscustomobject][ordered]@{ userPrincipalName = $UserPrincipalName; provisioned = $false; driveId = $null; folder = $null } }
    $folder = $null
    if ($FolderPath) {
        $item = Get-M365TkGraphResource -Uri "v1.0/drives/$($drive.id)/root:/$(ConvertTo-M365TkPathSegment $FolderPath)?`$select=id,name,folder,webUrl"
        if ($item) {
            $grants = $null
            $note = $null
            try { $grants = @(Get-M365TkApplicationPermission -PermissionsUri "v1.0/drives/$($drive.id)/items/$($item.id)/permissions" | ForEach-Object { [pscustomobject][ordered]@{ permissionId = $_.Id; appId = $_.AppId; displayName = $_.DisplayName; roles = $_.Roles } }) }
            catch {
                if ($_.Exception.Data['Classification'] -ne 'Authorization') { throw }
                $note = 'Application grants were not readable (Authorization).'
            }
            $folder = [pscustomobject][ordered]@{ path = $FolderPath; itemId = "$($item.id)"; isFolder = [bool]$item.folder; webUrl = "$($item.webUrl)"; applicationGrants = $grants; notChecked = $note }
        }
    }
    [pscustomobject][ordered]@{ userPrincipalName = $UserPrincipalName; provisioned = $true; driveId = "$($drive.id)"; driveType = "$($drive.driveType)"; folder = $folder }
}
