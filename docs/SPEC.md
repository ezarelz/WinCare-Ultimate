# BUILD WINCARE ULTIMATE – SHELL EDITION

## Windows 11 Advanced Diagnostics, Aggressive Optimization & Repair Toolkit

Act as a Senior Windows Systems Engineer, PowerShell Developer, Windows Internals Specialist, and System Optimization Engineer.

Build a complete Windows 11 maintenance and optimization utility named:

# WINCARE ULTIMATE – SHELL EDITION

Tagline: Diagnose. Optimize. Repair. Stabilize.

IMPORTANT ARCHITECTURE CHANGE:

This project MUST use a pure scripting architecture.

DO NOT use:

- External GUI frameworks
- Compiled desktop applications
- Third-party dependencies

The entire application must be implemented using native Windows PowerShell and CMD scripts.

The application must be executable through:

1. Windows PowerShell.
2. Windows Terminal.
3. CMD / Command Prompt.

No EXE compilation is required.

---

# 1. TECHNOLOGY STACK

Primary engine:

- Windows PowerShell 5.1.

Optional compatibility:

- PowerShell 7 when available.

Launcher:

- WinCare.cmd.

Main application:

- WinCare.ps1.

Additional technologies:

- Windows Management Instrumentation (WMI/CIM).
- Windows Service Control Manager.
- Windows Event Log.
- Performance Counters.
- AppX/MSIX PowerShell commands.
- Task Scheduler.
- Windows built-in system utilities.
- JSON and HTML reporting.

Requirements:

- Windows 11 x64.
- Portable.
- No external modules required.
- No third-party package installation.
- No permanent modification of PowerShell execution policy.

Use Windows-native functionality wherever possible.

---

# 2. APPLICATION ENTRY POINTS

Create two primary launch options.

### OPTION A — PowerShell

Users can run:

```powershell
.\WinCare.ps1
```

Or:

```powershell
.\WinCare.ps1 -Menu
```

### OPTION B — CMD

Create:

```text
WinCare.cmd
```

The CMD launcher must invoke the main PowerShell application in the same console window.

Example:

```bat
@echo off
title WinCare Ultimate
cd /d "%~dp0"

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0WinCare.ps1" %*

if errorlevel 1 (
    echo.
    echo WinCare encountered an error.
    pause
)
```

The execution policy override must apply only to the launched PowerShell process. Never permanently weaken system-wide execution policy.

The user must be able to execute commands from CMD or PowerShell without requiring a GUI.

---

# 3. INTERACTIVE CLI INTERFACE

Create a professional terminal-based interface.

The interface must include:

- Application header.
- Version information.
- Windows version and build.
- Administrator status.
- CPU usage.
- RAM usage.
- Disk health.
- System uptime.
- Diagnostic status.
- Menu navigation.
- Progress indicators.
- Colored status messages.
- Error handling.
- Execution logs.

Use ANSI terminal colors when supported, with a fallback for classic CMD.

Provide an interactive main menu:

```text
====================================================
              WINCARE ULTIMATE
       WINDOWS DIAGNOSTICS & OPTIMIZER
====================================================

 [1] System Overview
 [2] Full System Diagnostics
 [3] Process Monitor
 [4] Windows Services Manager
 [5] Explorer.exe Repair
 [6] Task Host Diagnostics
 [7] Slow Restart & Shutdown Analyzer
 [8] Windows Apps & AppX Repair
 [9] Windows System Repair
 [10] Performance Optimizer
 [11] Aggressive Optimization
 [12] Background Monitoring
 [13] Diagnostic Reports
 [14] Restore Previous Changes
 [0] Exit

====================================================
 Select an option:
```

All menu options must be functional.

Do not create placeholder menu entries.

---

# 4. CORE DIAGNOSTIC ENGINE

Monitor the following:

### Windows Processes

- explorer.exe
- svchost.exe
- taskhostw\.exe
- SystemSettings.exe
- RuntimeBroker.exe
- SearchHost.exe
- StartMenuExperienceHost.exe
- ShellExperienceHost.exe
- ApplicationFrameHost.exe
- Microsoft Teams processes.

