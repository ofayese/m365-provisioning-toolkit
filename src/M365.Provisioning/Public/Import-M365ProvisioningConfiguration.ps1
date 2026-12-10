# SPDX-License-Identifier: Apache-2.0
function Import-M365ProvisioningConfiguration {
    <#
    .SYNOPSIS
    Loads a desired-state configuration after it passes Test-M365ProvisioningConfiguration.
    .DESCRIPTION
    Returns the configuration as an ordered hashtable with a 'digest' of its canonical content added under
    '_meta'. Throws with every failed check when the configuration is invalid. Never contacts Microsoft 365.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    [OutputType([Collections.IDictionary])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Json')][string]$Json
    )
    if ($PSCmdlet.ParameterSetName -eq 'Path') {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Configuration file not found: $Path" }
        $Json = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    }
    $checks = @(Test-M365ProvisioningConfiguration -Json $Json)
    $failed = @($checks | Where-Object status -eq 'FAIL')
    if ($failed) { throw "Configuration is invalid (InvalidConfiguration): $(($failed | ForEach-Object { $_.message }) -join ' ')" }

    $config = $Json | ConvertFrom-Json -AsHashtable -Depth 50
    $config.Remove('$schema')
    # The digest covers the document as written; optional properties are filled afterwards (0.7.0), so the digest
    # of an unchanged configuration is the same as in 0.6.0.
    $digest = Get-M365TkDigest -InputObject $config
    $config = ConvertTo-M365TkNormalizedConfiguration -Configuration $config
    $config['_meta'] = [ordered]@{ digest = $digest; checks = $checks }
    $config
}
