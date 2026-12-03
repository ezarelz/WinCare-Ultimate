# WinCare Ultimate - Optimizer.psm1
# Phase 4: evidence-based optimization profiles, reversible service changes, startup manager,
# scheduled task manager, temporary file cleanup, and backup/restore of every change.
#
# Rules enforced here:
#  - Protected services (service-protection.json) are never stopped or disabled.
#  - A service is only disabled when its evidence check passes and no active dependent needs it.
#  - Every change is written to backups/<BackupId>.json BEFORE it is applied.
#  - Preview (-Preview / -WhatIf) never changes anything.
#  - Nothing changes without a typed YES.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'System.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Services.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'TaskHost.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Repair.psm1') -DisableNameChecking

$script:EvidenceCache = $null
$script:StartRank = @{ 'Disabled' = 0; 'Manual' = 1; 'Auto' = 2; 'AutoDelayed' = 2; 'Boot' = 3; 'System' = 3 }

# ---------------------------------------------------------------------------
# Backups (backups/<BackupId>.json)
# ---------------------------------------------------------------------------

function Get-WinCareBackupDir { return (Join-Path (Get-WinCareRoot) 'backups') }

function New-WinCareBackup {
    # Creates the backup record. Items are added with Add-WinCareBackupItem before each change.
    param([Parameter(Mandatory = $true)][string]$Action)
    $id = 'WC-{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), ([guid]::NewGuid().ToString().Substring(0, 4))
    $b = [pscustomobject]@{
        BackupId   = $id
        Created    = (Get-Date).ToString('s')
        Action     = $Action
        Computer   = $env:COMPUTERNAME
        User       = $env:USERNAME
        Admin      = (Test-WinCareAdmin)
        Version    = (Get-WinCareVersion)
        RestoredAt = $null
        Items      = @()
    }
    Save-WinCareBackup -Backup $b
    Write-WinCareLog -Level 'CHANGE' -Message ('Backup {0} created for: {1}' -f $id, $Action)
    return $b
}

function Save-WinCareBackup {
    param([Parameter(Mandatory = $true)]$Backup)
    $path = Join-Path (Get-WinCareBackupDir) ($Backup.BackupId + '.json')
    $Backup | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
}

function Add-WinCareBackupItem {
    # Writes the original state to disk before the caller applies the change.
    param([Parameter(Mandatory = $true)]$Backup, [Parameter(Mandatory = $true)]$Item)
    $Item | Add-Member -NotePropertyName 'Applied' -NotePropertyValue $false -Force
    $Item | Add-Member -NotePropertyName 'Error' -NotePropertyValue $null -Force
    $Backup.Items = @($Backup.Items) + @($Item)
    Save-WinCareBackup -Backup $Backup
    return $Item
}

function Get-WinCareBackups {
    $dir = Get-WinCareBackupDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $rows = foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter 'WC-*.json' -File -ErrorAction SilentlyContinue)) {
        try {
            $b = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $items = @($b.Items)
            [pscustomobject]@{
                BackupId   = $b.BackupId
                Created    = $b.Created
                Action     = $b.Action
                Applied    = @($items | Where-Object { $_.Applied }).Count
                Services   = @($items | Where-Object { $_.Kind -eq 'Service' -and $_.Applied }).Count
                Startup    = @($items | Where-Object { $_.Kind -eq 'Startup' -and $_.Applied }).Count
                Tasks      = @($items | Where-Object { $_.Kind -eq 'ScheduledTask' -and $_.Applied }).Count
                RestoredAt = $b.RestoredAt
                Path       = $f.FullName
            }
        } catch {
            Write-WinCareLog -Level 'WARN' -Message ('Unreadable backup file {0}: {1}' -f $f.Name, $_.Exception.Message)
        }
    }
    return @($rows | Sort-Object Created -Descending)
}

function Get-WinCareBackup {
    param([Parameter(Mandatory = $true)][string]$BackupId)
    $path = Join-Path (Get-WinCareBackupDir) ($BackupId + '.json')
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

# ---------------------------------------------------------------------------
# Service configuration primitives
# ---------------------------------------------------------------------------

function Get-WinCareServiceConfig {
    # Current start mode (Auto / AutoDelayed / Manual / Disabled / Boot / System) and state.
    param([Parameter(Mandatory = $true)][string]$Name)
    $s = Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f ($Name -replace "'", "''")) -ErrorAction SilentlyContinue
    if (-not $s) { return $null }
    $mode = [string]$s.StartMode
    if ($mode -eq 'Auto' -and $s.DelayedAutoStart) { $mode = 'AutoDelayed' }
    $deps = @()
    try { $deps = @((Get-Service -Name $Name -ErrorAction Stop).DependentServices | ForEach-Object { $_.Name }) } catch { }
    return [pscustomobject]@{
        Name        = [string]$s.Name
        DisplayName = [string]$s.DisplayName
        Description = [string]$s.Description
        StartMode   = $mode
        State       = [string]$s.State
        ProcessId   = [int]$s.ProcessId
        PathName    = [string]$s.PathName
        Dependents  = $deps
    }
}

function Set-WinCareServiceStartMode {
    # sc.exe is used because Set-Service in PS 5.1 cannot set Automatic (Delayed Start).
    # Exit code 0 = success; output text is localized and is only logged.
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Auto', 'AutoDelayed', 'Manual', 'Disabled')][string]$Mode
    )
    $arg = @{ 'Auto' = 'auto'; 'AutoDelayed' = 'delayed-auto'; 'Manual' = 'demand'; 'Disabled' = 'disabled' }[$Mode]
    $sc = Join-Path $env:windir 'System32\sc.exe'
    $out = & $sc config $Name start= $arg 2>&1
    $code = $LASTEXITCODE
    Write-WinCareLog -Level 'CHANGE' -Message ('sc config {0} start= {1} -> exit {2} {3}' -f $Name, $arg, $code, (($out | Out-String).Trim()))
    if ($code -ne 0) { throw ('sc.exe config failed for {0} (exit code {1}): {2}' -f $Name, $code, (($out | Out-String).Trim())) }
}

function Stop-WinCareServiceSafe {
    # Stops one service. Never uses -Force (which would also stop dependents).
    param([Parameter(Mandatory = $true)][string]$Name)
    $prot = Test-WinCareServiceProtected -Name $Name -DisplayName ''
    if ($prot.Protected) { throw ('{0} is protected ({1}).' -f $Name, $prot.Reason) }
    $svc = Get-Service -Name $Name -ErrorAction Stop
    if ($svc.Status -eq 'Stopped') { return 'AlreadyStopped' }
    $running = @($svc.DependentServices | Where-Object { $_.Status -ne 'Stopped' })
    if ($running.Count -gt 0) { throw ('{0} has running dependent services: {1}' -f $Name, (($running | ForEach-Object { $_.Name }) -join ', ')) }
    Stop-Service -Name $Name -ErrorAction Stop -WarningAction SilentlyContinue
    Write-WinCareLog -Level 'CHANGE' -Message ('Service stopped: ' + $Name)
    return 'Stopped'
}

# ---------------------------------------------------------------------------
# Evidence checks (language-independent: PnP classes, hardware IDs, CIM, AppX)
# ---------------------------------------------------------------------------

function Get-WinCarePnpClassCount {
    param([Parameter(Mandatory = $true)][string[]]$Classes)
    $all = $script:EvidenceCache.Pnp
    return @($all | Where-Object { $Classes -contains [string]$_.PNPClass }).Count
}

