# WinCare Ultimate - Services.psm1
# Service inventory, dependency mapping, svchost host mapping and protection classification.
# Read-only inventory. Service changes (stop/disable/restore, profiles) live in Optimizer.psm1 and are
# called from this menu at run time (all modules are loaded by WinCare.ps1).

Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'Process.psm1') -DisableNameChecking

$script:ProtectionIndex = $null

function Get-WinCareProtectionIndex {
    if ($script:ProtectionIndex) { return $script:ProtectionIndex }
    $cfg = Get-WinCareConfig -Name 'service-protection'
    $names = @{}
    foreach ($group in $cfg.protected.PSObject.Properties) {
        foreach ($n in $group.Value) { $names[$n.ToLower()] = $group.Name }
    }
    $script:ProtectionIndex = [pscustomobject]@{
        Names    = $names
        Patterns = @($cfg.protectNamePatterns)
    }
    return $script:ProtectionIndex
}

function Get-WinCareServiceBaseName {
    # Per-user services are named like cbdhsvc_4f2a1 ; strip the per-session suffix.
    param([string]$Name)
    return ($Name -replace '_[0-9a-fA-F]{4,}$', '')
}

function Test-WinCareServiceProtected {
    param([string]$Name, [string]$DisplayName)
    $idx = Get-WinCareProtectionIndex
    $base = (Get-WinCareServiceBaseName $Name).ToLower()
    if ($idx.Names.ContainsKey($base)) {
        return [pscustomobject]@{ Protected = $true; Reason = ('Protected group: ' + $idx.Names[$base]) }
    }
    foreach ($pat in $idx.Patterns) {
        if ($Name -match $pat -or $DisplayName -match $pat) {
            return [pscustomobject]@{ Protected = $true; Reason = ('Matches protection pattern: ' + $pat) }
        }
    }
    return [pscustomobject]@{ Protected = $false; Reason = '' }
}

function Get-WinCareServiceInventory {
    Write-WCProgress -Activity 'Service scan' -Status 'Querying Service Control Manager' -Percent 10
    $cim = @(Get-CimInstance -ClassName Win32_Service)

    Write-WCProgress -Activity 'Service scan' -Status 'Reading dependencies' -Percent 40
    $deps = @{}
    foreach ($s in @(Get-Service -ErrorAction SilentlyContinue)) {
        $on = @(); $by = @()
        try { $on = @($s.ServicesDependedOn | ForEach-Object { $_.Name }) } catch { }
        try { $by = @($s.DependentServices  | ForEach-Object { $_.Name }) } catch { }
        $deps[$s.Name] = @{ On = $on; By = $by }
    }

    Write-WCProgress -Activity 'Service scan' -Status 'Mapping host processes' -Percent 70
    $procById = @{}
    foreach ($p in (Get-Process)) { $procById[$p.Id] = $p }
    $sharedCount = @{}
    foreach ($s in $cim) {
        if ($s.ProcessId -gt 0) {
            if ($sharedCount.ContainsKey($s.ProcessId)) { $sharedCount[$s.ProcessId]++ } else { $sharedCount[$s.ProcessId] = 1 }
        }
    }
    $windir = $env:windir

    $rows = foreach ($s in $cim) {
        $path = [string]$s.PathName
        $hostType = 'Own process'
        $group = $null
        if ($path -match 'svchost\.exe') {
            $hostType = 'svchost'
            if ($path -match '-k\s+(\S+)') { $group = $Matches[1] }
        }
        $startType = [string]$s.StartMode
        if ($startType -eq 'Auto' -and $s.DelayedAutoStart) { $startType = 'Auto (Delayed)' }

        $wsMB = $null; $cpuSec = $null
        if ($s.ProcessId -gt 0 -and $procById.ContainsKey([int]$s.ProcessId)) {
            $hp = $procById[[int]$s.ProcessId]
            $wsMB = [Math]::Round($hp.WorkingSet64 / 1MB, 1)
            $cpuSec = $hp.CPU
        }
        $shared = 0
        if ($s.ProcessId -gt 0) { $shared = $sharedCount[$s.ProcessId] }

        $prot = Test-WinCareServiceProtected -Name $s.Name -DisplayName $s.DisplayName
        $d = $deps[$s.Name]
        $dependsOn = @(); $dependents = @()
        if ($d) { $dependsOn = $d.On; $dependents = $d.By }

        $isWindows = $false
        if ($windir -and $path) { $isWindows = ($path.TrimStart('"') -like ($windir + '\*')) }

        [pscustomobject]@{
            Name             = $s.Name
            DisplayName      = $s.DisplayName
            Description      = $s.Description
            Status           = $s.State
            StartType        = $startType
            Account          = $s.StartName
            ProcessId        = [int]$s.ProcessId
            HostType         = $hostType
            SvchostGroup     = $group
            ServicesInHost   = $shared
            HostWorkingSetMB = $wsMB
            HostCpuSeconds   = $cpuSec
            DependsOn        = $dependsOn
            Dependents       = $dependents
            ExitCode         = [int]$s.ExitCode
            IsWindowsBinary  = $isWindows
            Protected        = $prot.Protected
            ProtectionReason = $prot.Reason
            PathName         = $path
        }
    }
    Complete-WCProgress -Activity 'Service scan'
    Write-WinCareLog -Message ('Service inventory collected: {0} services.' -f @($rows).Count)
    return @($rows)
}

