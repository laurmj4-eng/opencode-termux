$lines = Get-Content 'C:\xampp\htdocs\opencode-cli\piso-evidence\findings.jsonl'
$suspect = @()
foreach ($line in $lines) {
    $json = $line | ConvertFrom-Json
    if ($json.status -eq "confirmed") {
        $ev = $json.evidence
        # Check for raw artifact indicators: direct server responses, packet captures, hex dumps, raw JSON
        $hasRawArtifact = $false
        if ($ev -match 'ack 431\[.*\]') { $hasRawArtifact = $true }
        if ($ev -match '431\{.*\}') { $hasRawArtifact = $true }
        if ($ev -match '42\[.*\]') { $hasRawArtifact = $true }
        if ($ev -match 'K\[0x[0-9a-f]+\]') { $hasRawArtifact = $true }
        if ($ev -match '@main-\d+') { $hasRawArtifact = $true }
        if ($ev -match '@sub-\d+') { $hasRawArtifact = $true }
        if ($ev -match 'socketIO\.emit') { $hasRawArtifact = $true }
        if ($ev -match 'emit K\[0x') { $hasRawArtifact = $true }
        if ($ev -match '\d+-byte') { $hasRawArtifact = $true }
        if ($ev -match 'sha256=') { $hasRawArtifact = $true }
        if ($ev -match 'base64') { $hasRawArtifact = $true }
        if ($ev -match '0x[0-9a-f]{4,}') { $hasRawArtifact = $true }
        if ($ev -match '\{".*":') { $hasRawArtifact = $true }  # raw JSON object
        
        if (-not $hasRawArtifact) {
            $suspect += "$($json.ts) | $($json.target) | $($json.class) | $ev"
        }
    }
}
if ($suspect.Count -gt 0) {
    Write-Host "SUSPECT (confirmed but possibly inferential - no raw artifact quote):"
    $suspect | ForEach-Object { Write-Host $_ }
    Write-Host "Count: $($suspect.Count)"
} else {
    Write-Host "No suspect entries found"
}