<#
.SYNOPSIS
    WinCare Ultimate - Shell Edition. Windows 11 diagnostics, optimization and repair toolkit.

.DESCRIPTION
    Run without arguments (or with -Menu) for the interactive menu.
    Run with -Scan for non-interactive diagnostics that write a JSON report to .\reports.

.EXAMPLE
    .\WinCare.ps1 -Menu
.EXAMPLE
    .\WinCare.ps1 -Scan Full
.EXAMPLE
    .\WinCare.ps1 -Scan Shutdown
.EXAMPLE
    .\WinCare.ps1 -Repair WindowsSettings
.EXAMPLE
    .\WinCare.ps1 -Repair SystemFiles -WhatIf
.EXAMPLE
    .\WinCare.ps1 -Optimize Aggressive -WhatIf
.EXAMPLE
    .\WinCare.ps1 -Restore -BackupId WC-20261203-101500-ab12
#>
param(
    [switch]$Menu,
    [ValidateSet('Full', 'System', 'Processes', 'Services', 'Shutdown')]
    [string]$Scan,
    [ValidateSet('Safe', 'Balanced', 'Aggressive')]
    [string]$Optimize,
    [ValidateSet('SystemFiles', 'WindowsSettings', 'TeamsCache', 'Teams', 'Store', 'WindowsUpdate', 'QuickCheck')]
    [string]$Repair,
    [ValidateSet('Start', 'Stop', 'Status')]
    [string]$Monitor,
    [switch]$Restore,
    [string]$BackupId,
    [switch]$Report,
    [switch]$WhatIf,
    [switch]$CompleteRestartMeasurement
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

if ($PSVersionTable.PSVersion.Major -lt 5) {
    Write-Host 'WinCare requires Windows PowerShell 5.1 or later.' -ForegroundColor Red
    exit 1
}

foreach ($m in @('Common', 'System', 'Process', 'Services', 'Explorer', 'TaskHost', 'Shutdown', 'Apps', 'Repair', 'Optimizer')) {
    Import-Module (Join-Path (Join-Path $Root 'modules') ($m + '.psm1')) -Force -DisableNameChecking
}

try { $Host.UI.RawUI.WindowTitle = 'WinCare Ultimate' } catch { }
Initialize-WinCare -Root $Root

# ---------------------------------------------------------------------------
# Full diagnostics
# ---------------------------------------------------------------------------

function Invoke-WinCareFullDiagnostics {
    param([switch]$Quiet)
    $started = Get-Date
    Write-WinCareLog -Message 'Full diagnostics started.'

    Write-WCInfo '[1/7] Collecting system information...'
    $system = Get-WinCareSystemOverview
    Write-WCInfo '[2/7] Sampling processes and reading crash history...'
    $proc = Get-WinCareProcessReport
    Write-WCInfo '[3/7] Scanning services...'
    $svc = Get-WinCareServiceReport
    Write-WCInfo '[4/7] Checking Explorer and shell extensions...'
    $explorer = Get-WinCareExplorerReport
    Write-WCInfo '[5/7] Checking Task Host...'
    $taskhost = Get-WinCareTaskHostDiagnostics -SkipFailedTasks
    Write-WCInfo '[6/7] Analyzing restarts and shutdowns (30 days)...'
    $shutdown = New-WinCareShutdownReport -Days 30 -NoExport
    Write-WCInfo '[7/7] Checking Windows Settings, AppX infrastructure and Windows Update...'
    $settings = Get-WinCareSettingsDiagnosis
    $appxInfra = Get-WinCareAppxInfrastructure
    $wu = Get-WinCareWindowsUpdateDiagnosis

    # The generic Task Host Window hint is useful in its own module, not in the combined summary.
    $thFindings = @($taskhost.Findings | Where-Object { $_.Area -ne 'Task Host Window' })
    $findings = @($system.Findings) + @($proc.Findings) + @($svc.Findings) + @($explorer.Findings) + $thFindings + @($shutdown.Findings) + @($settings.Findings) + @($appxInfra.Findings) + @($wu.Findings)
    $order = @{ 'Critical' = 0; 'Warning' = 1; 'Info' = 2 }
    $findings = @($findings | Sort-Object { $order[$_.Severity] })

    $report = [pscustomobject]@{
        Meta            = (Get-WinCareReportMeta)
        DurationSeconds = [Math]::Round(((Get-Date) - $started).TotalSeconds, 1)
        FindingCounts   = [pscustomobject]@{
            Critical = @($findings | Where-Object { $_.Severity -eq 'Critical' }).Count
            Warning  = @($findings | Where-Object { $_.Severity -eq 'Warning' }).Count
            Info     = @($findings | Where-Object { $_.Severity -eq 'Info' }).Count
        }
        Findings  = $findings
        System    = $system
        Processes = ($proc | Select-Object Meta, CriticalProcesses, TopCpu, TopMemory, CrashSummary7d, Findings)
        Services  = ($svc | Select-Object Summary, Findings, SvchostMap, Services)
        Explorer  = $explorer
        TaskHost  = $taskhost
        Shutdown  = ($shutdown | Select-Object -Property * -ExcludeProperty ReportPath)
        Settings  = $settings
        AppxInfrastructure = $appxInfra
        WindowsUpdate = $wu
    }
    $path = Export-WinCareJson -Name 'full-diagnostics' -Data $report
    Write-WinCareLog -Message ('Full diagnostics finished: {0} critical, {1} warning, {2} info.' -f $report.FindingCounts.Critical, $report.FindingCounts.Warning, $report.FindingCounts.Info)

    if (-not $Quiet) {
        Write-WCTitle 'FULL SYSTEM DIAGNOSTICS - RESULT'
        Write-WCKeyValue 'Duration' ('{0} s' -f $report.DurationSeconds)
        Write-WCKeyValue 'Critical' $report.FindingCounts.Critical ([ConsoleColor]::Red)
        Write-WCKeyValue 'Warning' $report.FindingCounts.Warning ([ConsoleColor]::Yellow)
        Write-WCKeyValue 'Info' $report.FindingCounts.Info ([ConsoleColor]::Cyan)
        Write-WCSection 'Findings'
        Write-WCFindings -Findings $findings
        Write-WCSection 'Critical Windows processes'
        $proc.CriticalProcesses | Format-Table Name, Instances, CpuPercent, WorkingSetMB, Handles, Status -AutoSize | Out-String -Width 200 | Out-Host
        Write-WCSection 'Top 5 CPU / memory'
        $proc.TopCpu | Select-Object -First 5 | Format-Table Name, Id, CpuPercent, PrivateMB -AutoSize | Out-String -Width 200 | Out-Host
        $proc.TopMemory | Select-Object -First 5 | Format-Table Name, Id, PrivateMB, CpuPercent -AutoSize | Out-String -Width 200 | Out-Host
    }
    Write-WCOk ('Report saved: ' + $path)
    return $report
}

# ---------------------------------------------------------------------------
# Interactive menu
# ---------------------------------------------------------------------------

function Show-WinCareHeader {
    $d = $null
    try { $d = Get-WinCareDashboard } catch { Write-WinCareLog -Level 'WARN' -Message ('Dashboard failed: ' + $_.Exception.Message) }
    Write-Host ('=' * 60) -ForegroundColor DarkCyan
    Write-Host '                 WINCARE ULTIMATE' -ForegroundColor Cyan
    Write-Host '          WINDOWS DIAGNOSTICS & OPTIMIZER' -ForegroundColor Cyan
    Write-Host ('       v{0}  -  Diagnose. Optimize. Repair. Stabilize.' -f (Get-WinCareVersion)) -ForegroundColor DarkGray
    Write-Host ('=' * 60) -ForegroundColor DarkCyan
    if ($d) {
        Write-WCKeyValue 'Windows' $d.Windows -Width 12
        $ac = [ConsoleColor]::Yellow; $at = 'No (read-only diagnostics)'
        if ($d.IsAdmin) { $ac = [ConsoleColor]::Green; $at = 'Yes' }
        Write-WCKeyValue 'Administrator' $at $ac -Width 12
        $cc = [ConsoleColor]::Green
        if ($d.CpuPercent -ge 85) { $cc = [ConsoleColor]::Red } elseif ($d.CpuPercent -ge 60) { $cc = [ConsoleColor]::Yellow }
        Write-WCKeyValue 'CPU' ('{0}%' -f $d.CpuPercent) $cc -Width 12
        $rc = [ConsoleColor]::Green
        if ($d.RamPercent -ge 85) { $rc = [ConsoleColor]::Red } elseif ($d.RamPercent -ge 70) { $rc = [ConsoleColor]::Yellow }
        Write-WCKeyValue 'RAM' $d.RamText $rc -Width 12
        $dc = [ConsoleColor]::Green
        if ($d.DiskHealth -notlike 'Healthy*') { $dc = [ConsoleColor]::Red }
        Write-WCKeyValue 'Disk health' $d.DiskHealth $dc -Width 12
        Write-WCKeyValue 'Uptime' $d.Uptime -Width 12
        $sc = [ConsoleColor]::Green
        if ($d.Status -ne 'OK') { $sc = [ConsoleColor]::Yellow }
        Write-WCKeyValue 'Status' $d.Status $sc -Width 12
        Write-Host ('=' * 60) -ForegroundColor DarkCyan
    }
}

function Show-WinCareMainMenu {
    # A measured restart whose RunOnce did not fire (e.g. WinCare folder moved) is completed here.
    if (Test-WinCareRestartMeasurementReady) {
        Clear-Host
        Write-WCInfo 'Completing the pending restart measurement...'
        [void](Complete-WinCareRestartMeasurement)
        Wait-WinCareKey
    }
    while ($true) {
        Clear-Host
        Show-WinCareHeader
        Write-Host ''
        Write-Host ' [1] System Overview'
        Write-Host ' [2] Full System Diagnostics'
        Write-Host ' [3] Process Monitor'
        Write-Host ' [4] Windows Services Manager'
        Write-Host ' [5] Explorer.exe Repair'
        Write-Host ' [6] Task Host Diagnostics'
        Write-Host ' [7] Slow Restart & Shutdown Analyzer'
        Write-Host ' [8] Windows Apps & AppX Repair'
        Write-Host ' [9] Windows System Repair'
        Write-Host ' [10] Performance Optimizer'
        Write-Host ' [11] Aggressive Optimization'
        Write-Host ' [14] Restore Previous Changes'
        if (-not (Test-WinCareAdmin)) {
            Write-Host ' [A] Relaunch as Administrator' -ForegroundColor Yellow
        }
        Write-Host ' [L] Open logs and reports folder'
        Write-Host ' [0] Exit'
        Write-Host ''
        Write-Host ' Phase 5 adds: background monitor, HTML reports and ZIP export.' -ForegroundColor DarkGray
        Write-Host ('=' * 60) -ForegroundColor DarkCyan

        $c = Read-WinCareChoice
        try {
            switch ($c) {
                '1' { Clear-Host; Show-WinCareSystemOverview; Wait-WinCareKey }
                '2' { Clear-Host; [void](Invoke-WinCareFullDiagnostics); Wait-WinCareKey }
                '3' { Show-WinCareProcessMenu }
                '4' { Show-WinCareServicesMenu }
                '5' { Show-WinCareExplorerMenu }
                '6' { Show-WinCareTaskHostMenu }
                '7' { Show-WinCareShutdownMenu }
                '8' { Show-WinCareAppsMenu }
                '9' { Show-WinCareRepairMenu }
                '10' { Show-WinCareOptimizerMenu }
                '11' { Show-WinCareAggressiveMenu }
                '14' { Show-WinCareRestoreMenu }
                { $_ -eq 'A' -or $_ -eq 'a' } {
                    if (Start-WinCareElevated -Arguments @('-Menu')) { return }
                    Wait-WinCareKey
                }
                { $_ -eq 'L' -or $_ -eq 'l' } {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f (Join-Path $Root 'reports'))
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f (Join-Path $Root 'logs'))
                }
                '0' { return }
                ''  { }
                default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
            }
        } catch {
            Write-WCErr ('Operation failed: ' + $_.Exception.Message)
            Write-WinCareLog -Level 'ERROR' -Message ('Menu option {0} failed: {1} {2}' -f $c, $_.Exception.Message, $_.ScriptStackTrace)
            Wait-WinCareKey
        }
    }
}

