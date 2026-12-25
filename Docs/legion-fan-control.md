# Legion fan control

> [!NOTE]
> On IdeaPad, Legion and LOQ (`IdeaVPC`), Custom Curve runs on the first interface the firmware provides: WMI Other Mode fan targets, the WMI fan table, or the Legion Gen 6 EC fan table. The EC table stays off unless the generated profile marks it verified or `-reyecfan` is set. Recognizing a machine, matching a profile or reading fan RPM never enables a write by itself.

## Cooling and telemetry paths on `IdeaVPC`

- Read-only fan and thermal telemetry: named ACPI EC fields (`FANS`, `FA2S`, `CPUT`, `GPUT`) scaled by the reviewed `rpm_scale`, the read-only named-field ACPI bridge v1 (`SSDT-ReYoga-readonly.template.dsl`, `0x52590101`), Game Zone WMI getters, or WMI Other Mode (`0x04030001` to `0x04030004`, `0x05040000`, `0x05050000`).
- Firmware controls: Game Zone thermal profiles (`SmartFanMode`, including Custom `0xFF` and Extreme `0xE0` readback), Full Speed (`FanFullSpeed`, with the Other Mode `0x04020000` fallback), Other Mode manual fan target RPM, CPU power limits from `CapData01` or the legacy CPU method (`14AFD777`), and WMI lighting.
- Custom Curve: the app sends levels 1 to 7 or Full Speed through the same watchdog protocol as ThinkPad. The driver turns each level into a minimum fan speed on one of the backends below.

ThinkPad (`ThinkVPC`) fan control keeps its own HKEY/EC protocol.

## Custom Curve backends

The driver picks the first backend that passes its checks and reports it in Diagnostics under `CustomFanCurve`.

### WMI Other Mode

- Requires `CapData00` with `VALID`, `GET` and `SET`, and `FanTestData` bounds for the fan.
- Level 1 is the firmware minimum; level 7 and Full Speed are the maximum, in 100 RPM steps.
- Each fan with a writable target has its own level.

### WMI fan table

- Requires `Fan_Get_Table` (fan method `92549549`, method 5) to return ten levels from 1 to 10.
- Each table entry is raised to at least `ceil(level * 10 / 7)`.
- Both fans share one table.

### EC fan table

- Requires a generated profile with `ec_fan_curve`, `ERAX` declared in the DSDT at the profile's base, and an unlocked, plausible firmware table.
- Level 1 is the fan's lowest running speed in the table; level 7 and Full Speed are its top speed. Levels between are spread evenly, then rounded up to a speed the table already uses for that fan.
- The EC table has one temperature index for both fans, so one level drives both.

### Rules shared by every backend

- A level only raises the table the firmware loaded. It never lowers a speed below the firmware curve.
- The firmware table is captured before the first write. A table that changes behind the driver, for example after a thermal mode change, becomes the new base. The EC backend also records the EC power mode (`SPMO`) with the table and never writes speeds derived from one mode into another mode's table.
- Every table write is read back. A failed write restores the captured table. If that also fails, only restoration is accepted until it succeeds.
- The app renews the curve every few seconds. Without renewal the watchdog restores firmware control after 6 seconds. Sleep, closing the app and driver unload restore it too.
- Manual fan target RPM and the curve cannot run at the same time.
- Every rejected table, failed write and failed restore is logged with its cause, for example a locked fan controller, a table that changed while it was read, or a readback that differs from the write.

## Full Speed

A table backend tops out at the table's highest speed, which is the firmware curve's ceiling, not the fan's. On the Legion 7 16ACHg6 the Performance table tops out at 4500 RPM, while firmware full speed runs both fans at 5900 to 6000 RPM.

- The Full Speed switch and the curve's Full Speed level use the fan method (`92549549`, `WMB2` method 2, EC `NCMD 0x59 0x70` on and `0x76` off) and confirm it with method 1 (`FCST` bit 0). Firmware that reports Game Zone `IsSupportFanCooling` 0 still uses the fan method; only Game Zone `SetFanCooling` is skipped.
- Firmware can accept the command and ignore it. A request that reads back off is turned off again and reported, and the curve does not send it again in that thermal mode.
- When the EC drops full speed, for example after leaving the thermal mode that allowed it, the curve sees it by readback on the next update.
- The curve turns full speed off when it lowers the level, returns to Auto, sleeps or stops. A failed turn-off is retried on every later update. Full speed the user turned on with the switch is left alone.
- A profile can list the thermal modes in which its firmware runs Full Speed (`fan_full_speed` in [hardware profiles](../HardwareProfiles/README.md)). In other modes the switch is unavailable with that reason and the curve stays at the table top. Profiles without the list try every mode and rely on readback.

## Curves per power profile

The curve itself runs in the app: it reads the CPU temperature, picks a level and sends it to the driver. The app keeps one curve per power profile: Quiet, Balanced, Performance and, where firmware supports it, Custom. When the power profile changes while Custom Curve is on, the app switches to that profile's curve. Cooling can edit the curve of any of these profiles without changing the active profile; an edited curve for another profile is saved and runs once that profile is active.

This is independent of the firmware's own per-mode tables. Legion Gen 6 firmware loads a different EC fan table for each power mode, which is why tools such as Legion Fan Control on Windows edit one table per mode. ReYogaSMC does not rewrite those tables with a curve of its own: the levels only raise the table the firmware loaded for the current mode. ThinkPad firmware has a single fan level register and no per-mode table, so its curves per profile are app-side only.

## WMI fan table methods

