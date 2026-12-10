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

.EXAMPLE
./scripts/Build-M365ProvisioningPackage.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts'),
    [switch]$AllowDirty
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
$root = (Resolve-Path (Split-Path -Parent $PSScriptRoot)).Path
$manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $root 'src/M365.Provisioning/M365.Provisioning.psd1')
$version = "$($manifest.ModuleVersion)"

$commit = $null
$clean = $false
if (Get-Command git -ErrorAction SilentlyContinue) {
    $commit = (& git -C $root rev-parse HEAD 2>$null)
    $clean = $LASTEXITCODE -eq 0 -and -not (& git -C $root status --porcelain 2>$null)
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
        [pscustomobject][ordered]@{ path = $relative; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(); bytes = $_.Length; full = $_.FullName }
    })
# Ordinal order, so the entry order does not depend on the machine's culture.
$records = @([Linq.Enumerable]::OrderBy([object[]]$records, [Func[object, string]] { param($r) $r.path }, [StringComparer]::Ordinal))

$packageManifest = [ordered]@{
    schemaVersion   = '1.0'
    package         = 'M365.Provisioning'
    version         = $version
    contractVersion = '2.0'
    license         = 'Apache-2.0'
    sourceCommit    = $commit
    sourceClean     = $clean
    runtime         = ".NET $([Environment]::Version)"
    files           = @($records | ForEach-Object { [ordered]@{ path = $_.path; sha256 = $_.sha256; bytes = $_.bytes } })
}
$manifestBytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $packageManifest -Depth 10) + "`n")

$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$zipPath = Join-Path $OutputDirectory "M365.Provisioning-$version.zip"
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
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
        foreach ($record in $records) { & $add $record.path ([IO.File]::ReadAllBytes($record.full)) }
    }
    finally { $zip.Dispose() }
}
finally { $stream.Dispose() }

$zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$zipPath.sha256" -Value "$zipHash  $(Split-Path -Leaf $zipPath)" -Encoding ascii -NoNewline
[pscustomobject][ordered]@{ package = $zipPath; sha256 = $zipHash; version = $version; sourceCommit = $commit; sourceClean = $clean; files = $records.Count }
