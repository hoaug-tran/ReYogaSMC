# Updates and EFI recovery

ReYogaSMC separates release checks from installation. Nothing downloads or installs automatically.

## Release checks and manual updates

**Settings > Updates** shows the installed app build, the loaded driver version, and the last successful check time.

- **Automatically check for updates** checks GitHub Releases at most once every 24 hours (1-hour retry floor) by numeric repository ID over HTTPS (`api.github.com` / `github.com`), capped at 1 MiB.
- **Update channel** picks what a check offers. **Releases** reads GitHub's latest release, which is never a pre-release. **Pre-releases** reads the 20 most recent releases and offers the newest one, beta or stable, for example `2.2.2-beta.5` over `2.2.2-beta.4`, then `2.2.2` once it is published. Pre-release builds start on **Pre-releases**; other builds start on **Releases**.
- **Check now** runs immediately and shows **View release…** when a newer tag is available.

Manual updates work on every build, including OpenCore Vault setups and builds without a release verification key:

1. Back up your EFI partition and download matching `ReYogaSMC-<version>-RELEASE.zip` and `ReYogaSMC-App-<version>-RELEASE.zip` archives from [Releases](https://github.com/hoaug-tran/ReYogaSMC/releases/latest).
2. Quit ReYogaSMC so active fan controls return to Auto.
3. Replace `EFI/OC/Kexts/ReYogaSMC.kext` and `/Applications/ReYogaSMC.app`.
4. Reboot and confirm matching versions in Diagnostics.

The driver reports its release, and the app compares it with its own. A different release within two versions shows a warning on Overview and in Diagnostics. A driver more than two releases away, or one built before 2.2.2 that does not report its release, keeps firmware controls off until the matching kext is installed and loaded; sensors and monitoring keep working.

## Signed app and EFI driver updates

Builds compiled with `ReYogaUpdatePublicKey` can verify and stage paired app and kext updates from stable releases shipping `update.json`, `update.sig`, and `ReYogaSMC-Update-<version>.zip`. Pre-releases are installed manually. Builds without a public key keep **Prepare update** disabled.

Requirements:

- App installed at `/Applications/ReYogaSMC.app`, plus a separate bootable EFI backup.
- OpenCore `Misc > Security > Vault` set to `Optional`, with no `vault.plist` or `vault.sig` files in `EFI/OC/`.
- Exactly one enabled `org.reyoga.ReYogaSMC` entry under `Kernel > Add` using a top-level `.kext` bundle path and `Arch` set to `Any` or `x86_64`.

> [!IMPORTANT]
> OpenCore Vault configurations and non-standard kext entries are rejected without modifying `config.plist`.

Before offering installation, the app verifies the Ed25519 signature (`update.sig`) over `update.json` and checks the archive SHA-256 and byte length. After administrator approval, ReYogaSMC copies its bundled `org.reyoga.ReYogaSMC.UpdateInstaller` binary into a root-owned temp directory (`/private/var/tmp/ReYogaInstall.*`), checks its SHA-256, and re-verifies the signature, archive hash, and ZIP entry bounds before extracting. No downloaded script executes, no launch daemon is installed, and any existing Apple signing Team ID on `/Applications/ReYogaSMC.app` must be preserved.

1. Open **Settings > Updates** and click **Prepare update**.
2. Expand **EFI and OpenCore** and click **Find EFI partitions**, then select your OpenCore EFI as **EFI target** (`diskXsY`; the GPT `DiskUUID` shows on hover).
3. Click **Mount...** if it is not already mounted (mounting changes no files).
4. Optionally click **Inspect OpenCore configuration...** to check `config.plist` read-only.
5. Click **Install app and driver...**, confirm the warning, and approve the administrator dialog. ReYogaSMC quits before files change so cooling returns to Auto.
6. Confirm the partition UUID in the installer prompt, reboot after completion, and check both versions in Diagnostics.

## Read-only OpenCore inspection

**Inspect OpenCore configuration...** reads any `config.plist` you choose (1 MiB cap, no symlink traversal) without mounting partitions or editing files. It lists each ReYogaSMC kext entry with its on-disk version, enabled state, `Arch` and `MinKernel`/`MaxKernel`, marks whether the version matches the app, and shows the Vault mode. Inspecting a folder does not confirm that macOS booted from that partition.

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

Whenever `state.json` is in a restorable phase (`installed`, `replacing-driver`, `restoring`, `recovery-required`, and related staged phases), **Restore previous version...** appears under **Settings > Updates > EFI and OpenCore**, independent of the reboot notice. Select the original EFI partition, click **Restore previous version...**, approve administrator access, and reboot.

If the app cannot launch after an interrupted update, run the root recovery tool directly from Terminal using the original EFI device and partition UUID from `diskutil list` and `diskutil info`:

```sh
sudo "/Library/Application Support/ReYogaSMC/Update/RecoveryInstaller" restore diskXsY PARTITION_UUID
```

`RecoveryInstaller` verifies backup digests, partition UUID, OpenCore configuration, and driver filename before restoring.

The installer rechecks the partition UUID and mount path after mounting. If this verification fails, it requests unmount of its private mount path and reports the original verification error. Pre-existing mounts remain mounted. Cleanup uses normal unmount; a busy filesystem can prevent it from succeeding.

> [!WARNING]
> Rollback cannot protect against power loss while files are being copied to the EFI partition. Always keep a separate bootable EFI backup.

See [CONTRIBUTING.md](../CONTRIBUTING.md#coordinated-app-and-efi-driver-updates) for signing and packaging update releases.
