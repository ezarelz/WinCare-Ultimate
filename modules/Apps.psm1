# WinCare Ultimate - Apps.psm1
# AppX/MSIX diagnostics and repair: Windows Settings, Microsoft Teams, Microsoft Store and any app.
# Repairs run in escalating order (close -> reset -> re-register) with a confirmation before each change.

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'System.psm1') -DisableNameChecking

$script:SettingsPackage = 'windows.immersivecontrolpanel'
$script:StorePackage    = 'Microsoft.WindowsStore'
$script:TeamsPackage    = 'MSTeams'
$script:DeployLog       = 'Microsoft-Windows-AppXDeploymentServer/Operational'

# ---------------------------------------------------------------------------
# Package inspection
# ---------------------------------------------------------------------------

function Get-WinCareAppxHealth {
    # Normalizes one AppX package and checks status, install folder and manifest.
    param([Parameter(Mandatory = $true)]$Package)
    $loc = [string]$Package.InstallLocation
    $locOk = $false; $manOk = $false
    if ($loc) {
        $locOk = Test-Path -LiteralPath $loc
        if ($locOk) { $manOk = Test-Path -LiteralPath (Join-Path $loc 'AppxManifest.xml') }
    }
    $status = [string]$Package.Status
    $issues = @()
    if ($status -and $status -ne 'Ok') { $issues += ('Status ' + $status) }
    if (-not $locOk) { $issues += 'Install folder missing' }
    elseif (-not $manOk) { $issues += 'AppxManifest.xml missing' }
    return [pscustomobject]@{
        Name            = $Package.Name
        PackageFullName = $Package.PackageFullName
        Version         = [string]$Package.Version
        Publisher       = $Package.Publisher
        Status          = $status
        IsFramework     = [bool]$Package.IsFramework
        NonRemovable    = [bool]$Package.NonRemovable
        SignatureKind   = [string]$Package.SignatureKind
        InstallLocation = $loc
        FolderOk        = $locOk
        ManifestOk      = $manOk
        Healthy         = ($issues.Count -eq 0)
        Issues          = ($issues -join '; ')
    }
}

function Get-WinCareAppxScan {
    # All packages registered for the current user.
    $pk = @()
    try { $pk = @(Get-AppxPackage -ErrorAction Stop) }
    catch { Write-WCErr ('Get-AppxPackage failed: ' + $_.Exception.Message); return @() }
    $i = 0
    $rows = foreach ($p in $pk) {
        $i++
        if ($i % 20 -eq 0) { Write-WCProgress -Activity 'AppX scan' -Status ('{0}/{1}' -f $i, $pk.Count) -Percent ([int](($i / $pk.Count) * 100)) }
        Get-WinCareAppxHealth -Package $p
    }
    Complete-WCProgress -Activity 'AppX scan'
    return @($rows)
}

function Get-WinCareAppxPackage {
    # Finds packages by exact name or wildcard (e.g. *Photos*).
    param([Parameter(Mandatory = $true)][string]$Name)
    try { return @(Get-AppxPackage -Name $Name -ErrorAction Stop) } catch { return @() }
}

