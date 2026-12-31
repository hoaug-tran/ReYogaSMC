# Contributing

## Start from the current develop branch

All contributors, including maintainers, must base new work on the upstream `develop` branch and open pull requests against `develop`. Fork this repository first when contributing from another account. Do not start from `main`, a release tag, an old local branch, or another contributor's unfinished feature branch unless the pull request explicitly documents that dependency.

Configure the remotes in your fork once. `origin` is your writable fork; `upstream` is this repository. Replace `YOUR_ACCOUNT` before running these commands:

```sh
git clone https://github.com/YOUR_ACCOUNT/ReYogaSMC.git
cd ReYogaSMC
git remote add upstream https://github.com/hoaug-tran/ReYogaSMC.git
git remote -v
```

Before you start work, commit or stash your changes, fetch both remotes and fast-forward your local `develop` to upstream `develop`. A fetch alone does not update the checked-out branch.

```sh
git status --short --branch
git fetch upstream --prune --tags
git fetch origin --prune
git switch develop
git pull --ff-only upstream develop
```

If local `develop` does not exist, create it with `git switch --track -c develop upstream/develop` before the pull. Maintainers working directly in this repository may use `origin` in place of `upstream` when `git remote -v` confirms that it points here. If the fast-forward pull fails, stop and inspect the divergence; do not force-reset the branch.

For a new task, create a focused branch from the updated local `develop`:

```sh
git switch -c feature/short-task-name
```

For an existing task, return to its feature branch after updating local `develop`, then integrate `upstream/develop`. Prefer `git merge upstream/develop` on a shared branch. Rebase only your own unshared branch, or coordinate a published history rewrite with everyone using it. Resolve conflicts by checking both intended behaviors and rerun the affected checks.

Fetch and update local `develop` again before requesting final review. If upstream changes after validation, integrate the new base and rerun checks affected by that change. Record the exact base and tested head revisions in the pull request. Validation applies to those revisions, not to future commits.

## Coordinate work across developers

- Give each task a clear scope, owner, acceptance criteria, and expected branch. Agree on ownership before two developers edit the same code or protocol. Use separate clones or Git worktrees for concurrent tasks; do not switch branches or run competing index/staging operations in a shared worktree.
- Keep one responsibility per pull request. Split independent changes into separate commits. For dependent pull requests, state the dependency, target branch, merge order, and required revalidation after the earlier change lands.
- Discuss changes to app/driver ABI, persisted settings, capability state, firmware commands, timing, ownership, queues, locks, sleep/wake behavior, or recovery before implementing them. Update declarations, implementations, callers, tests, fixtures, localizations, Xcode target membership, and build scripts together. Preserve compatibility with supported older app/driver combinations, or version and document the incompatible contract.
- Read the implementation and affected callers before editing. For every control, trace discovery, availability, input validation, firmware call, status decoding, readback, persistence, restoration, failure, disconnect, sleep/wake, and teardown. Independently advertised attributes must remain independently usable and recoverable. A failed response may follow an applied firmware write; retain recovery state until restoration is confirmed according to the interface's actual guarantees.
- Fix each confirmed nontrivial defect with a regression test that executes production behavior and fails before the fix. Cover missing/read-only peers, boundary values, partial success, retries, stale asynchronous completions, and lifecycle transitions when relevant. Do not replace the failing path with an unconditional-success mock or weaken assertions to make the suite pass.
- Separate formatting/moves from behavior changes. Do not include unrelated cleanup, credentials, private firmware dumps, or local environment files. Generate derived profiles through their generator. Keep published changelog sections immutable; add fixes under the pending version.
- Request an independent review for kernel, firmware, authorization, lifecycle, recovery, or release changes. Give reviewers the exact diff and test results. Check each finding against the current source, record the outcome, and have any resulting behavior change reviewed again. Resolve correctness and safety findings before merge.
- Never change another developer's commits or force-push their branch without coordination. When an authorized rewrite is necessary, preserve a local recovery ref and use `--force-with-lease` with the expected remote commit; a lease rejection requires fetching and reviewing the intervening changes. Do not bypass it with `--force`.

## Commit and pull-request handoff

Use Conventional Commits: `type(optional-scope): imperative description`. Use one type per commit, for example `feat(app): expose Custom thermal mode`, `fix(driver): restore only modified power limits`, `test: cover partial recovery`, or `docs: define contributor workflow`. Combined prefixes such as `test,docs:` are invalid. Group related test and documentation changes with their behavioral fix when that makes the commit independently reviewable. Use separate commits for independent changes.

