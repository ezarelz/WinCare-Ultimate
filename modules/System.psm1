# WinCare Ultimate - System.psm1
# Operating system, CPU, memory, disk, uptime and pending-reboot diagnostics. Read-only.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking

$script:DashboardCache = $null
$script:DashboardTime  = [datetime]::MinValue

function Get-WinCareOsInfo {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    $cv = $null
    try { $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop } catch { }

    $ubr = $null; $display = $null
    if ($cv) {
        if ($cv.PSObject.Properties['UBR'])            { $ubr = $cv.UBR }
        if ($cv.PSObject.Properties['DisplayVersion']) { $display = $cv.DisplayVersion }
    }
    $build = [string]$os.BuildNumber
    if ($null -ne $ubr) { $build = '{0}.{1}' -f $os.BuildNumber, $ubr }

    return [pscustomobject]@{
        Caption        = $os.Caption
        Version        = $os.Version
        DisplayVersion = $display
        Build          = $build
        Architecture   = $os.OSArchitecture
        InstallDate    = $os.InstallDate
        LastBoot       = $os.LastBootUpTime
        Uptime         = ((Get-Date) - $os.LastBootUpTime)
        ComputerName   = $cs.Name
        Manufacturer   = $cs.Manufacturer
        Model          = $cs.Model
        Domain         = $cs.Domain
        PartOfDomain   = [bool]$cs.PartOfDomain
        LogicalCpus    = [int]$cs.NumberOfLogicalProcessors
    }
}

function Get-WinCareCpuUsage {
    # Uses perf classes (names are not localized, unlike Get-Counter paths).
    try {
        $p = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        return [int]$p.PercentProcessorTime
    } catch {
        $cpus = @(Get-CimInstance -ClassName Win32_Processor)
        $avg  = ($cpus | Measure-Object -Property LoadPercentage -Average).Average
        if ($null -eq $avg) { return -1 }
        return [int]$avg
    }
}

function Get-WinCareCpuInfo {
    $cpus = @(Get-CimInstance -ClassName Win32_Processor)
    $c = $cpus[0]
    return [pscustomobject]@{
        Name              = ($c.Name -replace '\s+', ' ').Trim()
        Sockets           = $cpus.Count
        Cores             = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
        LogicalProcessors = ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
        MaxClockMHz       = $c.MaxClockSpeed
        CurrentClockMHz   = $c.CurrentClockSpeed
        UsagePercent      = (Get-WinCareCpuUsage)
    }
}

function Get-WinCareMemoryStatus {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $totalBytes = [double]$os.TotalVisibleMemorySize * 1KB
    $freeBytes  = [double]$os.FreePhysicalMemory * 1KB
    $usedBytes  = $totalBytes - $freeBytes

    $committed = $null; $limit = $null; $pagesIn = $null; $nonPaged = $null; $cache = $null
    try {
        $m = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
        $committed = [double]$m.CommittedBytes
        $limit     = [double]$m.CommitLimit
        $pagesIn   = [double]$m.PagesInputPersec
        $nonPaged  = [double]$m.PoolNonpagedBytes
        $cache     = [double]$m.CacheBytes
    } catch { }

    $commitPct = $null
    if ($limit -and $limit -gt 0) { $commitPct = [Math]::Round(($committed / $limit) * 100, 1) }

    return [pscustomobject]@{
        TotalBytes        = $totalBytes
        UsedBytes         = $usedBytes
        AvailableBytes    = $freeBytes
        UsedPercent       = [Math]::Round(($usedBytes / $totalBytes) * 100, 1)
        CommittedBytes    = $committed
        CommitLimitBytes  = $limit
        CommitPercent     = $commitPct
        HardFaultsPerSec  = $pagesIn
        NonPagedPoolBytes = $nonPaged
        CacheBytes        = $cache
    }
}

