[CmdletBinding()]
param(
    [string]$Report,
    [string]$Text,
    [string]$Command,
    [int]$ExitCode = -1,
    [string]$StdoutFile,
    [string]$StdoutText,
    [string]$StatePath,
    [string]$Expect,
    [string]$Forbid,
    [switch]$Json,
    [switch]$AllowRepeat,
    [switch]$MigrateLedger,
    [switch]$JevTriage,
    [switch]$JevDryRun
)
$ErrorActionPreference = 'Stop'

function Get-PSHostPath {
    $c = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    $c = Get-Command powershell -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    return 'powershell.exe'
}

function Get-SHA256Hex([string]$value) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($value)
    $hash = [System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Read-LedgerRow([string]$line) {
    if (-not $line -or -not $line.Trim()) { return $null }
    try {
        $row = $line | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $row) { return $null }
        $names = @($row.PSObject.Properties.Name)
        $ts = if ($names -contains 'ts') { [string]$row.ts } else { '' }
        $hash = if ($names -contains 'hash') { [string]$row.hash } else { '' }
        $command = if ($names -contains 'command') { [string]$row.command } elseif ($names -contains 'cmd') { [string]$row.cmd } else { '' }
        $verdict = if ($names -contains 'verdict') { [string]$row.verdict } elseif ($names -contains 'status') { [string]$row.status } else { '' }
        $auditExit =
            if ($names -contains 'auditExit') { $row.auditExit }
            elseif ($names -contains 'audit_exit') { $row.audit_exit }
            elseif ($verdict -eq 'pass') { 0 }
            elseif ($verdict -eq 'reject') { 1 }
            else { '' }
        return [pscustomobject]@{ ts = $ts; command = $command; hash = $hash; verdict = $verdict; auditExit = $auditExit }
    } catch {
        if ($line -match '"hash"\s*:\s*"([0-9a-fA-F]+)"') {
            $fallbackHash = $Matches[1]
            $fallbackCmd = ''
            if ($line -match '"(?:command|cmd)"\s*:\s*"((?:[^"\\]|\\.)*)"') {
                $fallbackCmd = $Matches[1]
                try { $fallbackCmd = ('"' + $fallbackCmd + '"' | ConvertFrom-Json) } catch { }
            }
            return [pscustomobject]@{ ts = ''; command = $fallbackCmd; hash = $fallbackHash; verdict = ''; auditExit = '' }
        }
        return $null
    }
}

function Invoke-JevTriageCall([string]$StateText, [string]$QuestionsJson, [string]$JevPath) {
    # Advisory only: runs tools/jev.ps1 in a child process with a hard 15s cap.
    $result = [pscustomobject]@{ ok = $false; error = ''; label = ''; confidence = '' }
    if (-not (Test-Path -LiteralPath $JevPath)) {
        $result.error = "jev.ps1 not found: $JevPath"
        return $result
    }
    $tmpDir = Join-Path ([IO.Path]::GetTempPath()) ('jev-triage-' + [guid]::NewGuid().ToString('N'))
    $proc = $null
    try {
        New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
        $stateFile = Join-Path $tmpDir 'state.txt'
        $qFile = Join-Path $tmpDir 'questions.json'
        $wrapFile = Join-Path $tmpDir 'call.ps1'
        Set-Content -LiteralPath $stateFile -Value $StateText -Encoding utf8
        Set-Content -LiteralPath $qFile -Value $QuestionsJson -Encoding utf8
        Set-Content -LiteralPath $wrapFile -Encoding utf8 -Value @'
param([string]$StateFile, [string]$QFile, [string]$Jev)
$st = Get-Content -LiteralPath $StateFile -Raw
# Audit triage must reflect the current evidence, never a recent cached answer.
& $Jev -State $st -QuestionsFile $QFile -Raw -NoCache
exit $LASTEXITCODE
'@
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Get-PSHostPath
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $wrapFile + '" -StateFile "' + $stateFile + '" -QFile "' + $qFile + '" -Jev "' + $JevPath + '"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(15000)) {
            try { $proc.Kill() } catch { }
            $result.error = 'timeout after 15s'
            return $result
        }
        $stdout = $outTask.Result
        $stderr = $errTask.Result
        if ($proc.ExitCode -ne 0) {
            $result.error = if ($stderr -and $stderr.Trim()) { $stderr.Trim() } else { "jev.ps1 exit $($proc.ExitCode)" }
            return $result
        }
        $parsed = $null
        try { $parsed = $stdout | ConvertFrom-Json } catch { }
        if (-not $parsed -or -not $parsed.answers) {
            $result.error = 'unparsable jev output'
            return $result
        }
        $ans = $parsed.answers.triage
        if (-not $ans) {
            $first = @($parsed.answers.PSObject.Properties)[0]
            if ($first) { $ans = $first.Value }
        }
        if (-not $ans -or -not $ans.choice) {
            $result.error = 'no choice answer in jev response'
            return $result
        }
        $result.ok = $true
        $result.label = [string]$ans.choice
        $result.confidence = [string]$ans.confidence
        return $result
    } catch {
        $result.error = $_.Exception.Message
        return $result
    } finally {
        if ($proc) {
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
            try { $proc.Dispose() } catch { }
        }
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $StatePath) { $StatePath = Join-Path $repo '.opencode/state/report-audit-ledger.jsonl' }

