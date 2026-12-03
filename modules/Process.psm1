# WinCare Ultimate - Process.psm1
# Process sampling, critical Windows process health and crash/hang history. Read-only.
# This module never terminates processes.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking

function Get-WinCareProcessSample {
    # Takes two snapshots SampleSeconds apart and computes per-process CPU percent
    # (normalized to all logical processors, like Task Manager).
    param([double]$SampleSeconds = 1.0)

    $logical = [Environment]::ProcessorCount
    $first = @{}
    foreach ($p in (Get-Process)) {
        $cpu = $p.CPU
        if ($null -ne $cpu) { $first[$p.Id] = [double]$cpu }
    }
    $t0 = Get-Date
    Start-Sleep -Milliseconds ([int]($SampleSeconds * 1000))
    $procs = Get-Process
    $elapsed = ((Get-Date) - $t0).TotalSeconds

    $result = foreach ($p in $procs) {
        $cpuPct = $null
        $now = $p.CPU
        if ($null -ne $now -and $first.ContainsKey($p.Id)) {
            $cpuPct = [Math]::Round((([double]$now - $first[$p.Id]) / $elapsed / $logical) * 100, 1)
            if ($cpuPct -lt 0) { $cpuPct = 0 }
        }
        $start = $null
        try { $start = $p.StartTime } catch { }
        $hasWindow = $false
        try { $hasWindow = ($p.MainWindowHandle -ne [IntPtr]::Zero) } catch { }
        $responding = $null
        if ($hasWindow) { try { $responding = $p.Responding } catch { } }

        [pscustomobject]@{
            Name         = $p.ProcessName
            Id           = $p.Id
            CpuPercent   = $cpuPct
            CpuTotalSec  = $now
            WorkingSetMB = [Math]::Round($p.WorkingSet64 / 1MB, 1)
            PrivateMB    = [Math]::Round($p.PrivateMemorySize64 / 1MB, 1)
            Threads      = $p.Threads.Count
            Handles      = $p.HandleCount
            StartTime    = $start
            HasWindow    = $hasWindow
            Responding   = $responding
            SessionId    = $p.SessionId
        }
    }
    return @($result)
}

function Get-WinCareTopProcesses {
    param(
        [ValidateSet('Cpu', 'Memory', 'Handles')][string]$By = 'Cpu',
        [int]$Top = 15,
        [object[]]$Sample
    )
    if (-not $Sample) { $Sample = Get-WinCareProcessSample }
    $prop = switch ($By) { 'Cpu' { 'CpuPercent' } 'Memory' { 'PrivateMB' } 'Handles' { 'Handles' } }
    return @($Sample | Where-Object { $_.Id -ne 0 -and $null -ne $_.$prop } | Sort-Object -Property $prop -Descending | Select-Object -First $Top)
}

