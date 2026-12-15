# Updates and EFI recovery

ReYogaSMC separates release checks from installation. Nothing is downloaded or installed automatically.

## Release checks and manual updates

**Settings -> Updates** shows the installed app build, the loaded driver version, and the last successful check time.

- **Automatically check for updates** queries GitHub Releases at most once every 24 hours (1-hour retry floor) using the repository's numeric ID over HTTPS (`api.github.com` / `github.com`), capped at 1 MiB.
- **Check Now** runs a check immediately and offers **View Release** when a newer tag exists.

Manual updates work on every build, including OpenCore Vault setups and builds without a release verification key:

1. Back up your EFI partition and download matching `ReYogaSMC-<version>-RELEASE.zip` and `ReYogaSMC-App-<version>-RELEASE.zip` archives from [Releases](https://github.com/hoaug-tran/ReYogaSMC/releases/latest).
2. Quit ReYogaSMC so active fan controls return to Auto.
3. Replace `EFI/OC/Kexts/ReYogaSMC.kext` and `/Applications/ReYogaSMC.app`.
4. Reboot and check **Diagnostics** for matching versions.

## Signed app and EFI driver updates

Builds compiled with `ReYogaUpdatePublicKey` can verify and install paired app and kext updates from releases that ship `update.json`, `update.sig`, and `ReYogaSMC-Update-<version>.zip`. Builds without a public key keep **Prepare update** disabled.

### Requirements

- App installed at `/Applications/ReYogaSMC.app`.
- Separate bootable EFI backup on another disk or USB drive.
- OpenCore `Misc -> Security -> Vault` set to `Optional`, with no `vault.plist` or `vault.sig` in `EFI/OC/`.
- Exactly one enabled `org.reyoga.ReYogaSMC` entry under `Kernel -> Add` with a top-level `.kext` bundle path and `Arch` set to `Any` or `x86_64`.

Vault configurations and non-standard entries are rejected without modifying `config.plist`.

### Verification model

The app checks the Ed25519 signature (`update.sig`) over `update.json` and verifies the archive SHA-256 and byte length before offering installation. After administrator approval, ReYogaSMC copies its own bundled `org.reyoga.ReYogaSMC.UpdateInstaller` binary to a root-owned temp directory (`/private/var/tmp/ReYogaInstall.*`), verifies its SHA-256, and re-verifies the signature, archive hash, and ZIP entry paths before extracting.

No downloaded installer script runs, and no launch daemon is installed. If `/Applications/ReYogaSMC.app` has an Apple signing Team ID, the replacement app must preserve it.

### Install steps

1. Open **Settings -> Updates** and click **Prepare update**.
2. Expand **EFI and OpenCore** and click **Find EFI partitions**.
3. Pick your OpenCore EFI partition (`diskXsY` and GPT `DiskUUID`).
4. Click **Mount selected EFI...** if it is not mounted yet. Mounting changes no files.
5. Optionally click **Inspect OpenCore configuration...** to check `config.plist` read-only.
6. Click **Install app and driver...**, confirm the warning, and approve the administrator prompt. ReYogaSMC quits before files change so cooling returns to Auto.
7. Confirm the partition UUID in the installer prompt, then reboot after completion and verify both versions in Diagnostics.

## Read-only OpenCore inspection

**Inspect OpenCore configuration...** reads any `config.plist` you pick (1 MiB cap, no symlink traversal) without mounting partitions or writing files. It reports matching ReYogaSMC kext paths, on-disk `CFBundleVersion`, enabled state, `Arch`, `MinKernel`/`MaxKernel`, and Vault status. Inspecting a folder does not prove macOS booted from that partition.

## Backups and interrupted-update recovery

During installation, the root installer writes verified backups and a root-owned journal under `/Library/Application Support/ReYogaSMC/Update/`:

```text
/Library/Application Support/ReYogaSMC/Update/
  RecoveryInstaller
  Backup/
    state.json
    Previous.app
    Previous.kext
```

Whenever `state.json` is in a restorable phase (including `installed`, `replacing-driver`, `restoring`, or `recovery-required`), **Restore previous version...** appears under **Settings -> Updates -> EFI and OpenCore**, independent of the reboot notice. Select the original EFI partition, click **Restore previous version...**, approve administrator access, and reboot.

If the app cannot launch after an interrupted update, run the recovery tool from Terminal with the original EFI device and partition UUID from `diskutil list` and `diskutil info`:

```sh
sudo "/Library/Application Support/ReYogaSMC/Update/RecoveryInstaller" restore diskXsY PARTITION_UUID
```

`RecoveryInstaller` verifies backup digests, partition UUID, OpenCore configuration, and driver filename before restoring. Keep a separate bootable EFI backup; automated fault tests do not certify physical power-loss or FAT filesystem durability.

See [CONTRIBUTING.md](../CONTRIBUTING.md#coordinated-app-and-efi-driver-updates) for signing and packaging update releases.
