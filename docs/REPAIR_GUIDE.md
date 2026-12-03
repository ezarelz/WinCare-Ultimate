# Repair Guide

Which WinCare repair to use for which symptom, in the order that avoids unnecessary changes.
Always start with **[2] Full System Diagnostics** as Administrator: it tells you whether the problem is
software (fixable here) or hardware (failing disk, overheating, too little RAM), which no repair can fix.

## Symptom -> action

| Symptom | First | If it persists |
|---|---|---|
| Settings closes immediately / does not open | [8] > [9] Diagnose Settings (look for a **NoControlPanel** policy) | [8] > [2] Repair Windows Settings, then [9] > [2] Recommended repair sequence |
| Settings opens but is slow or freezes | [8] > [9] Diagnose Settings with launch test. `OK (slow start)` = working but slow: check RAM %, free disk, HDD, [10] > [1] top processes, [10] > [2] startup | Freezes / closes: [9] > [2] Recommended repair sequence, then [8] > [2] |
| Settings crashes with a fault module in `C:\Windows\...` | [9] > [2] Recommended repair sequence | Restart, SFC again; then in-place upgrade |
| Settings crashes with a third-party fault module | Update/uninstall the software that owns that DLL | - |
| Explorer / taskbar crashes | [5] > [3] Crash history (shows the shell extension) | [5] > [5] Shell extensions, uninstall the culprit |
| Random app crashes, "system crash" | [3] > [5] Crash history; [1] disk health; [7] > [1] Kernel-Power 41 count | [9] > [2] Recommended repair sequence |
| Teams slow / blank / will not sign in | [8] > [4] Clear Teams cache | [8] > [3] Reset Teams |
| Store will not download | [8] > [5] wsreset; check Disabled services | [9] > [10] Reset Windows Update |
| Windows Update keeps failing | [9] > [9] Windows Update diagnostics | [9] > [2], then [9] > [10] |
| Slow restart / "Task Host Window" | [7] Slow Restart Analyzer, measured restart | Fix the named service/app: [4] > [13]/[14] or [10] > [3] scheduled tasks |
| Slow sign-in, many programs start by themselves | [10] > [2] Startup applications | [10] > [6] Balanced profile ([10] > [7] to preview) |
| 9-2 summary shows DISM `Error` | Internet / Windows Update service ([9] > [9]); see `C:\Windows\Logs\DISM\dism.log` | DISM with installation media as source (command printed on screen) |

## What each repair changes

| Repair | Changes | Reversible |
|---|---|---|
| Re-register app | Re-applies the app's manifest for your user | Nothing to undo; app data kept |
| Reset app | Deletes that app's local data (Settings: only the Settings app's own cache, not your Windows settings) | No |
| Clear Teams cache | Deletes Teams cache (keeps Backgrounds) | Rebuilt automatically |
| wsreset | Clears Store cache | Rebuilt automatically |
| DISM RestoreHealth | Replaces corrupt component-store files with genuine copies from Windows Update | Restore point is created first |
| SFC /scannow | Replaces corrupt protected system files from the component store | Restore point is created first |
| Reset Windows Update | Renames `SoftwareDistribution` and `catroot2` to `*.wincare-<time>.bak` | Rename the `.bak` folders back |
| Component cleanup | Removes superseded components (no `/ResetBase`) | Updates remain uninstallable |
| CHKDSK /scan, DISM Check/ScanHealth, SFC /verifyonly | Nothing (read-only) | - |

## Why DISM before SFC

SFC repairs system files by copying them from the component store (`C:\Windows\WinSxS`). If the store
itself is damaged, SFC reports "could not repair". DISM RestoreHealth fixes the store first, so SFC can then
succeed. Restart after SFC repairs files.

## How results are determined

- DISM: `Repair-WindowsImage` returns `ImageHealthState` (Healthy / Repairable / NonRepairable), independent of Windows display language.
- SFC: WinCare reads the `[SR]` lines written to `C:\Windows\Logs\CBS\CBS.log` during the run (repaired files, files that cannot be repaired, verify complete).
- CHKDSK: `Repair-Volume -Scan` returns `NoErrorsFound` or a problem state.
- Full tool output is saved in `reports\repair-*.txt`; every repair is appended to `logs\repair-history.jsonl`.

## When software repair is not enough

- Physical disk health is not `Healthy` -> back up and replace the disk.
- DISM reports `NonRepairable`, or SFC still cannot repair files after DISM + restart -> in-place upgrade:
  run `setup.exe` from a Windows 11 ISO of the same edition and choose **Keep personal files and apps**.