function Get-WinCareAppxDeploymentErrors {
    # Errors from the AppX deployment log, optionally only those mentioning a package name.
    param([int]$Days = 7, [string]$Match)
    $r = Get-WinCareEvents -Filter @{ LogName = $script:DeployLog; Level = 2; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 300
    $rows = foreach ($e in $r.Events) {
        $msg = ''
        try { $msg = [string]$e.Message } catch { }
        if ($Match -and $msg -notmatch [regex]::Escape($Match)) { continue }
        $first = ($msg -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
        if ($first -and $first.Length -gt 220) { $first = $first.Substring(0, 220) + '...' }
        # Package full name (Name_Version_Arch_ResourceId_PublisherId) and HRESULT are language-independent.
        $pkg = ''
        $pm = [regex]::Match($msg, '\b([A-Za-z0-9][A-Za-z0-9.\-]*)_\d+(\.\d+){1,3}_[A-Za-z0-9]+_[^_\s]*_[a-z0-9]{13}\b')
        if ($pm.Success) { $pkg = $pm.Groups[1].Value }
        $hr = ([regex]::Match($msg, '0x8[0-9A-Fa-f]{7}')).Value.ToUpper() -replace '^0X', '0x'
        [pscustomobject]@{ Time = $e.TimeCreated; Id = $e.Id; Package = $pkg; HResult = $hr; Message = $first }
    }
    return @($rows)
}

# AppX deployment HRESULTs. Benign = expected during normal Store updates, not a defect.
$script:AppxErrorCodes = @{
    '0x80073D02' = @{ Benign = $true;  Text = 'App was open during an update; Windows retries when it is closed' }
    '0x80073CFB' = @{ Benign = $true;  Text = 'Same version already installed' }
    '0x80073D06' = @{ Benign = $true;  Text = 'A newer version is already installed' }
    '0x80073CF1' = @{ Benign = $true;  Text = 'Package not found (removal of an app that is not installed)' }
    '0x80073CF0' = @{ Benign = $false; Text = 'Package file could not be opened (download/cache problem)' }
    '0x80073CF3' = @{ Benign = $false; Text = 'Dependency or conflict check failed' }
    '0x80073CF6' = @{ Benign = $false; Text = 'Package could not be registered' }
    '0x80073CF9' = @{ Benign = $false; Text = 'Install failed' }
    '0x80073CFA' = @{ Benign = $false; Text = 'Removal failed' }
    '0x80073D01' = @{ Benign = $false; Text = 'Blocked by policy' }
    '0x80073D05' = @{ Benign = $false; Text = 'Old app data could not be deleted' }
    '0x80070005' = @{ Benign = $false; Text = 'Access denied' }
    '0x80070002' = @{ Benign = $false; Text = 'File not found' }
}

function Get-WinCareAppxDeploymentSummary {
    # Groups deployment errors by package + HRESULT. One failed install usually logs several events.
    param([int]$Days = 7, [object[]]$Errors)
    if (-not $PSBoundParameters.ContainsKey('Errors')) { $Errors = @(Get-WinCareAppxDeploymentErrors -Days $Days) }
    $groups = $Errors | Group-Object { '{0}|{1}' -f $_.Package, $_.HResult }
    $rows = foreach ($g in $groups) {
        $f = $g.Group[0]
        $known = $null
        if ($f.HResult -and $script:AppxErrorCodes.ContainsKey($f.HResult)) { $known = $script:AppxErrorCodes[$f.HResult] }
        $benign = $false; $meaning = 'Unknown code (see Message)'
        if ($known) { $benign = $known.Benign; $meaning = $known.Text }
        elseif (-not $f.HResult) { $meaning = 'No error code in the event text' }
        [pscustomobject]@{
            Package  = $(if ($f.Package) { $f.Package } else { '(not named)' })
            HResult  = $f.HResult
            Count    = $g.Count
            LastTime = ($g.Group | Sort-Object Time -Descending | Select-Object -First 1).Time
            Benign   = $benign
            Meaning  = $meaning
            Message  = $f.Message
        }
    }
    return @($rows | Sort-Object @{ E = { $_.Benign } }, @{ E = { $_.Count }; Descending = $true })
}

function Show-WinCareAppxDeploymentSummary {
    param([object[]]$Summary)
    if (-not $Summary) { $Summary = Get-WinCareAppxDeploymentSummary }
    if ($Summary.Count -eq 0) { Write-WCOk 'No AppX deployment errors in 7 days.'; return }
    $total = ($Summary | Measure-Object -Property Count -Sum).Sum
    $benign = ($Summary | Where-Object { $_.Benign } | Measure-Object -Property Count -Sum).Sum
    if (-not $benign) { $benign = 0 }
    Write-WCKeyValue 'Error events (7d)' $total
    Write-WCKeyValue 'Harmless (update retries)' $benign
    Write-WCKeyValue 'Needing attention' ($total - $benign)
    $Summary | Select-Object -First 15 | Format-Table Package, HResult, Count, LastTime, @{ N = 'Type'; E = { if ($_.Benign) { 'harmless' } else { 'PROBLEM' } } }, Meaning -AutoSize -Wrap |
        Out-String -Width 220 | Out-Host
    $probs = @($Summary | Where-Object { -not $_.Benign -and $_.Package -ne '(not named)' } | Select-Object -ExpandProperty Package -Unique)
    if ($probs.Count -gt 0) {
        Write-WCInfo ('Repair the listed apps with [8] Apps > [8] Repair any app (re-register first). Affected: ' + ($probs -join ', '))
        if ($probs -match 'ImmersiveControlPanel') { Write-WCInfo 'Settings (windows.immersivecontrolpanel) is affected: use [8] > [2].' }
        if ($probs -match 'WindowsStore|StorePurchaseApp|DesktopAppInstaller') { Write-WCInfo 'Store components are affected: use [8] > [5], and [9] > [9] for Windows Update.' }
    }
    Write-WCInfo 'Errors that stop after a successful update are history only: the count drops as the 7-day window moves on.'
}

function Show-WinCareAppRegistration {
    param([Parameter(Mandatory = $true)][string]$Name)
    $pk = Get-WinCareAppxPackage -Name $Name
    if ($pk.Count -eq 0 -and $Name -notmatch '\*') { $pk = Get-WinCareAppxPackage -Name ('*' + $Name + '*') }
    if ($pk.Count -eq 0) { Write-WCWarn ("No package matches '{0}' for this user." -f $Name); return }
    foreach ($p in ($pk | Select-Object -First 10)) {
        $h = Get-WinCareAppxHealth -Package $p
        Write-WCSection $h.Name
        Write-WCKeyValue 'Full name' $h.PackageFullName
        Write-WCKeyValue 'Version' $h.Version
        $sc = [ConsoleColor]::Green
        if (-not $h.Healthy) { $sc = [ConsoleColor]::Red }
        Write-WCKeyValue 'Status' $h.Status $sc
        Write-WCKeyValue 'Install folder' ('{0} ({1})' -f $h.InstallLocation, $(if ($h.FolderOk) { 'exists' } else { 'MISSING' }))
        Write-WCKeyValue 'Manifest' $(if ($h.ManifestOk) { 'OK' } else { 'MISSING' })
        Write-WCKeyValue 'Signature' $h.SignatureKind
        Write-WCKeyValue 'Framework / NonRemovable' ('{0} / {1}' -f $h.IsFramework, $h.NonRemovable)
        $deps = @($p.Dependencies | ForEach-Object { $_.Name } | Select-Object -Unique)
        Write-WCKeyValue 'Dependencies' ($deps -join ', ')
        if ($h.Issues) { Write-WCWarn $h.Issues }
    }
    if ($pk.Count -gt 10) { Write-WCInfo ('{0} more package(s) match; refine the name.' -f ($pk.Count - 10)) }
    $errs = Get-WinCareAppxDeploymentErrors -Days 7 -Match $pk[0].Name
    Write-WCSection 'Deployment errors (7 days)'
    if ($errs.Count -eq 0) { Write-WCOk 'None mention this package.' }
    else { $errs | Select-Object -First 10 | Format-Table Time, Id, Message -AutoSize -Wrap | Out-String -Width 220 | Out-Host }
}

# ---------------------------------------------------------------------------
# Generic repair primitives
# ---------------------------------------------------------------------------

function Stop-WinCareAppProcess {
    # Closes an app's processes in the current session (never system processes).
    param([string[]]$ProcessNames)
    $session = (Get-Process -Id $PID).SessionId
    $stopped = 0
    foreach ($n in $ProcessNames) {
        foreach ($p in @(Get-Process -Name $n -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $stopped++ } catch { }
        }
    }
    if ($stopped -gt 0) {
        Write-WinCareLog -Level 'CHANGE' -Message ('Closed {0} process(es): {1}' -f $stopped, ($ProcessNames -join ', '))
        Start-Sleep -Seconds 2
    }
    return $stopped
}

function Reset-WinCareAppx {
    # Reset-AppxPackage = Settings > Apps > Reset. Clears the app's local data.
    param([Parameter(Mandatory = $true)][string]$Name)
    if (-not (Get-Command -Name Reset-AppxPackage -ErrorAction SilentlyContinue)) {
        Write-WCWarn 'Reset-AppxPackage is not available on this Windows build.'
        return $false
    }
    $pk = Get-WinCareAppxPackage -Name $Name
    if ($pk.Count -eq 0) { Write-WCWarn "Package $Name is not registered for this user."; return $false }
    try {
        $pk | Reset-AppxPackage -ErrorAction Stop
        Write-WCOk ('Reset completed: ' + $Name)
        Add-WinCareRepairHistory -Action 'Reset-AppxPackage' -Target $Name -Result 'Success'
        return $true
    } catch {
        Write-WCErr ('Reset failed: ' + $_.Exception.Message)
        Add-WinCareRepairHistory -Action 'Reset-AppxPackage' -Target $Name -Result 'Failed' -Detail $_.Exception.Message
        return $false
    }
}

function Register-WinCareAppx {
    # Re-registers the package from its own AppxManifest.xml (current user). App data is kept.
    param([Parameter(Mandatory = $true)][string]$Name)
    $pk = Get-WinCareAppxPackage -Name $Name
    if ($pk.Count -eq 0) { Write-WCWarn "Package $Name is not registered for this user."; return $false }
    $ok = $true
    foreach ($p in $pk) {
        $manifest = Join-Path ([string]$p.InstallLocation) 'AppxManifest.xml'
        if (-not (Test-Path -LiteralPath $manifest)) {
            Write-WCErr ('Manifest not found: {0}. Re-registration is impossible; system file repair (DISM/SFC) or reinstall is needed.' -f $manifest)
            Add-WinCareRepairHistory -Action 'Re-register AppX' -Target $p.Name -Result 'Failed' -Detail 'Manifest missing'
            $ok = $false
            continue
        }
        try {
            Add-AppxPackage -DisableDevelopmentMode -Register $manifest -ErrorAction Stop
            Write-WCOk ('Re-registered: ' + $p.PackageFullName)
            Add-WinCareRepairHistory -Action 'Re-register AppX' -Target $p.Name -Result 'Success'
        } catch {
            Write-WCErr ('Re-registration failed: ' + $_.Exception.Message)
            Add-WinCareRepairHistory -Action 'Re-register AppX' -Target $p.Name -Result 'Failed' -Detail $_.Exception.Message
            $ok = $false
        }
    }
    return $ok
}

function Repair-WinCareAppByName {
    # Any app: shows its state, then offers reset or re-register.
    param([Parameter(Mandatory = $true)][string]$Name, [string[]]$ProcessNames = @())
    $pk = Get-WinCareAppxPackage -Name $Name
    if ($pk.Count -eq 0) { $pk = Get-WinCareAppxPackage -Name ('*' + $Name + '*') }
    if ($pk.Count -eq 0) { Write-WCWarn "No package matches '$Name'."; return }
    if ($pk.Count -gt 1) {
        Write-WCInfo 'Several packages match:'
        $pk | Select-Object -First 15 Name, Version, Status | Format-Table -AutoSize | Out-String | Out-Host
        Write-WCInfo 'Enter the exact Name from the list.'
        return
    }
    $target = $pk[0].Name
    Show-WinCareAppRegistration -Name $target
    Write-Host ''
    Write-Host ' [1] Re-register (keeps app data)'
    Write-Host ' [2] Reset (deletes app data and sign-in for this app)'
    Write-Host ' [0] Cancel'
    $c = Read-WinCareChoice
    if ($c -eq '1') {
        if (Confirm-WinCareAction ("Re-register $target ?")) { [void](Stop-WinCareAppProcess -ProcessNames $ProcessNames); [void](Register-WinCareAppx -Name $target) }
    } elseif ($c -eq '2') {
        if (Confirm-WinCareAction ("Reset $target ? Its local data will be deleted.")) { [void](Stop-WinCareAppProcess -ProcessNames $ProcessNames); [void](Reset-WinCareAppx -Name $target) }
    }
}

# ---------------------------------------------------------------------------
# Windows Settings
# ---------------------------------------------------------------------------

function Get-WinCareSettingsPolicy {
    # Group Policy / registry settings that hide Settings pages or block Settings entirely.
    $rows = @()
    foreach ($hive in @('HKLM', 'HKCU')) {
        $path = $hive + ':\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
        try {
            $p = Get-ItemProperty -Path $path -ErrorAction Stop
            if ($p.PSObject.Properties['NoControlPanel'] -and [int]$p.NoControlPanel -eq 1) {
                $rows += [pscustomobject]@{ Scope = $hive; Setting = 'NoControlPanel'; Value = 1; Effect = 'Settings and Control Panel are blocked; Settings closes immediately.' }
            }
            if ($p.PSObject.Properties['SettingsPageVisibility'] -and $p.SettingsPageVisibility) {
                $rows += [pscustomobject]@{ Scope = $hive; Setting = 'SettingsPageVisibility'; Value = $p.SettingsPageVisibility; Effect = 'Some Settings pages are hidden by policy.' }
            }
        } catch { }
    }
    return @($rows)
}

function Test-WinCareSettingsLaunch {
    # Closes Settings, opens it, and measures whether SystemSettings.exe starts and stays alive.
    param([int]$TimeoutSeconds = 20)
    $session = (Get-Process -Id $PID).SessionId
    [void](Stop-WinCareAppProcess -ProcessNames @('SystemSettings'))
    $t0 = Get-Date
    Start-Process -FilePath 'ms-settings:'
    $proc = $null
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSeconds) {
        $proc = Get-Process -Name SystemSettings -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session } | Select-Object -First 1
        if ($proc) { break }
        Start-Sleep -Milliseconds 250
    }
    $startSec = $null
    if ($proc) { $startSec = [Math]::Round(((Get-Date) - $t0).TotalSeconds, 1) }
    Start-Sleep -Seconds 6
    $alive = @(Get-Process -Name SystemSettings -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    $responding = $null
    if ($alive.Count -gt 0) { try { $responding = $alive[0].Responding } catch { } }
    $crash = @(Get-WinCareCrashHistory -Days 1 -OnlyNames 'SystemSettings.exe' | Where-Object { $_.Time -ge $t0.AddSeconds(-2) })
    # Healthy = Settings starts, stays open and logs no crash/hang. A slow start alone is NOT a
    # failure: the first launch after a reset/re-register rebuilds the app cache, and a PC on an
    # HDD or under memory pressure is slow for every modern app.
    $healthy = $false
    $verdict = 'OK'
    $reason = ''
    if (-not $proc) { $verdict = 'Did not start'; $reason = ('SystemSettings.exe did not appear within {0} s.' -f $TimeoutSeconds) }
    elseif ($alive.Count -eq 0) { $verdict = 'Started then closed'; $reason = 'Settings opened and closed by itself within 6 s (typical crash on start).' }
    elseif ($responding -eq $false) { $verdict = 'Not responding'; $reason = 'Settings is open but Windows reports its window as not responding.' }
    else {
        $healthy = $true
        if ($startSec -gt 5) { $verdict = 'OK (slow start)'; $reason = ('Settings works but took {0} s to start. Slow, not broken.' -f $startSec) }
    }
    if ($crash.Count -gt 0) {
        $healthy = $false
        $verdict += ' (crash/hang logged)'
        $reason = ($reason + ' A crash/hang of SystemSettings.exe was logged during the test.').Trim()
    }
    return [pscustomobject]@{
        TestedAt          = $t0
        ProcessStartedSec = $startSec
        AliveAfter6s      = ($alive.Count -gt 0)
        Responding        = $responding
        CrashEvents       = $crash
        Healthy           = $healthy
        Verdict           = $verdict
        Reason            = $reason
    }
}

function Get-WinCareSettingsDiagnosis {
    param([switch]$LaunchTest)
    $pk = Get-WinCareAppxPackage -Name $script:SettingsPackage
    $health = $null
    if ($pk.Count -gt 0) { $health = Get-WinCareAppxHealth -Package $pk[0] }
    $crashes = @(Get-WinCareCrashHistory -Days 30 -OnlyNames 'SystemSettings.exe')
    $deploy = @(Get-WinCareAppxDeploymentErrors -Days 7 -Match 'ImmersiveControlPanel')
    $policy = Get-WinCareSettingsPolicy
    $mem = Get-WinCareMemoryStatus
    $disk = Get-WinCareDiskStatus
    $sysVol = $disk.Volumes | Where-Object { $_.Drive -eq $env:SystemDrive } | Select-Object -First 1
    $launch = $null
    if ($LaunchTest) { $launch = Test-WinCareSettingsLaunch }

    $f = @()
    if (-not $health) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Settings' -Message 'The Settings package (windows.immersivecontrolpanel) is not registered for this user.' `
            -Recommendation 'Run the system repair sequence (DISM RestoreHealth + SFC), then re-register Settings.'
    } elseif (-not $health.Healthy) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Settings' -Message ('Settings package problem: ' + $health.Issues) `
            -Recommendation 'Missing files in SystemApps are repaired by DISM RestoreHealth + SFC, not by re-registration alone.'
    }
    foreach ($p in $policy) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings policy' -Message ('{0}\{1} = {2}: {3}' -f $p.Scope, $p.Setting, $p.Value, $p.Effect) `
            -Recommendation 'This is a deliberate policy (often set by IT or "tweak" tools). WinCare does not change it automatically.'
    }
    $c = @($crashes | Where-Object { $_.Type -eq 'Crash' })
    $h = @($crashes | Where-Object { $_.Type -eq 'Hang' })
    if ($c.Count -gt 0) {
        $mods = ($c | Where-Object { $_.FaultModule } | Group-Object FaultModule | Sort-Object Count -Descending | Select-Object -First 3 | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count }) -join ', '
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings' -Message ('SystemSettings.exe crashed {0} time(s) in 30 days. Fault modules: {1}' -f $c.Count, $mods) `
            -Recommendation 'Fault in a Windows DLL -> system file repair. Fault in a third-party DLL -> update/remove that software.'
    }
    if ($h.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings' -Message ('SystemSettings.exe stopped responding {0} time(s) in 30 days.' -f $h.Count)
    }
    if ($deploy.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings' -Message ('{0} AppX deployment error(s) mention ImmersiveControlPanel in 7 days.' -f $deploy.Count)
    }
    if ($mem.UsedPercent -ge 85) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings lag' -Message ('RAM usage is {0}%; Settings is a modern app and slows down under memory pressure.' -f $mem.UsedPercent)
    }
    if ($sysVol -and $sysVol.FreePercent -lt 10) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings lag' -Message ('System drive has only {0}% free.' -f $sysVol.FreePercent)
    }
    if (@($disk.PhysicalDisks | Where-Object { $_.MediaType -eq 'HDD' }).Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Settings lag' -Message 'Windows runs from a mechanical HDD: slow app launch (including Settings) is expected.'
    }
    if ($launch -and -not $launch.Healthy) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Settings launch test' -Message ('Launch test: {0}. {1}' -f $launch.Verdict, $launch.Reason)
    } elseif ($launch -and $launch.Verdict -ne 'OK') {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Settings launch test' -Message $launch.Reason `
            -Recommendation 'Slowness is usually RAM, disk (HDD) or background load: see System Overview and Process Monitor.'
    }
    return [pscustomobject]@{
        Meta        = (Get-WinCareReportMeta)
        Package     = $health
        Crashes30d  = $crashes
        DeployErrors = $deploy
        Policies    = $policy
        LaunchTest  = $launch
        Findings    = $f
    }
}

