# Compatibility

ReYogaSMC binds to specific firmware interfaces rather than promising uniform support across every laptop model. Open Diagnostics in the app to check the loaded driver, sensor sources, and the exact reason any control is unavailable.

> [!NOTE]
> A recognized model name, profile match, or readable sensor never authorizes firmware writes.

## ThinkPad

ThinkPad controls talk to HKEY and EC methods directly and do not require a JSON profile from `HardwareProfiles/`.

- Charge thresholds accept start 0-99% and stop 1-100% when supported by firmware. Dual-battery selection appears only when firmware exposes individual battery addressing.
- Power profiles require a DYTC revision 5 or newer MMC or PSC interface with readable state. Polling preserves lap mode (CQL), and wake restores the active profile. When CQL masks DYTC readback on PSC models with unreadable ACPI fields, the driver keeps the configured profile active rather than dropping controls. DYTC command diagnostics record `FirmwareStatus` and `FirmwareSuccess` (`1` / `DYTC_SUCCESS`) separately from transport errors.
- Speaker mute LED sync requires firmware `SSMS` (`MuteLEDSupport`) and CoreAudio output mute observation. Mic mute LED sync requires `MMTS` (`MicMuteLEDSupport`).
- Fan RPM reads use EC helpers or native fan methods; failed reads show unavailable, while a stopped fan reads 0 RPM.
- Manual and Full Speed fan modes need ThinkPad fan protocol v1, EC read/write helpers, root fan authorization, and confirmed mode readback. Level 0 requires both the app's fan-stop preference and `-reyfanstop`.
- Custom Curve also requires the driver watchdog (`ThinkFanCurveVersion = 1`) and fresh CPU temperature data while the app stays open. Stale readings, app exit, disconnect, or sleep stop the curve and request BIOS Auto, and the watchdog falls back to Auto if updates stop.

Enabling **Restore fan mode at startup** restores confirmed Auto, Manual, or Full Speed selections for the same firmware identity. Saved curve drafts are stored per firmware and fan; with startup restore enabled, a saved Custom Curve waits for fresh temperature data before resuming.

> [!TIP]
> Firmware skin temperature protection (STP) and lap mode (CQL) stay active by default. On desk setups affected by sticky 600 MHz (STP) or 14 W (CQL) throttling after boot or wake, add `-reynolap` or `-reynostp` to request clearing those states on supported firmware.

## IdeaPad, Yoga, Legion, and LOQ

Generic battery conservation, rapid charge, keyboard backlight (legacy `HALS`/`SALS` or 3-level `KBLC`), Fn Lock, Touchpad Lock (Game Zone WMI or `VPCR`/`VPCW` fallback), and Always-On USB controls (state 2 requires firmware `HA_AOUSBBAT_CAP`) use standard IdeaPad ACPI methods and work without Game Zone WMI. Conservation mode uses the firmware's charge target, which varies by model. DYTC revision 5 or newer models without Game Zone also support Quiet, Balanced, and Performance profiles.

Lenovo Super Hotkey WMI (`CE6C0974` / `8FC0DE0C`) enables speaker and microphone mute LED sync when firmware reports supported versions (`MuteLEDSupport` / `MicMuteLEDSupport`) and triggers thermal-state refreshes on Fn+Q events. Read-only Lenovo WMI Other Mode (`DC2A8805`) paired with `CapData00` (`362A3AFE`) provides Fan 1/2 RPM fallback (including fan attribute `0x04030004` when `0x04030002` is disabled) and CPU/GPU temperature fallback (`0x05040000` / `0x05050000`).

Native ACPI sensors use [HardwareProfiles](../HardwareProfiles/README.md). Matching requires a Lenovo DSDT, matching OEM table ID, and a unique machine type or PCI/ACPI `_SUB` subsystem ID. Reported BIOS families must agree, and conflicting identities disable model-specific access. Each sensor is checked independently, falling back to WMI where supported.

On Legion Game Zone WMI firmware:

- Full Speed requires firmware capability and confirmed readback; a zero transport return alone does not confirm activation.
- Power profiles, Display Overdrive, Touchpad Lock, Y-Logo lighting, and rear port lighting are exposed when firmware advertises capability and readable state.
- CPU power limits stay disabled by default, including getters. Add `-reycpupower` to allow sustained and boost wattage requests within firmware range, step, and readback checks. Saved limits stay bound to the edited power profile.
- Shared cooling loops, offline dGPUs, and EC policies vary by model and BIOS; an offline GPU sensor never changes thermal policy or unlocks writes.

