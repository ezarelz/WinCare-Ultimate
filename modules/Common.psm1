# WinCare Ultimate - Common.psm1
# Shared state, configuration, logging, console output and helper functions.
# Compatible with Windows PowerShell 5.1 and PowerShell 7. ASCII only.

$script:WC = @{
    Root      = $null
    Version   = '0.0.0'
    Config    = $null
    ConfigSet = @{}
    LogFile   = $null
    SessionId = ([guid]::NewGuid().ToString().Substring(0, 8))
}

# ---------------------------------------------------------------------------
# Initialization and configuration
# ---------------------------------------------------------------------------

function Initialize-WinCare {
    param([Parameter(Mandatory = $true)][string]$Root)

    $script:WC.Root = $Root
    foreach ($dir in @('logs', 'reports', 'backups')) {
        $p = Join-Path $Root $dir
        if (-not (Test-Path -LiteralPath $p)) {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
    }
    $script:WC.LogFile = Join-Path (Join-Path $Root 'logs') ('WinCare-{0:yyyyMMdd}.log' -f (Get-Date))
    $script:WC.Config  = Get-WinCareConfig -Name 'config'
    if ($script:WC.Config -and $script:WC.Config.version) { $script:WC.Version = [string]$script:WC.Config.version }

    Write-WinCareLog -Message ('Session {0} started. PowerShell {1}. Admin={2}' -f $script:WC.SessionId, $PSVersionTable.PSVersion, (Test-WinCareAdmin))
}

function Get-WinCareRoot    { return $script:WC.Root }
function Get-WinCareVersion { return $script:WC.Version }

function Read-WinCareJson {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Configuration file not found: $Path" }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Get-WinCareConfig {
    # Returns a parsed config/<Name>.json, cached for the session.
    param([string]$Name = 'config')
    if ($script:WC.ConfigSet.ContainsKey($Name)) { return $script:WC.ConfigSet[$Name] }
    $path = Join-Path (Join-Path $script:WC.Root 'config') ($Name + '.json')
    $obj  = Read-WinCareJson -Path $path
    $script:WC.ConfigSet[$Name] = $obj
    return $obj
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

function Write-WinCareLog {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR', 'CHANGE')][string]$Level = 'INFO'
    )
    if (-not $script:WC.LogFile) { return }
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] [{2}] {3}' -f (Get-Date), $Level, $script:WC.SessionId, $Message
    try { Add-Content -LiteralPath $script:WC.LogFile -Value $line -Encoding UTF8 } catch { }
}

# ---------------------------------------------------------------------------
# Console output (Write-Host colors work in Windows Terminal, PowerShell and classic CMD)
# ---------------------------------------------------------------------------

function Write-WCLine {
    param([string]$Text = '', [ConsoleColor]$Color = [ConsoleColor]::Gray, [switch]$NoNewline)
    if ($NoNewline) { Write-Host $Text -ForegroundColor $Color -NoNewline }
    else            { Write-Host $Text -ForegroundColor $Color }
}

function Write-WCTitle {
    param([string]$Text)
    Write-Host ''
    Write-Host ('=' * 60) -ForegroundColor DarkCyan
    Write-Host (' ' + $Text) -ForegroundColor Cyan
    Write-Host ('=' * 60) -ForegroundColor DarkCyan
}

function Write-WCSection {
    param([string]$Text)
    Write-Host ''
    Write-Host ('-- ' + $Text + ' ' + ('-' * [Math]::Max(0, 54 - $Text.Length))) -ForegroundColor DarkCyan
}

function Write-WCInfo { param([string]$Text) Write-Host ('[i] ' + $Text) -ForegroundColor Gray }
function Write-WCOk   { param([string]$Text) Write-Host ('[OK] ' + $Text) -ForegroundColor Green }
function Write-WCWarn { param([string]$Text) Write-Host ('[!] ' + $Text) -ForegroundColor Yellow }
function Write-WCErr  { param([string]$Text) Write-Host ('[X] ' + $Text) -ForegroundColor Red }

