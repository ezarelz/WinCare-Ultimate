# WinCare Ultimate – Shell Edition

**Diagnose. Optimize. Repair. Stabilize.**

A portable Windows 11 diagnostics, optimization and repair toolkit written entirely in native
PowerShell 5.1 and CMD. No compiled EXE, no GUI framework, no third-party modules.

> Status: **v0.1.0 – Phase 1 (read-only diagnostics).** Nothing on the system is changed yet.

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

## What Phase 1 does

| Menu | Function |
|---|---|
| [1] System Overview | Windows edition/build, uptime, CPU, RAM + commit charge + hard faults, volumes, physical disk health, pending restart, findings |
| [2] Full System Diagnostics | System + processes + services in one pass, sorted findings, JSON report |
| [3] Process Monitor | Critical Windows processes (explorer, svchost, taskhostw, SearchHost, Teams...), top CPU/memory/handles, crash & hang history (7 days), live monitor, export |
| [4] Windows Services Manager | Full inventory, svchost host mapping, service detail with dependencies/dependents, failed automatic services, third-party and protected services, export |

## Command line

| Command | Purpose |
|---|---|
| `-Menu` | Interactive menu |
| `-Scan Full\|Shutdown\|Services\|Processes` | Diagnostics (read-only) |
| `-Optimize Safe\|Balanced\|Aggressive [-WhatIf]` | Service/startup optimization with backup |
| `-Repair TeamsCache\|WindowsSettings\|SystemFiles` | Targeted repairs |
| `-Monitor Start\|Stop\|Status` | Background monitor (user-level scheduled task) |
| `-Restore -BackupId <id>` | Roll back a recorded change set |
| `-Report` | JSON + HTML report, optional ZIP export |

## Project structure

```text
WinCare.cmd / WinCare.ps1   entry points
config/                     settings, protected services, optimization profiles, monitor settings
modules/                    Common, System, Process, Services, Explorer, TaskHost, Shutdown,
                            Apps, Repair, Optimizer, Monitor, Reporting (.psm1)
background/                 monitor agent + install/remove scripts
backups/ logs/ reports/     runtime output (git-ignored)
tests/                      read-only test scripts (Run-AllTests.ps1)
docs/                       architecture, service optimization, repair guide, security, spec
```

## Roadmap

- [x] **Phase 1** – CLI framework, main menu, system overview, CPU/RAM, process and service diagnostics
- [ ] **Phase 2** – Explorer repair, svchost mapping, Task Host diagnostics, slow restart/shutdown analyzer (event logs)
- [ ] **Phase 3** – AppX diagnostics, Teams / Settings / Store repair, DISM / SFC / CHKDSK integration
- [ ] **Phase 4** – Safe / Balanced / Aggressive optimization, service backup & restore, startup and scheduled task management
- [ ] **Phase 5** – Background monitoring, reporting, portable ZIP packaging, final testing

## Safety principles

- Never kills `svchost.exe` or `taskhostw.exe` as a fix; never touches security software.
- Every change is previewed, confirmed, backed up with a unique backup ID, and reversible.
- `-WhatIf` previews changes without modifying the system.
- Execution policy is bypassed only for the launched process.

See [docs/SECURITY.md](docs/SECURITY.md) and [docs/SPEC.md](docs/SPEC.md).

## Disclaimer

Test on a VM or a machine with a restore point first. Use at your own risk.