Monitor:

- CPU usage.
- RAM usage.
- Working Set.
- Private Memory.
- Thread count.
- Handle count.
- Process responsiveness.
- Process crashes.
- Process start time.

Detect abnormal resource consumption and repeated failures.

Never blindly terminate critical Windows processes.

---

# 5. EXPLORER.EXE MANAGEMENT

Implement:

- Explorer health inspection.
- Explorer crash detection.
- Explorer responsiveness monitoring.
- Explorer CPU and RAM monitoring.
- Explorer restart.
- Shell extension diagnostics.
- Thumbnail cache diagnostics.
- Temporary cache cleanup.

Provide interactive commands:

```text
[1] Check Explorer Status
[2] Analyze Explorer Resource Usage
[3] Check Explorer Crash History
[4] Restart Explorer
[5] Analyze Shell Extensions
[0] Back
```

Restarting Explorer must be performed safely.

---

# 6. SVCHOST.EXE & WINDOWS SERVICES OPTIMIZER

Implement detailed service diagnostics.

For each service collect:

- Service Name.
- Display Name.
- Description.
- Status.
- Startup Type.
- PID.
- Service Dependencies.
- Dependent Services.
- Service Host mapping.
- Resource consumption where available.

Provide three profiles:

### SAFE PROFILE

- Preserve Windows default service configurations.
- Stop clearly unnecessary user applications.
- Perform low-risk optimizations.

### BALANCED PROFILE

- Identify optional services that are not needed.
- Stop unnecessary services.
- Set suitable startup configurations.
- Optimize startup applications.

### AGGRESSIVE PROFILE

- Perform comprehensive service evaluation.
- Allow stopping unnecessary optional services.
- Allow disabling optional services that are not required by the user's hardware or workflow.
- Reduce unnecessary background activity.
- Optimize startup and scheduled tasks.

The user explicitly authorizes aggressive service optimization.

However, service optimization must be evidence-based.

Before disabling any service:

1. Identify its purpose.
2. Check dependencies.
3. Check dependent services.
4. Check whether associated hardware or features are used.
5. Save original configuration.
6. Present a preview.
7. Request confirmation.

Protect essential services responsible for Windows boot, logon, networking, storage, security, system management, and application deployment.

Never kill an entire svchost.exe process.

Do not blindly disable all Microsoft services.

### Service Management Menu

```text
[1] Scan All Services
[2] Show Unnecessary Service Candidates
[3] Safe Optimization
[4] Balanced Optimization
[5] Aggressive Optimization
[6] Stop Selected Service
[7] Disable Selected Service
[8] Restore Service Configuration
[9] Export Service Report
[0] Back
```

Provide reversible configuration changes.

---

# 7. TASK HOST & SLOW RESTART ANALYZER

This module is a top priority.

Diagnose:

- Slow restart.
- Slow shutdown.
- Task Host Window.
- taskhostw\.exe.
- Background task failures.
- Service shutdown timeouts.
- Application termination failures.
- Startup delays.

Analyze Windows logs:

- Microsoft-Windows-Diagnostics-Performance/Operational.
- System.
- Application.
- Service Control Manager.
- Windows shutdown events.

Implement:

```powershell
Get-WinCareRestartHistory
Measure-WinCareRestartDuration
Get-WinCareShutdownEvents
Get-WinCareTaskHostDiagnostics
Get-WinCareServiceTimeouts
Get-WinCareApplicationBlockers
New-WinCareShutdownReport
```

Implement restart duration tracking.

Before a user-initiated restart, optionally save a timestamp marker.

After the next Windows login, calculate the elapsed time and correlate it with Windows startup and shutdown performance events.

Distinguish measured restart duration from estimated duration.

Do not fabricate application blocker identification.

Provide recommendations based on actual evidence.

---

# 8. WINDOWS APP REPAIR

Support:

- Windows Settings.
- Microsoft Teams.
- Microsoft Store.
- Calculator.
- Photos.
- Notepad.
- Other AppX/MSIX applications.

Features:

