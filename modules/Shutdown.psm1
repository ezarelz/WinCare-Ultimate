# WinCare Ultimate - Shutdown.psm1
# Slow restart / shutdown analyzer built on real event-log evidence:
#   System log: User32 1074, Kernel-General 12/13, Kernel-Boot 27, Kernel-Power 41, EventLog 6008,
#               Winlogon 7001, Winsrv 10001, Service Control Manager 7000-7043
#   Microsoft-Windows-Diagnostics-Performance/Operational: 100-110 (boot), 200-203 (shutdown)
# Measured values (WinCare marker -> logon) are reported separately from event-log estimates.
# Nothing is guessed: when the logs hold no evidence, WinCare says so.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'System.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'TaskHost.psm1') -DisableNameChecking

$script:DiagLog     = 'Microsoft-Windows-Diagnostics-Performance/Operational'
$script:RunOnceKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
$script:RunOnceName = 'WinCareRestartMeasurement'

$script:TimelineProviders = @{
    12    = @{ Provider = 'Microsoft-Windows-Kernel-General'; Kind = 'BootStart' }
    13    = @{ Provider = 'Microsoft-Windows-Kernel-General'; Kind = 'OsShutdown' }
    27    = @{ Provider = 'Microsoft-Windows-Kernel-Boot';    Kind = 'BootType' }
    41    = @{ Provider = 'Microsoft-Windows-Kernel-Power';   Kind = 'Unexpected' }
    1074  = @{ Provider = 'User32';                           Kind = 'ShutdownInitiated' }
    6008  = @{ Provider = 'EventLog';                         Kind = 'Unexpected' }
    7001  = @{ Provider = 'Microsoft-Windows-Winlogon';       Kind = 'Logon' }
    10001 = @{ Provider = 'Microsoft-Windows-Winsrv';         Kind = 'Veto' }
}

$script:ScmMeaning = @{
    7000 = 'Failed to start'
    7009 = 'Timed out connecting at start'
    7011 = 'Timed out responding to a control'
    7022 = 'Hung on starting'
    7023 = 'Terminated with error'
    7024 = 'Terminated with service-specific error'
    7031 = 'Terminated unexpectedly (recovery action)'
    7034 = 'Terminated unexpectedly'
    7043 = 'Did not shut down properly (preshutdown)'
}