function Repair-WinCareWindowsSettings {
    param([switch]$Preview)
    Write-WCTitle 'REPAIR WINDOWS SETTINGS'
    Write-WCInfo 'Step 1: diagnosis (includes a launch test that closes and reopens Settings)...'
    $d = Get-WinCareSettingsDiagnosis -LaunchTest:(-not $Preview)
    Write-WCFindings -Findings $d.Findings
    if ($d.LaunchTest) { Write-WCKeyValue 'Launch test' ('{0} (process after {1}s)' -f $d.LaunchTest.Verdict, $d.LaunchTest.ProcessStartedSec) }

    $plan = @(
        '1. Close Settings (SystemSettings.exe) in your session',
        '2. Reset the Settings app (clears its local app data only; your Windows settings are NOT reset)',
        '3. Re-register the Settings package from its manifest',
        '4. Launch test again and compare',
        '5. If still failing or files are missing: run the system repair sequence (DISM RestoreHealth + SFC)'
    )
    Write-WCSection 'Repair plan'
    foreach ($p in $plan) { Write-Host (' ' + $p) }
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }

    if ($d.Package -and (Confirm-WinCareAction 'Run steps 1-4 now?')) {
        [void](Stop-WinCareAppProcess -ProcessNames @('SystemSettings'))
        [void](Reset-WinCareAppx -Name $script:SettingsPackage)
        [void](Register-WinCareAppx -Name $script:SettingsPackage)
        Write-WCInfo 'Testing Settings launch...'
        $after = Test-WinCareSettingsLaunch
        Write-WCSection 'Result'
        Write-WCKeyValue 'Before' $(if ($d.LaunchTest) { '{0} (process after {1}s)' -f $d.LaunchTest.Verdict, $d.LaunchTest.ProcessStartedSec } else { 'n/a' })
        $ac = [ConsoleColor]::Green
        if (-not $after.Healthy) { $ac = [ConsoleColor]::Yellow }
        Write-WCKeyValue 'After' ('{0} (process after {1}s)' -f $after.Verdict, $after.ProcessStartedSec) $ac
        if ($after.Reason) { Write-WCKeyValue 'Explanation' $after.Reason }
        $res = 'Success'
        if (-not $after.Healthy) { $res = 'Partial' }
        Add-WinCareRepairHistory -Action 'Repair Windows Settings' -Target $script:SettingsPackage -Result $res -Detail ('Launch after repair: {0}. {1}' -f $after.Verdict, $after.Reason)
        if ($after.Healthy) {
            Write-WCOk 'Settings starts and stays open. Open it yourself and check the pages that were failing.'
            if ($after.Verdict -ne 'OK') { Write-WCInfo 'It is slow but working: check RAM/disk load (main menu [1] and [3]).' }
        } else {
            Write-WCWarn 'Settings is still not healthy. Next step: Windows System Repair [9] > [2] Recommended repair sequence (needs Administrator), restart, then run this repair again.'
        }
    } elseif (-not $d.Package) {
        Write-WCWarn 'Settings is not registered at all: run Windows System Repair > Recommended repair sequence first.'
    }
}

