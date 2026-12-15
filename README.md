<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/readme-dark.svg">
  <img src="Assets/Brand/readme-light.svg" alt="ReYogaSMC" width="480">
</picture>

<p>Sensors, hotkeys, fan control, and hardware management for Lenovo and HP laptops on macOS.</p>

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

<a href="Assets/Screenshots/overview.png">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/overview.png">
    <source media="(prefers-color-scheme: light)" srcset="Assets/Screenshots/overview-light.png">
    <img src="Assets/Screenshots/overview.png" alt="ReYogaSMC Overview showing CPU, GPU, storage, memory proximity, fan speeds, battery state, and power profile controls" width="740">
  </picture>
</a>

<p><sub>Preview of Overview on a Lenovo Legion 7 16ACHg6 fixture. Available controls depend on your laptop and firmware.</sub></p>

</div>

ReYogaSMC is a fork of [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen). It includes a VirtualSMC plugin, Lenovo ACPI/WMI controls, HP WMI sensor support and a macOS app in English and Vietnamese. Simplified Chinese (`zh-Hans`) is also included.

## Features

ReYogaSMC pairs a VirtualSMC plugin (`ReYogaSMC.kext`) with a native macOS app (`ReYogaSMC.app`) covering Overview, Performance, Device, Cooling, Battery, Lighting, Diagnostics, and Settings. Battery telemetry, AppleSMC temperatures, read-only NVMe SMART drive temperatures, and supported USB RGB controllers work even without a VPC driver loaded.

| Interface                      | What works                                                                                                        | Notes                                                                                             |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| ThinkPad HKEY & EC             | Hotkeys, Fn Lock, keyboard backlight, charge thresholds, DYTC power profiles, mute LEDs, fan modes, Custom Curve  | Manual fan control requires EC helpers and root fan authorization                                 |
| IdeaPad, Yoga, Legion, LOQ     | Battery conservation, rapid charge, keyboard backlight, Fn Lock, Always-On USB, native ACPI sensors               | Generic controls work directly; native sensors use [HardwareProfiles](HardwareProfiles/README.md) |
| Legion Game Zone WMI           | Power profiles, Full Speed fan toggle, Display Overdrive, Touchpad/Win lock, Y-Logo/port lights, CPU power limits | CPU power limits require `-reycpupower`; experimental MMIO fan curves stay off                    |
| HP WMI & Intel HID             | Mapped temperature and fan sensors, supported hotkey events                                                       | Limited to mapped HP sensor schemas and `ReYogaHIDD` events                                       |
| AppleSMC & NVMe SMART          | CPU/GPU and additional SMC temperatures, battery health/electrical readings, read-only NVMe temperatures          | CPU/GPU SMC keys depend on optional sensor kexts                                                  |
| ITE c968 USB RGB (`048d:c968`) | Static, Breathing, Spectrum, and Factory modes, zone colors, per-key JSON import                                  | Requires Input Monitoring permission and a single matching controller                             |

App features also include 1 Hz live performance graphs (CPU, memory, storage, network, sensors) with local CSV recording, menu bar telemetry and profile switching, hidden launch at login, in-app language switching (`en`, `vi`, `zh-Hans`), read-only OpenCore inspection, and signed app/kext updates with rollback.

Recognizing a laptop model or reading a sensor never enables unverified firmware writes. Unsupported or unvalidated controls stay locked and show the exact reason in Cooling or Diagnostics.

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/performance.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/performance.png">
          <source media="(prefers-color-scheme: light)" srcset="Assets/Screenshots/performance-light.png">
          <img src="Assets/Screenshots/performance.png" alt="Performance view showing CPU utilization history and CSV recording">
        </picture>
      </a>
      <br><sub>Performance monitoring and local CSV recording</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/cooling-thinkpad.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/cooling-thinkpad.png">
          <source media="(prefers-color-scheme: light)" srcset="Assets/Screenshots/cooling-thinkpad-light.png">
          <img src="Assets/Screenshots/cooling-thinkpad.png" alt="ThinkPad Cooling view with interactive Custom Curve editor">
        </picture>
      </a>
      <br><sub>ThinkPad Cooling with interactive Custom Curve</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/device.png">
        <img src="Assets/Screenshots/device.png" alt="Legion Device controls">
      </a>
      <br><sub>Legion Device controls and hotkey permissions</sub>
    </td>
    <td align="center" width="50%">
      <a href="Assets/Screenshots/device-thinkpad.png">
        <img src="Assets/Screenshots/device-thinkpad.png" alt="ThinkPad Device charge thresholds">
      </a>
      <br><sub>ThinkPad charge thresholds and Fn Lock</sub>
    </td>
  </tr>
