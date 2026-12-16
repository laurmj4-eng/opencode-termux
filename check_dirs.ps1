$dirs = @(
    "C:\xampp\htdocs",
    "$env:LOCALAPPDATA\npm",
    "$env:USERPROFILE\.cache",
    "C:\Users\emili\AppData\Local\Programs"
)
foreach ($d in $dirs) {
    if (Test-Path $d) {
        $files = Get-ChildItem $d -Recurse -ErrorAction SilentlyContinue
        $count = $files.Count
        $sizeMB = [math]::Round(($files | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
        Write-Host "$d : Count=$count SizeMB=$sizeMB"
    } else {
        Write-Host "$d : NOT FOUND"
    }
}