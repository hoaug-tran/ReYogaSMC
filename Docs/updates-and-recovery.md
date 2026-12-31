# Updates and EFI recovery

ReYogaSMC separates release checks from installation. Nothing downloads or installs automatically.

## Release checks and manual updates

**Settings > Updates** shows the installed app build, the loaded driver version, and the last successful check time.

- **Automatically check for updates** checks GitHub Releases over HTTPS at most once every 24 hours (1-hour retry floor).
- **Update channel** picks what a check offers. **Releases** reads the tag that `github.com/<owner>/<repository>/releases/latest` redirects to. That page is never a pre-release and does not count against GitHub's API limit of 60 requests an hour, which every Mac behind one public address shares. **Pre-releases** reads the 20 most recent releases from `api.github.com` by numeric repository ID, capped at 1 MiB, and offers the newest one, beta or stable, for example `2.2.2-beta.5` over `2.2.2-beta.4`, then `2.2.2` once it is published. Pre-release builds start on **Pre-releases**; other builds start on **Releases**.
- **Check now** runs immediately and shows **View release…** when a newer tag is available.

Manual updates work on every build, including OpenCore Vault setups and builds without a release verification key:

1. Back up your EFI partition and download matching `ReYogaSMC-<version>-RELEASE.zip` and `ReYogaSMC-App-<version>-RELEASE.zip` archives from [Releases](https://github.com/hoaug-tran/ReYogaSMC/releases/latest).
2. Quit ReYogaSMC so active fan controls return to Auto.
3. Replace `EFI/OC/Kexts/ReYogaSMC.kext` and `/Applications/ReYogaSMC.app`.
4. Reboot and confirm matching versions in Diagnostics.

The driver reports its release, and the app compares it with its own. A different release within two versions shows a warning on Overview and in Diagnostics. A driver more than two releases away, or one built before 2.2.2 that does not report its release, keeps firmware controls off until the matching kext is installed and loaded; sensors and monitoring keep working.

## Signed app and EFI driver updates

**Prepare update** downloads, verifies and installs the app and the kext from the latest stable release as one pair. It needs a release that ships `update.json`, `update.sig` and `ReYogaSMC-Update-<version>.zip`. Pre-releases are installed manually. Builds without a public key keep **Prepare update** disabled.

Requirements:

- App installed at `/Applications/ReYogaSMC.app`. A copy elsewhere shows **Move ReYogaSMC to Applications before updating the app and driver.**
- A separate bootable EFI backup.
- OpenCore `Misc > Security > Vault` set to `Optional`, with no `vault.plist` or `vault.sig` files in `EFI/OC/`.
- Exactly one enabled `org.reyoga.ReYogaSMC` entry under `Kernel > Add` using a top-level `.kext` bundle path and `Arch` set to `Any` or `x86_64`.

> [!IMPORTANT]
> OpenCore Vault configurations and non-standard kext entries are rejected without modifying `config.plist`.

### Steps

1. Open **Settings > Updates** and click **Prepare update**.
2. Wait for the download and verification. The bar shows the size received, the speed and the time left.

   <img src="../Assets/Screenshots/update-download-dark.png" alt="Update download with size received, speed and time left" width="680">

3. **EFI and OpenCore** opens and lists the EFI partitions. The partition OpenCore started from is selected and marked **(OpenCore started from it)**. Choose another one only if you boot OpenCore from a different disk.

   <img src="../Assets/Screenshots/update-target-dark.png" alt="Verified package with the EFI partition OpenCore started from preselected" width="680">

4. Click **Mount...** unless the partition is already mounted. The app reads its `config.plist` before it starts the installer, and stops with a message if the partition is not mounted. **Inspect OpenCore configuration...** is optional and read-only. Neither changes files.
5. Click **Install app and driver...**, confirm the warning and approve the administrator dialog. ReYogaSMC quits before files change, so cooling returns to Auto.
6. Confirm the partition UUID in the installer prompt. When the installer reports the result, ReYogaSMC opens again.
7. Restart, then check both versions in Diagnostics.

The update keeps running while you open other pages or close the window; reopen Settings to see its progress. **Cancel** stops it at any point before the administrator dialog and deletes the partial download.

### What the app checks

| Stage | Status shown | Checks and limits |
| --- | --- | --- |
| Release | Checking the latest release... | `update.json` and `update.sig` of the latest stable release from `github.com`, 25 seconds per request. The package comes from the tag the signed manifest names. |
| Manifest | Checking the latest release... | Ed25519 signature of `update.json` against the key built into the app. The version must be newer than the installed app. |
| Space | | The temporary folder needs three times the package size: the download, its staged copy and the extracted payload. |
| Download | Downloading 2.2.3 (3 MB)... | Size, speed and time left. A transfer that receives nothing for 60 seconds counts as interrupted. Idle sleep is held off during the download. |
| Package | Verifying the update package... | Byte length and SHA-256 from the signed manifest, read in chunks. |
| Target | Looking for EFI partitions... | Partitions of type EFI on physical disks. OpenCore's `boot-path` variable names the partition it started from. |
| Install | Checking installation target... | The partition is mounted. Partition UUID and type, OpenCore Vault mode and exactly one enabled ReYogaSMC entry. The `config.plist` hash binds the installer to the reviewed file. |

### Network failures

Lost connections, timeouts, DNS failures and GitHub server errors (HTTP 5xx) are retried automatically after 2, 5 and 15 seconds. A retried download continues from the bytes already received when GitHub allows it. The status shows **Connection interrupted. Retrying in 5 s (attempt 2 of 3)...**.

When the retries run out, the status names the likely cause and **Resume download** continues from the received bytes:

| Status | Cause |
| --- | --- |
| No internet connection. Connect to a network, then try again. | The Mac is offline. |
| The connection to GitHub was lost. Try again or resume the download. | The transfer stopped or timed out. |
| GitHub could not be reached. Check the network, proxy or firewall. | DNS failure or a blocked host. |
| A secure connection to GitHub failed. Check the date and time, proxy or network filter. | TLS failure, often a wrong clock or an intercepting proxy. |
| GitHub is limiting requests from this network. Try again after 14:05. | HTTP 429, or 403 with no requests left. Not retried. |
| The update file is missing from the release. Try again later. | HTTP 404, usually while a release is still uploading. |
| The update package failed verification. | Size or SHA-256 mismatch. The file is deleted and nothing is installed. |

### Free space

The app checks free space before the download. The installer checks again before it copies the archive and before it extracts it. Before any file changes, it checks:

- the backup folder, for copies of the installed app and kext;
- the volume of `/Applications`, for the new app;
- the EFI partition, for the new kext.

A short volume stops the update with **Not enough free space on <volume>: <needed> needed, <available> available. No files were changed.** Restoring a backup runs the same check.

### Installation and rollback

The installer runs as root. After administrator approval, ReYogaSMC copies its bundled `org.reyoga.ReYogaSMC.UpdateInstaller` binary into a root-owned temporary folder (`/private/var/tmp/ReYogaInstall.*`) and checks its SHA-256. The installer then:

1. waits for ReYogaSMC to quit and holds a lock, so only one install or restore runs at a time;
2. checks the signature, the archive hash and the ZIP entry bounds again before extracting;
3. asks you to confirm the EFI partition UUID;
4. unmounts the partition if it is mounted, mounts it at a private path and checks that its UUID and OpenCore configuration still match what the app reviewed;
5. checks free space, backs up the installed app and kext, and copies the new app and kext next to them. It verifies every copy. Until this is done, the installed files and the previous backup stay as they are;
6. puts the new backup in place, records each phase in a journal and replaces the kext, then the app. Where the volume supports it, each bundle is swapped atomically, so the old copy stays in place until the new one is complete;
7. compares the installed bundles with the signed payload hashes.

If a step fails before the replacement starts, nothing is replaced. If a later step fails, the installer restores the app and kext it was replacing, and the backup from the update before stays available for **Restore previous version...**. If the restore also fails, the journal stays in `recovery-required` and **Restore previous version...** appears. No downloaded script runs, and no launch daemon is installed. An existing Apple Team ID on `/Applications/ReYogaSMC.app` must be preserved.

## Read-only OpenCore inspection

**Inspect OpenCore configuration...** reads any `config.plist` you choose (1 MiB cap, no symlink traversal) without mounting partitions or editing files. It lists each ReYogaSMC kext entry with its on-disk version, enabled state, `Arch` and `MinKernel`/`MaxKernel`, marks whether the base version matches the app, and shows the Vault mode. The kext stores no pre-release label, so `2.2.4-beta.1` and `2.2.4` show the same base version. Inspecting a folder does not confirm that macOS booted from that partition.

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

The journal is root-owned and readable by your account, so the app can show these controls. The next install replaces a journal in `installed` or `restored`, even after you replaced the kext or app by hand or moved OpenCore to another EFI partition. An unfinished journal still requires its original partition and driver filename.

If the app cannot launch after an interrupted update, run the root recovery tool directly from Terminal using the original EFI device and partition UUID from `diskutil list` and `diskutil info`:

```sh
sudo "/Library/Application Support/ReYogaSMC/Update/RecoveryInstaller" restore diskXsY PARTITION_UUID
```

`RecoveryInstaller` verifies backup digests, partition UUID, OpenCore configuration, and driver filename before restoring. It also checks that the installed app and kext are the pair from the update or from the backup. If you replaced either by hand, it stops and changes nothing.

The installer rechecks the partition UUID and mount path after mounting. If this verification fails, it requests unmount of its private mount path and reports the original verification error. The partition stays unmounted after an install or restore, including a mount you opened with **Mount...**. Cleanup uses normal unmount; a busy filesystem can prevent it from succeeding.

> [!WARNING]
> Rollback cannot protect against power loss while files are being copied to the EFI partition. Always keep a separate bootable EFI backup.

See [CONTRIBUTING.md](../CONTRIBUTING.md#coordinated-app-and-efi-driver-updates) for signing and packaging update releases.
