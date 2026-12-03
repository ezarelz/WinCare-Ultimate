# WinCare Ultimate - Explorer.psm1
# explorer.exe health, crash correlation with shell extensions, safe restart and cache cleanup.
# Only explorer.exe processes in the CURRENT user session are ever stopped, and only after confirmation.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking

$script:ShellExtensionLocations = @(
    @{ Key = '*\shellex\ContextMenuHandlers';                    Type = 'ContextMenu (files)' },
    @{ Key = 'AllFilesystemObjects\shellex\ContextMenuHandlers'; Type = 'ContextMenu (all)' },
    @{ Key = 'Directory\shellex\ContextMenuHandlers';            Type = 'ContextMenu (folders)' },
    @{ Key = 'Directory\Background\shellex\ContextMenuHandlers'; Type = 'ContextMenu (background)' },
    @{ Key = 'Folder\shellex\ContextMenuHandlers';               Type = 'ContextMenu (folder)' },
    @{ Key = 'Drive\shellex\ContextMenuHandlers';                Type = 'ContextMenu (drives)' },
    @{ Key = 'Directory\shellex\DragDropHandlers';               Type = 'DragDrop (folders)' },
    @{ Key = 'Folder\shellex\DragDropHandlers';                  Type = 'DragDrop (folder)' },
    @{ Key = 'Drive\shellex\DragDropHandlers';                   Type = 'DragDrop (drives)' },
    @{ Key = '*\shellex\PropertySheetHandlers';                  Type = 'PropertySheet (files)' },
    @{ Key = 'Directory\shellex\PropertySheetHandlers';          Type = 'PropertySheet (folders)' }
)

function Get-WinCareCurrentSessionId {
    return (Get-Process -Id $PID).SessionId
}

function Get-WinCareLastLogonTime {
    # Most recent Winlogon 7001 (user logon notification) event; null when unavailable.
    $r = Get-WinCareEvents -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Winlogon'; Id = 7001 } -MaxEvents 1
    if ($r.Events.Count -gt 0) { return $r.Events[0].TimeCreated }
    return $null
}

function Get-WinCareExplorerStatus {
    param([object[]]$Sample)
    if (-not $Sample) { $Sample = Get-WinCareProcessSample -SampleSeconds 2 }
    $session = Get-WinCareCurrentSessionId
    $all = @($Sample | Where-Object { $_.Name -eq 'explorer' })
    $mine = @($all | Where-Object { $_.SessionId -eq $session } | Sort-Object StartTime)
    $logon = Get-WinCareLastLogonTime
    $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime

    $shell = $null
    if ($mine.Count -gt 0) { $shell = $mine[0] }

    $restartedSinceLogon = $null
    if ($shell -and $shell.StartTime) {
        $ref = $logon
        if (-not $ref) { $ref = $boot }
        if ($ref) { $restartedSinceLogon = ($shell.StartTime -gt $ref.AddMinutes(3)) }
    }
    $notResponding = @($mine | Where-Object { $_.Responding -eq $false })

    $autoRestart = $null
    try {
        $w = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction Stop
        if ($w.PSObject.Properties['AutoRestartShell']) { $autoRestart = [int]$w.AutoRestartShell }
    } catch { }

    $status = 'Running'
    if ($mine.Count -eq 0) { $status = 'NOT RUNNING' }
    elseif ($notResponding.Count -gt 0) { $status = 'NOT RESPONDING' }

    return [pscustomobject]@{
        Status              = $status
        SessionId           = $session
        InstancesInSession  = $mine.Count
        InstancesAllUsers   = $all.Count
        ShellPid            = $(if ($shell) { $shell.Id } else { $null })
        ShellStartTime      = $(if ($shell) { $shell.StartTime } else { $null })
        LastLogon           = $logon
        LastBoot            = $boot
        RestartedSinceLogon = $restartedSinceLogon
        NotRespondingCount  = $notResponding.Count
        CpuPercent          = [Math]::Round((($mine | Measure-Object -Property CpuPercent -Sum).Sum), 1)
        WorkingSetMB        = [Math]::Round((($mine | Measure-Object -Property WorkingSetMB -Sum).Sum), 0)
        PrivateMB           = [Math]::Round((($mine | Measure-Object -Property PrivateMB -Sum).Sum), 0)
        Handles             = (($mine | Measure-Object -Property Handles -Sum).Sum)
        Threads             = (($mine | Measure-Object -Property Threads -Sum).Sum)
        AutoRestartShell    = $autoRestart
        Instances           = $mine
    }
}

