# Architecture

## Layers

```text
WinCare.cmd  --(powershell.exe -ExecutionPolicy Bypass, process scope)-->  WinCare.ps1
                                                                              |
                         parameters (-Scan, -Optimize, ...) or interactive menu
                                                                              |
   modules/Common.psm1    state, config loader, logging, console output, admin check, JSON/CSV export
   modules/System.psm1    OS, CPU, memory, disks, uptime, pending reboot, dashboard      (read-only)
   modules/Process.psm1   2-sample CPU%, critical processes, top lists, crash/hang log    (read-only)
   modules/Services.psm1  inventory, dependencies, svchost map + CPU, protection rules     (read-only)
   modules/Explorer.psm1  shell status, crash->extension matching, restart, cache cleanup
   modules/TaskHost.psm1  taskhostw instances, hosted DLLs, running and failed tasks         (read-only)
   modules/Shutdown.psm1  restart history, boot/shutdown diagnostics, SCM timeouts, blockers, measured restart
   modules/Apps.psm1      AppX scan, Settings diagnosis/launch test/repair, Teams, Store, any-app reset/re-register
   modules/Repair.psm1    restore point, DISM (Repair-WindowsImage), SFC + CBS.log parsing, CHKDSK scan,
                          Windows Update diagnosis/reset, component store, AppX infrastructure, quick health
```

Every module imports `Common.psm1` and exports only `*-WinCare*` functions, so each module can
be imported alone (tests do this).

## Data flow

1. `Initialize-WinCare -Root <folder>` creates `logs/ reports/ backups/` and opens the daily log.
2. Collector functions (`Get-WinCare*`) return plain `PSCustomObject` data, never formatted text.
3. Findings are `New-WinCareFinding` objects (`Severity`, `Area`, `Message`, `Recommendation`).
4. `Show-WinCare*` functions render collector output; `Export-WinCareJson` writes the same objects.

Keeping collection and display separate lets the menu, `-Scan` switches, the future background
agent and HTML reports share one code path.

## Design choices

| Choice | Reason |
|---|---|
| CIM perf classes (`Win32_PerfFormattedData_*`) instead of `Get-Counter` | Counter paths are localized (e.g. Indonesian Windows); class names are not. |
| Per-process CPU from two `Get-Process` samples | Works without admin; normalized to logical CPUs like Task Manager. |
| `Write-Host -ForegroundColor` for colors | Works identically in Windows Terminal, PowerShell console and classic CMD. |
| ASCII-only source files | Windows PowerShell 5.1 reads BOM-less scripts as ANSI; non-ASCII would corrupt. |
| CRLF enforced by `.gitattributes` | CMD and PS 5.1 can misparse LF-only scripts. |
| Crash detection from Application log IDs 1000/1002 | Real evidence instead of guessing; readable without admin. |
| Failed service = Auto + not running + exit code not 0/1077 | Trigger-start services stop normally with exit code 0. |
| Event fields read by name from event XML | Message text is localized; named EventData fields are not. |
| Restart phases from Kernel-General 12/13 + Winlogon 7001 | Readable without admin; Diagnostics-Performance (admin) adds per-component delays. |
| Measured vs estimated kept separate | A marker written by WinCare is a real measurement; log timestamps are an estimate. |
| Explorer crash fault module matched to shell-extension DLLs | Names the responsible extension from evidence instead of guessing. |
| Explorer is stopped only in the current session | Other users' shells are never touched. |
| DISM via `Repair-WindowsImage` | `ImageHealthState` is an enum, not localized text. |
| SFC result from CBS.log `[SR]` lines | SFC's console text is localized and its exit code is not informative. |
| Native tools run with redirected output + polling | Live progress line on screen and the full output saved to `reports\`. |
| Windows Update reset renames folders | `.wincare-<time>.bak` folders can be renamed back. |
| Repair history as JSON Lines | Append-only, survives partial writes, no PS 5.1 array-unwrapping quirks. |
| One backup file per change set (`backups/WC-*.json`) | Original state is written before each change, so an interrupted run is still restorable. |
| `sc.exe config start=` for service start types | Exit code is language-independent; `Set-Service` in PS 5.1 cannot set Automatic (Delayed Start). |
| StartupApproved binary values for startup entries | Same mechanism as Task Manager; the Run entry is never deleted, so disabling is fully reversible. |
| Evidence from PnP class / HID usage page / CIM | Hardware checks do not depend on the display language. |

## Phase map

| Phase | Modules |
|---|---|
| 1 (done) | Common, System, Process, Services (read-only) |
| 2 (done) | Explorer, TaskHost, Shutdown |
| 3 (done) | Apps, Repair |
| 4 (done) | Optimizer (profiles, service changes, startup, scheduled tasks, temp cleanup, backup/restore); Services menu calls it |
| 5 | Monitor, background/*, Reporting (HTML, ZIP) |
