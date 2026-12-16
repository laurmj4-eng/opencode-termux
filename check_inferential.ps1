$lines = Get-Content 'C:\xampp\htdocs\opencode-cli\piso-evidence\findings.jsonl'
$suspect = @()
foreach ($line in $lines) {
    $json = $line | ConvertFrom-Json
    if ($json.status -eq "confirmed") {
        $ev = $json.evidence
        # Check if evidence looks like raw artifact (contains raw response data, packet captures, etc.)
        # Inferential evidence often uses words like "tested", "proven", "verified", "confirmed" without raw data
        # Raw evidence typically has: ack 431[...], raw JSON, byte counts, hex dumps, etc.
        $hasRawArtifact = $ev -match 'ack 431\[' -or $ev -match '431\[' -or $ev -match '42\[' -or $ev -match '0x[0-9a-f]+' -or $ev -match '\d+ bytes' -or $ev -match 'sha256=' -or $ev -match 'base64' -or $ev -match 'raw' -or $ev -match 'capture' -or $ev -match 'dump' -or $ev -match 'hex' -or $ev -match 'packet' -or $ev -match 'response' -or $ev -match 'request' -or $ev -match 'emit' -or $ev -match 'socketIO' -or $ev -match 'K\[0x' -or $ev -match '@main-' -or $ev -match '@sub-'
        if (-not $hasRawArtifact) {
            $suspect += "$($json.ts) | $($json.target) | $($json.class) | $ev"
        }
    }
}
if ($suspect.Count -gt 0) {
    Write-Host "SUSPECT (confirmed but possibly inferential):"
    $suspect | ForEach-Object { Write-Host $_ }
} else {
    Write-Host "No suspect entries found"
}