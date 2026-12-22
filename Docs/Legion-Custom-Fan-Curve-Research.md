# Legion fan control contracts

The experimental IdeaVPC raw EC MMIO fan-curve writer and raw-offset AML bridge v2 (`SSDT-ReYoga.template.dsl`, `RYER`/`RYFS`/`RYVW`/`RYFA`) have been retired.

> [!NOTE]
> ReYogaSMC does not support raw EC MMIO fan-curve writes or custom fan curves on IdeaPad/Legion (`IdeaVPC`). Manual fan target RPM is supported only through Lenovo WMI Other Mode (`DC2A8805`) when firmware advertises `CapData00` `VALID|GET|SET` and `FanTestData` (`B642801B`) RPM bounds. Recognizing a machine, matching a hardware profile, or reading fan RPM never authorizes raw EC memory writes.

## Supported cooling and telemetry paths on `IdeaVPC`

- Read-only fan and thermal telemetry: Named ACPI EC fields (`FANS`, `FA2S`, `CPUT`, `GPUT`) scaled by reviewed `rpm_scale`, the read-only named-field ACPI bridge v1 (`SSDT-ReYoga-readonly.template.dsl`, `0x52590101`), Game Zone WMI getters, or WMI Other Mode (`0x04030001`-`0x04030004`, `0x05040000`, `0x05050000`).
- Native WMI controls: Game Zone thermal profiles (`SmartFanMode`, including Custom `0xFF` and Extreme `0xE0` readback), WMI fan full-speed mode (`FanFullSpeed`, including Other Mode `0x04020000` fallback), native WMI Other Mode manual fan target RPM (multiples of 100 RPM within `FanTestData` bounds, `0` for BIOS Auto, reset on sleep/exit/unload), native `CapData01` CPU power limits, opt-in legacy `14AFD777` CPU power limits (`-reycpupower`), and WMI lighting controls.
- Explicit unsupported status: `IdeaVPC` always reports `CustomFanCurve` as unavailable and returns `kIOReturnUnsupported` on raw fan-curve write requests. `FanControlMode`, `Fan1TargetRPM`, and `Fan2TargetRPM` report unavailable when firmware does not advertise Other Mode, `CapData00` `VALID|GET|SET`, and valid `FanTestData` bounds.

ThinkPad (`ThinkVPC`) HKEY/EC fan controls remain supported separately through the ThinkPad ACPI/EC protocol.

## Why raw EC MMIO fan writes were retired

- No verified native Lenovo WMI fan-table write protocol is implemented in ReYogaSMC.
- Raw EC `SystemMemory` offsets and curve-table layouts vary across BIOS and EC generations without a safe cross-generation firmware contract.
- Keeping dead write code behind an unshippable `verified_writes` flag increased kernel attack surface and maintenance risk without delivering a validated user feature.

## References

- [HardwareProfiles/README.md](../HardwareProfiles/README.md)
- [IdeaVPCFan.cpp](../ReYogaSMC/Platform/IdeaVPCFan.cpp)
- [IdeaVPCIdentity.cpp](../ReYogaSMC/Platform/IdeaVPCIdentity.cpp)
- [IdeaVPCTelemetry.cpp](../ReYogaSMC/Platform/IdeaVPCTelemetry.cpp)
