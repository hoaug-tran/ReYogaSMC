# Security policy

## Reporting a vulnerability

> [!CAUTION]
> Do not post credentials, unredacted firmware dumps, or working exploits in public issues or discussions.

Use GitHub's private vulnerability reporting when enabled. Otherwise, open an issue requesting a private contact channel without sharing sensitive details. Include affected versions, the interface involved, impact, and a minimal reproduction. Report unexpected hardware shutdowns or loss of cooling promptly and stop using the affected control while it is investigated.

## Diagnostic exports

The app sanitizes its staged diagnostic ZIP before saving: serial identifiers, recognized credentials, network hardware addresses and Wi-Fi network names are masked across reports, copied logs, command output and exported AML strings. Paths, boot arguments, firmware identifiers and other hardware evidence remain available. Original local files are unchanged. A sanitization failure aborts export without replacing an existing ZIP; unlabelled free-form secrets may still require manual review. See [collection and redaction scope](Docs/monitoring-and-diagnostics.md#diagnostics-export-and-live-log).

This policy applies to the app's diagnostic ZIP, not raw files collected separately or exports from `Scripts/hardware_support.py`.

## Fan-authorization broker

Manual fan levels and Custom Curve on ThinkPad, Legion, LOQ and IdeaPad use a root launch daemon (`org.reyoga.ReYogaSMC.FanAuthorization`) installed via the macOS administrator dialog:

- Its root-owned launch job pins the requesting app's code hash and macOS user.
- Each XPC call checks the live peer signature using its OS audit token.
- The kernel matches the full audit token (including PID version) against the registered userclient so a reused PID cannot inherit a grant.
- Grants end when that userclient closes and never allow raw EC access. The broker accepts no shell commands, paths, offsets, or caller-supplied identities.

Because ad-hoc development builds change code hashes on rebuild, updating or re-signing the app requires administrator approval again. To remove persistent authorization, quit ReYogaSMC first so cooling returns to BIOS Auto, then run:

```sh
sudo launchctl bootout system/org.reyoga.ReYogaSMC.FanAuthorization
sudo rm -f /Library/LaunchDaemons/org.reyoga.ReYogaSMC.FanAuthorization.plist /Library/PrivilegedHelperTools/org.reyoga.ReYogaSMC.FanAuthorization
```

Deleting `ReYogaSMC.app` alone does not remove this launch daemon. Reopening the app can ask to install it again.

## Legacy requests, sleep, and update recovery

Legacy IORegistry requests for raw EC or BIOS queries, unvalidated battery, LED, or audio diagnostic mutations, fan writes, numeric DYTC commands, PSC commands, and thermal-protection overrides require administrator privileges without widening the fan broker's scope. Firmware control requests are rejected while macOS is asleep, and closing a sleeping userclient releases its session without repeating power-transition restoration.

Coordinated app and EFI driver updates verify an Ed25519 release signature before extraction and again inside the root-owned one-shot installer (`org.reyoga.ReYogaSMC.UpdateInstaller`). No downloaded script runs, no launch daemon is installed, and OpenCore Vault targets are rejected without modifying files. Recovery remains available for interrupted replacements and failed restorations independently of the reboot notice, verifying a bounded root-owned journal (`/Library/Application Support/ReYogaSMC/Update/Backup/state.json`), backup digests, partition UUID, and driver filename before restoring files. See [Updates and EFI recovery](Docs/updates-and-recovery.md).
