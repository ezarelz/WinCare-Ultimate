# WinCare Ultimate - TaskHost.psm1
# taskhostw.exe diagnostics: instances, hosted DLLs, running scheduled tasks and failing tasks.
# Read-only. WinCare never kills taskhostw.exe; problems are traced to the task that runs inside it.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking

# Task Scheduler result codes that are not failures.
$script:BenignTaskResults = @{
    '0'          = 'Success'
    '267008'     = 'Ready (0x41300)'
    '267009'     = 'Currently running (0x41301)'
    '267010'     = 'Disabled (0x41302)'
    '267011'     = 'Has not run yet (0x41303)'
    '267014'     = 'Terminated by user (0x41306)'
    '267045'     = 'Queued (0x41325)'
    '2147750687' = 'Instance already running (0x8004131F)'
    '2147946720' = 'Conditions not met / operator refused (0x800710E0)'
}
$script:KnownTaskErrors = @{
    '1'          = 'Incorrect function / generic failure (0x1)'
    '2'          = 'File not found (0x2)'
    '5'          = 'Access denied (0x5)'
    '267012'     = 'No more runs scheduled (0x41304)'
    '267015'     = 'Task has no valid triggers (0x41307)'
    '2147942402' = 'File not found (0x80070002)'
    '2147942405' = 'Access denied (0x80070005)'
    '2147943726' = 'Logon failure: bad user name or password (0x8007052E)'
    '2147943785' = 'Logon failure: user not granted logon type (0x80070569)'
    '2147750671' = 'Credentials became corrupted (0x8004130F)'
    '2147750704' = 'Account information could not be set (0x80041330)'
    '3221225786' = 'Terminated with STATUS_CONTROL_C_EXIT (0xC000013A)'
}

function Get-WinCareTaskResultText {
    param([long]$Code)
    $k = [string]$Code
    if ($script:BenignTaskResults.ContainsKey($k)) { return $script:BenignTaskResults[$k] }
    if ($script:KnownTaskErrors.ContainsKey($k))   { return $script:KnownTaskErrors[$k] }
    return ('0x{0:X8}' -f $Code)
}

function Get-WinCareTaskActionInfo {
    # Describes a task's actions; COM handler actions run inside taskhostw.exe.
    param($Task)
    $parts = @(); $inTaskHost = $false; $dlls = @()
    foreach ($a in @($Task.Actions)) {
        if ($null -eq $a) { continue }
        $cls = $a.CimClass.CimClassName
        if ($cls -eq 'MSFT_TaskComHandlerAction') {
            $inTaskHost = $true
            $r = Resolve-WinCareClsid -Clsid $a.ClassId
            $label = $a.ClassId
            if ($r.Dll) { $label = [IO.Path]::GetFileName($r.Dll); $dlls += $r.Dll }
            $parts += ('COM:' + $label)
        } elseif ($cls -eq 'MSFT_TaskExecAction') {
            $parts += ('EXE:' + [IO.Path]::GetFileName(([string]$a.Execute).Trim('"')))
        } else {
            $parts += $cls
        }
    }
    return [pscustomobject]@{ Text = ($parts -join '; '); RunsInTaskHost = $inTaskHost; Dlls = $dlls }
}

function Get-WinCareTaskHostInstances {
    param([object[]]$Sample)
    if (-not $Sample) { $Sample = Get-WinCareProcessSample -SampleSeconds 1 }
    return @($Sample | Where-Object { $_.Name -eq 'taskhostw' } | Sort-Object StartTime)
}

function Get-WinCareTaskHostModules {
    # Third-party (non-Windows) DLLs loaded into taskhostw.exe instances this user can inspect.
    $windir = $env:windir
    $rows = foreach ($p in @(Get-Process -Name taskhostw -ErrorAction SilentlyContinue)) {
        $mods = $null
        try { $mods = $p.Modules } catch { continue }
        foreach ($m in @($mods)) {
            $path = $m.FileName
            if (-not $path) { continue }
            if ($windir -and $path -like ($windir + '\*')) { continue }
            $company = $null
            try { $company = $m.FileVersionInfo.CompanyName } catch { }
            [pscustomobject]@{
                ProcessId = $p.Id
                Module    = $m.ModuleName
                Company   = $company
                Path      = $path
            }
        }
    }
    return @($rows)
}