Before staging, inspect `git status`, `git diff`, and the untracked-file list. Stage only intended paths. Inspect `git diff --cached` and run `git diff --cached --check` before committing. Fetch immediately before pushing so a changed remote branch is visible; ordinary pushes must fast-forward. Push to your fork and open a draft pull request against `hoaug-tran/ReYogaSMC:develop`, then mark it ready after checks and review are complete.

The pull request must state the problem, final behavior, compatibility impact, and exact verification performed. Include commands, exit codes, passed/failed/skipped counts, relevant compiler diagnostics, tested source revision, and outstanding target tests. Keep raw logs outside the source tree or in CI artifacts. Say which results come from source review, host replays, Debug and Release builds, UI renders, runtime logs and tests on real hardware. Builds and fixture screenshots do not test firmware behavior, sleep and wake, or macOS permission prompts.

Do not merge a change with a known memory-safety, privilege, hardware-safety or teardown defect. List the checks that did not run on macOS or on the target laptop, and do not call untested behavior verified. A release needs test results from the target hardware and a documented way to roll back. Tagging and publishing a release are separate steps from merging a fix.

## Report a device problem

Collect a diagnostic archive with **Diagnostics > Export diagnostics** in the app, or run the [hardware report tool](Docs/hardware-tool.md). Review exported files before attaching them to a public issue. Include the exact model, BIOS version, macOS version, app and kext versions, requested action, and observed result. Note any differences between AC and battery power or before and after sleep.

Report security vulnerabilities privately through [SECURITY.md](SECURITY.md).

## Change device support

Inspect the target firmware's ACPI/WMI methods and upstream protocol references before changing hardware controls. Document units, valid ranges, response formats, and failure behavior. Similar marketing names never prove identical EC or WMI layouts.

Keep device-specific offsets, scales, and quirks in [hardware profiles](HardwareProfiles/README.md) or the matching platform backend. Sensor visibility and write authorization are independent. Profiles describe identity, named-field sensor reads and hardware verification status. Control backends must discover a versioned firmware interface, validate its advertised ranges and readback, and define bounded recovery. Do not use firmware-content hashes or raw-offset AML writers to authorize controls. A control that firmware describes through a capability flag or a getter with its range works on every model and needs no profile entry. A write to a layout firmware does not describe, such as the EC RAM fan table, needs the profile's `verified_writes` for the tested model and BIOS family, with the hardware results for writes, readback and Auto recovery in `sources`.

Before marking any writable control verified, test range and step limits, firmware rejection, reset behavior, power-profile transitions, AC/battery changes, and sleep/wake. Stop testing immediately if a command causes an unexpected shutdown or loss of cooling.

## Code layout

Name files after their primary type or responsibility. Preserve stable identifiers, persisted preference keys, ABI selectors, wire formats, licenses, and upstream attribution when refactoring.

| Directory                                                         | Responsibility                                                                               |
| ----------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `ReYogaSMC/`                                                      | Shared kernel services, the app user client, control validation and kernel helpers           |
| `ReYogaSMC/Platform/`                                             | Firmware backends, lifecycle, telemetry, and controls                                        |
| `ReYogaSMC/SMC/`, `ReYogaSMC/WMI/`                                | VirtualSMC key contracts and WMI personalities                                               |
| `ReYogaSMC/ACPIExamples/`                                         | Reference ACPI samples for manual review                                                     |
| `ReYogaSMCApp/Application/`                                       | App startup, windows, menu bar, system monitor, and driver connection ownership              |
| `ReYogaSMCApp/Hardware/`                                          | Device state, capability checks, sensors, lighting, input, ACPI, and hardware transactions   |
| `ReYogaSMCApp/Views/`                                             | SwiftUI pages, reusable components, dialogs, formatting, and status HUD                      |
| `ReYogaSMCApp/Events/`, `Preferences/`, `Diagnostics/`, `System/` | Event mappings, preferences, release/update services, report collection, and macOS actions   |
| `ReYogaSMCApp/Shared/`                                            | Shared types, error definitions, configuration constants, and localization helpers           |
| `ReYogaSMCFanHelper/`                                             | Root fan-authorization broker and XPC client (no firmware commands)                          |
| `ReYogaSMCHelper/`                                                | Legacy login item helper for macOS 11 and 12                                                 |
| `ReYogaSMCUpdateInstaller/`                                       | One-shot privileged installer and recovery executable for signed updates                     |
| `HardwareProfiles/`                                               | Model identity, named sensor fields and the generator input for `ReYogaFirmwareProfiles.hpp` |
| `Scripts/`, `Tests/`                                              | Build, packaging and release tooling, and the tests that cover them                          |

