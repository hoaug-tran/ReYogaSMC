<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/readme-dark.svg">
  <img src="Assets/Brand/readme-light.svg" alt="ReYogaSMC" width="460">
</picture>

<p>Hardware sensors, hotkeys, fan control, and firmware management for Lenovo and HP laptops on macOS.</p>

<p>
  <a href="https://github.com/hoaug-tran/ReYogaSMC/actions/workflows/main.yml"><img src="https://github.com/hoaug-tran/ReYogaSMC/actions/workflows/main.yml/badge.svg?branch=main" alt="Build"></a>
  <a href="https://github.com/hoaug-tran/ReYogaSMC/releases/latest"><img src="https://img.shields.io/github/v/release/hoaug-tran/ReYogaSMC?style=flat-square" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--2.0-blue?style=flat-square" alt="License"></a>
</p>

<p>
  <a href="https://github.com/hoaug-tran/ReYogaSMC/releases/latest">Download</a> |
  <a href="#installation">Install</a> |
  <a href="Docs/compatibility.md">Compatibility</a> |
  <a href="Docs/monitoring-and-diagnostics.md">Monitoring</a> |
  <a href="Docs/updates-and-recovery.md">Updates</a> |
  <a href="Changelog.md">Changelog</a>
</p>

<br>

<a href="Assets/Screenshots/overview-dark.png">
  <img src="Assets/Screenshots/overview-dark.png" alt="ReYogaSMC Overview showing CPU, GPU, storage, memory proximity, fan speeds, battery state, and power profiles" width="680">
</a>

<p><sub>Overview rendered from a Lenovo Legion 7 16ACHg6 preview fixture. Available controls depend on your laptop and firmware.</sub></p>

</div>

ReYogaSMC is a fork of [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen). It includes a VirtualSMC plugin, Lenovo ACPI/WMI controls, HP WMI sensor support and a macOS app in English and Vietnamese. Simplified Chinese (`zh-Hans`) is also included.

## What it does

ReYogaSMC pairs a kernel driver (`ReYogaSMC.kext`) with a macOS app (`ReYogaSMC.app`) covering Overview, Monitoring, Cooling, Battery, Keyboard, Diagnostics, and Settings.

- ThinkPad (HKEY and EC): hotkeys, Fn Lock, keyboard backlight, charge thresholds, inhibit charge and force discharge where advertised, DYTC rev 4+ power profiles (auto-detected by firmware capability; DPTF-gated models fail closed), speaker/mic mute LEDs (skipping software mic LED writes when `HDMC` is set), read-only PrivacyGuard status where advertised, manual fan modes, and an interactive Custom Curve with a kernel watchdog.
- IdeaPad, Yoga, Legion, and LOQ: conservation mode, rapid charge, keyboard backlight (`HALS`/`SALS` and 3-level `KBLC`), Fn Lock, Touchpad Lock (WMI or ACPI VPC fallback), read-only camera shutter status, Always-On USB (up to 3 states where supported), Super Hotkey speaker/mic mute LEDs, DYTC rev 4+ power profiles, standalone `VPC0000` DYTC/backlight capability reporting, native ACPI sensors via [HardwareProfiles](HardwareProfiles/README.md), WMI Other Mode fan/temperature/full-speed fallback (`0x04030001`-`0x04030004`) and validated manual fan target RPM with `FanTestData` bounds, native `CapData01` CPU power limits (no boot-args required), and Game Zone WMI controls (power profiles including Custom `0xFF` and Extreme `0xE0` readback, Full Speed, Display Overdrive, Y-Logo/port lights, and legacy `-reycpupower` opt-in for `14AFD777`).
- HP WMI and Intel HID: mapped temperature and fan RPM sensors alongside supported hotkey events across `INT33D5` through `INTC10F2`.
- Independent telemetry and lighting: AppleSmartBattery wear and electrical metrics, AppleSMC temperatures, read-only NVMe SMART drive temperatures, and ITE c968 USB RGB (`048d:c968`) work even without a VPC driver loaded.
- App tools: 1 Hz CPU, memory, storage, network, and sensor history with local CSV export (up to 300 samples), menu bar readings and profile switching, hidden launch at login, in-app language selection, versioned diagnostic ZIPs with serial and credential redaction, read-only OpenCore `config.plist` inspection, and signed app/kext updates with rollback.

> [!NOTE]
> Recognizing a laptop model or reading a sensor never authorizes firmware writes. Controls require a supported firmware protocol and validated values. Confirm readback where the interface provides it; WMI manual fan targets report command acceptance and measured RPM separately. Raw-MMIO fan writes have been removed; unsupported controls show their reason in Cooling or Diagnostics.

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/performance-dark.png"><img src="Assets/Screenshots/performance-dark.png" alt="System monitoring with CPU history and CSV recording"></a>
      <br><sub>System monitoring and local CSV recording</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/cooling-thinkpad-dark.png"><img src="Assets/Screenshots/cooling-thinkpad-dark.png" alt="ThinkPad Cooling with interactive Custom Curve editor"></a>
      <br><sub>ThinkPad Cooling with interactive Custom Curve</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/device-legion-dark.png"><img src="Assets/Screenshots/device-legion-dark.png" alt="Keyboard shortcuts and hotkey permissions"></a>
      <br><sub>Keyboard shortcuts and hotkey permissions</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/device-thinkpad-dark.png"><img src="Assets/Screenshots/device-thinkpad-dark.png" alt="ThinkPad charging controls and battery health"></a>
      <br><sub>ThinkPad charging controls and battery health</sub>
    </td>
  </tr>
