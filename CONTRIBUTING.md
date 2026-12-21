# Contributing

## Report a device problem

Collect a diagnostic archive with **Diagnostics -> Export diagnostics** in the app, or run the [hardware report tool](Docs/hardware-tool.md). Review exported files before attaching them to a public issue. Include the exact model, BIOS version, macOS version, app and kext versions, requested action, and observed result. Note any differences between AC and battery power or before and after sleep.

Report security vulnerabilities privately through [SECURITY.md](SECURITY.md).

## Change device support

Inspect the target firmware's ACPI/WMI methods and upstream protocol references before changing hardware controls. Document units, valid ranges, response formats, and failure behavior. Similar marketing names never prove identical EC or WMI layouts.

Keep device-specific offsets, scales, and quirks in [hardware profiles](HardwareProfiles/README.md) or the matching platform backend. Sensor visibility and write authorization are independent. Profiles describe identity and named-field sensor reads. Control backends must discover a versioned firmware interface, validate its advertised ranges and readback, and define bounded recovery. Do not use firmware-content hashes, per-model write-enable flags or raw-offset AML writers to authorize controls.

Before marking any writable control verified, test range and step limits, firmware rejection, reset behavior, power-profile transitions, AC/battery changes, and sleep/wake. Stop testing immediately if a command causes an unexpected shutdown or loss of cooling.

## Code layout

Name files after their primary type or responsibility. Preserve stable identifiers, persisted preference keys, ABI selectors, wire formats, licenses, and upstream attribution when refactoring.

| Directory                                                         | Responsibility                                                                             |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `ReYogaSMC/Platform/`                                             | Firmware backends, lifecycle, telemetry, and controls                                      |
| `ReYogaSMC/SMC/`, `ReYogaSMC/WMI/`                                | VirtualSMC key contracts and WMI personalities                                             |
| `ReYogaSMC/ACPIExamples/`                                         | Reference ACPI samples for manual review                                                   |
| `ReYogaSMCApp/Application/`                                       | App startup, windows, menu bar, system monitor, and driver connection ownership            |
| `ReYogaSMCApp/Hardware/`                                          | Device state, capability checks, sensors, lighting, input, ACPI, and hardware transactions |
| `ReYogaSMCApp/Views/`                                             | SwiftUI pages, reusable components, dialogs, formatting, and status HUD                    |
| `ReYogaSMCApp/Events/`, `Preferences/`, `Diagnostics/`, `System/` | Event mappings, preferences, release/update services, report collection, and macOS actions |
| `ReYogaSMCApp/Shared/` | Shared types, error definitions, configuration constants, and localization helpers |
| `ReYogaSMCFanHelper/`                                             | Root fan-authorization broker and XPC client (no firmware commands)                        |
| `ReYogaSMCHelper/`                                                | Legacy login item helper for macOS 11 and 12                                               |
| `ReYogaSMCUpdateInstaller/`                                       | One-shot privileged installer and recovery executable for signed updates                   |

Views receive explicit state and actions. Hardware modules must not discover `AppDelegate` or present dialogs. Maintain one owner for each connection, queue, and mutable state. When adding, moving, or renaming source files, update physical Xcode groups and target membership in `ReYogaSMC.xcodeproj/project.pbxproj`, `Scripts/test-support.sh`, and affected tests.

Add all user-facing strings to `en.lproj`, `vi.lproj`, and `zh-Hans.lproj`. Existing English message keys may be returned by services and localized at display time. Keep format specifiers, IORegistry keys, ACPI method names, and log identifiers unchanged.

## Build and test

Building the app and kext requires macOS with Xcode and its command-line tools. Check [Scripts/dependencies.json](Scripts/dependencies.json) before updating pinned dependencies; `Scripts/bootstrap.sh` rejects modified SDK files and checksum mismatches.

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

After changing any profile JSON under `HardwareProfiles/`, run `python3 Scripts/generate_firmware_profiles.py` before `--check`. Never edit `ReYogaSMC/ReYogaFirmwareProfiles.hpp` by hand.

Tests should run production logic against independent fixtures. Source-wiring assertions do not substitute for runtime tests. Always report skipped tests and missing tools.

### Device-flow verification

```sh
python3 -B Scripts/check_device_flows.py
python3 -B Scripts/check_device_flows.py --native
```

`check_device_flows.py` requires macOS or Linux with Swift, a C++ compiler, `iasl`, and `acpiexec`. It runs production device and control replays and writes logs, source hashes, and a coverage matrix under `build/device-flows/`. Missing tools or unexpected skips fail the run.

`--native` additionally requires macOS with Xcode. It executes `Scripts/test-support.sh`, Debug and Release builds, and UI fixture renders in English (`en`), Vietnamese (`vi`), and Simplified Chinese (`zh-Hans`). Fixture replays and screenshots do not install kexts or validate physical hardware behavior; test hardware changes on the target laptop before claiming verification.

### Signing and packaging