function Get-WinCareShellExtensions {
    # Enumerates registered shell extension handlers (read-only) and resolves their DLLs.
    param([switch]$IncludeMicrosoft)
    $blocked = @{}
    foreach ($bk in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked',
                      'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked')) {
        try {
            $item = Get-Item -LiteralPath $bk -ErrorAction Stop
            foreach ($v in $item.GetValueNames()) { $blocked[$v.ToUpper()] = $true }
        } catch { }
    }

    $cache = @{}
    $rows = foreach ($loc in $script:ShellExtensionLocations) {
        $path = 'Registry::HKEY_CLASSES_ROOT\' + $loc.Key
        $subs = @()
        try { $subs = @(Get-ChildItem -LiteralPath $path -ErrorAction Stop) } catch { continue }
        foreach ($s in $subs) {
            $handler = $s.PSChildName
            $val = [string]$s.GetValue('')
            $clsid = $null
            if ($val -match '^\{[0-9A-Fa-f\-]{36}\}$') { $clsid = $val }
            elseif ($handler -match '^\{[0-9A-Fa-f\-]{36}\}$') { $clsid = $handler }
            if (-not $clsid) { continue }
            if (-not $cache.ContainsKey($clsid)) { $cache[$clsid] = Resolve-WinCareClsid -Clsid $clsid }
            $r = $cache[$clsid]
            if (-not $IncludeMicrosoft -and $r.IsMicrosoft) { continue }
            [pscustomobject]@{
                Type      = $loc.Type
                Handler   = $handler
                Clsid     = $clsid
                Name      = $r.Name
                Dll       = $r.Dll
                DllExists = $r.DllExists
                Company   = $r.Company
                Microsoft = $r.IsMicrosoft
                Blocked   = $blocked.ContainsKey($clsid.ToUpper())
            }
        }
    }
    return @($rows)
}

function Get-WinCareIconOverlays {
    # Explorer only loads the first 15 overlay handlers (sorted by name); extras are ignored.
    $list = @()
    try {
        $list = @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\ShellIconOverlayIdentifiers' -ErrorAction Stop |
            Sort-Object PSChildName | ForEach-Object { $_.PSChildName })
    } catch { }
    return [pscustomobject]@{ Count = $list.Count; Names = $list; OverLimit = ($list.Count -gt 15) }
}

function Get-WinCareExplorerCacheInfo {
    $dir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
    $thumb = @(); $icon = @()
    if (Test-Path -LiteralPath $dir) {
        $thumb = @(Get-ChildItem -LiteralPath $dir -Filter 'thumbcache_*.db' -File -ErrorAction SilentlyContinue)
        $icon  = @(Get-ChildItem -LiteralPath $dir -Filter 'iconcache_*.db' -File -ErrorAction SilentlyContinue)
    }
    $tb = ($thumb | Measure-Object -Property Length -Sum).Sum
    $ib = ($icon  | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $tb) { $tb = 0 }
    if ($null -eq $ib) { $ib = 0 }
    return [pscustomobject]@{
        Folder          = $dir
        ThumbnailFiles  = $thumb.Count
        ThumbnailBytes  = [double]$tb
        IconFiles       = $icon.Count
        IconBytes       = [double]$ib
    }
}

function Get-WinCareExplorerCrashes {
    # Explorer crash/hang events, with fault modules matched to shell extension DLLs.
    param([int]$Days = 30, [object[]]$Extensions)
    $history = @(Get-WinCareCrashHistory -Days $Days -OnlyNames 'explorer.exe')
    if (-not $Extensions) { $Extensions = Get-WinCareShellExtensions }
    $byDll = @{}
    foreach ($e in $Extensions) {
        if ($e.Dll) { $byDll[[IO.Path]::GetFileName($e.Dll).ToLower()] = $e }
    }
    $rows = foreach ($h in $history) {
        $ext = $null
        if ($h.FaultModule -and $byDll.ContainsKey($h.FaultModule.ToLower())) { $ext = $byDll[$h.FaultModule.ToLower()] }
        [pscustomobject]@{
            Time             = $h.Time
            Type             = $h.Type
            FaultModule      = $h.FaultModule
            Exception        = $h.Exception
            ShellExtension   = $(if ($ext) { '{0} ({1})' -f $ext.Name, $ext.Company } else { $null })
        }
    }
    return @($rows)
}