function Get-WinCareSvchostMap {
    # One row per svchost.exe instance. -WithCpu adds a 2-second CPU sample per host.
    param([object[]]$Inventory, [switch]$WithCpu)
    if (-not $Inventory) { $Inventory = Get-WinCareServiceInventory }
    $cpuById = @{}
    if ($WithCpu) {
        foreach ($p in (Get-WinCareProcessSample -SampleSeconds 2 | Where-Object { $_.Name -eq 'svchost' })) { $cpuById[[int]$p.Id] = $p.CpuPercent }
    }
    $hosts = $Inventory | Where-Object { $_.HostType -eq 'svchost' -and $_.ProcessId -gt 0 } | Group-Object ProcessId
    return @($hosts | ForEach-Object {
        $first = $_.Group[0]
        [pscustomobject]@{
            ProcessId    = [int]$_.Name
            Group        = $first.SvchostGroup
            ServiceCount = $_.Count
            CpuPercent   = $(if ($cpuById.ContainsKey([int]$_.Name)) { $cpuById[[int]$_.Name] } else { $null })
            WorkingSetMB = $first.HostWorkingSetMB
            CpuSeconds   = $first.HostCpuSeconds
            Services     = (($_.Group | ForEach-Object { $_.Name }) -join ', ')
        }
    } | Sort-Object WorkingSetMB -Descending)
}

function Get-WinCareFailedServices {
    # Automatic services that are stopped AND report a failure exit code.
    # Exit code 0 means a clean stop (normal for trigger-start services); 1077 means never started since boot.
    param([object[]]$Inventory)
    if (-not $Inventory) { $Inventory = Get-WinCareServiceInventory }
    return @($Inventory | Where-Object {
        $_.StartType -like 'Auto*' -and $_.Status -ne 'Running' -and $_.ExitCode -ne 0 -and $_.ExitCode -ne 1077
    })
}

function Get-WinCareServiceSummary {
    param([object[]]$Inventory)
    if (-not $Inventory) { $Inventory = Get-WinCareServiceInventory }
    $svchostPids = @($Inventory | Where-Object { $_.HostType -eq 'svchost' -and $_.ProcessId -gt 0 } | Select-Object -ExpandProperty ProcessId -Unique)
    return [pscustomobject]@{
        Total           = $Inventory.Count
        Running         = @($Inventory | Where-Object { $_.Status -eq 'Running' }).Count
        Stopped         = @($Inventory | Where-Object { $_.Status -eq 'Stopped' }).Count
        Automatic       = @($Inventory | Where-Object { $_.StartType -like 'Auto*' }).Count
        Manual          = @($Inventory | Where-Object { $_.StartType -eq 'Manual' }).Count
        Disabled        = @($Inventory | Where-Object { $_.StartType -eq 'Disabled' }).Count
        Protected       = @($Inventory | Where-Object { $_.Protected }).Count
        ThirdParty      = @($Inventory | Where-Object { -not $_.IsWindowsBinary }).Count
        SvchostHosts    = $svchostPids.Count
        FailedAutomatic = @(Get-WinCareFailedServices -Inventory $Inventory).Count
    }
}

