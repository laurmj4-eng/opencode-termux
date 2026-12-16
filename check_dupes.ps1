$lines = Get-Content 'C:\xampp\htdocs\opencode-cli\piso-evidence\findings.jsonl'
$entries = @{}
foreach ($line in $lines) {
    $json = $line | ConvertFrom-Json
    $key = $json.class + "|" + $json.target
    if ($entries.ContainsKey($key)) {
        $entries[$key]++
    } else {
        $entries[$key] = 1
    }
}
$entries.GetEnumerator() | Where-Object { $_.Value -gt 1 } | ForEach-Object {
    Write-Host "DUPLICATE: $($_.Key) - count: $($_.Value)"
}