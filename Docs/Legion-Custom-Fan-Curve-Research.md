# Legion fan control contracts

This reference documents the experimental IdeaVPC MMIO fan-curve backend and its safety restrictions. It is not a Lenovo firmware specification and does not claim cross-generation compatibility. Device identity, EC MMIO mapping, and write verification are separate requirements.

## Write authorization

`IdeaVPC::hasVerifiedLegionCurveProfile()` permits MMIO fan-curve writes only when every gate passes:

1. A reviewed native profile matches with both fan fields, a bounded EC MMIO mapping, and a valid curve point length.
2. The profile sets `verified_writes = 1`.
3. Runtime ACPI `SystemMemory` evidence matches the profile's EC region.
4. When using an ACPI bridge, the bridge reports protocol version 2 and `RYVW() == 1`.
5. The requesting app's fan session has passed independent root fan authorization.

All shipped profiles currently keep `verified_writes` disabled (`0`). Recognizing a machine, matching a profile, or reading fan RPM never authorizes MMIO fan writes. See [Hardware profiles](../HardwareProfiles/README.md) and [Security](../SECURITY.md).

## MMIO register ownership

Offsets below are relative to the matched profile's EC MMIO base address. They describe the current backend implementation rather than arbitrary Lenovo firmware.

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

The driver modifies only active speed slots and its mini-curve override byte. It preserves firmware temperature thresholds, ramp rates, inactive slots, and live indices. Full Speed uses the separately validated ACPI/WMI command rather than MMIO table writes.

Factory capture validates the active point count, temperature thresholds, speeds, and monotonicity, then rechecks power mode, table size, and lock state. Manual requests cannot reduce a slot below its captured factory speed. Write acceptance requires readback verification; a transport success status alone is insufficient.

## Recovery and profile transitions

Each active manual request holds a bounded lease. Lease expiry, client disconnect, sleep, or driver shutdown initiates factory restoration. If restoration fails, the driver retains recovery state and retries via its watchdog while awake, blocking new manual requests until recovery finishes.

Upstream power-mode reset code treats a firmware profile reload as replacing the active fan table on the reviewed backend. That behavior is not universal across Lenovo models, and ReYogaSMC must never write the previous profile's table into a new profile.

After an external or user-initiated profile change:

1. The driver invalidates its previous factory capture and reads the new table.
2. A changed mode byte while the old custom table remains present does not confirm reload.
3. Invalid, locked, or indistinguishable tables retain recovery state.
4. Only after a valid new table is captured are the prior lease and manual state retired.

No guessed factory values or forced profile toggles are issued.

The optional ACPI bridge method `RYFA` owns its own backup state. It restores saved speeds only while the saved power mode still matches, and discards the backup otherwise. `RYFA` returning success does not independently prove that the MMIO table reloaded. See [SSDT-ReYoga.template.dsl](../HardwareProfiles/SSDT-ReYoga.template.dsl).

## Verification limits

`Tests/test_legion_fan_curve.py` executes production `IdeaVPC` driver methods against bounded fake MMIO, ACPI, and WMI boundaries. It covers profile reload, watchdog retries, lost writes, authorization checks, and sleep recovery. Software replays do not validate physical cooling, firmware timing, power-loss behavior, or untested BIOS revisions.

Enabling `verified_writes` for any profile requires target-hardware evidence covering write/readback, factory restoration, external profile switches, AC/battery transitions, and sleep/wake. Do not infer hardware thermal trips, emergency thresholds, or factory fan curves from this backend.

## References

- [LenovoLegionLinux (pinned source)](https://github.com/johnfanv2/LenovoLegionLinux/blob/ff72e4c2b437ec605d5f2e34c5b34111c57c9cc0/kernel_module/legion-laptop.c): device-specific access methods and `toggle_powermode()` (lines 7135-7155). The upstream reset uses a delay and does not define a universal reload-completion signal.
- [LegionFanEmbeddedController](https://github.com/rango886/LegionFanEmbeddedController) and [LenovoLegionToolkit](https://github.com/BartoszCichecki/LenovoLegionToolkit): related implementations with separate firmware contracts.
- ReYogaSMC implementation: [IdeaVPCFan.cpp](../ReYogaSMC/Platform/IdeaVPCFan.cpp), [IdeaVPCIdentity.cpp](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp), and [HardwareProfiles/README.md](../HardwareProfiles/README.md).
