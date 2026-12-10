#requires -Version 7.4
<#
.SYNOPSIS
Builds a portable, locally consumable package of M365.Provisioning: one zip with the module, the scripts, the
schemas and the integration documents, plus a manifest of SHA-256 hashes. Publishes nothing.

.DESCRIPTION
The zip keeps the repository layout (src/M365.Provisioning, scripts, docs, examples), so the scripts run
unchanged after extraction. It is reproducible for the same source and .NET runtime: entries are sorted, carry a
fixed timestamp, and their bytes are copied unchanged. package-manifest.json (inside the zip) records the package
version, the source commit, whether the working tree was clean, and the hash and size of every file. A
<zip>.sha256 file is written next to the zip.

A package is built only from a clean Git working tree, so its content matches a commit. -AllowDirty builds anyway
and records sourceClean = false; do not hand such a package to a consumer.

Output goes to -OutputDirectory (default: ./artifacts, ignored by Git). Nothing is pushed, published or uploaded.

(0.7.0) An existing archive is never overwritten: archives are immutable evidence, so the build stops if the target
name exists. -Distribution InternalCandidate (the default) names the zip M365.Provisioning-<version>-internal.zip and
records distribution = InternalCandidate: use it while the rights in the ITECH-derived portions are unconfirmed
(NOTICE). Release is for a package cleared for distribution. The zip also carries sbom.spdx.json, an SPDX 2.3
software bill of materials generated from the same file list, with created = the commit time so it is reproducible.

.EXAMPLE
./scripts/Build-M365ProvisioningPackage.ps1
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingBrokenHashAlgorithms', '', Justification = 'SPDX 2.3 requires SHA1 file checksums and the SHA1 package verification code; SHA-256 is recorded alongside and is the integrity hash.')]
[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts'),
    [ValidateSet('InternalCandidate', 'Release')][string]$Distribution = 'InternalCandidate',
    [switch]$AllowDirty
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
$root = (Resolve-Path (Split-Path -Parent $PSScriptRoot)).Path
$manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $root 'src/M365.Provisioning/M365.Provisioning.psd1')
$version = "$($manifest.ModuleVersion)"

$commit = $null
$clean = $false
$committedUtc = '2000-01-01T00:00:00Z'
if (Get-Command git -ErrorAction SilentlyContinue) {
    $commit = (& git -C $root rev-parse HEAD 2>$null)
    $clean = $LASTEXITCODE -eq 0 -and -not (& git -C $root status --porcelain 2>$null)
    $unix = (& git -C $root show -s --format=%ct HEAD 2>$null)
    if ($unix) { $committedUtc = [DateTimeOffset]::FromUnixTimeSeconds([long]$unix).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }
}
if (-not $clean -and -not $AllowDirty) {
    throw 'The working tree is not clean (or is not a Git repository). Commit first, or pass -AllowDirty for a local-only build.'
}

$include = @(
    @{ Path = 'src/M365.Provisioning'; Recurse = $true }
    @{ Path = 'scripts/Invoke-M365Setup.ps1' }
    @{ Path = 'scripts/Invoke-M365ReadOnlyValidation.ps1' }
    @{ Path = 'docs/integration-contract.md' }
    @{ Path = 'docs/runbooks.md' }
    @{ Path = 'examples'; Recurse = $true }
    @{ Path = 'PROVENANCE.md' }
    @{ Path = 'CHANGELOG.md' }
    @{ Path = 'LICENSE' }
    @{ Path = 'NOTICE' }
    @{ Path = 'THIRD_PARTY_NOTICES.md' }
)
$files = foreach ($entry in $include) {
    $full = Join-Path $root $entry.Path
    if ($entry.Recurse) { Get-ChildItem -LiteralPath $full -Recurse -File } else { Get-Item -LiteralPath $full }
}
$records = @($files | ForEach-Object {
        $relative = [IO.Path]::GetRelativePath($root, $_.FullName).Replace('\', '/')
        [pscustomobject][ordered]@{ path = $relative; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(); sha1 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA1).Hash.ToLowerInvariant(); bytes = $_.Length; full = $_.FullName }
    })
