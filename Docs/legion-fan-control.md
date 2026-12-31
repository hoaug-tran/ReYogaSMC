# Legion fan control

> [!NOTE]
> On IdeaPad, Legion and LOQ (`IdeaVPC`), Custom Curve runs on the first interface the firmware provides: WMI Other Mode fan targets, the WMI fan table, or the Legion Gen 6 EC fan table. The EC table stays off unless the generated profile marks it verified or `-reyecfan` is set. Recognizing a machine, matching a profile or reading fan RPM never enables a write by itself.

## Cooling and telemetry paths on `IdeaVPC`

- Read-only fan and thermal telemetry: named ACPI EC fields (`FANS`, `FA2S`, `CPUT`, `GPUT`) scaled by the reviewed `rpm_scale`, the read-only named-field ACPI bridge v1 (`SSDT-ReYoga-readonly.template.dsl`, `0x52590101`), Game Zone WMI getters, or WMI Other Mode (`0x04030001` to `0x04030004`, `0x05040000`, `0x05050000`).
- Firmware controls: Game Zone thermal profiles (`SmartFanMode`, including Custom `0xFF` and Extreme `0xE0` readback), Full Speed (`FanFullSpeed`, with the Other Mode `0x04020000` fallback), Other Mode manual fan target RPM, CPU power limits from `CapData01` or the legacy CPU method (`14AFD777`), the peak power, cross-load power, APU power and temperature limits firmware reports, and WMI lighting.
- Custom Curve: the app sends levels 1 to 7 or Full Speed through the same watchdog protocol as ThinkPad. The driver turns each level into a fan speed on one of the backends below.

ThinkPad (`ThinkVPC`) fan control keeps its own HKEY/EC protocol.

## Custom Curve backends

The driver picks the first backend that passes its checks and reports it in Diagnostics under `CustomFanCurve`.

### WMI Other Mode

- Requires `CapData00` with `VALID`, `GET` and `SET`, and `FanTestData` bounds for the fan.
- Level 1 is the firmware minimum; level 7 and Full Speed are the maximum, in 100 RPM steps.
- **Manual** sends the target in RPM, within the bounds both fans share and in 100 RPM steps. Firmware reports it as a target, not a minimum.
- One level drives both fans, each within its own bounds. Without a target for fan 2, that fan stays under firmware control.
- Where the firmware also has a WMI fan table, **Minimum speed** raises that table while **Manual** and Custom Curve send targets. Only one of them runs at a time: the driver returns the previous one to firmware before it starts the next.

### WMI fan table