# ---------------------------------------------------------------------------
# Microsoft Teams
# ---------------------------------------------------------------------------

function Get-WinCareTeamsInfo {
    $newPk = Get-WinCareAppxPackage -Name $script:TeamsPackage
    $newCache = Join-Path $env:LOCALAPPDATA 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams'
    $classicExe = Join-Path $env:LOCALAPPDATA 'Microsoft\Teams\current\Teams.exe'
    $classicCache = Join-Path $env:APPDATA 'Microsoft\Teams'
    $size = {
        param($p)
        if (-not (Test-Path -LiteralPath $p)) { return 0 }
        $s = (Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $s) { return 0 }
        return [double]$s
    }
    return [pscustomobject]@{
        NewTeamsInstalled  = ($newPk.Count -gt 0)
        NewTeamsVersion    = $(if ($newPk.Count -gt 0) { [string]$newPk[0].Version } else { $null })
        NewTeamsHealthy    = $(if ($newPk.Count -gt 0) { (Get-WinCareAppxHealth -Package $newPk[0]).Healthy } else { $null })
        NewCachePath       = $newCache
        NewCacheBytes      = (& $size $newCache)
        ClassicInstalled   = (Test-Path -LiteralPath $classicExe)
        ClassicCachePath   = $classicCache
        ClassicCacheBytes  = (& $size $classicCache)
        Running            = @(Get-Process -Name 'ms-teams', 'Teams' -ErrorAction SilentlyContinue | ForEach-Object { '{0}({1})' -f $_.ProcessName, $_.Id })
        Crashes30d         = @(Get-WinCareCrashHistory -Days 30 -OnlyNames 'ms-teams.exe', 'Teams.exe')
    }
}

