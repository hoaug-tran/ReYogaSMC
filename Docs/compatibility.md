# Compatibility

ReYogaSMC targets specific firmware interfaces, not every feature on every laptop. Check Diagnostics in the app for the loaded driver, sensor sources, and the reason any control is unavailable.

A recognized model name, profile match, or readable sensor never authorizes firmware writes.

## ThinkPad

ThinkPad controls use HKEY and EC methods directly and do not need a JSON profile from `HardwareProfiles/`.

| Feature             | Requirements and limits                                                                                                         |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| Charge thresholds   | Start 0-99%, stop 1-100%. Firmware must support the command and ordering.                                                       |
| Battery selection   | Shown only when firmware supports individual battery addressing.                                                                |
| Power profiles      | Requires a supported DYTC MMC or PSC interface and readable mode. Polling preserves lap mode; wake restores the active profile. |
| Fan RPM             | Requires EC helpers or native fan reads. Failed reads show unavailable; a stopped fan reads 0 RPM.                              |
| Manual / Full Speed | Requires ThinkPad fan protocol v1, EC read/write helpers, root fan authorization, and confirmed readback.                       |
| Custom Curve        | Requires Manual fan prerequisites, the driver watchdog (`ThinkFanCurveVersion = 1`), and fresh CPU temperature data.            |
| Mute LEDs           | Speaker mute LED needs `GSMS`/`SSMS` (`MuteLEDSupport`) and CoreAudio output observation. Mic mute LED needs `MMTG`/`MMTS`.     |

### Power profiles and thermal protection

ReYogaSMC never substitutes an unrequested power profile. When lap mode (CQL) masks DYTC readback on PSC platforms with unreadable ACPI fields, the driver keeps the configured profile so controls stay usable. If readback fails for other reasons, the current mode stays unavailable.

Firmware skin temperature protection (STP) and lap mode (CQL) stay enabled by default. On desk setups where sticky 600 MHz (STP) or 14 W (CQL) throttling happens after boot or wake, add `-reynolap` or `-reynostp`. Both flags request clearing those states on startup, wake, and polling on supported firmware. Leave both unset to keep firmware protection active.

### Fan control and watchdogs

Manual fan control and Custom Curve install a root fan-authorization broker (`org.reyoga.ReYogaSMC.FanAuthorization`) via the macOS administrator dialog. It pins the app's code hash and macOS user, verifies XPC peer audit tokens, and grants fan sessions only, never raw EC access. See [SECURITY.md](../SECURITY.md) to remove it.

Fan level 0 requires both the app's fan-stop preference and `-reyfanstop`. BIOS Auto and Full Speed are separate firmware modes; Full Speed does not guarantee a fixed RPM.

Custom curves require the app to stay open. Stale temperature readings, app exit, driver disconnect, or sleep stop the curve and request BIOS Auto. The driver watchdog also requests Auto if curve updates stop. Failed restoration remains an error.

Enable **Restore fan mode at startup** in Cooling to restore confirmed Auto, Manual, or Full Speed modes for the same firmware identity. Saved curve drafts are keyed by firmware and fan. With startup restoration enabled, a saved Custom Curve waits for fresh temperature data before resuming; otherwise restart it manually after wake or reconnect.

## IdeaPad, Yoga, Legion, and LOQ

Generic battery, keyboard backlight, Fn Lock, and Always-On USB controls use standard IdeaPad ACPI methods without Game Zone WMI. Conservation mode uses the firmware's charge target, which varies by model.

Native ACPI sensors use [HardwareProfiles](../HardwareProfiles/README.md). Matching requires a Lenovo DSDT, matching OEM table ID, and a unique machine-type or PCI/ACPI `_SUB` subsystem ID match. Reported BIOS families must agree; conflicting identities disable model-specific access. Each sensor is validated independently, with WMI fallback where supported.

### Legion Game Zone WMI limits

| Control           | Requirements and limits                                                                                                                                                                                                                                            |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Full Speed        | Needs firmware capability and confirmed readback. A zero transport return alone is not confirmation.                                                                                                                                                               |
| Thermal policy    | Shared cooling loops, offline dGPUs, and EC policies differ across models and BIOS versions. An offline GPU sensor never changes thermal policy or unlocks writes.                                                                                                 |
| Custom fan curves | The experimental IdeaVPC MMIO curve engine stays off on all shipped profiles (`verified_writes = 0`). Model matches, readable RPM, boot args, and read-only bridges do not enable writes. See [Legion fan control contracts](Legion-Custom-Fan-Curve-Research.md). |
| CPU power limits  | Disabled by default, including getters. Add `-reycpupower` to allow sustained and boost wattage requests. Firmware range, step, and readback checks still apply; saved limits stay bound to the edited power profile.                                              |

## HP WMI and Intel HID

HP WMI exports mapped numeric sensors and supported events. It parses legacy and modern sensor packages, decimal modifiers, Celsius/Fahrenheit/Kelvin units, RPM, and length-prefixed UTF-16LE strings, rejecting invalid lengths, encodings, or types.

