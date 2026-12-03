# Phase 4 tests. Read-only: no service, startup entry or scheduled task is changed.
# The backup round-trip writes one test file to backups\ and deletes it again.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
foreach ($m in @('TaskHost', 'Apps', 'Repair', 'Optimizer')) {
    Import-Module (Join-Path (Join-Path $TestRoot 'modules') ($m + '.psm1')) -Force -DisableNameChecking
}

Write-Host 'Optimizer (Phase 4)' -ForegroundColor Cyan

Invoke-TestStep 'Profile configuration' {
    $cfg = Get-WinCareConfig -Name 'optimization-profiles'
    $known = @('none', 'ssdOnly', 'noPrinters', 'noFaxPrinter', 'noBluetoothAdapter', 'noBiometricDevice', 'noTouchOrPen', 'noSensors', 'noXboxApps', 'notDomainManaged', 'userOptIn')
    foreach ($p in @('Safe', 'Balanced', 'Aggressive')) {
        Assert-True ($null -ne $cfg.profiles.$p) ('profile {0} exists' -f $p)
        foreach ($c in @($cfg.profiles.$p.candidates)) {
            Assert-True ($known -contains $c.evidenceCheck) ('{0}/{1} has a known evidence check' -f $p, $c.name)
            $prot = Test-WinCareServiceProtected -Name $c.name -DisplayName ''
            Assert-True (-not $prot.Protected) ('{0}/{1} is not a protected service' -f $p, $c.name)
        }
    }
    Assert-True (-not $cfg.profiles.Safe.changeServices) 'Safe profile does not change services'
    Assert-True ([bool]$cfg.profiles.Aggressive.requireRestorePoint) 'Aggressive profile requires a restore point'
    foreach ($k in @($cfg.startupKnownOptional) + @($cfg.startupKeepPatterns | ForEach-Object { [pscustomobject]@{ pattern = $_ } })) {
        $ok = $true
        try { [void]('x' -match $k.pattern) } catch { $ok = $false }
        Assert-True $ok ('startup pattern is a valid regex: ' + $k.pattern)
    }
}

Invoke-TestStep 'Command path parsing' {
    Assert-True ((Get-WinCareCommandPath -Command '"C:\Program Files\App\app.exe" /min') -eq 'C:\Program Files\App\app.exe') 'quoted path'
    Assert-True ((Get-WinCareCommandPath -Command 'C:\Program Files\App X\app.exe --tray') -eq 'C:\Program Files\App X\app.exe') 'unquoted path with spaces'
}

Invoke-TestStep 'Evidence checks' {
    foreach ($c in @('none', 'ssdOnly', 'noPrinters', 'noBluetoothAdapter', 'noTouchOrPen', 'notDomainManaged', 'userOptIn')) {
        $e = Get-WinCareEvidence -Check $c
        Assert-True ($null -ne $e -and $e.Detail) ('evidence {0}: {1}' -f $c, $e.Detail)
    }
    Assert-True (-not (Get-WinCareEvidence -Check 'userOptIn').Pass) 'userOptIn never passes automatically'
}

Invoke-TestStep 'Service candidates' {
    $rows = @(Get-WinCareServiceCandidates -ProfileName Aggressive)
    Assert-True ($rows.Count -gt 0) ('{0} Aggressive candidates evaluated' -f $rows.Count)
    Assert-True (@($rows | Where-Object { $_.Decision -notin 'Change', 'Skip', 'OptIn' }).Count -eq 0) 'every candidate has a decision'
    Assert-True (@($rows | Where-Object { $_.Decision -eq 'Skip' -and -not $_.Reason }).Count -eq 0) 'every skip has a reason'
    Assert-True (@(Get-WinCareServiceCandidates -ProfileName Safe).Count -eq 0) 'Safe profile has no service candidates'
}

Invoke-TestStep 'Startup items' {
    $items = @(Get-WinCareStartupItems)
    Assert-True $true ('{0} startup entries read' -f $items.Count)
    Assert-True (@($items | Where-Object { $_.Recommendation -notin 'Keep', 'Disable', 'Review' }).Count -eq 0) 'every entry has a recommendation'
}

Invoke-TestStep 'Scheduled task inventory' {
    $t = @(Get-WinCareScheduledTaskInventory)
    Assert-True $true ('{0} app/optional tasks read' -f $t.Count)
    Assert-True (@($t | Where-Object { $_.TaskPath.StartsWith('\Microsoft\') -and $_.Category -ne 'Optional Microsoft' }).Count -eq 0) 'no Windows system task is offered except the configured ones'
}

Invoke-TestStep 'Temp inventory' {
    $inv = @(Get-WinCareTempInventory)
    Assert-True ($inv.Count -ge 1) 'temp targets found'
}

Invoke-TestStep 'Backup round-trip' {
    $b = New-WinCareBackup -Action 'Test-Optimizer round-trip'
    $i = Add-WinCareBackupItem -Backup $b -Item ([pscustomobject]@{ Kind = 'Service'; Name = 'WinCareTest'; OriginalStartMode = 'Manual'; OriginalState = 'Stopped'; NewStartMode = 'Disabled'; Stopped = $false })
    $i.Applied = $true
    Save-WinCareBackup -Backup $b
    $r = Get-WinCareBackup -BackupId $b.BackupId
    Assert-True ($r -and @($r.Items).Count -eq 1 -and $r.Items[0].Applied) 'backup is written and read back'
    Assert-True (@(Get-WinCareBackups | Where-Object { $_.BackupId -eq $b.BackupId }).Count -eq 1) 'backup is listed'
    Remove-Item -LiteralPath (Join-Path (Join-Path $TestRoot 'backups') ($b.BackupId + '.json')) -Force
}

Complete-Tests -Suite 'Test-Optimizer'