function Clear-WinCareTeamsCache {
    param([switch]$Preview)
    $i = Get-WinCareTeamsInfo
    Write-WCSection 'Microsoft Teams'
    Write-WCKeyValue 'New Teams' $(if ($i.NewTeamsInstalled) { 'Installed ' + $i.NewTeamsVersion } else { 'Not installed' })
    Write-WCKeyValue 'New Teams cache' (Format-WCBytes $i.NewCacheBytes)
    Write-WCKeyValue 'Classic Teams' $(if ($i.ClassicInstalled) { 'Installed (retired by Microsoft)' } else { 'Not installed' })
    Write-WCKeyValue 'Classic cache' (Format-WCBytes $i.ClassicCacheBytes)
    Write-WCKeyValue 'Crashes/hangs (30 days)' $i.Crashes30d.Count
    if ($i.NewCacheBytes -eq 0 -and $i.ClassicCacheBytes -eq 0) { Write-WCOk 'No Teams cache found.'; return }

    Write-WCWarn 'Teams will be closed. You may need to sign in again. Chats and files are stored in the cloud and are not affected.'
    Write-WCInfo 'Custom meeting backgrounds (Backgrounds folder) are kept.'
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }
    if (-not (Confirm-WinCareAction 'Close Teams and clear its cache?')) { return }

    [void](Stop-WinCareAppProcess -ProcessNames @('ms-teams', 'Teams'))
    $deleted = 0; $failed = 0
    foreach ($root in @($i.NewCachePath, $i.ClassicCachePath)) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($item in @(Get-ChildItem -LiteralPath $root -Force -ErrorAction SilentlyContinue)) {
            if ($item.Name -eq 'Backgrounds') { continue }
            try { Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop; $deleted++ } catch { $failed++ }
        }
    }
    $res = 'Success'
    if ($failed -gt 0) { $res = 'Partial' }
    Add-WinCareRepairHistory -Action 'Clear Teams cache' -Target 'Teams' -Result $res -Detail ('{0} items removed, {1} locked' -f $deleted, $failed)
    Write-WCOk ('Removed {0} cache item(s).' -f $deleted)
    if ($failed -gt 0) { Write-WCWarn ('{0} item(s) were locked; close Teams fully (tray icon) and run again.' -f $failed) }
    Write-WCInfo 'Start Teams again; the first start rebuilds the cache and is slower.'
}