Views receive explicit state and actions. Hardware modules must not discover `AppDelegate` or present dialogs. Maintain one owner for each connection, queue, and mutable state. When adding, moving, or renaming source files, update physical Xcode groups and target membership in `ReYogaSMC.xcodeproj/project.pbxproj`, `Scripts/test-support.sh`, and affected tests.

Add all user-facing strings to `en.lproj`, `vi.lproj`, `zh-Hans.lproj`, and `it.lproj`. Existing English message keys may be returned by services and localized at display time. Keep format specifiers, IORegistry keys, ACPI method names, and log identifiers unchanged.

## Source formatting and comments

Use SwiftFormat 0.64.8, clang-format 22.1.7, Black 26.12.0 and shfmt 3.15.0 for source formatting:

```sh
python3 -B Scripts/format_sources.py --write
python3 -B Scripts/format_sources.py
python3 -B Scripts/check_format.py
```

The formatter uses tracked and unignored untracked source files, `.swiftformat` and `.clang-format`. Generated firmware tables and dependency trees are excluded. `--spacing-only` checks block separation without external tools. The normal command checks files; only `--write` changes them.

Start every source file with an `SPDX-License-Identifier` line: `GPL-2.0-only` for new code, or the license of the project the file comes from. `Scripts/check_format.py` rejects source files without one. Keep existing copyright, attribution and license notices. Code from another project must be compatible with `GPL-2.0-only`; add it to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) with its origin and license. LenovoLegionToolkit is GPL version 3: use it as a description of firmware behavior only, never copy its code.

Separate independent conditions, loops and the final return from the preceding processing step. Keep early returns with their guard and keep `else`, `catch` and chained calls attached. Separate function declarations in headers, but keep related fields together.

Put firmware commands and limits in the module that owns their contract. Name units explicitly. Equal numeric values do not establish a shared contract. Preserve member layout, virtual declaration order, protocol values and initialization order during cleanup.

