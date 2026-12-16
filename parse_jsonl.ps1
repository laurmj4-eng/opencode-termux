$lines = Get-Content 'C:\xampp\htdocs\opencode-cli\piso-evidence\findings.jsonl'
$valid = 0
$invalid = 0
foreach ($line in $lines) {
    try {
        $json = $line | ConvertFrom-Json
        $valid++
    } catch {
        $invalid++
        Write-Host "INVALID: $line"
    }
}
Write-Host "Valid: $valid, Invalid: $invalid"