function Get-WinCareExplorerFindings {
    param($Status, [object[]]$Crashes, [object[]]$Extensions, $Overlays, $Cache)
    $f = @()
    $t = (Get-WinCareConfig -Name 'config').thresholds
    if ($Status.Status -eq 'NOT RUNNING') {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Explorer' -Message 'explorer.exe is not running in your session.' -Recommendation 'Use Explorer menu > Restart Explorer.'
    }
    if ($Status.NotRespondingCount -gt 0) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Explorer' -Message ('{0} Explorer window(s) are not responding.' -f $Status.NotRespondingCount) -Recommendation 'Restart Explorer; if it recurs, check shell extensions and crash fault modules.'
    }
    if ($Status.RestartedSinceLogon) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message ('The shell process started at {0}, after logon ({1}): Explorer restarted or crashed during this session.' -f $Status.ShellStartTime, $Status.LastLogon)
    }
    if ($Status.CpuPercent -ge $t.processCpuPercentWarn) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message ('Explorer is using {0}% CPU.' -f $Status.CpuPercent) -Recommendation 'Often caused by a shell extension, a network drive or a folder with many thumbnails.'
    }
    if ($Status.Handles -ge $t.processHandleCountWarn) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message ('Explorer holds {0} handles (possible leak).' -f $Status.Handles) -Recommendation 'Restarting Explorer releases them; recurring growth points to an extension.'
    }
    if ($Status.AutoRestartShell -eq 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message 'AutoRestartShell is 0: Windows will not restart Explorer automatically after a crash.'
    }
    $crashes = @($Crashes | Where-Object { $_.Type -eq 'Crash' })
    $hangs   = @($Crashes | Where-Object { $_.Type -eq 'Hang' })
    if ($crashes.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message ('{0} Explorer crash(es) in the last 30 days.' -f $crashes.Count)
    }
    if ($hangs.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Explorer' -Message ('{0} Explorer hang(s) in the last 30 days.' -f $hangs.Count)
    }
    foreach ($g in ($Crashes | Where-Object { $_.ShellExtension } | Group-Object FaultModule)) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Shell extension' `
            -Message ('{0} Explorer crash(es) faulted in {1}, which belongs to shell extension {2}.' -f $g.Count, $g.Name, $g.Group[0].ShellExtension) `
            -Recommendation 'Update or uninstall that application. This is direct evidence, not a guess.'
    }
    foreach ($e in ($Extensions | Where-Object { -not $_.DllExists -and -not $_.Blocked })) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Shell extension' -Message ('Handler "{0}" ({1}) points to a missing DLL: {2}' -f $e.Handler, $e.Type, $e.Dll) `
            -Recommendation 'Leftover from an uninstalled app. Reinstall/uninstall the app to clean it up.'
    }
    if ($Overlays.OverLimit) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Icon overlays' -Message ('{0} icon overlay handlers are registered; Explorer only uses the first 15.' -f $Overlays.Count) `
            -Recommendation 'Sync clients (OneDrive, Dropbox, Google Drive) compete for these slots.'
    }
    if ($Cache.ThumbnailBytes -ge 1GB) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Thumbnail cache' -Message ('Thumbnail cache is {0}.' -f (Format-WCBytes $Cache.ThumbnailBytes)) -Recommendation 'Clear it from the Explorer menu if folders load thumbnails slowly.'
    }
    return $f
}

function Get-WinCareExplorerReport {
    $status = Get-WinCareExplorerStatus
    $ext = Get-WinCareShellExtensions
    $crashes = Get-WinCareExplorerCrashes -Days 30 -Extensions $ext
    $ov = Get-WinCareIconOverlays
    $cache = Get-WinCareExplorerCacheInfo
    return [pscustomobject]@{
        Meta            = (Get-WinCareReportMeta)
        Status          = ($status | Select-Object -Property * -ExcludeProperty Instances)
        Crashes30d      = $crashes
        ShellExtensions = $ext
        IconOverlays    = $ov
        Cache           = $cache
        Findings        = @(Get-WinCareExplorerFindings -Status $status -Crashes $crashes -Extensions $ext -Overlays $ov -Cache $cache)
    }
}

