# SPDX-License-Identifier: Apache-2.0
# The standalone script's contract: one JSON envelope on stdout and a stable exit code. Runs in a child process.
# The wrapper defines Get-MgContext and Invoke-MgGraphRequest as functions, which take precedence over the Graph
# SDK cmdlets, so no run can authenticate or reach Microsoft 365 even where the SDK is installed.
BeforeAll {
    . "$PSScriptRoot/../TestHarness.ps1"
    $script:setup = (Resolve-Path "$PSScriptRoot/../../scripts/Invoke-M365Setup.ps1").Path
    $script:wrapper = Join-Path $TestDrive 'Invoke-Offline.ps1'
    Set-Content -LiteralPath $script:wrapper -Encoding utf8 -Value @'
function global:Get-MgContext { $null }
function global:Invoke-MgGraphRequest { throw 'Network access is not allowed in tests.' }
function global:Connect-MgGraph { throw 'Connect-MgGraph is not allowed in tests.' }
& $env:TK_SETUP_SCRIPT @args
exit $LASTEXITCODE
'@
    function script:Invoke-Setup {
        param([string[]]$Arguments)
        $env:TK_SETUP_SCRIPT = $script:setup
        $out = & pwsh -NoProfile -NonInteractive -File $script:wrapper @Arguments 2>&1
        $code = $LASTEXITCODE
        $text = ($out | Out-String)
        $start = $text.IndexOf('{')
        $envelope = $null
        if ($start -ge 0) {
            $json = $text.Substring($start)
            # Every envelope must conform to the published output contract, and its exitCode must be the real one.
            Test-Json -Json $json -SchemaFile $script:envelopeSchema -ErrorAction Stop | Should -BeTrue
            $envelope = $json | ConvertFrom-Json
            $envelope.exitCode | Should -Be $code
        }
        [pscustomobject]@{ ExitCode = $code; Envelope = $envelope; Text = $text }
    }
    $script:envelopeSchema = (Resolve-Path "$PSScriptRoot/../../src/M365.Provisioning/schemas/m365-provisioning.envelope.v2.schema.json").Path
}

Describe 'Invoke-M365Setup.ps1 exit-code contract' {
    It 'Validate on a valid configuration exits 0 with a Succeeded envelope' {
        $r = Invoke-Setup -Arguments @('-Mode', 'Validate', '-ConfigurationPath', (Get-TkExamplePath 'greenfield.example.json'))
        $r.ExitCode | Should -Be 0
        $r.Envelope.status | Should -Be 'Succeeded'
        $r.Envelope.exitCode | Should -Be 0
        $r.Envelope.tool | Should -Be 'M365.Provisioning'
        $r.Envelope.correlationId | Should -Match '^[0-9a-f-]{36}$'
    }

    It 'Validate on an invalid configuration exits 2' {
        $config = Get-Content -LiteralPath (Get-TkExamplePath 'greenfield.example.json') -Raw | ConvertFrom-Json -AsHashtable
        $config.applications[0].adoption = 'AdoptExisting'
        $path = Join-Path $TestDrive 'invalid.json'
        Set-Content -LiteralPath $path -Value ($config | ConvertTo-Json -Depth 50) -Encoding utf8
        $r = Invoke-Setup -Arguments @('-Mode', 'Validate', '-ConfigurationPath', $path)
        $r.ExitCode | Should -Be 2
        $r.Envelope.status | Should -Be 'InvalidConfiguration'
    }

    It 'a mode that needs a configuration but has none exits 2' {
        (Invoke-Setup -Arguments @('-Mode', 'Plan')).ExitCode | Should -Be 2
    }

    It 'Apply without -PlanDigest exits 2 before touching the tenant' {
        $r = Invoke-Setup -Arguments @('-Mode', 'Apply', '-ConfigurationPath', (Get-TkExamplePath 'greenfield.example.json'), '-Apply')
        $r.ExitCode | Should -Be 2
        $r.Envelope.message | Should -Match 'PlanDigest'
    }

    It '<Mode> without a Graph session exits 3 (PreconditionFailed)' -ForEach @(@{ Mode = 'Discover' }, @{ Mode = 'Plan' }) {
        $arguments = @('-Mode', $Mode)
        if ($Mode -eq 'Plan') { $arguments += @('-ConfigurationPath', (Get-TkExamplePath 'greenfield.example.json')) }
        $r = Invoke-Setup -Arguments $arguments
        $r.ExitCode | Should -Be 3
        $r.Envelope.status | Should -Be 'PreconditionFailed'
        $r.Text | Should -Not -Match 'Network access is not allowed'
    }

    It 'Permissions lists requirements offline and exits 0' {
        $r = Invoke-Setup -Arguments @('-Mode', 'Permissions', '-ConfigurationPath', (Get-TkExamplePath 'greenfield.example.json'))
        $r.ExitCode | Should -Be 0
        @($r.Envelope.data.requirements.requirement) | Should -Contain 'WriteSelectedGrants'
    }

    It 'Rollback without -PlanDigest shows the plan and exits 6 (AuthorizationRequired)' {
        $journal = Join-Path $TestDrive 'journal.json'
        Set-Content -LiteralPath $journal -Encoding utf8 -Value (@{
                kind = 'journal'; tenantId = $global:TkTenant; correlationId = 'c1'
                entries = @(@{ actionId = 'A001'; resourceKey = 'site:x/library:L'; operation = 'CreateLibrary'; description = 'Create L'; status = 'Succeeded'; rollback = @{ method = 'DELETE'; uri = 'v1.0/sites/s/lists/l' } })
            } | ConvertTo-Json -Depth 10)
        $r = Invoke-Setup -Arguments @('-Mode', 'Rollback', '-JournalPath', $journal)
        $r.ExitCode | Should -Be 6
        $r.Envelope.data.digest | Should -Match '^[0-9a-f]{64}$'
        $r.Envelope.data.actions[0].method | Should -Be 'DELETE'
    }

    It 'writes the envelope to -OutputPath when given' {
        $out = Join-Path $TestDrive 'validate.json'
        $null = Invoke-Setup -Arguments @('-Mode', 'Validate', '-ConfigurationPath', (Get-TkExamplePath 'brownfield-adoption.example.json'), '-OutputPath', $out, '-Quiet')
        (Get-Content -LiteralPath $out -Raw | ConvertFrom-Json).status | Should -Be 'Succeeded'
    }
}

