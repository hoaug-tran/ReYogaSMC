<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/readme-dark.svg">
  <img src="Assets/Brand/readme-light.svg" alt="ReYogaSMC" width="460">
</picture>

<p>Sensors, hotkeys, fan control and firmware tools for Lenovo and HP laptops running macOS.</p>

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
  <img src="Assets/Screenshots/overview-dark.png" alt="ReYogaSMC Overview on a Legion 7 with CPU, GPU, storage and RAM temperatures, fan speeds, battery state and power profiles" width="680">
</a>

<p><sub>Overview rendered from a Lenovo Legion 7 16ACHg6 preview fixture. Available controls depend on your laptop and firmware.</sub></p>

</div>

ReYogaSMC is a fork of [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen). It has two parts: a kernel driver (`ReYogaSMC.kext`) that talks to Lenovo and HP firmware and publishes sensors through VirtualSMC, and a menu bar app (`ReYogaSMC.app`) in English, Vietnamese, Simplified Chinese and Italian.

## Features

**Sensors and monitoring**

- CPU, GPU, fan, battery and NVMe drive temperatures from firmware, AppleSMC and SMART, with the source of each reading shown in Diagnostics.
- A Monitoring page with 1 Hz history for CPU, memory, storage, network, GPU and sensors, and CSV recording of up to 300 samples.
- Sensor readings and power profile switching in the menu bar.

**Power and cooling**

- Power profiles through ThinkPad DYTC (revision 4 and later) and Lenovo Game Zone, including Custom and read-only Extreme modes where firmware supports them.
- A power profile to switch to when the adapter is connected or removed. On Legion firmware that runs Performance and Custom as Balanced on battery, those two stay locked until the adapter is back.
- AI Engine in Balanced on Legion and LOQ firmware that reports it. Firmware turns it off on every profile change; the app turns it back on when Balanced runs again.
- ThinkPad manual fan levels, Full Speed and an editable fan curve backed by a kernel watchdog.
- Legion and LOQ fan control through Lenovo WMI or, on Legion Gen 6, the EC fan table: manual levels 1 to 7, a Custom Curve per power profile, fan ramp and Full Speed, within the limits the firmware reports.
- CPU boost and sustained power limits on Lenovo models that publish them.

**Battery**

- ThinkPad charge thresholds, inhibit charge and force discharge.
- IdeaPad and Legion conservation mode, rapid charge and Always-On USB.
- Capacity, wear, current, power and temperature readings for any laptop.

**Keyboard and lighting**

- Lenovo hotkeys, Fn Lock, touchpad lock, keyboard backlight and idle timeout.
- Speaker and microphone mute LEDs kept in sync with macOS.
- Optional function key mapping that runs without the Lenovo driver.
- ITE `048d:c968` USB RGB keyboards and Legion logo and port lights.

**Diagnostics and updates**

- Diagnostic ZIP export with serial numbers, credentials, MAC addresses and Wi-Fi names redacted.
- ThinkPad SSDT generation and verification for missing EC helpers.
- Signed app and kext updates with verified backups and rollback.

> [!NOTE]
> Recognizing a laptop model or reading a sensor never enables firmware writes. Each control needs a supported firmware interface and valid values, and checks readback where the firmware allows it. When a control is unavailable, Cooling or Diagnostics shows the reason.

## Supported laptops

| Family                     | Driver       | Notes                                                                                                             |
| -------------------------- | ------------ | ----------------------------------------------------------------------------------------------------------------- |
| ThinkPad                   | `ThinkVPC`   | HKEY and EC methods; no hardware profile needed. Fan control needs EC read/write helpers.                         |
| IdeaPad, Yoga, Legion, LOQ | `IdeaVPC`    | ACPI VPC and Lenovo WMI. Native sensor reads on models listed in [hardware profiles](HardwareProfiles/README.md). |
| Lenovo `VPC0000` devices   | `ReYogaVPC`  | DYTC power profiles and keyboard backlight.                                                                       |
| HP                         | `DYVPC`      | WMI hotkey events, temperature and fan sensors.                                                                   |
| Intel HID                  | `ReYogaHIDD` | Hotkey events from `INT33D5` through `INTC10F2`.                                                                  |

[Compatibility](Docs/compatibility.md) lists firmware requirements, power profile encodings and every boot argument.