> [!WARNING]
> IdeaVPC raw-MMIO custom fan writes have been removed. Fan controls require a firmware interface with capability discovery, validated parameters, readback and recovery. Machine identity, readable RPM, boot arguments and read-only ACPI bridges do not provide that interface. See [Legion fan control contracts](Legion-Custom-Fan-Curve-Research.md).

## HP WMI and Intel HID

HP WMI exports mapped numeric sensors and supported events across legacy and modern sensor packages, handling decimal modifiers, Celsius/Fahrenheit/Kelvin units, RPM, and length-prefixed UTF-16LE strings while rejecting malformed responses. Only mapped sensor names are exported, and the Elite x2 brightness interface is not implemented. Intel HID covers the events handled by `ReYogaHIDD`.

## Sensors and lighting

The app prefers valid AppleSMC temperatures and falls back to firmware readings. Battery, AppleSMC, NVMe SMART, and USB RGB sources remain active without a VPC driver.

Optional SMC sensor kexts: [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) for AMD Ryzen (detects both `SMCAMDProcessor` and `SMCProcessorAMD`), [SMCProcessor](https://github.com/acidanthera/VirtualSMC) for Intel, and [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors) for supported AMD GPUs. Integrated GPUs do not always publish a separate temperature key.

The app also discovers published AppleSMC `T*` temperature keys (up to 256 keys, refreshed every 5 seconds, including `TM0P`, `TM0D`, `TH0a`, `TH0b`, `TA0P`, and `TPCD`) and read-only NVMe SMART drive temperatures (up to 32 drives, refreshed every 30 seconds). No guessed EC addresses are probed and no SMART writes occur.

The ITE c968 USB RGB controller (`048d:c968`) requires the HID interfaces and 192-byte feature report in [ite-c968-gen6.json](../HardwareProfiles/ite-c968-gen6.json). Multiple matching controllers leave RGB unavailable. Sent reports confirm USB transport, not physical LED color. Breathing and Spectrum run while the app is open and stop before sleep.

Visible readings refresh every 500 ms and background firmware refreshes run every 2 seconds. Stale snapshots lock firmware controls while independent battery, SMC, and USB sources keep running.

## ACPI patch samples

Use **Diagnostics -> Generate ThinkPad SSDT...** on ThinkPads when possible. Files in `ReYogaSMC/ACPIExamples/` are review samples, not universal drop-in patches:

- [SSDT-ThinkPad.dsl](../ReYogaSMC/ACPIExamples/SSDT-ThinkPad.dsl) - ThinkPad EC read/write helpers and Darwin OS flags.
- [SSDT-ECRW.dsl](../ReYogaSMC/ACPIExamples/SSDT-ECRW.dsl) - Standalone Darwin-scoped EC byte read/write helpers.
- [SSDT-THINK.dsl](../ReYogaSMC/ACPIExamples/SSDT-THINK.dsl) - Legacy ThinkPad OS flags, LEDs, and thermal fields.
- [SSDT-RCSM.dsl](../ReYogaSMC/ACPIExamples/SSDT-RCSM.dsl) - IdeaPad/Yoga lid-query switch (requires matching renamed queries).
- [SSDT-WMIS.dsl](../ReYogaSMC/ACPIExamples/SSDT-WMIS.dsl) - Wrapper returning a missing WMI status in the shown namespace.
- [SSDT-YVPC.dsl](../ReYogaSMC/ACPIExamples/SSDT-YVPC.dsl) - Example VPC matching device under a reviewed EC path.

Check device paths, offsets, and existing methods against your DSDT before loading any sample, and never strip required battery patches to silence a compiler conflict.

## Boot arguments

Add only what your setup needs under `NVRAM -> Add -> 7C436110-AB2A-4BBB-A880-FE41995C9F82 -> boot-args`:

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
| `-ideabr`       | IdeaVPC           | Enable the IdeaPad/Legion display brightness polling timer                           |
| `-reytrace`     | IdeaVPC, WMI      | Log firmware call entry/exit (128 calls per WMI instance, initial IdeaVPC refreshes) |

Remove `-reytrace` after collecting logs. A user-space timeout cannot abort an ACPI method stuck inside firmware.
