[CmdletBinding()]
param(
    [switch]$Next,
    [int]$Index = -1
)

$configDir = "$HOME\.config\opencode"
$accountsFile = "$configDir\opencode-accounts.json"
$authFile = "$HOME\.local\share\opencode\auth.json"
$liveConfig = "$configDir\opencode.jsonc"

if (-not (Test-Path $accountsFile) -or -not (Test-Path $authFile)) {
    Write-Error "Accounts or auth file missing."
    return
}

$accountsObj = Get-Content $accountsFile -Raw | ConvertFrom-Json
$authObj = Get-Content $authFile -Raw | ConvertFrom-Json
$accounts = $accountsObj.accounts

# A masked placeholder ("oc_...abcd") or a truncated key is not a credential.
# Writing one into auth.json makes every model request fail as "Invalid credential".
function Test-UsableApiKey {
    param([string]$Key)
    if (-not $Key) { return $false }
    if ($Key.Contains('...') -or $Key.Contains('*')) { return $false }
    return ($Key.Length -ge 20)
}

$currentKey = $authObj.opencode.key
$currentIndex = -1
for ($i = 0; $i -lt $accounts.Count; $i++) {
    if ($accounts[$i].apiKey -eq $currentKey) {
        $currentIndex = $i
        break
    }
}

$targetIndex = -1
if ($Index -ge 0 -and $Index -lt $accounts.Count) {
    $targetIndex = $Index
} else {
    for ($step = 1; $step -le $accounts.Count; $step++) {
        $cand = ($currentIndex + $step) % $accounts.Count
        if ($accounts[$cand].enabled -ne $false -and (Test-UsableApiKey $accounts[$cand].apiKey)) {
            $targetIndex = $cand
            break
        }
    }
}

if ($targetIndex -lt 0) {
    Write-Error "No eligible enabled account with a full API key found."
    return
}
if (-not (Test-UsableApiKey $accounts[$targetIndex].apiKey)) {
    Write-Error "Account #$($targetIndex + 1) holds a masked or truncated key - refusing to write it to auth.json."
    return
}

$targetAcc = $accounts[$targetIndex]
$oldEmail = if ($currentIndex -ge 0) { $accounts[$currentIndex].email } else { "unknown" }
$newEmail = $targetAcc.email
$newKey = $targetAcc.apiKey

$authObj.opencode.key = $newKey
$authObj.opencode.type = "api"
$authJson = $authObj | ConvertTo-Json -Depth 5
$tmpAuth = "$authFile.tmp-$([Guid]::NewGuid())"

# UTF-8 WITHOUT BOM
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($tmpAuth, $authJson, $utf8NoBom)
Move-Item -Path $tmpAuth -Destination $authFile -Force

$targetAcc.lastUsed = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$accountsObj.activeIndex = $targetIndex
$accJson = $accountsObj | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($accountsFile, $accJson, $utf8NoBom)

if (Test-Path $liveConfig) {
    try {
        $cfgText = [System.IO.File]::ReadAllText($liveConfig, [System.Text.Encoding]::UTF8)
        if ($cfgText -match '"username"\s*:') {
            $cfgText = $cfgText -replace '"username"\s*:\s*"[^"]*"', "`"username`": `"$newEmail`""
        } else {
            $cfgText = [regex]::new('(?m)^\s*\{').Replace($cfgText, "{`n  `"username`": `"$newEmail`",", 1)
        }
        [System.IO.File]::WriteAllText($liveConfig, $cfgText, $utf8NoBom)
    } catch {}
}

Write-Host "[KEY-ROTATION] Active key switched: $oldEmail -> $newEmail (Account #$($targetIndex + 1) of $($accounts.Count))" -ForegroundColor Green