- Requires a fan table that reads back, from `Fan_Get_Table` or from the EC fields it returns.
- `Fan_Get_Table` (fan method `92549549`, method 5) must return ten levels from 1 to 10. The reply is the table size and its entries, 1, 2 or 4 bytes wide, or the 88-byte form that appends the sensor table: size and ten 32-bit speeds, then size and ten 32-bit sensor values (the DSDT `LFGT` buffer, LenovoLegionLinux `struct wmi_fan_table_read`).
- Legion Gen 7 firmware (`82RD`, `82TD`, `82TF`) implements only the setter. The driver then reads the EC fields `F9F0` to `F9F9` that `Fan_Set_Table` writes; the `82WM` getter returns the same fields.
- An all-zero table is one nothing has written yet, and counts as levels 1 to 10, the table the `82TF` DSDT loads in that case.
- Most firmware applies the table only in the Custom power profile. After a power profile change the driver writes a held level once more, 2 seconds later, because the EC can return to its own table although the written one still reads back ([LenovoLegionLinux issue #625](https://github.com/johnfanv2/LenovoLegionLinux/issues/625)).
- In Extreme, `Fan_Get_Table` on `83F5` and `83RU` returns a fixed table while `Fan_Set_Table` still writes the EC fields. The driver reads the fields there, so Auto restores the right table.
- If macOS crashes or loses power while the table is raised, the driver cannot know the firmware's own table at the next start and takes the raised one as the base. The fans then run faster than needed until firmware loads its table again.
- `FanTableLevels` in diagnostic exports holds the firmware's table and, while the driver raises it, the written one.
- Each table entry is raised to at least `ceil(level * 10 / 7)`.
- Both fans share one table.

### EC fan table

- Requires a generated profile with `ec_fan_curve`, `ERAX` declared in the DSDT at the profile's base, and an unlocked, plausible firmware table.
- Level 1 is the fan's lowest running speed in the table; level 7 and Full Speed are its top speed. Each level between takes the running speed of the table nearest to its even share of that range (the higher one on a tie), so the EC only runs speeds its own table uses. While the table has a running speed for every level, each level gets one of its own: on the Legion 7 16ACHg6 Performance table, levels 1 to 7 run 1700, 2200, 2600, 2900, 3500, 3800 and 4500 RPM on fan 1. Rounding every level up, as earlier builds did, gave levels 6 and 7 the same top speed.
- The EC table has one temperature index for both fans, so one level drives both.
- Levels follow the table the firmware runs now. On the Legion 7 16ACHg6 the EC loads 10 points topping out at 4500 RPM in Performance, 9 points at 3800 RPM in Balanced and 8 points at 3500 RPM in Quiet. With AI Engine on, Balanced runs the 10-point Performance table, so level 7 reaches 4500 RPM there too.
- The driver publishes `FanCurveRowTable` and the firmware curve as `FanCurveFirmwarePoints`: for each EC point, the temperature at which the EC enters it (one degree above the previous point's upper threshold or the point's own lower threshold, whichever is higher; 0 for the first point) and the highest level whose speeds stay at or below the point's speeds on both fans. `FanCurveFirmwareProfile` is the Smart Fan mode read when that table was captured.
- With `FanCurveRowTable`, the app sends the whole curve as one request: one level per EC point, the curve's level at the temperature where the EC enters that point. The driver runs the level of the point the firmware's thresholds and hysteresis select. The request is resent every second to renew the watchdog. Full Speed is still sent as its own level.
- While the driver controls the fans, the EC never moves between the points of a table the driver wrote. The driver keeps the EC on its last point and selects the point itself, as LegionFanControl does; see [pinned table](#pinned-table).
- EC RAM keeps a written table across restarts, including a restart into Windows. Before shutdown and restart the driver writes the firmware table back and turns off Full Speed. A profile can record the firmware table as `firmware_speeds` and `firmware_cpu_celsius` for tables left by a panic or power loss, with `firmware_point_counts` listing the sizes the EC loads it at. On the Legion 7 16ACHg6 the EC loads 10 points in Performance, 9 in Balanced and 8 in Quiet: the first points of the 10-point table, the last upper threshold 127. When the backend starts and finds a pinned table of a listed size, or every speed at or above that size's table and at least one above it, it writes that table back. A pinned table of another size cannot be replaced; its pinned thresholds hold the EC on its last point, so the driver gives that point the firmware table's top speed and the fans keep cooling. The backend stays off and asks for one power mode change, which makes firmware load its own table, and a restart.

### Rules shared by every backend

- On the two tables, a level only raises what the firmware loaded and never lowers a speed below the firmware curve. An RPM target replaces the firmware curve.
- The firmware table is captured before the first write. A table whose speeds differ from the last write was loaded by firmware and becomes the new base. A power mode change alone does not replace the base: the Legion 7 16ACHg6 EC changes `SPMO` and keeps the table the driver wrote, so the driver records the new mode and keeps the captured table. About 1.2 to 1.5 seconds later firmware loads the new mode's own table if it differs from the one in EC RAM, and that table becomes the base. Without a curve, the driver takes the table in EC RAM as the base once two telemetry reads agree. A restore that is still pending writes the captured table back instead of taking the current one as a base, unless the EC table has another point count or firmware loaded another WMI table for a new power profile.
- Every table write is read back, and each row is written so that it stays in order after every byte: an interrupted write leaves a table the next read accepts. A failed write restores the captured table. If that also fails, or the table cannot be read, for example while the EC locks it, only restoration is accepted and the watchdog retries it every second while the machine is awake, until the read-back matches.
- The app renews the curve every few seconds. Without renewal the watchdog restores firmware control after 6 seconds. Sleep, closing the app and driver unload restore it too.
- The watchdog runs while the driver holds fan control: a curve, a manual level on the EC table, or a pending restore of a table or manual RPM target. If it cannot be armed, a curve or level is returned to firmware at once. A pinned EC table that stays unreadable for 10 seconds goes back to firmware too, because its speed no longer follows the temperature.
- Manual fan target RPM and the curve cannot run at the same time.
- Every rejected table, failed write and failed restore is logged with its cause, for example a locked fan controller, a table that changed while it was read, or a readback that differs from the write.

## Full Speed

A table backend tops out at the table's highest speed, which is the firmware curve's ceiling, not the fan's. On the Legion 7 16ACHg6 the Performance table tops out at 4500 RPM, while firmware full speed runs both fans at 5900 to 6000 RPM.

- The Full Speed switch and the curve's Full Speed level use the fan method (`92549549`, `WMB2` method 2, EC `NCMD 0x59 0x70` on and `0x76` off) and confirm it with method 1 (`FCST` bit 0). Firmware that reports Game Zone `IsSupportFanCooling` 0 still uses the fan method; only Game Zone `SetFanCooling` is skipped.
- Firmware can accept the command and ignore it. A request that reads back off is turned off again and reported, and the curve does not send it again in that thermal mode.
- When the EC drops full speed, for example after leaving the thermal mode that allowed it, the curve sees it by readback on the next update.
- The curve turns full speed off when it lowers the level, returns to Auto, sleeps or stops. A failed turn-off is retried on every later update. When a return to firmware control cannot turn it off, the curve keeps tracking full speed, and the next return to firmware control sends the off request again. Full speed the user turned on with the switch is left alone.
- A profile can list the thermal modes in which its firmware runs Full Speed (`fan_full_speed` in [hardware profiles](../HardwareProfiles/README.md)). In other modes the app locks the switch and hides the Full Speed choices, and the curve's last point runs at the table top, shown as level 7. Profiles without the list try every mode and rely on readback.

## Curves per power profile

The curve itself runs in the app: it reads the CPU temperature, picks a level and sends it to the driver. Between two points the level follows the straight line between them, rounded to the nearest level; below the first point its level applies. Full Speed counts as the level above 7, so the curve reaches it halfway along the line to its point. A level is lowered one step at a time, and only after the temperature has stayed 3 °C below the point where the curve reaches the current level for 10 seconds. On the EC table backend it sends the curve as one table instead, and the EC follows the temperature itself. The app keeps one curve per power profile: Quiet, Balanced, Performance and, where firmware supports it, Custom. When the power profile changes while Custom Curve is on, the app switches to that profile's curve. Tuning can edit the curve of any of these profiles without changing the active profile; an edited curve for another profile is saved and runs once that profile is active.

On the EC table backend the app keeps each profile's firmware curve, built from `FanCurveFirmwarePoints`: one point per EC point, starting at 30 °C, without points that sit between two of the same level, and ending with Full Speed at 95 °C. Every EC point then reads its own firmware level from the curve. A profile without an edited curve uses it, and **Reset** offers it as **Firmware Curve**. Earlier versions saved the app's default curve as a profile's curve when Custom Curve first started; when the app first learns a profile's firmware curve, a saved curve equal to an app default is dropped. Level 1 is the lowest running speed, so below the first firmware point the curve runs the fans at that speed where the firmware stops them. On the Legion 7 16ACHg6 the Balanced and Performance firmware curve is 30 °C and 59 °C level 1, 63 °C and 72 °C level 2, 77 °C level 3, 82 °C level 4, 91 °C level 5 and Full Speed at 95 °C.

The graph shows the whole range from 30 to 95 °C with the curve as lines between its points, and a dashed line marks the current CPU temperature.

This is independent of the firmware's own fan tables. Tools such as Legion Fan Control on Windows edit one table per power mode. ReYogaSMC does not write a table of its own: the levels only raise the table the firmware loaded. ThinkPad firmware has a single fan level register and no per-mode table, so its curves per profile are app-side only.

## Fan and CPU interfaces by generation

Read from DSDTs published by [hhd-dev/hwinfo](https://github.com/hhd-dev/hwinfo), [lenovo-linux-drivers](https://github.com/sergiomelas/lenovo-linux-drivers), [lenovo-acpi-dump](https://github.com/marco-giunta/lenovo-acpi-dump) and OpenCore configurations, and from diagnostic exports. The driver checks the running firmware, not this table. The [README](../README.md#fan-and-cpu-controls-by-model) lists the controls each generation gets.

| Generation | Examples | Fan methods (`92549549`) | CPU limits |
| --- | --- | --- | --- |
| Up to 2020 | `81FW`, `81T0`, `81SY`, `82B1`, `82NL` | none | none |
| Gen 6 | `82N6`, `82JS`, `82JW`, `82JF`, `82K8` | Full Speed | `LENOVO_CPU_METHOD`: boost, sustained |
| Gen 7 | `82RD` | Full Speed, `Fan_Set_Table` | `LENOVO_CPU_METHOD`: boost, sustained, peak, cross-load, temperature |
| Gen 7 | `82TD` | Full Speed, `Fan_Set_Table` | `LENOVO_CPU_METHOD`: boost, sustained, cross-load, temperature |
| Gen 7 | `82TF` | Full Speed, `Fan_Set_Table` | `LENOVO_CPU_METHOD`: boost, sustained, temperature |
| Gen 8 and 9 | `82WM`, `82WQ`, `82Y5`, `83DF` | `Fan_Get_Table`, `Fan_Set_Table` | `CapData01`: boost, sustained, cross-load, temperature; peak on `82WM` and `82Y5` |
| Gen 10 and 11 | `83F5`, `83RU`, `83V9` | `Fan_Get_Table`, `Fan_Set_Table`; RPM targets in Other Mode | `CapData01`: boost, sustained, temperature; cross-load on `83F5` and `83RU`; peak on `83RU` and `83V9` |
| Yoga | `83KF`, `83LC` | none; RPM targets in Other Mode | `CapData01` |

None of these DSDTs has a working APU power limit. `82TF` answers its getter with a fixed 50 W and has no setter, so the driver asks `LENOVO_CPU_METHOD` for that limit only on AMD processors.

## WMI fan table methods

Lenovo firmware declares `Fan_Get_Table` and `Fan_Set_Table` in the fan method's MOF. The `Fan_Set_Table` input is the 64-byte `FanTable` structure used by [Lenovo Legion Toolkit](https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit/blob/0bb045be29c4fd772ba9887a3507b6a9b0b56d58/LenovoLegionToolkit.Lib/Structs.cs): `FSTM = 1`, `FSID = 0`, `FSTL = 10` and ten 16-bit level indices, zero padded. Some firmware declares the methods without implementing them. On the Legion 7 16ACHg6 (BIOS `GKCN`), `WMB2` ignores methods 3 to 6, so `Fan_Get_Table` returns no table and the backend stays unavailable.

## Legion Gen 6 EC fan table layout

Legion Gen 6 firmware (BIOS `GKCN` and `HHCN`) keeps its fan curve in EC RAM. The `legion-gen6` layout follows [LenovoLegionLinux](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c) `model_v0`, relative to the `ERAX` `SystemMemory` region at `0xFE00D400` (EC address `0xC400`):

| Offset | Field |
| --- | --- |
| `0x0AB` | Fan controller lock; the driver writes nothing while it is set |
| `0x134` | Current point |
| `0x135` | Number of active points (1 to 10) |
| `0x140` | Fan 1 speeds, 100 RPM units |
| `0x150` | Fan 2 speeds, 100 RPM units |
| `0x138`, `0x139`, `0x1E8` | CPU, GPU and sensor (IC) temperature inputs |
| `0x180`, `0x190` | CPU upper and lower temperature thresholds |
| `0x1A0`, `0x1B0` | GPU upper and lower temperature thresholds |
| `0x1C0`, `0x1D0` | Sensor (VRM) upper and lower temperature thresholds |
| `0x1FE`, `0x1FF` | Fan update counters |
| `0x234` to `0x236` | The EC's CPU, GPU and sensor points; it runs the highest |

The driver also reads `SPMO` (`0x020`, low nibble), the EC power mode whose table is loaded. `ERAX` declares only `0xFF` bytes, so the table lies past the region's end, but in the same EC RAM page: the DSDT's own `CPUP` region sits at `0xFE00D6B0` (EC address `0xC6B0`). The driver maps `0x237` bytes, up to the last internal fan level, uncached.

The driver writes the fan speed bytes and the CPU thresholds of active points, speeds first. It never writes the current point, the EC's sensor points, the update counters, the point count, the GPU and sensor thresholds, the lock or the mini-curve switch.

- Raises go from the last point down and decreases from the first point up, so the table stays non-decreasing after each byte. A falling threshold pair writes the lower threshold first and a rising one the upper threshold first, so no point has a lower threshold above its upper one.
- The table is read twice and accepted only when both reads match and it is plausible: at most 6000 RPM, non-decreasing speeds and thresholds, and a nonzero top speed.
- Before every write the table is read again, and nothing is written if the power mode or point count changed, or if the table already matches. A running curve repeats its commit; an unchanged table is not written.
- Each speed written is one the firmware table already uses for that fan, so the EC never runs a fan outside its own range.

### Pinned table

On the Legion 7 16ACHg6 the EC powered the laptop off while it ran a table the driver had raised. Detailed logging of the EC state (`FanCurveECState`) showed the same pattern each time: the EC's counters, fan RPM and temperature inputs stopped changing, while the CPU temperature reported through SMC kept moving, and the power went off 8 to 15 seconds later. Each freeze came soon after the EC had moved between points of the raised table, in one session after the CPU point went 4, 5, 6, 5, 6, 7 at 84 to 88 °C. Raising the speeds while leaving the thresholds to the EC, with or without LenovoLegionLinux's reset of the point and levels, ended the same way. Firmware Auto and Full Speed never did.

LegionFanControl 2.05 lists BIOS `GKCN` of this model and ran on the same laptop without a power-off. Its curve write, decompiled from the application, never lets the EC move between points:

- It writes `0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8` to both CPU threshold rows. Every reading is above them, so the EC climbs to its last point and stays there.
- It chooses the point itself from the CPU temperature (`0xC538`) and gives every point that point's speed, so wherever the EC stands it runs that speed.
- It never writes the current point, the sensor points or the update counters.

Later exports ruled out point moves as the trigger: one session ran a flat table through many point moves for three minutes before the freeze, and another froze at a flat table of 35. A read-only EC dump under Windows, with LegionFanControl holding all of its Performance points at 4500 RPM, then showed the table it keeps running on the same laptop: point 9, sensor points 9, 0 and 3 and a 4500 RPM target, as the driver's tables reached before each power-off. Its table keeps two bytes every firmware table has and every table the driver wrote before a power-off broke:

- Point 0 stays stopped. LegionFanControl writes 0 to points 0 to 2; every firmware table has 0 at point 0. The driver's tables had the running speed there.
- The EC never looks past the last point. Every firmware table ends with an upper threshold of 127 °C. LegionFanControl's pinned rows end at 8 °C, but it also writes a complete eleventh point (speed, thresholds and ramp) past the table's size. The driver's pinned rows ended at 7 °C with nothing past them, where the ramp bytes are 0.

The pinned table therefore keeps the firmware's speeds on the three pass points up to the pinned speed, so point 0 stays stopped, and the firmware's upper threshold on the last point (`LegionFan::pinCurve`). On the Legion 7 16ACHg6 (BIOS GKCN65WW) these tables ran manual levels 4 to 7 under Performance, at up to 4500 RPM, and then three custom curves, without a power-off; before this change, level 7 powered the laptop off within about 20 seconds.

The driver writes the same pinned thresholds (`LegionFan::kPinnedCPUCelsius`) and flat speeds. Its point follows the firmware table instead of a curve of its own: every second the fan watchdog moves its CPU, GPU and sensor points by the firmware's thresholds and hysteresis, from the captured CPU rows and the GPU and sensor rows the EC keeps, takes the highest, as the EC does, and writes that point's speed, raised to the level, when it changes. Each point starts from the EC's own point when the first table is written. A table that no longer matches the last write is a firmware load, such as the table of a new power profile, or a write that did not finish. Once it reads the same in two watchdog periods, the held level is committed again, which tells the two apart and pins the new table, so a manual level keeps running across a power profile change instead of leaving the fans on firmware's table while the driver still reports it. A step that cannot be written returns the fans to firmware control. Auto, sleep and shutdown write back the firmware thresholds with the speeds.

With a row-table curve the driver publishes `FanCurveRunningLevel`, the level of the point the table is pinned at; the app shows it while the request reply keeps the table's top level for confirmation. While a table is pinned and a fan is running, the driver logs once when both fan RPMs and the CPU and GPU temperature inputs stay identical for 60 seconds, the pattern seen before the earlier power-offs. The log changes nothing; it marks the time in a diagnostic export.

### Fan ramp

The EC keeps a ramp byte per point in two rows, `0xC560` and `0xC570` (LenovoLegionLinux `EXT_FAN_ACC_BASE` and `EXT_FAN_DEC_BASE`; LegionFanControl writes both as its fan acceleration, one value for every point). A lower value changes speed faster. GKCN firmware loads 2 into every active point. LenovoLegionLinux accepts 2 to 5 and LegionFanControl 1 to 7, so the driver accepts 2 to 5 (`FanCurveRamp`, 0 for the firmware's own), and the app offers 3 to 5, which only make speed changes more gradual. While the driver's table runs, the fan watchdog holds the selected value on the active points of both rows and reads it back; a ramp the EC does not keep falls back to the firmware's. The control reports the request as accepted; the watchdog writes it on its next period. The driver reads each point's ramp bytes as the firmware left them before it first writes that point. Every return to firmware control (Auto, lease expiry, a failed step, sleep, shutdown and unload) writes back only those points, before the firmware table. Points the driver never wrote keep what the firmware holds. On the Legion 7 16ACHg6 in Quiet, ramp 5 slowed falling fan speed to about 40 RPM per second, from about 120 with the firmware's 2.

LegionFanControl also zeroes the first sensor thresholds, which it calls fanless protection. With the CPU point pinned at the last point the sensor point never decides the point, so the driver leaves those rows to the firmware.

The captured table is published as `FanCurveFirmwareTable`, the table in EC RAM as `FanCurveECTable`, and the last table firmware loaded in each EC power mode as `FanCurveFirmwareTableMode0` to `FanCurveFirmwareTableMode3`. All are included in diagnostic exports. Cycling the power modes once with Fn+Q and exporting diagnostics records each mode's own table. A base reads, for example, `mode=0 points=9 fan1=0,17,19,22,23,26,29,35,38 ...`. That is the table LenovoLegionLinux read from a Legion 5 15ACH6H on `GKCN65WW` ([issue #386](https://github.com/johnfanv2/LenovoLegionLinux/issues/386)), which the driver tests use.

Profiles that declare the layout:

| Profile | Machine types | BIOS | `verified_writes` |
| --- | --- | --- | --- |
| `legion7-16achg6` | 82N6 | GKCN | true |
| `legion5-gen6-ach` | 82JW, 82JU, 82NW | GKCN, HHCN | false |
| `legion5pro-gen6-ach` | 82JQ, 82JS | GKCN | false |
| `legion7-gen6-ith` | 82K6 | H1CN | false |
| `legion5pro-gen7-iah` | 82RF, 82RG | J2CN, KFCN | false |
| `legion7-gen7-arh` | 82UH | K9CN | false |

LenovoLegionLinux drives the fan table of all of these through the same register map (`ec_register_offsets_v0`, EC chip 0x8227, RAM window 0xFE00D400). The `82RD` DSDT declares `ERAX` at 0xFE0B0400, so its profile has no EC table and uses the WMI fan table. LegionFanControl 2.05, whose pinned write the driver follows, lists GKCN, HHCN, H1CN and J2CN as compatible; K9CN and KFCN are newer than its last release. It lists E9CN, HACN and H3CN as incompatible, and EUCN uses LenovoLegionLinux's v1 register map, so the 2020 profiles that mix those BIOS lines declare no EC table. The driver also checks that the DSDT declares `ERAX` at the profile's base before it maps anything. Without a firmware table in the profile, a pinned table left by a crash cannot be written back; the driver then leaves the fans alone and asks for a power-mode switch, which makes firmware reload its own table.

Other Gen 6 models stay locked, while Gen 7 and later do not, because their firmware differs. Gen 7 and later declare `Fan_Set_Table`, and the EC takes the table itself. Gen 6 firmware has no such method, so the driver writes the EC's working memory at addresses that only reverse engineering describes, and must keep the EC on one point while it does. Before the pinned table, such writes powered off a Legion 7 16ACHg6; see [pinned table](#pinned-table).

While `verified_writes` is false, the backend needs `-reyecfan`. Test it on AC and battery power, in every power mode and while switching modes, across sleep and wake, after a cold boot and a restart, and under sustained load. Check that a raised level changes the fan RPM and that Auto returns the fans to the firmware curve, then report the result in an issue with a diagnostic export. Remove `-reyecfan` if anything misbehaves; Diagnostics shows the backend, the captured table and the last fan status.

## Hardware results

Legion 7 16ACHg6 (82N6, BIOS `GKCN65WW`), macOS 26, December 2026, several sessions on AC power:

- Manual levels raised both fans along the table in Quiet, Balanced, Performance and Custom. With the pinned table, levels 4 to 7 and three custom curves ran at up to 4500 RPM without a power-off.
- Switching between Quiet, Balanced and Performance while a curve ran, and with AI Engine on and off in Balanced, kept the curve running on each profile's table.
- Auto restored the factory table and the curve ran under sustained load.
- A power mode change kept the speeds the driver had written and changed only `SPMO`. Taking that raised table as the firmware base left both fans at 4500 RPM at every level and after Auto, and EC RAM kept the table after a restart into Windows. The table read before any write in mode 1, `fan1=0,17,19,22,23,26,29,35,38,45` and `fan2=0,19,20,21,24,27,30,35,38,45`, is recorded as `firmware_speeds`.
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
