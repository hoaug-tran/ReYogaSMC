# Releases

## 2.2.4-beta.2

### Changed

- Name the limit and the new value in the question shown before a CPU limit changes.
- Attach the fan, CPU limit and AI Engine questions to the window, so they no longer hold up the rest of the app.
- Say in the Minimum Speed help that the fans can take about 20 seconds to settle at a new level.
- Suggest reopening the app when it cannot read its fan authorization helper. A reinstall is rarely needed.

### Fixed

- Fix AI Engine turning off instead of on when its state changes while the question is open.

## 2.2.4-beta.1

> [!IMPORTANT]
>
> This beta focuses on fan control and CPU limits. Legion Gen 7 laptops such as the Legion 5 15ARH7H can now set a minimum fan speed and run a custom curve, and models that report them get peak power, cross-load power, APU power and temperature limits in the Custom profile. The app can also keep your CPU limits after sleep and restarts.
>
> Much of the fixing went into giving the fans and CPU back to the firmware. In 2.2.3, a failed read, sleep or Fn+Q at the wrong moment could leave one of your settings active.
>
> The CPU limits were tested on a Legion 5 15ARH7H. The new fan modes and the latest fixes have not run on a real laptop yet, so keep a bootable copy of your EFI. If something goes wrong, go back to 2.2.3 and open an issue with a diagnostic export.

### Added