Use English comments. Follow the contract-oriented structure used by [VoodooI2C headers](https://github.com/VoodooI2C/VoodooI2C/blob/master/VoodooI2C/VoodooI2C/VoodooI2CController/VoodooI2CController.hpp): explain the operation at its declaration, then document inputs, output/return meaning, ownership, calling context and failure behavior where applicable. Use block comments with `@param` and `@return` for C/C++ APIs whose arguments or results need explanation; use `- Parameters:`, `- Returns:` and `- Throws:` in Swift documentation. Match parameter names to the declaration. State whether output is cleared, unchanged or only valid on success. Keep descriptions next to the declarations they explain; do not repeat inherited contracts on every override unless behavior differs.

Document constants, protocol keys, selectors, masks and numeric policy values individually or in a precise, contiguous group. State meaning, units, valid range, bit encoding, persisted/wire compatibility and source when applicable. Do not infer undocumented firmware semantics from a number or marketing name. A shared group comment must explain every member; an opaque identifier needs its own meaning.

Implementation comments identify invariants, recovery rules, firmware differences, experiments, known limitations and actionable TODOs. A TODO must name the unresolved condition and what evidence or change resolves it. Verify comments against the current implementation and callers. Remove obsolete commented-out code and narration that repeats an identifier without adding a contract. Preserve licenses, attribution, reference provenance, test markers and tool directives.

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

`--native` additionally requires macOS with Xcode. It executes `Scripts/test-support.sh`, Debug and Release builds, and UI fixture renders in English (`en`), Vietnamese (`vi`), Simplified Chinese (`zh-Hans`), and Italian (`it`). Fixture replays and screenshots do not install kexts or validate physical hardware behavior; test hardware changes on the target laptop before marking them verified.

### Signing and packaging

```sh
bash Scripts/sign-app.sh 'Developer ID Application: Your Name (TEAMID)' build/Release
bash Scripts/package.sh Debug
bash Scripts/package.sh Release
python3 Scripts/release.py verify-assets
```

Reuse the same signing identity across app updates whenever possible; changing an ad-hoc signature can require granting macOS permissions again. Signing the app does not sign `ReYogaSMC.kext` or verify firmware behavior.

The app build compiles the standalone fan-authorization broker through `Scripts/build-fan-helper.sh` and the update installer through `Scripts/build-update-installer.sh`. `Scripts/sign-app.sh` signs nested executables before the outer bundle. Because fan authorization pins the app's code hash, any newly built or re-signed app requires administrator approval again. Native tests compile the XPC client and broker; real helper installation, approval/cancellation, reboot persistence, and fan response still require target macOS verification. Never run tests or Xcode as root to mask authorization errors.

`Scripts/build.sh` writes a source snapshot (`build/Debug-source.json` or `build/Release-source.json`) after the build and signing succeed. An interrupted build leaves none, so it cannot be packaged. Packaging rejects post-build source modifications and mismatched Debug/Release snapshots. `Scripts/release.py verify-assets` validates archive contents, bundle versions, and writes `BUILD_PROVENANCE.json` and `SHA256SUMS.txt` alongside packaged artifacts.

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

`build-update-package.sh` and the installer reject a build with a pre-release label. Replace `VERSION` and paths with the release values, then publish `ReYogaSMC-Update-<VERSION>.zip`, `update.json`, and raw `update.sig` through the reviewed release process. The public key is not secret. Builds compiled without `REYOGA_UPDATE_PUBLIC_KEY` retain release checks and keep automatic update staging disabled.

CI signs stable releases when the repository secret `REYOGA_UPDATE_SIGNING_KEY` holds the base64 form of the 32-byte private key file:

```sh
base64 < /protected/reyoga-update.key | gh secret set REYOGA_UPDATE_SIGNING_KEY
```

The **Sign the update package** step runs on stable builds outside pull requests. It decodes the key into the runner's temporary folder with mode 0600 and deletes it when the step ends. The step fails when the key does not match the public key built into the app. Without the secret, the step prints a warning and the release ships without `update.json`, so **Prepare update** reports that the release has no signed installer.

## Pull requests and CI

Use the pull request template. Describe the problem, resulting behavior, verification performed, and remaining target-hardware checks. Keep logs, firmware dumps, build outputs, credentials, and scratch notes out of commits.

Use Conventional Commits (`feat(app): ...`, `fix(driver): ...`, `docs: ...`, `test: ...`). Add user-visible changes to the pending version section in [Changelog.md](Changelog.md) consolidated by root change, and leave published release sections untouched.

GitHub Actions (`.github/workflows/main.yml`) runs on `macos-15-intel` for pull requests, for pushes to `main`, for `v*` tags and for manual runs. Every other branch, `develop` included, is checked through its pull request, so a push to a branch with an open pull request starts one run, not two. To build `ReYogaSMC-development` from `develop` without a pull request, run the workflow manually on `develop`. Two jobs run side by side:

- **Test** runs `check_device_flows.py`, then bootstraps the locked SDK and runs `test-support.sh`.
- **Build and package** builds Debug and Release, verifies signatures, renders the UI fixtures in `en`, `vi`, `zh-Hans` and `it` in parallel, and packages the archives.

What each run produces:

- Pull requests upload `ReYogaSMC-DEBUG` with the Debug kext and app ZIPs. A new commit cancels the previous run.
- Other runs upload `ReYogaSMC-development` (Debug and Release packages, source manifests, checksums and the release plan), plus `build-logs` on failure.
- Pre-releases (`alpha.N`, `beta.N`, `rc.N`) publish when a matching tag such as `v2.2.2-beta.1` is pushed, or when the workflow is run manually with `prerelease_channel` set. A manual run with an empty `prerelease_channel` builds and packages but never publishes, on any branch or tag. Leaving `prerelease_number` empty picks the next number. Bundle versions stay numeric (`2.2.2`) for kext compatibility, and `ReYogaPrereleaseTag` carries the label into the app and archive names (`ReYogaSMC-2.2.2-beta.1-*.zip`). Pre-releases never change `main` or replace `Latest`.
- A push to `main` publishes a stable release after both jobs pass, but only when shipped files changed since the last stable tag. Existing tags must point at the expected commit before assets are replaced.

### Release notes by version

Each pre-release has its own changelog section, such as `## 2.2.2-beta.2`, and its release uses only that section. Published sections are not edited afterwards.

A stable release needs its own `## <version>` section (or `## Unreleased`, which the release job renames). Write it as a summary of everything since the previous stable release, listing only root changes: a fix to something added in one of the pre-releases belongs in that feature's entry, not in Fixed. Release preparation fails when both sections are missing; commit messages are never used as notes.