- Package inspection.
- Registration verification.
- Manifest verification.
- Cache cleanup.
- Application repair.
- Application reset.
- Package re-registration.
- Microsoft Teams repair.

Create interactive options:

```text
[1] Scan AppX Packages
[2] Repair Windows Settings
[3] Repair Microsoft Teams
[4] Clear Teams Cache
[5] Repair Microsoft Store
[6] Inspect App Registration
[7] Generate App Diagnostic Report
[0] Back
```

Before clearing cache or resetting applications, warn about possible loss of local application data.

---

# 9. WINDOWS SYSTEM REPAIR

Integrate native Windows repair tools.

DISM:

- CheckHealth.
- ScanHealth.
- RestoreHealth.

SFC:

- VerifyOnly.
- Scannow.

Disk:

- CHKDSK /scan.
- Physical disk health inspection.

Additional:

- Windows Update diagnostics.
- Component Store inspection.
- AppX infrastructure inspection.
- Pending reboot detection.
- System integrity checks.

Capture all output and errors.

Show progress and final results.

Do not automatically execute lengthy or destructive repairs without confirmation.

---

# 10. PERFORMANCE OPTIMIZER

Implement:

### CPU

- High CPU process detection.
- Abnormal background activity detection.

### RAM

- Memory pressure diagnostics.
- High memory application detection.
- Potential memory leak detection.

Do not implement fake RAM cleaners.

### Startup

- Startup application inspection.
- Startup enable/disable.
- Unnecessary startup program recommendations.

### Background Tasks

- Scheduled task inspection.
- Optional background task optimization.
- Application background activity analysis.

### Storage

- Temporary file cleanup.
- Cache inspection.
- Disk health monitoring.
- Storage performance diagnostics.

---

# 11. BACKGROUND MONITORING

Provide two modes.

### MANUAL MODE

Run diagnostics and repairs interactively.

### BACKGROUND MODE

Use a user-level Windows Scheduled Task to launch a hidden PowerShell monitoring script at logon.

Features:

- Start monitoring.
- Stop monitoring.
- Check monitor status.
- CPU monitoring.
- RAM monitoring.
- Critical process monitoring.
- Service health monitoring.
- Crash history.
- Diagnostic history.

Provide configurable monitoring intervals.

Use a low-resource monitoring loop.

Do not automatically kill critical processes or disable services.

The background agent must be independently manageable through the CLI.

---

# 12. CONFIGURATION & BACKUP

Create configuration files:

- config.json.
- service-protection.json.
- optimization-profiles.json.
- monitoring-settings.json.

Before service changes:

- Save startup type.
- Save current status.
- Save service configuration.
- Record timestamp.
- Generate unique backup ID.

Provide complete restoration functionality.

Create local logs for every operation.

---

# 13. REPORTING

Generate:

- JSON diagnostic reports.
- HTML reports.
- TXT execution logs.
- Service optimization reports.
- Shutdown diagnostic reports.
- Repair history.

All reports must be stored locally.

Support ZIP export using Windows-native functionality where possible.

---

# 14. PROJECT FOLDER STRUCTURE

Create the following structure:

```text
WinCare-Ultimate/
│
├── WinCare.cmd
├── WinCare.ps1
├── README.md
│
├── config/
│   ├── config.json
│   ├── service-protection.json
│   ├── optimization-profiles.json
│   └── monitoring-settings.json
│
├── modules/
│   ├── Common.psm1
│   ├── System.psm1
│   ├── Process.psm1
│   ├── Services.psm1
│   ├── Explorer.psm1
│   ├── TaskHost.psm1
│   ├── Shutdown.psm1
│   ├── Apps.psm1
│   ├── Repair.psm1
│   ├── Optimizer.psm1
│   ├── Monitor.psm1
│   └── Reporting.psm1
│
├── background/
│   ├── Monitor-Agent.ps1
│   ├── Install-Monitor.ps1
│   └── Remove-Monitor.ps1
│
├── backups/
│
├── logs/
│
├── reports/
│
├── tests/
│   ├── Test-System.ps1
│   ├── Test-Services.ps1
│   ├── Test-Processes.ps1
│   └── Test-Repair.ps1
│
└── docs/
    ├── ARCHITECTURE.md
    ├── SERVICE_OPTIMIZATION.md
    ├── REPAIR_GUIDE.md
    └── SECURITY.md
```

