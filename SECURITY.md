# Security policy

## Reporting a vulnerability

Do not post credentials, unredacted firmware dumps, or working exploits in public issues or discussions. Use GitHub's private vulnerability reporting when available. Otherwise, open an issue requesting a private contact channel without including sensitive details.

Include the affected versions, subsystem or interface, impact, and a minimal reproduction. Report unexpected hardware shutdowns or loss of cooling promptly, and stop using the affected control while it is investigated.

## Privilege boundaries

### Fan-authorization broker

ThinkPad fan control authorization uses a root launch daemon (`org.reyoga.ReYogaSMC.FanAuthorization`) installed after macOS administrator approval:

- Its root-owned launch job pins the requesting app's code hash and macOS user.
- Each XPC request verifies the live peer signature through its OS audit token.
- The kernel matches the full audit token (including PID version) against the registered app userclient so a reused PID cannot inherit a grant.
- Grants expire when that userclient closes and never permit raw EC access.
- The broker accepts no shell commands, file paths, firmware offsets, or caller-supplied identities.

Because ad-hoc development builds change code hashes on rebuild, updating or re-signing the app requires administrator approval again.

To remove persistent fan authorization, quit ReYogaSMC first so cooling returns to BIOS Auto, then run:

```sh
sudo launchctl bootout system/org.reyoga.ReYogaSMC.FanAuthorization
sudo rm -f /Library/LaunchDaemons/org.reyoga.ReYogaSMC.FanAuthorization.plist /Library/PrivilegedHelperTools/org.reyoga.ReYogaSMC.FanAuthorization
```

Deleting `ReYogaSMC.app` alone does not remove this launch daemon. Reopening the app can request administrator approval to install it again.

### Legacy registry requests and sleep transitions

Legacy IORegistry requests for raw EC reads, fan writes, numeric DYTC commands, PSC commands, and thermal-protection overrides require administrator privileges. This does not widen the fan-authorization broker's scope.

The driver rejects firmware control requests while macOS is asleep. Closing a sleeping userclient releases its session without repeating the power transition's firmware restoration.

### Signed updates and recovery

Coordinated app and EFI driver updates verify an Ed25519 release signature before extraction and again inside the root-owned one-shot installer (`org.reyoga.ReYogaSMC.UpdateInstaller`). No downloaded installer script is executed, no persistent daemon is installed, and OpenCore Vault targets are rejected without modifying files.

Update recovery remains available for interrupted replacements and failed restorations independently of the staged-update reboot notice. Recovery verifies a bounded, root-owned transaction journal (`/Library/Application Support/ReYogaSMC/Update/Backup/state.json`), backup digests, and the original partition UUID and driver filename before restoring files. See [Updates and EFI recovery](Docs/updates-and-recovery.md) for the full contract.