function Get-WinCareDiskStatus {
    $volumes = @()
    foreach ($v in @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3')) {
        $freePct = $null
        if ($v.Size -gt 0) { $freePct = [Math]::Round(([double]$v.FreeSpace / [double]$v.Size) * 100, 1) }
        $volumes += [pscustomobject]@{
            Drive       = $v.DeviceID
            Label       = $v.VolumeName
            FileSystem  = $v.FileSystem
            SizeBytes   = [double]$v.Size
            FreeBytes   = [double]$v.FreeSpace
            FreePercent = $freePct
        }
    }

    $physical = @()
    $isAdmin = Test-WinCareAdmin
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            $rel = $null
            if ($isAdmin) {
                try { $rel = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
            }
            $temp = $null; $wear = $null; $readErr = $null
            if ($rel) {
                $temp = $rel.Temperature
                $wear = $rel.Wear
                $readErr = $rel.ReadErrorsUncorrected
            }
            $physical += [pscustomobject]@{
                FriendlyName      = $d.FriendlyName
                MediaType         = [string]$d.MediaType
                BusType           = [string]$d.BusType
                SizeBytes         = [double]$d.Size
                HealthStatus      = [string]$d.HealthStatus
                OperationalStatus = (@($d.OperationalStatus) -join ', ')
                TemperatureC      = $temp
                WearPercent       = $wear
                ReadErrorsUncorr  = $readErr
            }
        }
    } catch {
        Write-WinCareLog -Level 'WARN' -Message ('Get-PhysicalDisk failed: ' + $_.Exception.Message)
    }

    return [pscustomobject]@{
        Volumes             = $volumes
        PhysicalDisks       = $physical
        ReliabilityIncluded = $isAdmin
    }
}

function Get-WinCarePendingReboot {
    $reasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        $reasons += 'Component Based Servicing (Windows component update)'
    }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        $reasons += 'Windows Update'
    }
    try {
        $sm = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction Stop
        if ($sm.PSObject.Properties['PendingFileRenameOperations'] -and $sm.PendingFileRenameOperations) {
            $reasons += 'Pending file rename operations'
        }
    } catch { }
    return [pscustomobject]@{
        IsPending = ($reasons.Count -gt 0)
        Reasons   = $reasons
    }
}

function Get-WinCareSystemFindings {
    param($Os, $Cpu, $Memory, $Disk, $Reboot)
    $cfg = Get-WinCareConfig -Name 'config'
    $t = $cfg.thresholds
    $f = @()

    if ($Os.Uptime.TotalDays -ge 7) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Uptime' `
            -Message ('System has been running for {0}. Fast Startup or long uptime can carry over leaked resources.' -f (Format-WCTimeSpan $Os.Uptime)) `
            -Recommendation 'Use Restart (not Shut down) to fully reload the kernel and drivers.'
    }
    if ($Cpu.UsagePercent -ge 85) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'CPU' -Message ('CPU usage is high at the moment of sampling ({0}%).' -f $Cpu.UsagePercent) `
            -Recommendation 'Open Process Monitor > Top CPU to see which process is responsible.'
    }
    if ($Memory.UsedPercent -ge $t.systemMemoryPercentWarn) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Memory' -Message ('Physical memory usage is {0}%.' -f $Memory.UsedPercent) `
            -Recommendation 'Check Process Monitor > Top Memory. Do not use "RAM cleaner" tools.'
    }
    if ($null -ne $Memory.CommitPercent -and $Memory.CommitPercent -ge 90) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Memory' -Message ('Commit charge is {0}% of the commit limit. Applications may fail to allocate memory.' -f $Memory.CommitPercent) `
            -Recommendation 'Close heavy applications and verify the page file is system-managed.'
    }
    if ($null -ne $Memory.HardFaultsPerSec -and $Memory.HardFaultsPerSec -ge 500) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Memory' -Message ('High hard-fault rate in this sample ({0:N0}/s): the system is reading memory pages back from disk.' -f $Memory.HardFaultsPerSec) `
            -Recommendation 'Indicates memory pressure. Re-check over time before concluding.'
    }
    foreach ($v in $Disk.Volumes) {
        if ($null -ne $v.FreePercent -and $v.FreePercent -lt $t.diskFreePercentWarn) {
            $sev = 'Warning'
            if ($v.FreePercent -lt 5) { $sev = 'Critical' }
            $f += New-WinCareFinding -Severity $sev -Area 'Storage' -Message ('Drive {0} has only {1}% free ({2}).' -f $v.Drive, $v.FreePercent, (Format-WCBytes $v.FreeBytes)) `
                -Recommendation 'Low free space slows Windows Update, paging and SSD performance. Free at least 15%.'
        }
    }
    foreach ($d in $Disk.PhysicalDisks) {
        if ($d.HealthStatus -and $d.HealthStatus -ne 'Healthy') {
            $f += New-WinCareFinding -Severity 'Critical' -Area 'Disk' -Message ('Physical disk "{0}" reports health {1} ({2}).' -f $d.FriendlyName, $d.HealthStatus, $d.OperationalStatus) `
                -Recommendation 'Back up data now. A failing disk is a common cause of severe slowness.'
        }
        if ($d.MediaType -eq 'HDD') {
            $f += New-WinCareFinding -Severity 'Info' -Area 'Disk' -Message ('"{0}" is a mechanical HDD.' -f $d.FriendlyName) `
                -Recommendation 'Windows 11 on an HDD is inherently slow; an SSD upgrade gives the largest improvement.'
        }
        if ($null -ne $d.WearPercent -and $d.WearPercent -ge 80) {
            $f += New-WinCareFinding -Severity 'Warning' -Area 'Disk' -Message ('SSD "{0}" wear level is {1}%.' -f $d.FriendlyName, $d.WearPercent)
        }
    }
    if ($Reboot.IsPending) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Reboot' -Message ('A restart is pending: ' + ($Reboot.Reasons -join '; ')) `
            -Recommendation 'Restart before running repairs or measuring performance.'
    }
    return $f
}