function Repair-WinCareTeams {
    param([switch]$Preview)
    $i = Get-WinCareTeamsInfo
    if (-not $i.NewTeamsInstalled) {
        if ($i.ClassicInstalled) { Write-WCWarn 'Only classic Teams is installed. Microsoft retired it; install the new Teams from https://aka.ms/teamsdownload. Clearing the classic cache is still available.' }
        else { Write-WCWarn 'New Teams (MSTeams) is not installed for this user.' }
        return
    }
    Write-WCInfo ('New Teams {0}, package healthy: {1}, crashes/hangs (30 days): {2}' -f $i.NewTeamsVersion, $i.NewTeamsHealthy, $i.Crashes30d.Count)
    Write-WCInfo 'Order: 1) clear cache  2) reset app (signs you out)  3) re-register.'
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }
    Write-Host ' [1] Clear cache (least invasive)'
    Write-Host ' [2] Reset Teams app (deletes local Teams data and sign-in)'
    Write-Host ' [3] Re-register Teams package'
    Write-Host ' [0] Cancel'
    switch (Read-WinCareChoice) {
        '1' { Clear-WinCareTeamsCache }
        '2' { if (Confirm-WinCareAction 'Reset the Teams app?') { [void](Stop-WinCareAppProcess -ProcessNames @('ms-teams')); [void](Reset-WinCareAppx -Name $script:TeamsPackage) } }
        '3' { if (Confirm-WinCareAction 'Re-register Teams?') { [void](Stop-WinCareAppProcess -ProcessNames @('ms-teams')); [void](Register-WinCareAppx -Name $script:TeamsPackage) } }
    }
}