function Write-WCKeyValue {
    param([string]$Key, [object]$Value, [ConsoleColor]$ValueColor = [ConsoleColor]::White, [int]$Width = 22)
    Write-Host (' ' + $Key.PadRight($Width) + ': ') -ForegroundColor DarkGray -NoNewline
    Write-Host ([string]$Value) -ForegroundColor $ValueColor
}

function Get-WCSeverityColor {
    param([string]$Severity)
    switch ($Severity) {
        'Critical' { return [ConsoleColor]::Red }
        'Warning'  { return [ConsoleColor]::Yellow }
        'Info'     { return [ConsoleColor]::Cyan }
        'OK'       { return [ConsoleColor]::Green }
        default    { return [ConsoleColor]::Gray }
    }
}

function Write-WCFindings {
    param([object[]]$Findings)
    if (-not $Findings -or $Findings.Count -eq 0) {
        Write-WCOk 'No issues detected in this area.'
        return
    }
    foreach ($f in $Findings) {
        $c = Get-WCSeverityColor -Severity $f.Severity
        Write-Host (' [{0}] {1}: {2}' -f $f.Severity.ToUpper(), $f.Area, $f.Message) -ForegroundColor $c
        if ($f.Recommendation) { Write-Host ('        -> ' + $f.Recommendation) -ForegroundColor DarkGray }
    }
}

function New-WinCareFinding {
    param(
        [ValidateSet('Critical', 'Warning', 'Info')][string]$Severity,
        [string]$Area,
        [string]$Message,
        [string]$Recommendation = ''
    )
    return [pscustomobject]@{
        Severity       = $Severity
        Area           = $Area
        Message        = $Message
        Recommendation = $Recommendation
    }
}

function Write-WCProgress {
    param([string]$Activity, [string]$Status = '', [int]$Percent = -1)
    if ($Percent -ge 0) { Write-Progress -Activity $Activity -Status $Status -PercentComplete $Percent }
    else                { Write-Progress -Activity $Activity -Status $Status }
}

function Complete-WCProgress { param([string]$Activity) Write-Progress -Activity $Activity -Completed }

# ---------------------------------------------------------------------------
# Interaction
# ---------------------------------------------------------------------------

function Read-WinCareChoice {
    param([string]$Prompt = ' Select an option')
    $v = Read-Host $Prompt
    if ($null -eq $v) { return '' }
    return $v.Trim()
}

function Wait-WinCareKey {
    Write-Host ''
    [void](Read-Host ' Press Enter to continue')
}

function Confirm-WinCareAction {
    # Requires the user to type YES for actions that change the system.
    param([string]$Message)
    Write-WCWarn $Message
    $answer = Read-Host ' Type YES (capital letters) to continue, anything else to cancel'
    $ok = ($answer -ceq 'YES')
    if (-not $ok -and $answer -and $answer.Trim() -ieq 'yes') {
        Write-WCWarn 'Cancelled: confirmation must be typed as YES in capital letters.'
    } elseif (-not $ok) {
        Write-WCInfo 'Cancelled. Nothing was changed.'
    }
    Write-WinCareLog -Level 'INFO' -Message ('Confirmation "{0}" -> {1}' -f $Message, $ok)
    return $ok
}

# ---------------------------------------------------------------------------
# Privileges
# ---------------------------------------------------------------------------

function Test-WinCareAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Assert-WinCareAdmin {
    # Prints guidance and returns $false when the current process is not elevated.
    param([string]$Action = 'This action')
    if (Test-WinCareAdmin) { return $true }
    Write-WCWarn ($Action + ' requires Administrator.')
    Write-WCInfo 'Use main menu [A] to relaunch WinCare as Administrator, or run WinCare.cmd from an elevated terminal.'
    return $false
}

