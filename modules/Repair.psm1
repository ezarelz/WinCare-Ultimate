# WinCare Ultimate - Repair.psm1
# Native Windows repair tools: restore point, DISM, SFC, CHKDSK online scan, Windows Update,
# component store and AppX infrastructure. Long or system-changing operations always ask first.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'System.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Apps.psm1') -DisableNameChecking

# ---------------------------------------------------------------------------
# Native tool runner
# ---------------------------------------------------------------------------

function Read-WinCareToolOutput {
    # Reads a redirected output file while the tool may still write to it.
    # SFC writes UTF-16LE when redirected; DISM/CHKDSK write in the console (OEM) code page.
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $bytes = $null
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $bytes = New-Object byte[] $fs.Length
            [void]$fs.Read($bytes, 0, $bytes.Length)
        } finally { $fs.Dispose() }
    } catch { return '' }
    if (-not $bytes -or $bytes.Length -eq 0) { return '' }
    $sampleLen = [Math]::Min(400, $bytes.Length)
    $zeros = 0
    for ($i = 1; $i -lt $sampleLen; $i += 2) { if ($bytes[$i] -eq 0) { $zeros++ } }
    if ($zeros -gt ($sampleLen / 4)) { $text = [Text.Encoding]::Unicode.GetString($bytes) }
    else { $text = [Console]::OutputEncoding.GetString($bytes) }
    return ($text -replace "`0", '')
}

function ConvertTo-WinCareCleanToolText {
    # Collapses carriage-return progress updates so each line keeps only its final state.
    param([string]$Text)
    $lines = foreach ($l in ($Text -split "`n")) {
        $seg = ($l -split "`r" | Where-Object { $_.Trim() } | Select-Object -Last 1)
        if ($null -ne $seg) { $seg.TrimEnd() }
    }
    return (@($lines) -join [Environment]::NewLine)
}

function Invoke-WinCareNativeTool {
    # Runs a built-in Windows tool, shows its live progress line, and saves the full output.
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [Parameter(Mandatory = $true)][string]$Name
    )
    $tmpOut = [IO.Path]::GetTempFileName()
    $tmpErr = [IO.Path]::GetTempFileName()
    $start = Get-Date
    Write-WinCareLog -Message ('Running {0} {1}' -f $FilePath, ($ArgumentList -join ' '))
    $sp = @{ FilePath = $FilePath; NoNewWindow = $true; PassThru = $true; RedirectStandardOutput = $tmpOut; RedirectStandardError = $tmpErr }
    if ($ArgumentList.Count -gt 0) { $sp['ArgumentList'] = $ArgumentList }
    $p = Start-Process @sp
    $null = $p.Handle   # keeps the handle so ExitCode is available after exit
    while (-not $p.HasExited) {
        Start-Sleep -Milliseconds 1000
        $raw = Read-WinCareToolOutput -Path $tmpOut
        $last = ($raw -split "[`r`n]" | Where-Object { $_.Trim() } | Select-Object -Last 1)
        $el = (Get-Date) - $start
        $line = ('  [{0:00}:{1:00}] {2}' -f [int][Math]::Floor($el.TotalMinutes), $el.Seconds, ([string]$last).Trim())
        if ($line.Length -gt 110) { $line = $line.Substring(0, 110) }
        Write-Host ("`r" + $line.PadRight(110)) -NoNewline -ForegroundColor DarkGray
    }
    $p.WaitForExit()
    Write-Host ''
    $text = ConvertTo-WinCareCleanToolText -Text ((Read-WinCareToolOutput -Path $tmpOut) + "`n" + (Read-WinCareToolOutput -Path $tmpErr))
    Remove-Item -LiteralPath $tmpOut, $tmpErr -Force -ErrorAction SilentlyContinue

    $logDir = Join-Path (Get-WinCareRoot) 'reports'
    $logFile = Join-Path $logDir ('repair-{0}-{1:yyyyMMdd-HHmmss}.txt' -f $Name, (Get-Date))
    $header = '{0} {1}{2}Started {3}  Exit code {4}{2}{2}' -f $FilePath, ($ArgumentList -join ' '), [Environment]::NewLine, $start, $p.ExitCode
    Set-Content -LiteralPath $logFile -Value ($header + $text) -Encoding UTF8
    return [pscustomobject]@{
        ExitCode    = $p.ExitCode
        Output      = $text
        LogFile     = $logFile
        DurationSec = [Math]::Round(((Get-Date) - $start).TotalSeconds, 0)
    }
}

# ---------------------------------------------------------------------------
# Restore point
# ---------------------------------------------------------------------------

