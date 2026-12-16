$c = [IO.File]::ReadAllText('C:\Users\emili\AppData\Local\Temp\opencode\_submain.js')
$patterns = @("55904", "HTSR", "admin", "Admin", "ADMIN")
foreach ($p in $patterns) {
    $i = $c.IndexOf($p)
    if ($i -ge 0) {
        $s = [math]::Max(0, $i - 100)
        $l = [math]::Min(300, $c.Length - $s)
        Write-Host "FOUND: $p at index $i"
        Write-Host $c.Substring($s, $l)
        Write-Host "---"
    } else {
        Write-Host "NOT FOUND: $p"
    }
}