Describe 'Invoke-M365Setup.ps1 exit code for unconfirmed writes (0.7.0)' {
    BeforeAll {
        # A child process with the offline fake Graph: every write is accepted, every grant read-back is refused.
        $script:fakeWrapper = Join-Path $TestDrive 'Invoke-FakeGraph.ps1'
        Set-Content -LiteralPath $script:fakeWrapper -Encoding utf8 -Value @'
. $env:TK_HARNESS
Reset-TkGraph
Add-TkBaselineRouteSet
Add-TkGreenfieldDiscoveryRouteSet
Add-TkCreateRouteSet
Add-TkRoute -Pattern '/permissions/[^/?]+$' -Status 403
function global:Invoke-MgGraphRequest { param($Method, $Uri, $Body, $ContentType, $OutputType) Invoke-TkFakeGraph -Method $Method -Uri $Uri -Body $Body }
function global:Get-MgContext { New-TkContext }
function global:Start-Sleep { }
& $env:TK_SETUP_SCRIPT @args
$code = $LASTEXITCODE
@(Get-TkWriteCall | ForEach-Object { "$($_.Method) $($_.Uri)" }) | Set-Content -LiteralPath $env:TK_CALL_LOG -Encoding utf8
exit $code
'@
        function script:Invoke-FakeSetup {
            param([string[]]$Arguments)
            $env:TK_SETUP_SCRIPT = $script:setup
            $env:TK_HARNESS = (Resolve-Path "$PSScriptRoot/../TestHarness.ps1").Path
            $env:TK_CALL_LOG = Join-Path $TestDrive ('calls-{0}.txt' -f [guid]::NewGuid().ToString('N'))
            $out = & pwsh -NoProfile -NonInteractive -File $script:fakeWrapper @Arguments 2>&1
            $code = $LASTEXITCODE
            $text = ($out | Out-String)
            $json = $text.Substring($text.IndexOf('{'))
            Test-Json -Json $json -SchemaFile $script:envelopeSchema -ErrorAction Stop | Should -BeTrue
            $envelope = $json | ConvertFrom-Json
            $envelope.exitCode | Should -Be $code
            [pscustomobject]@{ ExitCode = $code; Envelope = $envelope; Writes = @(Get-Content -LiteralPath $env:TK_CALL_LOG -ErrorAction SilentlyContinue) }
        }
    }

    It 'exits 8 AppliedUnverified, sends each write once, deletes nothing, and keeps the journal' {
        $config = Get-TkExamplePath 'greenfield.example.json'
        $plan = Invoke-FakeSetup -Arguments @('-Mode', 'Plan', '-ConfigurationPath', $config)
        $plan.ExitCode | Should -Be 4
        $journal = Join-Path $TestDrive 'unverified-journal.json'
        $r = Invoke-FakeSetup -Arguments @('-Mode', 'Apply', '-ConfigurationPath', $config, '-PlanDigest', $plan.Envelope.data.digest, '-Apply', '-AllowAdminConsent', '-AllowPermissionGrant', '-JournalPath', $journal)
        $r.ExitCode | Should -Be 8
        $r.Envelope.status | Should -Be 'AppliedUnverified'
        $r.Envelope.message | Should -Match 'VerificationInconclusive'
        $r.Envelope.message | Should -Match 'AppliedUnverified: .*do not apply them again'
        @($r.Writes | Where-Object { $_ -like 'DELETE *' }) | Should -BeNullOrEmpty
        $written = Get-Content -LiteralPath $journal -Raw | ConvertFrom-Json
        $written.status | Should -Be 'AppliedUnverified'
        @($r.Writes).Count | Should -Be @($written.entries | Where-Object status -eq 'Succeeded').Count -Because 'one write per journal entry: nothing is retried'
    }

    It 'maps every status to the exit code the envelope schema requires' {
        $text = Get-Content -LiteralPath $script:setup -Raw
        $table = [regex]::Match($text, '(?s)\$exitCodes = \[ordered\]@\{(.*?)\n\}').Groups[1].Value
        $map = @{}
        foreach ($m in [regex]::Matches($table, '(\w+) = (\d+)')) { $map[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
        $map['AppliedUnverified'] | Should -Be 8
        $schema = Get-Content -LiteralPath $script:envelopeSchema -Raw | ConvertFrom-Json -AsHashtable
        @($schema.properties.status.enum | Sort-Object) | Should -Be @($map.Keys | Sort-Object)
        foreach ($rule in $schema.allOf) {
            $statuses = if ($rule.if.properties.status.Contains('const')) { @($rule.if.properties.status.const) } else { @($rule.if.properties.status.enum) }
            foreach ($s in $statuses) { $map[$s] | Should -Be $rule.then.properties.exitCode.const -Because $s }
        }
    }
}