function Stop-WinCareSessionExplorer {
    # Stops explorer.exe in the current session only. Returns the stop time.
    $session = Get-WinCareCurrentSessionId
    $targets = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    $stopTime = Get-Date
    foreach ($p in $targets) {
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            Write-WinCareLog -Level 'CHANGE' -Message ('Stopped explorer.exe PID {0} (session {1}).' -f $p.Id, $session)
        } catch {
            Write-WinCareLog -Level 'WARN' -Message ('Could not stop explorer PID {0}: {1}' -f $p.Id, $_.Exception.Message)
        }
    }
    return $stopTime
}

function Start-WinCareSessionExplorer {
    # Waits for Winlogon to restart the shell (AutoRestartShell); starts it manually if needed.
    param([datetime]$StoppedAt, [int]$WaitSeconds = 8)
    $session = Get-WinCareCurrentSessionId
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        $new = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
        if ($new.Count -gt 0) { return 'Restarted automatically by Windows' }
        Start-Sleep -Milliseconds 500
    }
    Start-Process -FilePath (Join-Path $env:windir 'explorer.exe')
    Write-WinCareLog -Level 'CHANGE' -Message 'Started explorer.exe manually.'
    Start-Sleep -Seconds 3
    $new = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    if ($new.Count -gt 0) { return 'Started by WinCare' }
    return 'FAILED - start explorer.exe from Task Manager (Ctrl+Shift+Esc > Run new task)'
}

function Restart-WinCareExplorer {
    param([switch]$Force)
    if (-not $Force) {
        Write-WCInfo 'Open File Explorer windows will close. The taskbar and desktop disappear for a few seconds.'
        if (Test-WinCareAdmin) {
            Write-WCWarn 'WinCare is elevated. If Windows does not restart the shell itself, the new Explorer may start elevated; sign out and in to reset it.'
        }
        if (-not (Confirm-WinCareAction 'Restart explorer.exe for the current user?')) { Write-WCInfo 'Cancelled.'; return }
    }
    $t = Stop-WinCareSessionExplorer
    $result = Start-WinCareSessionExplorer -StoppedAt $t
    if ($result -like 'FAILED*') { Write-WCErr $result } else { Write-WCOk ('Explorer: ' + $result) }
    Write-WinCareLog -Message ('Explorer restart result: ' + $result)
}

function Clear-WinCareExplorerCache {
    $before = Get-WinCareExplorerCacheInfo
    Write-WCInfo ('Thumbnail cache: {0} files, {1}. Icon cache: {2} files, {3}.' -f $before.ThumbnailFiles, (Format-WCBytes $before.ThumbnailBytes), $before.IconFiles, (Format-WCBytes $before.IconBytes))
    Write-WCInfo 'Explorer must be stopped so the cache files are not locked. Thumbnails will be rebuilt as you browse.'
    if (-not (Confirm-WinCareAction 'Restart Explorer and delete thumbnail and icon cache files?')) { Write-WCInfo 'Cancelled.'; return }

    $t = Stop-WinCareSessionExplorer
    Start-Sleep -Seconds 2
    $deleted = 0; $locked = 0
    $files = @(Get-ChildItem -LiteralPath $before.Folder -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'thumbcache_*.db' -or $_.Name -like 'iconcache_*.db' })
    foreach ($file in $files) {
        try { Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop; $deleted++ } catch { $locked++ }
    }
    $result = Start-WinCareSessionExplorer -StoppedAt $t
    Write-WinCareLog -Level 'CHANGE' -Message ('Explorer cache cleanup: {0} deleted, {1} locked.' -f $deleted, $locked)
    Write-WCOk ('Deleted {0} cache file(s).' -f $deleted)
    if ($locked -gt 0) { Write-WCWarn ('{0} file(s) were in use by another process and were kept.' -f $locked) }
    Write-WCOk ('Explorer: ' + $result)
}

