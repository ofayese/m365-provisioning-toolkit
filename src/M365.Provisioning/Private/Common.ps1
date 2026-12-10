# SPDX-License-Identifier: Apache-2.0
# Portions Copyright (c) ITECH Development Charities; licensed under Apache-2.0 with its authorization (see NOTICE).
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
        [Parameter(Mandatory)][ValidateSet('ResourceCreate', 'ResourceModify', 'IdentityCreate', 'IdentityModify', 'Adoption', 'PermissionGrant', 'AdminConsent', 'Destructive')][string]$Tier,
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

function Get-M365TkMember {
    <#
    (0.7.0) Reads an optional member of a Graph response or other loosely shaped object. Returns $null when the
    member (or any step of a path such as 'web','redirectUris') is absent, exactly as a non-strict read does, so the module can run under Set-StrictMode -Version Latest
    without changing behavior. Use it only where the member is genuinely optional; a required member is read
    directly, so its absence still fails.
    #>
    param([AllowNull()]$InputObject, [Parameter(Mandatory)][string[]]$Name)
    $value = $InputObject
    foreach ($part in $Name) {
        if ($null -eq $value) { return }
        $value = Get-M365TkMemberStep -InputObject $value -Name $part
    }
    # Written to the pipeline like any output: a collection unrolls, so @(...) gives its elements and "$(...)" joins
    # them, as a property read in those positions does.
    $value
}

function Get-M365TkMemberStep {
    param($InputObject, [string]$Name)
    if ($InputObject -is [Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return , $InputObject[$Name] }
        return $null
    }
    if ($InputObject -is [Collections.IEnumerable] -and $InputObject -isnot [string]) {
        # Member enumeration, as a non-strict read of a collection does: the member of each element that has it.
        $values = @(foreach ($element in $InputObject) {
                if ($null -ne $element) { $step = Get-M365TkMemberStep -InputObject $element -Name $Name; if ($null -ne $step) { $step } }
            })
        if ($values.Count -eq 0) { return $null }
        if ($values.Count -eq 1) { return , $values[0] }
        return , $values
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) { return , $property.Value }
    $null
}

function Resolve-M365TkSchemaNode {
    param($Node, $Root)
    $seen = 0
    while ($Node -is [Collections.IDictionary] -and $Node.Contains('$ref') -and $seen -lt 16) {
        $Node = $Root['$defs'][(("$($Node['$ref'])") -replace '^#/\$defs/', '')]
        $seen++
    }
    $Node
}

function Add-M365TkSchemaDefault {
    <#
    (0.7.0) Fills every optional property the schema declares but the document omits with $null, recursively, so
    the parsed configuration reads safely under StrictMode. $null is what a non-strict read of the missing property
    returns, so validation, planning and digests behave exactly as before. Only dictionaries are changed in place;
    values that are present are never altered.
    #>
    param($Value, $Node, $Root)
    $Node = Resolve-M365TkSchemaNode -Node $Node -Root $Root
    if ($null -eq $Value -or $Node -isnot [Collections.IDictionary]) { return }
    $branches = @($Node) + @(foreach ($k in 'oneOf', 'anyOf', 'allOf') { if ($Node.Contains($k)) { @($Node[$k]) } })
    if ($Value -is [Collections.IDictionary]) {
        foreach ($branch in $branches) {
            $branch = Resolve-M365TkSchemaNode -Node $branch -Root $Root
            if ($branch -isnot [Collections.IDictionary] -or -not $branch.Contains('properties')) { continue }
            foreach ($name in @($branch['properties'].Keys)) {
                if (-not $Value.Contains($name)) { $Value[$name] = $null }
                else { Add-M365TkSchemaDefault -Value $Value[$name] -Node $branch['properties'][$name] -Root $Root }
            }
        }
    }
    elseif ($Value -is [Collections.IList] -and $Node.Contains('items')) {
        foreach ($item in $Value) { Add-M365TkSchemaDefault -Value $item -Node $Node['items'] -Root $Root }
    }
}

$script:M365TkConfigSchema = $null

function ConvertTo-M365TkNormalizedConfiguration {
    param([Parameter(Mandatory)][Collections.IDictionary]$Configuration)
    if (-not $script:M365TkConfigSchema) {
        $schemaFile = Join-Path $script:M365TkModuleRoot 'schemas/m365-provisioning.config.v1.schema.json'
        $script:M365TkConfigSchema = Get-Content -LiteralPath $schemaFile -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -Depth 50
    }
    Add-M365TkSchemaDefault -Value $Configuration -Node $script:M365TkConfigSchema -Root $script:M365TkConfigSchema
    $Configuration
}

function Set-M365TkExternallyManaged {
    <#
    (0.7.0) A resource declared with adoption ExternallyManaged is compared, never changed: every action planned for it
    becomes a Drift finding, so the plan states what differs without proposing to change it. The toolkit adopts a
    resource only when the configuration says AdoptExisting and the apply carries -AllowAdoption.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Rewrites an in-memory plan part; changes no system state.')]
    param([Parameter(Mandatory)]$Part)
    foreach ($action in @($Part.Actions)) {
        $Part.Findings.Add((New-M365TkFinding -ResourceKey $action.resourceKey -Kind Drift -Message "Not planned: $($action.description) The resource is externally managed (adoption ExternallyManaged), so the toolkit does not change it." -Resolution 'Change it outside this toolkit, or adopt it explicitly (adoption AdoptExisting, applied with -AllowAdoption).'))
    }
    $Part.Actions.Clear()
}

function New-M365TkOwnership {
    <# (0.7.0) One ownership record: ToolkitCreated, Adopted, ExternallyManaged or Unknown, and why. #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory ownership record; changes no system state.')]
    param([Parameter(Mandatory)][string]$ResourceKey, [Parameter(Mandatory)][ValidateSet('ToolkitCreated', 'Adopted', 'ExternallyManaged', 'Unknown')][string]$Ownership, [Parameter(Mandatory)][string]$Basis)
    [ordered]@{ resourceKey = $ResourceKey; ownership = $Ownership; basis = $Basis }
}

