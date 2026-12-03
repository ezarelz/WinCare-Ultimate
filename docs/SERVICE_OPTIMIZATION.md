# Service Optimization

How WinCare decides which services, startup entries and scheduled tasks it may change, and how every
change is undone.

## Decision flow for one service

1. **Protected?** Services in `config/service-protection.json` (boot/core, logon/shell, networking,
   storage, security, update/deployment, audio) and any name matching a security-product pattern are
   refused in every profile and in the single-service actions.
2. **Installed and above the target?** A service that is missing, or already at or below the target start
   type, is skipped.
3. **Evidence check passes?** Each candidate in `config/optimization-profiles.json` names a check:

   | Check | Passes when |
   |---|---|
   | `none` | Always (feature with no hardware dependency, e.g. telemetry, retail demo) |
   | `ssdOnly` | Every physical disk reports MediaType SSD |
   | `noPrinters` | Only virtual printers exist (Print to PDF, XPS, OneNote, Fax). Print to PDF stops while Spooler is disabled: shown in the preview. |
   | `noFaxPrinter` | No modem (Win32_POTSModem) |
   | `noBluetoothAdapter` | No PnP device of class Bluetooth |
   | `noBiometricDevice` | No PnP device of class Biometric |
   | `noTouchOrPen` | No HID digitizer (usage page 0x0D) |
   | `noSensors` | No PnP device of class Sensor |
   | `noXboxApps` | Xbox app / Gaming app not installed and no Xbox accessory present |
   | `notDomainManaged` | PC is not domain-joined |
   | `userOptIn` | Never automatic: asked separately (Windows Search) |

   A service that is currently stopped is **not** treated as unnecessary for that reason alone.
4. **Dependents.** For the Disabled target, every dependent service must itself be Disabled or part of the
   same change set; otherwise the candidate is skipped with the dependent's name.
5. **Backup, preview, YES.** The full plan (service, current start type, decision, reason, evidence) is
   shown. Nothing changes until YES is typed. The original start type and state are written to the backup
   file *before* each change.

## Profiles

| Profile | Target | Notes |
|---|---|---|
| Safe | none | Startup and temp cleanup only |
| Balanced | Manual + stop | Manual services still start when Windows or an app needs them |
| Aggressive | Disabled + stop | Restore point required (or explicit consent if System Protection is off); optional telemetry/maps scheduled tasks disabled |

## Startup entries

Read from HKCU/HKLM `Run`, HKLM `WOW6432Node\...\Run` and both Startup folders. Enabled state is the
`Explorer\StartupApproved` value, exactly as in Task Manager (byte 0 even = enabled, odd = disabled).
Disabling writes that value; the Run entry is never deleted.

Recommendations:

- **Disable**: the program file no longer exists (broken entry), or the entry matches
  `startupKnownOptional` (apps that work normally when opened manually, e.g. Spotify, Discord, Steam,
  Edge startup boost, updaters).
- **Keep**: security software, hardware/driver utilities (audio, graphics, touchpad), file sync.
- **Review**: everything else. WinCare does not guess.

## Scheduled tasks

Only app tasks (outside `\Microsoft\`) and the optional Microsoft tasks listed in
`scheduledTaskCandidates` are shown. Windows system tasks are never offered.

## Backup and restore

`backups/WC-yyyyMMdd-HHmmss-xxxx.json` holds one record per change:

```json
{ "Kind": "Service", "Name": "SysMain", "OriginalStartMode": "Auto", "OriginalState": "Running",
  "NewStartMode": "Manual", "Applied": true, "Stopped": true, "Error": null }
```

Restore (`[14]`, Services `[15]`, or `-Restore -BackupId <id>`) sets each original start type with
`sc.exe config`, restarts services that were running, rewrites the original StartupApproved bytes
(or removes the value if there was none), and re-enables or disables tasks. `-WhatIf` previews it.

Temp file cleanup is not reversible (temporary data only) and only removes files older than 48 hours.
