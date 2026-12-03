# Security Model

## Privilege levels

| Operation | Elevation |
|---|---|
| System overview, process/service/event-log diagnostics, reports | Not required |
| Stop/disable/restore services, DISM, SFC, CHKDSK, AppX re-registration for all users | Required (UAC prompt) |
| Background monitor (user-level scheduled task) | Not required |

## Hard rules

1. Never terminate `svchost.exe`, `taskhostw.exe`, `csrss.exe`, `wininit.exe`, `winlogon.exe`, `lsass.exe`, `services.exe`.
2. Never stop or disable services listed in `config/service-protection.json` or matching its security-product patterns.
3. A service is never judged unnecessary only because it is stopped or not visibly used.
4. Before any service change: purpose, dependencies, dependents and hardware/feature evidence are checked;
   original start type and status are saved with a timestamped backup ID; a preview is shown; the user confirms.
5. No arbitrary command execution from config files or user input.
6. No blind registry edits. Registry changes (if any) are exported before modification.
7. Execution policy is never changed persistently.

## Reporting a problem

Open a GitHub issue with the relevant file from `logs/` (review it for host and user names first).
