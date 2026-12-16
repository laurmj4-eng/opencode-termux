$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$audit = Join-Path $root 'tools\fleet-audit.ps1'
$tmp = Join-Path $env:TEMP ('fleet-audit-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Audit([string]$report, [string]$command, [string]$state, [switch]$AllowRepeat, [string[]]$ExtraArgs) {
    $auditArgs = @('-Report', $report, '-Command', $command, '-StatePath', $state)
    if ($AllowRepeat) { $auditArgs += '-AllowRepeat' }
    if ($ExtraArgs) { $auditArgs += $ExtraArgs }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $audit @auditArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    [pscustomobject]@{ Exit = $code; Output = ($output -join "`n") }
}

try {
    $longCommand = 'node tools/test-fleet.mjs --probe=' + ('a' * 220)
    $proofPrefix = $longCommand.Substring(0, 160)
    $longReport = Join-Path $tmp 'long-report.txt'
    Set-Content -LiteralPath $longReport -Encoding utf8 -Value @(
        '[REPORT]',
        'STATUS: done',
        "PROOF: $proofPrefix",
        '14/14 PASSED',
        'FINDINGS: test fixture',
        'NEXT: test fixture'
    )

    $ledger = Join-Path $tmp 'ledger.jsonl'
    $r1 = Invoke-Audit $longReport $longCommand $ledger
    Assert-True ($r1.Exit -eq 0) 'truncated long PROOF passes'
    Assert-True ((Get-Content -LiteralPath $ledger).Count -eq 1) 'pass writes exactly one ledger row'
    $passRow = Get-Content -LiteralPath $ledger | Select-Object -Last 1 | ConvertFrom-Json
    Assert-True ($passRow.auditExit -eq 0) 'pass records audit exit 0'
    Assert-True ($passRow.hash.Length -eq 64) 'pass records command hash'

    $r2 = Invoke-Audit $longReport $longCommand $ledger
    Assert-True ($r2.Exit -ne 0) 'duplicate command rejects'
    Assert-True ($r2.Output -match 'DUPLICATE_COMMAND') 'duplicate reason is explicit'
    Assert-True ((Get-Content -LiteralPath $ledger).Count -eq 1) 'duplicate does not append another row'

    $r2b = Invoke-Audit $longReport $longCommand $ledger -AllowRepeat
    Assert-True ($r2b.Exit -eq 0) 'AllowRepeat bypasses duplicate'
    Assert-True ((Get-Content -LiteralPath $ledger).Count -eq 2) 'AllowRepeat appends audit row'

    $infraCommand = 'powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-progress-watchdog.ps1 -Dir C:\fleet -Once'
    $infraReport = Join-Path $tmp 'infra-report.txt'
    Set-Content -LiteralPath $infraReport -Encoding utf8 -Value @(
        '[REPORT]',
        'STATUS: done',
        "PROOF: $infraCommand",
        '2026-11-14T18:34:33.5428071Z EVENT {"ts":"2026-11-14T18:34:33Z","event":"stalled","task":"job-b","attempt":1,"fallback":"ran","reason":"stale"}',
        'FINDINGS: stalled job-b attempt=1 fallback=ran',
        'NEXT: resume job-b'
    )
    $infraLedger = Join-Path $tmp 'infra-ledger.jsonl'
    $r4 = Invoke-Audit $infraReport $infraCommand $infraLedger
    Assert-True ($r4.Exit -eq 0) 'infra watchdog report passes'
    $r5 = Invoke-Audit $infraReport $infraCommand $infraLedger
    Assert-True ($r5.Exit -eq 0) 'infra watchdog repeat passes'
    Assert-True ((Get-Content -LiteralPath $infraLedger).Count -eq 2) 'infra repeat appends audit rows'

    $pathCommand = 'C:\xampp\htdocs\opencode-cli\cyberstrike\README.md'
    $pathReport = Join-Path $tmp 'path-report.txt'
    Set-Content -LiteralPath $pathReport -Encoding utf8 -Value @(
        '[REPORT]',
        'STATUS: done',
        "PROOF: $pathCommand",
        'file exists',
        'FINDINGS: test fixture',
        'NEXT: test fixture'
    )
    $pathLedger = Join-Path $tmp 'path-ledger.jsonl'
    $r3 = Invoke-Audit $pathReport $pathCommand $pathLedger
    Assert-True ($r3.Exit -ne 0) 'path-only proof rejects'
    Assert-True ($r3.Output -match 'NO_INVOCATION') 'path-only proof has NO_INVOCATION'
    $rejectRow = Get-Content -LiteralPath $pathLedger | Select-Object -Last 1 | ConvertFrom-Json
    Assert-True ($rejectRow.auditExit -eq 1) 'reject records audit exit 1'

    $migrateLedger = Join-Path $tmp 'migrate-ledger.jsonl'
    $validRow = '{"ts":"2026-01-01T00:00:00Z","command":"node tools/test-fleet.mjs","hash":"' + ('a' * 64) + '","verdict":"pass"}'
    Set-Content -LiteralPath $migrateLedger -Encoding utf8 -Value @('x', $validRow)
    $migrateOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $audit -MigrateLedger -StatePath $migrateLedger 2>&1
    $migrateExit = $LASTEXITCODE
    Assert-True ($migrateExit -eq 0) 'ledger migration succeeds'
    Assert-True ((Test-Path -LiteralPath "$migrateLedger.invalid.jsonl")) 'malformed row is quarantined'
    Assert-True (-not ((Get-Content -LiteralPath $migrateLedger) -contains 'x')) 'malformed row removed from main ledger'
    $migratedLines = @(Get-Content -LiteralPath $migrateLedger | Where-Object { $_.Trim() })
    Assert-True ($migratedLines.Count -eq 1) 'valid ledger row retained'
    $migratedRow = $migratedLines[0] | ConvertFrom-Json
    Assert-True ($migratedRow.auditExit -eq 0) 'migration infers audit exit from verdict'

    $escapedLedger = Join-Path $tmp 'escaped-ledger.jsonl'
    $escapedRow = '{"ts":"2026-01-01T00:00:00Z","command":"node tools\\test-fleet.mjs","hash":"' + ('b' * 64) + '","verdict":"pass","note":"a' + [char]9 + 'b"}'
    Set-Content -LiteralPath $escapedLedger -Encoding utf8 -Value $escapedRow
    $escapedOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $audit -MigrateLedger -StatePath $escapedLedger 2>&1
    $escapedExit = $LASTEXITCODE
    $escapedMigrated = Get-Content -LiteralPath $escapedLedger | Where-Object { $_.Trim() } | Select-Object -First 1 | ConvertFrom-Json
    Assert-True ($escapedExit -eq 0) 'escaped ledger migration succeeds'
    Assert-True ($escapedMigrated.command -eq 'node tools\test-fleet.mjs') 'migration unescapes command text'

    $dupCommand = 'node -e process.stdout.write(1)'
    $dupReport = Join-Path $tmp 'dup-report.txt'
    Set-Content -LiteralPath $dupReport -Encoding utf8 -Value @(
        '[REPORT]',
        'STATUS: done',
        "PROOF: $dupCommand",
        '1',
        'FINDINGS: test fixture',
        'NEXT: test fixture'
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $dupHash = (($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($dupCommand)) | ForEach-Object { $_.ToString('x2') }) -join '')
    $sha.Dispose()
    $fallbackLedger = Join-Path $tmp 'fallback-ledger.jsonl'
    $malformedRow = '{"ts":"2026-01-01T00:00:00Z","command":"node -e process.stdout.write(1)","hash":"' + $dupHash + '","verdict":"pass","note":"a' + [char]9 + 'b"}'
    Set-Content -LiteralPath $fallbackLedger -Encoding utf8 -Value $malformedRow
    $rFallback = Invoke-Audit $dupReport $dupCommand $fallbackLedger
    Assert-True ($rFallback.Exit -ne 0) 'malformed ledger duplicate rejects'
    Assert-True ($rFallback.Output -match 'DUPLICATE_COMMAND') 'malformed ledger hash is preserved for duplicate check'
    Assert-True ((Get-Content -LiteralPath $fallbackLedger).Count -eq 1) 'malformed ledger duplicate is not appended'

    # ---- Jev triage (advisory, non-networked) ----
    # (a) no-switch behavior unchanged
    Assert-True ($r1.Output -notmatch '\[JEV\]') 'no-switch run emits no JEV output'
    Assert-True ($r3.Output -notmatch '\[JEV\]') 'no-switch reject emits no JEV output'

    $blockedCommand = 'curl -sS https://blocked.example.test/login'
    $blockedReport = Join-Path $tmp 'blocked-report.txt'
    Set-Content -LiteralPath $blockedReport -Encoding utf8 -Value @(
        '[REPORT]',
        'STATUS: blocked',
        "PROOF: $blockedCommand",
        'HTTP/1.1 403 Forbidden',
        'FINDINGS: NONE',
        'NEXT: pivot to alternate path'
    )
    $blockedBase = Invoke-Audit $blockedReport $blockedCommand (Join-Path $tmp 'blocked-ledger-0.jsonl')
    Assert-True ($blockedBase.Exit -eq 1) 'blocked report rejects without triage'

    # (b) -JevTriage -JevDryRun prints the payload and preserves the exit code
    $dryRunLedger = Join-Path $tmp 'blocked-ledger-1.jsonl'
    $dry = Invoke-Audit $blockedReport $blockedCommand $dryRunLedger -ExtraArgs @('-JevTriage', '-JevDryRun')
    Assert-True ($dry.Exit -eq $blockedBase.Exit) 'dry-run preserves audit exit code'
    Assert-True ($dry.Output -match '"type":"choice"') 'dry-run prints choice question payload'
    Assert-True ($dry.Output -match '"genuine_block"') 'dry-run payload lists all choices'
    Assert-True (-not ($dry.Output -match '\[AUDIT:')) 'dry-run prints payload only'

    # (c) unresolvable key path degrades gracefully and preserves the exit code
    $noKeyLedger = Join-Path $tmp 'blocked-ledger-2.jsonl'
    $savedKey = $env:OPENCODE_API_KEY
    $savedProfile = $env:USERPROFILE
    $emptyProfile = Join-Path $tmp 'empty-profile'
    New-Item -ItemType Directory -Path $emptyProfile -Force | Out-Null
    $env:OPENCODE_API_KEY = ''
    $env:USERPROFILE = $emptyProfile
    try {
        $noKey = Invoke-Audit $blockedReport $blockedCommand $noKeyLedger -ExtraArgs @('-JevTriage')
    } finally {
        $env:OPENCODE_API_KEY = $savedKey
        $env:USERPROFILE = $savedProfile
    }
    Assert-True ($noKey.Output -match '\[JEV\] skipped:') 'missing key prints JEV skipped'
    Assert-True ($noKey.Exit -eq $blockedBase.Exit) 'JEV failure preserves audit exit code'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Output "RESULT FAIL failures=$failures"; exit 1 }
Write-Output 'RESULT PASS failures=0'
exit 0