function Add-WinCareRepairHistory {
    # Appends one record to logs/repair-history.jsonl (JSON Lines: one object per line).
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$Target = '',
        [ValidateSet('Success', 'Partial', 'Failed', 'Skipped', 'Info')][string]$Result = 'Info',
        [string]$Detail = ''
    )
    $file = Join-Path (Join-Path $script:WC.Root 'logs') 'repair-history.jsonl'
    $rec = [pscustomobject]@{
        Time    = (Get-Date).ToString('s')
        Session = $script:WC.SessionId
        Action  = $Action
        Target  = $Target
        Result  = $Result
        Detail  = $Detail
        Admin   = (Test-WinCareAdmin)
    }
    try { Add-Content -LiteralPath $file -Value ($rec | ConvertTo-Json -Compress -Depth 4) -Encoding UTF8 } catch { }
    Write-WinCareLog -Level 'CHANGE' -Message ('Repair {0} [{1}] -> {2}. {3}' -f $Action, $Target, $Result, $Detail)
}

function Get-WinCareRepairHistory {
    $file = Join-Path (Join-Path $script:WC.Root 'logs') 'repair-history.jsonl'
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    $rows = foreach ($line in (Get-Content -LiteralPath $file -Encoding UTF8)) {
        if ($line.Trim()) { try { $line | ConvertFrom-Json } catch { } }
    }
    return @($rows)
}

function Start-WinCareElevated {
    # Relaunches WinCare in a new elevated console (UAC prompt). Bypass is process-scoped only.
    param([string[]]$Arguments = @('-Menu'))
    $script = Join-Path $script:WC.Root 'WinCare.ps1'
    $exe = 'powershell.exe'
    if ($PSVersionTable.PSEdition -eq 'Core') { $exe = 'pwsh.exe' }
    $argList = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $script)) + $Arguments
    Write-WinCareLog -Message 'Requesting elevation via UAC.'
    try {
        Start-Process -FilePath $exe -ArgumentList $argList -Verb RunAs -WorkingDirectory $script:WC.Root | Out-Null
        return $true
    } catch {
        Write-WCErr ('Elevation was cancelled or failed: ' + $_.Exception.Message)
        Write-WinCareLog -Level 'WARN' -Message ('Elevation failed: ' + $_.Exception.Message)
        return $false
    }
}

# ---------------------------------------------------------------------------
# Formatting and export
# ---------------------------------------------------------------------------

function Format-WCBytes {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Format-WCTimeSpan {
    param([TimeSpan]$Span)
    if ($Span.TotalDays -ge 1) { return ('{0}d {1}h {2}m' -f [int][Math]::Floor($Span.TotalDays), $Span.Hours, $Span.Minutes) }
    if ($Span.TotalHours -ge 1) { return ('{0}h {1}m' -f $Span.Hours, $Span.Minutes) }
    return ('{0}m {1}s' -f $Span.Minutes, $Span.Seconds)
}

function Export-WinCareJson {
    # Writes an object to reports/<Name>-<timestamp>.json and returns the path.
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][object]$Data,
        [string]$Folder = 'reports'
    )
    $dir = Join-Path $script:WC.Root $Folder
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $file = Join-Path $dir ('{0}-{1:yyyyMMdd-HHmmss}.json' -f $Name, (Get-Date))
    $Data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file -Encoding UTF8
    Write-WinCareLog -Message ('Report written: ' + $file)
    return $file
}

function Export-WinCareCsv {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][object[]]$Rows
    )
    $dir  = Join-Path $script:WC.Root 'reports'
    $file = Join-Path $dir ('{0}-{1:yyyyMMdd-HHmmss}.csv' -f $Name, (Get-Date))
    $Rows | Export-Csv -LiteralPath $file -NoTypeInformation -Encoding UTF8
    Write-WinCareLog -Message ('CSV written: ' + $file)
    return $file
}

function Get-WinCareReportMeta {
    return [pscustomobject]@{
        Tool         = 'WinCare Ultimate - Shell Edition'
        Version      = $script:WC.Version
        GeneratedAt  = (Get-Date).ToString('s')
        ComputerName = $env:COMPUTERNAME
        UserName     = $env:USERNAME
        IsAdmin      = (Test-WinCareAdmin)
        PowerShell   = $PSVersionTable.PSVersion.ToString()
        SessionId    = $script:WC.SessionId
    }
}

