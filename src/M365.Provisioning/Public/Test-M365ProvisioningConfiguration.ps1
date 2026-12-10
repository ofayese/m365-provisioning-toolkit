# SPDX-License-Identifier: Apache-2.0
function Test-M365ProvisioningConfiguration {
    <#
    .SYNOPSIS
    Validates a desired-state configuration offline: JSON Schema v1.0, then rules the schema cannot express.
    .DESCRIPTION
    Returns one check object per rule (check, status, message, value). Never contacts Microsoft 365.
    Any FAIL means the configuration must not be planned or applied.
    .EXAMPLE
    Test-M365ProvisioningConfiguration -Path .\config\tenant.json | Where-Object status -ne 'PASS'
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Json')][string]$Json
    )

    if ($PSCmdlet.ParameterSetName -eq 'Path') {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
            return New-M365TkCheck -Check 'Configuration.File' -Status FAIL -Message "Configuration file not found: $Path"
        }
        $Json = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    }

    $schemaFile = Join-Path $script:M365TkModuleRoot 'schemas/m365-provisioning.config.v1.schema.json'
    $schemaErrors = @()
    $schemaValid = $false
    try { $schemaValid = Test-Json -Json $Json -SchemaFile $schemaFile -ErrorVariable schemaErrors -ErrorAction SilentlyContinue }
    catch { $schemaErrors = @($_) }
    if (-not $schemaValid) {
        $messages = @($schemaErrors | ForEach-Object { "$($_.Exception.Message)".Trim() } | Where-Object { $_ } | Select-Object -First 20)
        if (-not $messages) { $messages = @('The document is not valid JSON or does not match schema version 1.0.') }
        return New-M365TkCheck -Check 'Configuration.Schema' -Status FAIL -Message ($messages -join ' | ')
    }
    New-M365TkCheck -Check 'Configuration.Schema' -Status PASS -Message 'The document matches configuration schema version 1.0.'

    $config = ConvertTo-M365TkNormalizedConfiguration -Configuration ($Json | ConvertFrom-Json -AsHashtable -Depth 50)
    $applications = @($config.applications | Where-Object { $_ })
    $sites = @($config.sites | Where-Object { $_ })
    $drives = @($config.oneDrive | Where-Object { $_ })
    $failures = [Collections.Generic.List[string]]::new()
    $warnings = [Collections.Generic.List[string]]::new()

    foreach ($set in @(@{ Name = 'applications'; Items = $applications }, @{ Name = 'sites'; Items = $sites }, @{ Name = 'oneDrive'; Items = $drives })) {
        $duplicates = @($set.Items | Group-Object { $_.key } | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
        if ($duplicates) { $failures.Add("Duplicate $($set.Name) key(s): $($duplicates -join ', ').") }
    }
    $duplicateUrls = @($sites | Group-Object { "$($_.url)".ToLowerInvariant() } | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
    if ($duplicateUrls) { $failures.Add("Duplicate site URL(s): $($duplicateUrls -join ', ').") }

    $appKeys = @($applications | ForEach-Object { $_.key })
    foreach ($app in $applications) {
        if ($app.adoption -in 'AdoptExisting', 'ExternallyManaged' -and -not $app.appId) { $failures.Add("Application '$($app.key)': $($app.adoption) requires appId.") }
        foreach ($access in @($app.requiredResourceAccess | Where-Object { $_ })) {
            if (-not @($access.delegated).Count -and -not @($access.application).Count) {
                $failures.Add("Application '$($app.key)': resource '$($access.resource)' lists no delegated or application permission.")
            }
        }
    }

    $grantSets = [Collections.Generic.List[object]]::new()
    foreach ($site in $sites) {
        $label = "Site '$($site.key)'"
        if ($site.adoption -eq 'CreateIfMissing' -and -not $site.create) { $failures.Add("${label}: CreateIfMissing requires a create block.") }
        if ($site.create) {
            $kind = $site.create.kind
            if ($kind -eq 'GroupTeamSite') {
                if (-not $site.create.mailNickname) { $failures.Add("${label}: GroupTeamSite requires create.mailNickname.") }
                elseif (($site.url -split '/')[-1] -ne $site.create.mailNickname) {
                    $warnings.Add("${label}: the URL's last segment differs from create.mailNickname; group sites are named from the mail nickname.")
                }
            }
            else {
                $warnings.Add("${label}: $kind creation uses the Microsoft Graph beta endpoint POST /sites and needs -AllowBeta to apply.")
                if ($site.create.mailNickname -or $site.create.visibility) { $failures.Add("${label}: mailNickname and visibility apply only to GroupTeamSite.") }
            }
        }
        $libraries = @($site.libraries | Where-Object { $_ })
        $dupLibraries = @($libraries | Group-Object { "$($_.name)".ToLowerInvariant() } | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
        if ($dupLibraries) { $failures.Add("${label}: duplicate library name(s): $($dupLibraries -join ', ').") }
        $grantSets.Add(@{ Label = $label; Grants = $site.applicationGrants })
        foreach ($library in $libraries) {
            $libLabel = "$label library '$($library.name)'"
            foreach ($column in @($library.columns | Where-Object { $_ })) {
                if ($column.type -eq 'choice' -and -not $column.choices) { $failures.Add("${libLabel}: choice column '$($column.name)' requires choices.") }
                if ($column.type -ne 'choice' -and $column.choices) { $failures.Add("${libLabel}: column '$($column.name)' has choices but is not a choice column.") }
            }
            $grantSets.Add(@{ Label = $libLabel; Grants = $library.applicationGrants })
            Test-M365TkFolderSet -Label $libLabel -Folders $library.folders -Failures $failures -GrantSets $grantSets
        }
    }
    foreach ($drive in $drives) {
        Test-M365TkFolderSet -Label "OneDrive '$($drive.key)'" -Folders $drive.folders -Failures $failures -GrantSets $grantSets
    }
    foreach ($set in $grantSets) {
        foreach ($grant in @($set.Grants | Where-Object { $_ })) {
            if ($grant.applicationKey -and $grant.applicationKey -notin $appKeys) {
                $failures.Add("$($set.Label): applicationGrants references unknown applicationKey '$($grant.applicationKey)'.")
            }
        }
    }

    if ($failures.Count) { New-M365TkCheck -Check 'Configuration.Semantics' -Status FAIL -Message ($failures -join ' ') -Value @($failures) }
    else { New-M365TkCheck -Check 'Configuration.Semantics' -Status PASS -Message 'Keys, references, adoption rules and column definitions are consistent.' }
    foreach ($warning in $warnings) { New-M365TkCheck -Check 'Configuration.Advisory' -Status WARNING -Message $warning }
}

function Test-M365TkFolderSet {
    param([string]$Label, $Folders, $Failures, $GrantSets)
    $folderList = @($Folders | Where-Object { $_ })
    $normalized = @($folderList | ForEach-Object { ($_.path.Trim('/') -replace '/+', '/').ToLowerInvariant() })
    $dups = @($normalized | Group-Object | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
    if ($dups) { $Failures.Add("${Label}: duplicate folder path(s): $($dups -join ', ').") }
    foreach ($folder in $folderList) {
        if (@($folder.path -split '/' | Where-Object { $_ -in '.', '..' }).Count) { $Failures.Add("${Label}: folder path '$($folder.path)' contains a relative segment.") }
        $GrantSets.Add(@{ Label = "$Label folder '$($folder.path)'"; Grants = $folder.applicationGrants })
    }
}