if ($MigrateLedger) {
    if (-not (Test-Path -LiteralPath $StatePath)) { "[AUDIT: MIGRATE] ledger not found: $StatePath"; exit 1 }
    $lines = @(Get-Content -LiteralPath $StatePath)
    $backup = "$StatePath.bak"
    Copy-Item -LiteralPath $StatePath -Destination $backup -Force
    $out = New-Object System.Collections.Generic.List[string]
    $invalid = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if (-not $line -or -not $line.Trim()) { continue }
        $row = Read-LedgerRow $line
        if (-not $row) {
            $invalid.Add($line)
            continue
        }
        $out.Add(([ordered]@{ ts = $row.ts; command = $row.command; hash = $row.hash; verdict = $row.verdict; auditExit = $row.auditExit } | ConvertTo-Json -Compress))
    }
    Set-Content -LiteralPath $StatePath -Value $out -Encoding utf8
    $invalidPath = "$StatePath.invalid.jsonl"
    if ($invalid.Count -gt 0) {
        Set-Content -LiteralPath $invalidPath -Value $invalid -Encoding utf8
    }
    "[AUDIT: MIGRATE] backup=$backup rows=$($out.Count) invalid=$($invalid.Count) invalid_state=$invalidPath state=$StatePath"
    exit 0
}

if ($Report) {
    if (-not (Test-Path -LiteralPath $Report)) { "[AUDIT: REJECT] reasons=[REPORT_NOT_FOUND:$Report]"; exit 1 }
    $raw = Get-Content -LiteralPath $Report -Raw
} elseif ($Text) { $raw = $Text } else { "[AUDIT: REJECT] reasons=[NO_INPUT]"; exit 2 }

$block = if ($raw -match '(?s)\[REPORT\](.*)') { $Matches[1] } else { $raw }
$block = $block -replace '(?m)^\s*\[?/REPORT\]?\s*$', ''

function Field([string]$name) {
    if ($block -match "(?msi)^\s*$name\s*:\s*(.*?)(?=^\s*(STATUS|PROOF|FINDINGS|NEXT|REPORT-VERSION|PLAN-ID|PARENT-ID|UPSTREAM-ARTIFACTS|ACCEPTANCE|CONFIDENCE)\s*:|\z)") { $Matches[1].Trim() } else { $null }
}
$status   = Field 'STATUS'
$proof    = Field 'PROOF'
$findings = Field 'FINDINGS'
$nextv    = Field 'NEXT'
$reasons  = New-Object System.Collections.Generic.List[string]

$prefix = ''
if ($raw -match '(?s)^(.*?)\[REPORT\]') { $prefix = $Matches[1] }
if ($prefix.Trim().Length -gt 0) { $reasons.Add('NARRATION_PREAMBLE') }

if ($status -and $status -notmatch '(?i)^(done|partial|blocked)\b') { $reasons.Add("BAD_STATUS:$status") }
if (-not $proof)    { $reasons.Add('SCHEMA:MISSING_PROOF') }
if (-not $findings) { $reasons.Add('SCHEMA:MISSING_FINDINGS') }
if (-not $nextv)    { $reasons.Add('SCHEMA:MISSING_NEXT') }

$reportVersion = Field 'REPORT-VERSION'
$planId        = Field 'PLAN-ID'
$parentId      = Field 'PARENT-ID'
$artifacts     = Field 'UPSTREAM-ARTIFACTS'
$acceptance    = Field 'ACCEPTANCE'
$confidence    = Field 'CONFIDENCE'
$isV2 = ($reportVersion -eq '2') -or ($planId -and $planId.Trim().Length -gt 0)
if ($isV2) {
    if (-not $planId -or -not $planId.Trim()) { $reasons.Add('SCHEMA:MISSING_PLAN_ID') }
    if (-not $parentId -or -not $parentId.Trim()) { $reasons.Add('SCHEMA:MISSING_PARENT_ID') }
    if (-not $acceptance -or -not $acceptance.Trim()) { $reasons.Add('SCHEMA:MISSING_ACCEPTANCE') }
    if (-not $confidence -or -not $confidence.Trim()) { $reasons.Add('SCHEMA:MISSING_CONFIDENCE') }
    if (-not $artifacts -or -not $artifacts.Trim()) {
        $reasons.Add('SCHEMA:MISSING_UPSTREAM_ARTIFACTS')
    } elseif ($artifacts.Trim() -ne 'NONE') {
        foreach ($artifact in ($artifacts -split '[,;]')) {
            $artifactPath = $artifact.Trim()
            if ($artifactPath -and -not (Test-Path -LiteralPath $artifactPath)) { $reasons.Add("ARTIFACT_MISSING:$artifactPath") }
        }
    }
} elseif (-not $JevDryRun -and -not $JevTriage) {
    Write-Output "[AUDIT: WARN] v1 report"
}