function Get-WinCareEvidence {
    # Returns @{ Pass; Detail } for an evidenceCheck name. Results are cached for the session run.
    param([Parameter(Mandatory = $true)][string]$Check)
    if (-not $script:EvidenceCache) {
        $pnp = @()
        try { $pnp = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop | Select-Object Name, PNPClass, HardwareID, Status) } catch { }
        $script:EvidenceCache = @{ Pnp = $pnp; Results = @{} }
    }
    if ($script:EvidenceCache.Results.ContainsKey($Check)) { return $script:EvidenceCache.Results[$Check] }

    $pass = $false; $detail = ''
    switch ($Check) {
        'none' { $pass = $true; $detail = 'Optional feature with no hardware dependency.' }
        'ssdOnly' {
            $pd = @()
            try { $pd = @(Get-PhysicalDisk -ErrorAction Stop) } catch { }
            if ($pd.Count -eq 0) { $detail = 'Disk media type could not be read.' }
            else {
                $types = ($pd | ForEach-Object { [string]$_.MediaType }) -join ', '
                $pass = (@($pd | Where-Object { [string]$_.MediaType -ne 'SSD' }).Count -eq 0)
                if ($pass) { $detail = 'All disks are SSD (' + $types + ').' } else { $detail = 'Not SSD-only (' + $types + '): SysMain helps on HDD.' }
            }
        }
        'noPrinters' {
            try {
                $pr = @(Get-CimInstance -ClassName Win32_Printer -ErrorAction Stop)
                $virtualPorts = '^(PORTPROMPT:|nul:|SHRFAX:|XPSPort:|FILE:|Microsoft\.Office\.OneNote)'
                $real = @($pr | Where-Object { [string]$_.PortName -notmatch $virtualPorts })
                $pass = ($real.Count -eq 0)
                if ($pass) { $detail = 'No physical or network printer installed. Note: "Microsoft Print to PDF" also stops working while the spooler is disabled.' }
                else { $detail = 'Printer(s) installed: ' + (($real | ForEach-Object { $_.Name }) -join ', ') }
            } catch { $detail = 'Printers could not be listed (spooler not running?) - not changed.' }
        }
        'noFaxPrinter' {
            $m = @()
            try { $m = @(Get-CimInstance -ClassName Win32_POTSModem -ErrorAction Stop) } catch { }
            $pass = ($m.Count -eq 0)
            if ($pass) { $detail = 'No fax modem present.' } else { $detail = 'Modem present: ' + (($m | ForEach-Object { $_.Name }) -join ', ') }
        }
        'noBluetoothAdapter' {
            $n = Get-WinCarePnpClassCount -Classes @('Bluetooth')
            $pass = ($n -eq 0)
            if ($pass) { $detail = 'No Bluetooth device present.' } else { $detail = ('{0} Bluetooth device(s) present.' -f $n) }
        }
        'noBiometricDevice' {
            $n = Get-WinCarePnpClassCount -Classes @('Biometric')
            $pass = ($n -eq 0)
            if ($pass) { $detail = 'No fingerprint/face sensor present (Windows Hello biometrics unused).' } else { $detail = ('{0} biometric device(s) present.' -f $n) }
        }
        'noTouchOrPen' {
            # HID usage page 0x0D = digitizer (touch screen, pen).
            $dig = @($script:EvidenceCache.Pnp | Where-Object { ($_.HardwareID -join ' ') -match 'HID_DEVICE_UP:000D' })
            $pass = ($dig.Count -eq 0)
            if ($pass) { $detail = 'No touch screen or pen digitizer present.' } else { $detail = ('{0} digitizer device(s) present (touch/pen).' -f $dig.Count) }
        }
        'noSensors' {
            $n = Get-WinCarePnpClassCount -Classes @('Sensor', 'Sensors')
            $pass = ($n -eq 0)
            if ($pass) { $detail = 'No sensors (rotation, light, motion) present.' } else { $detail = ('{0} sensor device(s) present.' -f $n) }
        }
        'noXboxApps' {
            $apps = @()
            try { $apps = @(Get-AppxPackage -Name 'Microsoft.GamingApp', 'Microsoft.XboxApp' -ErrorAction Stop) } catch { }
            $pads = @($script:EvidenceCache.Pnp | Where-Object { [string]$_.PNPClass -eq 'XnaComposite' -or [string]$_.Name -match 'Xbox' })
            $pass = ($apps.Count -eq 0 -and $pads.Count -eq 0)
            if ($pass) { $detail = 'Xbox app not installed and no Xbox controller/accessory present.' }
            else { $detail = ('Xbox app installed: {0}; Xbox devices: {1}.' -f $apps.Count, $pads.Count) }
        }
        'notDomainManaged' {
            $cs = $null
            try { $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } catch { }
            $pass = ($cs -and -not $cs.PartOfDomain)
            if ($pass) { $detail = 'PC is not joined to a domain.' } else { $detail = 'PC is domain-joined (IT may use remote management).' }
        }
        'userOptIn' { $pass = $false; $detail = 'Changed only if you confirm this item separately.' }
        default { $detail = 'Unknown evidence check: ' + $Check }
    }
    $r = [pscustomobject]@{ Pass = $pass; Detail = $detail }
    $script:EvidenceCache.Results[$Check] = $r
    return $r
}

function Reset-WinCareEvidenceCache { $script:EvidenceCache = $null }

# ---------------------------------------------------------------------------
# Service candidate evaluation
# ---------------------------------------------------------------------------

function Get-WinCareServiceCandidates {
    # Evaluates the profile's candidates. Decision = Change / Skip / OptIn, with the reason.
    param([Parameter(Mandatory = $true)][ValidateSet('Safe', 'Balanced', 'Aggressive')][string]$ProfileName)
    $cfg = (Get-WinCareConfig -Name 'optimization-profiles').profiles.$ProfileName
    if (-not $cfg.changeServices) { return @() }
    $target = [string]$cfg.targetStartType
    $names = @($cfg.candidates | ForEach-Object { $_.name })

    $rows = foreach ($c in $cfg.candidates) {
        $sc = Get-WinCareServiceConfig -Name $c.name
        $row = [ordered]@{
            Name = $c.name; DisplayName = ''; Purpose = $c.reason; Current = ''; State = ''
            Target = $target; Evidence = ''; Decision = 'Skip'; Reason = ''
        }
        if (-not $sc) { $row.Reason = 'Not installed on this PC.'; [pscustomobject]$row; continue }
        $row.DisplayName = $sc.DisplayName; $row.Current = $sc.StartMode; $row.State = $sc.State

        $prot = Test-WinCareServiceProtected -Name $sc.Name -DisplayName $sc.DisplayName
        if ($prot.Protected) { $row.Reason = 'Protected: ' + $prot.Reason; [pscustomobject]$row; continue }

        $curRank = $script:StartRank[$sc.StartMode]
        if ($null -eq $curRank) { $curRank = 2 }
        if ($curRank -le $script:StartRank[$target]) { $row.Reason = 'Already ' + $sc.StartMode + '.'; [pscustomobject]$row; continue }

        $ev = Get-WinCareEvidence -Check $c.evidenceCheck
        $row.Evidence = $ev.Detail
        if ($c.evidenceCheck -eq 'userOptIn') { $row.Decision = 'OptIn'; $row.Reason = 'Needs your separate confirmation.' }
        elseif (-not $ev.Pass) { $row.Reason = 'Evidence check failed: still needed here.'; [pscustomobject]$row; continue }
        else { $row.Decision = 'Change' }

        # Disabling blocks dependents from starting: refuse unless each dependent is disabled or also being changed.
        if ($target -eq 'Disabled') {
            $blocking = @()
            foreach ($d in $sc.Dependents) {
                if ($names -contains $d) { continue }
                $dc = Get-WinCareServiceConfig -Name $d
                if ($dc -and $dc.StartMode -ne 'Disabled') { $blocking += $d }
            }
            if ($blocking.Count -gt 0) {
                $row.Decision = 'Skip'
                $row.Reason = 'Dependent service(s) would break: ' + ($blocking -join ', ')
            }
        }
        if ($row.Decision -eq 'Change' -and -not $row.Reason) {
            $row.Reason = $sc.StartMode + ' -> ' + $target
            if ($sc.State -eq 'Running') { $row.Reason += ', stop now' }
        }
        [pscustomobject]$row
    }
    return @($rows)
}

