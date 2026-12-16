# opencode-web-supervisor.ps1
# Keeps the opencode web backend alive on http://127.0.0.1:4096.
# If the server process dies (terminal closed, crash, kill), it is restarted
# automatically after 3 seconds. If port 4096 is already held by another
# process, this supervisor waits instead of starting a duplicate.
#
# Start hidden:  powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File tools\opencode-web-supervisor.ps1
# Stop:          stop the powershell process running this script, then stop the opencode serve child.

$ErrorActionPreference = "Continue"

$exe    = "C:\Users\emili\AppData\Roaming\npm\node_modules\opencode-ai\bin\opencode.exe"
$port   = 4096
$logDir = "C:\xampp\htdocs\opencode-cli\.opencode\cache"
$log    = Join-Path $logDir "opencode-web-supervisor.log"
$out    = Join-Path $logDir "opencode-web.out.log"
$err    = Join-Path $logDir "opencode-web.err.log"

New-Item -ItemType Directory -Force -Path $logDir | Out-Null

# The project record for this workspace still points its worktree at the old
# pre-2026-09-25 temp location. If Windows clears Temp, every /api/reference call
# 500s and the web composer silently cannot send. Recreate it on every start.
$worktree = "C:\Users\emili\AppData\Local\Temp\opencode\opencode-CLI-attacker"

function Write-SupLog([string]$message) {
    Add-Content -Path $log -Value ("{0} {1}" -f (Get-Date -Format "yyyy-MM-ddTHH:mm:ss"), $message)
}

if (-not (Test-Path $worktree)) {
    New-Item -ItemType Directory -Force -Path $worktree | Out-Null
    Write-SupLog "recreated missing project worktree: $worktree"
}

if (-not (Test-Path $exe)) {
    Write-SupLog "FATAL: opencode.exe not found at $exe"
    exit 1
}

Write-SupLog "supervisor started (pid $PID, port $port)"

while ($true) {
    $listen = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
    if ($listen) {
        Write-SupLog "port $port already held by pid $($listen[0].OwningProcess) - waiting"
        Start-Sleep -Seconds 10
        continue
    }

    Write-SupLog "starting: $exe serve --port $port"
    $proc = Start-Process -FilePath $exe -ArgumentList "serve", "--port", $port `
        -WorkingDirectory "C:\xampp\htdocs\opencode-cli" `
        -RedirectStandardOutput $out -RedirectStandardError $err `
        -WindowStyle Hidden -PassThru

    $proc.WaitForExit()
    Write-SupLog "server pid $($proc.Id) exited (code=$($proc.ExitCode)) - restarting in 3s"
    Start-Sleep -Seconds 3
}