$script:DiagCategory = @{
    101 = 'Application'; 102 = 'Driver'; 103 = 'Service'
    201 = 'Application'; 202 = 'Device'; 203 = 'Service'
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Get-WCSpanSeconds {
    param($From, $To)
    if ($null -eq $From -or $null -eq $To) { return $null }
    return [Math]::Round(($To - $From).TotalSeconds, 1)
}

function Get-WCMedian {
    param([double[]]$Values)
    $v = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    $mid = [int][Math]::Floor($v.Count / 2)
    if ($v.Count % 2 -eq 1) { return $v[$mid] }
    return (($v[$mid - 1] + $v[$mid]) / 2)
}

function Get-WCEventProp {
    param($EventRecord, [int]$Index)
    if ($EventRecord.Properties.Count -gt $Index) { return [string]$EventRecord.Properties[$Index].Value }
    return $null
}

function Get-WinCareMarkerPath {
    return (Join-Path (Join-Path (Get-WinCareRoot) 'logs') 'restart-marker.json')
}

function Get-WinCareFastStartup {
    # HiberbootEnabled = 1 means "Shut down" uses Fast Startup (hybrid). "Restart" is always a full boot.
    try {
        $p = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction Stop
        if ($p.PSObject.Properties['HiberbootEnabled']) { return ([int]$p.HiberbootEnabled -eq 1) }
    } catch { }
    return $null
}

# ---------------------------------------------------------------------------
# Event collection
# ---------------------------------------------------------------------------

function Get-WinCareSystemTimeline {
    # Normalized shutdown/boot/logon events from the System log, oldest first.
    param([datetime]$Since)
    $ids = @($script:TimelineProviders.Keys)
    $r = Get-WinCareEvents -Filter @{ LogName = 'System'; Id = $ids; StartTime = $Since }
    $rows = foreach ($e in $r.Events) {
        $map = $script:TimelineProviders[[int]$e.Id]
        if (-not $map -or $e.ProviderName -ne $map.Provider) { continue }
        $d = ConvertFrom-WinCareEventData -EventRecord $e
        $at = $e.TimeCreated
        $detail = $null
        switch ($map.Kind) {
            'BootStart'  { $x = ConvertTo-WinCareDateTime $d['StartTime']; if ($x) { $at = $x } }
            'OsShutdown' { $x = ConvertTo-WinCareDateTime $d['StopTime'];  if ($x) { $at = $x } }
            'BootType' {
                $bt = $d['BootType']
                switch ([string]$bt) {
                    '0' { $detail = 'Full boot' }
                    '1' { $detail = 'Fast Startup (hybrid boot)' }
                    '2' { $detail = 'Resume from hibernation' }
                    default { $detail = 'Boot type ' + $bt }
                }
            }
            'ShutdownInitiated' {
                $detail = [pscustomobject]@{
                    Process = (Get-WCEventProp $e 0)
                    Reason  = (Get-WCEventProp $e 2)
                    Type    = (Get-WCEventProp $e 4)
                    Comment = (Get-WCEventProp $e 5)
                    User    = (Get-WCEventProp $e 6)
                }
            }
            'Unexpected' {
                if ($e.Id -eq 41) { $detail = 'Kernel-Power 41: rebooted without a clean shutdown (crash, power loss or forced off)' }
                else { $detail = 'EventLog 6008: previous shutdown was unexpected' }
            }
            'Veto' {
                $vals = @($e.Properties | ForEach-Object { [string]$_.Value } | Where-Object { $_ })
                $detail = ($vals -join ' | ')
            }
        }
        [pscustomobject]@{
            Time   = $at
            Logged = $e.TimeCreated
            Id     = $e.Id
            Kind   = $map.Kind
            Detail = $detail
        }
    }
    return @($rows | Sort-Object Time)
}

function Get-WinCareRestartHistory {
    # One row per user/system-initiated shutdown or restart (User32 1074), with phase timings
    # estimated from event-log timestamps.
    param([int]$Days = 30, [object[]]$Timeline)
    if (-not $Timeline) { $Timeline = Get-WinCareSystemTimeline -Since (Get-Date).AddDays(-$Days) }
    $inits = @($Timeline | Where-Object { $_.Kind -eq 'ShutdownInitiated' })
    $rows = foreach ($i in $inits) {
        $after = @($Timeline | Where-Object { $_.Time -gt $i.Time })
        $nextInit = $after | Where-Object { $_.Kind -eq 'ShutdownInitiated' } | Select-Object -First 1
        $osd  = $after | Where-Object { $_.Kind -eq 'OsShutdown' -and $_.Time -lt $i.Time.AddMinutes(30) } | Select-Object -First 1
        $boot = $after | Where-Object { $_.Kind -eq 'BootStart' } | Select-Object -First 1
        $outcome = 'Completed'
        if (-not $boot) { $outcome = 'No boot recorded yet'; }
        elseif ($nextInit -and $nextInit.Time -lt $boot.Time) { $outcome = 'Superseded by a later request'; $boot = $null; $osd = $null }
        $logon = $null; $btype = $null; $vetoes = @()
        if ($boot) {
            $logon = $after | Where-Object { $_.Kind -eq 'Logon' -and $_.Time -gt $boot.Time -and $_.Time -lt $boot.Time.AddMinutes(60) } | Select-Object -First 1
            $btype = $after | Where-Object { $_.Kind -eq 'BootType' -and $_.Time -ge $boot.Time.AddMinutes(-1) -and $_.Time -lt $boot.Time.AddMinutes(10) } | Select-Object -First 1
            $vetoes = @($after | Where-Object { $_.Kind -eq 'Veto' -and $_.Time -lt $boot.Time })
        }
        $endOfShutdown = $null
        if ($osd) { $endOfShutdown = $osd.Time }
        [pscustomobject]@{
            RequestedAt        = $i.Time
            Type               = $i.Detail.Type
            InitiatedBy        = $i.Detail.Process
            User               = $i.Detail.User
            Reason             = $i.Detail.Reason
            Outcome            = $outcome
            OsShutdownAt       = $endOfShutdown
            BootStartAt        = $(if ($boot) { $boot.Time } else { $null })
            LogonAt            = $(if ($logon) { $logon.Time } else { $null })
            BootType           = $(if ($btype) { $btype.Detail } else { $null })
            ShutdownSec        = (Get-WCSpanSeconds $i.Time $endOfShutdown)
            OffAndFirmwareSec  = $(if ($boot) { Get-WCSpanSeconds $endOfShutdown $boot.Time } else { $null })
            BootToLogonSec     = $(if ($boot -and $logon) { Get-WCSpanSeconds $boot.Time $logon.Time } else { $null })
            TotalToLogonSec    = $(if ($logon) { Get-WCSpanSeconds $i.Time $logon.Time } else { $null })
            ShutdownVetoes     = $vetoes.Count
            Method             = 'Estimated from event-log timestamps'
        }
    }
    return @($rows | Sort-Object RequestedAt -Descending)
}

function Get-WinCareShutdownEvents {
    # Windows' own boot/shutdown performance diagnostics. Reading this log requires Administrator.
    param([int]$Days = 30, [datetime]$Since)
    if (-not $PSBoundParameters.ContainsKey('Since')) { $Since = (Get-Date).AddDays(-$Days) }
    $r = Get-WinCareEvents -Filter @{ LogName = $script:DiagLog; Id = @(100, 101, 102, 103, 200, 201, 202, 203); StartTime = $Since }

    $boot = @(); $shut = @(); $bootDeg = @(); $shutDeg = @()
    foreach ($e in $r.Events) {
        $d = ConvertFrom-WinCareEventData -EventRecord $e
        $id = [int]$e.Id
        if ($id -eq 100) {
            $boot += [pscustomobject]@{
                Time       = $e.TimeCreated
                BootSec    = $(if ($d['BootTime']) { [Math]::Round([double]$d['BootTime'] / 1000, 1) } else { $null })
                MainPathSec = $(if ($d['MainPathBootTime']) { [Math]::Round([double]$d['MainPathBootTime'] / 1000, 1) } else { $null })
                PostBootSec = $(if ($d['BootPostBootTime']) { [Math]::Round([double]$d['BootPostBootTime'] / 1000, 1) } else { $null })
            }
        } elseif ($id -eq 200) {
            $shut += [pscustomobject]@{
                Time        = $e.TimeCreated
                ShutdownSec = $(if ($d['ShutdownTime']) { [Math]::Round([double]$d['ShutdownTime'] / 1000, 1) } else { $null })
            }
        } else {
            $name = $d['FriendlyName']
            if (-not $name) { $name = $d['Name'] }
            $row = [pscustomobject]@{
                Time           = $e.TimeCreated
                EventId        = $id
                Category       = $(if ($script:DiagCategory.ContainsKey($id)) { $script:DiagCategory[$id] } else { 'Other' })
                Name           = $name
                File           = $d['Name']
                TotalSec       = $(if ($d['TotalTime']) { [Math]::Round([double]$d['TotalTime'] / 1000, 1) } else { $null })
                DegradationSec = $(if ($d['DegradationTime']) { [Math]::Round([double]$d['DegradationTime'] / 1000, 1) } else { $null })
            }
            if ($id -lt 200) { $bootDeg += $row } else { $shutDeg += $row }
        }
    }
    return [pscustomobject]@{
        AccessDenied      = $r.AccessDenied
        Error             = $r.Error
        Boot              = @($boot | Sort-Object Time -Descending)
        Shutdown          = @($shut | Sort-Object Time -Descending)
        BootDegraders     = @($bootDeg | Sort-Object Time -Descending)
        ShutdownDegraders = @($shutDeg | Sort-Object Time -Descending)
    }
}

function Get-WinCareServiceTimeouts {
    # Service Control Manager failures/timeouts. 7043 and 7011 near a shutdown slow it down directly.
    param([int]$Days = 30, [datetime]$Since, [object[]]$History)
    if (-not $PSBoundParameters.ContainsKey('Since')) { $Since = (Get-Date).AddDays(-$Days) }
    $ids = @($script:ScmMeaning.Keys)
    $r = Get-WinCareEvents -Filter @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = $ids; StartTime = $Since }
    $windows = @()
    foreach ($h in @($History)) {
        if ($h -and $h.RequestedAt) {
            $end = $h.OsShutdownAt
            if (-not $end) { $end = $h.RequestedAt.AddMinutes(15) }
            $windows += ,@($h.RequestedAt.AddMinutes(-1), $end.AddMinutes(1))
        }
    }
    $rows = foreach ($e in $r.Events) {
        $d = ConvertFrom-WinCareEventData -EventRecord $e
        $id = [int]$e.Id
        $svc = $d['param1']
        if ($id -eq 7009 -or $id -eq 7011) { $svc = $d['param2'] }
        if (-not $svc) { $svc = Get-WCEventProp $e $(if ($id -eq 7009 -or $id -eq 7011) { 1 } else { 0 }) }
        $near = $false
        foreach ($w in $windows) { if ($e.TimeCreated -ge $w[0] -and $e.TimeCreated -le $w[1]) { $near = $true; break } }
        [pscustomobject]@{
            Time         = $e.TimeCreated
            EventId      = $id
            Service      = $svc
            Meaning      = $script:ScmMeaning[$id]
            NearShutdown = $near
        }
    }
    return @($rows | Sort-Object Time -Descending)
}