```sh
bash Scripts/sign-app.sh 'Developer ID Application: Your Name (TEAMID)' build/Release
bash Scripts/package.sh Debug
bash Scripts/package.sh Release
python3 Scripts/release.py verify-assets
```

Reuse the same signing identity across app updates whenever possible; changing an ad-hoc signature can require granting macOS permissions again. Signing the app does not sign `ReYogaSMC.kext` or verify firmware behavior.

The app build compiles the standalone fan-authorization broker through `Scripts/build-fan-helper.sh` and the update installer through `Scripts/build-update-installer.sh`. `Scripts/sign-app.sh` signs nested executables before the outer bundle. Because fan authorization pins the app's code hash, any newly built or re-signed app requires administrator approval again. Native tests compile the XPC client and broker; real helper installation, approval/cancellation, reboot persistence, and fan response still require target macOS verification. Never run tests or Xcode as root to mask authorization errors.

Builds capture source snapshots (`build/Debug-source.json` and `build/Release-source.json`). Packaging rejects post-build source modifications and mismatched Debug/Release snapshots. `Scripts/release.py verify-assets` validates archive contents, bundle versions, and writes `BUILD_PROVENANCE.json` and `SHA256SUMS.txt` alongside packaged artifacts.

## Coordinated app and EFI driver updates

For the user-facing update and recovery workflow, see [Updates and EFI recovery](Docs/updates-and-recovery.md).

Signed updates verify an Ed25519 signature over `update.json` before extraction and again after administrator approval. Apple Developer ID signing is optional; trust is anchored by the Ed25519 public key embedded in the app (`ReYogaSMCApp/Update.xcconfig` / `REYOGA_UPDATE_PUBLIC_KEY`). Keep that key consistent across releases. If an installed app has an Apple Team ID, updates must preserve it. Never disable Gatekeeper or strip quarantine attributes to bypass signing errors.

Generate the release signing key once outside the repository and keep the private seed offline in protected storage:

```sh
swift Scripts/sign-update.swift --generate-key /protected/reyoga-update.key
REYOGA_UPDATE_PUBLIC_KEY='PUBLIC_KEY_PRINTED_ABOVE' bash Scripts/build.sh Release
bash Scripts/build-update-package.sh build/Release build/update
swift Scripts/sign-update.swift /protected/reyoga-update.key build/update/ReYogaSMC-Update-VERSION.zip build/update
```

Replace `VERSION` and paths with the release values, then publish `ReYogaSMC-Update-<VERSION>.zip`, `update.json`, and raw `update.sig` through the reviewed release process. The public key is not secret. Builds compiled without `REYOGA_UPDATE_PUBLIC_KEY` retain release checks and keep automatic update staging disabled.

## Pull requests and CI

Use the pull request template. Describe the problem, resulting behavior, verification performed, and remaining target-hardware checks. Keep logs, firmware dumps, build outputs, credentials, and scratch notes out of commits.

Use Conventional Commits (`feat(app): ...`, `fix(driver): ...`, `docs: ...`, `test: ...`). Add user-visible changes to the pending version section in [Changelog.md](Changelog.md) consolidated by root change, and leave published release sections untouched.

GitHub Actions (`.github/workflows/main.yml`) runs on `macos-15-intel` for pushes and pull requests across all branches. It executes `check_device_flows.py`, `test-support.sh`, Debug and Release builds, signing verification, three-language UI fixture renders (`en`, `vi`, `zh-Hans`), and packaging:

- Pull requests upload `ReYogaSMC-DEBUG` containing the Debug kext and app ZIPs. New commits cancel superseded runs.
- Non-PR pushes upload `ReYogaSMC-development` (Debug and Release packages, source manifests, checksums, and release plan), and upload `build-logs` on failure.
- Pre-releases (`alpha.N`, `beta.N`, `rc.N`) publish automatically when pushing a matching tag (such as `v2.2.2-beta.1`) or running the workflow manually with `prerelease_channel` set (auto-incrementing the number when omitted). Bundle versions stay numeric (`2.2.2`) for macOS kext compatibility, while `ReYogaPrereleaseTag` embeds the pre-release label into the app and archive names (`ReYogaSMC-2.2.2-beta.1-*.zip`). Pre-releases are marked `--prerelease` and never modify `main` or replace `Latest`.
- Pushes to `main` publish a stable release only after every test and build job passes and shipped files change. Documentation, test, and CI-only changes do not trigger a release. Release notes come from the matching version section in [Changelog.md](Changelog.md). Existing tags must match the expected commit before assets can be replaced.

### Release notes by version

Keep each prerelease in its own top-level changelog section, such as `## 2.2.2-beta.2`. The beta.2 release uses only that section; it never copies beta.1 notes. Bundle versions remain numeric, with the prerelease label supplied separately by the build.

Before publishing stable 2.2.2, add a separate `## 2.2.2` section containing the final curated summary. Stable notes do not include prerelease headings or automatically copied beta history. Release preparation fails when the required version section is missing.
