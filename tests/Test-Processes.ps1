# Read-only tests for Process.psm1. Never terminates any process.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
Write-Host 'Process module tests' -ForegroundColor Cyan

Invoke-TestStep 'Sample' {
    $s = Get-WinCareProcessSample -SampleSeconds 1
    Assert-True ($s.Count -gt 10) "Process sample has entries ($($s.Count))"
    $withCpu = @($s | Where-Object { $null -ne $_.CpuPercent })
    Assert-True ($withCpu.Count -gt 0) 'CPU percent computed for accessible processes'
    $over = @($withCpu | Where-Object { $_.CpuPercent -gt 100 })
    Assert-True ($over.Count -eq 0) 'No process exceeds 100% normalized CPU'

    $crit = Get-WinCareCriticalProcessStatus -Sample $s
    Assert-True ($crit.Count -eq @((Get-WinCareConfig).monitoredProcesses).Count) 'One row per monitored process'
    $exp = $crit | Where-Object { $_.Name -eq 'explorer' }
    Assert-True ($exp.Instances -ge 1) 'explorer.exe is running in the interactive session'

    $top = Get-WinCareTopProcesses -By Memory -Top 5 -Sample $s
    Assert-True ($top.Count -eq 5) 'Top memory returns 5 rows'
    Assert-True ($top[0].PrivateMB -ge $top[4].PrivateMB) 'Top memory is sorted descending'
}

Invoke-TestStep 'Crash history' {
    $h = Get-WinCareCrashHistory -Days 30
    Assert-True ($null -ne $h) 'Crash history query completes'
    $sum = Get-WinCareCrashSummary -History $h
    Assert-True ($null -ne $sum) 'Crash summary completes'
}

Complete-Tests -Suite 'Test-Processes'
