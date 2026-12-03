# WinCare Ultimate – Shell Edition

**Diagnose. Optimize. Repair. Stabilize.**

A portable Windows 11 diagnostics and repair toolkit written entirely in native PowerShell 5.1 and CMD.
No installer, no compiled EXE, no GUI framework, no third-party modules. Copy the folder and run it.

> **Status: v0.4.0 – Phases 1–4 complete.** Diagnostics are read-only. Every change (Explorer restart,
> app reset/re-register, cache cleanup, DISM/SFC, Windows Update reset, service/startup/task optimization) is
> shown first and only runs after you type **YES** (capital letters). Service, startup and scheduled-task
> changes are saved to a backup and can be restored; system repairs create a System Restore point first.

---

## Panduan singkat (Bahasa Indonesia)

Untuk memperbaiki PC yang **lemot, sering crash, atau menu Settings bermasalah**:

1. **Salin folder** `WinCare-Ultimate` ke PC tersebut (misalnya ke `C:\WinCare`). Jika diunduh sebagai ZIP,
   klik kanan file ZIP > **Properties** > centang **Unblock** > OK, lalu ekstrak.
2. **Klik kanan** `WinCare.cmd` > **Run as administrator**.
3. Pilih **[2] Full System Diagnostics**. Baca bagian *Findings*: merah = kritis, kuning = peringatan.
   Laporan lengkap tersimpan di folder `reports\`.
4. Ikuti temuan:
   - **Settings tidak bisa dibuka / lag** → **[8]** > **[2] Repair Windows Settings**. Jika belum beres →
     **[9]** > **[2] Recommended repair sequence** (restore point + DISM + SFC, 20–50 menit, perlu internet),
     lalu **restart** dan coba lagi.
   - **Sering crash** → **[3]** > **[5] Crash history** untuk melihat aplikasi/DLL penyebab, lalu
     **[9]** > **[2]**. Jika ada disk dengan status *not healthy*, **backup data dulu**: itu masalah hardware.
   - **Explorer/taskbar crash** → **[5]** > **[3]** dan **[5]** (shell extension penyebab crash).
   - **Restart/shutdown lama** → **[7]**.
   - **PC lemot saat login / banyak program jalan sendiri** → **[10]** > **[2] Startup applications**, lalu
     **[10]** > **[6] Balanced profile**. Lihat dulu pratinjaunya dengan **[10]** > **[7]**.
   - **Ingin optimasi maksimal** → **[11] Aggressive Optimization**. Hanya service yang terbukti tidak dipakai
     (misalnya tidak ada printer/Bluetooth/fingerprint) yang dinonaktifkan; restore point dibuat lebih dulu.
5. Semua perubahan optimasi bisa dibatalkan lewat **[14] Restore Previous Changes**.
6. Riwayat semua perbaikan ada di `logs\repair-history.jsonl`; output DISM/SFC di `reports\repair-*.txt`.

Konfirmasi harus diketik **`YES` dengan huruf besar**; `yes` huruf kecil dianggap batal.
Jangan menutup jendela saat DISM/SFC berjalan, dan pastikan laptop terhubung ke charger.

**Catatan Settings:** hasil *launch test* `OK (slow start)` berarti Settings berfungsi tetapi lambat terbuka
(biasanya karena RAM/disk). Itu bukan kerusakan, dan solusinya ada di [1], [3] dan [10], bukan di DISM/SFC.

---

## Requirements

- Windows 11 x64 (most features also work on Windows 10 21H2+)
- Windows PowerShell 5.1 (built in). PowerShell 7 is optional: `set WINCARE_USE_PWSH=1`
- Administrator for repairs and for Windows' boot/shutdown performance log. Read-only diagnostics run as a standard user.

## Quick start

Open **Windows Terminal**, **PowerShell** or **CMD** (not Git Bash) in the project folder:

```bat
WinCare.cmd
```

From PowerShell use `.\WinCare.cmd`. The launcher bypasses execution policy **for that process only**, so
no system setting changes. Running `.\WinCare.ps1` directly only works if your policy already allows local scripts.

Downloaded as ZIP? Unblock first:

```powershell
Get-ChildItem -Recurse | Unblock-File
```

## Menu

| Menu | What it does |
|---|---|
| [1] System Overview | Windows build, uptime, CPU, RAM + commit charge + hard faults, volumes, physical disk health/temperature/wear, pending restart |
| [2] Full System Diagnostics | All read-only checks below in one pass, sorted findings, JSON report |
| [3] Process Monitor | Critical Windows processes (explorer, svchost, taskhostw, SearchHost, Teams...), top CPU/memory/handles, crash & hang history, live monitor |
| [4] Windows Services Manager | Inventory with dependencies, svchost host mapping with CPU, failed automatic services, third-party and protected services |
| [5] Explorer.exe Repair | Status, restarts since logon, crashes matched to shell-extension DLLs, shell extension audit, safe restart, thumbnail/icon cache cleanup |
| [6] Task Host Diagnostics | taskhostw instances, tasks running inside it, third-party DLLs loaded in it, failed scheduled tasks |
| [7] Slow Restart & Shutdown Analyzer | Restart phases (shutdown / firmware / boot-to-logon), Windows boot & shutdown degradation, service timeouts, app blockers, measured restart |
| [8] Windows Apps & AppX Repair | AppX scan, **Windows Settings** diagnosis + launch test + repair, Teams cache/reset, Store (wsreset/re-register/reset), any app reset/re-register |
| [9] Windows System Repair | Quick health check, recommended sequence (restore point → DISM RestoreHealth → SFC), DISM, SFC, CHKDSK online scan, Windows Update diagnostics/reset, component store, AppX infrastructure, restore point, repair history |
| [10] Performance Optimizer | Top CPU/RAM processes, startup applications (enable/disable like Task Manager, with recommendations), scheduled tasks, temp cleanup, Safe and Balanced profiles, profile preview |
| [11] Aggressive Optimization | Evidence-based service disabling + optional telemetry tasks, restore point first |
| [14] Restore Previous Changes | Lists every WinCare backup and restores services, startup entries and scheduled tasks; shortcut to System Restore |
| [A] | Relaunch as Administrator (shown when not elevated) |
| [L] | Open the reports and logs folders |

## Command line

| Command | Purpose |
|---|---|
| `-Menu` | Interactive menu (default) |
| `-Scan Full\|System\|Processes\|Services\|Shutdown` | Read-only diagnostics, JSON report in `reports\` |
| `-Report` | Full diagnostics without screen output |
| `-Repair QuickCheck` | Read-only health check (DISM CheckHealth when elevated, disk, Windows Update, AppX infrastructure) |
| `-Repair WindowsSettings\|SystemFiles\|TeamsCache\|Teams\|Store\|WindowsUpdate` | Guided repair (asks for YES before changes) |
| `-Repair <name> -WhatIf` | Show the repair plan without changing anything |
| `-Optimize Safe\|Balanced\|Aggressive [-WhatIf]` | Apply an optimization profile (preview with `-WhatIf`) |
| `-Monitor Start\|Stop\|Status` | Phase 5 |
| `-Restore` | List WinCare backups |
| `-Restore -BackupId <id> [-WhatIf]` | Restore one backup (preview with `-WhatIf`) |

Examples:

```bat
WinCare.cmd -Scan Full
WinCare.cmd -Repair WindowsSettings
WinCare.cmd -Repair SystemFiles -WhatIf
WinCare.cmd -Optimize Aggressive -WhatIf
WinCare.cmd -Restore -BackupId WC-20261203-101500-ab12
```

## Optimization profiles

| Profile | Services | Startup | Scheduled tasks | Temp files |
|---|---|---|---|---|
| Safe | unchanged | disable broken / clearly optional entries | unchanged | files older than 48 h |
| Balanced | verified optional services → Manual and stopped | same | unchanged | same |
| Aggressive | optional services → Disabled **only when the evidence check passes** (no printer, no Bluetooth adapter, SSD-only, ...) and no active dependent needs them; Windows Search only with separate confirmation | same | optional telemetry/maps tasks disabled | same |

Protected services (boot, logon, networking, storage, security, update, audio) are never touched. See
[docs/SERVICE_OPTIMIZATION.md](docs/SERVICE_OPTIMIZATION.md).

## Measured restart

Menu **[7] > [5]** records the time and the tasks running inside `taskhostw.exe`, adds a one-time
`HKCU\...\RunOnce` entry, and restarts with `shutdown /r /t 15` (cancel with `shutdown /a`). After logon WinCare
opens once and shows the **measured** restart-to-logon time next to **estimated** phase timings from event logs.

## Output files

| Location | Content |
|---|---|
| `reports\*.json` | Diagnostic reports (full, system, processes, services, explorer, taskhost, shutdown, apps, quick-health, restart-measurement) |
| `reports\*.csv` | Process and service tables |
| `reports\repair-*.txt` | Full output of DISM / SFC / component store runs |
| `logs\WinCare-YYYYMMDD.log` | Execution log of every session |
| `logs\repair-history.jsonl` | One line per repair action and its result |
| `backups\WC-*.json` | Original state of every service, startup entry and scheduled task WinCare changed |

These folders are git-ignored: they contain machine names, user names and service lists.

## Project structure

```text
WinCare.cmd / WinCare.ps1   entry points
config/                     settings, protected services, optimization profiles, monitor settings
modules/                    Common, System, Process, Services, Explorer, TaskHost, Shutdown, Apps, Repair, Optimizer
background/                 monitor agent (Phase 5)
backups/ logs/ reports/     runtime output (git-ignored)
tests/                      read-only test suites (Run-AllTests.ps1)
docs/                       ARCHITECTURE, REPAIR_GUIDE, SERVICE_OPTIMIZATION, SECURITY, SPEC
```

## Tests

Read-only; safe on a production machine. Run elevated to include DISM CheckHealth:

```bat
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-AllTests.ps1
```

## Roadmap

- [x] **Phase 1** – CLI framework, main menu, system overview, CPU/RAM, process and service diagnostics
- [x] **Phase 2** – Explorer repair, svchost mapping, Task Host diagnostics, slow restart/shutdown analyzer
- [x] **Phase 3** – AppX diagnostics, Settings / Teams / Store repair, DISM / SFC / CHKDSK, Windows Update, component store
- [x] **Phase 4** – Safe / Balanced / Aggressive optimization, service backup & restore, startup and scheduled task management
- [ ] **Phase 5** – Background monitoring, HTML reports, ZIP export, portable packaging

## Safety principles

- Never kills `svchost.exe` or `taskhostw.exe`; never touches security software.
- Explorer and app processes are only closed in the current user session, after confirmation.
- Every change is previewed, confirmed with **YES**, logged, and either reversible or preceded by a restore point.
- Results come from evidence (event logs, CBS.log, ImageHealthState), never guessed.
- Execution policy is bypassed only for the launched process.

See [docs/REPAIR_GUIDE.md](docs/REPAIR_GUIDE.md), [docs/SECURITY.md](docs/SECURITY.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Disclaimer

Use at your own risk. On someone else's PC, explain what will be changed before running repairs, and back up
important data first if any disk reports a health problem.
