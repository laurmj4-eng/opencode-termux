<#
    redact-evidence.ps1 - P0 evidence redaction, pass 2.

    Pass 1 only rewrote JSON *key names* (a property called "password" had its
    value blanked) and skipped every other string.  The actual secret values
    live inside free-text evidence strings ("DB_PASSWORD=[REDACTED]"),
    so they survived redaction untouched.

    This pass walks the parsed JSON and applies the value regexes to EVERY
    string value (recursively), and applies the same regexes to lines that are
    not valid JSON so no line is left with a raw secret.

    Rules applied to every string value (in this order):
      1  Authorization: Bearer <token>            -> Authorization: Bearer [REDACTED]
      1b Authorization: Basic  <base64>           -> Authorization: Basic [REDACTED]
      2  X-API-KEY: <key>                         -> X-API-KEY: [REDACTED]
      3  scheme://user:pass@host                  -> scheme://[REDACTED]@host
      4  <key> = <value>   (key holds a secret word)
         -> <key>=[REDACTED]      (key name preserved, value dropped)

    Rule 4 is the operator's pattern
      (?i)\b(password|passwd|pwd|secret|token|api[_-]?key|client[_-]?secret|jwt)\b
      \s*[:=]\s*["']?([^"'\s,}]+)   ->  $1=[REDACTED]
    widened so compound key names match too: the bare \b(password) form does
    NOT match "DB_PASSWORD" ("_" is a word character, so there is no word
    boundary), and the acceptance target is exactly DB_PASSWORD / JWT_SECRET /
    client_secret / API_KEY.  The widened form keys off the whole key token
    and accepts 'pass' (SMTP_PASS, DB_PASS) and 'auth' (authCode / OTP).
    "authorization" is excluded from rule 4 - rules 1/1b own that shape.
    Quoted values may contain spaces (they are consumed as a unit).

    Usage:
      powershell -NoProfile -ExecutionPolicy Bypass -File tools\redact-evidence.ps1
    Reads   chmsu-evidence/findings.raw.jsonl.bak   (intact original)
    Writes  chmsu-evidence/findings.jsonl
    Backs up the previous output to chmsu-evidence/findings.pre-redact2.bak
#>
param(
  [string]$InPath     = "chmsu-evidence/findings.raw.jsonl.bak",
  [string]$OutPath    = "chmsu-evidence/findings.jsonl",
  [string]$BackupPath = "chmsu-evidence/findings.pre-redact2.bak"
)

$ErrorActionPreference = "Stop"

$repoRoot = if ($PSScriptRoot) { Split-Path -Parent $PSScriptRoot } else { (Get-Location).Path }
function Resolve-RepoPath([string]$p) {
  if ([System.IO.Path]::IsPathRooted($p)) { return $p }
  return (Join-Path $repoRoot $p)
}

$inFile  = Resolve-RepoPath $InPath
$outFile = Resolve-RepoPath $OutPath
$bakFile = Resolve-RepoPath $BackupPath

if (-not (Test-Path -LiteralPath $inFile)) { throw "Missing input: $inFile" }

# ---------------------------------------------------------------------------
# Secret vocabulary
#   key-name rule : pass-1 list (substring test on the JSON property name)
#   value rule    : operator word list + pass + auth (authorization excluded)
# ---------------------------------------------------------------------------
$script:SecretKeyNameRe = '(?i)(password|passwd|pwd|pass|secret|token|api[_-]?key|client[_-]?secret|jwt)'
$script:SecretWordRe    = '(?i)(password|passwd|pwd|pass|secret|token|api[_-]?key|client[_-]?secret|jwt|auth)'

# Raw provider-token prefixes; these need no key=value context to be secret.
$script:RawTokenRules = @(
  @{ Name='google';   Pattern='(?i)AIza[0-9A-Za-z_-]{20,}' },
  @{ Name='opencode'; Pattern='(?i)oc_sk_[A-Za-z0-9]+' },
  @{ Name='github';   Pattern='(?i)ghp_[0-9A-Za-z]{20,}' },
  @{ Name='sk';       Pattern='(?i)sk-[0-9A-Za-z]{20,}' },
  @{ Name='slack';    Pattern='(?i)xox[baprs]-[0-9A-Za-z-]{10,}' }
)
$script:RawTokenRe = '(?i)(AIza[0-9A-Za-z_-]{20,}|oc_sk_[A-Za-z0-9]+|ghp_[0-9A-Za-z]{20,}|sk-[0-9A-Za-z]{20,}|xox[baprs]-[0-9A-Za-z-]{10,})'

# key = value. Arrays and quoted values are consumed as a unit so every
# element is dropped, not just the first token.
$script:AssignRe = [regex]'(?<k>[A-Za-z][A-Za-z0-9]*(?:[._-][A-Za-z0-9]+)*)\s*[:=]\s*(?<v>\[[^\]]*\]|"(?:\\.|[^"])*"|''(?:\\.|[^''])*''|[^\s,}\]]+)'

function Test-SecretKey([string]$k) {
  if ($k -match '(?i)^authorization$') { return $false }
  # CSRF_TOKEN_NAME and similar *_NAME fields are labels, not secret values.
  if ($k -match '(?i)_NAME$') { return $false }
  return ($k -match $script:SecretWordRe)
}

function Apply-SecretRules([string]$s) {
  if ([string]::IsNullOrEmpty($s)) { return $s }
  # 1  Authorization: Bearer <jwt>
  $s = [regex]::Replace($s, '(?i)(Authorization\s*:\s*Bearer\s+)([A-Za-z0-9._~+/-]+=*)', '$1[REDACTED]')
  # 1b Authorization: Basic <base64>
  $s = [regex]::Replace($s, '(?i)(Authorization\s*:\s*Basic\s+)([A-Za-z0-9+/=]{8,})', '$1[REDACTED]')
  # 2  X-API-KEY: <key>
  $s = [regex]::Replace($s, '(?i)(X-API-KEY\s*:\s*)([^\s,;]+)', '$1[REDACTED]')
  # 2b raw provider-token prefixes, including values inside escaped JSON.
  foreach ($rule in $script:RawTokenRules) {
    $s = [regex]::Replace($s, $rule.Pattern, "[REDACTED:$($rule.Name)]")
  }
  # 3  credentials embedded in a URL
  $s = [regex]::Replace($s, '(://)[^\s:/@]+:[^\s:/@]+@', '$1[REDACTED]@')
  # 4  key = value where the key carries a secret word
  $s = $script:AssignRe.Replace($s, {
      param($m)
      $k = $m.Groups['k'].Value
      $v = $m.Groups['v'].Value.Trim('"', "'")
      if (-not (Test-SecretKey $k)) { return $m.Value }
      if ($v -eq '' -or $v -eq '[REDACTED]' -or $v -eq 'REDACTED') { return $m.Value }
      return "$k=[REDACTED]"
    })
  return $s
}

function Redact-Node([object]$node) {
  if ($null -eq $node) { return $node }
  if ($node -is [string]) {
    $new = Apply-SecretRules $node
    if ($new -ne $node) { $script:changed = $true }
    return $new
  }
  if ($node -is [System.Collections.IDictionary]) {
    foreach ($k in @($node.Keys)) {
      $v = $node[$k]
      if ($k -match $script:SecretKeyNameRe) {
        $node[$k] = "[REDACTED]"; $script:changed = $true
      } else {
        $node[$k] = Redact-Node $v
      }
    }
    return $node
  }
  if ($node -is [pscustomobject]) {
    foreach ($p in $node.PSObject.Properties) {
      $k = $p.Name; $v = $p.Value
      if ($k -match $script:SecretKeyNameRe) {
        $p.Value = "[REDACTED]"; $script:changed = $true
      } else {
        $p.Value = Redact-Node $v
      }
    }
    return $node
  }
  if ($node -is [System.Collections.IEnumerable]) {
    for ($i = 0; $i -lt @($node).Count; $i++) { $node[$i] = Redact-Node $node[$i] }
    return $node
  }
  return $node
}

# ---------------------------------------------------------------------------
# Raw-secret census: counts key=value pairs whose VALUE is still a literal
# secret.  A value of "[REDACTED]" is not raw.  This is the metric the
# acceptance test cares about - key-name mentions are NOT proof of redaction.
# ---------------------------------------------------------------------------
$script:RawKeys = @('DB_PASSWORD','JWT_SECRET','client_secret','CLIENT_SECRET','API_KEY','API-KEY','password','token','OTHER')

function Get-RawSecretCounts([string[]]$lines) {
  # ordinal (case-sensitive) dictionary: 'client_secret' and 'CLIENT_SECRET'
  # are two different keys and must not collide.
  $counts = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([System.StringComparer]::Ordinal)
  foreach ($rk in $script:RawKeys) { $counts[$rk] = 0 }
  foreach ($line in $lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    foreach ($m in $script:AssignRe.Matches($line)) {
      $k = $m.Groups['k'].Value
      $v = $m.Groups['v'].Value.Trim('"', "'")
      if ($v -eq '' -or $v -eq '[REDACTED]' -or $v -eq 'REDACTED') { continue }
      if (-not (Test-SecretKey $k)) { continue }
      if     ($k -match '(?i)db[_-]?password')            { $counts['DB_PASSWORD']++ }
      elseif ($k -match '(?i)jwt[_-]?secret|jwt.*secret') { $counts['JWT_SECRET']++ }
      elseif ($k -match '(?i)client[_-]?secret') {
        if ($k -ceq 'client_secret') { $counts['client_secret']++ } else { $counts['CLIENT_SECRET']++ }
      }
      elseif ($k -match '(?i)api[_-]?key') {
        if ($k -match '-') { $counts['API-KEY']++ } else { $counts['API_KEY']++ }
      }
      elseif ($k -match '(?i)pass(word|wd)?')              { $counts['password']++ }
      elseif ($k -match '(?i)token')                       { $counts['token']++ }
      else                                                 { $counts['OTHER']++ }
    }
  }
  return $counts
}

# ---------------------------------------------------------------------------
# Read -> redact -> write
# ---------------------------------------------------------------------------
$lines = [System.IO.File]::ReadAllLines($inFile)
$total = $lines.Count
$before = Get-RawSecretCounts $lines
$beforeTokenLines = @($lines | Where-Object { $_ -match $script:RawTokenRe }).Count

$out = New-Object System.Collections.Generic.List[string]
$valid = 0; $invalid = 0; $changedLines = 0
foreach ($line in $lines) {
  if ([string]::IsNullOrWhiteSpace($line)) { $out.Add($line); continue }
  $parsed = $null; $isJson = $true
  try { $parsed = $line | ConvertFrom-Json -ErrorAction Stop } catch { $isJson = $false }
  if ($isJson) {
    $valid++
    $script:changed = $false
    $red = Redact-Node $parsed
    $new = ($red | ConvertTo-Json -Compress -Depth 100)
  } else {
    # invalid JSON: redact the raw text, keep the line intact (one line out)
    $invalid++
    $new = Apply-SecretRules $line
  }
  # Final raw-line pass catches escaped/list-shaped secrets that survive
  # either the parsed-object walk or the invalid-line pass.
  $new = Apply-SecretRules $new
  if ($new -ne $line) { $changedLines++ }
  $out.Add($new)
}

$after = Get-RawSecretCounts $out.ToArray()
$afterTokenLines = @($out | Where-Object { $_ -match $script:RawTokenRe }).Count

# Backup the previous output before overwriting it (never clobber an existing
# backup - the older copy is the more valuable one).
$backupMade = "none"
if (Test-Path -LiteralPath $outFile) {
  $bakTarget = $bakFile
  if (Test-Path -LiteralPath $bakTarget) {
    $n = 1
    do { $bakTarget = "$bakFile.$n"; $n++ } while (Test-Path -LiteralPath $bakTarget)
  }
  Copy-Item -LiteralPath $outFile -Destination $bakTarget -Force
  $backupMade = $bakTarget
}

[System.IO.File]::WriteAllLines($outFile, $out)

Write-Output "IN_FILE=$inFile"
Write-Output "OUT_FILE=$outFile"
Write-Output "BACKUP=$backupMade"
Write-Output "TOTAL_LINES=$total"
Write-Output "VALID_JSON_LINES=$valid"
Write-Output "INVALID_JSON_LINES=$invalid"
Write-Output "REDACTED_LINES=$changedLines"
foreach ($key in $script:RawKeys) {
  Write-Output ("RAWCOUNT {0,-14} before={1,-5} after={2}" -f $key, $before[$key], $after[$key])
}
$sumB = 0; $sumA = 0
foreach ($key in $script:RawKeys) { $sumB += $before[$key]; $sumA += $after[$key] }
Write-Output "RAWCOUNT TOTAL           before=$sumB after=$sumA"
Write-Output "RAWTOKEN_LINES          before=$beforeTokenLines after=$afterTokenLines"