# Ordinal order, so the entry order does not depend on the machine's culture.
$records = @([Linq.Enumerable]::OrderBy([object[]]$records, [Func[object, string]] { param($r) $r.path }, [StringComparer]::Ordinal))

# Licensing per file (NOTICE): the ITECH-derived portions are distributed under their author's authorization and are
# not relicensed under Apache-2.0 until their rights holder is confirmed.
$itechRef = 'LicenseRef-ITECH-Authorized-Redistribution'
$fileLicense = @{
    'src/M365.Provisioning/Public/Test-M365TenantBinding.ps1' = $itechRef
    'src/M365.Provisioning/Private/Graph.ps1'                 = "Apache-2.0 AND $itechRef"
    'src/M365.Provisioning/Private/Common.ps1'                = "Apache-2.0 AND $itechRef"
}
$packageLicense = "Apache-2.0 AND $itechRef"
$utf8 = [Text.UTF8Encoding]::new($false)

# SPDX 2.3 bill of materials. Deterministic: created is the commit time, and every value comes from the file list.
$namespace = "https://github.com/ofayese/m365-provisioning-toolkit/spdx/M365.Provisioning-$version-$commit"
$verificationCode = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData($utf8.GetBytes((@($records.sha1 | Sort-Object -CaseSensitive) -join '')))).ToLowerInvariant()
$sbom = [ordered]@{
    spdxVersion       = 'SPDX-2.3'
    dataLicense       = 'CC0-1.0'
    SPDXID            = 'SPDXRef-DOCUMENT'
    name              = "M365.Provisioning-$version"
    documentNamespace = $namespace
    creationInfo      = [ordered]@{ created = $committedUtc; creators = @('Tool: Build-M365ProvisioningPackage.ps1') }
    packages          = @(
        [ordered]@{
            SPDXID = 'SPDXRef-Package-M365.Provisioning'; name = 'M365.Provisioning'; versionInfo = $version
            downloadLocation = "git+https://github.com/ofayese/m365-provisioning-toolkit@$commit"; filesAnalyzed = $true
            packageVerificationCode = [ordered]@{ packageVerificationCodeValue = $verificationCode }
            licenseConcluded = $packageLicense; licenseDeclared = $packageLicense
            copyrightText = 'Copyright 2026 the M365.Provisioning contributors; ITECH-derived portions: (c) ITECH Development Charities. All rights reserved. (see NOTICE)'
            comment = "distribution: $Distribution; contract 2.0; envelope schema 2.0 (1.0 kept for historical envelopes)"
        }
        [ordered]@{
            SPDXID = 'SPDXRef-Package-PowerShell'; name = 'PowerShell'; versionInfo = '7.4 or later'; downloadLocation = 'https://github.com/PowerShell/PowerShell'
            filesAnalyzed = $false; licenseConcluded = 'NOASSERTION'; licenseDeclared = 'MIT'; copyrightText = 'NOASSERTION'
            comment = 'Runtime dependency, installed separately; not included.'
        }
        [ordered]@{
            SPDXID = 'SPDXRef-Package-Microsoft.Graph.Authentication'; name = 'Microsoft.Graph.Authentication'; versionInfo = '2.41.2'
            downloadLocation = 'https://www.powershellgallery.com/packages/Microsoft.Graph.Authentication/2.41.2'
            filesAnalyzed = $false; licenseConcluded = 'NOASSERTION'; licenseDeclared = 'NOASSERTION'; copyrightText = 'NOASSERTION'
            comment = 'Runtime dependency (version tested), installed separately; not included and not relicensed. Its manifest LicenseUri is https://aka.ms/devservicesagreement.'
        }
    )
    files             = @($records | ForEach-Object {
            $license = if ($fileLicense.ContainsKey($_.path)) { $fileLicense[$_.path] } else { 'Apache-2.0' }
            [ordered]@{
                SPDXID = 'SPDXRef-File-' + ($_.path -replace '[^A-Za-z0-9.-]', '-'); fileName = "./$($_.path)"
                checksums = @([ordered]@{ algorithm = 'SHA1'; checksumValue = $_.sha1 }, [ordered]@{ algorithm = 'SHA256'; checksumValue = $_.sha256 })
                licenseConcluded = $license; licenseInfoInFiles = @('NOASSERTION'); copyrightText = 'NOASSERTION'
            }
        })
    hasExtractedLicensingInfos = @([ordered]@{
            licenseId = $itechRef; name = 'ITECH-derived portions: authorized redistribution'
            extractedText = 'Preserved notice: (c) ITECH Development Charities. All rights reserved. Redistributed under the authorization given by their author on 2026-12-10; not licensed under Apache-2.0 until their rights holder is confirmed. See NOTICE and PROVENANCE.md.'
        })
    relationships     = @(
        @([ordered]@{ spdxElementId = 'SPDXRef-DOCUMENT'; relationshipType = 'DESCRIBES'; relatedSpdxElement = 'SPDXRef-Package-M365.Provisioning' })
        @($records | ForEach-Object { [ordered]@{ spdxElementId = 'SPDXRef-Package-M365.Provisioning'; relationshipType = 'CONTAINS'; relatedSpdxElement = 'SPDXRef-File-' + ($_.path -replace '[^A-Za-z0-9.-]', '-') } })
        @([ordered]@{ spdxElementId = 'SPDXRef-Package-M365.Provisioning'; relationshipType = 'DEPENDS_ON'; relatedSpdxElement = 'SPDXRef-Package-PowerShell' })
        @([ordered]@{ spdxElementId = 'SPDXRef-Package-M365.Provisioning'; relationshipType = 'DEPENDS_ON'; relatedSpdxElement = 'SPDXRef-Package-Microsoft.Graph.Authentication' })
    )
}
$sbomBytes = $utf8.GetBytes((ConvertTo-Json -InputObject $sbom -Depth 10) + "`n")

