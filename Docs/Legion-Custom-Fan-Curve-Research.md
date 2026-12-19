# Legion fan control contracts

The experimental IdeaVPC raw EC MMIO fan-curve writer and raw-offset AML bridge v2 (`SSDT-ReYoga.template.dsl`, `RYER`/`RYFS`/`RYVW`/`RYFA`) have been retired.

> [!NOTE]
> ReYogaSMC does not support manual fan RPM targets or custom fan curves on IdeaPad/Legion (`IdeaVPC`). Recognizing a machine, matching a hardware profile, or reading fan RPM never authorizes raw EC memory writes.

## Supported cooling and telemetry paths on `IdeaVPC`

- **Read-only fan and thermal telemetry**: Named ACPI EC fields (`FANS`, `FA2S`, `CPUT`, `GPUT`) scaled by reviewed `rpm_scale`, the read-only named-field ACPI bridge v1 (`SSDT-ReYoga-readonly.template.dsl`, `0x52590101`), or native Lenovo WMI getters.
- **Native WMI controls**: Game Zone thermal profiles (`SmartFanMode`), WMI fan full-speed mode (`FanFullSpeed`, when advertised by firmware), opt-in WMI CPU power limits (`-reycpupower`), and WMI lighting controls.
- **Explicit unsupported status**: `IdeaVPC` reports `CustomFanCurve`, `FanControlMode`, `Fan1TargetRPM`, and `Fan2TargetRPM` as unavailable and returns `kIOReturnUnsupported` on manual fan or fan-curve write requests.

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
