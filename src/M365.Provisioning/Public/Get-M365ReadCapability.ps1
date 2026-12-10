# SPDX-License-Identifier: Apache-2.0
function Get-M365ReadCapability {
    <#
    .SYNOPSIS
    (0.6.0) The delegated permissions each read-only validation operation needs, per Microsoft Graph endpoint, and
    whether a given set of token scopes satisfies them. Offline: contacts nothing.
    .DESCRIPTION
    This is the single mapping used both for preflight reporting and by Invoke-M365ReadOnlyValidation.ps1 to decide
    whether a step is attempted, so the two cannot disagree. Each endpoint lists only the permissions its Microsoft
    Learn page documents; a write-capable permission is never assumed to cover a read it is not documented for.
    An operation is satisfied when every one of its endpoints has an accepted permission in -GrantedScope.
    Without -GrantedScope, 'satisfied' and 'missing' are $null (not evaluated).
    .PARAMETER OwnOneDrive
    Accept Files.Read and Files.ReadWrite for drive endpoints: valid only for the signed-in user's own OneDrive.
    .EXAMPLE
    Get-M365ReadCapability -GrantedScope 'User.Read','Files.ReadWrite.All' | Format-Table operation, satisfied, missing
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string[]]$Operation,
        [AllowEmptyCollection()][string[]]$GrantedScope,
        [switch]$OwnOneDrive
    )
    $names = if ($Operation) { $Operation } else { @($script:M365TkReadOperation.Keys) }
    $evaluate = $PSBoundParameters.ContainsKey('GrantedScope')
    foreach ($name in $names) {
        $own = $OwnOneDrive -and $name -eq 'OneDriveState'
        $endpoints = @(Get-M365TkReadOperationRequirement -Operation $name -OwnDrive:$own | ForEach-Object {
                $endpoint = $_
                $held = if ($evaluate) { @($endpoint.anyOf | Where-Object { @($GrantedScope) -contains $_ }) } else { $null }
                [pscustomobject][ordered]@{
                    endpoint = $endpoint.endpoint; request = $endpoint.request; anyOf = $endpoint.anyOf
                    satisfiedBy = $held; satisfied = $(if ($evaluate) { [bool]@($held).Count } else { $null }); source = $endpoint.source
                }
            })
        $missing = if ($evaluate) { @($endpoints | Where-Object { -not $_.satisfied }) } else { $null }
        [pscustomobject][ordered]@{
            operation = $name
            endpoints = $endpoints
            optional  = @($script:M365TkReadOperation[$name]['optional'] | Where-Object { $_ })
            satisfied = $(if ($evaluate) { -not @($missing).Count } else { $null })
            missing   = $(if ($evaluate) { @($missing | ForEach-Object { [pscustomobject][ordered]@{ endpoint = $_.endpoint; anyOf = $_.anyOf } }) } else { $null })
        }
    }
}

function Get-M365PermissionClassification {
    <#
    .SYNOPSIS
    (0.6.0) Classifies Microsoft Graph permission names as ReadOnly, WriteCapable, Authentication or Unclassified.
    .DESCRIPTION
    Uses the operation segment of the documented naming pattern {resource}.{operation}[.{constraint}]: Read and
    ReadBasic are ReadOnly; ReadWrite, Create, Manage, FullControl, AccessAsUser and other documented write operations
    are WriteCapable; OpenID Connect scopes are Authentication; anything else is Unclassified and must not be
    reported as read-only. Classifies a name; it does not say what the token was used for.
    .EXAMPLE
    Get-M365PermissionClassification -Permission 'User.Read','Directory.AccessAsUser.All','Sites.Selected'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Permission)
    foreach ($name in @($Permission | Where-Object { $_ } | Sort-Object -Unique)) { Get-M365TkPermissionClass -Name $name }
}