# ---------------------------------------------------------------------------
# Microsoft Store
# ---------------------------------------------------------------------------

function Get-WinCareStoreDiagnosis {
    $pk = Get-WinCareAppxPackage -Name $script:StorePackage
    $svc = @(Get-CimInstance -ClassName Win32_Service -Filter "Name='AppXSvc' OR Name='ClipSVC' OR Name='InstallService' OR Name='wuauserv' OR Name='BITS'" |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; State = $_.State; StartMode = $_.StartMode } })
    $f = @()
    if ($pk.Count -eq 0) { $f += New-WinCareFinding -Severity 'Critical' -Area 'Store' -Message 'Microsoft Store is not registered for this user.' }
    else {
        $h = Get-WinCareAppxHealth -Package $pk[0]
        if (-not $h.Healthy) { $f += New-WinCareFinding -Severity 'Critical' -Area 'Store' -Message ('Store package problem: ' + $h.Issues) }
    }
    foreach ($s in ($svc | Where-Object { $_.StartMode -eq 'Disabled' })) {
        $f += New-WinCareFinding -Severity 'Critical' -Area 'Store' -Message ('Service {0} is Disabled; Store downloads and app updates depend on it.' -f $s.Name) `
            -Recommendation 'Phase 4 restore can return it to its default. Usually disabled by "debloat" tools.'
    }
    return [pscustomobject]@{ Package = $(if ($pk.Count -gt 0) { Get-WinCareAppxHealth -Package $pk[0] } else { $null }); Services = $svc; Findings = $f }
}

function Repair-WinCareStore {
    param([switch]$Preview)
    $d = Get-WinCareStoreDiagnosis
    $d.Services | Format-Table Name, State, StartMode -AutoSize | Out-String | Out-Host
    Write-WCFindings -Findings $d.Findings
    Write-WCInfo 'Order: 1) wsreset (clears Store cache, keeps apps)  2) re-register Store  3) reset Store app.'
    if ($Preview) { Write-WCInfo 'Preview only (-WhatIf): nothing was changed.'; return }
    Write-Host ' [1] Clear Store cache (wsreset)'
    Write-Host ' [2] Re-register Microsoft Store'
    Write-Host ' [3] Reset Microsoft Store app'
    Write-Host ' [0] Cancel'
    switch (Read-WinCareChoice) {
        '1' {
            if (Confirm-WinCareAction 'Run wsreset? The Store opens when it finishes.') {
                [void](Stop-WinCareAppProcess -ProcessNames @('WinStore.App'))
                $p = Start-Process -FilePath (Join-Path $env:windir 'System32\wsreset.exe') -PassThru -Wait
                $r = 'Success'
                if ($p.ExitCode -ne 0) { $r = 'Failed' }
                Add-WinCareRepairHistory -Action 'wsreset' -Target 'Microsoft Store' -Result $r -Detail ('Exit code ' + $p.ExitCode)
                Write-WCOk ('wsreset finished (exit code {0}).' -f $p.ExitCode)
            }
        }
        '2' { if (Confirm-WinCareAction 'Re-register Microsoft Store?') { [void](Stop-WinCareAppProcess -ProcessNames @('WinStore.App')); [void](Register-WinCareAppx -Name $script:StorePackage) } }
        '3' { if (Confirm-WinCareAction 'Reset Microsoft Store app?') { [void](Stop-WinCareAppProcess -ProcessNames @('WinStore.App')); [void](Reset-WinCareAppx -Name $script:StorePackage) } }
    }
}

# ---------------------------------------------------------------------------
# Report and menu
# ---------------------------------------------------------------------------

function Get-WinCareAppReport {
    $scan = Get-WinCareAppxScan
    $settings = Get-WinCareSettingsDiagnosis
    $store = Get-WinCareStoreDiagnosis
    $teams = Get-WinCareTeamsInfo
    $bad = @($scan | Where-Object { -not $_.Healthy })
    $f = @($settings.Findings) + @($store.Findings)
    if ($bad.Count -gt 0) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'AppX' -Message ('{0} package(s) have problems: {1}' -f $bad.Count, (($bad | Select-Object -First 8 | ForEach-Object { $_.Name }) -join ', ')) `
            -Recommendation 'Re-register them from Windows Apps > Repair any app; missing files need DISM/SFC.'
    }
    if ($teams.Crashes30d.Count -ge 3) {
        $f += New-WinCareFinding -Severity 'Warning' -Area 'Teams' -Message ('Teams crashed or hung {0} time(s) in 30 days.' -f $teams.Crashes30d.Count) -Recommendation 'Clear the Teams cache first.'
    }
    return [pscustomobject]@{
        Meta             = (Get-WinCareReportMeta)
        PackageCount     = $scan.Count
        ProblemPackages  = $bad
        Settings         = $settings
        Store            = $store
        Teams            = $teams
        DeployErrors7d   = @(Get-WinCareAppxDeploymentErrors -Days 7)
        Findings         = $f
        Packages         = $scan
    }
}

