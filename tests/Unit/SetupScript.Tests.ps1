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
    $script:envelopeSchema = (Resolve-Path "$PSScriptRoot/../../src/M365.Provisioning/schemas/m365-provisioning.envelope.v1.schema.json").Path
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