# ---------------------------------------------------------------------------
# Dispatcher
# ---------------------------------------------------------------------------

function Write-WinCareNotYet {
    param([string]$Feature, [int]$Phase)
    Write-WCWarn ('{0} is scheduled for Phase {1} and is not available in v{2} yet.' -f $Feature, $Phase, (Get-WinCareVersion))
    Write-WinCareLog -Level 'WARN' -Message ('Requested unavailable feature: ' + $Feature)
}

$exitCode = 0
try {
    if ($CompleteRestartMeasurement) {
        Clear-Host
        $res = Complete-WinCareRestartMeasurement -FromRunOnce
        Wait-WinCareKey
    }
    elseif ($Scan) {
        switch ($Scan) {
            'Full'      { [void](Invoke-WinCareFullDiagnostics) }
            'System'    { $o = Get-WinCareSystemOverview; Show-WinCareSystemOverview -Overview $o; Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'system' -Data $o)) }
            'Processes' { $r = Get-WinCareProcessReport; Write-WCFindings -Findings $r.Findings; Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'processes' -Data $r)) }
            'Services'  { $r = Get-WinCareServiceReport; foreach ($p in $r.Summary.PSObject.Properties) { Write-WCKeyValue $p.Name $p.Value }; Write-WCFindings -Findings $r.Findings; Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'services' -Data $r)) }
            'Shutdown'  { $r = New-WinCareShutdownReport -Days 30; Write-WCFindings -Findings $r.Findings; Write-WCOk ('Report saved: ' + $r.ReportPath) }
        }
    }
    elseif ($Report)   { [void](Invoke-WinCareFullDiagnostics -Quiet) }
    elseif ($Optimize) {
        if ($Optimize -ne 'Safe' -and -not $WhatIf -and -not (Test-WinCareAdmin)) {
            Write-WCWarn ('The {0} profile changes services: run from an elevated terminal, or add -WhatIf to preview.' -f $Optimize)
            $exitCode = 3
        } else { Invoke-WinCareOptimization -ProfileName $Optimize -Preview:$WhatIf }
    }
    elseif ($Repair) {
        switch ($Repair) {
            'SystemFiles'     { Invoke-WinCareRecommendedRepair -Preview:$WhatIf }
            'WindowsSettings' { Repair-WinCareWindowsSettings -Preview:$WhatIf }
            'TeamsCache'      { Clear-WinCareTeamsCache -Preview:$WhatIf }
            'Teams'           { Repair-WinCareTeams -Preview:$WhatIf }
            'Store'           { Repair-WinCareStore -Preview:$WhatIf }
            'WindowsUpdate'   { Reset-WinCareWindowsUpdate -Preview:$WhatIf }
            'QuickCheck'      { $q = Get-WinCareQuickHealth; Write-WCFindings -Findings $q.Findings; Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'quick-health' -Data $q)) }
        }
    }
    elseif ($Monitor)  { Write-WinCareNotYet -Feature 'Background monitoring' -Phase 5; $exitCode = 2 }
    elseif ($Restore) {
        if ($BackupId) {
            if (-not (Restore-WinCareBackup -BackupId $BackupId -Preview:$WhatIf)) { $exitCode = 1 }
        } else {
            $list = Get-WinCareBackups
            if ($list.Count -eq 0) { Write-WCInfo 'No WinCare backups found.' }
            else {
                $list | Format-Table BackupId, Created, Action, Services, Startup, Tasks, RestoredAt -AutoSize | Out-String -Width 220 | Out-Host
                Write-WCInfo 'Restore one with:  .\WinCare.ps1 -Restore -BackupId <BackupId>   (add -WhatIf to preview)'
            }
        }
    }
    else               { Show-WinCareMainMenu }
}
catch {
    Write-WCErr ('WinCare error: ' + $_.Exception.Message)
    Write-WinCareLog -Level 'ERROR' -Message ('Unhandled: {0} {1}' -f $_.Exception.Message, $_.ScriptStackTrace)
    $exitCode = 1
}

Write-WinCareLog -Message ('Session ended with exit code {0}.' -f $exitCode)
exit $exitCode