function Get-WinCareRunningTasks {
    $tasks = @()
    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.State -eq 'Running' }) }
    catch { Write-WinCareLog -Level 'WARN' -Message ('Get-ScheduledTask failed: ' + $_.Exception.Message); return @() }
    return @($tasks | ForEach-Object {
        $ai = Get-WinCareTaskActionInfo -Task $_
        [pscustomobject]@{
            TaskPath       = $_.TaskPath
            TaskName       = $_.TaskName
            Actions        = $ai.Text
            RunsInTaskHost = $ai.RunsInTaskHost
            Author         = $_.Author
        }
    })
}

function Get-WinCareFailedTasks {
    # Enabled tasks whose last run (within $Days) ended with a non-benign result code.
    param([int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $tasks = @()
    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.State -ne 'Disabled' }) }
    catch { return @() }
    $i = 0
    $rows = foreach ($t in $tasks) {
        $i++
        if ($i % 25 -eq 0) { Write-WCProgress -Activity 'Scheduled tasks' -Status ('{0}/{1}' -f $i, $tasks.Count) -Percent ([int](($i / $tasks.Count) * 100)) }
        $info = $null
        try { $info = $t | Get-ScheduledTaskInfo -ErrorAction Stop } catch { continue }
        if (-not $info.LastRunTime -or $info.LastRunTime -lt $since) { continue }
        $code = [long][uint32]$info.LastTaskResult
        if ($script:BenignTaskResults.ContainsKey([string]$code)) { continue }
        $ai = Get-WinCareTaskActionInfo -Task $t
        [pscustomobject]@{
            TaskPath       = $t.TaskPath
            TaskName       = $t.TaskName
            LastRunTime    = $info.LastRunTime
            LastResult     = (Get-WinCareTaskResultText -Code $code)
            ResultCode     = $code
            MissedRuns     = $info.NumberOfMissedRuns
            Actions        = $ai.Text
            RunsInTaskHost = $ai.RunsInTaskHost
            Microsoft      = ($t.TaskPath -like '\Microsoft\*')
        }
    }
    Complete-WCProgress -Activity 'Scheduled tasks'
    return @($rows | Sort-Object LastRunTime -Descending)
}

function Get-WinCareTaskHostDiagnostics {
    param([switch]$SkipFailedTasks)
    $inst = Get-WinCareTaskHostInstances
    $mods = Get-WinCareTaskHostModules
    $running = Get-WinCareRunningTasks
    $failed = @()
    if (-not $SkipFailedTasks) { $failed = Get-WinCareFailedTasks -Days 30 }
    $t = (Get-WinCareConfig -Name 'config').thresholds

    $f = @()
    foreach ($p in $inst) {
        if ($null -ne $p.CpuPercent -and $p.CpuPercent -ge $t.processCpuPercentWarn) {
            $f += New-WinCareFinding -Severity 'Warning' -Area 'taskhostw' -Message ('taskhostw.exe PID {0} is using {1}% CPU.' -f $p.Id, $p.CpuPercent) `
                -Recommendation 'See the running tasks list: COM-handler tasks execute inside taskhostw.exe.'
        }
        if ($p.Handles -ge $t.processHandleCountWarn) {
            $f += New-WinCareFinding -Severity 'Warning' -Area 'taskhostw' -Message ('taskhostw.exe PID {0} holds {1} handles.' -f $p.Id, $p.Handles)
        }
    }
    $hostedRunning = @($running | Where-Object { $_.RunsInTaskHost })
    if ($hostedRunning.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'taskhostw' -Message ('{0} task(s) are running inside taskhostw.exe right now: {1}' -f $hostedRunning.Count, (($hostedRunning | ForEach-Object { $_.TaskName }) -join ', ')) `
            -Recommendation 'Tasks still running at shutdown are what the "Task Host Window" prompt waits for.'
    }
    $thirdMods = @($mods | Where-Object { [string]$_.Company -notmatch 'Microsoft' })
    if ($thirdMods.Count -gt 0) {
        $names = ($thirdMods | Select-Object -ExpandProperty Module -Unique) -join ', '
        $f += New-WinCareFinding -Severity 'Info' -Area 'taskhostw' -Message ('Third-party code is loaded in taskhostw.exe: ' + $names)
    }
    $failedThird = @($failed | Where-Object { -not $_.Microsoft })
    if ($failedThird.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Scheduled tasks' -Message ('{0} third-party task(s) failed in the last 30 days: {1}' -f $failedThird.Count, (($failedThird | Select-Object -First 5 | ForEach-Object { $_.TaskName }) -join ', ')) `
            -Recommendation 'Often leftovers of uninstalled software (file not found) that run at every logon.'
    }
    $failedMs = @($failed | Where-Object { $_.Microsoft })
    if ($failedMs.Count -ge 5) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Scheduled tasks' -Message ('{0} Windows task(s) reported non-success results. A few are normal; many can indicate component corruption (Phase 3 DISM/SFC).' -f $failedMs.Count)
    }
    $f += New-WinCareFinding -Severity 'Info' -Area 'Task Host Window' `
        -Message 'Windows does not log the "Task Host Window" shutdown prompt itself.' `
        -Recommendation 'Use Slow Restart Analyzer > Start measured restart: it records the tasks running inside taskhostw at the moment you restart.'

    return [pscustomobject]@{
        Meta              = (Get-WinCareReportMeta)
        Instances         = $inst
        ThirdPartyModules = $mods
        RunningTasks      = $running
        FailedTasks30d    = $failed
        Findings          = $f
    }
}

