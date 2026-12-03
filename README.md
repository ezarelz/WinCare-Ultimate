# WinCare Ultimate – Shell Edition

**Diagnose. Optimize. Repair. Stabilize.**

A portable Windows 11 diagnostics, optimization and repair toolkit written entirely in native
PowerShell 5.1 and CMD. No compiled EXE, no GUI framework, no third-party modules.

> Status: **v0.2.0 – Phases 1-2.** Diagnostics are read-only. The only changes possible are an Explorer restart, Explorer cache cleanup and a measured restart, each after you type YES.

## Requirements

- Windows 11 x64
- Windows PowerShell 5.1 (built in). PowerShell 7 is optional (`set WINCARE_USE_PWSH=1`).
- Administrator rights only for changes (services, repairs). Read-only diagnostics run as a standard user.

## Quick start

1. Open **Windows Terminal**, **PowerShell** or **CMD** (not Git Bash) in the project folder.
2. Run the launcher:

```bat
WinCare.cmd
```

From PowerShell use `.\WinCare.cmd`. The launcher bypasses execution policy for that process only,
so no system setting is changed. Running `.\WinCare.ps1` directly only works if your execution
policy already allows local scripts.

Non-interactive scans (write a JSON report to `reports\`):

```bat
WinCare.cmd -Scan Full
WinCare.cmd -Scan System
WinCare.cmd -Scan Processes
WinCare.cmd -Scan Services
WinCare.cmd -Scan Shutdown
```

Read-only diagnostics work as a standard user. Use menu option **[A]** to relaunch as Administrator
when you want disk temperature/wear counters (and, in later phases, to make changes).

If the folder was downloaded as a ZIP, unblock it first:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

### Run the tests (read-only)

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-AllTests.ps1
```

## Menu

| Menu | Function |
|---|---|
| [1] System Overview | Windows edition/build, uptime, CPU, RAM + commit charge + hard faults, volumes, physical disk health, pending restart, findings |
| [2] Full System Diagnostics | System + processes + services in one pass, sorted findings, JSON report |
| [3] Process Monitor | Critical Windows processes (explorer, svchost, taskhostw, SearchHost, Teams...), top CPU/memory/handles, crash & hang history (7 days), live monitor, export |
| [4] Windows Services Manager | Full inventory, svchost host mapping, service detail with dependencies/dependents, failed automatic services, third-party and protected services, export |
| [5] Explorer.exe Repair | Status, restarts since logon, resource use, crash/hang history matched to shell-extension DLLs, shell extension audit (missing DLLs, third-party), icon overlay limit, safe restart, thumbnail/icon cache cleanup |
| [6] Task Host Diagnostics | taskhostw instances, scheduled tasks running now (and which run inside taskhostw), third-party DLLs loaded in it, failed tasks (30 days) with decoded result codes |
| [7] Slow Restart & Shutdown Analyzer | Restart history with shutdown / power-off+firmware / boot-to-logon phases, Windows boot & shutdown degradation events, service timeouts (SCM 7043/7011...), application blockers (veto 10001, hangs during shutdown), measured restart |

### Measured restart (menu 7 > 5)

WinCare records the time and the tasks running inside `taskhostw.exe`, adds a one-time `HKCU\...\RunOnce`
entry, and restarts with `shutdown /r /t 15` (cancel with `shutdown /a`). After logon WinCare opens once and
reports the **measured** restart-to-logon time next to the **estimated** phase timings from event logs.
Run WinCare as Administrator beforehand to also get Windows' own per-service/per-app degradation data.