function Get-WinCareApplicationBlockers {
    # Evidence of applications that delayed or vetoed shutdown. Returns nothing rather than guessing.
    param([int]$Days = 30, [object[]]$Timeline, [object[]]$History, $Diagnostics)
    if (-not $Timeline)    { $Timeline = Get-WinCareSystemTimeline -Since (Get-Date).AddDays(-$Days) }
    if (-not $History)     { $History = Get-WinCareRestartHistory -Timeline $Timeline }
    if (-not $Diagnostics) { $Diagnostics = Get-WinCareShutdownEvents -Days $Days }

    $rows = @()
    foreach ($v in ($Timeline | Where-Object { $_.Kind -eq 'Veto' })) {
        $rows += [pscustomobject]@{ Time = $v.Time; Source = 'Winsrv 10001 (shutdown veto)'; Application = $v.Detail; Detail = 'Application attempted to veto the shutdown' }
    }
    foreach ($a in ($Diagnostics.ShutdownDegraders | Where-Object { $_.Category -eq 'Application' })) {
        $rows += [pscustomobject]@{ Time = $a.Time; Source = 'Diagnostics-Performance 201'; Application = $a.Name; Detail = ('Delayed shutdown: {0}s total, {1}s degradation ({2})' -f $a.TotalSec, $a.DegradationSec, $a.File) }
    }
    $hangs = @(Get-WinCareCrashHistory -Days $Days | Where-Object { $_.Type -eq 'Hang' })
    foreach ($h in $History) {
        $end = $h.OsShutdownAt
        if (-not $end) { $end = $h.RequestedAt.AddMinutes(10) }
        foreach ($x in ($hangs | Where-Object { $_.Time -ge $h.RequestedAt.AddMinutes(-2) -and $_.Time -le $end })) {
            $rows += [pscustomobject]@{ Time = $x.Time; Source = 'Application Hang 1002 during shutdown'; Application = $x.Application; Detail = ('Hung while the shutdown requested at {0} was in progress' -f $h.RequestedAt) }
        }
    }
    return @($rows | Sort-Object Time -Descending)
}