function Get-WinCareSystemOverview {
    Write-WCProgress -Activity 'System Overview' -Status 'Operating system' -Percent 10
    $os = Get-WinCareOsInfo
    Write-WCProgress -Activity 'System Overview' -Status 'CPU' -Percent 30
    $cpu = Get-WinCareCpuInfo
    Write-WCProgress -Activity 'System Overview' -Status 'Memory' -Percent 50
    $mem = Get-WinCareMemoryStatus
    Write-WCProgress -Activity 'System Overview' -Status 'Disks' -Percent 70
    $disk = Get-WinCareDiskStatus
    Write-WCProgress -Activity 'System Overview' -Status 'Pending reboot' -Percent 90
    $reboot = Get-WinCarePendingReboot
    Complete-WCProgress -Activity 'System Overview'

    $findings = @(Get-WinCareSystemFindings -Os $os -Cpu $cpu -Memory $mem -Disk $disk -Reboot $reboot)
    return [pscustomobject]@{
        OperatingSystem = $os
        Cpu             = $cpu
        Memory          = $mem
        Disk            = $disk
        PendingReboot   = $reboot
        Findings        = $findings
    }
}

function Show-WinCareSystemOverview {
    param($Overview)
    if (-not $Overview) { $Overview = Get-WinCareSystemOverview }
    $o = $Overview.OperatingSystem

    Write-WCTitle 'SYSTEM OVERVIEW'
    Write-WCSection 'Operating System'
    Write-WCKeyValue 'Edition' $o.Caption
    Write-WCKeyValue 'Version' ('{0} (build {1})' -f $o.DisplayVersion, $o.Build)
    Write-WCKeyValue 'Computer' ('{0} - {1} {2}' -f $o.ComputerName, $o.Manufacturer, $o.Model)
    Write-WCKeyValue 'Domain joined' $o.PartOfDomain
    Write-WCKeyValue 'Last boot' $o.LastBoot
    Write-WCKeyValue 'Uptime' (Format-WCTimeSpan $o.Uptime)

    Write-WCSection 'CPU'
    $c = $Overview.Cpu
    Write-WCKeyValue 'Processor' $c.Name
    Write-WCKeyValue 'Cores / Threads' ('{0} / {1}' -f $c.Cores, $c.LogicalProcessors)
    $cc = [ConsoleColor]::Green
    if ($c.UsagePercent -ge 85) { $cc = [ConsoleColor]::Red } elseif ($c.UsagePercent -ge 60) { $cc = [ConsoleColor]::Yellow }
    Write-WCKeyValue 'Usage (sample)' ('{0}%' -f $c.UsagePercent) $cc

    Write-WCSection 'Memory'
    $m = $Overview.Memory
    $mc = [ConsoleColor]::Green
    if ($m.UsedPercent -ge 85) { $mc = [ConsoleColor]::Red } elseif ($m.UsedPercent -ge 70) { $mc = [ConsoleColor]::Yellow }
    Write-WCKeyValue 'Physical' ('{0} used of {1} ({2}%)' -f (Format-WCBytes $m.UsedBytes), (Format-WCBytes $m.TotalBytes), $m.UsedPercent) $mc
    if ($null -ne $m.CommitPercent) {
        Write-WCKeyValue 'Commit charge' ('{0} of {1} ({2}%)' -f (Format-WCBytes $m.CommittedBytes), (Format-WCBytes $m.CommitLimitBytes), $m.CommitPercent)
    }
    if ($null -ne $m.HardFaultsPerSec) { Write-WCKeyValue 'Hard faults/sec' ('{0:N0}' -f $m.HardFaultsPerSec) }

    Write-WCSection 'Storage'
    foreach ($v in $Overview.Disk.Volumes) {
        $vc = [ConsoleColor]::Green
        if ($v.FreePercent -lt 5) { $vc = [ConsoleColor]::Red } elseif ($v.FreePercent -lt 15) { $vc = [ConsoleColor]::Yellow }
        Write-WCKeyValue ('Volume ' + $v.Drive) ('{0} free of {1} ({2}%) {3}' -f (Format-WCBytes $v.FreeBytes), (Format-WCBytes $v.SizeBytes), $v.FreePercent, $v.FileSystem) $vc
    }
    foreach ($d in $Overview.Disk.PhysicalDisks) {
        $hc = [ConsoleColor]::Green
        if ($d.HealthStatus -ne 'Healthy') { $hc = [ConsoleColor]::Red }
        $extra = ''
        if ($null -ne $d.TemperatureC) { $extra += (' Temp {0}C' -f $d.TemperatureC) }
        if ($null -ne $d.WearPercent)  { $extra += (' Wear {0}%' -f $d.WearPercent) }
        Write-WCKeyValue 'Disk' ('{0} [{1}/{2}, {3}] {4}{5}' -f $d.FriendlyName, $d.MediaType, $d.BusType, (Format-WCBytes $d.SizeBytes), $d.HealthStatus, $extra) $hc
    }
    if (-not $Overview.Disk.ReliabilityIncluded) {
        Write-WCInfo 'Disk temperature and wear counters require Administrator.'
    }

    Write-WCSection 'Pending Restart'
    if ($Overview.PendingReboot.IsPending) { Write-WCWarn ($Overview.PendingReboot.Reasons -join '; ') }
    else { Write-WCOk 'No restart pending.' }

    Write-WCSection 'Findings'
    Write-WCFindings -Findings $Overview.Findings
}