function Show-WinCareAppsMenu {
    while ($true) {
        Clear-Host
        Write-WCTitle 'WINDOWS APPS & APPX REPAIR'
        Write-Host ' [1] Scan AppX Packages'
        Write-Host ' [2] Repair Windows Settings'
        Write-Host ' [3] Repair Microsoft Teams'
        Write-Host ' [4] Clear Teams Cache'
        Write-Host ' [5] Repair Microsoft Store'
        Write-Host ' [6] Inspect App Registration'
        Write-Host ' [7] Generate App Diagnostic Report'
        Write-Host ' [8] Repair any app (Calculator, Photos, Notepad, ...)'
        Write-Host ' [9] Diagnose Windows Settings only (no changes)'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        switch ($c) {
            '1' {
                $s = Get-WinCareAppxScan
                $bad = @($s | Where-Object { -not $_.Healthy })
                Write-WCKeyValue 'Packages (this user)' $s.Count
                Write-WCKeyValue 'Frameworks' @($s | Where-Object { $_.IsFramework }).Count
                $bc = [ConsoleColor]::Green
                if ($bad.Count -gt 0) { $bc = [ConsoleColor]::Red }
                Write-WCKeyValue 'With problems' $bad.Count $bc
                if ($bad.Count -gt 0) { $bad | Format-Table Name, Version, Status, Issues -AutoSize | Out-String -Width 220 | Out-Host }
                Write-WCSection 'Deployment errors (7 days)'
                Show-WinCareAppxDeploymentSummary
                Wait-WinCareKey
            }
            '2' { Repair-WinCareWindowsSettings; Wait-WinCareKey }
            '3' { Repair-WinCareTeams; Wait-WinCareKey }
            '4' { Clear-WinCareTeamsCache; Wait-WinCareKey }
            '5' { Repair-WinCareStore; Wait-WinCareKey }
            '6' {
                $n = Read-Host ' Package name or part of it (e.g. Photos, Calculator, windows.immersivecontrolpanel)'
                if ($n) { Show-WinCareAppRegistration -Name $n.Trim() }
                Wait-WinCareKey
            }
            '7' {
                Write-WCInfo 'Collecting app diagnostics...'
                $r = Get-WinCareAppReport
                Write-WCFindings -Findings $r.Findings
                Write-WCOk ('Report saved: ' + (Export-WinCareJson -Name 'apps' -Data $r))
                Wait-WinCareKey
            }
            '8' {
                $n = Read-Host ' App package name (e.g. Microsoft.WindowsCalculator, Microsoft.Windows.Photos, Microsoft.WindowsNotepad)'
                if ($n) { Repair-WinCareAppByName -Name $n.Trim() }
                Wait-WinCareKey
            }
            '9' {
                $t = Read-Host ' Include launch test? It closes and reopens Settings (y/N)'
                $d = Get-WinCareSettingsDiagnosis -LaunchTest:($t -eq 'y' -or $t -eq 'Y')
                if ($d.Package) { Write-WCKeyValue 'Package' ('{0} {1}' -f $d.Package.Status, $d.Package.Version) }
                if ($d.LaunchTest) { Write-WCKeyValue 'Launch test' ('{0} (process after {1}s)' -f $d.LaunchTest.Verdict, $d.LaunchTest.ProcessStartedSec) }
                Write-WCFindings -Findings $d.Findings
                Wait-WinCareKey
            }
            '0' { return }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