# ---------------------------------------------------------------------------
# Measured restart
# ---------------------------------------------------------------------------

function Get-WinCareRestartMarker {
    $p = Get-WinCareMarkerPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Remove-WinCareRestartMarker {
    $p = Get-WinCareMarkerPath
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    try {
        if (Get-ItemProperty -Path $script:RunOnceKey -Name $script:RunOnceName -ErrorAction Stop) {
            Remove-ItemProperty -Path $script:RunOnceKey -Name $script:RunOnceName -ErrorAction Stop
            Write-WinCareLog -Level 'CHANGE' -Message 'Removed RunOnce restart-measurement entry.'
        }
    } catch { }
}

function Start-WinCareMeasuredRestart {
    $existing = Get-WinCareRestartMarker
    if ($existing) { Write-WCWarn ('An earlier marker ({0}) exists and will be replaced.' -f $existing.Id) }

    Write-WCInfo 'WinCare will:'
    Write-WCInfo '  1. Record the time and the tasks running inside taskhostw.exe right now.'
    Write-WCInfo '  2. Add a one-time HKCU RunOnce entry so WinCare opens once after your next logon.'
    Write-WCInfo '  3. Ask Windows to restart normally in 15 seconds (apps may still ask to save work).'
    Write-WCWarn 'Save and close your work first. Cancel the countdown any time with:  shutdown /a'
    if (-not (Confirm-WinCareAction 'Start a measured restart now?')) { Write-WCInfo 'Cancelled.'; return }

    $snapshot = [pscustomobject]@{
        RunningTasks       = @(Get-WinCareRunningTasks)
        TaskHostModules    = @(Get-WinCareTaskHostModules)
        TaskHostInstances  = @(Get-Process -Name taskhostw -ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ Id = $_.Id; StartTime = $(try { $_.StartTime } catch { $null }) } })
        ProcessCount       = @(Get-Process).Count
        FastStartupEnabled = (Get-WinCareFastStartup)
    }
    $now = Get-Date
    $marker = [pscustomobject]@{
        Id           = ('RM-{0:yyyyMMdd-HHmmss}' -f $now)
        CreatedAt    = $now.ToString('o')
        LastBoot     = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime.ToString('o')
        ComputerName = $env:COMPUTERNAME
        Snapshot     = $snapshot
    }
    $marker | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Get-WinCareMarkerPath) -Encoding UTF8
    Write-WinCareLog -Level 'CHANGE' -Message ('Restart marker {0} written.' -f $marker.Id)

    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $cmd = '"{0}" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "{1}" -CompleteRestartMeasurement' -f $ps, (Join-Path (Get-WinCareRoot) 'WinCare.ps1')
    try {
        if (-not (Test-Path -LiteralPath $script:RunOnceKey)) { New-Item -Path $script:RunOnceKey -Force | Out-Null }
        New-ItemProperty -Path $script:RunOnceKey -Name $script:RunOnceName -Value $cmd -PropertyType String -Force | Out-Null
        Write-WinCareLog -Level 'CHANGE' -Message ('RunOnce entry set: ' + $cmd)
    } catch {
        Write-WCWarn ('Could not create the RunOnce entry; open WinCare manually after logon. ' + $_.Exception.Message)
    }

    $shutdownExe = Join-Path $env:SystemRoot 'System32\shutdown.exe'
    & $shutdownExe /r /t 15 /c ('WinCare measured restart ' + $marker.Id)
    if ($LASTEXITCODE -ne 0) {
        Write-WCErr ('shutdown.exe returned {0}. Restart was not scheduled; marker removed.' -f $LASTEXITCODE)
        Remove-WinCareRestartMarker
        return
    }
    Write-WCOk ('Restart scheduled. Marker {0}. Measurement completes automatically after you log on.' -f $marker.Id)
}

