$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$jev = Join-Path $root 'tools/jev.ps1'
$tmp = Join-Path $env:TEMP ('jev-cache-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Child([string]$script, [string[]]$arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script @arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ Exit = $code; Output = ($output -join "`n") }
}

function Get-SHA256Hex([string]$value) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($value)
    $hash = [System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

$state = 'cache fixture: blocked target, incomplete proof'
$questions = '{"triage":{"type":"choice","instructions":"Classify","criteria":{"genuine_block":"blocked","worker_failure":"failed"}}}'
$qfile = Join-Path $tmp 'questions.json'
[IO.File]::WriteAllText($qfile, $questions, (New-Object System.Text.UTF8Encoding($false)))

$endpoint = 'https://opencode.ai/inference/systemone/v1/systemone'
$model = 'jev-1.13-free'
$qRaw = [IO.File]::ReadAllText($qfile)
$key = Get-SHA256Hex ("v1`n" + $endpoint + "`n" + $model + "`n" + $state + "`n" + $qRaw)
$cacheFile = Join-Path $tmp ($key + '.json')
$response = [ordered]@{
    model = 'jev-1.13'
    answers = [ordered]@{
        triage = [ordered]@{
            type = 'choice'
            choice = 'genuine_block'
            confidence = 0.91
            probabilities = [ordered]@{ genuine_block = 0.91; worker_failure = 0.09 }
        }
    }
}
$cacheRecord = [ordered]@{
    ts = [DateTime]::UtcNow.ToString('o')
    endpoint = $endpoint
    model = $model
    response = $response
}
[IO.File]::WriteAllText($cacheFile, ($cacheRecord | ConvertTo-Json -Depth 20 -Compress), (New-Object System.Text.UTF8Encoding($false)))

$savedKey = $env:OPENCODE_API_KEY
$savedProfile = $env:USERPROFILE
$emptyProfile = Join-Path $tmp 'empty-profile'
New-Item -ItemType Directory -Path $emptyProfile -Force | Out-Null
$env:OPENCODE_API_KEY = ''
$env:USERPROFILE = $emptyProfile

try {
    $cacheRaw = Invoke-Child $jev @('-State', $state, '-QuestionsFile', $qfile, '-CacheDir', $tmp, '-Raw')
    Assert-True ($cacheRaw.Exit -eq 0) 'C1 cache hit exits 0 without a key'
    Assert-True ($cacheRaw.Output -match '"genuine_block"') 'C2 cache hit returns raw JSON'

    $cacheText = Invoke-Child $jev @('-State', $state, '-QuestionsFile', $qfile, '-CacheDir', $tmp)
    Assert-True ($cacheText.Exit -eq 0) 'C3 formatted cache hit exits 0'
    Assert-True ($cacheText.Output -match 'triage\s+genuine_block') 'C4 formatted cache hit renders the choice'

    $backoff = [ordered]@{
        at = [DateTime]::UtcNow.ToString('o')
        until = [DateTime]::UtcNow.AddMinutes(5).ToString('o')
        endpoint = $endpoint
        model = $model
        reason = 'HTTP 429 fixture'
    }
    [IO.File]::WriteAllText((Join-Path $tmp 'backoff.json'), ($backoff | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $blocked = Invoke-Child $jev @('-State', $state, '-QuestionsFile', $qfile, '-CacheDir', $tmp)
    Assert-True ($blocked.Exit -ne 0) 'B1 active backoff blocks the call'
    Assert-True ($blocked.Output -match '\[JEV: SKIPPED\] backoff') 'B2 backoff reason is explicit'

    $forced = Invoke-Child $jev @('-State', $state, '-QuestionsFile', $qfile, '-CacheDir', $tmp, '-Force')
    Assert-True ($forced.Exit -ne 0) 'B3 force still fails without a key'
    Assert-True ($forced.Output -notmatch '\[JEV: SKIPPED\] backoff') 'B4 force bypasses the backoff marker'
    Assert-True ($forced.Output -match 'Request failed: No -Key') 'B5 force reaches key resolution'

    $missingProfile = Join-Path $tmp 'missing-key-profile'
    $missingAccountDir = Join-Path $missingProfile '.config\opencode'
    New-Item -ItemType Directory -Path $missingAccountDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $missingAccountDir 'opencode-accounts.json') -Encoding utf8 -Value '{"activeAccountId":"a","accounts":[{"id":"a"}]}'
    $env:USERPROFILE = $missingProfile
    $missingKey = Invoke-Child $jev @('-State', 'missing key state', '-QuestionsFile', $qfile, '-CacheDir', $tmp, '-Force')
    $env:USERPROFILE = $emptyProfile
    Assert-True ($missingKey.Exit -ne 0) 'B8 account without apiKey fails closed'
    Assert-True ($missingKey.Output -match 'no apiKey') 'B9 account without apiKey has a clear error'

    $expired = [ordered]@{
        at = [DateTime]::UtcNow.AddMinutes(-10).ToString('o')
        until = [DateTime]::UtcNow.AddMinutes(-5).ToString('o')
        endpoint = $endpoint
        model = $model
        reason = 'HTTP 429 fixture'
    }
    [IO.File]::WriteAllText((Join-Path $tmp 'backoff.json'), ($expired | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $afterExpiry = Invoke-Child $jev @('-State', 'uncached state', '-QuestionsFile', $qfile, '-CacheDir', $tmp, '-NoCache')
    Assert-True ($afterExpiry.Exit -ne 0) 'B6 expired backoff does not block'
    Assert-True ($afterExpiry.Output -match 'Request failed: No -Key') 'B7 expired backoff reaches key resolution'

    $old = [ordered]@{
        ts = [DateTime]::UtcNow.AddHours(-1).ToString('o')
        endpoint = $endpoint
        model = $model
        response = $response
    }
    [IO.File]::WriteAllText($cacheFile, ($old | ConvertTo-Json -Depth 20 -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Remove-Item -LiteralPath (Join-Path $tmp 'backoff.json') -Force -ErrorAction SilentlyContinue
    $stale = Invoke-Child $jev @('-State', $state, '-QuestionsFile', $qfile, '-CacheDir', $tmp)
    Assert-True ($stale.Exit -ne 0) 'C5 stale cache is not served'
    Assert-True ($stale.Output -match 'Request failed: No -Key') 'C6 stale cache falls through to key resolution'
} finally {
    $env:OPENCODE_API_KEY = $savedKey
    $env:USERPROFILE = $savedProfile
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
Write-Output 'RESULT PASS failures=0'
exit 0