function Get-WinCareCriticalProcessStatus {
    param([object[]]$Sample)
    if (-not $Sample) { $Sample = Get-WinCareProcessSample }
    $cfg = Get-WinCareConfig -Name 'config'
    $t = $cfg.thresholds

    $rows = foreach ($name in $cfg.monitoredProcesses) {
        $inst = @($Sample | Where-Object { $_.Name -eq $name })
        if ($inst.Count -eq 0) {
            [pscustomobject]@{
                Name = $name; Instances = 0; CpuPercent = 0; WorkingSetMB = 0; PrivateMB = 0
                Threads = 0; Handles = 0; NotResponding = 0; OldestStart = $null; Status = 'Not running'
            }
            continue
        }
        $cpu  = ($inst | Measure-Object -Property CpuPercent -Sum).Sum
        $ws   = ($inst | Measure-Object -Property WorkingSetMB -Sum).Sum
        $priv = ($inst | Measure-Object -Property PrivateMB -Sum).Sum
        $thr  = ($inst | Measure-Object -Property Threads -Sum).Sum
        $hmax = ($inst | Measure-Object -Property Handles -Maximum).Maximum
        $nr   = @($inst | Where-Object { $_.Responding -eq $false }).Count
        $starts = @($inst | Where-Object { $_.StartTime } | Sort-Object StartTime)
        $oldest = $null
        if ($starts.Count -gt 0) { $oldest = $starts[0].StartTime }

        $status = 'OK'
        $issues = @()
        if ($nr -gt 0) { $issues += 'NOT RESPONDING' }
        # svchost is a host for many services: judge it per instance, not summed.
        if ($name -eq 'svchost') {
            $hot = @($inst | Where-Object { $_.CpuPercent -ge $t.processCpuPercentWarn })
            if ($hot.Count -gt 0) { $issues += ('{0} instance(s) high CPU' -f $hot.Count) }
        } else {
            if ($cpu -ge $t.processCpuPercentWarn) { $issues += 'High CPU' }
            if ($ws -ge $t.processWorkingSetMBWarn) { $issues += 'High memory' }
        }
        if ($hmax -ge $t.processHandleCountWarn) { $issues += 'High handle count (possible leak)' }
        if ($issues.Count -gt 0) { $status = $issues -join ', ' }

        [pscustomobject]@{
            Name          = $name
            Instances     = $inst.Count
            CpuPercent    = [Math]::Round($cpu, 1)
            WorkingSetMB  = [Math]::Round($ws, 0)
            PrivateMB     = [Math]::Round($priv, 0)
            Threads       = $thr
            Handles       = $hmax
            NotResponding = $nr
            OldestStart   = $oldest
            Status        = $status
        }
    }
    return @($rows)
}

function Get-WinCareCrashHistory {
    # Application Error (1000) and Application Hang (1002) events from the Application log.
    param([int]$Days = 7, [string[]]$OnlyNames)
    $since = (Get-Date).AddDays(-$Days)
    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000, 1002; StartTime = $since } -ErrorAction Stop)
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') {
            Write-WinCareLog -Level 'WARN' -Message ('Crash history query failed: ' + $_.Exception.Message)
        }
        return @()
    }

    $rows = foreach ($e in $events) {
        if ($e.ProviderName -ne 'Application Error' -and $e.ProviderName -ne 'Application Hang') { continue }
        $props = $e.Properties
        $app = $null; $module = $null; $code = $null
        if ($props.Count -gt 0) { $app = [string]$props[0].Value }
        if ($e.Id -eq 1000) {
            if ($props.Count -gt 3) { $module = [string]$props[3].Value }
            if ($props.Count -gt 6) { $code = [string]$props[6].Value }
        }
        $type = 'Crash'
        if ($e.Id -eq 1002) { $type = 'Hang' }
        [pscustomobject]@{
            Time        = $e.TimeCreated
            Type        = $type
            Application = $app
            FaultModule = $module
            Exception   = $code
        }
    }
    $rows = @($rows)
    if ($OnlyNames) {
        $wanted = $OnlyNames | ForEach-Object { ($_ -replace '\.exe$', '') + '.exe' }
        $rows = @($rows | Where-Object { $wanted -contains $_.Application })
    }
    return $rows
}

function Get-WinCareCrashSummary {
    param([object[]]$History)
    return @($History | Group-Object Application, Type | ForEach-Object {
        $last = ($_.Group | Sort-Object Time -Descending | Select-Object -First 1)
        $mods = @($_.Group | Where-Object { $_.FaultModule } | Group-Object FaultModule | Sort-Object Count -Descending | Select-Object -First 2 | ForEach-Object { $_.Name })
        [pscustomobject]@{
            Application  = $last.Application
            Type         = $last.Type
            Count        = $_.Count
            LastSeen     = $last.Time
            FaultModules = ($mods -join ', ')
        }
    } | Sort-Object Count -Descending)
}