function Get-WinCareRestorePoints {
    $rows = foreach ($rp in @(Get-CimInstance -Namespace 'root/default' -ClassName SystemRestore -ErrorAction SilentlyContinue)) {
        $t = $null
        try { $t = [datetime]::ParseExact(([string]$rp.CreationTime).Substring(0, 14), 'yyyyMMddHHmmss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal) } catch { }
        [pscustomobject]@{ Sequence = $rp.SequenceNumber; Created = $t; Description = $rp.Description }
    }
    return @($rows | Sort-Object Sequence -Descending)
}

function New-WinCareRestorePoint {
    # Creates a System Restore point. Windows allows one per 24 hours by default; an existing
    # recent point is reported instead of being treated as a failure.
    param([string]$Description = 'WinCare Ultimate repair')
    if (-not (Assert-WinCareAdmin 'Creating a restore point')) { return 'NotAdmin' }
    $before = Get-WinCareRestorePoints
    Write-WCInfo 'Creating a System Restore point (can take up to a minute)...'
    $rv = $null
    try {
        $r = Invoke-CimMethod -Namespace 'root/default' -ClassName SystemRestore -MethodName CreateRestorePoint -Arguments @{
            Description = $Description; RestorePointType = [uint32]12; EventType = [uint32]100 } -ErrorAction Stop
        $rv = $r.ReturnValue
    } catch {
        $rv = -1
        Write-WinCareLog -Level 'WARN' -Message ('CreateRestorePoint failed: ' + $_.Exception.Message)
    }
    $after = Get-WinCareRestorePoints
    if ($after.Count -gt $before.Count) {
        Write-WCOk ('Restore point created: ' + $after[0].Description)
        Add-WinCareRepairHistory -Action 'Restore point' -Target $Description -Result 'Success'
        return 'Created'
    }
    if ($rv -eq 0 -and $after.Count -gt 0 -and $after[0].Created -and ((Get-Date) - $after[0].Created).TotalHours -lt 24) {
        Write-WCInfo ('Windows skipped it: a restore point from the last 24 hours already exists ({0}, "{1}").' -f $after[0].Created, $after[0].Description)
        return 'Recent'
    }
    Write-WCWarn ('Restore point could not be created (return code {0}). System Protection is probably turned off for {1}.' -f $rv, $env:SystemDrive)
    if (Confirm-WinCareAction ('Turn on System Protection for {0} and try again?' -f $env:SystemDrive)) {
        try {
            Invoke-CimMethod -Namespace 'root/default' -ClassName SystemRestore -MethodName Enable -Arguments @{ Drive = ($env:SystemDrive + '\') } -ErrorAction Stop | Out-Null
            Add-WinCareRepairHistory -Action 'Enable System Protection' -Target $env:SystemDrive -Result 'Success'
            Invoke-CimMethod -Namespace 'root/default' -ClassName SystemRestore -MethodName CreateRestorePoint -Arguments @{
                Description = $Description; RestorePointType = [uint32]12; EventType = [uint32]100 } -ErrorAction Stop | Out-Null
            if ((Get-WinCareRestorePoints).Count -gt $before.Count) { Write-WCOk 'Restore point created.'; return 'Created' }
        } catch { Write-WCErr ('Failed: ' + $_.Exception.Message) }
    }
    Add-WinCareRepairHistory -Action 'Restore point' -Target $Description -Result 'Failed' -Detail ('Return code ' + $rv)
    return 'Failed'
}

# ---------------------------------------------------------------------------
# DISM and SFC
# ---------------------------------------------------------------------------

function Invoke-WinCareDism {
    # Uses Repair-WindowsImage (language-independent ImageHealthState); falls back to dism.exe.
    param([ValidateSet('CheckHealth', 'ScanHealth', 'RestoreHealth')][string]$Mode)
    if (-not (Assert-WinCareAdmin ('DISM ' + $Mode))) { return $null }
    $start = Get-Date
    $state = $null; $err = $null; $log = $null
    Write-WCInfo ('DISM /{0} started at {1:HH:mm}. ' -f $Mode, $start)
    if ($Mode -eq 'RestoreHealth') { Write-WCInfo 'Typical duration 10-30 minutes; it may sit at one percentage for a long time. Internet (Windows Update) is used as the repair source.' }
    elseif ($Mode -eq 'ScanHealth') { Write-WCInfo 'Typical duration 5-15 minutes.' }

    $useNative = -not (Get-Command -Name Repair-WindowsImage -ErrorAction SilentlyContinue)
    if (-not $useNative) {
        $params = @{ Online = $true; ErrorAction = 'Stop' }
        $params[$Mode] = $true
        try {
            $r = @(Repair-WindowsImage @params) | Where-Object { $_ -and $_.PSObject.Properties['ImageHealthState'] } | Select-Object -Last 1
            if ($r) { $state = [string]$r.ImageHealthState }
            if (-not $state) {
                # Some builds return no health state after RestoreHealth; confirm with a quick CheckHealth.
                Write-WinCareLog -Level 'WARN' -Message ('Repair-WindowsImage -{0} returned no ImageHealthState; verifying with CheckHealth.' -f $Mode)
                $chk = @(Repair-WindowsImage -Online -CheckHealth -ErrorAction Stop) | Select-Object -Last 1
                if ($chk) { $state = [string]$chk.ImageHealthState }
            }
            if (-not $state) { $useNative = $true }
        } catch {
            $err = $_.Exception.Message
            if ($err -match '800f0|0x800f') { $state = 'Error' }
            else {
                # The DISM PowerShell module itself failed (not a repair error): use dism.exe instead.
                Write-WinCareLog -Level 'WARN' -Message ('Repair-WindowsImage failed ({0}); falling back to dism.exe.' -f $err)
                $useNative = $true; $err = $null
            }
        }
    }
    if ($useNative) {
        $res = Invoke-WinCareNativeTool -FilePath (Join-Path $env:windir 'System32\dism.exe') -ArgumentList @('/Online', '/Cleanup-Image', ('/' + $Mode)) -Name ('dism-' + $Mode)
        $log = $res.LogFile
        if ($res.ExitCode -eq 0) { $state = 'Completed' }
        else {
            $state = 'Error'
            $err = ('dism.exe exit code {0} (0x{1:X8})' -f $res.ExitCode, $res.ExitCode)
            $hr = ([regex]::Match([string]$res.Output, '0x[0-9a-fA-F]{8}')).Value
            if ($hr) { $err += ', error ' + $hr }
        }
    }
    $dur = [Math]::Round(((Get-Date) - $start).TotalMinutes, 1)

    $result = 'Info'
    switch ($state) {
        'Healthy'      { $result = 'Success'; Write-WCOk ('DISM {0}: component store is healthy. ({1} min)' -f $Mode, $dur) }
        'Repairable'   { $result = 'Partial'; Write-WCWarn ('DISM {0}: corruption found and it is REPAIRABLE. Run DISM RestoreHealth. ({1} min)' -f $Mode, $dur) }
        'NonRepairable' { $result = 'Failed'; Write-WCErr ('DISM {0}: corruption is NOT repairable online. An in-place upgrade (repair install) of Windows is the next step.' -f $Mode) }
        'Completed'    { $result = 'Success'; Write-WCOk ('dism.exe /{0} completed. Log: {1}' -f $Mode, $log) }
        default {
            $result = 'Failed'
            if (-not $err) { $err = 'no result was returned' }
            Write-WCErr ('DISM {0} failed: {1}' -f $Mode, $err)
            Write-WCInfo ('DISM log: {0}' -f (Join-Path $env:windir 'Logs\DISM\dism.log'))
            if ($err -match '800f081f|800f0906|800f0907|800f0950|800f0915') {
                Write-WCInfo 'Repair files could not be downloaded. Check internet/Windows Update, or use Windows installation media:'
                Write-WCInfo '  DISM /Online /Cleanup-Image /RestoreHealth /Source:wim:X:\sources\install.wim:1 /LimitAccess'
            }
        }
    }
    Add-WinCareRepairHistory -Action ('DISM ' + $Mode) -Target 'Component store' -Result $result -Detail ('State {0}; {1} min; {2}' -f $state, $dur, $err)
    return [pscustomobject]@{ Mode = $Mode; State = $state; DurationMin = $dur; Error = $err; LogFile = $log }
}

function Get-WinCareSfcCbsSummary {
    # Reads [SR] (System Repair) lines written to CBS.log since $Since. Language-independent.
    param([datetime]$Since)
    $cbs = Join-Path $env:windir 'Logs\CBS\CBS.log'
    $res = [pscustomobject]@{ Completed = $false; Repaired = 0; CannotRepair = 0; CannotRepairFiles = @(); RepairedFiles = @(); Readable = $true }
    $text = Read-WinCareToolOutput -Path $cbs
    if (-not $text) { $res.Readable = $false; return $res }
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -notmatch '\[SR\]') { continue }
        if ($line.Length -lt 19) { continue }
        $t = $null
        try { $t = [datetime]::ParseExact($line.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) } catch { continue }
        if ($t -lt $Since) { continue }
        if ($line -match 'Verify complete') { $res.Completed = $true }
        if ($line -match 'Cannot repair member file (.+)$') { $res.CannotRepair++; $res.CannotRepairFiles += $Matches[1].Trim() }
        elseif ($line -match 'Repairing corrupted file (.+)$') { $res.Repaired++; $res.RepairedFiles += $Matches[1].Trim() }
        elseif ($line -match 'Repaired file (.+)$') { $res.Repaired++; $res.RepairedFiles += $Matches[1].Trim() }
    }
    return $res
}

function Invoke-WinCareSfc {
    param([ValidateSet('VerifyOnly', 'ScanNow')][string]$Mode = 'ScanNow')
    if (-not (Assert-WinCareAdmin ('SFC ' + $Mode))) { return $null }
    $arg = '/scannow'
    if ($Mode -eq 'VerifyOnly') { $arg = '/verifyonly' }
    Write-WCInfo ('SFC {0} started. Typical duration 5-20 minutes; do not close this window.' -f $arg)
    $since = (Get-Date).AddSeconds(-5)
    $run = Invoke-WinCareNativeTool -FilePath (Join-Path $env:windir 'System32\sfc.exe') -ArgumentList @($arg) -Name ('sfc-' + $Mode)
    Start-Sleep -Seconds 2
    $cbs = Get-WinCareSfcCbsSummary -Since $since

    if (-not $cbs.Readable -or (-not $cbs.Completed -and $cbs.Repaired -eq 0 -and $cbs.CannotRepair -eq 0)) {
        # CBS.log locked or not written: use SFC's own console output (English phrases) as a second source.
        $o = [string]$run.Output
        if ($o -match 'did not find any integrity violations') { $cbs.Completed = $true; $cbs.Readable = $true }
        elseif ($o -match 'unable to fix some of them') { $cbs.Completed = $true; $cbs.Readable = $true; if ($cbs.CannotRepair -eq 0) { $cbs.CannotRepair = 1 } }
        elseif ($o -match 'successfully repaired') { $cbs.Completed = $true; $cbs.Readable = $true; if ($cbs.Repaired -eq 0) { $cbs.Repaired = 1 } }
    }
    $result = 'Info'; $summary = ''
    if ($run.Output -match 'system repair pending|repair pending') {
        $result = 'Partial'
        $summary = 'A system repair is pending: RESTART Windows, then run SFC again.'
    } elseif (-not $cbs.Readable) {
        $summary = ('Result could not be determined (CBS.log unreadable). See {0}.' -f $run.LogFile)
    } elseif ($cbs.CannotRepair -gt 0) {
        $result = 'Failed'
        $summary = ('{0} file(s) could NOT be repaired, {1} repaired.' -f $cbs.CannotRepair, $cbs.Repaired)
    } elseif ($cbs.Repaired -gt 0) {
        $result = 'Success'
        $summary = ('{0} corrupted file(s) repaired.' -f $cbs.Repaired)
    } elseif ($cbs.Completed) {
        $result = 'Success'
        $summary = 'No integrity violations found.'
    } else {
        $result = 'Partial'
        $summary = 'SFC did not record a completed verification (interrupted, or a restart is pending).'
    }
    if ($Mode -eq 'VerifyOnly' -and $cbs.CannotRepair -gt 0) { $summary = ('{0} integrity violation(s) found (verify only, nothing changed).' -f $cbs.CannotRepair) }

    switch ($result) {
        'Success' { Write-WCOk ('SFC: ' + $summary) }
        'Failed'  { Write-WCErr ('SFC: ' + $summary); Write-WCInfo 'Run DISM RestoreHealth, restart, then SFC /scannow again.' }
        default   { Write-WCWarn ('SFC: ' + $summary) }
    }
    foreach ($f in ($cbs.CannotRepairFiles | Select-Object -First 10)) { Write-Host ('   cannot repair: ' + $f) -ForegroundColor Red }
    foreach ($f in ($cbs.RepairedFiles | Select-Object -First 10)) { Write-Host ('   repaired: ' + $f) -ForegroundColor Green }
    Write-WCInfo ('Full output: ' + $run.LogFile)
    Add-WinCareRepairHistory -Action ('SFC ' + $Mode) -Target 'System files' -Result $result -Detail $summary
    return [pscustomobject]@{ Mode = $Mode; Result = $result; Summary = $summary; Repaired = $cbs.Repaired; CannotRepair = $cbs.CannotRepair; DurationSec = $run.DurationSec; LogFile = $run.LogFile }
}

# ---------------------------------------------------------------------------
# Disk
# ---------------------------------------------------------------------------

function Invoke-WinCareChkdskScan {
    # Online scan only (no reboot, no repair). Repair-Volume returns a language-independent result.
    param([string]$DriveLetter = $env:SystemDrive.Substring(0, 1))
    if (-not (Assert-WinCareAdmin 'CHKDSK /scan')) { return $null }
    Write-WCInfo ('Online scan of {0}: (read-only, typically 1-10 minutes)...' -f $DriveLetter)
    $start = Get-Date
    try {
        $r = Repair-Volume -DriveLetter $DriveLetter -Scan -ErrorAction Stop
        $state = [string]$r
    } catch {
        $state = 'Error: ' + $_.Exception.Message
    }
    $dur = [Math]::Round(((Get-Date) - $start).TotalMinutes, 1)
    $result = 'Info'
    if ($state -eq 'NoErrorsFound') { $result = 'Success'; Write-WCOk ('{0}: no file system errors found ({1} min).' -f $DriveLetter, $dur) }
    elseif ($state -like 'Error*') { $result = 'Failed'; Write-WCErr $state }
    else {
        $result = 'Partial'
        Write-WCWarn ('{0}: scan result {1}.' -f $DriveLetter, $state)
        Write-WCInfo ('To fix, run from an elevated prompt:  chkdsk {0}: /spotfix   (the system drive is fixed during the next restart)' -f $DriveLetter)
    }
    Add-WinCareRepairHistory -Action 'CHKDSK /scan' -Target ($DriveLetter + ':') -Result $result -Detail $state
    return [pscustomobject]@{ Drive = $DriveLetter; Result = $state; DurationMin = $dur }
}

# ---------------------------------------------------------------------------
# Windows Update
# ---------------------------------------------------------------------------

function Get-WinCareWindowsUpdateDiagnosis {
    param([int]$Days = 30)
    $svcNames = @('wuauserv', 'BITS', 'UsoSvc', 'CryptSvc', 'TrustedInstaller', 'WaaSMedicSvc')
    $svc = @(Get-CimInstance -ClassName Win32_Service | Where-Object { $svcNames -contains $_.Name } |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; State = $_.State; StartMode = $_.StartMode } })
    $hot = @(Get-HotFix -ErrorAction SilentlyContinue | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending)
    $last = $null
    if ($hot.Count -gt 0) { $last = $hot[0] }

    $ev = Get-WinCareEvents -Filter @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 20; StartTime = (Get-Date).AddDays(-$Days) }
    $failures = foreach ($e in $ev.Events) {
        $d = ConvertFrom-WinCareEventData -EventRecord $e
        [pscustomobject]@{ Time = $e.TimeCreated; Update = $d['updateTitle']; ErrorCode = $d['errorCode'] }
    }
    $failures = @($failures)

    $sd = Join-Path $env:windir 'SoftwareDistribution\Download'
    $sdBytes = 0
    if (Test-Path -LiteralPath $sd) {
        $s = (Get-ChildItem -LiteralPath $sd -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($s) { $sdBytes = [double]$s }
    }
    $reboot = Get-WinCarePendingReboot

    $f = @()
    foreach ($s in ($svc | Where-Object { $_.StartMode -eq 'Disabled' })) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Windows Update' -Message ('Service {0} is Disabled. Updates, Store and DISM repair downloads depend on it.' -f $s.Name) `
            -Recommendation 'Typically done by "update blocker" or debloat tools. Re-enable it before repairing.'
    }
    if ($last -and ((Get-Date) - $last.InstalledOn).TotalDays -gt 60) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Windows Update' -Message ('Last installed update ({0}) is from {1:yyyy-MM-dd}, more than 60 days ago.' -f $last.HotFixID, $last.InstalledOn)
    }
    foreach ($g in ($failures | Group-Object Update | Where-Object { $_.Count -ge 2 })) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Windows Update' -Message ('"{0}" failed to install {1} times (last error {2}).' -f $g.Name, $g.Count, $g.Group[0].ErrorCode) `
            -Recommendation 'Repeated failures of the same update: run System Repair sequence, then Reset Windows Update components.'
    }
    if ($reboot.IsPending) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Windows Update' -Message ('Restart pending: ' + ($reboot.Reasons -join '; ')) -Recommendation 'Restart before repairing.'
    }
    return [pscustomobject]@{
        Services        = $svc
        LastUpdate      = $(if ($last) { [pscustomobject]@{ Id = $last.HotFixID; InstalledOn = $last.InstalledOn; Description = $last.Description } } else { $null })
        Failures        = $failures
        DownloadBytes   = $sdBytes
        PendingReboot   = $reboot
        Findings        = $f
    }
}