function Set-WinCareServiceOptimization {
    # Applies one service change with backup. Returns the backup item.
    param(
        [Parameter(Mandatory = $true)]$Backup,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Manual', 'Disabled')][string]$Target,
        [switch]$StopNow
    )
    $sc = Get-WinCareServiceConfig -Name $Name
    if (-not $sc) { throw ('Service not found: ' + $Name) }
    $prot = Test-WinCareServiceProtected -Name $sc.Name -DisplayName $sc.DisplayName
    if ($prot.Protected) { throw ('{0} is protected ({1}).' -f $Name, $prot.Reason) }

    $item = Add-WinCareBackupItem -Backup $Backup -Item ([pscustomobject]@{
        Kind = 'Service'; Name = $sc.Name; DisplayName = $sc.DisplayName
        OriginalStartMode = $sc.StartMode; OriginalState = $sc.State; NewStartMode = $Target; Stopped = $false })
    try {
        Set-WinCareServiceStartMode -Name $sc.Name -Mode $Target
        $item.Applied = $true
        if ($StopNow -and $sc.State -eq 'Running') {
            try { if ((Stop-WinCareServiceSafe -Name $sc.Name) -eq 'Stopped') { $item.Stopped = $true } }
            catch { $item.Error = 'Start type changed but not stopped: ' + $_.Exception.Message }
        }
    } catch {
        $item.Error = $_.Exception.Message
    }
    Save-WinCareBackup -Backup $Backup
    return $item
}

# ---------------------------------------------------------------------------
# Startup applications (Run keys and Startup folders, enabled state like Task Manager)
# ---------------------------------------------------------------------------

