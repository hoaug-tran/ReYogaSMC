# Legion fan control contracts

This reference documents the experimental IdeaVPC MMIO fan-curve backend and its safety gates. It is not a Lenovo firmware specification and does not claim cross-generation compatibility.

> [!WARNING]
> All shipped hardware profiles keep `verified_writes` set to `0`. Recognizing a machine, matching a profile, or reading fan RPM never authorizes MMIO fan writes. See [HardwareProfiles](../HardwareProfiles/README.md) and [SECURITY.md](../SECURITY.md).

## Write authorization

`IdeaVPC::hasVerifiedLegionCurveProfile()` permits MMIO fan-curve writes only when every gate passes:

1. A reviewed native profile matches with both fan fields, a bounded EC MMIO region, and a valid curve length.
2. The profile sets `verified_writes = 1`.
3. Runtime ACPI `SystemMemory` evidence matches the profile's EC region.
4. Any ACPI bridge reports protocol version 2 and `RYVW() == 1`.
5. The requesting app's fan session has passed independent root fan authorization.

## MMIO register ownership

Offsets are relative to the matched profile's EC MMIO base and describe this backend only:

| Offset           | Backend use                               |
| ---------------- | ----------------------------------------- |
| `0x020`          | Power mode                                |
| `0x0AB`          | Fan-controller lock state                 |
| `0x135`          | Active curve point count                  |
| `0x136`          | Mini-curve override                       |
| `0x140`, `0x150` | Fan speed tables (100 RPM per byte)       |
| `0x160`, `0x170` | Acceleration and deceleration             |
| `0x180`, `0x190` | CPU temperature thresholds and hysteresis |
| `0x1E0`, `0x1E2` | Fan RPM readings                          |

The driver modifies only active speed slots and the mini-curve override, keeping firmware temperature thresholds, ramp rates, inactive slots, and live indices untouched. Full Speed uses the separately validated ACPI/WMI command.

Factory capture validates point count, temperature thresholds, speeds, and monotonicity, then rechecks power mode, table size, and lock state. Manual requests cannot drop any slot below its captured factory speed, and writes require readback confirmation.

## Recovery and profile transitions

Active manual requests hold a bounded lease. Lease expiry, client disconnect, sleep, or driver stop triggers factory restoration. Failed restoration keeps recovery state active and retries via the watchdog while awake, blocking new manual requests until recovery completes.

Upstream power-mode reset code treats a firmware profile reload as replacing the active fan table on the reviewed backend. That behavior is not universal across Lenovo models, and ReYogaSMC must never write the previous profile's table into a new profile. On profile change, the driver invalidates its previous capture and reads the new table; a changed mode byte while the old custom table remains present does not confirm reload. Only after a valid new table is captured are the prior lease and manual state retired.

The optional ACPI bridge method `RYFA` restores saved speeds only while the saved power mode still matches and discards the backup otherwise. `RYFA` returning success does not independently confirm an MMIO table reload. See [SSDT-ReYoga.template.dsl](../HardwareProfiles/SSDT-ReYoga.template.dsl).

## Verification limits and references

`Tests/test_legion_fan_curve.py` exercises production `IdeaVPC` methods against bounded fake MMIO, ACPI, and WMI boundaries (profile reload, watchdog retries, lost writes, authorization, sleep recovery). Enabling `verified_writes` for any profile still requires target-hardware evidence for write/readback, restoration, profile switches, AC/battery transitions, and sleep/wake.

- [LenovoLegionLinux (pinned source)](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c) (`toggle_powermode()`, lines 7135-7155).
- [LegionFanEmbeddedController](https://github.com/rango886/LegionFanEmbeddedController) and [LenovoLegionToolkit](https://github.com/BartoszCichecki/LenovoLegionToolkit).
- ReYogaSMC sources: [IdeaVPCFan.cpp](../ReYogaSMC/Platform/IdeaVPCFan.cpp), [IdeaVPCIdentity.cpp](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp), and [HardwareProfiles/README.md](../HardwareProfiles/README.md).