Lenovo firmware declares `Fan_Get_Table` and `Fan_Set_Table` in the fan method's MOF. The `Fan_Set_Table` input is the 64-byte `FanTable` structure used by [Lenovo Legion Toolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit/blob/0bb045be29c4fd772ba9887a3507b6a9b0b56d58/LenovoLegionToolkit.Lib/Structs.cs): `FSTM = 1`, `FSID = 0`, `FSTL = 10` and ten 16-bit level indices, zero padded. Some firmware declares the methods without implementing them. On the Legion 7 16ACHg6 (BIOS `GKCN`), `WMB2` ignores methods 3 to 6, so `Fan_Get_Table` returns no table and the backend stays unavailable.

## Legion Gen 6 EC fan table layout

Legion Gen 6 firmware (BIOS `GKCN` and `HHCN`) keeps its fan curve in EC RAM. The `legion-gen6` layout follows [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c) `model_v0`, relative to the `ERAX` `SystemMemory` region at `0xFE00D400` (EC address `0xC400`):

| Offset | Field |
| --- | --- |
| `0x0AB` | Fan controller lock; the driver writes nothing while it is set |
| `0x135` | Number of active points (1 to 10) |
| `0x140` | Fan 1 speeds, 100 RPM units |
| `0x150` | Fan 2 speeds, 100 RPM units |
| `0x180`, `0x190` | CPU upper and lower temperature thresholds |

The driver also reads `SPMO` (`0x020`, low nibble), the EC power mode whose table is loaded. `ERAX` declares only `0xFF` bytes, so the table lies past the region's end, but in the same EC RAM page: the DSDT's own `CPUP` region sits at `0xFE00D6B0` (EC address `0xC6B0`). The driver maps `0x19A` bytes, up to the last CPU lower threshold, uncached.

The driver writes only the fan speed bytes of active points. It never writes the point count, thresholds, the lock, the mini-curve switch, the current point or the EC's internal level bytes.

- Raises go from the last point down and decreases from the first point up, so the table stays non-decreasing after each byte.
- The table is read twice and accepted only when both reads match and it is plausible: at most 6000 RPM, non-decreasing speeds and thresholds, and a nonzero top speed.
- Before every write the table is read again, and nothing is written if the power mode or point count changed.
- Each speed written is one the firmware table already uses for that fan, so the EC never runs a fan outside its own range.

The captured table is published as `FanCurveFirmwareTable` and included in diagnostic exports, for example `mode=0 points=9 fan1=0,17,19,22,23,26,29,35,38 ...`. That is the table LenovoLegionLinux read from a Legion 5 15ACH6H on `GKCN65WW` ([issue #386](https://github.com/johnfanv2/LenovoLegionLinux/issues/386)), which the driver tests use.

LenovoLegionLinux resets the current point and the EC's internal level bytes after rewriting a table. ReYogaSMC does not, because it only raises speeds and leaves the EC's state machine alone.

Profiles that declare the layout:

| Profile | Machine types | BIOS | `verified_writes` |
| --- | --- | --- | --- |
| `legion7-16achg6` | 82N6 | GKCN | true |
| `legion5-gen6-ach` | 82JW, 82JU, 82NW | GKCN, HHCN | false |
| `legion5pro-gen6-ach` | 82JQ, 82JS | GKCN | false |

While `verified_writes` is false, the backend needs `-reyecfan`. Test it on AC and battery power, in every power mode and while switching modes, across sleep and wake, after a cold boot and a restart, and under sustained load. Check that a raised level changes the fan RPM and that Auto returns the fans to the firmware curve, then report the result in an issue with a diagnostic export. Remove `-reyecfan` if anything misbehaves; Diagnostics shows the backend, the captured table and the last fan status.

## Hardware results

Legion 7 16ACHg6 (82N6, BIOS `GKCN65WW`), macOS 26, December 2026, several sessions on AC power:

- Levels 1 to 7 raised both fans along the table, 2600 to 4500 RPM in Performance, in Quiet, Balanced, Performance and Custom.
- Auto restored the factory table, power mode changes recaptured the reloaded table, and the curve ran under sustained load.
- Firmware full speed ran both fans at 5900 to 6000 RPM only in Custom (`0xFF`). In Quiet, Balanced and Performance the EC ignored it and `WMB2` method 1 read back off, under Windows and macOS alike. The profile lists Custom in `fan_full_speed`.

`verified_writes` is true for this profile only; the other Gen 6 profiles still need `-reyecfan`.

During the same tests the laptop powered off twice on AC power, with no kernel panic and no clean shutdown recorded:

- once while CPU boost (`WMB3`, `ALIB 0x0C`) was lowered from 88 W to 80 W in Performance;
- once about four minutes after AI Engine was turned on in Balanced.

CPU temperature was 65 to 80 °C and both fans were running. The NullMoth NVIDIA driver was loaded (`nvfb=1 nvaccel=1`); its documentation lists no Dynamic Boost, NVIDIA platform controller (`NPCF`) or GPU power limit handling. AI Engine notifies `NPCF` with `0xC0`, which no macOS driver handles. The cause is not confirmed; a firmware or hardware power limit tripped by combined CPU and GPU power is the leading explanation.

## References

- [HardwareProfiles/README.md](../HardwareProfiles/README.md)
- [LegionFanCurve.hpp](../ReYogaSMC/Platform/LegionFanCurve.hpp)
- [IdeaVPCFan.cpp](../ReYogaSMC/Platform/IdeaVPCFan.cpp)
- [IdeaVPCIdentity.cpp](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp)
- [IdeaVPCTelemetry.cpp](../ReYogaSMC/Platform/IdeaVPCTelemetry.cpp)