</table>

<details>
<summary>More screenshots: Legion Cooling, Battery, Overview, Diagnostics, Settings</summary>

<table>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/cooling-legion-dark.png"><img src="Assets/Screenshots/cooling-legion-dark.png" alt="Legion Cooling showing Full Speed and locked unverified controls"></a>
      <br><sub>Legion Cooling</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/battery-dark.png"><img src="Assets/Screenshots/battery-dark.png" alt="Battery capacity, wear, and electrical report"></a>
      <br><sub>Battery report</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/overview-dark.png"><img src="Assets/Screenshots/overview-dark.png" alt="Overview with sensor readings and power profile selection"></a>
      <br><sub>Overview and power profiles</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/diagnostics-dark.png"><img src="Assets/Screenshots/diagnostics-dark.png" alt="Diagnostics identity, driver build, and telemetry sources"></a>
      <br><sub>Diagnostics</sub>
    </td>
  </tr>
</table>

<p align="center">
  <a href="Assets/Screenshots/settings-dark.png"><img src="Assets/Screenshots/settings-dark.png" alt="Settings with language, startup options, and update controls" width="520"></a>
  <br><sub>Settings</sub>
</p>

</details>

## Installation

ReYogaSMC requires macOS 11 or newer on `x86_64` with OpenCore, [Lilu](https://github.com/acidanthera/Lilu), and [VirtualSMC](https://github.com/acidanthera/VirtualSMC).

> [!IMPORTANT]
> Keep a bootable copy of your working EFI on a USB drive before changing kexts or ACPI tables.

1. Download matching `ReYogaSMC-<version>-RELEASE.zip` and `ReYogaSMC-App-<version>-RELEASE.zip` archives from [Releases](https://github.com/hoaug-tran/ReYogaSMC/releases/latest) (use `DEBUG` builds when collecting kernel logs).
2. Quit older YogaSMC or ReYogaSMC apps and remove legacy kext entries. Never load `YogaSMC.kext` or `ReYogaSMCAlter.kext` alongside `ReYogaSMC.kext`.
3. Copy `ReYogaSMC.kext` into `EFI/OC/Kexts` and enable it under `Kernel -> Add` in `config.plist` in this order:

   ```text
   Lilu.kext
   VirtualSMC.kext
   ReYogaSMC.kext
   ```

4. Move `ReYogaSMC.app` into `/Applications` and remove old `YogaSMCNC.app`, `ReYogaSMCNC.app`, or `YogaSMCPane.prefPane` installs.
5. Reboot, open `ReYogaSMC.app`, and check Diagnostics to confirm the loaded driver version, profile state, and sensor sources.

Kexts are unsigned and app builds are ad-hoc signed. Installing the app does not install or load the kext, and replacing an ad-hoc signed build can require granting macOS permissions again.

- Launch at login: turn on **Start with macOS** in Settings (approve in System Settings -> Login Items on macOS 13+). Turn on **Hide window when logging in** to keep the app in the menu bar on login while manual launches still open the window.
- Function Key Mapping is opt-in in Keyboard. F1-F20, media keys, recorded shortcuts, and supported firmware keys can launch apps, control media/brightness, or send up to 16 complete shortcuts. Mappings apply to all keyboards. Use Record input when a function key sends a media event. Firmware-swallowed Fn combinations cannot be intercepted; passive HID mappings cannot suppress the original action. Secure Keyboard Entry pauses interception.
- Permissions: Function Key Mapping needs Accessibility; Input Monitoring is optional for observe-only HID/macro keys; Bluetooth hotkeys request Bluetooth access; ITE c968 USB RGB needs Input Monitoring.
- ThinkPad fan control: selecting Manual or Custom Curve requests administrator approval to install `org.reyoga.ReYogaSMC.FanAuthorization`. It stores no password and grants fan session access only. See [SECURITY.md](SECURITY.md) for removal steps.

> [!TIP]
> On ThinkPad laptops missing EC read/write helpers, open Diagnostics and run **Generate ThinkPad SSDT...** instead of copying ACPI samples manually. The app checks running tables, exports `.dsl`, compiled `.aml`, and an analysis file using your installed `iasl` (or a SHA-256 verified cached binary), and lets you confirm the result after reboot with **Verify ThinkPad SSDT**.

## Troubleshooting

<details>
<summary>Driver shows as missing after reboot</summary>

Check `Kernel -> Add` in `config.plist`, verify load order (`Lilu.kext` -> `VirtualSMC.kext` -> `ReYogaSMC.kext`), confirm the app and kext versions match, and inspect the kernel log for `RYSMC` messages.

</details>

<details>
<summary>CPU or GPU temperature is unavailable</summary>

Check active sensor sources in Diagnostics. Where firmware does not expose CPU or GPU temperature, install the matching optional SMC plugin: [SMCProcessor](https://github.com/acidanthera/VirtualSMC) (Intel), [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) (AMD Ryzen), or [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors) (AMD GPU).

</details>

<details>
<summary>Fan controls are locked or unavailable</summary>

Read the exact reason shown in Cooling. Confirm EC read/write helpers are loaded (ThinkPad), verify `-reysafe` is not active, and check that the app and kext protocol versions match. On Legion laptops, raw-MMIO fan curves have been retired; manual WMI fan target RPM is exposed only when firmware provides Other Mode, `CapData00` `VALID|GET|SET`, and `FanTestData` RPM bounds.

</details>

<details>
<summary>Power profile readback fails or Verify ThinkPad SSDT finds no record</summary>

Check the power-profile capability and reason in Diagnostics. DYTC status `1` means success; `0x06` means the firmware requires an unavailable DPTF dependency. ReYogaSMC does not override that dependency. Revision 4 firmware using legacy Quiet mode `0x01` instead of `0x03` is handled automatically after an explicit mode rejection. See [ThinkPad compatibility](Docs/compatibility.md#dytc-power-profiles). For SSDT verification, run **Generate ThinkPad SSDT...** on the current firmware first so the generation record exists.

</details>

<details>
<summary>Start with macOS, hotkeys, or USB RGB do not respond</summary>

Make sure `ReYogaSMC.app` lives in `/Applications`, check System Settings -> Login Items, and re-verify Accessibility and Input Monitoring permissions after updating an ad-hoc signed build.

</details>

> [!TIP]
> Before opening an [issue](https://github.com/hoaug-tran/ReYogaSMC/issues/new/choose), turn on **Detailed logging** in Settings, reproduce the problem once, and run **Diagnostics -> Export diagnostics**. The suggested ZIP name includes the app version and detected model. Export masks serial identifiers and recognized credentials while retaining logs, paths, boot arguments, registry and ACPI evidence. Review unfamiliar free-form content before uploading. See [diagnostic export](Docs/monitoring-and-diagnostics.md#diagnostics-export-and-live-log) for contents and redaction limits.

> [!CAUTION]
> Stop testing immediately if any control causes an unexpected shutdown or loss of cooling. Report security vulnerabilities privately via [SECURITY.md](SECURITY.md).

## Guides

- [Compatibility](Docs/compatibility.md) - ThinkPad, Legion, IdeaPad, and HP firmware rules, optional SMC kexts, ACPI examples, and all boot arguments.
- [Monitoring and diagnostics](Docs/monitoring-and-diagnostics.md) - 1 Hz performance metrics, network and sensor rules, local CSV export, menu bar controls, diagnostic export, and live log.
- [Updates and EFI recovery](Docs/updates-and-recovery.md) - Release checks, signed app/kext updates, read-only OpenCore inspection, Vault limits, and interrupted-update rollback.
- [Hardware report tool](Docs/hardware-tool.md) - Collecting ACPI dumps, Windows probes, and read-only EC snapshots for device support requests.
- [Hardware profiles](HardwareProfiles/README.md) - Shipped ACPI and USB RGB profiles, schema fields, and header regeneration.
- [Legion fan control contracts](Docs/Legion-Custom-Fan-Curve-Research.md) - Why raw-MMIO fan writes were retired and which WMI cooling and telemetry paths are supported.
- [Contributing](CONTRIBUTING.md) - Code layout, build and test workflows, signing, update packaging, and CI.
- [Security policy](SECURITY.md) - Vulnerability reporting, fan-broker boundaries, legacy privilege checks, and helper removal.

## Build from source

Requires macOS with Xcode and Command Line Tools:

```sh
git clone https://github.com/hoaug-tran/ReYogaSMC.git
cd ReYogaSMC
bash Scripts/bootstrap.sh
bash Scripts/build.sh Debug
bash Scripts/build.sh Release
```

Build outputs are written to `build/`. Pinned dependency revisions and SHA-256 checksums live in [Scripts/dependencies.json](Scripts/dependencies.json); see [CONTRIBUTING.md](CONTRIBUTING.md) for testing, signing, and packaging.

## Credits and license

- [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen); original copyright and license notices are retained.
- [Acidanthera](https://github.com/acidanthera) for Lilu, VirtualSMC, MacKernelSDK, and MaciASL.
- Protocol references: Linux [thinkpad_acpi](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/thinkpad_acpi.c), [ideapad-laptop](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/ideapad-laptop.c), [lenovo-wmi](https://github.com/torvalds/linux/tree/master/drivers/platform/x86/lenovo) (`other`, `capdata`, `gamezone`, `hotkey-utilities`), [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux), [LenovoLegionToolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit), and [OpenRGB](https://gitlab.com/CalcProgrammer1/OpenRGB).
- Optional sensor kexts: [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) and [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors).
- ACPI tools: [ACPICA](https://github.com/open-acpica/acpica).

Licensed under [GPL v2.0](LICENSE).
