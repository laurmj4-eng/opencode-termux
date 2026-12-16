$errors = @()
$i = 0
Get-Content C:\xampp\htdocs\opencode-cli\chmsu-evidence\findings.jsonl | ForEach-Object {
    $i++
    try {
        $_ | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $line = $_
        if ($line.Length -gt 120) { $line = $line.Substring(0,120) }
        $errors += "${i}: $line"
    }
}
"Total lines: $i"
"Parse failures: $($errors.Count)"
$errors