function Get-WinCareMarkerTime {
    param($Marker)
    # PowerShell 7 ConvertFrom-Json already returns DateTime; 5.1 returns the ISO string.
    if ($Marker.CreatedAt -is [datetime]) { $t = $Marker.CreatedAt }
    else { $t = [datetime]::Parse([string]$Marker.CreatedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
    if ($t.Kind -eq [DateTimeKind]::Utc) { $t = $t.ToLocalTime() }
    return $t
}

function Test-WinCareRestartMeasurementReady {
    # True when a marker exists and Windows has booted since it was written.
    $m = Get-WinCareRestartMarker
    if (-not $m) { return $false }
    try {
        $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
        return ($boot -gt (Get-WinCareMarkerTime $m))
    } catch { return $false }
}

function Complete-WinCareRestartMeasurement {
    param([switch]$FromRunOnce)
    $m = Get-WinCareRestartMarker
    if (-not $m) { Write-WCInfo 'No pending restart measurement.'; return $null }
    $openedAt = Get-Date
    $t0 = Get-WinCareMarkerTime $m
    $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
    if ($boot -lt $t0) {
        Write-WCWarn ('Marker {0} was created at {1}, but Windows has not restarted since. Was the countdown cancelled?' -f $m.Id, $t0)
        return $null
    }

    $timeline = Get-WinCareSystemTimeline -Since $t0.AddMinutes(-1)
    $init  = $timeline | Where-Object { $_.Kind -eq 'ShutdownInitiated' } | Select-Object -First 1
    $osd   = $timeline | Where-Object { $_.Kind -eq 'OsShutdown' -and $_.Time -ge $t0 } | Select-Object -First 1
    $bootE = $timeline | Where-Object { $_.Kind -eq 'BootStart' -and $_.Time -ge $t0 } | Select-Object -First 1
    $logon = $null; $btype = $null
    if ($bootE) {
        $logon = $timeline | Where-Object { $_.Kind -eq 'Logon' -and $_.Time -gt $bootE.Time } | Select-Object -First 1
        $btype = $timeline | Where-Object { $_.Kind -eq 'BootType' -and $_.Time -ge $bootE.Time.AddMinutes(-1) } | Select-Object -First 1
    }
    $vetoes = @($timeline | Where-Object { $_.Kind -eq 'Veto' -and (-not $bootE -or $_.Time -lt $bootE.Time) })
    $diag = Get-WinCareShutdownEvents -Since $t0.AddMinutes(-1)
    $scm = @(Get-WinCareServiceTimeouts -Since $t0.AddMinutes(-1) | Where-Object { -not $bootE -or $_.Time -le $bootE.Time.AddMinutes(1) })

    $shutdownSec = $null
    if ($osd) { $shutdownSec = Get-WCSpanSeconds $t0 $osd.Time }
    $result = [pscustomobject]@{
        Meta       = (Get-WinCareReportMeta)
        MarkerId   = $m.Id
        RequestedAt = $t0
        Measured   = [pscustomobject]@{
            RestartToLogonSec   = $(if ($logon) { Get-WCSpanSeconds $t0 $logon.Time } else { $null })
            RestartToWinCareSec = $(if ($FromRunOnce) { Get-WCSpanSeconds $t0 $openedAt } else { $null })
            Method              = 'WinCare marker time -> Winlogon 7001 logon event (and -> WinCare start when launched by RunOnce)'
        }
        Phases     = [pscustomobject]@{
            ShutdownSec       = $shutdownSec
            OffAndFirmwareSec = $(if ($osd -and $bootE) { Get-WCSpanSeconds $osd.Time $bootE.Time } else { $null })
            BootToLogonSec    = $(if ($bootE -and $logon) { Get-WCSpanSeconds $bootE.Time $logon.Time } else { $null })
            BootType          = $(if ($btype) { $btype.Detail } else { $null })
            Method            = 'Estimated from Kernel-General 12/13 and Winlogon 7001 timestamps'
        }
        WindowsDiagnostics = [pscustomobject]@{
            Available         = (-not $diag.AccessDenied)
            ShutdownSec       = $(if ($diag.Shutdown.Count -gt 0) { $diag.Shutdown[-1].ShutdownSec } else { $null })
            BootSec           = $(if ($diag.Boot.Count -gt 0) { $diag.Boot[-1].BootSec } else { $null })
            ShutdownDegraders = $diag.ShutdownDegraders
            BootDegraders     = $diag.BootDegraders
        }
        InitiatedBy      = $(if ($init) { $init.Detail.Process } else { $null })
        ServiceEvents    = $scm
        ShutdownVetoes   = $vetoes
        SnapshotAtRestart = $m.Snapshot
    }
    $path = Export-WinCareJson -Name 'restart-measurement' -Data $result
    Remove-WinCareRestartMarker
    Write-WinCareLog -Message ('Restart measurement {0} completed: restart-to-logon {1}s.' -f $m.Id, $result.Measured.RestartToLogonSec)
    Show-WinCareRestartMeasurement -Result $result
    Write-WCOk ('Saved: ' + $path)
    return $result
}

function Measure-WinCareRestartDuration {
    param([ValidateSet('Start', 'Complete', 'Status', 'Cancel')][string]$Action = 'Status')
    switch ($Action) {
        'Start'    { Start-WinCareMeasuredRestart }
        'Complete' { [void](Complete-WinCareRestartMeasurement) }
        'Cancel'   { Remove-WinCareRestartMarker; Write-WCOk 'Marker and RunOnce entry removed. (If a countdown is active, also run: shutdown /a)' }
        'Status' {
            $m = Get-WinCareRestartMarker
            if ($m) { Write-WCInfo ('Pending measurement {0}, requested at {1}.' -f $m.Id, $m.CreatedAt) }
            else    { Write-WCInfo 'No pending restart measurement.' }
        }
    }
}

function Show-WinCareRestartMeasurement {
    param($Result)
    Write-WCTitle ('RESTART MEASUREMENT ' + $Result.MarkerId)
    Write-WCSection 'Measured'
    Write-WCKeyValue 'Restart -> logon' $(if ($null -ne $Result.Measured.RestartToLogonSec) { '{0} s' -f $Result.Measured.RestartToLogonSec } else { 'logon event not found' }) ([ConsoleColor]::Cyan) -Width 26
    if ($null -ne $Result.Measured.RestartToWinCareSec) {
        Write-WCKeyValue 'Restart -> desktop usable' ('{0} s (WinCare launched by RunOnce)' -f $Result.Measured.RestartToWinCareSec) ([ConsoleColor]::Cyan) -Width 26
    }
    Write-WCSection 'Phases (estimated from event logs)'
    Write-WCKeyValue 'Shutdown' $(if ($null -ne $Result.Phases.ShutdownSec) { '{0} s' -f $Result.Phases.ShutdownSec } else { 'n/a' }) -Width 26
    Write-WCKeyValue 'Power off + firmware/POST' $(if ($null -ne $Result.Phases.OffAndFirmwareSec) { '{0} s' -f $Result.Phases.OffAndFirmwareSec } else { 'n/a' }) -Width 26
    Write-WCKeyValue 'Windows boot -> logon' $(if ($null -ne $Result.Phases.BootToLogonSec) { '{0} s' -f $Result.Phases.BootToLogonSec } else { 'n/a' }) -Width 26
    Write-WCKeyValue 'Boot type' $Result.Phases.BootType -Width 26
    Write-WCSection 'Windows performance diagnostics'
    if (-not $Result.WindowsDiagnostics.Available) { Write-WCInfo 'Not readable without Administrator.' }
    else {
        Write-WCKeyValue 'Windows shutdown time' $Result.WindowsDiagnostics.ShutdownSec -Width 26
        Write-WCKeyValue 'Windows boot time' $Result.WindowsDiagnostics.BootSec -Width 26
        foreach ($d in @($Result.WindowsDiagnostics.ShutdownDegraders) + @($Result.WindowsDiagnostics.BootDegraders)) {
            Write-WCWarn ('{0} {1} "{2}" added {3}s' -f $(if ($d.EventId -ge 200) { 'Shutdown:' } else { 'Boot:' }), $d.Category, $d.Name, $d.DegradationSec)
        }
    }
    Write-WCSection 'Evidence during this restart'
    $svc = @($Result.ServiceEvents)
    if ($svc.Count -eq 0) { Write-WCOk 'No service timeouts or failures logged.' }
    else { foreach ($s in $svc) { Write-WCWarn ('{0}: {1} (event {2})' -f $s.Service, $s.Meaning, $s.EventId) } }
    foreach ($v in @($Result.ShutdownVetoes)) { Write-WCWarn ('Shutdown veto: ' + $v.Detail) }
    $hosted = @($Result.SnapshotAtRestart.RunningTasks | Where-Object { $_.RunsInTaskHost })
    if ($hosted.Count -gt 0) {
        Write-WCInfo ('Tasks running inside taskhostw when the restart began: ' + (($hosted | ForEach-Object { $_.TaskName }) -join ', '))
    } else {
        Write-WCInfo 'No task was running inside taskhostw when the restart began.'
    }
}

# ---------------------------------------------------------------------------
# Report and findings
# ---------------------------------------------------------------------------

function Get-WinCareShutdownFindings {
    param($History, $Diag, $Timeouts, $Blockers, $Timeline, $FastStartup, $Reboot)
    $f = @()
    $done = @($History | Where-Object { $null -ne $_.TotalToLogonSec } | Select-Object -First 10)
    $medTotal = Get-WCMedian -Values @($done | ForEach-Object { $_.TotalToLogonSec })
    $medShut  = Get-WCMedian -Values @($History | Where-Object { $null -ne $_.ShutdownSec } | Select-Object -First 10 | ForEach-Object { $_.ShutdownSec })
    if ($null -ne $medTotal) {
        $sev = $null
        if ($medTotal -ge 180) { $sev = 'Critical' } elseif ($medTotal -ge 90) { $sev = 'Warning' }
        if ($sev) {
            $f += New-WinCareFinding -Severity $sev -Area 'Restart' -Message ('Median restart-to-logon over the last {0} restarts is {1:N0} s (estimated from event logs).' -f $done.Count, $medTotal) `
                -Recommendation 'Use the phase columns to see whether shutdown, firmware or boot is the slow part.'
        }
    }
    if ($null -ne $medShut -and $medShut -ge 30) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Shutdown' -Message ('Median shutdown phase is {0:N0} s.' -f $medShut) `
            -Recommendation 'A slow shutdown phase points to services or apps that do not stop in time (see below).'
    }
    if ($Diag.AccessDenied) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Diagnostics' -Message 'Windows boot/shutdown performance log needs Administrator to read.' -Recommendation 'Relaunch WinCare as Administrator for degradation details per service/app.'
    } else {
        foreach ($g in ($Diag.ShutdownDegraders | Group-Object Category, Name)) {
            $avg = ($g.Group | Measure-Object -Property DegradationSec -Average).Average
            $f += New-WinCareFinding -Severity 'Warning' -Area ('Shutdown delay ({0})' -f $g.Group[0].Category) `
                -Message ('Windows recorded "{0}" delaying shutdown {1} time(s), avg {2:N1}s extra.' -f $g.Group[0].Name, $g.Count, $avg)
        }
        foreach ($g in ($Diag.BootDegraders | Group-Object Category, Name | Where-Object { $_.Count -ge 2 })) {
            $avg = ($g.Group | Measure-Object -Property DegradationSec -Average).Average
            $f += New-WinCareFinding -Severity 'Warning' -Area ('Boot delay ({0})' -f $g.Group[0].Category) `
                -Message ('Windows recorded "{0}" delaying boot {1} time(s), avg {2:N1}s extra.' -f $g.Group[0].Name, $g.Count, $avg)
        }
    }
    foreach ($g in ($Timeouts | Where-Object { $_.EventId -eq 7043 -or ($_.EventId -eq 7011 -and $_.NearShutdown) } | Group-Object Service)) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Service shutdown' `
            -Message ('Service "{0}" failed to stop cleanly at shutdown {1} time(s) (SCM 7043/7011).' -f $g.Name, $g.Count) `
            -Recommendation 'Update the owning software/driver. Phase 4 can change its startup type with backup.'
    }
    foreach ($g in ($Timeouts | Where-Object { $_.EventId -in 7031, 7034 } | Group-Object Service | Where-Object { $_.Count -ge 3 })) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Service stability' -Message ('Service "{0}" terminated unexpectedly {1} time(s).' -f $g.Name, $g.Count)
    }
    foreach ($g in ($Blockers | Group-Object Application)) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Application blocker' `
            -Message ('"{0}" blocked or delayed shutdown {1} time(s). Source: {2}' -f $g.Name, $g.Count, (($g.Group | Select-Object -ExpandProperty Source -Unique) -join ', '))
    }
    $unexpected = @($Timeline | Where-Object { $_.Kind -eq 'Unexpected' -and $_.Id -eq 41 })
    if ($unexpected.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Stability' -Message ('{0} unclean restart(s) (Kernel-Power 41) in the period: crash, power loss or holding the power button.' -f $unexpected.Count)
    }
    if ($FastStartup -eq $true) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Fast Startup' -Message 'Fast Startup is enabled: "Shut down" hibernates the kernel; only "Restart" does a full reload.' `
            -Recommendation 'If problems persist across shutdowns, use Restart. Fast Startup itself is not changed by WinCare.'
    }
    if ($Reboot -and $Reboot.IsPending) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Pending restart' -Message ('Windows is waiting for a restart: ' + ($Reboot.Reasons -join '; ') + '. The next restart may take longer while updates install.')
    }
    if ($History.Count -eq 0) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Restart' -Message 'No shutdown or restart requests (User32 1074) found in the period.'
    }
    return $f
}

