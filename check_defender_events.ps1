$events = Get-WinEvent -LogName 'Microsoft-Windows-Windows Defender/Operational' -MaxEvents 30 -ErrorAction SilentlyContinue
$filtered = $events | Where-Object { $_.Id -in @(1000,1001,1002,1150,1151,2000,2001) }
$filtered | Select-Object TimeCreated,Id,@{n='Msg';e={($_.Message -split "`n")[0]}} | Format-Table -AutoSize