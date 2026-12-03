# Read-only tests for System.psm1. Safe to run on any Windows 11 machine, no elevation needed.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
Write-Host 'System module tests' -ForegroundColor Cyan

Invoke-TestStep 'Config' {
    $cfg = Get-WinCareConfig -Name 'config'
    Assert-True ($null -ne $cfg.thresholds) 'config.json loads with thresholds'
    foreach ($n in 'service-protection', 'optimization-profiles', 'monitoring-settings') {
        Assert-True ($null -ne (Get-WinCareConfig -Name $n)) ("$n.json loads")
    }
}

Invoke-TestStep 'OS info' {
    $os = Get-WinCareOsInfo
    Assert-True ($os.Caption -like '*Windows*') 'OS caption contains Windows'
    Assert-True ($os.Uptime.TotalSeconds -gt 0) 'Uptime is positive'
    Assert-True ($os.LogicalCpus -ge 1) 'Logical CPU count >= 1'
}

Invoke-TestStep 'CPU' {
    $cpu = Get-WinCareCpuUsage
    Assert-True ($cpu -ge 0 -and $cpu -le 100) "CPU usage in range 0-100 ($cpu)"
}

Invoke-TestStep 'Memory' {
    $m = Get-WinCareMemoryStatus
    Assert-True ($m.TotalBytes -gt 1GB) 'Total memory > 1 GB'
    Assert-True ($m.UsedPercent -gt 0 -and $m.UsedPercent -lt 100) "Used percent in range ($($m.UsedPercent))"
}

Invoke-TestStep 'Disk' {
    $d = Get-WinCareDiskStatus
    Assert-True ($d.Volumes.Count -ge 1) 'At least one fixed volume'
    Assert-True ($d.PhysicalDisks.Count -ge 1) 'At least one physical disk reported'
}

Invoke-TestStep 'Overview' {
    $o = Get-WinCareSystemOverview
    Assert-True ($null -ne $o.Findings) 'Overview returns a findings collection'
    $json = $o | ConvertTo-Json -Depth 8
    Assert-True ($json.Length -gt 100) 'Overview serializes to JSON'
}

Complete-Tests -Suite 'Test-System'