function Get-WinCareDashboard {
    # Lightweight status for the menu header. Cached for 10 seconds.
    param([switch]$Force)
    if (-not $Force -and $script:DashboardCache -and ((Get-Date) - $script:DashboardTime).TotalSeconds -lt 10) {
        return $script:DashboardCache
    }
    $os  = Get-WinCareOsInfo
    $cpu = Get-WinCareCpuUsage
    $mem = Get-WinCareMemoryStatus

    $diskState = 'Unknown'
    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
        $bad = @($disks | Where-Object { [string]$_.HealthStatus -ne 'Healthy' })
        if ($bad.Count -eq 0) { $diskState = 'Healthy ({0} disk(s))' -f $disks.Count }
        else { $diskState = '{0} disk(s) NOT healthy' -f $bad.Count }
    } catch { }

    $reboot = Get-WinCarePendingReboot
    $status = 'OK'
    if ($reboot.IsPending) { $status = 'Restart pending' }
    if ($mem.UsedPercent -ge 90 -or $diskState -like '*NOT*') { $status = 'Attention needed' }

    $script:DashboardCache = [pscustomobject]@{
        Windows    = ('{0} {1} (build {2})' -f ($os.Caption -replace 'Microsoft ', ''), $os.DisplayVersion, $os.Build)
        IsAdmin    = (Test-WinCareAdmin)
        CpuPercent = $cpu
        RamText    = ('{0}% ({1} / {2})' -f $mem.UsedPercent, (Format-WCBytes $mem.UsedBytes), (Format-WCBytes $mem.TotalBytes))
        RamPercent = $mem.UsedPercent
        DiskHealth = $diskState
        Uptime     = (Format-WCTimeSpan $os.Uptime)
        Status     = $status
    }
    $script:DashboardTime = Get-Date
    return $script:DashboardCache
}

Export-ModuleMember -Function *-WinCare*