$toolRx = '(?i)\b(curl|wget|nmap|masscan|ffuf|gobuster|dirb|feroxbuster|nuclei|sqlmap|nikto|whatweb|wpscan|hydra|john|hashcat|openssl|ping|tracert|traceroute|nslookup|dig|host|whois|nc|netcat|ssh|scp|smbclient|smbmap|enum4linux|ldapsearch|rpcclient|impacket|secretsdump|certutil|reg|schtasks|powershell|pwsh|cmd|bash|sh|python|python3|node|perl|ruby|go|git|docker|kubectl|aws|az|gcloud|nxc|crackmapexec|responder|sec-[a-z-]+|fleet-heartbeat|fleet-progress-watchdog|fleet-fallback|fleet-job|fleet-boss-report|start-fleet-progress-watchdog|mcp|task)\b|(?:\./|\.\\)(?:tools|cyberstrike)|(?:^|[\s"])(?:[A-Za-z]:\\(?:[^"\s]+\\)*[^"\s]+\.(?:exe|cmd|bat|ps1|com))(?=["\s]|$)'

if ($Command) {
    $commandText = $Command.Trim()
    $commandMatched = $false
    if ($proof -and $proof.Contains($commandText)) {
        $commandMatched = $true
    } elseif ($proof -and $commandText.Length -gt 160) {
        # dispatch.md caps PROOF lines at 200 chars; compare the stable prefix.
        $prefix = $commandText.Substring(0, 160)
        if ($proof.Contains($prefix)) { $commandMatched = $true }
    }
    if ($proof -and -not $commandMatched) { $reasons.Add('PROOF_MISMATCH_COMMAND') }
}

$outLines = @()
if ($proof) {
    $outLines = $proof -split "`r?`n" | Where-Object { $_.Trim() -and $_ -notmatch $toolRx }
}
$outTokenRx = '(?i)HTTP/\d|200 OK|301|302|403|404|500|Server:|Content-Type|Content-Length|<html|<\?xml|\{.*\}|refused|econnrefused|could not connect|timed? ?out|no route|not found|open|closed|filtered|active|inactive|uid=|gid=|root:|admin|warning|error|exception|denied|permission|host is up|mac address|nameserver|answer section|authority section|stalled|resumed|blocked|models exhausted|attempt=\d+|fallback=|clock_back|terminal|reason=|stale'
if ($proof -and $proof -notmatch $toolRx) { $reasons.Add('NO_INVOCATION') }
if ($proof -and $proof -match $toolRx -and $outLines.Count -eq 0 -and $proof -notmatch $outTokenRx) { $reasons.Add('NO_RAW_OUTPUT') }

if ($ExitCode -eq 0 -and -not ($StdoutFile -or $StdoutText)) { $reasons.Add('EXIT0_EMPTY_STDOUT') }

$negText = "$proof`n$findings"
$blockRx = '(?i)\b403\b|\b429\b|cloudflare|just a moment|access denied|captcha|\bwaf\b|request blocked|security policy|timed? ?out'
$provenNegativeRx = '(?i)connection refused|could not connect|econnrefused|no route to host|name or service not known'
$platformBlockRx = '(?i)loop-blocked|loop-detector|spam-guard|near-duplicate|duplicate command'
if ($findings -and $findings -match '(?i)^\s*NONE\b' -and $negText -match $blockRx -and $negText -notmatch $provenNegativeRx) {
    $reasons.Add('NEGATIVE_EVIDENCE_BLOCKED')
}
if ($findings -and $findings -match '(?i)^\s*NONE\b' -and $negText -match $platformBlockRx) {
    $reasons.Add('PLATFORM_BLOCKED:NO_TARGET_EVIDENCE')
}

$evidence = "$proof`n$findings"
if ($Expect) {
    foreach ($pat in ($Expect -split ',')) {
        $p = $pat.Trim()
        if ($p -and $evidence -notmatch $p) { $reasons.Add("UNEXPECTED_EVIDENCE:$p") }
    }
}
if ($Forbid) {
    foreach ($pat in ($Forbid -split ',')) {
        $p = $pat.Trim()
        if ($p -and $evidence -match $p) { $reasons.Add("FABRICATION_SUSPECT:$p") }
    }
}