function Show-WinCareTaskHostMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'TASK HOST DIAGNOSTICS (taskhostw.exe)'
        Write-Host ' [1] taskhostw.exe instances and resource usage'
        Write-Host ' [2] Scheduled tasks running now (and which run inside taskhostw)'
        Write-Host ' [3] Third-party DLLs loaded in taskhostw'
        Write-Host ' [4] Failed scheduled tasks (30 days)'
        Write-Host ' [5] Full Task Host diagnostics + export (JSON)'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                $i = Get-WinCareTaskHostInstances
                if ($i.Count -eq 0) { Write-WCInfo 'No taskhostw.exe instance is running.' }
                else { $i | Format-Table Id, SessionId, CpuPercent, WorkingSetMB, PrivateMB, Handles, Threads, StartTime -AutoSize | Out-String -Width 200 | Out-Host }
                Write-WCInfo 'taskhostw.exe is a host. High usage belongs to the task it is running, not to taskhostw itself.'
                Wait-WinCareKey
            }
            '2' {
                $r = Get-WinCareRunningTasks
                if ($r.Count -eq 0) { Write-WCOk 'No scheduled task is running right now (that this account can see).' }
                else { $r | Format-Table RunsInTaskHost, TaskPath, TaskName, Actions -AutoSize | Out-String -Width 240 | Out-Host }
                if (-not (Test-WinCareAdmin)) { Write-WCInfo 'Some system tasks are only visible as Administrator.' }
                Wait-WinCareKey
            }
            '3' {
                $m = Get-WinCareTaskHostModules
                if ($m.Count -eq 0) { Write-WCOk 'Only Windows DLLs are loaded in the taskhostw instances this account can inspect.' }
                else { $m | Format-Table ProcessId, Module, Company, Path -AutoSize | Out-String -Width 240 | Out-Host }
                Wait-WinCareKey
            }
            '4' {
                Write-WCInfo 'Reading task history (this can take 10-30 seconds)...'
                $ft = Get-WinCareFailedTasks -Days 30
                if ($ft.Count -eq 0) { Write-WCOk 'No failed scheduled task in the last 30 days.' }
                else { $ft | Format-Table Microsoft, TaskPath, TaskName, LastRunTime, LastResult, Actions -AutoSize | Out-String -Width 260 | Out-Host }
                Wait-WinCareKey
            }
            '5' {
                Write-WCInfo 'Collecting Task Host diagnostics...'
                $r = Get-WinCareTaskHostDiagnostics
                Write-WCFindings -Findings $r.Findings
                Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'taskhost' -Data $r))
                Wait-WinCareKey
            }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