Only mapped HP sensor names are exported, and the separate Elite x2 brightness interface is not implemented. Intel HID support covers the events handled by `ReYogaHIDD`.

## Sensors and lighting

The app prefers valid AppleSMC temperatures and falls back to firmware readings. Battery, AppleSMC, NVMe SMART, and USB RGB sources work without a loaded VPC driver.

| Hardware          | Optional SMC provider                                                                                                |
| ----------------- | -------------------------------------------------------------------------------------------------------------------- |
| AMD Ryzen CPU     | [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) (detects `SMCAMDProcessor` and `SMCProcessorAMD`) |
| Intel CPU         | [SMCProcessor](https://github.com/acidanthera/VirtualSMC)                                                            |
| Supported AMD GPU | [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors)                                                  |

An integrated GPU does not always expose a separate temperature key. The app also discovers published AppleSMC `T*` temperature keys (up to 256 keys, refreshed every 5 seconds, including `TM0P`, `TM0D`, `TH0a`, `TH0b`, `TA0P`, and `TPCD`) and read-only NVMe SMART drive temperatures (up to 32 drives, refreshed every 30 seconds). No guessed EC addresses are probed and no SMART writes occur.

The ITE c968 USB RGB controller (`048d:c968`) requires the HID interfaces and 192-byte feature report defined in [ite-c968-gen6.json](../HardwareProfiles/ite-c968-gen6.json). Multiple matching controllers leave RGB unavailable. Sent reports confirm USB transport, not physical LED output. Breathing and Spectrum run while the app is open and stop before sleep.

Visible readings refresh every 500 ms; background firmware refreshes run every 2 seconds. Stale snapshots disable firmware controls while keeping independent battery, SMC, and USB sources active.

## ACPI patch samples

On ThinkPad laptops, use **Diagnostics -> Generate ThinkPad SSDT...** instead of copying samples by hand. Files under `ReYogaSMC/ACPIExamples/` are manual review examples, not universal patches:

| Sample                                                           | Purpose                                                        |
| ---------------------------------------------------------------- | -------------------------------------------------------------- |
| [SSDT-ThinkPad.dsl](../ReYogaSMC/ACPIExamples/SSDT-ThinkPad.dsl) | ThinkPad EC helpers and Darwin OS flags                        |
| [SSDT-ECRW.dsl](../ReYogaSMC/ACPIExamples/SSDT-ECRW.dsl)         | Standalone Darwin-scoped EC byte read/write helpers            |
| [SSDT-THINK.dsl](../ReYogaSMC/ACPIExamples/SSDT-THINK.dsl)       | Legacy ThinkPad OS flags, LEDs, and thermal fields             |
| [SSDT-RCSM.dsl](../ReYogaSMC/ACPIExamples/SSDT-RCSM.dsl)         | IdeaPad/Yoga lid-query switch (needs matching renamed queries) |
| [SSDT-WMIS.dsl](../ReYogaSMC/ACPIExamples/SSDT-WMIS.dsl)         | Return a missing WMI status in the shown namespace             |
| [SSDT-YVPC.dsl](../ReYogaSMC/ACPIExamples/SSDT-YVPC.dsl)         | Example VPC matching device under a reviewed EC path           |

Check paths, offsets, and existing methods against your DSDT before loading any sample. Do not remove required battery patches to fix a compile error.

## Boot arguments

Add only the arguments you need under `NVRAM -> Add -> 7C436110-AB2A-4BBB-A880-FE41995C9F82 -> boot-args`:

| Argument        | Scope             | Effect                                                                               |
| --------------- | ----------------- | ------------------------------------------------------------------------------------ |
| `-reysafe`      | All VPC drivers   | Skip ACPI/WMI hardware probes and block firmware writes                              |
| `-reynolap`     | ThinkPad DYTC     | Request clearing lap mode (CQL) on boot, wake, and polls                             |
| `-reynostp`     | ThinkPad DYTC     | Request clearing skin temperature protection (STP) on boot, wake, and polls          |
| `-reynobridge`  | IdeaVPC           | Disable native profile matching and `RYID` bridge discovery; keep generic ACPI       |
| `-reynowmi`     | IdeaVPC, DYVPC    | Disable vendor WMI probing                                                           |
| `-reycpupower`  | Legion Game Zone  | Allow supported CPU boost and sustained power-limit getters and writes               |
| `-reyfanstop`   | ThinkPad, IdeaVPC | Allow fan level 0 when the app's fan-stop option is also enabled                     |
| `-reynosmc`     | IdeaSMC           | Skip publishing IdeaPad/Legion fan and temperature keys to VirtualSMC                |
| `-reynosensors` | IdeaSMC           | Same as `-reynosmc`; disables IdeaSMC sensor key publication                         |
| `-ideabr`       | IdeaVPC           | Enable the IdeaPad/Legion brightness polling timer                                   |
| `-reytrace`     | IdeaVPC, WMI      | Log firmware call entry/exit (128 calls per WMI instance, initial IdeaVPC refreshes) |

Remove `-reytrace` after collecting logs. A user-space timeout cannot cancel an ACPI method stuck in firmware.