function Reset-WinCareWindowsUpdate {
    # Stops update services, RENAMES (not deletes) SoftwareDistribution and catroot2, restarts services.
    param([switch]$Preview)
    if (-not $Preview -and -not (Assert-WinCareAdmin 'Resetting Windows Update components')) { return }
    $stamp = '{0:yyyyMMdd-HHmmss}' -f (Get-Date)
    $folders = @((Join-Path $env:windir 'SoftwareDistribution'), (Join-Path $env:windir 'System32\catroot2'))
    $services = @('wuauserv', 'UsoSvc', 'BITS', 'CryptSvc', 'msiserver')
    Write-WCSection 'Reset Windows Update components'
    Write-Host (' 1. Stop services temporarily: ' + ($services -join ', '))
    foreach ($fd in $folders) { Write-Host (' 2. Rename {0} -> {1}.wincare-{2}.bak' -f $fd, (Split-Path $fd -Leaf), $stamp) }
    Write-Host ' 3. Start the services that were running again'
    Write-WCInfo 'Effect: the update download cache is rebuilt. The visible update history list may be emptied; installed updates are NOT removed.'
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }
    if (-not (Confirm-WinCareAction 'Reset Windows Update components now?')) { return }

    $wasRunning = @{}
    foreach ($s in $services) {
        $svc = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($svc) {
            $wasRunning[$s] = ($svc.Status -eq 'Running')
            try { Stop-Service -Name $s -Force -ErrorAction Stop } catch { Write-WCWarn ('Could not stop {0}: {1}' -f $s, $_.Exception.Message) }
        }
    }
    Start-Sleep -Seconds 2
    $ok = $true
    foreach ($fd in $folders) {
        if (-not (Test-Path -LiteralPath $fd)) { continue }
        $newName = '{0}.wincare-{1}.bak' -f (Split-Path $fd -Leaf), $stamp
        try {
            Rename-Item -LiteralPath $fd -NewName $newName -ErrorAction Stop
            Write-WCOk ('Renamed {0} -> {1}' -f $fd, $newName)
        } catch {
            $ok = $false
            Write-WCErr ('Could not rename {0}: {1}' -f $fd, $_.Exception.Message)
        }
    }
    foreach ($s in @('CryptSvc', 'BITS', 'wuauserv', 'UsoSvc', 'msiserver')) {
        if ($wasRunning.ContainsKey($s) -and $wasRunning[$s]) {
            try { Start-Service -Name $s -ErrorAction Stop } catch { Write-WCWarn ('Could not start {0}: {1}' -f $s, $_.Exception.Message) }
        }
    }
    $res = 'Success'
    if (-not $ok) { $res = 'Partial' }
    Add-WinCareRepairHistory -Action 'Reset Windows Update' -Target 'SoftwareDistribution, catroot2' -Result $res -Detail ('Backup suffix .wincare-{0}.bak' -f $stamp)
    Write-WCInfo 'Restart Windows, then open Settings > Windows Update > Check for updates. The .bak folders can be deleted after updates work again.'
}