$packageManifest = [ordered]@{
    schemaVersion         = '1.0'
    package               = 'M365.Provisioning'
    version               = $version
    contractVersion       = '2.0'
    envelopeSchemaVersion = '2.0'
    license               = $packageLicense
    distribution          = $Distribution
    sourceCommit          = $commit
    sourceClean           = $clean
    runtime               = ".NET $([Environment]::Version)"
    sbom                  = [ordered]@{ path = 'sbom.spdx.json'; format = 'SPDX-2.3'; sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($sbomBytes)).ToLowerInvariant() }
    files                 = @($records | ForEach-Object { [ordered]@{ path = $_.path; sha256 = $_.sha256; bytes = $_.bytes } })
}
$manifestBytes = $utf8.GetBytes((ConvertTo-Json -InputObject $packageManifest -Depth 10) + "`n")

$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$suffix = if ($Distribution -eq 'InternalCandidate') { '-internal' } else { '' }
$zipPath = Join-Path $OutputDirectory "M365.Provisioning-$version$suffix.zip"
if (Test-Path -LiteralPath $zipPath) {
    throw "$zipPath already exists. Archives are immutable: move nothing over it; build into another -OutputDirectory."
}
$timestamp = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
$stream = [IO.File]::Open($zipPath, [IO.FileMode]::CreateNew)
try {
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $add = {
            param([string]$Name, [byte[]]$Bytes)
            $zipEntry = $zip.CreateEntry($Name, [IO.Compression.CompressionLevel]::Optimal)
            $zipEntry.LastWriteTime = $timestamp
            $writer = $zipEntry.Open()
            try { $writer.Write($Bytes, 0, $Bytes.Length) } finally { $writer.Dispose() }
        }
        & $add 'package-manifest.json' $manifestBytes
        & $add 'sbom.spdx.json' $sbomBytes
        foreach ($record in $records) { & $add $record.path ([IO.File]::ReadAllBytes($record.full)) }
    }
    finally { $zip.Dispose() }
}
finally { $stream.Dispose() }

$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$zipPath.sha256" -Value "$zipHash  $(Split-Path -Leaf $zipPath)" -Encoding ascii -NoNewline
[pscustomobject][ordered]@{ package = $zipPath; sha256 = $zipHash; version = $version; distribution = $Distribution; license = $packageLicense; sourceCommit = $commit; sourceClean = $clean; files = $records.Count }