- Add CPU peak power, cross-load power, APU power and temperature limits on Legion, LOQ and IdeaPad models whose firmware reports them. Firmware accepts them only in the Custom power profile. Tested on the Legion 5 15ARH7H (`82RD`) with BIOS `JUCN68WW`, which has no APU limit (#30).
- Add **Keep limits**, which applies CPU limits again when their power profile runs, after sleep and when the app opens. It is off by default, and turns itself off if the laptop loses power while the limits are active.
- Add minimum speed and Custom Curve on Legion models whose firmware can set its fan table but has no method to read it, including the Legion 5 15ARH7H (`82RD`). Not yet tested on hardware.
- Add **Minimum speed** next to **Manual** on models whose firmware has both a fan table and RPM targets.
- Add the CPU limit readings and their firmware interface to the diagnostic export (#28).
- Add the WMI fan table to the diagnostic export.

### Changed

- Rename the Cooling page to Tuning.
- Rename Manual to **Minimum speed** on models that use a fan table.
- Merge the manual fan RPM into Manual in the fan mode picker on models that use WMI Other Mode.
- Include the manual fan RPM in **Restore fan mode at startup**.
- Remove Full Speed from the fan mode picker on IdeaPad, Legion and LOQ. The Full Speed switch stays.
- Hide controls the firmware does not have, and show the ones it keeps locked with the reason.
- Rewrite the fan curve and CPU limit messages in plain words.

### Fixed

- Fix fan levels and Custom Curve driving only fan 1 on models that use WMI Other Mode.
- Fix a running Custom Curve reported as a manual fan speed on models that use WMI Other Mode.
- Fix fan control missing on models whose fan table is still empty at startup.
- Fix a minimum speed that stopped after a power profile change on models that use the WMI fan table.
- Fix a manual fan RPM that stayed set when firmware refused the first return to BIOS Auto.
- Fix the wrong EC fan table address in the Legion 5 15ARH7 profile.
- Fix the fan speed and the fan mode reading as one value on Tuning.
- Fix the reason Custom Fan Curve is unavailable missing from Diagnostics.
- Fix the CPU limits help, which said limits set in Custom stay after sleep, quitting the app or restarting.
- Fix the broken border of the CPU limit fields.
- Fix a failed return to BIOS Auto that was reported as done or not retried after sleep.
- Fix a CPU limit restored to the wrong power profile when Fn+Q changes the profile during the restore, or on older firmware whose two profile readings disagree.
- Fix CPU limits missing until the next restart after one failed firmware read at startup.
- Fix the AI Engine switch missing until the next restart after one failed firmware read at startup.
- Fix Conservation Mode or Rapid Charge being turned on before firmware had time to turn the other one off.
- Fix a ThinkPad fan left at an unconfirmed level after a failed change. It now returns to BIOS Auto.
- Fix the secondary battery staying selected without a way back when it is removed.
- Fix the Yoga keyboard and touchpad staying on in tablet mode when the posture could not be read at wake.
- Fix the keyboard light offering Low and High on models that only turn it on and off.
- Fix HP sensor values shown under another sensor's name, and VirtualSMC keys keeping their last values after the driver stops.
- Fix an in-app update that fails for lack of space removing the previous backup. The new files are now copied and checked before anything is replaced.
- Fix automatic update checks stopping when the clock was once set to a later date.
- Fix unmasked ACPI tables and values after a colon in log lines in the diagnostic export.
- Fix the hardware tool reading the EC of this computer when it is given ACPI tables from another one, and exporting an SSDT for tables without the fields it needs.

### Thanks

- @Ce1lo for the CPU limit diagnostics and controls (#28, #30) and for testing them on the Legion 5 15ARH7H (#29).

## 2.2.3

### Added

- Add a warning on Overview when the driver reports nothing that identifies the laptop, so settings cannot be kept after a restart.

### Fixed

- Fix settings, the fan mode and Custom Curve resetting after every restart on models without a hardware profile, such as the ThinkPad T490: a Mac SMBIOS hides the machine type, so no settings identity existed. Settings are now tied to the driver and the DSDT OEM table ID, which stays the same across BIOS updates.
- Fix IdeaPad, Yoga and Legion models whose profile cannot be identified under a Mac SMBIOS never restoring settings: the app waited for profile matching that had already stopped. The driver now reports `ProfileMatchPending` for the whole of each retry, and the app waits only for that.
- Fix settings changed in the first minute after boot on those models being reverted by the restore that followed.
- Fix a Custom Curve resumed at login starting with the default points and then stopping in BIOS Auto: fan control started before profile matching ended. On those models fan control can take up to a minute after boot to appear.
- Fix a Custom Curve resumed at login missing the fresh CPU temperature it needs: the app now polls at the full rate while the curve waits to resume.
- Fix profile matching, settings and ThinkPad SSDT generation failing when the DSDT checksum changes after a BIOS update or an ACPI patch. Nothing depends on the DSDT checksum or a hash, and the driver no longer publishes `FirmwareDSDTChecksum`.
- Fix a fan level that IdeaPad, Yoga and Legion firmware accepted being reported as a failure when the fan speed cannot be read.
- Fix **Restore previous version...** not appearing after an in-app update: only root could read the update record.
- Fix every later in-app update failing after the administrator prompt once the kext or app was replaced by hand or OpenCore moved to another EFI partition.
- Fix IdeaPad, Yoga and Legion settings switching to a second saved copy when the Lenovo WMI fan interface attached after the first restore: the fan interface was part of the settings identity. Settings saved under the earlier identity are carried over.
- Fix a Custom Curve resumed after sleep using the default points when no settings identity existed: the app read the running curve only from saved settings.
- Fix switching power profiles saving the fallback curve as that profile's draft, which hid later firmware curves for it.
- Fix a fan card titled **Both fans** on Legion models whose WMI Other Mode curve drives fan 1 only. Fan 2 now shows its speed and that the firmware offers no control for it.
- Fix the fan ramp written to EC RAM on Legion models staying after shutdown when restoring it had failed once.
- Fix ThinkPad fan queries reaching the EC after the driver handed the fans back to firmware for sleep or shutdown.
- Fix Yoga keyboard and touchpad handling at sleep and wake racing a posture change: it did not run on the driver's command gate.
- Fix the legacy `ReadEC` driver property sending VPC write commands.
- Fix a stable release not installing over its own pre-release, such as 2.2.3 over 2.2.3-beta.1: the installer compared the version number only.
- Fix cancelling the in-app update confirmation showing a command error, and the confirmation closing by itself after 60 seconds.
- Fix diagnostics showing the account name in `/Users/` paths.

## 2.2.2

Changes since 2.2.1. The pre-release sections below keep their original notes.

> [!IMPORTANT]
>
> - Install the kext and the app from the same release. A kext more than two releases away, or older than 2.2.2, keeps firmware controls off.
> - The Device page is gone. Its controls moved to Overview, Battery and Keyboard & Lighting.
> - Manual fan levels and custom fan curves ask for confirmation. Saved fan RPM overrides and CPU power limits are not reapplied after the driver reconnects.
> - Profiles no longer use firmware-content hashes. Matching a profile never enables firmware writes.

### Added

- Add a Monitoring page with live CPU (overall and per logical core), memory, storage, network, GPU and sensor history, CSV recording of up to 300 samples and an off switch.
- Add AppleSMC temperatures and read-only NVMe SMART drive temperatures, sensor pinning on Overview, and sensor readings and power profiles in the menu bar.
- Add signed app and EFI driver updates (Ed25519) with EFI partition selection, read-only OpenCore inspection, verified backups, an atomic swap where the volume supports it and recovery of interrupted installs. Stable releases built with the signing key publish `update.json`, `update.sig` and the update package for Prepare update. OpenCore Vault setups still need a manual update.
  - The download shows its size, speed and time left, keeps running on other pages and with the window closed, and holds off idle sleep. Lost connections and GitHub server errors are retried after 2, 5 and 15 seconds, and Resume download continues from the bytes received.
  - Failures name their cause: no connection, a blocked host, a TLS failure, GitHub rate limiting with its reset time, or a missing release file.
  - Release checks on the Releases channel and Prepare update read the latest release from `github.com` release pages and downloads, which do not count against GitHub's API limit of 60 requests an hour per public address. The Pre-releases channel still reads the release list from the GitHub API.
  - The app, the installer and a restore check free space on every volume they write to before changing files.
  - The EFI partition OpenCore started from is found through its `boot-path` variable and selected, and the app opens again after the installer finishes.
- Add pre-release labels, such as `2.2.2-beta.4`, and an update channel in Settings. Releases offers stable releases; Pre-releases also offers newer betas. Prepare update installs stable releases only.
- Add a kext and app release check: Overview and Diagnostics warn when the releases differ.
- Add `-reyoff` to keep the kext from loading for one boot without editing `config.plist`, and `-reybeta` to run it on a macOS release newer than macOS 26. Lilu's `-liluoff` and `-lilubetaall` work too.
- Add opt-in function key mapping for F1-F20, recorded keys and shortcuts to run media actions, open apps or send shortcut sequences. Mapping works without the Lenovo driver, survives sleep and stops under Secure Keyboard Entry.
- Add a keyboard backlight idle timeout on models whose keyboard wake notification works.
- Add Hide window when logging in to keep login launches in the menu bar (#18).
- Add in-app language selection, an Auto, Light or Dark appearance setting, and Simplified Chinese and Italian translations.
- Add a collapsible sidebar. The sidebar (Control-Command-S) and About buttons sit in the title bar in line with the page title, and Quit is at the end of the menu bar menu.
- Add Subtle and Colorful sensor styles, battery charge and Low Power Mode indicators, an interactive fan curve graph from 30 to 95 °C with drafts per power profile, level gridlines, larger points and the current temperature marked, and a live log in Diagnostics.
- Add DYTC revision 4 and later thermal profile detection without boot arguments, using `FCAP` or, without it, `\_SB.IETM.DPTE` and a non-destructive `MMC` Balance probe. Show profiles as `firmware_blocked` while firmware requires DPTF and check again after lap mode ends.
- Add capability states shared by the driver and the app (`read_write`, `read_only`, `firmware_blocked`, `temporarily_unavailable`, `unsupported`, `unknown`) to Diagnostics.
- Add Lenovo WMI Other Mode (`DC2A8805`) and `CapData00` support: fan RPM, CPU and GPU temperature fallback, Full Speed fallback and manual fan target RPM within the `FanTestData` range. Fans return to BIOS Auto on sleep, quit or unload.
- Add CPU boost (`SPPT`) and sustained (`SPL`) power limits from `CapData01` without `-reycpupower`, following the firmware `VALID`, `GET` and `SET` flags and the active thermal mode.
- Add Custom Curve on Legion, LOQ and IdeaPad through WMI Other Mode fan targets or the WMI fan table (`Fan_Set_Table`). Curve levels only raise the firmware's own table, writes are read back, and fans return to BIOS Auto when the app stops renewing the curve, on sleep, quit or unload.
- Add a Legion Gen 6 EC fan table backend (BIOS `GKCN` and `HHCN`) for manual fan levels and Custom Curve. It is verified on the Legion 7 16ACHg6 (`GKCN`); other models need `-reyecfan` until they are verified. It needs the profile's `ERAX` region in the DSDT and writes only fan speeds the firmware table already uses. One level drives both fans, as the EC table has one temperature index for both.
  - The driver pins the table and picks the point itself, as LegionFanControl does, and keeps the firmware's stopped first point and 127 °C last threshold. Raised tables without them powered the Legion 7 16ACHg6 off within seconds.
  - Each level runs a speed of its own from the table the current power profile loaded. A curve goes to the EC once, as one level per point, and the EC follows the temperature with its own thresholds.
  - A manual level or curve keeps running after a power profile change: the driver pins the table firmware loads for the new profile.
  - A raised table left in EC RAM by an earlier session is written back at startup, using the firmware table recorded in the profile.
  - Diagnostics shows the captured firmware table, the live EC table (`FanCurveECTable`) and the last table firmware loaded in each EC power mode (`FanCurveFirmwareTableMode0` to `3`).
- Add each power profile's firmware curve to Custom Curve on the Legion EC fan table. A profile without an edited curve uses it, and Reset offers it as **Firmware Curve**.
- Add a fan ramp setting for the Legion EC fan table. Slower ramps make speed changes more gradual while a manual level or curve runs; firmware control keeps the firmware's ramp. The driver writes the ramp only at the table points in use and returns only those points to their firmware values.
- Add a power profile per power source. Overview switches to the chosen profile when the adapter is connected or removed, and a profile picked by hand holds until the next change. A change that arrives while profiles cannot be selected, such as during telemetry recovery, is applied once they can. On Legion firmware that runs Performance and Custom as Balanced without a full-power adapter (`IsACFitForOC`), both stay locked on battery.
- Add Lenovo Super Hotkey WMI speaker and microphone mute LED sync, camera shutter events and Fn+Q thermal refresh. Mute LED sync stays off with a driver release that keeps controls off.
- Add Custom (`0xFF`) thermal mode on Game Zone Smart Fan v4 and later, and read-only Extreme (`0xE0`) readback.
- Add the AI Engine switch under Balanced on Legion and LOQ firmware that reports AI Engine sub-modes (Game Zone `GetLearningProfileCount`). It sets Game Zone `SetIntelligentSubMode` only in Balanced and confirms it with `GetIntelligentSubMode`, as the setter returns no value on `GKCN`. Firmware turns it off on every power profile change, so the app turns it back on each time Balanced runs until it is switched off there.
- Add ThinkPad `InhibitCharge` and `ForceDischarge` battery controls, gated by firmware capability bits and never restored at startup.
- Add read-only ThinkPad PrivacyGuard state to Diagnostics when firmware reports it through `GSSS`, refreshed on the PrivacyGuard key (`0x130F`) and on wake.
- Add ThinkPad HKEY events `0x131A`, `0x131B`, `0x131F` and `0x1401`, and Intel HID IDs `INTC107B`, `INTC10CB`, `INTC10CC`, `INTC10F1` and `INTC10F2`.
- Add app support for the standalone `ReYogaVPC` (`VPC0000`) backend with DYTC and keyboard backlight.
- Add the Lenovo Legion Y7000 2025 profile (`83LY`/`83DG`, BIOS `PTCN`) (#17).
- Add a driver log (`driver-log.txt`) to diagnostic exports with the driver's boot and recent lines, which `dmesg` and the unified log can lose.
- Add the newest 4 kernel panic and ReYogaSMC crash reports from the last 7 days to diagnostic exports, up to 2 MiB each. A power loss or EC reset writes no report.
- Add the app version and detected model to diagnostic archive names, and the firmware strings and PCI subsystem IDs used to name the laptop to `report.plist`.

### Fixed

- Fix Always-On USB AC + Battery reporting a failure on Legion models: the state was read from the wrong `HALS` bit. Report the mode as unsupported on models without the capability.
- Fix ThinkPads that turn on AMT in Balanced showing no active power profile.
- Fix Full Speed staying unavailable on Legion models that report no Game Zone fan cooling (`IsSupportFanCooling` 0) but provide `LENOVO_FAN_METHOD` full speed. Game Zone `SetFanCooling` is still never used on them.
- Confirm Full Speed by readback. Firmware that ignores it, as the Legion 7 16ACHg6 does outside Custom, gets an off request and the switch shows the reason. A curve at the Full Speed level notices when firmware drops it after a power profile change, and no longer resends the EC command on every update.
- Offer Full Speed only in power profiles where the hardware profile says firmware runs it. The Legion 7 16ACHg6 profile allows it only in Custom; in the other profiles the switch and the Full Speed choices are hidden and the curve's top point shows as level 7, the fan table maximum.
- Return fans, Full Speed and CPU power limits to firmware before shutdown and restart. EC RAM keeps a written fan table and Full Speed across a restart, so a curve or Full Speed left on no longer carries into Windows.
- Fix the buttons next to a control flashing while a change applies. A selection shows at once, and a newer request for the same control waits for the one in progress.
- Keep Conservation mode after the app is reinstalled. Without a saved value the app saves the driver's reading, so an EC reset that clears it later gets it back.
- Keep reading Legion fan RPM from Game Zone when fan discovery fell back to it.
- Fix the app window losing focus after an administrator password prompt.
- Fix the app not opening again after macOS asks to quit and reopen it for Accessibility or Input Monitoring.
- Fix fan discovery and VirtualSMC fan counts, cap invalid WMI fan numbers and keep native ACPI readings when WMI data is partial.
- Fix Legion Gen 6, 7 and 8 thermal mode readback by querying `0x2D` before `0x37` and rejecting zero.
- Reject firmware commands during sleep, cancel stale control and authorization callbacks on disconnect or sleep, and stop RGB software effects before sleep.
- Make the `BDVT` SMC key read-only. VirtualSMC can call key handlers inside a spinlock, where the ACPI calls behind a Conservation mode write must not run. The app sets Conservation mode through the driver as before.
- Keep fan curve drafts across power profile changes, recapture reloaded Legion factory tables without writing the previous profile's curve, and report failed controls even when telemetry matches. Overview clears a power profile error once a delayed readback confirms the requested profile.
- Keep per-fan Auto recovery pending after a failed WMI response, and refuse ThinkPad curve writes when the watchdog cannot be scheduled.
- Restore CPU power limits per changed attribute through the original provider, with a bounded reset to the driver's baseline that keeps the original error.
- Read ThinkPad and HP identity from `/efi/platform` and `IOPlatformExpertDevice`, so saved settings and fan curves survive spoofed SMBIOS.
- Fix wrong model names: correct 80 machine types, remove 42 without a source and rebuild the PCI subsystem table from hardware reports (`17aa:2250` was listed as the T480).
- Read the machine type from OpenCore's `oem-product` and `oem-board` variables, and stop reading Apple board IDs as Lenovo machine types.
- Resolve named ACPI sensor and fan fields without a Lilu string helper, including alternate bridge paths.
- Fix IdeaPad 3-level `KBLC` keyboard backlight and the `VPCR`/`VPCW` touchpad lock fallback, serialize IdeaSMC fallback reads, and keep valid DYTC profiles after one mode is rejected.
- Restore manual fans before power limits and before releasing WMI on `IdeaVPC` teardown and wake.
- Leave the ThinkPad mic mute LED to firmware when `MMTG` reports the hardware-managed `HDMC` bit or cannot be read, and return an error for failed DYTC AMT toggles.
- Turn the ThinkPad keyboard off only in the tablet postures the multi-mode type declares.
- Turn the IdeaPad Yoga keyboard and touchpad off again after wake when the laptop is still in a tablet, stand or tent posture. Sleep turns them on, and wake left them on.
- Keep the selected ThinkPad battery when probing the secondary battery fails, and hold battery writes until it answers.
- Retry a failed ThinkPad fan restoration on wake, and report SMC sensors unavailable after wake until the next sample.
- Name a DYTC profile the driver filled in as the configured profile, not a firmware readback, when firmware cannot report the MMC mode.
- Stop `IdeaSMC` and `DYSMC` sensor polling before releasing WMI, deliver `DYVPC` and `ReYogaWMI` ACPI events on the command gate, and format single-digit WMI notify IDs correctly.
- Fix notification port ownership, allocation failure cleanup, ACPI response validation and partial initialization and teardown.
- Fix empty EC snapshots on Windows. The Windows ACPI driver read the EC's reply before the tool's 1 ms poll did; the tool now polls without sleeping and repeats a timed-out read up to three times.
- Ask for administrator rights in `ReYoga.cmd`, which Windows requires for Lenovo WMI getters and EC reads. The hardware report tool now records administrator and PawnIO state, counts denied reads as errors, exits with status 1 when any were recorded, and ends with a summary of what it collected.
- Disassemble each ACPI table against the others when a combined disassembly fails on duplicate SSDT names, so cross-table references still resolve.
- Require administrator rights for legacy registry keys for raw EC, fan, numeric DYTC, PSC, thermal protection, BIOS, battery and LED access.

### Changed

- Read the legacy Legion CPU power limits (`14AFD777`) without `-reycpupower`, which is no longer used. `CapData01` is preferred when present, legacy replies must pass range checks, and every write is read back.
- Run Custom Curve along the line between its points instead of holding each point's level until the next point. Levels are rounded to the nearest one, Full Speed counts as the level above 7, and levels are lowered one at a time.
- Smooth the temperatures on Overview and Cooling over about two seconds, keeping one decimal. A rise of 2 °C or more shows at once; fan control and diagnostics use the raw readings.
- Group Settings into appearance and language, startup, updates, diagnostics, compatibility and shortcuts.
- Move charging controls and Always-On USB to Battery; Fn Lock, touchpad, hotkey permissions, keyboard backlight and idle timeout to Keyboard & Lighting; and display overdrive to Overview.
- Move power profile selection to Overview and the menu bar. Cooling names the active profile in the fan curve editor and CPU power limits, and can edit the curve of Quiet, Balanced, Performance or Custom without switching to it. Custom keeps its own curve.
- Show one fan card for both fans when the Legion curve backend drives them together. The top curve level and Full Speed also engage firmware full speed (`LENOVO_FAN_METHOD`) where firmware allows it, which the curve turns off again when it lowers the level, returns to Auto, sleeps or stops. If firmware refuses that off request, the curve keeps tracking Full Speed and the return to firmware control sends it again.
- Mention sudden power loss in the CPU power limit confirmation, and ask for confirmation before turning on AI Engine.
- Replace the shortcut table with a compact function key grid and collect privacy controls in Settings.
- Match native profiles by machine type, BIOS family, OEM table ID, PCI/ACPI subsystem IDs and required ACPI declarations instead of DSDT hashes. Reject ambiguous OEM-only matches and key saved settings by hardware and protocol identity.
- Group Diagnostics support actions by task with contextual help. Redact serial numbers, recognized credentials, MAC addresses and Wi-Fi names across the whole export, and stop if a file cannot be cleaned.
- Extend the model catalog to 2,161 machine types and 267 PCI subsystem IDs. When several models share an ID, show the common name, list the candidates in the export and explain the OpenCore setting for the exact model on Overview.
- Record only changed driver values after the first complete snapshot in detailed logging, and write driver snapshots, sensor samples and RGB transfers to `telemetry.jsonl` so they cannot rotate control results out of `events.jsonl`.
- Ask macOS for access from the permission buttons, show a green check mark for granted permissions and follow permission changes without a restart.
- Use separate symbols for failed changes and warnings in notifications, and a red thermometer for temperatures at 80 °C and above.
- Give windows and sheets one lightly tinted, blurred background that runs under the window buttons. Turn it off with Translucent window in Settings; Reduce Transparency also turns it off. The Colorful style puts sidebar symbols on equal colored tiles.
- Set provider priority to `ThinkVPC`, `IdeaVPC`, `ReYogaVPC`, then `DYVPC`.
- Rename `-ideabr` to `-reyideabr`, so every ReYogaSMC boot argument starts with `-rey`. Remove `-reynosensors`, which did the same as `-reynosmc`, and stop reading VirtualSMC's `-vsmcdbg`.
- Debug builds turn on driver debug output, the firmware call trace and detailed app logging without boot arguments or settings, and show **(Debug build)** in Diagnostics. Release builds keep them off; `-reytrace` and **Detailed logging** still enable them on demand.
- Allow a 10% delivery leeway on kernel sensor and telemetry timers so macOS can batch wakeups, and republish IdeaPad and Legion sensor status only when it changes. The fan watchdog keeps exact timing.
- Opt out of App Nap while a fan curve runs, so a hidden window cannot delay temperature updates past the curve's 5 second limit. The limit stays below the driver's 6 second watchdog. After a stall, for example while a file dialog opens, the fans return to BIOS Auto and the curve resumes once temperatures are fresh again. A power profile change also restarts the curve only from a fresh temperature. A curve stopped because fan status or CPU temperature became unavailable stays off at the next launch.
- Build every kext against the pinned Lilu and VirtualSMC releases, name firmware values that were inline literals, and share one set of update limits between the app, installer and release signer.
- Run CI support checks next to the main tests, render the UI in every language in parallel, and build on push only for `main`, `develop` and tags.
- Ask for the kext build, boot arguments, power state and a diagnostic export in bug reports, and for firmware evidence in device requests.
- State the license as `GPL-2.0-only` in every source file and in the bundle copyright. The kext and app carry `LICENSE` and the new `THIRD_PARTY_NOTICES.md`, which keeps the BSD notices of Lilu and VirtualSMC, the APSL of `libkmod` and the origin of code from other projects.

### Removed

- Remove `Scripts/diagnose.swift`. The hardware report tool now records every ReYogaSMC registry property on macOS, and the app's diagnostic export covers the rest.
- Remove firmware-content hashes, the unused raw MMIO fan writer with the `ec_base` and top-level `verified_writes` profile fields it used, raw-offset AML write methods and the `SSDT-ReYoga.template.dsl` writer template. The Legion Gen 6 EC fan table has its own `verified_writes` under `ec_fan_curve`. Named sensor reads, ThinkPad fan controls and supported WMI controls remain.
- Remove the Diagnostics connection history panel.

### Thanks

- @5T33Z0 for the design review behind the Monitoring page, the Battery and Keyboard & Lighting layout and the keyboard backlight timeout (#1).
- @CreateRan for the Legion Y7000 2025 report and firmware data (#17), @jim040296 for the login window request (#18), and @Baio1977 for the ThinkPad X1 Tablet Gen 3 diagnostics (#22) and the Italian translation (#24).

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
