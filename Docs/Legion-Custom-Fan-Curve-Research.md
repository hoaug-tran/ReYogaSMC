# Legion fan control contracts

> [!NOTE]
> On IdeaPad, Legion and LOQ (`IdeaVPC`), Custom Curve runs on the first interface the firmware provides: WMI Other Mode fan targets, the WMI fan table, or the Legion Gen 6 EC fan table. The EC table stays off unless the generated profile marks it verified or `-reyecfan` is set. Recognizing a machine, matching a profile or reading fan RPM never enables a write by itself.

## Cooling and telemetry paths on `IdeaVPC`

- Read-only fan and thermal telemetry: named ACPI EC fields (`FANS`, `FA2S`, `CPUT`, `GPUT`) scaled by the reviewed `rpm_scale`, the read-only named-field ACPI bridge v1 (`SSDT-ReYoga-readonly.template.dsl`, `0x52590101`), Game Zone WMI getters, or WMI Other Mode (`0x04030001`-`0x04030004`, `0x05040000`, `0x05050000`).
- Firmware controls: Game Zone thermal profiles (`SmartFanMode`, including Custom `0xFF` and Extreme `0xE0` readback), Full Speed (`FanFullSpeed`, with the Other Mode `0x04020000` fallback), Other Mode manual fan target RPM, CPU power limits from `CapData01` or the legacy CPU method (`14AFD777`), and WMI lighting.
- Custom Curve: the app sends levels 1 to 7 or Full Speed through the same watchdog protocol as ThinkPad. The driver turns each level into a minimum fan speed on one of the backends below.

ThinkPad (`ThinkVPC`) fan control keeps its own HKEY/EC protocol.

## Custom Curve backends

The driver picks the first backend that passes its checks and reports it in Diagnostics under `CustomFanCurve`.

| Backend | Requirement | Level mapping | Fans |
| --- | --- | --- | --- |
| WMI Other Mode | `CapData00` `VALID\|GET\|SET` and `FanTestData` bounds for the fan | Level 1 is the firmware minimum, level 7 and Full Speed the maximum, in 100 RPM steps | Each fan with a writable target |
| WMI Fan Table | `Fan_Get_Table` (fan method `92549549`, method 5) returns ten levels from 1 to 10 | Each table entry is raised to at least `ceil(level * 10 / 7)` | One shared table |
| EC Fan Table | Generated profile with `ec_fan_curve`, `ERAX` declared in the DSDT at the profile's base, an unlocked and plausible firmware table | Level 1 is the fan's lowest running speed in the table, level 7 and Full Speed its top speed. Levels between are spread evenly, then rounded up to a speed the table already uses for that fan | Both fans |

All backends follow the same rules:

- A level only raises the table the firmware loaded. It never lowers a speed below the firmware curve.
- The firmware table is captured before the first write. A table that changes behind the driver, for example after a thermal mode change, becomes the new base. The EC backend also records the EC power mode (`SPMO`) with the table and never writes speeds derived from one mode into another mode's table.
- Every table write is read back. A failed write restores the captured table. If that also fails, only restoration is accepted until it succeeds.
- The app renews the curve every few seconds. Without renewal the watchdog restores firmware control after 6 seconds. Sleep, closing the app and driver unload restore it too.
- Manual fan target RPM and the curve cannot run at the same time.
- Every rejected table, failed write and failed restore is logged with its cause, for example a locked fan controller, a table that changed while it was read, or a readback that differs from the write.

## Curves per power profile

The curve itself runs in the app: it reads the CPU temperature, picks a level and sends it to the driver. The app keeps one curve per standard power profile (Quiet, Balanced, Performance). When the power profile changes while Custom Curve is on, the app switches to that profile's curve. Cooling can edit the curve of any of the three profiles without changing the active profile; an edited curve for another profile is saved and runs once that profile is active.

This is independent of the firmware's own per-mode tables. Legion Gen 6 firmware loads a different EC fan table for each power mode, which is why tools such as Legion Fan Control on Windows edit one table per mode. ReYogaSMC does not rewrite those tables with a curve of its own: the levels only raise the table the firmware loaded for the current mode. ThinkPad firmware has a single fan level register and no per-mode table, so its curves per profile are app-side only.

## WMI fan table

