# Shared value types and serialization. Nothing here contacts Microsoft 365.

$script:M365TkSchemaVersion = '1.0'
$script:M365TkWellKnownResource = @{
    # Global, tenant-independent first-party application IDs.
    MicrosoftGraph = '00000003-0000-0000-c000-000000000000'
    SharePoint     = '00000003-0000-0ff1-ce00-000000000000'
}
$script:M365TkTagPrefix = 'm365prov:key:'

function New-M365TkCheck {
    # One validation or precondition result. Status vocabulary is fixed.
    # Provenance: adapted from m365-collaboration-automation@1b1bca4 Private/New-M365ValidationResult.ps1
    # (same parameters and statuses; output properties changed to camelCase for JSON consumers).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory check record; changes no system state.')]
    param(
        [Parameter(Mandatory)][string]$Check,
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'WARNING', 'NOT CHECKED')][string]$Status,
        [Parameter(Mandatory)][string]$Message,
        [object]$Value
    )
    [pscustomobject][ordered]@{ check = $Check; status = $Status; message = $Message; value = $Value }
}

function ConvertTo-M365TkCanonical {
    # Normalizes any object graph to sorted ordered dictionaries, arrays and invariant scalars, so that the same
    # content serializes to the same bytes whether it came from memory or from parsed JSON.
    param([AllowNull()][object]$InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [string] -or $InputObject -is [bool]) { return $InputObject }
    if ($InputObject -is [char]) { return "$InputObject" }
    if ($InputObject -is [guid] -or $InputObject -is [uri] -or $InputObject -is [enum]) { return "$InputObject" }
    if ($InputObject -is [datetime] -or $InputObject -is [datetimeoffset]) { return $InputObject.ToUniversalTime().ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
    if ($InputObject -is [ValueType]) {
        # Numbers: one representation regardless of Int32/Int64/Double origin.
        return [decimal]::Parse(([IFormattable]$InputObject).ToString($null, [Globalization.CultureInfo]::InvariantCulture), [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($InputObject -is [Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in (@($InputObject.Keys) | ForEach-Object { "$_" } | Sort-Object -CaseSensitive)) {
            $result[$key] = ConvertTo-M365TkCanonical -InputObject $InputObject[$key]
        }
        return $result
    }
    if ($InputObject -is [Collections.IEnumerable]) {
        return , @(foreach ($item in $InputObject) { ConvertTo-M365TkCanonical -InputObject $item })
    }
    $properties = [ordered]@{}
    foreach ($property in $InputObject.PSObject.Properties) { $properties[$property.Name] = $property.Value }
    ConvertTo-M365TkCanonical -InputObject $properties
}

function ConvertTo-M365TkJson {
    param([AllowNull()][object]$InputObject, [switch]$Indented)
    $canonical = ConvertTo-M365TkCanonical -InputObject $InputObject
    if ($Indented) { return ConvertTo-Json -InputObject $canonical -Depth 50 }
    ConvertTo-Json -InputObject $canonical -Depth 50 -Compress
}

function Get-M365TkDigest {
    # SHA-256 (lowercase hex) of the canonical compact JSON of an object.
    param([AllowNull()][object]$InputObject)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-M365TkJson -InputObject $InputObject))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function New-M365TkAction {
    <#
    .SYNOPSIS
    One executable change. Tier decides which authorization switch apply requires.
    .DESCRIPTION
    Uri and Body may hold {{kind|key|property}} references to resources created earlier in the same apply.
    Produces names the reference this action's result registers. Rollback describes how to undo it.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory action record; changes no system state.')]
    param(
        [Parameter(Mandatory)][string]$ResourceKey,
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('ResourceCreate', 'ResourceModify', 'IdentityCreate', 'IdentityModify', 'PermissionGrant', 'AdminConsent', 'Destructive')][string]$Tier,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][ValidateSet('POST', 'PATCH', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [object]$Body,
        [string]$Produces,
        [hashtable]$Rollback,
        [hashtable]$Previous,
        [switch]$Beta
    )
    [pscustomobject][ordered]@{
        id          = $null
        resourceKey = $ResourceKey
        operation   = $Operation
        tier        = $Tier
        beta        = [bool]$Beta
        description = $Description
        method      = $Method
        uri         = $Uri
        body        = $Body
        produces    = $Produces
        previous    = $Previous
        rollback    = $Rollback
    }
}

function New-M365TkFinding {
    # A plan item that is not executable: no change, drift that is reported but not corrected, or a blocker.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory finding record; changes no system state.')]
    param(
        [Parameter(Mandatory)][string]$ResourceKey,
        [Parameter(Mandatory)][ValidateSet('NoChange', 'Drift', 'Blocked', 'Warning', 'NotImplemented')][string]$Kind,
        [Parameter(Mandatory)][string]$Message,
        [string]$Resolution
    )
    [pscustomobject][ordered]@{ resourceKey = $ResourceKey; kind = $Kind; message = $Message; resolution = $Resolution }
}

function Get-M365TkTag {
    param([Parameter(Mandatory)][string]$Key)
    "$($script:M365TkTagPrefix)$Key"
}