# ---------------------------------------------------------------------------
# Component store and AppX infrastructure
# ---------------------------------------------------------------------------

function Invoke-WinCareComponentStoreAnalysis {
    if (-not (Assert-WinCareAdmin 'Component store analysis')) { return $null }
    Write-WCInfo 'Analyzing the component store (WinSxS), 1-5 minutes...'
    $r = Invoke-WinCareNativeTool -FilePath (Join-Path $env:windir 'System32\dism.exe') -ArgumentList @('/Online', '/Cleanup-Image', '/AnalyzeComponentStore') -Name 'dism-analyze'
    $lines = @($r.Output -split "`r?`n" | Where-Object { $_ -match ':' -and $_ -notmatch '^\s*\[' -and $_ -notmatch 'Deployment Image|Version:|Image Version' })
    $lines | Select-Object -Last 12 | ForEach-Object { Write-Host (' ' + $_.Trim()) }
    $recommended = $null
    if ($r.Output -match 'Cleanup Recommended\s*:\s*(Yes|No)') { $recommended = ($Matches[1] -eq 'Yes') }
    Add-WinCareRepairHistory -Action 'Analyze component store' -Target 'WinSxS' -Result 'Info' -Detail ('Cleanup recommended: {0}' -f $recommended)
    return [pscustomobject]@{ CleanupRecommended = $recommended; ExitCode = $r.ExitCode; LogFile = $r.LogFile }
}