Lenovo firmware declares `Fan_Get_Table` and `Fan_Set_Table` in the fan method's MOF. The `Fan_Set_Table` input is the 64-byte `FanTable` structure used by [Lenovo Legion Toolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit/blob/0bb045be29c4fd772ba9887a3507b6a9b0b56d58/LenovoLegionToolkit.Lib/Structs.cs): `FSTM = 1`, `FSID = 0`, `FSTL = 10` and ten 16-bit level indices, zero padded. Some firmware declares the methods without implementing them. On the Legion 7 16ACHg6 (BIOS `GKCN`), `WMB2` ignores methods 3 to 6, so `Fan_Get_Table` returns no table and the backend stays unavailable.

## Legion Gen 6 EC fan table

Legion Gen 6 firmware (BIOS `GKCN` and `HHCN`) keeps its fan curve in EC RAM. The `legion-gen6` layout follows [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c) `model_v0`, relative to the `ERAX` `SystemMemory` region at `0xFE00D400` (EC address `0xC400`):

| Offset | Field |
| --- | --- |
| `0x0AB` | Fan controller lock; the driver writes nothing while it is set |
| `0x135` | Number of active points (1 to 10) |
| `0x140` | Fan 1 speeds, 100 RPM units |
| `0x150` | Fan 2 speeds, 100 RPM units |
| `0x180`, `0x190` | CPU upper and lower temperature thresholds |

The driver also reads `SPMO` (`0x020`, low nibble), the EC power mode whose table is loaded. `ERAX` declares only `0xFF` bytes, so the table lies past the region's end, but in the same EC RAM page: the DSDT's own `CPUP` region sits at `0xFE00D6B0` (EC address `0xC6B0`). The driver maps `0x19A` bytes, up to the last CPU lower threshold, uncached.

The driver writes only the fan speed bytes of active points. It never writes the point count, thresholds, the lock, the mini-curve switch, the current point or the EC's internal level bytes. Earlier releases also wrote the mini-curve switch; this one does not. Raises go from the last point down and decreases from the first point up, so the table stays non-decreasing after each byte. The driver reads the table twice and accepts only a stable, plausible table: at most 6000 RPM, non-decreasing speeds and thresholds, and a nonzero top speed. Before every write it reads the table again and writes nothing if the power mode or point count changed. Each fan speed the driver writes is one the firmware table already uses for that fan, so the EC never runs a fan outside its own range.

The captured table is published as `FanCurveFirmwareTable` and included in diagnostic exports, for example `mode=0 points=9 fan1=0,17,19,22,23,26,29,35,38 ...`. That is the table LenovoLegionLinux read from a Legion 5 15ACH6H on `GKCN65WW` ([issue #386](https://github.com/johnfanv2/LenovoLegionLinux/issues/386)), which the driver tests use.

LenovoLegionLinux resets the current point and the EC's internal level bytes after rewriting a table. ReYogaSMC does not, because it only raises speeds and leaves the EC's state machine alone. Whether the EC applies a raised speed at once or at its next point change is not documented and is one of the things hardware tests have to confirm.

Profiles that declare the layout:

| Profile | Machine types | BIOS | `verified_writes` |
| --- | --- | --- | --- |
| `legion7-16achg6` | 82N6 | GKCN | false |
| `legion5-gen6-ach` | 82JW, 82JU, 82NW | GKCN, HHCN | false |
| `legion5pro-gen6-ach` | 82JQ, 82JS | GKCN | false |

While `verified_writes` is false, the backend needs `-reyecfan`. Test it on AC and battery power, in every power mode and while switching modes, across sleep and wake, after a cold boot and a restart, and under sustained load. Check that a raised level changes the fan RPM and that Auto returns the fans to the firmware curve, then report the result in an issue with a diagnostic export. Remove `-reyecfan` if anything misbehaves; Diagnostics shows the backend, the captured table and the last fan status.

## References

- [HardwareProfiles/README.md](../HardwareProfiles/README.md)
- [LegionFanCurve.hpp](../ReYogaSMC/Platform/LegionFanCurve.hpp)
- [IdeaVPCFan.cpp](../ReYogaSMC/Platform/IdeaVPCFan.cpp)
- [IdeaVPCIdentity.cpp](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp)
- [IdeaVPCTelemetry.cpp](../ReYogaSMC/Platform/IdeaVPCTelemetry.cpp)
