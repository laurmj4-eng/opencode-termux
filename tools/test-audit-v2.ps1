$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$audit = Join-Path $root 'tools\fleet-audit.ps1'
$tmp = Join-Path $env:TEMP ('fleet-audit-v2-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Run-Audit([string]$reportContent, [string]$command) {
    $reportPath = Join-Path $tmp 'report.txt'
    $stateFile = Join-Path $tmp ('state-' + [guid]::NewGuid().ToString('N') + '.jsonl')
    Set-Content -LiteralPath $reportPath -Encoding utf8 -Value $reportContent
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $audit -Report $reportPath -Command $command -StatePath $stateFile 2>&1
    $code = $LASTEXITCODE
    [pscustomobject]@{ Exit = $code; Output = ($out -join "`n"); StateFile = $stateFile }
}

function Make-V2Report([string]$planId, [string]$parentId, [string]$upstreamArtifacts, [string]$acceptance, [string]$confidence, [string]$proofLine) {
    @"
[REPORT]
STATUS: done
PROOF: $proofLine
PLAN-ID: $planId
PARENT-ID: $parentId
UPSTREAM-ARTIFACTS: $upstreamArtifacts
ACCEPTANCE: $acceptance
CONFIDENCE: $confidence
FINDINGS: test finding
NEXT: next step
"@
}

function Make-V1Report([string]$proofLine) {
    @"
[REPORT]
STATUS: done
PROOF: $proofLine
FINDINGS: test finding
NEXT: next step
"@
}

try {
    # ---- Test 1: v2 report with artifact exists -> exit 0 ----
    Write-Output "=== Test 1: v2 report with artifact exists -> exit 0 ==="
    $artifactPath = Join-Path $tmp 'artifact.txt'
    Set-Content -LiteralPath $artifactPath -Encoding utf8 -Value "test artifact"
    $r1 = Run-Audit (Make-V2Report 'test-plan-001' 'NONE' "$artifactPath" 'test acceptance' 'high' "cmd /c echo open`nopen") "cmd /c echo open"
    Assert-True ($r1.Exit -eq 0) 'v2 report with artifact passes'
    Assert-True (-not ($r1.Output -match 'ARTIFACT_MISSING')) 'no ARTIFACT_MISSING when artifact exists'

    # ---- Test 2: v2 report without artifact -> exit 1 with ARTIFACT_MISSING ----
    Write-Output "=== Test 2: v2 report without artifact -> exit 1 with ARTIFACT_MISSING ==="
    Remove-Item -LiteralPath $artifactPath -Force
    $r2 = Run-Audit (Make-V2Report 'test-plan-002' 'NONE' "$artifactPath" 'test acceptance' 'high' "cmd /c dir $artifactPath`nFile Not Found") "cmd /c dir $artifactPath"
    Assert-True ($r2.Exit -eq 1) 'v2 report without artifact rejects'
    Assert-True ($r2.Output -match 'ARTIFACT_MISSING') 'ARTIFACT_MISSING in output'

    # ---- Test 3: v1 report -> exit 0 with WARN ----
    Write-Output "=== Test 3: v1 report -> exit 0 with WARN ==="
    $r3 = Run-Audit (Make-V1Report "cmd /c echo open`nopen") "cmd /c echo open"
    Assert-True ($r3.Exit -eq 0) 'v1 report accepted with exit 0'
    Assert-True ($r3.Output -match '\[AUDIT: WARN\] v1 report') 'v1 report has WARN label'

    # ---- Test 4: v2 report with NONE upstream artifacts -> exit 0 ----
    Write-Output "=== Test 4: v2 report with UPSTREAM-ARTIFACTS: NONE -> exit 0 ==="
    $r4 = Run-Audit (Make-V2Report 'test-plan-003' 'NONE' 'NONE' 'test acceptance' 'high' "cmd /c echo v2-none`nopen") "cmd /c echo v2-none"
    # artifact may not exist but UPSTREAM-ARTIFACTS is NONE so should pass
    Assert-True ($r4.Exit -eq 0) 'v2 report with NONE artifacts passes'

    Write-Output "=== Results: $($script:failures) failures ==="
    if ($script:failures -gt 0) { exit 1 }
    Write-Output 'RESULT PASS failures=0'
    exit 0
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
