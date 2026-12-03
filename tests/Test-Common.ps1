# Shared assertion helpers for WinCare read-only tests. Dot-source from each test script.

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) { $script:Passed++; Write-Host ('  PASS  ' + $Name) -ForegroundColor Green }
    else            { $script:Failed++; Write-Host ('  FAIL  ' + $Name) -ForegroundColor Red }
}

function Invoke-TestStep {
    param([string]$Name, [scriptblock]$Body)
    try { & $Body }
    catch { $script:Failed++; Write-Host ('  FAIL  {0} -> {1}' -f $Name, $_.Exception.Message) -ForegroundColor Red }
}

function Complete-Tests {
    param([string]$Suite)
    Write-Host ''
    $color = 'Green'
    if ($script:Failed -gt 0) { $color = 'Red' }
    Write-Host ('{0}: {1} passed, {2} failed' -f $Suite, $script:Passed, $script:Failed) -ForegroundColor $color
    if ($script:Failed -gt 0) { exit 1 } else { exit 0 }
}

$TestRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
foreach ($m in @('Common', 'System', 'Process', 'Services')) {
    Import-Module (Join-Path (Join-Path $TestRoot 'modules') ($m + '.psm1')) -Force -DisableNameChecking
}
Initialize-WinCare -Root $TestRoot
