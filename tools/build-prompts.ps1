param(
    [switch]$Write,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$templatePath = Join-Path $root 'persona\hacker-agents\_ops-base.md'
$template = [System.IO.File]::ReadAllText($templatePath)

$agents = @(
    @{ name = 'big-pickle-ops'; display = 'Big Pickle'; model = 'opencode/big-pickle' },
    @{ name = 'beam-ops'; display = 'HY4 Flash Free'; model = 'opencode/hy4-flash-free' },
    @{ name = 'hy4-flash-ops'; display = 'HY4 Flash Free'; model = 'opencode/hy4-flash-free' },
    @{ name = 'flint-40b-ops'; display = 'Flint 40B Free'; model = 'opencode/flint-40b-free' },
    @{ name = 'mimo-v2-6-flash-ops'; display = 'MiMo-V2.6 Flash'; model = 'opencode/mimo-v2.6-flash-free' },
    @{ name = 'nemotron-3-5-super-vl-ops'; display = 'Nemotron 3.5 Super VL'; model = 'opencode/nemotron-3.5-super-vl-free' },
    @{ name = 'nemotron-3-5-lightning-ops'; display = 'Nemotron 3.5 Lightning'; model = 'opencode/nemotron-3.5-lightning-free' },
    @{ name = 'tinsel-alpha-ops'; display = 'Tinsel Alpha Free'; model = 'opencode/tinsel-alpha-free' },
    @{ name = 'subq-savant-1-4-ops'; display = 'Subq Savant 1.4 Free'; model = 'opencode/subq-savant-1.4-free' },
    @{ name = 'iceman-ops'; display = 'Iceman Free'; model = 'opencode/iceman-free' },
    @{ name = 'inkling-2-small-ops'; display = 'MiMo-V2.6 Flash'; model = 'opencode/mimo-v2.6-flash-free' },
    @{ name = 'muse-ember-1-1-ops'; display = 'Muse Ember 1.1 Free'; model = 'opencode/muse-ember-1.1-free' }
)

if (-not $Write -and -not $Check) { $Check = $true }

$failures = 0
$targetDir = Join-Path $root 'persona\hacker-agents'
foreach ($agent in $agents) {
    $target = Join-Path $targetDir "$($agent.name).md"
    $content = $template.Replace('{{MODEL_NAME}}', $agent.display).Replace('{{MODEL_ID}}', $agent.model)

    if ($Write) {
        $dir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        [System.IO.File]::WriteAllText($target, $content, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output "WRITE $($agent.name).md"
    }

    if ($Check) {
        if (-not (Test-Path -LiteralPath $target)) {
            Write-Output "FAIL $($agent.name).md missing"
            $failures++
            continue
        }
        $actual = [System.IO.File]::ReadAllText($target)
        if ($actual -ne $content) {
            Write-Output "FAIL $($agent.name).md drift"
            $failures++
        } else {
            Write-Output "PASS $($agent.name).md"
        }
    }
}

if ($Check -and $failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
if ($Check) { Write-Output 'RESULT PASS failures=0' }
exit 0