function Get-WinCareStartupSources {
    $approved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    return @(
        [pscustomobject]@{ Scope = 'User';    Source = 'Run';           Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = ('HKCU:\' + $approved + '\Run') },
        [pscustomobject]@{ Scope = 'Machine'; Source = 'Run';           Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Approved = ('HKLM:\' + $approved + '\Run') },
        [pscustomobject]@{ Scope = 'Machine'; Source = 'Run (32-bit)';  Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = ('HKLM:\' + $approved + '\Run32') },
        [pscustomobject]@{ Scope = 'User';    Source = 'Startup folder'; Path = [Environment]::GetFolderPath('Startup'); Approved = ('HKCU:\' + $approved + '\StartupFolder') },
        [pscustomobject]@{ Scope = 'Machine'; Source = 'Startup folder'; Path = [Environment]::GetFolderPath('CommonStartup'); Approved = ('HKLM:\' + $approved + '\StartupFolder') }
    )
}

function Get-WinCareCommandPath {
    # Extracts the executable path from a Run command line.
    param([string]$Command)
    if (-not $Command) { return $null }
    $c = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($c.StartsWith('"')) {
        $end = $c.IndexOf('"', 1)
        if ($end -gt 1) { return $c.Substring(1, $end - 1) }
    }
    $m = [regex]::Match($c, '^(.+?\.(exe|cmd|bat|com|vbs|js|ps1|lnk))(\s|$)', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return ($c -split '\s+')[0]
}

function Get-WinCareApprovedState {
    param([string]$Key, [string]$ValueName)
    $bytes = $null
    try {
        $v = Get-ItemProperty -LiteralPath $Key -Name $ValueName -ErrorAction Stop
        $bytes = [byte[]]$v.$ValueName
    } catch { }
    $enabled = $true
    if ($bytes -and $bytes.Length -gt 0) { $enabled = (($bytes[0] -band 1) -eq 0) }
    return [pscustomobject]@{ Enabled = $enabled; Bytes = $bytes }
}

function Get-WinCareStartupItems {
    $opt = Get-WinCareConfig -Name 'optimization-profiles'
    $known = @($opt.startupKnownOptional)
    $keep = @($opt.startupKeepPatterns)
    $shell = $null
    try { $shell = New-Object -ComObject WScript.Shell } catch { }

    $rows = foreach ($src in Get-WinCareStartupSources) {
        $entries = @()
        if ($src.Source -eq 'Startup folder') {
            if ($src.Path -and (Test-Path -LiteralPath $src.Path)) {
                foreach ($f in @(Get-ChildItem -LiteralPath $src.Path -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
                    $cmd = $f.FullName
                    if ($f.Extension -eq '.lnk' -and $shell) {
                        try { $lnk = $shell.CreateShortcut($f.FullName); if ($lnk.TargetPath) { $cmd = ('"{0}" {1}' -f $lnk.TargetPath, $lnk.Arguments).Trim() } } catch { }
                    }
                    $entries += [pscustomobject]@{ Name = $f.Name; Command = $cmd }
                }
            }
        } elseif (Test-Path -LiteralPath $src.Path) {
            $k = Get-Item -LiteralPath $src.Path -ErrorAction SilentlyContinue
            if ($k) {
                foreach ($n in $k.GetValueNames()) {
                    if (-not $n) { continue }
                    $entries += [pscustomobject]@{ Name = $n; Command = [string]$k.GetValue($n) }
                }
            }
        }
        foreach ($e in $entries) {
            $exe = Get-WinCareCommandPath -Command $e.Command
            $exists = $false; $company = ''
            if ($exe) {
                try { $exists = Test-Path -LiteralPath $exe -PathType Leaf } catch { }
                if ($exists) { try { $company = [string](Get-Item -LiteralPath $exe).VersionInfo.CompanyName } catch { } }
            }
            $st = Get-WinCareApprovedState -Key $src.Approved -ValueName $e.Name
            $text = '{0} {1} {2}' -f $e.Name, $e.Command, $company

            $rec = 'Review'; $why = 'No automatic recommendation: disable only if you know you do not need it at sign-in.'
            $isKeep = $false
            foreach ($p in $keep) { if ($text -match $p) { $isKeep = $true; break } }
            if ($exe -and -not $exists -and $exe -notmatch '^(rundll32|explorer|cmd|powershell)') {
                $rec = 'Disable'; $why = 'Broken entry: the program file no longer exists (' + $exe + ').'
            } elseif ($isKeep) {
                $rec = 'Keep'; $why = 'Security, hardware/driver or file-sync software.'
            } else {
                foreach ($k2 in $known) { if ($text -match $k2.pattern) { $rec = 'Disable'; $why = $k2.reason; break } }
            }
            [pscustomobject]@{
                Name = $e.Name; Scope = $src.Scope; Source = $src.Source; Command = $e.Command
                FilePath = $exe; FileExists = $exists; Company = $company
                Enabled = $st.Enabled; ApprovedKey = $src.Approved
                Recommendation = $rec; Reason = $why
            }
        }
    }
    $i = 0
    return @($rows | Sort-Object Scope, Name | ForEach-Object { $i++; $_ | Add-Member -NotePropertyName 'Index' -NotePropertyValue $i -PassThru })
}

function Set-WinCareStartupItemState {
    # Writes the StartupApproved value exactly like Task Manager (byte 0: 02 enabled / 03 disabled,
    # bytes 4-11: FILETIME of the change). The Run entry itself is never deleted.
    param(
        [Parameter(Mandatory = $true)]$Backup,
        [Parameter(Mandatory = $true)]$Item,
        [Parameter(Mandatory = $true)][bool]$Enable
    )
    if ($Item.Scope -eq 'Machine' -and -not (Test-WinCareAdmin)) { throw ('"{0}" is a machine-wide entry and needs Administrator.' -f $Item.Name) }
    $orig = Get-WinCareApprovedState -Key $Item.ApprovedKey -ValueName $Item.Name
    $origB64 = $null
    if ($orig.Bytes) { $origB64 = [Convert]::ToBase64String($orig.Bytes) }
    $bi = Add-WinCareBackupItem -Backup $Backup -Item ([pscustomobject]@{
        Kind = 'Startup'; Name = $Item.Name; Scope = $Item.Scope; Source = $Item.Source; Command = $Item.Command
        ApprovedKey = $Item.ApprovedKey; OriginalApproved = $origB64; OriginalEnabled = $orig.Enabled; NewEnabled = $Enable })
    try {
        $bytes = New-Object byte[] 12
        if ($Enable) { $bytes[0] = 2 }
        else {
            $bytes[0] = 3
            $ft = [BitConverter]::GetBytes([long](Get-Date).ToFileTimeUtc())
            [Array]::Copy($ft, 0, $bytes, 4, 8)
        }
        if (-not (Test-Path -LiteralPath $Item.ApprovedKey)) { New-Item -Path $Item.ApprovedKey -Force | Out-Null }
        New-ItemProperty -LiteralPath $Item.ApprovedKey -Name $Item.Name -PropertyType Binary -Value $bytes -Force | Out-Null
        $bi.Applied = $true
        Write-WinCareLog -Level 'CHANGE' -Message ('Startup "{0}" ({1} {2}) enabled={3}' -f $Item.Name, $Item.Scope, $Item.Source, $Enable)
    } catch { $bi.Error = $_.Exception.Message }
    Save-WinCareBackup -Backup $Backup
    return $bi
}

function Show-WinCareStartupItems {
    param([object[]]$Items)
    $Items | Format-Table Index, @{ N = 'On'; E = { if ($_.Enabled) { 'Yes' } else { 'No' } } }, Name, Scope, Source, Company, Recommendation -AutoSize |
        Out-String -Width 220 | Out-Host
}

function Invoke-WinCareStartupManager {
    while ($true) {
        Clear-Host
        Write-WCTitle 'STARTUP APPLICATIONS'
        $items = Get-WinCareStartupItems
        if ($items.Count -eq 0) { Write-WCOk 'No startup entries found in Run keys or Startup folders.' }
        else { Show-WinCareStartupItems -Items $items }
        Write-WCInfo 'Store apps with their own startup task are managed in Settings > Apps > Startup.'
        if (-not (Test-WinCareAdmin)) { Write-WCWarn 'Not elevated: machine-wide entries (Scope = Machine) cannot be changed.' }
        Write-Host ' [D] Disable entries by number   [E] Enable entries by number'
        Write-Host ' [R] Show recommendations        [I] Entry detail'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch -Regex ($c) {
            '^0$' { return }
            '^[Rr]$' {
                $items | Where-Object { $_.Enabled } | Format-Table Index, Name, Recommendation, Reason -AutoSize -Wrap | Out-String -Width 220 | Out-Host
                Wait-WinCareKey
            }
            '^[Ii]$' {
                $n = Read-Host ' Entry number'
                $it = $items | Where-Object { [string]$_.Index -eq $n.Trim() } | Select-Object -First 1
                if ($it) { $it | Format-List Name, Enabled, Scope, Source, Command, FilePath, FileExists, Company, Recommendation, Reason | Out-String -Width 220 | Out-Host }
                Wait-WinCareKey
            }
            '^[DdEe]$' {
                $enable = ($c -match '^[Ee]$')
                $sel = Read-Host ' Entry numbers (e.g. 2,5,7)'
                $nums = @($sel -split '[,\s]+' | Where-Object { $_ -match '^\d+$' })
                $chosen = @($items | Where-Object { $nums -contains [string]$_.Index -and $_.Enabled -ne $enable })
                if ($chosen.Count -eq 0) { Write-WCInfo 'Nothing to change.'; Wait-WinCareKey; continue }
                $verb = 'Disable'; if ($enable) { $verb = 'Enable' }
                $chosen | Format-Table Index, Name, Scope, Recommendation -AutoSize | Out-String -Width 200 | Out-Host
                if (@($chosen | Where-Object { $_.Recommendation -eq 'Keep' -and -not $enable }).Count -gt 0) {
                    Write-WCWarn 'Some selected entries are security, driver or sync software (Keep).'
                }
                if (Confirm-WinCareAction ('{0} {1} startup entr(ies)? (reversible)' -f $verb, $chosen.Count)) {
                    $b = New-WinCareBackup -Action ('Startup: {0} {1} entries' -f $verb, $chosen.Count)
                    foreach ($it in $chosen) {
                        try { $r = Set-WinCareStartupItemState -Backup $b -Item $it -Enable $enable }
                        catch { Write-WCErr $_.Exception.Message; continue }
                        if ($r.Applied) { Write-WCOk ('{0}: {1}' -f $verb, $it.Name) } else { Write-WCErr ('{0}: {1}' -f $it.Name, $r.Error) }
                    }
                    Write-WCInfo ('Backup ID: {0} (main menu [14] to restore). Takes effect at the next sign-in.' -f $b.BackupId)
                    Add-WinCareRepairHistory -Action ('Startup ' + $verb) -Target (($chosen | ForEach-Object { $_.Name }) -join ', ') -Result 'Success' -Detail $b.BackupId
                }
                Wait-WinCareKey
            }
            default { }
        }
    }
}

# ---------------------------------------------------------------------------
# Scheduled tasks
# ---------------------------------------------------------------------------

function Get-WinCareScheduledTaskInventory {
    # Third-party tasks (outside \Microsoft\) plus the optional Microsoft tasks from the profile config.
    $cand = @((Get-WinCareConfig -Name 'optimization-profiles').scheduledTaskCandidates)
    $all = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
    $rows = foreach ($t in $all) {
        $isThird = -not ([string]$t.TaskPath).StartsWith('\Microsoft\')
        $c = $cand | Where-Object { $_.path -eq $t.TaskPath -and $_.name -eq $t.TaskName } | Select-Object -First 1
        if (-not $isThird -and -not $c) { continue }
        $info = $null
        try { $info = Get-ScheduledTaskInfo -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop } catch { }
        $exec = ''
        $a = @($t.Actions) | Select-Object -First 1
        if ($a -and $a.PSObject.Properties['Execute'] -and $a.Execute) { $exec = ('{0} {1}' -f $a.Execute, $a.Arguments).Trim() }
        elseif ($a -and $a.PSObject.Properties['ClassId']) { $exec = 'COM handler ' + $a.ClassId }
        $res = $null
        if ($info) { $res = Get-WinCareTaskResultText -Code $info.LastTaskResult }
        [pscustomobject]@{
            TaskPath   = $t.TaskPath
            TaskName   = $t.TaskName
            State      = [string]$t.State
            Category   = $(if ($c) { 'Optional Microsoft' } else { 'App task' })
            Reason     = $(if ($c) { $c.reason } else { '' })
            Author     = [string]$t.Author
            LastRun    = $(if ($info -and $info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime } else { $null })
            NextRun    = $(if ($info) { $info.NextRunTime } else { $null })
            LastResult = $res
            Action     = $exec
        }
    }
    $i = 0
    return @($rows | Sort-Object Category, TaskPath, TaskName | ForEach-Object { $i++; $_ | Add-Member -NotePropertyName 'Index' -NotePropertyValue $i -PassThru })
}

function Set-WinCareScheduledTaskState {
    param(
        [Parameter(Mandatory = $true)]$Backup,
        [Parameter(Mandatory = $true)][string]$TaskPath,
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][bool]$Enable
    )
    $t = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop
    $bi = Add-WinCareBackupItem -Backup $Backup -Item ([pscustomobject]@{
        Kind = 'ScheduledTask'; TaskPath = $TaskPath; TaskName = $TaskName
        OriginalEnabled = ([string]$t.State -ne 'Disabled'); NewEnabled = $Enable })
    try {
        if ($Enable) { Enable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null }
        else { Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null }
        $bi.Applied = $true
        Write-WinCareLog -Level 'CHANGE' -Message ('Scheduled task {0}{1} enabled={2}' -f $TaskPath, $TaskName, $Enable)
    } catch {
        $bi.Error = $_.Exception.Message
        if ($_.Exception.Message -match 'denied|0x80070005') { $bi.Error = 'Access denied (needs Administrator, or the task is protected by Windows).' }
    }
    Save-WinCareBackup -Backup $Backup
    return $bi
}

function Invoke-WinCareScheduledTaskManager {
    $inv = $null
    while ($true) {
        Clear-Host
        Write-WCTitle 'SCHEDULED TASKS'
        if (-not $inv) { Write-WCInfo 'Reading scheduled tasks...'; $inv = Get-WinCareScheduledTaskInventory; Clear-Host; Write-WCTitle 'SCHEDULED TASKS' }
        $inv | Format-Table Index, State, Category, TaskName, LastRun, LastResult -AutoSize | Out-String -Width 220 | Out-Host
        Write-WCInfo 'Windows system tasks are not listed except the optional telemetry/maps tasks. Updater tasks keep apps secure: disable them only if you update those apps yourself.'
        if (-not (Test-WinCareAdmin)) { Write-WCWarn 'Not elevated: most tasks cannot be changed.' }
        Write-Host ' [D] Disable by number   [E] Enable by number   [I] Detail   [R] Reload   [0] Back'
        $c = Read-WinCareChoice
        switch -Regex ($c) {
            '^0$' { return }
            '^[Rr]$' { $inv = $null }
            '^[Ii]$' {
                $n = Read-Host ' Task number'
                $it = $inv | Where-Object { [string]$_.Index -eq $n.Trim() } | Select-Object -First 1
                if ($it) { $it | Format-List TaskPath, TaskName, State, Category, Reason, Author, Action, LastRun, NextRun, LastResult | Out-String -Width 220 | Out-Host }
                Wait-WinCareKey
            }
            '^[DdEe]$' {
                $enable = ($c -match '^[Ee]$')
                $sel = Read-Host ' Task numbers (e.g. 1,3)'
                $nums = @($sel -split '[,\s]+' | Where-Object { $_ -match '^\d+$' })
                $chosen = @($inv | Where-Object { $nums -contains [string]$_.Index -and (($_.State -eq 'Disabled') -eq $enable) })
                if ($chosen.Count -eq 0) { Write-WCInfo 'Nothing to change.'; Wait-WinCareKey; continue }
                $verb = 'Disable'; if ($enable) { $verb = 'Enable' }
                $chosen | Format-Table Index, TaskPath, TaskName, State -AutoSize | Out-String -Width 200 | Out-Host
                if (Confirm-WinCareAction ('{0} {1} task(s)? (reversible)' -f $verb, $chosen.Count)) {
                    $b = New-WinCareBackup -Action ('Scheduled tasks: {0} {1}' -f $verb, $chosen.Count)
                    foreach ($t in $chosen) {
                        $r = Set-WinCareScheduledTaskState -Backup $b -TaskPath $t.TaskPath -TaskName $t.TaskName -Enable $enable
                        if ($r.Applied) { Write-WCOk ('{0}: {1}' -f $verb, $t.TaskName) } else { Write-WCErr ('{0}: {1}' -f $t.TaskName, $r.Error) }
                    }
                    Write-WCInfo ('Backup ID: ' + $b.BackupId)
                    Add-WinCareRepairHistory -Action ('Scheduled task ' + $verb) -Target (($chosen | ForEach-Object { $_.TaskName }) -join ', ') -Result 'Success' -Detail $b.BackupId
                    $inv = $null
                }
                Wait-WinCareKey
            }
            default { }
        }
    }
}

# ---------------------------------------------------------------------------
# Temporary files
# ---------------------------------------------------------------------------

function Get-WinCareTempTargets {
    $cfg = (Get-WinCareConfig -Name 'optimization-profiles').tempCleanup
    $t = @()
    if ($cfg.userTemp -and $env:TEMP) { $t += [pscustomobject]@{ Name = 'User temp'; Path = [IO.Path]::GetFullPath($env:TEMP); NeedsAdmin = $false } }
    if ($cfg.windowsTemp) { $t += [pscustomobject]@{ Name = 'Windows temp'; Path = (Join-Path $env:windir 'Temp'); NeedsAdmin = $true } }
    return $t
}

function Get-WinCareTempInventory {
    param([int]$MinAgeHours = ((Get-WinCareConfig -Name 'optimization-profiles').tempCleanup.minAgeHours))
    $cut = (Get-Date).AddHours(-$MinAgeHours)
    $isAdmin = Test-WinCareAdmin
    $rows = foreach ($t in Get-WinCareTempTargets) {
        $files = @()
        $accessible = $true
        if ($t.NeedsAdmin -and -not $isAdmin) { $accessible = $false }
        elseif (Test-Path -LiteralPath $t.Path) {
            $files = @(Get-ChildItem -LiteralPath $t.Path -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut })
        }
        $sum = ($files | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { $sum = 0 }
        [pscustomobject]@{ Name = $t.Name; Path = $t.Path; Accessible = $accessible; Files = $files.Count; Bytes = [double]$sum; FileList = $files; MinAgeHours = $MinAgeHours }
    }
    return @($rows)
}

function Clear-WinCareTempFiles {
    # Deletes temp files older than minAgeHours. Files in use are skipped. Not reversible (temporary data only).
    param([switch]$Preview, [switch]$NoConfirm, [object[]]$Inventory)
    if (-not $Inventory) { $Inventory = Get-WinCareTempInventory }
    Write-WCSection 'Temporary files'
    foreach ($i in $Inventory) {
        if (-not $i.Accessible) { Write-WCKeyValue $i.Name 'skipped (needs Administrator)'; continue }
        Write-WCKeyValue $i.Name ('{0} files, {1} (older than {2} h)' -f $i.Files, (Format-WCBytes $i.Bytes), $i.MinAgeHours)
    }
    $total = ($Inventory | Measure-Object -Property Bytes -Sum).Sum
    if (-not $total) { Write-WCOk 'Nothing to clean.'; return $null }
    if ($Preview) { Write-WCInfo 'Preview only: nothing was deleted.'; return $null }
    if (-not $NoConfirm -and -not (Confirm-WinCareAction ('Delete {0} of old temporary files? (not reversible; only temporary data)' -f (Format-WCBytes $total)))) { return $null }
    $freed = 0.0; $deleted = 0; $skipped = 0
    foreach ($i in $Inventory) {
        if (-not $i.Accessible) { continue }
        foreach ($f in $i.FileList) {
            try { $len = $f.Length; Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $freed += $len; $deleted++ } catch { $skipped++ }
        }
        # Remove empty folders left behind (deepest first).
        foreach ($d in @(Get-ChildItem -LiteralPath $i.Path -Recurse -Directory -Force -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)) {
            try { if (-not (Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction Stop | Select-Object -First 1)) { Remove-Item -LiteralPath $d.FullName -Force -ErrorAction Stop } } catch { }
        }
    }
    Write-WCOk ('Freed {0} ({1} files). {2} files in use were skipped.' -f (Format-WCBytes $freed), $deleted, $skipped)
    Add-WinCareRepairHistory -Action 'Temp cleanup' -Target 'Temp folders' -Result 'Success' -Detail ('Freed {0}; {1} deleted; {2} skipped' -f (Format-WCBytes $freed), $deleted, $skipped)
    return [pscustomobject]@{ FreedBytes = $freed; Deleted = $deleted; Skipped = $skipped }
}

# ---------------------------------------------------------------------------
# Optimization profiles
# ---------------------------------------------------------------------------

function Get-WinCareOptimizationPlan {
    param([Parameter(Mandatory = $true)][ValidateSet('Safe', 'Balanced', 'Aggressive')][string]$ProfileName)
    Reset-WinCareEvidenceCache
    $cfg = (Get-WinCareConfig -Name 'optimization-profiles').profiles.$ProfileName
    $svc = @(Get-WinCareServiceCandidates -ProfileName $ProfileName)
    $startup = @()
    if ($cfg.disableRecommendedStartup) { $startup = @(Get-WinCareStartupItems | Where-Object { $_.Enabled -and $_.Recommendation -eq 'Disable' }) }
    $tasks = @()
    if ($cfg.disableScheduledTasks) { $tasks = @(Get-WinCareScheduledTaskInventory | Where-Object { $_.Category -eq 'Optional Microsoft' -and $_.State -ne 'Disabled' }) }
    $temp = @()
    if ($cfg.cleanTemp) { $temp = @(Get-WinCareTempInventory) }
    return [pscustomobject]@{
        Profile  = $ProfileName
        Summary  = $cfg.summary
        Target   = $cfg.targetStartType
        RequireRestorePoint = [bool]$cfg.requireRestorePoint
        Services = $svc
        Startup  = $startup
        Tasks    = $tasks
        Temp     = $temp
    }
}

function Show-WinCareOptimizationPlan {
    param([Parameter(Mandatory = $true)]$Plan)
    Write-WCTitle ('OPTIMIZATION PROFILE: ' + $Plan.Profile.ToUpper())
    Write-Host (' ' + $Plan.Summary)
    if ($Plan.Services.Count -gt 0) {
        Write-WCSection ('Services (target: {0})' -f $Plan.Target)
        $Plan.Services | Format-Table Name, Current, State, Decision, Reason -AutoSize -Wrap | Out-String -Width 220 | Out-Host
        $ev = @($Plan.Services | Where-Object { $_.Evidence })
        if ($ev.Count -gt 0) {
            Write-Host ' Evidence:' -ForegroundColor DarkGray
            foreach ($e in $ev) { Write-Host ('   {0,-20} {1}' -f $e.Name, $e.Evidence) -ForegroundColor DarkGray }
        }
    } elseif ($Plan.Profile -eq 'Safe') {
        Write-WCSection 'Services'
        Write-WCInfo 'Safe profile keeps the Windows default service configuration.'
    }
    Write-WCSection 'Startup entries to disable'
    if ($Plan.Startup.Count -eq 0) { Write-WCOk 'None recommended.' }
    else { $Plan.Startup | Format-Table Name, Scope, Reason -AutoSize -Wrap | Out-String -Width 220 | Out-Host }
    if ($Plan.Profile -eq 'Aggressive') {
        Write-WCSection 'Optional scheduled tasks to disable'
        if ($Plan.Tasks.Count -eq 0) { Write-WCOk 'None enabled.' }
        else { $Plan.Tasks | Format-Table TaskName, TaskPath, Reason -AutoSize -Wrap | Out-String -Width 220 | Out-Host }
    }
}

function Invoke-WinCareOptimization {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Safe', 'Balanced', 'Aggressive')][string]$ProfileName,
        [switch]$Preview
    )
    Write-WCInfo 'Collecting evidence (services, devices, startup entries, tasks, temp files)...'
    $plan = Get-WinCareOptimizationPlan -ProfileName $ProfileName
    Show-WinCareOptimizationPlan -Plan $plan
    $temp = @($plan.Temp)
    if ($temp.Count -gt 0) { [void](Clear-WinCareTempFiles -Preview -Inventory $temp) }

    $svcChange = @($plan.Services | Where-Object { $_.Decision -eq 'Change' })
    $svcOptIn = @($plan.Services | Where-Object { $_.Decision -eq 'OptIn' })
    $isAdmin = Test-WinCareAdmin
    if ($Preview) {
        Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'
        Export-WinCareJson -Name ('optimization-preview-' + $ProfileName) -Data ($plan | Select-Object Profile, Summary, Target, Services, Startup, Tasks) | ForEach-Object { Write-WCOk ('Preview saved: ' + $_) }
        return
    }
    if (-not $isAdmin) {
        if ($svcChange.Count + $svcOptIn.Count + $plan.Tasks.Count -gt 0) {
            Write-WCWarn 'Not elevated: services, scheduled tasks and machine-wide startup entries will be skipped. Relaunch as Administrator for the full profile.'
        }
        $svcChange = @(); $svcOptIn = @()
        $plan.Tasks = @()
        $plan.Startup = @($plan.Startup | Where-Object { $_.Scope -eq 'User' })
    }
    $work = $svcChange.Count + $svcOptIn.Count + $plan.Startup.Count + $plan.Tasks.Count
    $tempBytes = ($temp | Where-Object { $_.Accessible } | Measure-Object -Property Bytes -Sum).Sum
    if ($work -eq 0 -and -not $tempBytes) { Write-WCOk 'Nothing to optimize for this profile on this PC.'; return }

    if (-not (Confirm-WinCareAction ('Apply the {0} profile as shown above? (all service/startup/task changes are backed up and reversible)' -f $ProfileName))) { return }

    if ($plan.RequireRestorePoint -and $work -gt 0) {
        $rp = New-WinCareRestorePoint -Description ('WinCare: before {0} optimization' -f $ProfileName)
        if ($rp -notin 'Created', 'Recent') {
            if (-not (Confirm-WinCareAction 'No restore point could be created. Continue with the WinCare backup only?')) { return }
        }
    }

    $optInApproved = @()
    foreach ($o in $svcOptIn) {
        if (Confirm-WinCareAction ('Also set {0} ({1}) to {2}? {3}' -f $o.Name, $o.DisplayName, $plan.Target, $o.Evidence)) { $optInApproved += $o }
    }

    $b = $null
    $ok = 0; $fail = 0
    if ($work -gt 0) {
        $b = New-WinCareBackup -Action ('Optimization profile ' + $ProfileName)
        foreach ($s in @($svcChange) + @($optInApproved)) {
            $r = Set-WinCareServiceOptimization -Backup $b -Name $s.Name -Target $plan.Target -StopNow
            if ($r.Applied) {
                $ok++
                $msg = '{0}: {1} -> {2}' -f $s.Name, $r.OriginalStartMode, $r.NewStartMode
                if ($r.Stopped) { $msg += ', stopped' }
                Write-WCOk $msg
                if ($r.Error) { Write-WCWarn ('  ' + $r.Error) }
            } else { $fail++; Write-WCErr ('{0}: {1}' -f $s.Name, $r.Error) }
        }
        foreach ($st in $plan.Startup) {
            try { $r = Set-WinCareStartupItemState -Backup $b -Item $st -Enable $false } catch { $fail++; Write-WCErr $_.Exception.Message; continue }
            if ($r.Applied) { $ok++; Write-WCOk ('Startup disabled: ' + $st.Name) } else { $fail++; Write-WCErr ('{0}: {1}' -f $st.Name, $r.Error) }
        }
        foreach ($t in $plan.Tasks) {
            $r = Set-WinCareScheduledTaskState -Backup $b -TaskPath $t.TaskPath -TaskName $t.TaskName -Enable $false
            if ($r.Applied) { $ok++; Write-WCOk ('Task disabled: ' + $t.TaskName) } else { $fail++; Write-WCErr ('{0}: {1}' -f $t.TaskName, $r.Error) }
        }
    }
    $clean = $null
    if ($tempBytes) { $clean = Clear-WinCareTempFiles -NoConfirm -Inventory $temp }

    Write-WCTitle 'OPTIMIZATION SUMMARY'
    Write-WCKeyValue 'Profile' $ProfileName
    Write-WCKeyValue 'Changes applied' $ok
    $fc = [ConsoleColor]::Green; if ($fail -gt 0) { $fc = [ConsoleColor]::Yellow }
    Write-WCKeyValue 'Changes failed' $fail $fc
    if ($clean) { Write-WCKeyValue 'Temp freed' (Format-WCBytes $clean.FreedBytes) }
    if ($b) {
        Write-WCKeyValue 'Backup ID' $b.BackupId ([ConsoleColor]::Cyan)
        Write-WCInfo ('Undo: main menu [14], or  .\WinCare.ps1 -Restore -BackupId {0}' -f $b.BackupId)
    }
    Write-WCInfo 'Restart Windows to get the full effect, then check that everything you use still works.'
    $res = 'Success'; if ($fail -gt 0) { $res = 'Partial' }
    Add-WinCareRepairHistory -Action ('Optimization ' + $ProfileName) -Target 'Services/startup/tasks/temp' -Result $res -Detail ('{0} applied, {1} failed; backup {2}' -f $ok, $fail, $(if ($b) { $b.BackupId } else { 'none' }))
    if ($b) { Export-WinCareJson -Name ('optimization-' + $ProfileName) -Data (Get-WinCareBackup -BackupId $b.BackupId) | Out-Null }
}

# ---------------------------------------------------------------------------
# Single-service actions (Services menu)
# ---------------------------------------------------------------------------

function Invoke-WinCareServiceAction {
    # Stop / set Manual / disable one service with purpose, dependency and protection checks.
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Stop', 'Manual', 'Disable')][string]$Action
    )
    if (-not (Assert-WinCareAdmin ('Changing a service'))) { return }
    $sc = Get-WinCareServiceConfig -Name $Name
    if (-not $sc) {
        $m = @(Get-Service -DisplayName $Name -ErrorAction SilentlyContinue)
        if ($m.Count -eq 1) { $sc = Get-WinCareServiceConfig -Name $m[0].Name }
    }
    if (-not $sc) { Write-WCErr ('Service not found: ' + $Name); return }
    $prot = Test-WinCareServiceProtected -Name $sc.Name -DisplayName $sc.DisplayName
    Write-WCSection ($sc.Name + ' - ' + $sc.DisplayName)
    Write-WCKeyValue 'Purpose' $sc.Description
    Write-WCKeyValue 'Start type' $sc.StartMode
    Write-WCKeyValue 'State' $sc.State
    Write-WCKeyValue 'Dependents' $(if ($sc.Dependents.Count) { $sc.Dependents -join ', ' } else { 'none' })
    if ($sc.PathName -match 'svchost\.exe') { Write-WCKeyValue 'Host' 'Shared svchost.exe (only this service is affected; the host process is not terminated)' }
    if ($prot.Protected) { Write-WCErr ('Refused: protected service. ' + $prot.Reason); return }

    if ($Action -eq 'Disable') {
        $active = @($sc.Dependents | Where-Object { $d = Get-WinCareServiceConfig -Name $_; $d -and $d.StartMode -ne 'Disabled' })
        if ($active.Count -gt 0) { Write-WCErr ('Refused: these services depend on it and are not disabled: ' + ($active -join ', ')); return }
    }
    $desc = @{ 'Stop' = 'Stop now (start type unchanged; it may start again on demand or at restart)'; 'Manual' = 'Set to Manual and stop'; 'Disable' = 'Set to Disabled and stop' }[$Action]
    Write-WCInfo ('Planned: ' + $desc)
    Write-WCWarn 'Only change services you have identified as unnecessary for this PC. The change is backed up.'
    if (-not (Confirm-WinCareAction ('{0}: {1}?' -f $sc.Name, $desc))) { return }

    $b = New-WinCareBackup -Action ('Service {0}: {1}' -f $Action, $sc.Name)
    if ($Action -eq 'Stop') {
        $bi = Add-WinCareBackupItem -Backup $b -Item ([pscustomobject]@{
            Kind = 'Service'; Name = $sc.Name; DisplayName = $sc.DisplayName
            OriginalStartMode = $sc.StartMode; OriginalState = $sc.State; NewStartMode = $sc.StartMode; Stopped = $false })
        try { $r = Stop-WinCareServiceSafe -Name $sc.Name; $bi.Applied = $true; $bi.Stopped = ($r -eq 'Stopped'); Write-WCOk ('{0}: {1}' -f $sc.Name, $r) }
        catch { $bi.Error = $_.Exception.Message; Write-WCErr $bi.Error }
        Save-WinCareBackup -Backup $b
    } else {
        $target = 'Manual'; if ($Action -eq 'Disable') { $target = 'Disabled' }
        $r = Set-WinCareServiceOptimization -Backup $b -Name $sc.Name -Target $target -StopNow
        if ($r.Applied) { Write-WCOk ('{0}: {1} -> {2}{3}' -f $sc.Name, $r.OriginalStartMode, $target, $(if ($r.Stopped) { ', stopped' } else { '' })) } else { Write-WCErr $r.Error }
        if ($r.Error -and $r.Applied) { Write-WCWarn $r.Error }
    }
    Write-WCInfo ('Backup ID: {0}' -f $b.BackupId)
    Add-WinCareRepairHistory -Action ('Service ' + $Action) -Target $sc.Name -Result 'Success' -Detail $b.BackupId
}

# ---------------------------------------------------------------------------
# Restore
# ---------------------------------------------------------------------------

function Restore-WinCareBackup {
    param([Parameter(Mandatory = $true)][string]$BackupId, [switch]$Preview, [switch]$NoConfirm)
    $b = Get-WinCareBackup -BackupId $BackupId
    if (-not $b) { Write-WCErr ('Backup not found: ' + $BackupId); return $false }
    $items = @($b.Items | Where-Object { $_.Applied })
    Write-WCTitle ('RESTORE ' + $b.BackupId)
    Write-WCKeyValue 'Created' $b.Created
    Write-WCKeyValue 'Action' $b.Action
    if ($b.RestoredAt) { Write-WCWarn ('Already restored on ' + $b.RestoredAt + '. Restoring again re-applies the original values.') }
    if ($items.Count -eq 0) { Write-WCInfo 'This backup contains no applied changes.'; return $true }

    $view = foreach ($i in $items) {
        switch ($i.Kind) {
            'Service'       { [pscustomobject]@{ Kind = 'Service'; Item = $i.Name; RestoreTo = ('{0}, {1}' -f $i.OriginalStartMode, $i.OriginalState) } }
            'Startup'       { [pscustomobject]@{ Kind = 'Startup'; Item = $i.Name; RestoreTo = $(if ($i.OriginalEnabled) { 'Enabled' } else { 'Disabled' }) } }
            'ScheduledTask' { [pscustomobject]@{ Kind = 'Task'; Item = ($i.TaskPath + $i.TaskName); RestoreTo = $(if ($i.OriginalEnabled) { 'Enabled' } else { 'Disabled' }) } }
        }
    }
    $view | Format-Table -AutoSize | Out-String -Width 220 | Out-Host
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return $true }
    $needsAdmin = @($items | Where-Object { $_.Kind -ne 'Startup' -or $_.Scope -eq 'Machine' }).Count -gt 0
    if ($needsAdmin -and -not (Assert-WinCareAdmin 'Restoring services, tasks or machine-wide startup entries')) { return $false }
    if (-not $NoConfirm -and -not (Confirm-WinCareAction ('Restore {0} item(s) to their original state?' -f $items.Count))) { return $false }

    $ok = 0; $fail = 0
    foreach ($i in $items) {
        try {
            switch ($i.Kind) {
                'Service' {
                    if ($i.OriginalStartMode -in 'Auto', 'AutoDelayed', 'Manual', 'Disabled') {
                        Set-WinCareServiceStartMode -Name $i.Name -Mode $i.OriginalStartMode
                    }
                    if ($i.OriginalState -eq 'Running' -and $i.OriginalStartMode -ne 'Disabled') {
                        $s = Get-Service -Name $i.Name -ErrorAction Stop
                        if ($s.Status -ne 'Running') { Start-Service -Name $i.Name -ErrorAction Stop -WarningAction SilentlyContinue }
                    }
                    Write-WCOk ('Service {0}: {1}, {2}' -f $i.Name, $i.OriginalStartMode, $i.OriginalState)
                }
                'Startup' {
                    if ($i.OriginalApproved) {
                        if (-not (Test-Path -LiteralPath $i.ApprovedKey)) { New-Item -Path $i.ApprovedKey -Force | Out-Null }
                        New-ItemProperty -LiteralPath $i.ApprovedKey -Name $i.Name -PropertyType Binary -Value ([Convert]::FromBase64String($i.OriginalApproved)) -Force | Out-Null
                    } else {
                        Remove-ItemProperty -LiteralPath $i.ApprovedKey -Name $i.Name -ErrorAction SilentlyContinue
                    }
                    Write-WCOk ('Startup {0}: {1}' -f $i.Name, $(if ($i.OriginalEnabled) { 'enabled' } else { 'disabled' }))
                }
                'ScheduledTask' {
                    if ($i.OriginalEnabled) { Enable-ScheduledTask -TaskPath $i.TaskPath -TaskName $i.TaskName -ErrorAction Stop | Out-Null }
                    else { Disable-ScheduledTask -TaskPath $i.TaskPath -TaskName $i.TaskName -ErrorAction Stop | Out-Null }
                    Write-WCOk ('Task {0}: {1}' -f $i.TaskName, $(if ($i.OriginalEnabled) { 'enabled' } else { 'disabled' }))
                }
            }
            $ok++
        } catch {
            $fail++
            Write-WCErr ('{0} {1}: {2}' -f $i.Kind, $(if ($i.Name) { $i.Name } else { $i.TaskName }), $_.Exception.Message)
        }
    }
    $b.RestoredAt = (Get-Date).ToString('s')
    Save-WinCareBackup -Backup $b
    $res = 'Success'; if ($fail -gt 0) { $res = 'Partial' }
    Write-WCKeyValue 'Restored' $ok
    Write-WCKeyValue 'Failed' $fail
    Add-WinCareRepairHistory -Action 'Restore backup' -Target $b.BackupId -Result $res -Detail ('{0} restored, {1} failed' -f $ok, $fail)
    Write-WinCareLog -Level 'CHANGE' -Message ('Backup {0} restored: {1} ok, {2} failed' -f $b.BackupId, $ok, $fail)
    if ($ok -gt 0) { Write-WCInfo 'Restart Windows so every restored setting takes effect.' }
    return ($fail -eq 0)
}

function Show-WinCareRestoreMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'RESTORE PREVIOUS CHANGES'
        $list = Get-WinCareBackups
        if ($list.Count -eq 0) {
            Write-WCInfo 'No WinCare backups yet. Every optimization, service, startup or task change creates one.'
            Write-WCInfo 'For DISM/SFC/AppX repairs use the System Restore points (Windows: rstrui.exe).'
            Wait-WinCareKey; return
        }
        $i = 0
        $list | ForEach-Object { $i++; $_ | Add-Member -NotePropertyName 'No' -NotePropertyValue $i -Force -PassThru } |
            Format-Table No, BackupId, Created, Action, Services, Startup, Tasks, RestoredAt -AutoSize | Out-String -Width 220 | Out-Host
        Write-Host ' Enter a number to restore that backup, [P<n>] to preview (e.g. P1), [S] System Restore, [0] Back'
        $c = Read-WinCareChoice
        if ($c -eq '0' -or $c -eq '') { return }
        if ($c -match '^[Ss]$') { Start-Process -FilePath (Join-Path $env:windir 'System32\rstrui.exe'); continue }
        $preview = $false
        if ($c -match '^[Pp](\d+)$') { $preview = $true; $c = $Matches[1] }
        if ($c -match '^\d+$' -and [int]$c -ge 1 -and [int]$c -le $list.Count) {
            [void](Restore-WinCareBackup -BackupId $list[[int]$c - 1].BackupId -Preview:$preview)
            Wait-WinCareKey
        }
    }
}

# ---------------------------------------------------------------------------
# Performance optimizer menu
# ---------------------------------------------------------------------------

function Show-WinCareResourceUsage {
    Write-WCInfo 'Sampling processes for 2 seconds...'
    $mem = Get-WinCareMemoryStatus
    Write-WCSection 'Memory'
    Write-WCKeyValue 'RAM used' ('{0}% of {1}' -f $mem.UsedPercent, (Format-WCBytes $mem.TotalBytes))
    if ($null -ne $mem.CommitPercent) { Write-WCKeyValue 'Commit charge' ('{0}%' -f $mem.CommitPercent) }
    $sample = Get-WinCareProcessSample
    Write-WCSection 'Top CPU'
    Get-WinCareTopProcesses -By Cpu -Top 8 -Sample $sample | Format-Table Name, Id, CpuPercent, PrivateMB -AutoSize | Out-String -Width 200 | Out-Host
    Write-WCSection 'Top memory'
    Get-WinCareTopProcesses -By Memory -Top 8 -Sample $sample | Format-Table Name, Id, PrivateMB, CpuPercent -AutoSize | Out-String -Width 200 | Out-Host
    Write-WCInfo 'WinCare does not "clean RAM": Windows already uses free memory as cache. Close or uninstall the programs at the top if they are not needed.'
}

function Show-WinCareOptimizerMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'PERFORMANCE OPTIMIZER'
        if (-not (Test-WinCareAdmin)) { Write-WCWarn 'Not elevated: only user-level changes are possible (main menu [A]).' }
        Write-Host ' [1] CPU / RAM usage (top processes)'
        Write-Host ' [2] Startup applications'
        Write-Host ' [3] Scheduled tasks'
        Write-Host ' [4] Temporary file cleanup'
        Write-Host ' [5] Safe profile'
        Write-Host ' [6] Balanced profile'
        Write-Host ' [7] Preview a profile (no changes)'
        Write-Host ' [8] Restore previous changes'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '0' { return }
            '1' { Show-WinCareResourceUsage; Wait-WinCareKey }
            '2' { Invoke-WinCareStartupManager }
            '3' { Invoke-WinCareScheduledTaskManager }
            '4' { [void](Clear-WinCareTempFiles); Wait-WinCareKey }
            '5' { Invoke-WinCareOptimization -ProfileName Safe; Wait-WinCareKey }
            '6' { Invoke-WinCareOptimization -ProfileName Balanced; Wait-WinCareKey }
            '7' {
                $p = Read-Host ' Profile (Safe / Balanced / Aggressive)'
                if ($p -in 'Safe', 'Balanced', 'Aggressive') { Invoke-WinCareOptimization -ProfileName $p -Preview }
                Wait-WinCareKey
            }
            '8' { Show-WinCareRestoreMenu }
            default { }
        }
    }
}

function Show-WinCareAggressiveMenu {
    Clear-Host
    Write-WCTitle 'AGGRESSIVE OPTIMIZATION'
    Write-WCWarn 'Disables optional services and telemetry tasks that this PC does not need, based on hardware evidence.'
    Write-WCInfo 'A restore point and a WinCare backup are created first. Everything is reversible from [14].'
    if (-not (Assert-WinCareAdmin 'Aggressive optimization')) { Wait-WinCareKey; return }
    Invoke-WinCareOptimization -ProfileName Aggressive
    Wait-WinCareKey
}

Export-ModuleMember -Function *-WinCare*
