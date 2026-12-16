[CmdletBinding()]
param(
    [string]$Source = "C:\Users\emili\AppData\Local\Temp\opencode\cs-a2",
    [string]$Dest = "C:\xampp\htdocs\opencode-cli\.opencode\skills",
    [string]$ExpectedSha = "54a798831d2266a3ca61ce68a7acb80b81160d57"
)
$ErrorActionPreference = 'Stop'

$names = @(
    'performing-active-directory-penetration-test',
    'exploiting-adcs-with-certipy',
    'exploiting-aws-with-pacu',
    'enumerating-cloud-with-cloudfox',
    'conducting-cloud-penetration-testing',
    'testing-api-for-broken-object-level-authorization',
    'exploiting-mass-assignment-in-rest-apis',
    'exploiting-http-request-smuggling',
    'exploiting-jwt-algorithm-confusion-attack',
    'attacking-oauth-with-device-code-phishing',
    'exploiting-oauth-misconfiguration',
    'performing-kubernetes-penetration-testing',
    'escaping-containers-to-host',
    'performing-api-rate-limiting-bypass',
    'conducting-internal-network-penetration-test'
)

$head = (& git -C $Source rev-parse HEAD).Trim()
if ($head -ne $ExpectedSha) { throw "source SHA mismatch: $head" }

$created = New-Object System.Collections.Generic.List[string]
foreach ($n in $names) {
    $srcFile = Join-Path $Source "skills\$n\SKILL.md"
    if (-not (Test-Path -LiteralPath $srcFile)) { throw "missing source: $n" }
    $dstDir = Join-Path $Dest $n
    if (Test-Path -LiteralPath $dstDir) { throw "destination exists: $n" }

    $raw = Get-Content -LiteralPath $srcFile -Raw
    if ($raw -notmatch '^---\r?\n') { throw "no frontmatter: $n" }
    $lines = $raw -split "`r?`n"

    $descIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^description:') { $descIdx = $i; break }
    }
    if ($descIdx -lt 0) { throw "no description: $n" }

    $end = $descIdx + 1
    while ($end -lt $lines.Count -and ($lines[$end] -match '^\s')) { $end++ }

    $firstLine = ($lines[$descIdx] -replace '^description:\s*', '').Trim()
    $cont = ''
    if ($end -gt ($descIdx + 1)) { $cont = ($lines[($descIdx + 1)..($end - 1)] -join ' ') }
    $descRaw = ($firstLine + ' ' + $cont) -replace '^[>|][+-]?\s*', ''
    $descClean = ($descRaw -replace '\s+', ' ').Trim()
    $descClean = $descClean.Trim("'").Trim('"').Trim()

    $first = $descClean
    if ($descClean -match '^(.*?[\.\?\!])\s') { $first = $Matches[1] }
    if ($first.Length -gt 300) { $first = $first.Substring(0, 297).TrimEnd() + '...' }
    $firstYaml = $first -replace "'", "''"

    $newLines = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $descIdx; $i++) { $newLines.Add($lines[$i]) }
    $newLines.Add("description: '$firstYaml'")
    $newLines.Add("source: mukul975/Anthropic-Cybersecurity-Skills@$ExpectedSha/skills/$n")
    for ($i = $end; $i -lt $lines.Count; $i++) { $newLines.Add($lines[$i]) }
    $out = ($newLines -join "`r`n")

    New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
    $dstFile = Join-Path $dstDir 'SKILL.md'
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($dstFile, $out, $utf8)

    $created.Add($n)
    "{0} desc_chars={1} total_chars={2}" -f $n, $first.Length, $out.Length
}

"CREATED=$($created.Count) DEST=$Dest"
if ($created.Count -ne $names.Count) { throw "created count mismatch" }

foreach ($n in $names) {
    $dir = Join-Path $Dest $n
    $files = @(Get-ChildItem -LiteralPath $dir -Recurse -File)
    if ($files.Count -ne 1 -or $files[0].Name -ne 'SKILL.md') { throw "unexpected files in: $n" }
    $t = Get-Content -LiteralPath $files[0].FullName -Raw
    if ($t -notmatch "(?m)^name:\s*$([regex]::Escape($n))\s*$") { throw "name mismatch: $n" }
    if ($t -notmatch '(?m)^source:\s*mukul975/') { throw "missing source: $n" }
    if ($t -match '(?m)^description:\s*.{0,3}$') { throw "empty description: $n" }
}
"ASSERT_OK files=15 scripts=0"
