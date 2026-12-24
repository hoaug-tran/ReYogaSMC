# Releases

## 2.2.2

New version adds a Monitoring page, signed in-app updates, function key mapping and wider Lenovo firmware support, and reorganizes the app around fewer pages. These notes cover everything since 2.2.1. The four pre-releases below keep their original notes.

### Before you upgrade

- Install the kext and the app from the same release.
- The Device page is gone. Its controls moved to Overview, Battery and Keyboard & Lighting.
- Manual fan levels and custom fan curves now ask for confirmation. Saved fan RPM overrides and CPU power limits are no longer reapplied after the driver reconnects.
- Profiles no longer use firmware-content hashes. Matching a profile still never enables firmware writes.

### Added

- Monitoring page with live CPU (overall and per logical core), memory, storage, network, GPU and sensor history. Recording keeps up to 300 samples for CSV export, and an off switch stops sampling.
- AppleSMC temperatures and read-only NVMe SMART drive temperatures. Sensors can be pinned to Overview, and the menu bar shows readings and the power profile.
- Signed app and EFI driver updates (Ed25519) with EFI partition selection, read-only OpenCore inspection, verified backups and recovery of interrupted installs. OpenCore Vault setups still need a manual update.
- Pre-release builds show their label, such as `2.2.2-beta.4`, and offer the stable release once it is published.
- Opt-in function key mapping for F1-F20, recorded keys and shortcuts. Keys can trigger media actions, open apps or send shortcut sequences. Mapping works without the Lenovo driver, survives sleep and wake, and stops recording under Secure Keyboard Entry.
- Keyboard backlight idle timeout, offered only when the keyboard wake notification works.
- **Hide window when logging in** keeps login launches in the menu bar (#18).
- In-app language selection and a complete Simplified Chinese translation.
- Subtle and Colorful sensor styles, battery charge and Low Power Mode indicators, an interactive fan curve graph with drafts per power profile, and a live log in Diagnostics.
- DYTC revision 4 and later: thermal profile capabilities are detected without boot arguments. The driver uses `FCAP` when firmware reports it; otherwise it checks `\_SB.IETM.DPTE` and runs a non-destructive `MMC` Balance probe. Profile controls show as `firmware_blocked` while firmware requires DPTF and are checked again after lap mode ends.
- Capability states shared by the driver and the app (`read_write`, `read_only`, `firmware_blocked`, `temporarily_unavailable`, `unsupported`, `unknown`), shown in Diagnostics.
- Lenovo WMI Other Mode (`DC2A8805`) and `CapData00`: fan RPM, CPU and GPU temperature fallback, Full Speed fallback, and manual fan target RPM within the `FanTestData` range. Fans return to BIOS Auto on sleep, quit or unload.
- CPU boost (`SPPT`) and sustained (`SPL`) power limits discovered from `CapData01` without `-reycpupower`. Writes follow the firmware `VALID`, `GET` and `SET` flags and the active thermal mode.
- Lenovo Super Hotkey WMI: speaker and microphone mute LED sync, camera shutter events and Fn+Q thermal refresh.
- Custom (`0xFF`) thermal mode on Game Zone Smart Fan v4 and later, and read-only Extreme (`0xE0`) readback.
- ThinkPad `InhibitCharge` and `ForceDischarge` battery controls, gated by firmware capability bits and never restored at startup.
- Read-only ThinkPad PrivacyGuard state in Diagnostics when firmware reports it through `GSSS`, refreshed on the PrivacyGuard key (`0x130F`) and on wake.
- ThinkPad HKEY events `0x131A`, `0x131B`, `0x131F` and `0x1401`, and Intel HID IDs `INTC107B`, `INTC10CB`, `INTC10CC`, `INTC10F1` and `INTC10F2`.
- App support for the standalone `ReYogaVPC` (`VPC0000`) backend, with DYTC and keyboard backlight capability reporting.
- Lenovo Legion Y7000 2025 profile (`83LY`/`83DG`, BIOS `PTCN`) (#17).
- Diagnostic archive names include the app version and the detected model.
- The driver keeps its own boot and recent log lines, and exports contain them as `driver-log.txt`. The shared kernel buffer read by `dmesg` can lose them within minutes, and the unified log can be empty for a kext injected by OpenCore.
- `report.plist` lists the firmware strings and Lenovo PCI subsystem IDs used to name the laptop.

### Changed

- Settings is grouped into appearance and language, startup, updates, diagnostics, compatibility and shortcuts.
- Charging controls and Always-On USB moved to Battery. Fn Lock, touchpad, hotkey permissions, keyboard backlight and idle timeout moved to Keyboard & Lighting. Display overdrive moved to Overview.
- Power profile selection is on Overview and in the menu bar. Cooling shows the active profile without a second selector.
- Shortcuts use a compact function key grid instead of a long table, and privacy controls are collected in Settings.
- Native profiles match by machine type, BIOS family, OEM table ID, PCI/ACPI subsystem IDs and required ACPI declarations instead of DSDT hashes. Ambiguous OEM-only matches are rejected, and saved settings are keyed by hardware and protocol identity.
- Diagnostics groups support actions by task with contextual help. Exports redact serial numbers, recognized credentials, MAC addresses and Wi-Fi names across the whole ZIP and stop if a file cannot be cleaned. The connection history panel is removed.
- The model catalog covers 2,161 machine types and 267 PCI subsystem IDs. When several models share a subsystem ID, the app shows the common part of the name, lists the candidates in the diagnostic export and shows a yellow **!** on Overview that explains the OpenCore setting for the exact model.
- Detailed logging records only the driver values that changed after the first complete snapshot, so the log covers a longer period.
- Provider priority is `ThinkVPC`, `IdeaVPC`, `ReYogaVPC`, then `DYVPC`.
- Kernel sensor and telemetry timers allow a 10% delivery leeway so macOS can batch wakeups, and IdeaPad and Legion sensor status is republished only when it changes. The fan watchdog keeps exact timing.
- The app opts out of App Nap while a fan curve runs, so a hidden window cannot delay temperature updates past the curve's 3 second limit.
- All kext builds use the pinned Lilu and VirtualSMC releases. Firmware values that were inline literals have names, and the app, installer and release signer share one set of update limits.
- CI runs support checks next to the main tests, renders the three UI languages in parallel, and builds on push only for `main`, `develop` and tags.
- Bug reports ask for the kext build, boot arguments, power state and a diagnostic export, and device requests need firmware evidence from the laptop.

### Fixed

- Fan discovery and VirtualSMC fan counts. Invalid WMI fan numbers are capped, and native ACPI readings stay available when WMI data is partial.
- Legion Gen 6, 7 and 8 thermal mode readback now queries `0x2D` before `0x37` and rejects zero.
- Firmware commands are rejected during sleep. Stale control and authorization callbacks are canceled on disconnect or sleep, and RGB software effects stop before sleep.
- Fan curve drafts survive power profile changes, reloaded Legion factory tables are recaptured without writing the previous profile's curve, and failed controls are reported even when telemetry matches.
- Per-fan Auto recovery stays pending after a failed WMI response, and ThinkPad curve writes are refused when the watchdog cannot be scheduled.
- CPU power limits are restored per changed attribute through the original provider. A failed change falls back to a bounded reset to the driver's baseline and keeps the original error.
- ThinkPad and HP identity is read from `/efi/platform` and `IOPlatformExpertDevice`, so saved settings and fan curves survive spoofed SMBIOS.
- Wrong names in the model catalog: 80 machine types were corrected, 42 without a source were removed, and the PCI subsystem table was rebuilt from hardware reports (`17aa:2250` was listed as the T480, for example).
- The driver and app read the machine type from OpenCore's `oem-product` and `oem-board` variables, and Apple board IDs are no longer read as Lenovo machine types.
- Named ACPI sensor and fan fields resolve without a Lilu string helper, including alternate bridge paths.
- IdeaPad 3-level `KBLC` keyboard backlight, Always-On USB bit 15 gating and `VPCR`/`VPCW` touchpad lock fallback. IdeaSMC fallback reads are serialized, and valid DYTC profiles stay available after one mode is rejected.
- `IdeaVPC` teardown and wake restore manual fans before power limits and before releasing WMI.
- ThinkPad mic mute LED is left to firmware when `MMTG` reports the hardware-managed `HDMC` bit. Failed DYTC AMT toggles return an error.
- `IdeaSMC` and `DYSMC` stop sensor polling before releasing WMI. `DYVPC` and `ReYogaWMI` deliver ACPI events on the command gate, and single-digit WMI notify IDs are formatted correctly.
- Notification port ownership, allocation failure cleanup, ACPI response validation and partial initialization and teardown.
- Legacy registry keys for raw EC, fan, numeric DYTC, PSC, thermal protection, BIOS, battery and LED access require administrator rights.

### Removed

- Firmware-content hashes, per-profile write-verification flags, the unused raw MMIO fan writer, raw-offset AML write methods and the `SSDT-ReYoga.template.dsl` writer template. Named sensor reads, ThinkPad fan controls and supported WMI controls remain.

### Thanks

- @CreateRan for the Legion Y7000 2025 report and firmware data (#17), @jim040296 for the login window request (#18), and @Baio1977 for the ThinkPad X1 Tablet Gen 3 diagnostics (#22).

## 2.2.2-beta.4

This release mainly focuses on code cleanup, internal refactoring, diagnostic improvements, and a few remaining fixes before the stable release.

> [!NOTE]
> This will be the final beta of v2.2.2, provided that all previous issues are resolved and no new issues arise with the newly added features.

### Added

- Include the installed app version and detected model in suggested diagnostic ZIP names, and retain app build and Git revision in `report.plist` for renamed archives.
- Show ThinkPad PrivacyGuard state in Diagnostics as read-only when firmware advertises it through `GSSS` bit 16, and refresh it on the PrivacyGuard key (`0x130F`) and on wake. The `SSSS` setter is not used.

### Changed

- Group Diagnostics support actions by task, move guidance into contextual help, and place export results below ACPI Generate/Verify actions.
- Redact serial identifiers and recognized credentials across the diagnostic ZIP while retaining paths, boot arguments, registry and ACPI evidence; abort packaging if a file cannot be sanitized.
- Remove the connection-history panel while retaining current driver state and diagnostic events.
- Standardize source formatting and block spacing, group connection lifecycle operations, and document API ownership, firmware values, and recovery contracts.
- Centralize diagnostic limits and transaction timing values, and reuse the event timestamp formatter on the diagnostic log queue.
- Name firmware values that were inline literals: ThinkPad `HFSP` fan control bits and levels, sleep-indicator LED commands, the EC address space, ACPI table and SMBIOS bounds, BMOF container fields, Intel HID button-array capability bits, `AutoBacklight` policy bits, and the app's power-profile IDs. The kernel checks at compile time that user-client fan request values match the EC transaction values.
- Share one ACPI table size check across the kernel, and share update package, manifest, journal and installer limits between the app, the root installer and the release signer.
- Consolidate duplicated ThinkPad HKEY notification-mask setup, IdeaPad battery cycle/ID parsing, curve-level validation and PCI subsystem decoding.
- Pin `actions/cache` to v6.1.0 (Node.js 24) and record the release tag of every pinned action.

### Fixed

- Honor explicit DYTC DPTF rejection even when firmware advertises FCAP; keep controls blocked across polling and wake until a successful status read and firmware-owned dependency flag confirm readiness.
- Release the installer's private EFI mount when post-mount verification fails, preserving the original error.

## 2.2.2-beta.3

### Added

- Add dynamic DYTC revision 4+ capability detection without boot arguments. Firmware exposing `FCAP` uses its reported bitmap directly, while revision 4 firmware without `FCAP` checks `\_SB.IETM.DPTE`, runs a non-destructive `MMC` Balance probe (handling both `0x03` and legacy `0x01` Quiet encodings), re-probes automatically after leaving lap mode (CQL), and fails closed as `firmware_blocked` when DPTF is required.
- Add a shared driver/app capability state model (`read_write`, `read_only`, `firmware_blocked`, `temporarily_unavailable`, `unsupported`, `unknown`) displayed in Diagnostics.
- Add Lenovo WMI Other Mode (`DC2A8805`) and `CapData00` (`362A3AFE`) support for fan RPM (`0x04030001`-`0x04030004`), CPU/GPU temperature fallback (`0x05040000`/`0x05050000`), `FanFullSpeed` (`0x04020000`) fallback, and manual fan target RPM bounded by `FanTestData` (`B642801B`), returning to BIOS Auto on sleep, exit, or unload.
- Add native `CapData01` (`7A8F5407`) discovery for CPU boost (`SPPT`) and sustained (`SPL`) power limits without `-reycpupower`, keeping writes gated by firmware `VALID|GET|SET` flags and the active thermal mode.
- Add Lenovo Super Hotkey WMI (`CE6C0974`/`8FC0DE0C`) speaker and microphone mute LED synchronization, camera shutter event tracking, and Fn+Q thermal refreshes.
- Add ThinkPad `InhibitCharge` (`BICG`/`BICS`) and `ForceDischarge` (`BDSG`/`BDSS`) battery controls gated by firmware capability bits and excluded from startup persistence.
- Add Custom (`0xFF`) thermal mode selection on Game Zone Smart Fan v4+ firmware and Extreme (`0xE0`) read-only thermal-mode readback with English, Vietnamese, and Simplified Chinese labels.
- Add standalone `ReYogaVPC` (`VPC0000`) backend wiring in the app with DYTC/backlight capability reporting and WMI provider discovery; IdeaVPC WMI controls remain separate.
- Add ThinkPad HKEY event definitions (`0x131A`, `0x131B`, `0x131F`, `0x1401`) and Intel HID (`ReYogaHIDD`) ACPI IDs (`INTC107B`, `INTC10CB`, `INTC10CC`, `INTC10F1`, `INTC10F2`).
- Add a ThinkPad T14 Gen 1 (`20S0`/`20S1`, BIOS `N2XET44W`) diagnostic fixture and expand Lenovo WMI contract, DYTC replay, and lifecycle tests.

### Fixed

- Restore CPU power limits independently per modified attribute and original WMI provider, keep partial failures recoverable, and keep Reset capability consistent with the saved backend and profile, including late Game Zone discovery.
- Preserve pending per-fan Auto recovery after failed WMI responses; reject new ThinkPad curve writes if the watchdog timer cannot be scheduled and attempt Auto if rearming fails.
- Serialize IdeaSMC fallback reads with the VPC owner and keep valid DYTC profiles available after a single mode is rejected.
- Honor Secure Input at firmware-remap, recording, and queued-output boundaries; clear saved CPU-limit edits after a confirmed reset; include supported Custom mode in the menu bar and firmware-driven preference updates.
- Clamp manual fan sliders to aligned firmware ranges, distinguish accepted fan targets from measured RPM, and reject build provenance from mismatched revisions or stale source snapshots.
- Fix Legion Gen 6/7/8 thermal-mode readback by querying `GAME_ZONE_WMI_GET_SMARTFAN_MODE` (`0x2D`) before `GAME_ZONE_WMI_GET_THERMAL_MODE` (`0x37`) and rejecting invalid zero responses.
- Fix WMI Other Mode method calls to send 8-byte little-endian `{attrId, value}` arguments and decode integer, 4-byte `OSData`, and void/status `0`/`1` responses safely.
- Fix Super Hotkey version probing (`CE6C0974`, method `1`) to send a 4-byte little-endian buffer with integer fallback for DSDTs expecting either input type.
- Fix IdeaPad 3-level `KBLC` backlight handling, `AlwaysOnUSBState` bit 15 (`HA_AOUSBBAT_BIT`) gating, and `VPCR`/`VPCW` Touchpad Lock fallback.
- Fix `IdeaVPC` teardown, wake, and profile-switch behavior: restore manual fans before power limits and clearing WMI pointers, preserve Other Mode `FanFullSpeed` across thermal profile switches and wake, keep `CPUPowerReset` and native power-limit writes bound to the active provider and thermal mode, and refresh `FeatureStatus` when Other Mode attaches.
- Fix ThinkPad mic mute LED detection to skip software `MMTS` when `MMTG` sets the hardware-managed `HDMC` bit (`0x10000`), and refresh control status after DYTC hotkey events.
- Fix DYTC AMT synchronization so failed AMT toggles return an error and successful toggles refresh the published `DYTC` dictionary.
- Fix `IdeaSMC` and `DYSMC` WMI teardown ordering so sensor polling stops before releasing WMI references, serialize `DYVPC` and `ReYogaWMI` ACPI event delivery on the command gate, fix single-digit WMI notify-ID formatting (`%02x`), require administrator privileges on remaining legacy IORegistry EC/BIOS/battery/LED diagnostic keys, and tighten app fan-target range validation (`alignedMin < maximum` and nonzero target `>= minimum`).

### Changed

- Remove the retired alternate kext build path; all driver builds use the pinned Lilu and VirtualSMC dependencies.
- Rename DYTC diagnostic fields from `FirmwareError` to `FirmwareStatus` and `FirmwareSuccess` (`1` = `DYTC_SUCCESS`), and publish `FCAP` in Release builds.
- Update provider priority order to `ThinkVPC` > `IdeaVPC` > `ReYogaVPC` > `DYVPC`.
- Update Diagnostics, Overview, Battery, Cooling, and `en`/`vi`/`zh-Hans` localization catalogs for capability states, Custom/Extreme modes, and ThinkPad battery flags.

## 2.2.2-beta.2

### Added

- Add opt-in Function Key Mapping with explicit F1-F20 inputs, recorded keys and shortcuts, media and application actions, bounded shortcut sequences, per-rule overrides, global or per-key reset, and contextual help. Mapping starts on hidden login launches, runs independently of the Lenovo driver, preserves key release pairing and sleep/wake state, cancels recording on focus loss or Secure Keyboard Entry, and warns on corrupt saved data without discarding it.
- Add keyboard idle timeout controls through confirmed driver transactions, requiring a working keyboard wake-notification path before enabling automatic backlight timeout.
- Add a persistent off switch on Monitoring that stops history sampling and CSV recording while preserving collected recordings for export.
- Add reported CPU, process, memory, storage, network, and driver-published GPU details to Monitoring.

### Fixed

- Fix binary ACPI profile selection with named-field metadata after removing raw-offset profile fields, and reject ambiguous OEM-only matches.
- Fix ThinkPad and HP firmware identity discovery by reading `/efi/platform` and `IOPlatformExpertDevice` during VPC startup, preserving saved settings and fan curves on spoofed SMBIOS setups.
- Fix named ACPI sensor and fan RPM field resolution without a transitive Lilu string-helper dependency, including alternate ACPI bridge paths.
- Fix deferred keyboard idle timeout restoration when the app starts before the first PS2 keypress, publish wake support once on the first key notification, and cancel pending restoration if the user changes the timeout manually.
- Fix recovery after failed CPU power changes through a bounded reset to the driver-captured baseline, preserving the original error and reporting unconfirmed recovery.
- Fix Function Key Mapping state handling: block overwriting corrupt saved mappings until an explicit reset, auto-restart when Accessibility or Input Monitoring is granted, and clear modifier/key state across tap timeouts and Secure Input transitions.
- Fix Monitoring CSV recording staying active while paused or asleep, keeping recorded samples available for export.
- Fix release-planning test isolation on Windows so test fixtures do not invalidate inherited Git configuration.

### Changed

- Rename Performance to Monitoring, align monitoring tabs with chart width, consolidate recording and export controls, and remove redundant page copy.
- Retire the Device page while preserving existing navigation IDs: move charging controls and Always-On USB to Battery, move Fn Lock, touchpad, hotkey permissions, and keyboard backlight/idle timeout to Keyboard & Lighting, and move supported display overdrive to Overview.
- Keep power profile selection on Overview and in the menu bar, showing profile context in Cooling without a duplicate selector.
- Replace the long shortcut table with a compact function-key grid, focused editors, and a user overrides list; separate recording another key from editing a function key.
- Centralize privacy controls in Settings, distinguish HID input access from system monitoring, reserve mapping recovery for missing Accessibility, and consolidate help at section headings.
- Require confirmation before applying manual fan levels and custom curves, keeping failure reporting and BIOS Auto recovery explicit.
- Replace firmware-content settings fingerprints with structured hardware and protocol identity, and stop automatically restoring RPM overrides or CPU power limits after reconnect.
- Isolate release notes by exact pre-release or stable version in `Scripts/release.py`, requiring separate curated stable notes instead of copying beta entries.
- Refresh dark-mode screenshots and compatibility guidance for the reorganized interface, and extend localized UI fixtures to cover recording, permission, conflict, paused, and unavailable states.

### Removed

- Remove firmware-content hashes, per-profile write-verification flags, the unused raw-MMIO fan writer, raw-offset AML write methods, and the obsolete writer template (`SSDT-ReYoga.template.dsl`), retaining named sensor reads, ThinkPad fan controls, and supported WMI controls.
- Remove the Windows-only PowerShell parser test from the shared test suite while retaining portable export and evidence validation.

## 2.2.2-beta.1

### Added

- Add live performance monitoring for CPU (overall and logical), memory, storage, network, and sensor history, with local CSV recording up to 300 samples.
- Add discovery for published AppleSMC temperatures and read-only NVMe SMART drive temperatures. Add Overview sensor pinning and menu bar readings with power profile controls.
- Add signed, Ed25519-verified app and EFI driver updates with EFI partition selection, read-only OpenCore inspection, verified backups, and recovery for interrupted transactions. Vault targets remain manual.
- Add automated `alpha`, `beta`, and `rc` pre-release publishing in CI (tag push or manual dispatch) with in-app pre-release version display (`X.Y.Z-beta.N`) and automatic upgrade detection to the final stable release.
- Add **Hide window when logging in** under Startup so login launches stay in the menu bar while manual launches open the window (#18).
- Add an app language picker (`System language`, English, Tiếng Việt, 简体中文) and complete Simplified Chinese (`zh-Hans`) localization and privacy descriptions.
- Add Subtle/Colorful sensor styles, battery charge and Low Power Mode indicators, an interactive fan-curve graph with profile-scoped drafts, and a bounded live log in Diagnostics.
- Separate administrator authorization from collection progress during diagnostic export and skip unprivileged reruns for commands already collected with privileges.
- Add the Lenovo Legion Y7000 2025 profile (`83LY`/`83DG`, `PTCN`, `CB-01`, `17aa:38cb`/`17aa:38cd`) with ACPI `_SUB` extraction, dynamic leaf resolution, and Game Zone temperature fallback (#17). Model recognition does not verify writes.

### Fixed

- Fix fan discovery and VirtualSMC fan counts, cap invalid WMI fan numbers, and keep independent native ACPI readings when WMI data is partial. Guard GPU thermal mirror evaluation.
- Reject firmware commands during sleep, cancel stale controls and authorization callbacks on disconnect or sleep, and stop RGB software effects before sleep.
- Preserve fan-curve drafts across power-profile changes, recapture reloaded Legion factory tables without writing the prior profile's curve, and reject terminal control failures even when telemetry matches.
- Harden notification-port ownership, allocation-failure cleanup, ACPI response validation, and partial initialization/teardown paths.
- Require administrator privileges for legacy raw EC, fan, numeric DYTC, PSC, and thermal-protection registry requests. Validate update HTTP responses, release hosts, archive bounds, and privileged handoffs.
- Remove an undeclared compiler dependency in `HardwareProfiles`, track helpers and localized resources in release checks, and stabilize `macos-15-intel` CI builds across all branches.

### Changed

- Reorganize Settings into appearance/language, startup, updates, diagnostics, compatibility, and shortcuts. Group EFI mounting with OpenCore inspection, show app/driver versions and last check time, and confirm before resetting shortcuts.
- Match native firmware profiles by machine identity, BIOS family, OEM table ID, PCI/ACPI subsystem IDs, and required ACPI declarations instead of binary DSDT hashes. Unverified firmware writes stay disabled.
- Refine sensor grouping, adaptive Overview card layouts, ThinkPad charge-threshold fields, sidebar alignment, contextual help, and history charts with explicit gaps for missing samples.

## 2.2.1

### Added

- Add hardware profile and platform support for Lenovo ThinkPad E14 Gen 5 (AMD) #15.
- Add extended ThinkPad Fn shortcuts: Snipping Tool (`0x1312`), Calculator (`0x1313`), Notification Center (`0x1317`), Answer Call (`0x1318`), Hang Up Call (`0x1319`), and Thermal Profile (`0x6005`).
- Add `DHKF` hotkey mask unmasking at boot and wake in `ThinkVPC`.
- Add concurrent detection for `SMCAMDProcessor` alongside `SMCProcessorAMD` in app CPU temperature sensor reader.
- Add SSDT-ThinkPad ACPI sample and update the built-in generator to parse `SystemMemory` MMIO EC operation regions on AMD ThinkPads.
- Add `-reynolap` and `-reynostp` boot arguments to suppress and auto-clear ThinkPad lap mode (CQL) and skin temperature protection (STP) throttling during runtime.
- Add Lighting control toggle for ThinkPad speaker mute LED synchronization.

### Fixed

- Fix ThinkPad CPU throttling locked at 600 MHz (STP) or 14W (CQL) after boot and S3 sleep wake across supported models (including T490, T14, X1 Carbon, P-series): clear sticky Skin Temperature Protection (STP) and Lap Mode (CQL) residue at boot and wake, and restore the active thermal profile.
- Fix ThinkPad DYTC power profile switching becoming unavailable while lap mode (CQL) is active on PSC models: fallback to the active configured profile when PSC is active and ACPI SPSC is unreadable, preventing SmartFanMode from disappearing.
- Fix ThinkPad DYTC power profile readback failure when STP is triggered: preserve active configured profile, annotate reduced performance, and publish skin mode status.
- Fix ThinkPad speaker mute key LED synchronization: mask firmware `GSMS` readback bits, reject firmware error states, expose `MuteLEDSupport` from `ThinkVPC`, and replace app-only interception with CoreAudio default output mute observation across hotkeys, volume keys, Control Center, output device switches, and sleep/wake.
- Fix ThinkPad custom fan curve step-down to graduate levels incrementally across step delays, preventing thermal thrashing.
- Fix SSDT generator disassembly timeout detection and namespace collision handling during ACPI analysis.
- Fix telemetry monitoring running during sleep to prevent darkwake polling.
- Fix ThinkPad T14 Intel subsystem ID matching in the hardware profile catalog.
- Fix Overview card layout by hiding unavailable GPU sensor telemetry so CPU and fan readouts expand evenly.

### Changed

- Move `ReYoga.cmd` and `ReYoga.command` hardware report launchers from the repository root to `Scripts/`.

## 2.2.0

### Added

- Add ThinkPad Custom Curve with editable temperature points, levels 1-7 and Full Speed. Require fresh CPU temperature, EC read/write helpers and a driver watchdog; return to BIOS Auto when the curve stops and require an explicit restart after wake or reconnect.
- Add ThinkPad SSDT generation and post-boot verification in Diagnostics. Validate captured ACPI tables and helper layouts, preserve existing patches and export DSL, AML and an analysis file. Installation remains manual.
- Add automatic iasl download when no installed compiler is found. Use a pinned binary with SHA-256 verification and keep it in the app cache.
- Add firmware-specific fan drafts, Full Speed fan toggle and power profile selector on Cooling page, and opt-in startup fan-mode restoration.
- Add a shared laptop-name catalog, a separate ThinkPad System Settings shortcut and Reset to defaults for event mappings.

### Fixed

- Fix ThinkPad DYTC profile readback when CSC or CQL hides the active mode; preserve lap mode and keep profile controls available for retry.
- Fix ThinkPad fan telemetry, mode readback and dual-fan selector recovery. Keep manual selections until Apply and detect individual battery addressing before offering battery selection.
- Fix keyboard-backlight keypress recovery overriding explicit Off. Restore lighting only after idle timeout Off.
- Fix control requests reporting success before pending readback completes. Validate current values and ranges before applying or restoring settings, and save only confirmed results.
- Fix Legion, IdeaPad and LOQ profile matches, including 82EY, 82WQ and LOQ 15AHP9 83DX/NZCN. Model recognition does not enable unverified firmware writes.
- Fix HP WMI string and sensor validation, RGB controller matching and RGB setting imports. Preserve LED IDs and legacy import aliases.
- Fix stale Login Items errors after successful retries on macOS 11/12, and complete English/Vietnamese app menu and permission messages.

### Changed

- Reorganize app and driver code by responsibility. Separate views, hardware services, driver connections, platform backends, SMC and WMI code; update Xcode groups and build inputs.
- Harden allocation cleanup, request queues, reconnect and shutdown handling. Keep diagnostics bounded and redact device identifiers.
- Verify pinned build dependencies and package source manifests; include build provenance and archive checksums. Keep pull-request validation separate from publishing.
- Expand production-code tests for controls, ACPI, fan recovery and device lifecycle. Rewrite setup, compatibility and hardware-tool documentation.

### Thanks

- Thanks @5T33Z0, @medkintos, @bimacakra30 and @froschwerk for testing, reporting issues and sharing diagnostics.
- Special thanks to @5T33Z0 for the Cooling interface suggestions in #1.

## 2.1.0

### Driver

- Fix the DYTC notification feedback path on ThinkPad T490 (20N3, BIOS 1.85): reading status no longer issues SET commands that generate further `0x6032` notifications. Read current state after writes.
- Add PSC thermal profiles when firmware advertises PSC without MMC, including T490 BIOS 1.85. Use Quiet/Balanced/Performance levels 3/5/7 before DYTC revision 9 and 1/3/4 from revision 9; preserve lap mode and set PSC Balanced without resetting other thermal functions.
- Serialize ThinkPad fan transactions, restore the second-fan selector, verify accepted levels and attempt automatic-mode restoration on sleep, client close or driver stop. Fan level zero requires `-reyfanstop`.
- Restore ThinkPad hotkey state and masks after wake, serialize ACPI notifications with control requests, and check ACPI parameter allocations before issuing commands.
- Serialize user-client requests, block firmware access in safe mode and disable the legacy raw EC write interfaces.
- Match native sensor profiles using machine type or declared PCI subsystem IDs together with DSDT identity; reject conflicting matches. Keep sensor availability and write permission separate from model recognition.
- Validate ACPI sensor values independently with WMI fallback. Failed SMC readings become unavailable; a valid stopped fan remains zero RPM.
- Support both HP numeric-sensor layouts, decimal modifiers and temperature units. Reject malformed BIOS responses, duplicate sensor keys, fault states and changed sensor types; export consecutive fan indices.
- Check Lenovo WMI parameter allocations and publish EC monitor state only after firmware accepts the command. Supply all three arguments to WMI methods and bound descriptor parsing and diagnostic traces.
- Keep generic IdeaPad controls available without Game Zone WMI, verify conservation-mode changes, remove the unimplemented `CH0B` key and preserve saved CPU power limits across external profile changes.
- Restrict ThinkPad/ECRW sample namespaces to Darwin, serialize byte access and fix the missing namespace declaration in the WMIS sample.

### Hardware profiles

- Expand the catalog to 21 native ACPI profiles for Legion, LOQ, IdeaPad Gaming and Yoga Slim models. See [hardware profiles](HardwareProfiles/README.md) for matching and validation requirements.
- Preserve quoted strings in source fingerprints. Require reviewed fingerprints and complete bridge data for raw-offset SSDT generation; fan writes still require separate hardware validation.

### App

- Replace the preference pane with Overview, Device, Cooling, Battery, Lighting and Diagnostics views, plus Settings. Keep independent battery, SMC and USB RGB access available without a VPC connection.
- Rename `ReYogaSMCNC.app` and its helper to `ReYogaSMC.app` and `ReYogaSMCHelper.app`, migrating existing preferences.
- Add Bluetooth privacy usage text for the ThinkPad Fn+F10 action.
- Prefer ThinkVPC over generic HIDD during discovery, limit background ThinkPad firmware refreshes to two seconds and hide IdeaPad bridge tools on ThinkPad.
- Make speaker mute LED synchronization on wake opt-in through `ThinkMuteLEDFixup`.
- Preserve fractional CPU/GPU temperatures and display one decimal. Add live battery capacity, health, current, power, temperature and adapter readings.
- Add English/Vietnamese localization, sentence-case English labels, app/driver version details, firmware match state and local diagnostic export.

### Packaging and tests

- Read and write support-tool text as UTF-8 on every platform, including Windows localization checks. Run all platform tests before building and publishing; a failed test no longer cancels the other test platforms.

- Package the kext and app separately in Debug and Release configurations.
- Share signing between local builds, packaging and CI. Sign nested libraries and the helper before the app, verify signatures before UI rendering, and reject mixed package versions.
- Add portable C++ tests with address/undefined-behavior sanitizers, Swift support tests, profile/localization checks and ACPI sample compilation in CI.

## 2.0.0

First ReYogaSMC release, based on YogaSMC 1.5.3.

### Driver

- Use ReYogaSMC service and bundle names while preserving the public user-client selectors.
- Add capability checks and command readback for ThinkPad keyboard, battery thresholds and DYTC power profiles.
- Expose IdeaPad/Yoga ACPI controls without requiring Game Zone WMI.
- Read native ACPI fan and temperature fields for matching firmware profiles without a custom SSDT.
- Keep sensor units, battery command mappings and writable-control validation in firmware profiles.
- Check EC ranges, firmware error bits, allocation failures and charge-threshold ordering.

### App

- Replace the preference pane with Device, Cooling & Power and Settings views.
- Connect ThinkPad services to the dashboard and launch Siri through Workspace.
- Add profile-based USB RGB controls and persistent hardware settings.
- Read CPU/GPU temperatures from available firmware and SMC providers.
- Preserve color-panel focus and control drafts across view updates.
- Use the current default audio devices after hotplug.
- Add local device information export, including DSDT when provided by the driver.
- Support keyboard navigation, VoiceOver and Reduce Motion in the controls.

### Distribution

- Provide Windows/macOS hardware-collection scripts in the source repository.
- Build separate DEBUG and RELEASE ZIPs for the kext and app.
- Publish release notes from this changelog and include SHA-256 checksums.
- Distribute unsigned packages.

## 1.5.3 - YogaSMC

Upstream release: [YogaSMC 1.5.3](https://github.com/zhen-zen/YogaSMC/releases/tag/1.5.3).
Earlier changes are listed in the [upstream releases](https://github.com/zhen-zen/YogaSMC/releases).