function Show-WinCareExplorerMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'EXPLORER.EXE REPAIR'
        Write-Host ' [1] Check Explorer Status'
        Write-Host ' [2] Analyze Explorer Resource Usage'
        Write-Host ' [3] Check Explorer Crash History'
        Write-Host ' [4] Restart Explorer'
        Write-Host ' [5] Analyze Shell Extensions'
        Write-Host ' [6] Clear Thumbnail and Icon Cache'
        Write-Host ' [7] Export Explorer Report (JSON)'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                $s = Get-WinCareExplorerStatus
                $sc = [ConsoleColor]::Green
                if ($s.Status -ne 'Running') { $sc = [ConsoleColor]::Red }
                Write-WCSection 'Explorer status'
                Write-WCKeyValue 'Status' $s.Status $sc
                Write-WCKeyValue 'Instances (your session)' $s.InstancesInSession
                Write-WCKeyValue 'Shell PID' $s.ShellPid
                Write-WCKeyValue 'Shell started' $s.ShellStartTime
                Write-WCKeyValue 'Last logon' $s.LastLogon
                $rc = [ConsoleColor]::Green
                if ($s.RestartedSinceLogon) { $rc = [ConsoleColor]::Yellow }
                Write-WCKeyValue 'Restarted since logon' $s.RestartedSinceLogon $rc
                Write-WCKeyValue 'Not responding windows' $s.NotRespondingCount
                Write-WCKeyValue 'AutoRestartShell' $s.AutoRestartShell
                Wait-WinCareKey
            }
            '2' {
                Write-WCInfo 'Sampling for 2 seconds...'
                $s = Get-WinCareExplorerStatus
                Write-WCKeyValue 'CPU (all instances)' ('{0}%' -f $s.CpuPercent)
                Write-WCKeyValue 'Working set' ('{0} MB' -f $s.WorkingSetMB)
                Write-WCKeyValue 'Private memory' ('{0} MB' -f $s.PrivateMB)
                Write-WCKeyValue 'Handles' $s.Handles
                Write-WCKeyValue 'Threads' $s.Threads
                $s.Instances | Format-Table Id, CpuPercent, WorkingSetMB, PrivateMB, Handles, Threads, StartTime, Responding -AutoSize | Out-String -Width 200 | Out-Host
                $cache = Get-WinCareExplorerCacheInfo
                Write-WCKeyValue 'Thumbnail cache' ('{0} files, {1}' -f $cache.ThumbnailFiles, (Format-WCBytes $cache.ThumbnailBytes))
                Write-WCKeyValue 'Icon cache' ('{0} files, {1}' -f $cache.IconFiles, (Format-WCBytes $cache.IconBytes))
                Wait-WinCareKey
            }
            '3' {
                Write-WCInfo 'Reading Application log and shell extension registrations...'
                $cr = Get-WinCareExplorerCrashes -Days 30
                if ($cr.Count -eq 0) { Write-WCOk 'No Explorer crash or hang events in the last 30 days.' }
                else {
                    $cr | Sort-Object Time -Descending | Format-Table Time, Type, FaultModule, Exception, ShellExtension -AutoSize | Out-String -Width 220 | Out-Host
                    $linked = @($cr | Where-Object { $_.ShellExtension })
                    if ($linked.Count -gt 0) { Write-WCWarn ('{0} event(s) faulted inside a third-party shell extension (see ShellExtension column).' -f $linked.Count) }
                }
                Wait-WinCareKey
            }
            '4' { Restart-WinCareExplorer; Wait-WinCareKey }
            '5' {
                Write-WCInfo 'Resolving registered handlers (non-Microsoft only)...'
                $ext = Get-WinCareShellExtensions
                if ($ext.Count -eq 0) { Write-WCOk 'No third-party shell extensions registered.' }
                else {
                    $ext | Sort-Object Company, Name | Format-Table Type, Handler, Company, DllExists, Blocked, Dll -AutoSize | Out-String -Width 240 | Out-Host
                    Write-WCInfo ('{0} third-party handler(s). Missing DLLs and handlers named in crash fault modules are the ones to act on.' -f $ext.Count)
                }
                $ov = Get-WinCareIconOverlays
                Write-WCKeyValue 'Icon overlay handlers' ('{0} (limit 15)' -f $ov.Count)
                Wait-WinCareKey
            }
            '6' { Clear-WinCareExplorerCache; Wait-WinCareKey }
            '7' {
                $r = Get-WinCareExplorerReport
                Write-WCFindings -Findings $r.Findings
                Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'explorer' -Data $r))
                Wait-WinCareKey
            }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