</table>

<details>
<summary>More screenshots (Legion Cooling, Battery, Lighting, Diagnostics, Settings)</summary>

| Legion Cooling                                                                      | Battery                                                                             |
| ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| [![Legion Cooling](Assets/Screenshots/cooling.png)](Assets/Screenshots/cooling.png) | [![Battery report](Assets/Screenshots/battery.png)](Assets/Screenshots/battery.png) |

| Lighting & RGB                                                                              | Diagnostics                                                                              |
| ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| [![Lighting and USB RGB](Assets/Screenshots/lighting.png)](Assets/Screenshots/lighting.png) | [![Diagnostics](Assets/Screenshots/diagnostics.png)](Assets/Screenshots/diagnostics.png) |

<p align="center">
  <a href="Assets/Screenshots/settings.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/settings.png">
      <source media="(prefers-color-scheme: light)" srcset="Assets/Screenshots/settings-light.png">
      <img src="Assets/Screenshots/settings.png" alt="Settings with language, login startup, signed updates, and OpenCore inspection" width="540">
    </picture>
  </a>
</p>

</details>

## Installation

Requires macOS 11 or newer on `x86_64` with OpenCore, [Lilu](https://github.com/acidanthera/Lilu), and [VirtualSMC](https://github.com/acidanthera/VirtualSMC). Keep a bootable EFI backup before changing kexts or ACPI tables.

1. Download the matching kext and app archives from [Releases](https://github.com/hoaug-tran/ReYogaSMC/releases/latest) (`RELEASE` for normal use, `DEBUG` for kernel logs).

   | Archive                               | Contents                                 |
   | ------------------------------------- | ---------------------------------------- |
   | `ReYogaSMC-<version>-RELEASE.zip`     | Release `ReYogaSMC.kext`                 |
   | `ReYogaSMC-<version>-DEBUG.zip`       | Debug `ReYogaSMC.kext`                   |
   | `ReYogaSMC-App-<version>-RELEASE.zip` | Release `ReYogaSMC.app` and login helper |
   | `ReYogaSMC-App-<version>-DEBUG.zip`   | Debug `ReYogaSMC.app` and login helper   |

2. Quit any older YogaSMC/ReYogaSMC app and remove legacy kext entries. Never load `YogaSMC.kext` or `ReYogaSMCAlter.kext` alongside `ReYogaSMC.kext`.
3. Copy `ReYogaSMC.kext` into `EFI/OC/Kexts` and enable it under `Kernel -> Add` in `config.plist` in this order:

   ```text
   Lilu.kext
   VirtualSMC.kext
   ReYogaSMC.kext
   ```

4. Move `ReYogaSMC.app` into `/Applications` and remove old `YogaSMCNC.app`, `ReYogaSMCNC.app`, or `YogaSMCPane.prefPane` copies.
5. Reboot, launch `ReYogaSMC.app`, and check Diagnostics to confirm the loaded driver version and sensor sources.

Kexts are unsigned; app builds are ad-hoc signed. Installing `ReYogaSMC.app` does not install or load `ReYogaSMC.kext`.

### Permissions and startup

Keep the app in `/Applications`. Replacing an ad-hoc signed build may require granting macOS permissions again.

- Enable **Start with macOS** in Settings to launch at login (approve in System Settings -> Login Items on macOS 13+). Enable **Hide window when logging in** to stay in the menu bar on login while keeping manual opens normal.
- Keyboard hotkeys need Accessibility and Input Monitoring. Bluetooth hotkeys request Bluetooth access. ITE c968 USB RGB needs Input Monitoring.
- ThinkPad manual fan modes install a root fan-authorization helper (`org.reyoga.ReYogaSMC.FanAuthorization`) via the macOS administrator dialog. It stores no password and grants fan session access only. See [SECURITY.md](SECURITY.md) to remove it.

## ThinkPad ACPI helpers

If Cooling reports missing EC read/write helpers on a ThinkPad:

1. Open Diagnostics and click **Generate ThinkPad SSDT...**.
2. Pick an output location. The app inspects running tables and exports `.dsl` source, compiled `.aml`, and an analysis file.
3. Review the output, keep existing EC/battery patches, and add the `.aml` under OpenCore `ACPI -> Add`.
4. Reboot and click **Verify ThinkPad SSDT** in Diagnostics.

The app uses an installed `iasl` first (`/usr/local/bin/iasl`, `/opt/homebrew/bin/iasl`, `PATH`, `~/bin/iasl`, `IASLPath`, or MaciASL's compiler) and otherwise downloads a pinned macOS binary verified by SHA-256 into its own cache. Generated tables are never installed automatically.

## Documentation

| Guide                                                                    | Contents                                                                                                   |
| ------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------- |
| [Compatibility](Docs/compatibility.md)                                   | ThinkPad, Legion, IdeaPad, and HP limits, optional sensor kexts, ACPI samples, and boot arguments          |
| [Monitoring and diagnostics](Docs/monitoring-and-diagnostics.md)         | Performance metrics, 1 Hz sampling, CSV export format, menu bar controls, diagnostic archive, and live log |
| [Updates and EFI recovery](Docs/updates-and-recovery.md)                 | Release checks, signed app/kext updates, read-only OpenCore inspection, Vault limits, and recovery         |
| [Hardware report tool](Docs/hardware-tool.md)                            | Collecting ACPI tables, Windows probes, and read-only EC snapshots for device support                      |
| [Hardware profiles](HardwareProfiles/README.md)                          | Shipped ACPI and USB RGB profiles, schema fields, and profile regeneration                                 |
| [Legion fan control contracts](Docs/Legion-Custom-Fan-Curve-Research.md) | MMIO offsets, write-authorization gates, and recovery rules for the experimental Legion backend            |
| [Contributing](CONTRIBUTING.md)                                          | Code layout, build/test commands, signing, update packaging, and CI                                        |
| [Security policy](SECURITY.md)                                           | Vulnerability reporting, privilege boundaries, and helper removal                                          |

## Troubleshooting

| Problem                     | Check                                                                                                             |
| --------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Driver missing              | OpenCore `Kernel -> Add` entry, load order (`Lilu` -> `VirtualSMC` -> `ReYogaSMC`), matching versions, kernel log |
| CPU or GPU temp missing     | Sensor sources in Diagnostics; add `SMCProcessor`, `SMCAMDProcessor`, or `SMCRadeonSensors` if needed             |
| Fan controls locked         | EC helper status, protocol version, Safe Mode (`-reysafe`), and the reason shown in Cooling                       |
| Power profile read error    | Refresh and retry; export diagnostics if firmware still returns no valid mode                                     |
| Verify SSDT finds no record | Generate the SSDT for the current firmware first                                                                  |
| Login item blocked          | Confirm app is in `/Applications` and check System Settings -> Login Items                                        |

For bug reports, turn on **Detailed logging** in Settings, reproduce the issue once, and run **Diagnostics -> Export diagnostics**. Review `ReYoga-diagnostics.zip` before attaching it because logs and ACPI tables can include machine identifiers or local paths. Open an [issue](https://github.com/hoaug-tran/ReYogaSMC/issues/new/choose) with your laptop model, BIOS, macOS, app/kext versions, action, and observed result. Stop testing any control that causes shutdown or loss of cooling.

## Build from source

Requires macOS with Xcode and Command Line Tools:

```sh
git clone https://github.com/hoaug-tran/ReYogaSMC.git
cd ReYogaSMC
bash Scripts/bootstrap.sh
bash Scripts/build.sh Debug
bash Scripts/build.sh Release
```

Outputs go to `build/`. Pinned dependency versions and checksums live in [Scripts/dependencies.json](Scripts/dependencies.json). See [CONTRIBUTING.md](CONTRIBUTING.md) for tests, signing, and packaging.

## Credits and license

- [YogaSMC](https://github.com/zhen-zen/YogaSMC) by [Zhen](https://github.com/zhen-zen); original copyright and license notices are preserved.
- [Acidanthera](https://github.com/acidanthera) for Lilu, VirtualSMC, MacKernelSDK, and MaciASL.
- Protocol references: Linux [thinkpad_acpi](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/thinkpad_acpi.c), [ideapad-laptop](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/lenovo/ideapad-laptop.c), [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux), [LenovoLegionToolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit), and [OpenRGB](https://gitlab.com/CalcProgrammer1/OpenRGB).
- Optional sensor kexts: [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) and [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors).
- ACPI tools: [ACPICA](https://github.com/open-acpica/acpica).

Licensed under [GPL v2.0](LICENSE).
