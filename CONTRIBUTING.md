# Contributing

## Report a device problem

Use the app's Diagnostics export or the [hardware tool](Docs/hardware-tool.md). Review files before sharing them. Include the model, BIOS, OS, app/kext versions, failing action and expected result. Note AC/battery and sleep/wake differences.

Report private security details through [SECURITY.md](SECURITY.md).

## Change device support

Read the relevant firmware methods and upstream protocol code before changing controls. Record units, allowed values, response format and failure behavior. Similar model names do not prove shared EC layouts.

Keep device-specific values in [hardware profiles](HardwareProfiles/README.md) or their backend. Sensor support and write permission are separate. Raw-offset bridges need complete hardware profiles and addresses. `verified_writes` stays zero until writes, readback and recovery have been checked on the target firmware.

For a writable control, check range/step, rejection, reset, power-profile changes, AC/battery and sleep/wake. Stop testing a command that caused shutdown or loss of cooling.

## Code layout

Use names that describe the file's main type or job. Keep stable IDs, persisted keys, wire formats, licenses and upstream credits unchanged during renaming.

| Directory | Contents |
| --- | --- |
| `ReYogaSMC/Platform/` | Firmware backends, lifecycle, telemetry and controls |
| `ReYogaSMC/SMC/`, `ReYogaSMC/WMI/` | VirtualSMC keys and WMI interfaces |
| `ReYogaSMC/ACPIExamples/` | ACPI samples for manual review |
| `ReYogaSMCApp/Application/` | App lifecycle, windows and driver connection ownership |
| `ReYogaSMCApp/Hardware/` | Device state, capability checks and hardware transactions |
| `ReYogaSMCApp/Views/` | UI, dialogs, formatting and HUD |
| `ReYogaSMCFanHelper/` | Root fan-authorization broker and its XPC client; no firmware transactions |
| `ReYogaSMCApp/Events/`, `Preferences/`, `Diagnostics/`, `System/` | Event mappings, app settings, report collection and macOS actions |

Views receive state and actions explicitly. Hardware code must not locate `AppDelegate` or open dialogs. Keep one owner for each connection, queue and mutable state. Update Xcode groups, target membership, script inputs and tests when moving a source file.

Translate UI labels, errors and status messages in `en.lproj`, `vi.lproj` and `zh-Hans.lproj`. Existing English message keys may be returned by services and translated where displayed. Keep format arguments, firmware keys, ACPI names and log identifiers unchanged.

## Build and test

Use macOS with Xcode for app/kext builds. Read [Scripts/dependencies.json](Scripts/dependencies.json) before replacing dependencies. Bootstrap rejects changed SDK files and mismatched cached bundles.

```sh
bash Scripts/bootstrap.sh
python3 -B -m unittest discover -s Tests -p "test_*.py" -v
python3 -B Scripts/generate_firmware_profiles.py --check
python3 -B Scripts/check_format.py
bash Scripts/test-support.sh
bash Scripts/build.sh Debug
bash Scripts/build.sh Release
git diff --check
```

When profile JSON changes, run `python3 Scripts/generate_firmware_profiles.py` before `--check`. Do not edit the generated header by hand.

Tests should execute production logic with independent inputs. A source-wiring check does not replace a runtime test. Report skipped tests and missing tools.

### Device flows

```sh
python3 -B Scripts/check_device_flows.py
python3 -B Scripts/check_device_flows.py --native
```

The first command needs macOS/Linux, Swift, a C++ compiler, `iasl` and `acpiexec`. It runs device/control replays and writes logs, source hashes and a feature matrix to `build/device-flows/`. Missing tools or incomplete results fail the run.

`--native` also requires macOS/Xcode. It runs support checks, Debug/Release builds and UI fixture renders in English and Vietnamese. Tests use sanitized or synthetic snapshots; they do not install a kext or certify physical device behavior. Check hardware changes on the target machine before calling them verified.

### Signing and packages

```sh
bash Scripts/sign-app.sh 'Developer ID Application: Your Name (TEAMID)' build/Release
bash Scripts/package.sh Debug
bash Scripts/package.sh Release
python3 Scripts/release.py verify-assets
```

