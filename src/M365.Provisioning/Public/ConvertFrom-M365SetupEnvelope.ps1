# SPDX-License-Identifier: Apache-2.0
function ConvertFrom-M365SetupEnvelope {
    <#
    .SYNOPSIS
    (0.7.0) Reads a setup envelope version-aware: validates it against the schema of the version it declares, and
    classifies its outcome so a caller cannot mistake an unconfirmed apply for a confirmed one.
    .DESCRIPTION
    Supported envelope versions: 1.0 (0.6.0 and earlier) and 2.0 (0.7.0 and later). Any other schemaVersion, or a
    document that does not match its declared version's schema, is refused (UnsupportedEnvelopeVersion,
    InvalidEnvelope): the caller must not guess what an unknown status means.

    outcome is one of:
      Completed          exit 0: Succeeded, NoChanges, WhatIf.
      AppliedUnverified  exit 8 (2.0): every write accepted, at least one not read back. Not a success: keep the
                         journal, do not re-apply, do not roll back on this alone; reconcile with Plan or Drift.
      NotApplied         exit 2, 3, 4, 5 or 6: nothing was changed (or, for Plan and Drift, changes are pending).
      Failed             exit 7: PartiallyApplied or Failed; the journal is written.
      Error              exit 1.
    succeeded is true only for Completed.
    .EXAMPLE
    $result = Get-Content ./evidence/apply.json -Raw | ConvertFrom-M365SetupEnvelope
    if (-not $result.succeeded) { throw "Setup did not complete: $($result.outcome)" }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline)][string]$Json)
    process {
        $schemas = @{ '1.0' = 'm365-provisioning.envelope.v1.schema.json'; '2.0' = 'm365-provisioning.envelope.v2.schema.json' }
        try { $document = $Json | ConvertFrom-Json -AsHashtable -Depth 100 }
        catch { throw [InvalidOperationException]::new('The setup envelope is not valid JSON (InvalidEnvelope).') }
        if ($document -isnot [Collections.IDictionary]) { throw [InvalidOperationException]::new('The setup envelope is not a JSON object (InvalidEnvelope).') }
        $version = if ($document.Contains('schemaVersion')) { "$($document['schemaVersion'])" } else { '' }
        if (-not $schemas.ContainsKey($version)) {
            throw [InvalidOperationException]::new("Envelope schemaVersion '$version' is not supported by M365.Provisioning $script:M365TkToolVersion; supported: 1.0, 2.0 (UnsupportedEnvelopeVersion).")
        }
        $schemaPath = Join-Path $PSScriptRoot "../schemas/$($schemas[$version])"
        if (-not (Test-Json -Json $Json -SchemaFile $schemaPath -ErrorAction SilentlyContinue)) {
            throw [InvalidOperationException]::new("The setup envelope does not match the $version envelope schema (InvalidEnvelope).")
        }
        $status = "$($document['status'])"
        $outcome = switch ($status) {
            { $_ -in 'Succeeded', 'NoChanges', 'WhatIf' } { 'Completed' }
            'AppliedUnverified' { 'AppliedUnverified' }
            { $_ -in 'PartiallyApplied', 'Failed' } { 'Failed' }
            'UnexpectedError' { 'Error' }
            default { 'NotApplied' }
        }
        [pscustomobject][ordered]@{
            schemaVersion          = $version
            mode                   = "$($document['mode'])"
            status                 = $status
            exitCode               = [int]$document['exitCode']
            outcome                = $outcome
            succeeded              = $outcome -eq 'Completed'
            requiresReconciliation = $outcome -eq 'AppliedUnverified'
            correlationId          = "$($document['correlationId'])"
            message                = $document['message']
        }
    }
}
