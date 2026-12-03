# Read-only tests for Explorer.psm1, TaskHost.psm1 and Shutdown.psm1.
# Does NOT restart Explorer, clear caches or schedule a restart.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
foreach ($m in @('Explorer', 'TaskHost', 'Shutdown')) {
    Import-Module (Join-Path (Join-Path $TestRoot 'modules') ($m + '.psm1')) -Force -DisableNameChecking
}
Write-Host 'Phase 2 module tests' -ForegroundColor Cyan

Invoke-TestStep 'Explorer status' {
    $s = Get-WinCareExplorerStatus
    Assert-True ($s.InstancesInSession -ge 1) 'Explorer runs in the current session'
    Assert-True ($null -ne $s.ShellStartTime) 'Shell start time is readable'
}

Invoke-TestStep 'Shell extensions' {
    $all = Get-WinCareShellExtensions -IncludeMicrosoft
    Assert-True ($all.Count -gt 0) "Shell extension handlers enumerated ($($all.Count))"
    $third = Get-WinCareShellExtensions
    Assert-True ($third.Count -le $all.Count) 'Third-party list is a subset'
    $cache = Get-WinCareExplorerCacheInfo
    Assert-True ($cache.ThumbnailFiles -ge 0) 'Thumbnail cache info readable'
}

Invoke-TestStep 'Task Host' {
    $r = Get-WinCareTaskHostDiagnostics -SkipFailedTasks
    Assert-True ($null -ne $r.RunningTasks) 'Running tasks query completes'
    Assert-True ($r.Findings.Count -ge 1) 'Task Host findings produced'
    Assert-True ((Get-WinCareTaskResultText -Code 2147942402) -like 'File not found*') 'Task result codes translate'
}

Invoke-TestStep 'Shutdown analysis' {
    $tl = Get-WinCareSystemTimeline -Since (Get-Date).AddDays(-30)
    Assert-True (@($tl | Where-Object { $_.Kind -eq 'BootStart' }).Count -ge 1) 'At least one boot in 30 days (Kernel-General 12)'
    $h = Get-WinCareRestartHistory -Timeline $tl
    Assert-True ($null -ne $h) 'Restart history completes'
    $done = @($h | Where-Object { $_.Outcome -eq 'Completed' -and $null -ne $_.TotalToLogonSec })
    if ($done.Count -gt 0) {
        Assert-True ($done[0].TotalToLogonSec -gt 0 -and $done[0].TotalToLogonSec -lt 7200) 'Restart duration is plausible'
    }
    $r = New-WinCareShutdownReport -Days 30 -NoExport
    Assert-True ($null -ne $r.Findings) 'Shutdown report produces findings'
}

Complete-Tests -Suite 'Test-Phase2'
