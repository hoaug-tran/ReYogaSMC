# Legion fan control contracts

This reference describes the existing MMIO backend and its restrictions. It is not a firmware specification or proof of compatibility across Legion generations. Device identity, the mapped EC region and write verification are separate requirements.

## Write authorization

`IdeaVPC::hasVerifiedLegionCurveProfile()` requires a reviewed native profile with both fan fields, bounded EC mapping and curve length, `verifiedWrites`, and matching ACPI SystemMemory evidence. A bridge also needs protocol version 2 and `RYVW() == 1`. The app's fan session must be authorized independently.

All shipped profiles currently keep `verified_writes` disabled. Recognizing a machine or reading its sensors does not authorize writes. See [HardwareProfiles](../HardwareProfiles/README.md) and [Security](../SECURITY.md).

## MMIO ownership

The offsets below are relative to the matched profile's EC mapping. They describe the current backend, not arbitrary Lenovo firmware.

| Offset | Backend use |
| --- | --- |
| `0x020` | Power mode |
| `0x0AB` | Fan-controller lock state |
| `0x135` | Active curve point count |
| `0x136` | Mini-curve override |
| `0x140`, `0x150` | Fan speed tables, 100 RPM per byte |
| `0x160`, `0x170` | Acceleration and deceleration |
| `0x180`, `0x190` | CPU temperature thresholds and hysteresis |
| `0x1E0`, `0x1E2` | Fan RPM readings |

The driver modifies only active speed slots and its mini-curve override. It preserves firmware thresholds, ramp rates, inactive slots and live indices. Full Speed uses the separately validated ACPI/WMI operation.

Factory capture validates the point count, temperatures, speeds and monotonicity, then rechecks mode, size and lock state. Manual requests cannot lower a captured factory speed. Write acceptance requires readback; a transport result alone is insufficient.

## Recovery and profile changes

An active manual request owns a bounded lease. Expiry, disconnect, sleep and shutdown initiate restoration. Failed restoration retains recovery state and watchdog retries while awake. New manual requests remain blocked during recovery.

The upstream power-mode reset path supports treating a firmware profile reload as replacement of the active table on the reviewed backend. It does not establish that every Lenovo model behaves this way. ReYogaSMC must not write the previous profile's table into the new profile.

After a profile change, the driver invalidates its previous capture and reads the new table. A changed mode byte with the old custom table still present does not confirm reload. Invalid, locked or indistinguishable tables retain recovery state. Once capture succeeds, the old lease and manual state are retired. No guessed factory values or forced profile toggles are used.

The bridge's `RYFA` has its own ownership: it restores its saved speeds only while the saved power mode still matches, otherwise discarding the old backup. Its success does not independently confirm an MMIO table reload. See [the bridge template](../HardwareProfiles/SSDT-ReYoga.template.dsl).

## Verification limits

`Tests/test_legion_fan_curve.py` executes production driver methods against bounded fake MMIO, ACPI and WMI boundaries. It checks profile reload, watchdog retry, lost writes, permissions and sleep recovery. These checks do not validate physical cooling, firmware timing, power-loss behavior or all BIOS revisions.

Enabling a profile requires target-device evidence for write/readback, factory restoration, external profile changes, AC/battery transitions and sleep/wake. Do not infer hardware thermal trips, emergency thresholds or factory curves from this implementation.

## References

- [LenovoLegionLinux, pinned source](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c): device-specific access methods and `toggle_powermode()` at lines 7135-7155. This upstream reset uses a delay; it does not define a universal reload-completion signal.
- [LegionFanEmbeddedController](https://github.com/rango886/LegionFanEmbeddedController) and [LenovoLegionToolkit](https://github.com/BartoszCichecki/LenovoLegionToolkit): related implementations with their own device and firmware contracts.
- [Driver implementation](../ReYogaSMC/Platform/IdeaVPCFan.cpp), [device identity checks](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp), and [profile data](../HardwareProfiles/README.md) define ReYogaSMC's current behavior.