Keep the same signing identity across app updates when possible. Ad-hoc builds may need privacy approval again. Signing does not sign the kext or test firmware behavior.

The app target builds the standalone fan broker through `Scripts/build-fan-helper.sh`. Sign that broker before the app; `sign-app.sh` includes it. Fan authorization pins the app's code hash, so a new or re-signed build needs administrator approval again. Native tests compile the XPC client/broker; installation, approval/cancellation, reuse after reboot and fan behavior still need a macOS target check. Do not run support tests or Xcode as root to conceal authorization failures.

Builds record source hashes. Packaging rejects source changes after a build and mismatched Debug/Release snapshots. Archives include source manifests; `BUILD_PROVENANCE.json` and `SHA256SUMS.txt` describe the packaged files.

## Pull requests

Use the PR template. Describe the problem, resulting behavior, relevant tests and remaining target checks. Keep logs, device dumps, build products, credentials and task notes out of commits.

Use Conventional Commits, such as `fix(driver): ...`, `feat(app): ...`, `docs: ...` or `test: ...`. Add notes to the pending version in [Changelog.md](Changelog.md); leave published release entries unchanged.

Pull requests and pushes to all branches run platform tests alongside native support checks and Debug/Release builds. The PR artifact `ReYogaSMC-DEBUG` contains only the two Debug ZIPs: one holds `ReYogaSMC.kext`, the other `ReYogaSMC.app`. New PR commits cancel older runs. CI checks the English, Vietnamese and Simplified Chinese UI fixtures after signing. Run the same rendering checks locally with `Scripts/check_device_flows.py --native`.

Pushes to `main` use the same checks and upload both configurations with checksums and source provenance in `ReYogaSMC-development`. Failed non-PR builds upload `build-logs`. Publishing waits for every test and the native build to pass. Release preparation requires clean source. Shipped changes can trigger a release; documentation, tests and CI changes alone do not. A manually increased project version takes precedence over the calculated version.

Release notes come from the versioned changelog section. Publishing creates the metadata commit, tag and release assets only after checks pass. Existing tags must match the expected source before a rerun can replace assets.

### Coordinated app and EFI driver updates

Automatic updates verify an Ed25519 release signature before extraction and again after administrator authorization. Apple Developer ID membership is optional. The first app build must come from a source the user trusts; its embedded public key establishes the update trust chain. Keep that key across releases. If an existing app has an Apple signing team, updates also preserve it. Do not disable Gatekeeper or remove quarantine to hide signing problems.

Generate a project signing key once, outside the repository. Never overwrite or publish the private seed:

```sh
swift Scripts/sign-update.swift --generate-key /protected/reyoga-update.key
REYOGA_UPDATE_PUBLIC_KEY='PUBLIC_KEY_PRINTED_ABOVE' bash Scripts/build.sh Release
bash Scripts/build-update-package.sh build/Release build/update
swift Scripts/sign-update.swift /protected/reyoga-update.key build/update/ReYogaSMC-Update-VERSION.zip build/update
```

Replace VERSION and the paths with the actual release values. Publish the ZIP, `update.json` and raw `update.sig` through the reviewed release process. The public key is not secret. Keep the private seed in protected storage with an offline backup. Builds without the public key retain release checks and disable automatic download/install. Developer ID signing and notarization can be added without replacing the Ed25519 signature.

The app must be installed at `/Applications/ReYogaSMC.app`. The user selects an EFI UUID, confirms mounting and installation, and approves the macOS administrator dialog. The bundled installer is copied to a root-owned temporary directory and its exact hash is checked before execution. That existing trusted helper verifies the signed archive; no downloaded installer script is executed. It checks archive bounds/paths/types before extraction, revalidates the target/configuration, and confirms the selected device again in the user session. Vault targets are rejected; OpenCore configuration is not rewritten.

The app quits before replacement so active cooling controls relinquish ownership. Root-owned journal and verified backups remain under `/Library/Application Support/ReYogaSMC/Update`. The root-owned `RecoveryInstaller` supports the UI recovery action and `restore DEVICE PARTITION_UUID` if the app cannot launch. No daemon is installed and the fan broker is not extended. Keep a separate bootable EFI backup. File/fault-injection tests do not certify physical power-loss recovery, FAT durability or boot behavior on a target device.
