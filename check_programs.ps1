$d = 'C:\Users\emili\AppData\Local\Programs'
if (Test-Path $d) {
    $files = Get-ChildItem $d -Recurse -ErrorAction SilentlyContinue
    $c = $files.Count
    $s = [math]::Round(($files | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
    Write-Host "$d : Count=$c SizeMB=$s"
} else {
    Write-Host "$d : NOT FOUND"
}