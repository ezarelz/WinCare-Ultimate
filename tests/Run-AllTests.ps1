# Runs every read-only test suite in a separate process and reports the overall result.
$exe = 'powershell.exe'
if ($PSVersionTable.PSEdition -eq 'Core') { $exe = 'pwsh.exe' }
$failed = 0
foreach ($t in @('Test-System.ps1', 'Test-Processes.ps1', 'Test-Services.ps1', 'Test-Phase2.ps1', 'Test-Repair.ps1', 'Test-Optimizer.ps1')) {
    Write-Host ''
    & $exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $t)
    if ($LASTEXITCODE -ne 0) { $failed++ }
}
Write-Host ''
if ($failed -eq 0) { Write-Host 'ALL SUITES PASSED' -ForegroundColor Green; exit 0 }
Write-Host ('{0} suite(s) failed' -f $failed) -ForegroundColor Red
exit 1
