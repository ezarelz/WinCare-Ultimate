# WinCare Ultimate – Shell Edition

**Diagnose. Optimize. Repair. Stabilize.**

A portable Windows 11 diagnostics, optimization and repair toolkit written entirely in native
PowerShell 5.1 and CMD. No compiled EXE, no GUI framework, no third-party modules.

> Status: **v0.1.0 – repository scaffold.** Modules are being built in phases (see Roadmap).

## Requirements

- Windows 11 x64
- Windows PowerShell 5.1 (built in). PowerShell 7 is optional (`set WINCARE_USE_PWSH=1`).
- Administrator rights only for changes (services, repairs). Read-only diagnostics run as a standard user.

## Quick start

```bat
:: From CMD
WinCare.cmd
WinCare.cmd -Scan Full
```

```powershell
# From PowerShell / Windows Terminal (process-scoped bypass, nothing changed system-wide)
powershell -NoProfile -ExecutionPolicy Bypass -File .\WinCare.ps1 -Menu
```

If the folder was downloaded as a ZIP, unblock it first:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

## Planned command line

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
tests/                      read-only test scripts
docs/                       architecture, service optimization, repair guide, security, spec
```

## Roadmap

- [ ] **Phase 1** – CLI framework, main menu, system overview, CPU/RAM, process and service diagnostics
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
