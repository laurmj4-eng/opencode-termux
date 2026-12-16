# ==============================================================================
#  PowerShell Profile - Smooth & Fast Setup
#  Oh My Posh + PSReadLine + Smart Aliases + Dev Shortcuts
# ==============================================================================

# --- Ensure User Bin & WindowsApps paths are present in PATH ---
if (-not (Get-Command oh-my-posh -ErrorAction SilentlyContinue)) {
    $env:PATH = "$env:LOCALAPPDATA\Microsoft\WindowsApps;$env:USERPROFILE\.bun\bin;$env:APPDATA\npm;$env:USERPROFILE\go\bin;$env:PATH"
}

# --- Oh My Posh Prompt ---
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) {
    if (-not $env:POSH_THEMES_PATH -or -not (Test-Path "$env:POSH_THEMES_PATH")) {
        $defaultThemes = "C:\Program Files\WindowsApps\ohmyposh.cli_30.6.5.0_x64__96v55e8n804z4\themes"
        if (Test-Path $defaultThemes) {
            $env:POSH_THEMES_PATH = $defaultThemes
        }
    }
    
    if ($env:POSH_THEMES_PATH -and (Test-Path "$env:POSH_THEMES_PATH\catppuccin_macchiato.omp.json")) {
        oh-my-posh init pwsh --config "$env:POSH_THEMES_PATH\catppuccin_macchiato.omp.json" | Invoke-Expression
    } else {
        oh-my-posh init pwsh | Invoke-Expression
    }
}

# --- PSReadLine - Smart Autocomplete & History ---
if ((Get-Module -ListAvailable -Name PSReadLine) -and (-not [Console]::IsOutputRedirected)) {
    Import-Module PSReadLine

    Set-PSReadLineOption -PredictionSource HistoryAndPlugin
    Set-PSReadLineOption -PredictionViewStyle ListView
    Set-PSReadLineOption -EditMode Windows

    Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
    Set-PSReadLineKeyHandler -Key UpArrow -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Key DownArrow -Function HistorySearchForward
    Set-PSReadLineKeyHandler -Key Ctrl+d -Function DeleteCharOrExit
    Set-PSReadLineKeyHandler -Key Ctrl+z -Function Undo

    Set-PSReadLineOption -Colors @{
        Command            = '#cba6f7'
        Parameter          = '#89dceb'
        Operator           = '#89dceb'
        Variable           = '#cdd6f4'
        String             = '#a6e3a1'
        Number             = '#fab387'
        Type               = '#f38ba8'
        Comment            = '#6c7086'
        Keyword            = '#cba6f7'
        Error              = '#f38ba8'
        InlinePrediction   = '#585b70'
        ListPrediction     = '#cba6f7'
    }

    Set-PSReadLineOption -MaximumHistoryCount 10000
    Set-PSReadLineOption -HistorySearchCursorMovesToEnd
    Set-PSReadLineOption -HistoryNoDuplicates
}

# --- Faster Directory Navigation ---
function .. { Set-Location .. }
function ... { Set-Location ..\.. }
function .... { Set-Location ..\..\.. }
function ~ { Set-Location $HOME }

# --- General Aliases ---
Set-Alias -Name which -Value Get-Command
Set-Alias -Name grep -Value Select-String

function ll { Get-ChildItem -Force @args }
function la { Get-ChildItem -Force -Hidden @args }

# --- Git Shortcuts ---
function gs   { git status @args }
function ga   { git add @args }
function gc   { git commit -m @args }
function gp   { git push @args }
function gl   { git pull @args }
function gd   { git diff @args }
function gco  { git checkout @args }
function gb   { git branch @args }
function glog { git log --oneline --graph --decorate --all @args }

# --- Laravel Shortcuts ---
function art   { php artisan @args }
function tinker { php artisan tinker }
function mig   { php artisan migrate @args }
function serve { php artisan serve @args }
function cache {
    php artisan cache:clear
    php artisan config:clear
    php artisan view:clear
    php artisan route:clear
    Write-Host "All caches cleared!" -ForegroundColor Green
}
function fresh { php artisan migrate:fresh --seed @args }
function cdu   { composer dump-autoload @args }

# --- Node / NPM ---
function ni { npm install @args }
function nd { npm run dev @args }
function nb { npm run build @args }
function nr { npm run @args }

# --- Network ---
function myip  { (Invoke-RestMethod "https://api.ipify.org?format=json").ip }
function fport { param($port) netstat -ano | Select-String ":$port " }

# --- Directory Shortcuts ---
function www  { Set-Location "C:\xampp\htdocs" }
function proj { Set-Location "C:\xampp\htdocs\3rdlaravel" }
function desk { Set-Location "$HOME\Desktop" }

# --- Utilities ---
function mkcd {
    param([string]$dir)
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-Location $dir
}

function fkill {
    param([string]$name)
    Get-Process $name -ErrorAction SilentlyContinue | Stop-Process -Force
    Write-Host "Killed: $name" -ForegroundColor Red
}

function reload { . $PROFILE; Write-Host "Profile reloaded!" -ForegroundColor Green }

function sysinfo {
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor
    $mem = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $free = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    Write-Host "`n System Info" -ForegroundColor Magenta
    Write-Host "  OS:  $($os.Caption)" -ForegroundColor Cyan
    Write-Host "  CPU: $($cpu.Name)" -ForegroundColor Cyan
    Write-Host "  RAM: ${free}GB free / ${mem}GB total`n" -ForegroundColor Cyan
}

# --- CyberStrike TUI Wrapper ---
function cyberstrike {
    if ($args[0] -eq 'run') {
        $rest = $args[1..($args.Length-1)]
        node "C:\Users\emili\cyberstrike-tui\index.js" @rest
    } else {
        Push-Location "C:\cyberstrike"
        bun run packages/cyberstrike/src/index.ts @args
        Pop-Location
    }
}
# Fix python alias - ensure real Python is used, not Microsoft Store
Remove-Item Alias:python -Force -ErrorAction SilentlyContinue
Set-Alias -Name python -Value "C:\Users\emili\AppData\Local\Programs\Python\Python312\python.exe" -Scope Global -Force

# Fix Python output buffering — so Django shows the server link immediately
$env:PYTHONUNBUFFERED = "1"

# --- OpenCode with Dashboard ---
function opencode {
    $port = 8099
    $url = "http://localhost:$port"
    
    # Start dashboard if not running
    try {
        $null = Invoke-WebRequest -Uri "$url/api/accounts" -TimeoutSec 2 -ErrorAction Stop
    } catch {
        Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "cd /d C:\xampp\htdocs\opencode-cli\dashboard && bun run src/server.ts" -WindowStyle Hidden
        for ($i = 0; $i -lt 15; $i++) {
            Start-Sleep -Milliseconds 300
            try {
                $null = Invoke-WebRequest -Uri "$url/api/accounts" -TimeoutSec 1 -ErrorAction Stop
                break
            } catch {}
        }
    }
    
    # Open browser
    Start-Process $url
    
    # Run opencode
    & "C:\Users\emili\AppData\Roaming\npm\opencode.cmd" @args
}