function Get-WinCareProcessFindings {
    param([object[]]$Critical, [object[]]$CrashSummary, [object[]]$TopCpu)
    $f = @()
    $explorer = $Critical | Where-Object { $_.Name -eq 'explorer' }
    if ($explorer -and $explorer.Instances -eq 0) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Explorer' -Message 'explorer.exe is not running (no taskbar/desktop shell).' `
            -Recommendation 'Start it from Task Manager > Run new task > explorer.exe. Explorer repair arrives in Phase 2.'
    }
    foreach ($c in $Critical) {
        if ($c.Instances -gt 0 -and $c.Status -ne 'OK') {
            $f += New-WinCareFinding -Severity 'Warning' -Area $c.Name -Message $c.Status
        }
    }
    foreach ($s in $CrashSummary) {
        if ($s.Count -ge 3) {
            $f += New-WinCareFinding -Severity 'Warning' -Area 'Stability' `
                -Message ('{0} recorded {1} {2} event(s), last at {3}. Fault module: {4}' -f $s.Application, $s.Count, $s.Type.ToLower(), $s.LastSeen, $s.FaultModules)
        }
    }
    foreach ($p in $TopCpu) {
        if ($p.CpuPercent -ge 50) {
            $f += New-WinCareFinding -Severity 'Warning' -Area 'CPU' -Message ('{0} (PID {1}) is using {2}% CPU in this sample.' -f $p.Name, $p.Id, $p.CpuPercent)
        }
    }
    return $f
}

function Show-WinCareProcessTable {
    param([object[]]$Rows, [string[]]$Columns)
    if (-not $Rows -or $Rows.Count -eq 0) { Write-WCInfo 'No data.'; return }
    $Rows | Format-Table -Property $Columns -AutoSize | Out-String -Width 200 | Out-Host
}

function Start-WinCareLiveMonitor {
    # Refreshes system CPU/RAM and the top processes. Press Q (or Ctrl+C) to stop.
    param([int]$IntervalSeconds = 3, [int]$Top = 10)
    $keyAvailable = $true
    try { [void][Console]::KeyAvailable } catch { $keyAvailable = $false }
    $iteration = 0
    while ($true) {
        $iteration++
        $sample = Get-WinCareProcessSample -SampleSeconds 1
        $cpu = Get-WinCareCpuUsage
        $os = Get-CimInstance -ClassName Win32_OperatingSystem
        $memPct = [Math]::Round((1 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize)) * 100, 1)
        Clear-Host
        Write-WCTitle ('LIVE MONITOR  (refresh {0}s, Q to stop)' -f $IntervalSeconds)
        Write-WCKeyValue 'Time' (Get-Date -Format 'HH:mm:ss')
        Write-WCKeyValue 'CPU' ('{0}%' -f $cpu)
        Write-WCKeyValue 'RAM' ('{0}%' -f $memPct)
        Write-WCSection 'Top CPU'
        Show-WinCareProcessTable -Rows (Get-WinCareTopProcesses -By Cpu -Top $Top -Sample $sample) -Columns Name, Id, CpuPercent, PrivateMB, Handles
        Write-WCSection 'Top Memory (private)'
        Show-WinCareProcessTable -Rows (Get-WinCareTopProcesses -By Memory -Top 5 -Sample $sample) -Columns Name, Id, PrivateMB, WorkingSetMB, CpuPercent

        $deadline = (Get-Date).AddSeconds([Math]::Max(0, $IntervalSeconds - 1))
        while ((Get-Date) -lt $deadline) {
            if ($keyAvailable -and [Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                if ($k.Key -eq 'Q' -or $k.Key -eq 'Escape') { return }
            }
            Start-Sleep -Milliseconds 200
        }
        if (-not $keyAvailable -and $iteration -ge 20) { return }
    }
}

function Show-WinCareProcessMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'PROCESS MONITOR'
        Write-Host ' [1] Critical Windows processes health'
        Write-Host ' [2] Top CPU processes'
        Write-Host ' [3] Top memory processes'
        Write-Host ' [4] Top handle counts (leak indicators)'
        Write-Host ' [5] Crash and hang history (7 days)'
        Write-Host ' [6] Live monitor'
        Write-Host ' [7] Export process report (JSON + CSV)'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                Write-WCInfo 'Sampling processes for 1 second...'
                $rows = Get-WinCareCriticalProcessStatus
                Show-WinCareProcessTable -Rows $rows -Columns Name, Instances, CpuPercent, WorkingSetMB, PrivateMB, Threads, Handles, NotResponding, Status
                Write-WCInfo 'CPU% is the sum across instances, normalized to all logical CPUs.'
                Wait-WinCareKey
            }
            '2' {
                Write-WCInfo 'Sampling processes for 2 seconds...'
                $s = Get-WinCareProcessSample -SampleSeconds 2
                Show-WinCareProcessTable -Rows (Get-WinCareTopProcesses -By Cpu -Top 20 -Sample $s) -Columns Name, Id, CpuPercent, PrivateMB, Threads, Handles, StartTime
                Wait-WinCareKey
            }
            '3' {
                $s = Get-WinCareProcessSample -SampleSeconds 1
                Show-WinCareProcessTable -Rows (Get-WinCareTopProcesses -By Memory -Top 20 -Sample $s) -Columns Name, Id, PrivateMB, WorkingSetMB, CpuPercent, Handles, StartTime
                Write-WCInfo 'PrivateMB = memory owned only by that process. A value that keeps growing over hours suggests a leak.'
                Wait-WinCareKey
            }
            '4' {
                $s = Get-WinCareProcessSample -SampleSeconds 0.5
                Show-WinCareProcessTable -Rows (Get-WinCareTopProcesses -By Handles -Top 15 -Sample $s) -Columns Name, Id, Handles, Threads, PrivateMB, StartTime
                Wait-WinCareKey
            }
            '5' {
                $h = Get-WinCareCrashHistory -Days 7
                if ($h.Count -eq 0) { Write-WCOk 'No application crash or hang events in the last 7 days.' }
                else {
                    Write-WCSection 'Summary'
                    Show-WinCareProcessTable -Rows (Get-WinCareCrashSummary -History $h) -Columns Application, Type, Count, LastSeen, FaultModules
                    Write-WCSection 'Latest 15 events'
                    Show-WinCareProcessTable -Rows ($h | Sort-Object Time -Descending | Select-Object -First 15) -Columns Time, Type, Application, FaultModule, Exception
                }
                Wait-WinCareKey
            }
            '6' { Start-WinCareLiveMonitor }
            '7' {
                $r = Get-WinCareProcessReport
                $json = Export-WinCareJson -Name 'processes' -Data $r
                $csv = Export-WinCareCsv -Name 'processes' -Rows $r.AllProcesses
                Write-WCOk ('JSON: ' + $json)
                Write-WCOk ('CSV : ' + $csv)
                Wait-WinCareKey
            }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

function Get-WinCareProcessReport {
    $sample   = Get-WinCareProcessSample -SampleSeconds 2
    $critical = Get-WinCareCriticalProcessStatus -Sample $sample
    $topCpu   = Get-WinCareTopProcesses -By Cpu -Top 15 -Sample $sample
    $topMem   = Get-WinCareTopProcesses -By Memory -Top 15 -Sample $sample
    $history  = Get-WinCareCrashHistory -Days 7
    $summary  = Get-WinCareCrashSummary -History $history
    return [pscustomobject]@{
        Meta              = (Get-WinCareReportMeta)
        CriticalProcesses = $critical
        TopCpu            = $topCpu
        TopMemory         = $topMem
        CrashSummary7d    = $summary
        Findings          = @(Get-WinCareProcessFindings -Critical $critical -CrashSummary $summary -TopCpu $topCpu)
        AllProcesses      = $sample
    }
}

Export-ModuleMember -Function *-WinCare*