function Invoke-WinCareComponentCleanup {
    if (-not (Assert-WinCareAdmin 'Component store cleanup')) { return }
    Write-WCInfo 'StartComponentCleanup removes superseded component versions. /ResetBase is NOT used, so installed updates stay uninstallable.'
    if (-not (Confirm-WinCareAction 'Run DISM /StartComponentCleanup (5-30 minutes)?')) { return }
    $r = Invoke-WinCareNativeTool -FilePath (Join-Path $env:windir 'System32\dism.exe') -ArgumentList @('/Online', '/Cleanup-Image', '/StartComponentCleanup') -Name 'dism-cleanup'
    $res = 'Success'
    if ($r.ExitCode -ne 0) { $res = 'Failed' }
    Add-WinCareRepairHistory -Action 'Component cleanup' -Target 'WinSxS' -Result $res -Detail ('Exit {0}, {1}s' -f $r.ExitCode, $r.DurationSec)
    if ($res -eq 'Success') { Write-WCOk 'Component cleanup completed.' } else { Write-WCErr ('dism.exe exit code {0}. See {1}' -f $r.ExitCode, $r.LogFile) }
}

function Get-WinCareAppxInfrastructure {
    $names = @('AppXSvc', 'ClipSVC', 'StateRepository', 'InstallService', 'camsvc')
    $svc = @(Get-CimInstance -ClassName Win32_Service | Where-Object { $names -contains $_.Name } |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; State = $_.State; StartMode = $_.StartMode } })
    $repo = Join-Path $env:ProgramData 'Microsoft\Windows\AppRepository\StateRepository-Machine.srd'
    $deploy = @(Get-WinCareAppxDeploymentErrors -Days 7)
    $sum = @(Get-WinCareAppxDeploymentSummary -Errors $deploy)
    $f = @()
    foreach ($s in ($svc | Where-Object { $_.StartMode -eq 'Disabled' })) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'AppX infrastructure' -Message ('{0} is Disabled: modern apps (Settings, Store, Photos...) cannot install or update correctly.' -f $s.Name)
    }
    if (-not (Test-Path -LiteralPath $repo)) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'AppX infrastructure' -Message 'The AppX state repository database is missing.'
    }
    $bad = @($sum | Where-Object { -not $_.Benign })
    $badCount = ($bad | Measure-Object -Property Count -Sum).Sum
    if (-not $badCount) { $badCount = 0 }
    if ($badCount -ge 10) {
        $top = ($bad | Select-Object -First 3 | ForEach-Object { '{0} {1} x{2}' -f $_.Package, $_.HResult, $_.Count }) -join '; '
        $f += New-WinCareFinding -Severity 'Warning' -Area 'AppX infrastructure' -Message ('{0} of {1} AppX deployment errors in 7 days need attention. Top: {2}' -f $badCount, $deploy.Count, $top) `
            -Recommendation 'See [9] > [12] for the list per app; repair those apps with [8] > [8] (re-register).'
    } elseif ($deploy.Count -ge 10) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'AppX infrastructure' -Message ('{0} AppX deployment errors in 7 days, mostly harmless update retries (app was open, already installed).' -f $deploy.Count)
    }
    return [pscustomobject]@{ Services = $svc; StateRepositoryPresent = (Test-Path -LiteralPath $repo); DeployErrors7d = $deploy.Count; DeploySummary = $sum; Findings = $f }
}

# ---------------------------------------------------------------------------
# Quick check and recommended sequence
# ---------------------------------------------------------------------------

function Get-WinCareQuickHealth {
    # Read-only. DISM CheckHealth (seconds) runs only when elevated.
    $f = @()
    $dism = $null
    if (Test-WinCareAdmin) {
        $dism = Invoke-WinCareDism -Mode CheckHealth
        if ($dism -and $dism.State -eq 'Repairable') {
            $f += New-WinCareFinding -Severity 'Critical' -Area 'Component store' -Message 'DISM CheckHealth reports repairable corruption.' -Recommendation 'Run the recommended repair sequence.'
        } elseif ($dism -and $dism.State -eq 'NonRepairable') {
            $f += New-WinCareFinding -Severity 'Critical' -Area 'Component store' -Message 'DISM reports non-repairable corruption.' -Recommendation 'An in-place upgrade (repair install) of Windows is required.'
        }
    } else {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Component store' -Message 'DISM CheckHealth skipped (needs Administrator).'
    }
    $disk = Get-WinCareDiskStatus
    foreach ($d in ($disk.PhysicalDisks | Where-Object { $_.HealthStatus -ne 'Healthy' })) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Disk' -Message ('Disk "{0}" health is {1}. Back up first; software repair cannot fix failing hardware.' -f $d.FriendlyName, $d.HealthStatus)
    }
    $wu = Get-WinCareWindowsUpdateDiagnosis
    $ax = Get-WinCareAppxInfrastructure
    $f += @($wu.Findings) + @($ax.Findings)
    return [pscustomobject]@{ Dism = $dism; WindowsUpdate = $wu; AppxInfrastructure = $ax; Findings = $f }
}

function Invoke-WinCareRecommendedRepair {
    # Restore point -> DISM RestoreHealth -> SFC /scannow. The standard Microsoft order.
    param([switch]$Preview)
    Write-WCTitle 'RECOMMENDED SYSTEM REPAIR SEQUENCE'
    Write-Host ' 1. Create a System Restore point'
    Write-Host ' 2. DISM /RestoreHealth  - repairs the component store that SFC copies from (10-30 min, uses internet)'
    Write-Host ' 3. SFC /scannow         - repairs protected system files, incl. the Settings app files (5-20 min)'
    Write-Host ' 4. Summary and restart recommendation'
    Write-WCInfo 'Total time is usually 20-50 minutes. Keep the PC plugged in and do not close this window.'
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }
    if (-not (Assert-WinCareAdmin 'The repair sequence')) { return }

    $reboot = Get-WinCarePendingReboot
    if ($reboot.IsPending) {
        Write-WCWarn ('A restart is pending (' + ($reboot.Reasons -join '; ') + '). Repairs are more reliable after restarting.')
    }
    if (-not (Confirm-WinCareAction 'Start the repair sequence now?')) { return }

    $rp = New-WinCareRestorePoint -Description 'WinCare: before DISM/SFC repair'
    if ($rp -eq 'Failed' -and -not (Confirm-WinCareAction 'No restore point. Continue anyway? (DISM/SFC only replace system files with genuine copies)')) { return }

    Write-WCSection 'Step 2/3: DISM RestoreHealth'
    $dism = Invoke-WinCareDism -Mode RestoreHealth
    Write-WCSection 'Step 3/3: SFC /scannow'
    $sfc = Invoke-WinCareSfc -Mode ScanNow

    $rpText = switch ($rp) {
        'Created'  { 'Created' }
        'Recent'   { 'Skipped by Windows (one from the last 24 hours exists)' }
        'NotAdmin' { 'Not created (needs Administrator)' }
        default    { 'Not created (System Protection off or failed)' }
    }
    $dismText = 'not run'
    if ($dism) {
        $dismText = '{0} ({1} min)' -f $dism.State, $dism.DurationMin
        if ($dism.Error) { $dismText += ' - ' + $dism.Error }
    }
    $sfcText = 'not run'
    if ($sfc) { $sfcText = '{0}: {1}' -f $sfc.Result, $sfc.Summary }

    Write-WCTitle 'REPAIR SUMMARY'
    Write-WCKeyValue 'Restore point' $rpText
    $dc = [ConsoleColor]::Green
    if (-not $dism -or $dism.State -notin 'Healthy', 'Completed') { $dc = [ConsoleColor]::Yellow }
    Write-WCKeyValue 'DISM' $dismText $dc
    $scol = [ConsoleColor]::Green
    if (-not $sfc -or $sfc.Result -ne 'Success') { $scol = [ConsoleColor]::Yellow }
    Write-WCKeyValue 'SFC' $sfcText $scol
    if ($sfc -and $sfc.LogFile) { Write-WCKeyValue 'SFC output' $sfc.LogFile }
    $overall = 'Success'
    if (-not $dism -or -not $sfc) { $overall = 'Failed' }
    elseif ($dism.State -in 'Error', 'NonRepairable' -or $sfc.Result -eq 'Failed') { $overall = 'Failed' }
    elseif ($sfc.Result -ne 'Success' -or $dism.State -eq 'Repairable') { $overall = 'Partial' }
    Write-WCKeyValue 'Overall' $overall
    Add-WinCareRepairHistory -Action 'Recommended repair sequence' -Target 'Windows' -Result $overall -Detail ('Restore point {0}; DISM {1}; SFC {2}' -f $rp, $dismText, $sfcText)
    if ($dism -and $dism.State -eq 'Error') {
        Write-WCWarn 'DISM could not repair the component store, so SFC may not be able to fix every file.'
        Write-WCInfo 'Check that the PC has internet and that the Windows Update service is not disabled (menu 9 > [9]), then run this sequence again.'
    }
    if ($sfc -and $sfc.Repaired -gt 0) { Write-WCWarn 'Files were repaired: RESTART Windows to load them.' }
    if ($sfc -and $sfc.CannotRepair -gt 0) { Write-WCInfo 'Restart, then run SFC /scannow once more. If files still cannot be repaired, an in-place upgrade is the reliable fix.' }
    if ($overall -eq 'Success') { Write-WCInfo 'Then test the problem again (e.g. open Settings). If Settings still fails: Windows Apps > Repair Windows Settings.' }
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-WinCareRepairMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'WINDOWS SYSTEM REPAIR'
        if (-not (Test-WinCareAdmin)) { Write-WCWarn 'Not elevated: most repairs need Administrator (main menu [A]).' }
        Write-Host ' [1] Quick health check (read-only)'
        Write-Host ' [2] Recommended repair sequence (restore point + DISM RestoreHealth + SFC)'
        Write-Host ' [3] DISM CheckHealth (seconds, read-only)'
        Write-Host ' [4] DISM ScanHealth (5-15 min, read-only)'
        Write-Host ' [5] DISM RestoreHealth (10-30 min, repairs)'
        Write-Host ' [6] SFC /verifyonly (read-only)'
        Write-Host ' [7] SFC /scannow (repairs)'
        Write-Host ' [8] CHKDSK online scan of system drive (read-only)'
        Write-Host ' [9] Windows Update diagnostics'
        Write-Host ' [10] Reset Windows Update components'
        Write-Host ' [11] Component store analysis / cleanup'
        Write-Host ' [12] AppX infrastructure inspection'
        Write-Host ' [13] Create restore point'
        Write-Host ' [14] Repair history'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                $q = Get-WinCareQuickHealth
                Write-WCSection 'Findings'
                Write-WCFindings -Findings $q.Findings
                Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'quick-health' -Data $q))
                Wait-WinCareKey
            }
            '2' { Invoke-WinCareRecommendedRepair; Wait-WinCareKey }
            '3' { [void](Invoke-WinCareDism -Mode CheckHealth); Wait-WinCareKey }
            '4' { if (Confirm-WinCareAction 'Run DISM ScanHealth (5-15 minutes, read-only)?') { [void](Invoke-WinCareDism -Mode ScanHealth) }; Wait-WinCareKey }
            '5' { if (Confirm-WinCareAction 'Run DISM RestoreHealth (10-30 minutes)?') { [void](Invoke-WinCareDism -Mode RestoreHealth) }; Wait-WinCareKey }
            '6' { if (Confirm-WinCareAction 'Run SFC /verifyonly (5-20 minutes)?') { [void](Invoke-WinCareSfc -Mode VerifyOnly) }; Wait-WinCareKey }
            '7' { if (Confirm-WinCareAction 'Run SFC /scannow (5-20 minutes)?') { [void](Invoke-WinCareSfc -Mode ScanNow) }; Wait-WinCareKey }
            '8' { [void](Invoke-WinCareChkdskScan); Wait-WinCareKey }
            '9' {
                $w = Get-WinCareWindowsUpdateDiagnosis
                $w.Services | Format-Table Name, State, StartMode -AutoSize | Out-String | Out-Host
                if ($w.LastUpdate) { Write-WCKeyValue 'Last update' ('{0} on {1:yyyy-MM-dd}' -f $w.LastUpdate.Id, $w.LastUpdate.InstalledOn) }
                Write-WCKeyValue 'Download cache' (Format-WCBytes $w.DownloadBytes)
                Write-WCKeyValue 'Install failures (30d)' $w.Failures.Count
                if ($w.Failures.Count -gt 0) { $w.Failures | Select-Object -First 10 | Format-Table Time, ErrorCode, Update -AutoSize | Out-String -Width 220 | Out-Host }
                Write-WCFindings -Findings $w.Findings
                Wait-WinCareKey
            }
            '10' { Reset-WinCareWindowsUpdate; Wait-WinCareKey }
            '11' {
                $a = Invoke-WinCareComponentStoreAnalysis
                if ($a -and $a.CleanupRecommended) { Invoke-WinCareComponentCleanup }
                elseif ($a) { Write-WCInfo 'Cleanup not recommended by Windows (or result not detected in this language). You can still run it from here:'; Invoke-WinCareComponentCleanup }
                Wait-WinCareKey
            }
            '12' {
                $x = Get-WinCareAppxInfrastructure
                $x.Services | Format-Table Name, State, StartMode -AutoSize | Out-String | Out-Host
                Write-WCKeyValue 'State repository' $x.StateRepositoryPresent
                Write-WCSection 'Deployment errors (7 days)'
                Show-WinCareAppxDeploymentSummary -Summary $x.DeploySummary
                Write-WCFindings -Findings $x.Findings
                Wait-WinCareKey
            }
            '13' { [void](New-WinCareRestorePoint -Description 'WinCare: manual restore point'); Wait-WinCareKey }
            '14' {
                $h = Get-WinCareRepairHistory
                if ($h.Count -eq 0) { Write-WCInfo 'No repairs recorded yet.' }
                else { $h | Select-Object -Last 30 | Format-Table Time, Action, Target, Result, Detail -AutoSize -Wrap | Out-String -Width 220 | Out-Host }
                Wait-WinCareKey
            }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
