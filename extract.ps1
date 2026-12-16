$c = [IO.File]::ReadAllText('C:\Users\emili\AppData\Local\Temp\opencode\dash_decoded.js')
$i = $c.IndexOf('redeembtn')
if ($i -ge 0) {
    $s = [math]::Max(0, $i - 500)
    $l = [math]::Min(2000, $c.Length - $s)
    $c.Substring($s, $l)
}