if ($Command) {
    $ledger = [ordered]@{ ts = (Get-Date).ToString('o'); command = $Command.Trim(); hash = Get-SHA256Hex $Command.Trim(); verdict = if ($reasons.Count -eq 0) { 'pass' } else { 'reject' }; auditExit = if ($reasons.Count -eq 0) { 0 } else { 1 } }
    $dir = Split-Path -Parent $StatePath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $duplicate = $false
    $repeatAllowed = $AllowRepeat -or ($Command -match '(?i)fleet-(heartbeat|progress-watchdog|fallback|job|boss-report)\.ps1|start-fleet-progress-watchdog\.ps1')
    if (-not $repeatAllowed -and (Test-Path -LiteralPath $StatePath)) {
        $prior = @(Get-Content -LiteralPath $StatePath -ErrorAction SilentlyContinue)
        foreach ($line in $prior) {
            $row = Read-LedgerRow $line
            if ($row -and $row.hash -and $row.hash -eq $ledger.hash) {
                $reasons.Add('DUPLICATE_COMMAND')
                $duplicate = $true
                break
            }
        }
    }
    # A rejected duplicate must never be appended as a second row.
    if (-not $duplicate) {
        Add-Content -LiteralPath $StatePath -Value ($ledger | ConvertTo-Json -Compress) -Encoding utf8
    }
}

$verdict = if ($reasons.Count -eq 0) { 'PASS' } else { 'REJECT' }
$exitCode = if ($verdict -eq 'PASS') { 0 } else { 1 }

# Optional Jev decision triage: advisory only. Never changes $exitCode, never touches the ledger.
if ($JevTriage -or $JevDryRun) {
    $placeholderRx = '(?i)<(command|cmd|proof|output|stdout|state|report|target|url|host|ip)>|\bTBD\b|\bTODO\b|placeholder|REPLACE_ME'
    $ambiguous = $false
    if ($verdict -ne 'PASS') {
        foreach ($r in $reasons) {
            if ($r -match '(?i)^(DUPLICATE_COMMAND|EXIT0_EMPTY_STDOUT|NO_RAW_OUTPUT|NO_INVOCATION|SCHEMA:MISSING_PROOF|PROOF_MISMATCH_COMMAND)') { $ambiguous = $true; break }
        }
        if (-not $ambiguous -and $status -and $status -match '(?i)^blocked\b') { $ambiguous = $true }
        if (-not $ambiguous -and $proof -and $proof -match $placeholderRx) { $ambiguous = $true }
    }
    if ($ambiguous) {
        $jevQuestions = @{
            triage = @{
                type         = 'choice'
                instructions = 'Classify why this audit report failed or is ambiguous.'
                criteria     = [ordered]@{
                    genuine_block    = 'Target or network genuinely blocked the action; the evidence is real but incomplete'
                    worker_failure   = 'The worker crashed, stalled, or produced no usable raw output'
                    waf_or_filter    = 'A WAF, proxy, or rate limiter altered or denied the request'
                    malformed_report = 'The report text itself is malformed, duplicated, or uses placeholders'
                }
            }
        }
        $jevQuestionsJson = $jevQuestions | ConvertTo-Json -Depth 8 -Compress
        $jevState = @(
            "audit_verdict=$verdict"
            "audit_exit=$exitCode"
            "status=$status"
            "reasons=$($reasons -join '; ')"
            "primary_command=$Command"
            "stdout_captured=$([bool]($StdoutFile -or $StdoutText))"
            "proof=$proof"
            "findings=$findings"
            "next=$nextv"
        ) -join "`n"
        $jevPayload = @{ model = 'jev-1.13-free'; state = $jevState; questions = $jevQuestions } | ConvertTo-Json -Depth 8 -Compress
        if ($JevDryRun) {
            $jevPayload
            exit $exitCode
        }
        $jevPath = Join-Path $repo 'tools/jev.ps1'
        $jev = Invoke-JevTriageCall -StateText $jevState -QuestionsJson $jevQuestionsJson -JevPath $jevPath
        if ($jev.ok) {
            [Console]::Error.WriteLine("[JEV] decision=$($jev.label) confidence=$($jev.confidence)")
        } else {
            $msg = [string]$jev.error
            if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 120) }
            [Console]::Error.WriteLine("[JEV] skipped: $msg")
        }
    }
}

if ($Json) {
    [ordered]@{ verdict = $verdict; status = $status; findings = $findings; reasons = @($reasons) } | ConvertTo-Json -Compress
} else {
    "[AUDIT: $verdict] report=$Report status=$status findings=$(if ($findings) { 1 } else { 0 })" + $(if ($reasons.Count -gt 0) { " reasons=[$($reasons -join '; ')]" } else { '' })
}
exit $exitCode