function Get-WinCareServiceFindings {
    param([object[]]$Inventory)
    $f = @()
    foreach ($s in (Get-WinCareFailedServices -Inventory $Inventory)) {
        $sev = 'Warning'
        if ($s.Protected) { $sev = 'Critical' }
        $f += New-WinCareFinding -Severity $sev -Area ('Service ' + $s.Name) `
            -Message ('"{0}" is set to {1} but is {2} with exit code {3}.' -f $s.DisplayName, $s.StartType, $s.Status, $s.ExitCode) `
            -Recommendation 'Check System event log (Service Control Manager, IDs 7000/7009/7011/7031/7034).'
    }
    $third = @($Inventory | Where-Object { -not $_.IsWindowsBinary -and $_.Status -eq 'Running' })
    if ($third.Count -ge 15) {
        $f += New-WinCareFinding -Severity 'Info' -Area 'Services' -Message ('{0} third-party services are running.' -f $third.Count) `
            -Recommendation 'Review them in Services Manager > Third-party services; vendor updaters are common slowdown sources.'
    }
    return $f
}

function Show-WinCareServiceDetail {
    param([Parameter(Mandatory = $true)][string]$Name, [object[]]$Inventory)
    if (-not $Inventory) { $Inventory = Get-WinCareServiceInventory }
    $s = $Inventory | Where-Object { $_.Name -eq $Name -or $_.DisplayName -eq $Name } | Select-Object -First 1
    if (-not $s) {
        $like = @($Inventory | Where-Object { $_.Name -like "*$Name*" -or $_.DisplayName -like "*$Name*" })
        if ($like.Count -eq 0) { Write-WCWarn "Service '$Name' not found."; return }
        Write-WCInfo 'No exact match. Similar services:'
        $like | Select-Object -First 15 | Format-Table Name, DisplayName, Status, StartType -AutoSize | Out-String -Width 200 | Out-Host
        return
    }
    Write-WCTitle ('SERVICE: ' + $s.Name)
    Write-WCKeyValue 'Display name' $s.DisplayName
    Write-WCKeyValue 'Status' $s.Status
    Write-WCKeyValue 'Startup type' $s.StartType
    Write-WCKeyValue 'Account' $s.Account
    Write-WCKeyValue 'PID' $s.ProcessId
    $hostText = $s.HostType
    if ($s.SvchostGroup) { $hostText = 'svchost -k ' + $s.SvchostGroup }
    Write-WCKeyValue 'Host' $hostText
    if ($s.ProcessId -gt 0) {
        Write-WCKeyValue 'Services in same host' $s.ServicesInHost
        Write-WCKeyValue 'Host working set' ('{0} MB' -f $s.HostWorkingSetMB)
    }
    Write-WCKeyValue 'Windows binary' $s.IsWindowsBinary
    $pc = [ConsoleColor]::White
    if ($s.Protected) { $pc = [ConsoleColor]::Green }
    Write-WCKeyValue 'Protected' ('{0} {1}' -f $s.Protected, $s.ProtectionReason) $pc
    Write-WCKeyValue 'Depends on' ((@($s.DependsOn) -join ', '))
    Write-WCKeyValue 'Dependents' ((@($s.Dependents) -join ', '))
    Write-WCKeyValue 'Last exit code' $s.ExitCode
    Write-WCKeyValue 'Binary' $s.PathName
    Write-WCSection 'Description'
    Write-Host (' ' + $s.Description)
    if ($s.HostType -eq 'svchost' -and $s.ServicesInHost -gt 1) {
        Write-WCInfo 'Memory shown is for the whole shared svchost process, not this service alone.'
    }
}

function Get-WinCareServiceReport {
    $inv = Get-WinCareServiceInventory
    return [pscustomobject]@{
        Meta       = (Get-WinCareReportMeta)
        Summary    = (Get-WinCareServiceSummary -Inventory $inv)
        Findings   = @(Get-WinCareServiceFindings -Inventory $inv)
        SvchostMap = (Get-WinCareSvchostMap -Inventory $inv)
        Services   = $inv
    }
}

function Show-WinCareServicesMenu {
    $inv = $null
    while ($true) {
        Clear-Host
        Write-WCTitle 'WINDOWS SERVICES MANAGER'
        Write-Host ' [1] Scan all services (summary)'
        Write-Host ' [2] svchost.exe host mapping'
        Write-Host ' [3] Service detail (dependencies, host, protection)'
        Write-Host ' [4] Failed automatic services'
        Write-Host ' [5] Third-party services'
        Write-Host ' [6] Protected services'
        Write-Host ' [7] Export service report (JSON + CSV)'
        Write-Host ' [8] Unnecessary service candidates (evidence check, no changes)'
        Write-Host ' [9] Safe optimization'
        Write-Host ' [10] Balanced optimization'
        Write-Host ' [11] Aggressive optimization'
        Write-Host ' [12] Stop selected service'
        Write-Host ' [13] Set selected service to Manual'
        Write-Host ' [14] Disable selected service'
        Write-Host ' [15] Restore service configuration'
        Write-Host ' [R] Rescan'
        Write-Host ' [0] Back'
        $c = Read-WinCareChoice
        if ($c -eq '0') { return }
        if ($c -eq 'R' -or $c -eq 'r') { $inv = $null; continue }
        if (-not $inv -and $c -match '^[1-7]$') { $inv = Get-WinCareServiceInventory }
        switch ($c) {
            '1' {
                $sum = Get-WinCareServiceSummary -Inventory $inv
                Write-WCSection 'Summary'
                foreach ($p in $sum.PSObject.Properties) { Write-WCKeyValue $p.Name $p.Value }
                Write-WCSection 'Findings'
                Write-WCFindings -Findings @(Get-WinCareServiceFindings -Inventory $inv)
                Write-WCSection 'Running services by host memory (top 20)'
                $inv | Where-Object { $_.Status -eq 'Running' } | Sort-Object HostWorkingSetMB -Descending | Select-Object -First 20 |
                    Format-Table Name, StartType, ProcessId, HostType, ServicesInHost, HostWorkingSetMB, Protected -AutoSize | Out-String -Width 200 | Out-Host
                Wait-WinCareKey
            }
            '2' {
                Write-WCInfo 'Sampling svchost CPU for 2 seconds...'
                $map = Get-WinCareSvchostMap -Inventory $inv -WithCpu | Sort-Object CpuPercent, WorkingSetMB -Descending
                Write-WCInfo ('{0} svchost.exe processes host running services.' -f @($map).Count)
                $map | Format-Table ProcessId, Group, ServiceCount, CpuPercent, WorkingSetMB, Services -AutoSize -Wrap | Out-String -Width 220 | Out-Host
                Write-WCInfo 'A busy shared host: open [3] Service detail for each listed service to see which one is responsible.'
                Write-WCInfo 'WinCare never terminates a svchost.exe process. Problem services are handled individually.'
                Wait-WinCareKey
            }
            '3' {
                $n = Read-Host ' Service name or display name'
                if ($n) { Show-WinCareServiceDetail -Name $n.Trim() -Inventory $inv }
                Wait-WinCareKey
            }
            '4' {
                $failed = Get-WinCareFailedServices -Inventory $inv
                if ($failed.Count -eq 0) { Write-WCOk 'No automatic service is stopped with a failure exit code.' }
                else { $failed | Format-Table Name, DisplayName, StartType, Status, ExitCode, Protected -AutoSize | Out-String -Width 200 | Out-Host }
                Wait-WinCareKey
            }
            '5' {
                $inv | Where-Object { -not $_.IsWindowsBinary } | Sort-Object Status, Name |
                    Format-Table Name, DisplayName, Status, StartType, HostWorkingSetMB, Protected -AutoSize | Out-String -Width 200 | Out-Host
                Wait-WinCareKey
            }
            '6' {
                $inv | Where-Object { $_.Protected } | Sort-Object ProtectionReason, Name |
                    Format-Table Name, Status, StartType, ProtectionReason -AutoSize | Out-String -Width 200 | Out-Host
                Wait-WinCareKey
            }
            '7' {
                $r = [pscustomobject]@{
                    Meta       = (Get-WinCareReportMeta)
                    Summary    = (Get-WinCareServiceSummary -Inventory $inv)
                    Findings   = @(Get-WinCareServiceFindings -Inventory $inv)
                    SvchostMap = (Get-WinCareSvchostMap -Inventory $inv)
                    Services   = $inv
                }
                $json = Export-WinCareJson -Name 'services' -Data $r
                $flat = $inv | Select-Object Name, DisplayName, Status, StartType, Account, ProcessId, HostType, SvchostGroup, ServicesInHost, HostWorkingSetMB, ExitCode, IsWindowsBinary, Protected, ProtectionReason, @{ n = 'DependsOn'; e = { @($_.DependsOn) -join ';' } }, @{ n = 'Dependents'; e = { @($_.Dependents) -join ';' } }, PathName, Description
                $csv = Export-WinCareCsv -Name 'services' -Rows $flat
                Write-WCOk ('JSON: ' + $json)
                Write-WCOk ('CSV : ' + $csv)
                Wait-WinCareKey
            }
            '8' {
                foreach ($p in @('Balanced', 'Aggressive')) {
                    Write-WCSection ($p + ' profile candidates')
                    Get-WinCareServiceCandidates -ProfileName $p | Format-Table Name, Current, State, Decision, Reason -AutoSize -Wrap | Out-String -Width 220 | Out-Host
                }
                Write-WCInfo 'Decision Change = evidence check passed. Nothing was changed.'
                Wait-WinCareKey
            }
            '9'  { Invoke-WinCareOptimization -ProfileName Safe; $inv = $null; Wait-WinCareKey }
            '10' { Invoke-WinCareOptimization -ProfileName Balanced; $inv = $null; Wait-WinCareKey }
            '11' { Show-WinCareAggressiveMenu; $inv = $null }
            { $_ -in '12', '13', '14' } {
                $act = @{ '12' = 'Stop'; '13' = 'Manual'; '14' = 'Disable' }[$c]
                $n = Read-Host ' Service name'
                if ($n) { Invoke-WinCareServiceAction -Name $n.Trim() -Action $act; $inv = $null }
                Wait-WinCareKey
            }
            '15' { Show-WinCareRestoreMenu; $inv = $null }
            ''  { }
            default { Write-WCWarn 'Invalid option.'; Start-Sleep -Milliseconds 700 }
        }
    }
}

Export-ModuleMember -Function *-WinCare*