function New-WinCareShutdownReport {
    param([int]$Days = 30, [switch]$NoExport)
    $since = (Get-Date).AddDays(-$Days)
    Write-WCProgress -Activity 'Shutdown analysis' -Status 'System log timeline' -Percent 10
    $timeline = Get-WinCareSystemTimeline -Since $since
    $history = Get-WinCareRestartHistory -Timeline $timeline
    Write-WCProgress -Activity 'Shutdown analysis' -Status 'Windows performance diagnostics' -Percent 40
    $diag = Get-WinCareShutdownEvents -Days $Days
    Write-WCProgress -Activity 'Shutdown analysis' -Status 'Service Control Manager events' -Percent 60
    $timeouts = Get-WinCareServiceTimeouts -Days $Days -History $history
    Write-WCProgress -Activity 'Shutdown analysis' -Status 'Application blockers' -Percent 80
    $blockers = Get-WinCareApplicationBlockers -Days $Days -Timeline $timeline -History $history -Diagnostics $diag
    Complete-WCProgress -Activity 'Shutdown analysis'
    $fast = Get-WinCareFastStartup
    $reboot = Get-WinCarePendingReboot

    $report = [pscustomobject]@{
        Meta                = (Get-WinCareReportMeta)
        PeriodDays          = $Days
        FastStartupEnabled  = $fast
        PendingReboot       = $reboot
        RestartHistory      = $history
        UnexpectedShutdowns = @($timeline | Where-Object { $_.Kind -eq 'Unexpected' })
        WindowsDiagnostics  = $diag
        ServiceEvents       = $timeouts
        ApplicationBlockers = $blockers
        Findings            = @(Get-WinCareShutdownFindings -History $history -Diag $diag -Timeouts $timeouts -Blockers $blockers -Timeline $timeline -FastStartup $fast -Reboot $reboot)
        ReportPath          = $null
    }
    if (-not $NoExport) { $report.ReportPath = Export-WinCareJson -Name 'shutdown-report' -Data $report }
    return $report
}