# ---------------------------------------------------------------------------
# Event log helpers
# ---------------------------------------------------------------------------

function Get-WinCareEvents {
    # Wraps Get-WinEvent and reports "no events", "access denied" and "log missing" separately,
    # using language-independent checks (error IDs and exception types, not message text).
    param(
        [Parameter(Mandatory = $true)][hashtable]$Filter,
        [int]$MaxEvents = 0
    )
    $res = [pscustomobject]@{ Events = @(); AccessDenied = $false; LogMissing = $false; Error = $null }
    try {
        if ($MaxEvents -gt 0) { $ev = Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop }
        else                  { $ev = Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop }
        $res.Events = @($ev)
    } catch {
        $fq = [string]$_.FullyQualifiedErrorId
        if ($fq -like 'NoMatchingEventsFound*') { return $res }
        $denied = $false
        $ex = $_.Exception
        while ($ex) {
            if ($ex -is [System.UnauthorizedAccessException]) { $denied = $true }
            $ex = $ex.InnerException
        }
        if ($denied)                            { $res.AccessDenied = $true }
        elseif ($fq -like 'NoMatchingLogsFound*') { $res.LogMissing = $true }
        $res.Error = $_.Exception.Message
        Write-WinCareLog -Level 'WARN' -Message ('Event query failed ({0}): {1}' -f $Filter.LogName, $res.Error)
    }
    return $res
}

function ConvertFrom-WinCareEventData {
    # Returns a hashtable of the event's EventData fields by name (Data0, Data1... when unnamed).
    param([Parameter(Mandatory = $true)]$EventRecord)
    $h = @{}
    try {
        $x = [xml]$EventRecord.ToXml()
        $i = 0
        $data = $x.Event.EventData
        if ($data) {
            foreach ($d in $data.ChildNodes) {
                if ($d.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
                $n = $d.GetAttribute('Name')
                if (-not $n) { $n = 'Data' + $i }
                $h[$n] = $d.InnerText
                $i++
            }
        }
    } catch { }
    return $h
}

function ConvertTo-WinCareDateTime {
    # Parses event-log ISO timestamps (which may carry 9 fractional digits) to local time.
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text -replace '(\.\d{7})\d+', '$1'
    try {
        return [datetime]::Parse($t, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
    } catch { return $null }
}

# ---------------------------------------------------------------------------
# COM registration lookup (read-only)
# ---------------------------------------------------------------------------

function Resolve-WinCareClsid {
    # Resolves a CLSID to its registered name and in-process DLL, with file and publisher checks.
    param([Parameter(Mandatory = $true)][string]$Clsid)
    $name = $null; $dll = $null; $exists = $false; $company = $null
    try {
        $k = Get-Item -LiteralPath ('Registry::HKEY_CLASSES_ROOT\CLSID\' + $Clsid) -ErrorAction Stop
        $name = $k.GetValue('')
        $ip = Get-Item -LiteralPath ('Registry::HKEY_CLASSES_ROOT\CLSID\' + $Clsid + '\InprocServer32') -ErrorAction Stop
        $dll = [string]$ip.GetValue('')
    } catch { }
    if ($dll) {
        $dll = [Environment]::ExpandEnvironmentVariables($dll.Trim('"'))
        if (-not [IO.Path]::IsPathRooted($dll)) {
            $candidate = Join-Path (Join-Path $env:windir 'System32') $dll
            if (Test-Path -LiteralPath $candidate) { $dll = $candidate }
        }
        $exists = Test-Path -LiteralPath $dll
        if ($exists) {
            try { $company = (Get-Item -LiteralPath $dll).VersionInfo.CompanyName } catch { }
        }
    }
    return [pscustomobject]@{
        Clsid       = $Clsid
        Name        = $name
        Dll         = $dll
        DllExists   = $exists
        Company     = $company
        IsMicrosoft = ([string]$company -match 'Microsoft')
    }
}

Export-ModuleMember -Function *-WinCare*, *-WC*