### Fan and CPU power control

Manual fan levels, Custom Curve, Full Speed and CPU power limits are verified on the Lenovo Legion 7 16ACHg6 (82N6, BIOS `GKCN65WW`) and need no boot arguments there.

- Fan levels follow the table the firmware runs in the current power profile: level 7 is 4500 RPM in Performance and in Balanced with AI Engine, 3800 RPM in Balanced and 3500 RPM in Quiet.
- A manual level or curve keeps running after a power profile change; the driver pins the new profile's table about two seconds after the EC loads it.
- Firmware runs Full Speed (about 6000 RPM) only in the Custom power profile, so the switch is hidden in the others.

[Legion fan control](Docs/legion-fan-control.md) explains the EC table, the pinned table that keeps the EC stable and the hardware results.

Other models get only the controls their firmware reports, and writes that are not verified stay off. To add a model, [open an issue](https://github.com/hoaug-tran/ReYogaSMC/issues/new/choose) with a diagnostic export; support is added after its fan table and power limits are checked. To test the Legion Gen 6 EC fan table on another Gen 6 model before then, boot with `-reyecfan`.

> [!CAUTION]
> Fan, CPU power and AI Engine changes on models that are not verified are made at your own risk. Firmware can cut power without a kernel panic when CPU or GPU power rises past what the laptop allows. If the laptop shuts down immediately, stop using the control, remove `-reyecfan` if it is set, restore the firmware defaults and open an issue with a diagnostic export.

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/performance-dark.png"><img src="Assets/Screenshots/performance-dark.png" alt="System monitoring with CPU history and CSV recording"></a>
      <br><sub>Monitoring and CSV recording</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/cooling-thinkpad-dark.png"><img src="Assets/Screenshots/cooling-thinkpad-dark.png" alt="ThinkPad Cooling with interactive Custom Curve editor"></a>
      <br><sub>ThinkPad Cooling with Custom Curve</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/keyboard-legion-dark.png"><img src="Assets/Screenshots/keyboard-legion-dark.png" alt="Legion Keyboard and Lighting with Fn lock, backlight brightness and RGB zones"></a>
      <br><sub>Legion keyboard and RGB lighting</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/battery-thinkpad-dark.png"><img src="Assets/Screenshots/battery-thinkpad-dark.png" alt="ThinkPad Battery with charge thresholds, capacity and wear"></a>
      <br><sub>ThinkPad charge thresholds and battery health</sub>
    </td>
  </tr>
</table>

<details>
<summary>More screenshots: Legion Cooling, Legion Battery, Function key mapping, Diagnostics, Settings</summary>

<table>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/cooling-legion-dark.png"><img src="Assets/Screenshots/cooling-legion-dark.png" alt="Legion Cooling with the power profile and fan controls that stay locked until verified"></a>
      <br><sub>Legion Cooling</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/battery-dark.png"><img src="Assets/Screenshots/battery-dark.png" alt="Legion Battery with Conservation, Rapid charge, capacity and wear"></a>
      <br><sub>Legion charging and battery health</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/keyboard-mapping-dark.png"><img src="Assets/Screenshots/keyboard-mapping-dark.png" alt="Function key mapping with F1 set to Mute and F12 set to Calculator"></a>
      <br><sub>Function key mapping</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/diagnostics-dark.png"><img src="Assets/Screenshots/diagnostics-dark.png" alt="Diagnostics identity, driver build, and telemetry sources"></a>
      <br><sub>Diagnostics</sub>
    </td>
  </tr>
</table>

<p align="center">
  <a href="Assets/Screenshots/settings-dark.png"><img src="Assets/Screenshots/settings-dark.png" alt="Settings with language, appearance, color style, startup and update options" width="520"></a>
  <br><sub>Settings</sub>
</p>

</details>

## Installation

ReYogaSMC needs macOS 11 or later on `x86_64` with OpenCore, [Lilu](https://github.com/acidanthera/Lilu) and [VirtualSMC](https://github.com/acidanthera/VirtualSMC).

> [!IMPORTANT]
> Keep a bootable copy of your working EFI on a USB drive before changing kexts or ACPI tables.

1. Download `ReYogaSMC-<version>-RELEASE.zip` and `ReYogaSMC-App-<version>-RELEASE.zip` from the same [release](https://github.com/hoaug-tran/ReYogaSMC/releases/latest). Use the `DEBUG` builds when you need kernel logs.
2. Quit any older YogaSMC or ReYogaSMC app and remove old kext entries. Never load `YogaSMC.kext` or `ReYogaSMCAlter.kext` together with `ReYogaSMC.kext`.
3. Copy `ReYogaSMC.kext` to `EFI/OC/Kexts` and add it under `Kernel > Add` in `config.plist`, after Lilu and VirtualSMC:

   ```text
   Lilu.kext
   VirtualSMC.kext
   ReYogaSMC.kext
   ```

4. In the same `config.plist`, add `0x08` to `Misc > Security > ExposeSensitiveData` (the default `0x06` becomes `0x0E`, shown as `6` and `14` in ProperTree) so the app can read the [exact laptop model](Docs/monitoring-and-diagnostics.md#show-the-exact-laptop-model). Skip this if the value already includes `0x08`.
5. Move `ReYogaSMC.app` to `/Applications` and delete old `YogaSMCNC.app`, `ReYogaSMCNC.app` or `YogaSMCPane.prefPane` copies.
6. Reboot, open the app and check Diagnostics for the loaded driver version, profile match and sensor sources.

The kext is unsigned and the app is ad-hoc signed. Installing the app does not install or load the kext. After replacing an ad-hoc signed build, macOS may ask for permissions again.

### After installing

- **Start at login:** turn on **Start with macOS** in Settings. On macOS 13 and later, approve the app in System Settings > General > Login Items. **Hide window when logging in** keeps login launches in the menu bar.
- **Function key mapping:** turn it on in Keyboard. F1-F20, media keys, recorded shortcuts and supported firmware keys can open apps, control media and brightness, or send up to 16 shortcuts. Fn combinations handled entirely by firmware cannot be remapped, and Secure Keyboard Entry pauses mapping.
- **Permissions:** function key mapping needs Accessibility. Input Monitoring is needed for observe-only HID keys and ITE USB RGB keyboards. Bluetooth hotkeys ask for Bluetooth access.
- **Fan control:** the first Manual or Custom Curve selection asks for administrator approval to install the `org.reyoga.ReYogaSMC.FanAuthorization` helper. It stores no password and only grants fan access. [SECURITY.md](SECURITY.md) explains how to remove it.

> [!TIP]
> If a ThinkPad is missing EC read/write helpers, open Diagnostics and run **Generate ThinkPad SSDT...** instead of copying ACPI samples by hand. The app reads the running tables, exports `.dsl`, `.aml` and an analysis file using your installed `iasl` or a checksum-verified download, and **Verify ThinkPad SSDT** confirms the result after reboot.

## Troubleshooting

<details>
<summary>The driver shows as missing after reboot</summary>

Check `Kernel > Add` in `config.plist` and the load order (Lilu, then VirtualSMC, then ReYogaSMC). Make sure the app and kext come from the same release, and look for `RYSMC` lines in the kernel log.

</details>

<details>
<summary>Overview says the driver comes from a different release</summary>

The kext loaded at boot and the app are from different releases. Copy `ReYogaSMC.kext` from the same release as the app to `EFI/OC/Kexts` and restart. Until then, a kext more than two releases older, or one built before 2.2.2, keeps firmware controls off.

</details>

<details>
<summary>A yellow ! appears next to the laptop model</summary>

The exact model is unknown because OpenCore hides the firmware product name by default. Add `0x08` to `Misc > Security > ExposeSensitiveData` (`0x06` becomes `0x0E`, or `6` becomes `14` in ProperTree) and restart. See [Show the exact laptop model](Docs/monitoring-and-diagnostics.md#show-the-exact-laptop-model).

</details>

<details>
<summary>CPU or GPU temperature is missing</summary>

Diagnostics shows which source each sensor uses. When firmware does not report CPU or GPU temperature, add the matching SMC plugin: [SMCProcessor](https://github.com/acidanthera/VirtualSMC) for Intel, [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) for AMD Ryzen or [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors) for AMD GPUs.

</details>

<details>
<summary>Fan controls are locked</summary>

Cooling shows the exact reason. On ThinkPad, check that EC read/write helpers are loaded and that `-reysafe` is not set. On Legion, manual fan target RPM appears only when firmware provides WMI Other Mode, `CapData00` with `VALID`, `GET` and `SET`, and `FanTestData` RPM limits. Custom Curve also accepts a working WMI fan table, or the Legion Gen 6 EC fan table, which needs `-reyecfan` on models other than the Legion 7 16ACHg6.

</details>

<details>
<summary>Power profiles do not change or read back</summary>

Diagnostics shows the power profile capability and its reason. DYTC status `1` means success, and `0x06` means firmware requires a DPTF dependency that is not available; ReYogaSMC does not override it. See [DYTC power profiles](Docs/compatibility.md#dytc-power-profiles). If **Verify ThinkPad SSDT** finds no record, run **Generate ThinkPad SSDT...** on the current firmware first.

</details>

<details>
<summary>Start at login, hotkeys or USB RGB do not respond</summary>

Keep `ReYogaSMC.app` in `/Applications`, check System Settings > General > Login Items, and grant Accessibility and Input Monitoring again after updating an ad-hoc signed build.

</details>

> [!TIP]
> Before opening an [issue](https://github.com/hoaug-tran/ReYogaSMC/issues/new/choose), turn on **Detailed logging** in Settings, reproduce the problem once, then use **Diagnostics > Export diagnostics**. The export masks serial numbers, recognized credentials, MAC addresses and Wi-Fi names but keeps logs, paths, boot arguments and ACPI data, so look through anything unfamiliar before uploading. [Diagnostic export](Docs/monitoring-and-diagnostics.md#diagnostics-export-and-live-log) lists what is included.

> [!CAUTION]
> Stop testing at once if a control causes an unexpected shutdown or loss of cooling. Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Documentation

| Guide                                                            | Covers                                                                                                    |
| ---------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| [Compatibility](Docs/compatibility.md)                           | Firmware rules for ThinkPad, Legion, IdeaPad and HP, optional SMC kexts, ACPI examples and boot arguments |
| [Monitoring and diagnostics](Docs/monitoring-and-diagnostics.md) | Monitoring metrics, CSV export, menu bar, diagnostic export and live log                                  |
| [Updates and EFI recovery](Docs/updates-and-recovery.md)         | Release checks, signed updates, OpenCore inspection, Vault limits and rollback                            |
| [Hardware report tool](Docs/hardware-tool.md)                    | Collecting ACPI dumps, Windows probes and EC snapshots for support requests                               |
| [Hardware profiles](HardwareProfiles/README.md)                  | Shipped ACPI and USB RGB profiles and the profile schema                                                  |
| [Legion fan control](Docs/legion-fan-control.md)                 | Custom Curve backends on Legion and IdeaPad and the Gen 6 EC fan table                                    |
| [Contributing](CONTRIBUTING.md)                                  | Code layout, building, testing, signing, packaging and CI                                                 |
| [Security policy](SECURITY.md)                                   | Reporting vulnerabilities, fan helper limits and helper removal                                           |

## Build from source

You need macOS with Xcode and the Command Line Tools:

```sh
git clone https://github.com/hoaug-tran/ReYogaSMC.git
cd ReYogaSMC
bash Scripts/bootstrap.sh
bash Scripts/build.sh Debug
bash Scripts/build.sh Release
```

Builds go to `build/`. [Scripts/dependencies.json](Scripts/dependencies.json) pins dependency revisions and SHA-256 checksums. [CONTRIBUTING.md](CONTRIBUTING.md) covers testing, signing and packaging.

## Credits and license

- [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen). Original copyright and license notices are kept.
- [Acidanthera](https://github.com/acidanthera) for Lilu, VirtualSMC, MacKernelSDK and MaciASL.
- Protocol references: Linux [thinkpad_acpi](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/thinkpad_acpi.c), [ideapad-laptop](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/ideapad-laptop.c) and [lenovo-wmi](https://github.com/torvalds/linux/tree/master/drivers/platform/x86/lenovo) (`other`, `capdata`, `gamezone`, `hotkey-utilities`), [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux), [LenovoLegionToolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit) and [OpenRGB](https://gitlab.com/CalcProgrammer1/OpenRGB).
- Optional sensor kexts: [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) and [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors).
- ACPI tools: [ACPICA](https://github.com/open-acpica/acpica).

Licensed under [GPL v2.0](LICENSE).