function Show-WinCareShutdownMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'SLOW RESTART & SHUTDOWN ANALYZER'
        $m = Get-WinCareRestartMarker
        if ($m) { Write-WCWarn ('Pending measured restart: {0} ({1})' -f $m.Id, $m.CreatedAt) }
        Write-Host ' [1] Restart history with phase timings (30 days)'
        Write-Host ' [2] Windows boot & shutdown performance (needs Administrator)'
        Write-Host ' [3] Service timeouts and failures'
        Write-Host ' [4] Application blockers (evidence only)'
        Write-Host ' [5] Start measured restart'
        Write-Host ' [6] Complete / check measured restart'
        Write-Host ' [7] Generate full shutdown report (JSON)'
        Write-Host ' [8] Cancel pending measurement'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                $h = Get-WinCareRestartHistory -Days 30
                if ($h.Count -eq 0) { Write-WCInfo 'No shutdown/restart requests found in the last 30 days.' }
                else {
                    $h | Format-Table RequestedAt, Type, Outcome, ShutdownSec, OffAndFirmwareSec, BootToLogonSec, TotalToLogonSec, BootType, InitiatedBy -AutoSize | Out-String -Width 260 | Out-Host
                    Write-WCInfo 'Seconds are estimated from event-log timestamps. Type/InitiatedBy are as Windows logged them.'
                }
                Wait-WinCareKey
            }
            '2' {
                $d = Get-WinCareShutdownEvents -Days 30
                if ($d.AccessDenied) { Write-WCWarn 'Access denied: relaunch WinCare as Administrator (main menu [A]).' }
                else {
                    Write-WCSection 'Shutdown durations (Windows-measured)'
                    $d.Shutdown | Select-Object -First 10 | Format-Table Time, ShutdownSec -AutoSize | Out-String | Out-Host
                    Write-WCSection 'Boot durations (Windows-measured)'
                    $d.Boot | Select-Object -First 10 | Format-Table Time, BootSec, MainPathSec, PostBootSec -AutoSize | Out-String | Out-Host
                    Write-WCSection 'What slowed shutdown'
                    if ($d.ShutdownDegraders.Count -eq 0) { Write-WCOk 'Nothing recorded.' }
                    else { $d.ShutdownDegraders | Format-Table Time, Category, Name, DegradationSec, File -AutoSize | Out-String -Width 220 | Out-Host }
                    Write-WCSection 'What slowed boot'
                    if ($d.BootDegraders.Count -eq 0) { Write-WCOk 'Nothing recorded.' }
                    else { $d.BootDegraders | Select-Object -First 25 | Format-Table Time, Category, Name, DegradationSec, File -AutoSize | Out-String -Width 220 | Out-Host }
                }
                Wait-WinCareKey
            }
            '3' {
                $h = Get-WinCareRestartHistory -Days 30
                $t = Get-WinCareServiceTimeouts -Days 30 -History $h
                if ($t.Count -eq 0) { Write-WCOk 'No service timeouts or failures in the last 30 days.' }
                else {
                    Write-WCSection 'Summary by service'
                    $t | Group-Object Service, Meaning | Sort-Object Count -Descending | Select-Object Count, Name | Format-Table -AutoSize | Out-String -Width 200 | Out-Host
                    Write-WCSection 'Latest 20 events'
                    $t | Select-Object -First 20 | Format-Table Time, EventId, Service, Meaning, NearShutdown -AutoSize | Out-String -Width 200 | Out-Host
                }
                Wait-WinCareKey
            }
            '4' {
                $b = Get-WinCareApplicationBlockers -Days 30
                if ($b.Count -eq 0) { Write-WCOk 'No logged evidence of an application blocking or delaying shutdown in the last 30 days.' }
                else { $b | Format-Table Time, Source, Application, Detail -AutoSize -Wrap | Out-String -Width 240 | Out-Host }
                Wait-WinCareKey
            }
            '5' { Start-WinCareMeasuredRestart; Wait-WinCareKey }
            '6' { [void](Complete-WinCareRestartMeasurement); Wait-WinCareKey }
            '7' {
                $r = New-WinCareShutdownReport -Days 30
                Write-WCFindings -Findings $r.Findings
                Write-WCOk ('Report saved: ' + $r.ReportPath)
                Wait-WinCareKey
            }
            '8' { Measure-WinCareRestartDuration -Action Cancel; Wait-WinCareKey }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