---

# 15. COMMAND LINE ARGUMENTS

Support both interactive and direct command execution.

Examples:

```powershell
.\WinCare.ps1 -Menu
.\WinCare.ps1 -Scan Full
.\WinCare.ps1 -Scan Shutdown
.\WinCare.ps1 -Scan Services
.\WinCare.ps1 -Scan Processes
.\WinCare.ps1 -Optimize Safe
.\WinCare.ps1 -Optimize Balanced
.\WinCare.ps1 -Optimize Aggressive -WhatIf
.\WinCare.ps1 -Repair TeamsCache
.\WinCare.ps1 -Repair WindowsSettings
.\WinCare.ps1 -Repair SystemFiles
.\WinCare.ps1 -Monitor Start
.\WinCare.ps1 -Monitor Stop
.\WinCare.ps1 -Monitor Status
.\WinCare.ps1 -Restore -BackupId "BACKUP-ID"
.\WinCare.ps1 -Report
```

Support equivalent commands through WinCare.cmd.

The -WhatIf option must preview changes without modifying the system.

---

# 16. SECURITY REQUIREMENTS

The application is permitted to perform administrative operations.

However:

- Read-only diagnostics should work without Administrator privileges.
- Service modifications require elevation.
- Repair operations require elevation when necessary.
- Use UAC for elevated actions.
- Protect critical Windows services.
- Check service dependencies.
- Record all changes.
- Provide restoration.
- Avoid arbitrary command execution.
- Do not blindly terminate svchost.exe.
- Do not kill taskhostw\.exe as a general solution.
- Do not blindly modify registry entries.
- Preserve security software.
- Preserve networking and storage functionality.

Aggressive optimization is permitted for verified optional services.

Never assume a service is unnecessary solely because it is currently stopped or not visibly used.

---

# 17. DEVELOPMENT AND DELIVERY

Build the actual working scripts.

Do not provide pseudocode or placeholder implementations.

Development phases:

PHASE 1:

- CLI framework.
- Main menu.
- System information.
- CPU/RAM monitoring.
- Process diagnostics.
- Service diagnostics.

PHASE 2:

- Explorer repair.
- svchost analysis.
- Task Host diagnostics.
- Slow restart analyzer.
- Event Log analysis.

PHASE 3:

- AppX diagnostics.
- Teams repair.
- Settings repair.
- DISM/SFC integration.

PHASE 4:

- Safe, Balanced, and Aggressive optimization.
- Service backup and restore.
- Startup optimizer.
- Scheduled task management.

PHASE 5:

- Background monitoring.
- Reporting.
- Portable packaging.
- Final testing.

Test all modules using a Windows 11 environment.

Do not run destructive tests on the production operating system.

Provide:

1. Complete PowerShell source.
2. CMD launcher.
3. Configuration files.
4. Documentation.
5. Test scripts.
6. Example diagnostic reports.
7. Portable ZIP package.

The finished application must run directly from its project directory or extracted portable folder.

NO C#.
NO WPF.
NO COMPILED EXE.
NO EXTERNAL DEPENDENCIES.

# FINAL DIRECTIVE

Build WinCare Ultimate as a powerful native Windows PowerShell command-line utility.

The application must be capable of diagnosing and optimizing Windows 11, managing unnecessary services, recovering Explorer, analyzing svchost and taskhostw, diagnosing Task Host Window, identifying slow restarts, repairing Microsoft applications, and maintaining system stability.

Aggressive optimization is allowed for verified unnecessary services, with dependency checking, backup, confirmation, and rollback.

Prioritize stability, performance, transparency, and recoverability.

Start implementing the actual project, build the complete folder structure, and test the scripts incrementally.

Do not stop at planning or documentation. Deliver a functional portable PowerShell toolkit.
