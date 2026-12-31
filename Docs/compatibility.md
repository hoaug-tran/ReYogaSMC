# Compatibility

ReYogaSMC binds to specific firmware interfaces rather than promising uniform support across every laptop model. Open Diagnostics in the app to check the loaded driver, sensor sources, and the exact reason any control is unavailable.

> [!NOTE]
> A recognized model name, profile match, or readable sensor never authorizes firmware writes.

## ThinkPad

ThinkPad controls talk to HKEY and EC methods directly and do not require a JSON profile from `HardwareProfiles/`.

- Charge thresholds accept start 0-99% and stop 1-100% when supported by firmware. Dual-battery selection appears only when firmware exposes individual battery addressing. `InhibitCharge` (`BICG`/`BICS`) and `ForceDischarge` (`BDSG`/`BDSS`) appear only when advertised by firmware capability bits. Values match diagnostics from a ThinkPad T14 Gen 1 (`20S0`/`20S1`, Comet Lake `CML`, BIOS `N2XET44W` 1.34, `BICG=0x70`, `BDSG=0x700`, DYTC rev 6.0 `FCAP=0x7813`).
- Power profiles use dynamically discovered DYTC revision 4 or newer capabilities. See [DYTC power profiles](#dytc-power-profiles) for mode encodings, dependency handling and readback.
- Speaker mute LED sync requires firmware `SSMS` (`MuteLEDSupport`) and CoreAudio output mute observation. Mic mute LED sync requires `MMTS` (`MicMuteLEDSupport`) without the `HDMC` hardware-managed bit (`0x10000`) set in `MMTG`.
- PrivacyGuard status appears in Diagnostics only when `GSSS` reports bit 16, read the same way as Linux `thinkpad_acpi`. Bit 0 is published as `PrivacyGuardActive` and refreshed on the PrivacyGuard key (`0x130F`) and on wake. The panel is changed with its hardware key; ReYogaSMC does not call `SSSS`.
- Fan RPM reads use EC helpers or native fan methods; failed reads show unavailable, while a stopped fan reads 0 RPM.
- Manual and Full Speed fan modes need ThinkPad fan protocol v1, EC read/write helpers, root fan authorization, and confirmed mode readback. Level 0 requires both the app's fan-stop preference and `-reyfanstop`.
- Custom Curve also requires the driver watchdog (`ThinkFanCurveVersion = 1`) and fresh CPU temperature data while the app stays open. Stale readings, app exit, disconnect, or sleep stop the curve and request BIOS Auto, and the watchdog falls back to Auto if updates stop.

Enabling **Restore fan mode at startup** restores confirmed BIOS Auto, Manual or Minimum Speed, and Full Speed selections for the same firmware identity. Saved curve drafts are stored per firmware, fan and power profile (Quiet, Balanced, Performance and, where supported, Custom), and Tuning can edit another profile's curve without switching to it; with startup restore enabled, a saved Custom Curve waits for fresh temperature data before resuming. A curve stopped because fan status or CPU temperature became unavailable is not resumed at the next launch, and a power profile change restarts a curve only from fresh temperature data.

> [!TIP]
> Firmware skin temperature protection (STP) and lap mode (CQL) stay active by default. On desk setups affected by sticky 600 MHz (STP) or 14 W (CQL) throttling after boot or wake, add `-reynolap` or `-reynostp` to request clearing those states on supported firmware.

### DYTC power profiles

Firmware exposing `FCAP` supplies its function bitmap, also published in Release diagnostics. Revision 4 firmware without `FCAP` checks `\_SB.IETM.DPTE` and probes an `MMC` Balance command. If lap mode (CQL) prevents that initial probe, controls stay `temporarily_unavailable` until CQL clears and probing can resume.

App profile IDs and firmware mode codes are separate contracts:

| Profile     | App ID | MMC mode                                 | PSC mode, revision <9 | PSC mode, revision 9+ |
| ----------- | ------ | ---------------------------------------- | --------------------- | --------------------- |
| Quiet       | `1`    | `0x03`; legacy revision 4 may use `0x01` | `3`                   | `1`                   |
| Balanced    | `2`    | `0x0f` with enable clear                 | `5`                   | `3`                   |
| Performance | `3`    | `0x02`                                   | `7`                   | `4`                   |

On revision 4, an explicit `MODE_INVALID` (`0x0a`) rejection of MMC Quiet `0x03` permits one retry using `0x01`. Accepted legacy mode is cached for subsequent selections and readback. The ThinkPad T480 BIOS 1.51 DSDT uses this encoding.

An explicit `DPTF_UNAVAILABLE` (`0x06`) response blocks profile controls even if `FCAP` advertises the function. For example, ThinkPad X1 Tablet Gen 3 BIOS 1.51 reports revision 4.2 and `FCAP = 0x3c15`, and its DSDT gates dependent profile commands on `DPTE`. ReYogaSMC never sets `DPTE`. After rejection on an FCAP interface, recovery requires both a successful status read and the firmware-owned dependency ready bit. Missing or clear dependency status keeps controls blocked; polling does not issue profile SET commands to test recovery.

Polling preserves CQL, and wake attempts to restore the active profile when eligible. If CQL masks PSC readback and the named ACPI field is unreadable, the driver retains the configured profile. STP and CQL remain separate from the selected power profile.

DYTC diagnostics distinguish transport status from firmware status: `FirmwareStatus = 1` (`DYTC_SUCCESS`) means success, paired with `FirmwareSuccess = true`.

## IdeaPad, Yoga, Legion, and LOQ

Generic battery conservation, rapid charge, keyboard backlight (legacy `HALS`/`SALS` or 3-level `KBLC`), Fn Lock, Touchpad Lock (Game Zone WMI or `VPCR`/`VPCW` fallback), read-only camera shutter status, and Always-On USB controls (state 2 requires firmware `HA_AOUSBBAT_CAP`) use standard IdeaPad ACPI methods and work without Game Zone WMI. Conservation mode uses the firmware's charge target, which varies by model. DYTC revision 4 and newer models without Game Zone also support Quiet, Balanced, and Performance profiles when firmware accepts `MMC` or `PSC` commands. Standalone `VPC0000` devices probe Lenovo WMI providers but currently expose only their implemented DYTC and backlight controls without requiring `VPC2004`; discovery alone does not enable the IdeaVPC WMI controls.

Lenovo Super Hotkey WMI (`CE6C0974` / `8FC0DE0C`) enables speaker and microphone mute LED sync when firmware reports supported versions (`MuteLEDSupport` / `MicMuteLEDSupport`), tracks camera shutter hotkey notifications (`0x0c`/`0x0d`), and triggers thermal-state refreshes on Fn+Q events. Lenovo WMI Other Mode (`DC2A8805`) paired with `CapData00` (`362A3AFE`) provides Fan 1/2 RPM fallback across attribute IDs `0x04030001` through `0x04030004`, CPU/GPU temperature fallback (`0x05040000` / `0x05050000`), `FanFullSpeed` (`0x04020000`) fallback when firmware advertises `VALID|GET|SET`, and native manual fan target RPM (`0x0403000x`) when both `CapData00` `VALID|GET|SET` and `FanTestData` (`B642801B`) RPM bounds are present. Manual WMI fan targets require multiples of 100 RPM within firmware min/max bounds (or `0` for BIOS Auto) and automatically reset to BIOS Auto on sleep, exit, or driver unload.

Native `CapData01` (`7A8F5407`) paired with `OtherMode` discovers CPU boost (`SPPT` / `0x0101`) and sustained (`SPL` / `0x0102`) power-limit ranges and writability directly from firmware capability flags. Controls stay writable only when firmware advertises `VALID|GET|SET` and the active thermal mode permits edits (for example, Custom `0xFF` mode when required). Game Zone `WMAA` queries `0x2D` before falling back to `0x37`, exposes Custom (`0xFF`) selection on Smart Fan version 4 or newer, and displays Extreme (`0xE0`) as read-only readback when reported. Without `CapData01`, the legacy `LENOVO_CPU_METHOD` (`14AFD777`) provides the same controls: its replies must report a nonzero step, a minimum below the maximum and a current value inside the range, and every write is read back.

Native ACPI sensors use [HardwareProfiles](../HardwareProfiles/README.md). Matching requires a Lenovo DSDT, matching OEM table ID, and a unique machine type or PCI/ACPI `_SUB` subsystem ID. Reported BIOS families must agree, and conflicting identities disable model-specific access. Each sensor is checked independently, falling back to WMI where supported.

On Legion Game Zone WMI firmware:

- Full Speed requires firmware capability and confirmed readback; a zero transport return alone does not confirm activation. A hardware profile can list the power profiles in which firmware runs it (`fan_full_speed`); in the others the switch is unavailable.
- Power profiles, Display Overdrive, Touchpad Lock, Y-Logo lighting, and rear port lighting are exposed when firmware advertises capability and readable state.
- Adapter power comes from `IsACFitForOC` (`0x3E`) and `GetPowerChargeMode` (`0x2F`); both report 1 only on a full-power adapter, as Lenovo Legion Toolkit reads them (`ACAdapterFullPower`). Without one, GKCN `SetSmartFanMode` runs Performance and Custom as Balanced while `GetSmartFanMode` still reports the requested mode, so on battery the app locks both and says why. Firmware without these queries keeps every profile.
- The app can select a saved profile when the adapter is connected or removed. It acts only on the change, so a profile picked by hand holds until the next one, and the setting is saved per device.
- The AI Engine switch appears when `GetLearningProfileCount` (`0x3D`) reports at least two sub-modes. It writes `SetIntelligentSubMode` (`0x39`) as 1 (on) or 0 (off) only in Balanced, reads `GetIntelligentSubMode` (`0x3A`) back, and reports a value firmware did not keep as a failure. On the Legion 7 16ACHg6 the on sub-mode makes the EC and AMD ALIB use the firmware's higher power table in Balanced, including the Performance fan table, and the EC clears it on any thermal mode change. The app saves the switch and turns AI Engine back on each time Balanced runs, also after a change made by the adapter setting; turning it off in Balanced keeps it off. Lenovo's Windows software also picks workload tiers (sub-modes 2 and above); ReYogaSMC does not. `0x39` returns no value on `GKCN`, so only the transport status and the readback are checked. The on sub-mode also notifies the NVIDIA platform controller (`NPCF`, `0xC0`) for Dynamic Boost, which no macOS driver handles; see [shutdowns during testing](legion-fan-control.md#hardware-results).
- CPU power limits come from native `CapData01` + `OtherMode` when present, otherwise from the legacy `LENOVO_CPU_METHOD` (`14AFD777`). Some legacy firmware initializes its cached limits inside the getters, as it does under Windows. Writes stay within the reported range and step and are read back. Saved limits stay bound to the edited power profile. The extended limits, `CPUPeakPower`, `CPUTempLimit`, `CPUCrossLoadPower` and `APUsPPTPower`, work on every model whose firmware reports a value, step and range for them. The driver asks `LENOVO_CPU_METHOD` first (getters `8`, `10`, `16` and `12`), then `CapData01` features `0x03`, `0x04`, `0x06` and `0x05`, which must advertise `VALID|GET|SET`. A limit stays on the interface that first reported it. These limits are writable only in Custom (`0xFF`) and share the same restore journal; in other profiles Tuning shows them locked.
- Changing the profile in the app, sleep, quitting the app, shutdown and **Reset changes** put every edited CPU limit back to the value from before the edit. A switch with Fn+Q cannot be caught in time: the edits stay pending, and firmware must return to their profile before they can be reset or the app can select another one.
- **Keep limits** is off by default and saved per device. While it is on, the app applies the confirmed limits of each power profile again two seconds after that profile starts, after wake and when the app opens, and skips values firmware no longer accepts. If a kept limit is missing, the app waits up to 30 seconds for it before it applies the others. On firmware that runs Performance and Custom as Balanced on battery, it waits for the adapter.
- A limit that makes the laptop power off must not come back at every boot. Before a kept limit is written, the app flushes a marker with the current boot session (`kern.bootsessionuuid`) to `~/Library/Application Support/ReYogaSMC/ActiveCPULimits`, and it applies nothing if that fails. The marker is removed once the driver reports its own limits are back, on **Reset changes** and on a normal quit. A marker from an earlier boot turns **Keep limits** off, and Tuning says why. A kernel panic, a forced power-off or a battery that runs empty during sleep looks the same and also turns it off.
- Shared cooling loops, offline dGPUs, and EC policies vary by model and BIOS; an offline GPU sensor never changes thermal policy or unlocks writes.

Manual fan levels and Custom Curve use WMI Other Mode fan targets, the WMI fan table (`Fan_Set_Table`) or, on Legion Gen 6, the EC fan table, in that order. On the two tables, levels only raise what the firmware already has, and every write is read back. RPM targets have no readback; the driver reports that firmware accepted them and shows the measured RPM. Firmware control returns when the app stops renewing the curve, on sleep, on quit and on unload.

> [!WARNING]
> The Legion Gen 6 EC fan table is verified only on the Legion 7 16ACHg6 (`GKCN`); other Gen 6 models need `-reyecfan`. It also requires the profile's `ERAX` region in the DSDT and an unlocked, plausible firmware table. See [Legion fan control contracts](legion-fan-control.md).

## HP WMI and Intel HID

HP WMI exports mapped numeric sensors across legacy and modern sensor packages, handling decimal modifiers, Celsius/Fahrenheit/Kelvin units, RPM, and length-prefixed UTF-16LE strings while rejecting malformed responses. Only mapped sensor names are exported, and the Elite x2 brightness interface is not implemented. HP hotkey events are decoded for the debug log only; they trigger no action. `ThinkVPC` matches `LEN0268`, `LEN0068`, and legacy `IBM0068`. Intel HID (`ReYogaHIDD`) matches `INT33D5`, `INTC1051`, `INTC1054`, `INTC1070`, `INTC1076`, `INTC1077`, `INTC1078`, `INTC107B`, `INTC10CB`, `INTC10CC`, `INTC10F1`, and `INTC10F2`.

## Sensors and lighting

The app prefers valid AppleSMC temperatures and falls back to firmware readings. Battery, AppleSMC, NVMe SMART, and USB RGB sources remain active without a VPC driver.

Optional SMC sensor kexts: [SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor) for AMD Ryzen (detects both `SMCAMDProcessor` and `SMCProcessorAMD`), [SMCProcessor](https://github.com/acidanthera/VirtualSMC) for Intel, and [SMCRadeonSensors](https://github.com/ChefKissInc/SMCRadeonSensors) for supported AMD GPUs. Integrated GPUs do not always publish a separate temperature key.

The app also discovers published AppleSMC `T*` temperature keys (up to 256 keys, refreshed every 5 seconds, including `TM0P`, `TM0D`, `TH0a`, `TH0b`, `TA0P`, and `TPCD`) and read-only NVMe SMART drive temperatures (up to 32 drives, refreshed every 30 seconds). No guessed EC addresses are probed and no SMART writes occur.

The ITE c968 USB RGB controller (`048d:c968`) requires the HID interfaces and 192-byte feature report in [ite-c968-gen6.json](../HardwareProfiles/ite-c968-gen6.json). Multiple matching controllers leave RGB unavailable. Sent reports confirm USB transport, not physical LED color. Breathing and Spectrum run while the app is open and stop before sleep.

Visible readings refresh every 500 ms and background firmware refreshes run every 2 seconds. Stale snapshots lock firmware controls while independent battery, SMC, and USB sources keep running.

## ACPI patch samples

Use **Diagnostics > Generate ThinkPad SSDT...** on ThinkPads when possible. Files in `ReYogaSMC/ACPIExamples/` are review samples, not universal drop-in patches:

- [SSDT-ThinkPad.dsl](../ReYogaSMC/ACPIExamples/SSDT-ThinkPad.dsl) - ThinkPad EC read/write helpers and Darwin OS flags.
- [SSDT-ECRW.dsl](../ReYogaSMC/ACPIExamples/SSDT-ECRW.dsl) - Standalone Darwin-scoped EC byte read/write helpers.
- [SSDT-THINK.dsl](../ReYogaSMC/ACPIExamples/SSDT-THINK.dsl) - Legacy ThinkPad OS flags, LEDs, and thermal fields.
- [SSDT-RCSM.dsl](../ReYogaSMC/ACPIExamples/SSDT-RCSM.dsl) - IdeaPad/Yoga lid-query switch (requires matching renamed queries).
- [SSDT-WMIS.dsl](../ReYogaSMC/ACPIExamples/SSDT-WMIS.dsl) - Wrapper returning a missing WMI status in the shown namespace.
- [SSDT-YVPC.dsl](../ReYogaSMC/ACPIExamples/SSDT-YVPC.dsl) - Example VPC matching device under a reviewed EC path.

Check device paths, offsets, and existing methods against your DSDT before loading any sample, and never strip required battery patches to silence a compiler conflict.

## Boot arguments

Add only what your setup needs under `NVRAM > Add > 7C436110-AB2A-4BBB-A880-FE41995C9F82 > boot-args`:

| Argument       | Applies to            | Effect                                                                                    |
| -------------- | --------------------- | ----------------------------------------------------------------------------------------- |
| `-reyoff`      | Whole kext            | Load nothing for this boot, without editing `config.plist` (`-liluoff` also works)        |
| `-reybeta`     | Whole kext            | Run on a macOS release newer than macOS 26 (`-lilubetaall` also works)                    |
| `-reysafe`     | Every VPC driver, WMI | Skip ACPI and WMI hardware probes and block every firmware write                          |
| `-reynowmi`    | Every VPC driver, WMI | Skip vendor WMI; ACPI controls keep working                                               |
| `-reynobridge` | IdeaVPC               | Skip hardware profile matching and the `RYID` bridge; generic IdeaPad ACPI stays          |
| `-reynosmc`    | IdeaSMC               | Publish no IdeaPad or Legion fan and temperature SMC keys; generic EC keys stay           |
| `-reynolap`    | ThinkPad DYTC         | Ask firmware to clear lap mode (CQL) at boot, on wake and on each poll                    |
| `-reynostp`    | ThinkPad DYTC         | Ask firmware to clear skin temperature protection (STP) at boot, on wake and on each poll |
| `-reyfanstop`  | ThinkPad              | Allow fan level 0 when the app's fan-stop option is also on                               |
| `-reyecfan`    | IdeaVPC               | Allow the Legion Gen 6 EC fan table on models not yet verified                            |
| `-reyideabr`   | IdeaVPC               | Poll the EC every 2 s for brightness key changes on IdeaPads whose keys send no event     |
| `-reytrace`    | IdeaVPC, WMI          | Log firmware call entry and exit (128 calls per WMI instance, early IdeaVPC refreshes)    |

Remove `-reytrace` after collecting logs. A user-space timeout cannot abort an ACPI method stuck inside firmware.

WMI manual fan target responses confirm command acceptance, not the physical fan speed. The firmware interface does not expose target readback; the driver reports measured RPM separately. A failed response can follow an applied command, so pending Auto recovery stays bound to the original provider until the Auto command succeeds. CPU power-limit restoration tracks only modified attributes, retries failed restorations, and never moves a saved limit to another provider.

## Hardware results

### Legion 5 15ARH7H (`82RD`, BIOS `JUCN68WW`)

Diagnostic exports (tracked in issue #29) report the following `LENOVO_CPU_METHOD` (`WMB3`) ranges in both Balanced (`2`) and Custom (`0xFF`):

| Property            | Get/Set ID  | Current | Default | Min  | Max   | Step | Notes                                      |
| ------------------- | ----------- | ------- | ------- | ---- | ----- | ---- | ------------------------------------------ |
| `CPUPeakPower`      | `8` / `9`   | `90` W  | `65` W  | `35` | `95`  | `1`  | 20-byte `GCC3` buffer                      |
| `CPUTempLimit`      | `10` / `11` | `90` °C | `90` °C | `85` | `100` | `1`  | 5-byte `CGTB` buffer                       |
| `CPUCrossLoadPower` | `16` / `17` | `55` W  | `45` W  | `15` | `55`  | `1`  | 20-byte `CGBB` buffer                      |
| `APUsPPTPower`      | `12` / `13` | none    | none    | none | none  | none | `unsupported` (also absent in Windows LLT) |

DSDT details stay in issue #29. The `CapData01` path and `APUsPPTPower` follow Linux `lenovo-wmi-other` and LenovoLegionLinux and have no hardware result yet.

Write tests on `82RD` (`JUCN68WW`), all passed:

- Min, max, step, and out-of-range values work for `CPUPeakPower`, `CPUTempLimit`, and `CPUCrossLoadPower`; `APUsPPTPower` is not reported by this firmware.
- Changing one limit enables reset and restores the previous value.
- Switching out of Custom from the app restores modified limits; switching with `Fn+Q` restores them after returning to Custom.
- Unplugging AC switches to Quiet and restores modified limits; Custom writes also work and restore on battery.
- Sleep/wake and shutdown restore modified limits to their previous values.
