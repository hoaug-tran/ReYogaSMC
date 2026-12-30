# SPDX-License-Identifier: GPL-2.0-only
"""Generate the read-only kernel profile table from reviewed hardware profiles."""

import argparse
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "ReYogaSMC/ReYogaFirmwareProfiles.hpp"

# Sensor slots are ABI-ordered: fan 1 RPM, fan 2 RPM, CPU Celsius, GPU Celsius.
# Each native_telemetry scale multiplies its raw ACPI field; allowed multipliers are 1..1000.
_FIELD_ORDER = ("FANS", "FA2S", "CPUT", "GPUT")
# Profile IDs are 2..64 printable identifier characters; display names are validated separately.
_IDENTITY_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{1,63}$")
# Lenovo machine types and BIOS families are four uppercase alphanumeric characters.
_MACHINE_RE = re.compile(r"^[0-9A-Z]{4}$")
_BIOS_RE = re.compile(r"^[0-9A-Z]{4}$")
# ACPI OEM table IDs occupy at most eight printable ASCII characters.
_OEM_RE = re.compile(r"^[ -~]{1,8}$")
# Accepted EC namespaces are absolute \_SB paths made of one-to-four-character ACPI NameSegs.
_EC_PATH_RE = re.compile(r"^\\_SB(?:\.[A-Z_][A-Z0-9_]{0,3})+$")
# Optional PCI identities must name Lenovo vendor 17aa plus a four-digit subsystem identifier.
_PCI_RE = re.compile(r"^17aa:[0-9a-f]{4}$")
# Optional EC fan-curve layouts the kernel implements; the value is the generated layout number.
_EC_FAN_CURVE_LAYOUTS = {"legion-gen6": 1}
# Game Zone thermal modes a fan_full_speed declaration may name, and their fullSpeedModeMask bits.
_THERMAL_MODE_BITS = {"quiet": 1 << 0, "balanced": 1 << 1, "performance": 1 << 2, "extreme": 1 << 3, "custom": 1 << 4}
# EC fan table size and highest speed, in 100 RPM units, that LegionFan::validFactoryCurve accepts.
_EC_FAN_CURVE_POINTS = 10
_EC_FAN_SPEED_MAX = 60
# Highest temperature byte LegionFan::validFactoryCurve accepts; 127 marks an open-ended point.
_EC_HIGHEST_CELSIUS = 127
# Physical SystemMemory base written as eight uppercase hexadecimal digits.
_EC_RAM_BASE_RE = re.compile(r"^0x[0-9A-F]{8}$")
# Top-level keys of the retired raw-access schema; EC fan curves use the ec_fan_curve object.
_RETIRED_MMIO_KEYS = (
    "verified_writes",
    "ec_base",
    "ec_size",
    "curve_points_max",
    "offsets",
    "bridge_kind",
    "power_mode_field",
    "fan_command_method",
    "fan_fullspeed_command",
    "fan_fullspeed_on",
    "fan_fullspeed_off",
)


# Require a nonempty profile string; include its profile ID in validation failures.
def _require_string(profile, key):
    value = profile.get(key)
    if not isinstance(value, str) or not value:
        raise ValueError(f"{profile.get('id', '<profile>')}: {key} must be non-empty text")
    return value


# Validate display/firmware identity fields and return the normalized identity tuple.
# Do not treat a valid identity as authorization for hardware writes.
def _validate_identity(profile):
    profile_id = _require_string(profile, "id")
    name = _require_string(profile, "name")
    if len(name) > 128 or any(ord(character) < 32 for character in name):
        raise ValueError(f"{profile_id}: invalid model name")
    if not _IDENTITY_RE.fullmatch(profile_id):
        raise ValueError(f"{profile_id}: invalid profile id")
    machine_types = profile.get("machine_types")
    bios_families = profile.get("bios_families")
    oem_ids = profile.get("oem_table_ids")
    if not isinstance(machine_types, list) or not machine_types:
        raise ValueError(f"{profile_id}: machine_types is required")
    if not all(isinstance(value, str) and _MACHINE_RE.fullmatch(value) for value in machine_types):
        raise ValueError(f"{profile_id}: invalid machine type")
    if not isinstance(bios_families, list) or not bios_families:
        raise ValueError(f"{profile_id}: bios_families is required")
    if not all(isinstance(value, str) and _BIOS_RE.fullmatch(value) for value in bios_families):
        raise ValueError(f"{profile_id}: invalid BIOS family")
    if (
        not isinstance(oem_ids, list)
        or len(oem_ids) != 1
        or not isinstance(oem_ids[0], str)
        or not _OEM_RE.fullmatch(oem_ids[0])
    ):
        raise ValueError(f"{profile_id}: exactly one valid oem_table_ids value is required")
    namespace = profile.get("ec_path")
    if not isinstance(namespace, str) or not _EC_PATH_RE.fullmatch(namespace):
        raise ValueError(f"{profile_id}: ec_path must be an absolute ACPI namespace path")
    return profile_id, machine_types, bios_families, oem_ids[0], namespace


# Hardware measurements live in a repository document section with this anchor; a link to other
# drivers or upstream code is a reference, not a result.
_HARDWARE_RESULTS_ANCHOR = "#hardware-results"


def _is_hardware_result(source):
    path, separator, anchor = source.partition("#")
    return (
        bool(separator)
        and "#" + anchor == _HARDWARE_RESULTS_ANCHOR
        and path.startswith("Docs/")
        and (ROOT / path).is_file()
    )


# Optional ec_fan_curve keys: the firmware table and the point counts the EC loads it at.
_EC_FAN_CURVE_OPTIONAL = {"firmware_speeds", "firmware_cpu_celsius", "firmware_point_counts"}


# Validate the optional EC fan-curve declaration: a known layout, the ERAX SystemMemory base
# and an explicit verified_writes flag. Unverified layouts stay behind the -reyecfan boot argument.
# Validate the optional CPU limit write declaration (CPUPeakPower, CPUTempLimit, CPUCrossLoadPower).
# Writes require verified_writes: true backed by a #hardware-results doc, or the -reycpulim boot argument.
def _validate_cpu_limit_writes(profile_id, cpu_writes):
    if cpu_writes is None:
        return
    required = {"verified_writes", "sources"}
    if not isinstance(cpu_writes, dict) or set(cpu_writes) != required:
        raise ValueError(f"{profile_id}: cpu_limit_writes needs verified_writes and sources")
    if type(cpu_writes["verified_writes"]) is not bool:
        raise ValueError(f"{profile_id}: cpu_limit_writes verified_writes must be true or false")
    sources = cpu_writes["sources"]
    if not isinstance(sources, list) or not sources or not all(isinstance(item, str) and item for item in sources):
        raise ValueError(f"{profile_id}: cpu_limit_writes sources must list the evidence")
    if cpu_writes["verified_writes"] and not any(_is_hardware_result(item) for item in sources):
        raise ValueError(f"{profile_id}: cpu_limit_writes verified_writes needs a {_HARDWARE_RESULTS_ANCHOR} source")


def _validate_ec_fan_curve(profile_id, curve):
    if curve is None:
        return
    required = {"layout", "ram_base", "verified_writes", "sources"}
    if not isinstance(curve, dict) or not required <= set(curve) or set(curve) - required - _EC_FAN_CURVE_OPTIONAL:
        raise ValueError(f"{profile_id}: ec_fan_curve needs layout, ram_base, verified_writes and sources")
    if curve["layout"] not in _EC_FAN_CURVE_LAYOUTS:
        raise ValueError(f"{profile_id}: unknown ec_fan_curve layout {curve['layout']!r}")
    if not isinstance(curve["ram_base"], str) or not _EC_RAM_BASE_RE.fullmatch(curve["ram_base"]):
        raise ValueError(f"{profile_id}: ec_fan_curve ram_base must look like 0xFE00D400")
    if type(curve["verified_writes"]) is not bool:
        raise ValueError(f"{profile_id}: ec_fan_curve verified_writes must be true or false")
    sources = curve["sources"]
    if not isinstance(sources, list) or not sources or not all(isinstance(item, str) and item for item in sources):
        raise ValueError(f"{profile_id}: ec_fan_curve sources must list the evidence")
    if curve["verified_writes"] and not any(_is_hardware_result(item) for item in sources):
        raise ValueError(f"{profile_id}: ec_fan_curve verified_writes needs a {_HARDWARE_RESULTS_ANCHOR} source")
    _validate_firmware_speeds(profile_id, curve)


# The firmware fan table read on the target hardware before any write, in 100 RPM units, one
# list per fan. The driver restores it when it finds the EC table raised above it, which happens
# when EC RAM keeps a table written before a restart.
def _validate_firmware_speeds(profile_id, curve):
    speeds = curve.get("firmware_speeds")
    if speeds is None:
        return
    if not curve["verified_writes"]:
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_speeds needs verified_writes")
    if not isinstance(speeds, dict) or set(speeds) != {"fan1", "fan2"}:
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_speeds needs fan1 and fan2")
    lengths = {len(values) if isinstance(values, list) else -1 for values in speeds.values()}
    if len(lengths) != 1 or not 1 <= lengths.pop() <= _EC_FAN_CURVE_POINTS:
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_speeds lists must have 1 to 10 equal entries")
    for values in speeds.values():
        if (
            not all(type(value) is int and 0 <= value <= _EC_FAN_SPEED_MAX for value in values)
            or values != sorted(values)
            or values[-1] == 0
        ):
            raise ValueError(f"{profile_id}: ec_fan_curve firmware_speeds must rise to a nonzero top speed")
    _validate_firmware_cpu_celsius(profile_id, curve, len(speeds["fan1"]))
    _validate_firmware_point_counts(profile_id, curve, len(speeds["fan1"]))


# The CPU thresholds of the same firmware table, in Celsius. The driver writes them back with the
# speeds, because while it controls the fans the EC holds thresholds no firmware table has.
def _validate_firmware_cpu_celsius(profile_id, curve, points):
    celsius = curve.get("firmware_cpu_celsius")
    if not isinstance(celsius, dict) or set(celsius) != {"upper", "lower"}:
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_speeds needs firmware_cpu_celsius upper and lower")
    upper, lower = celsius["upper"], celsius["lower"]
    if not all(isinstance(row, list) and len(row) == points for row in (upper, lower)):
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_cpu_celsius lists must match firmware_speeds")
    for row in (upper, lower):
        if not all(type(value) is int and 0 <= value <= _EC_HIGHEST_CELSIUS for value in row) or row != sorted(row):
            raise ValueError(f"{profile_id}: ec_fan_curve firmware_cpu_celsius must rise within 0 to 127")
    if any(low > high for low, high in zip(lower, upper)):
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_cpu_celsius lower must not exceed upper")


# Point counts the EC was seen loading this table at, in power modes that use fewer points. A
# shorter table is the first points of the full one, its last upper threshold the full table's
# last. The full count is listed too; the driver writes back only tables of a listed count.
def _validate_firmware_point_counts(profile_id, curve, points):
    counts = curve.get("firmware_point_counts")
    if (
        not isinstance(counts, list)
        or not all(type(count) is int and 1 <= count <= points for count in counts)
        or counts != sorted(set(counts))
        or points not in counts
    ):
        raise ValueError(f"{profile_id}: ec_fan_curve firmware_point_counts must rise to the firmware_speeds length")


def _firmware_table(profile):
    curve = profile.get("ec_fan_curve") or {}
    speeds = curve.get("firmware_speeds")
    if not speeds:
        return "0, {{0}, {0}}, {{0}, {0}}, 0x0000"
    celsius = curve["firmware_cpu_celsius"]
    counts = sum(1 << count for count in curve["firmware_point_counts"])

    def table(rows):
        return "{" + ", ".join("{" + ", ".join(str(value) for value in row) + "}" for row in rows) + "}"

    rows = table(speeds[fan] for fan in ("fan1", "fan2"))
    thresholds = table(celsius[row] for row in ("upper", "lower"))
    return f"{len(speeds['fan1'])}, {rows}, {thresholds}, 0x{counts:04X}"


# Validate the optional firmware Full Speed declaration: the thermal modes in which the EC runs
# Full Speed, measured on hardware, and the evidence. Without it every mode may be tried.
def _validate_fan_full_speed(profile_id, full_speed):
    if full_speed is None:
        return
    if not isinstance(full_speed, dict) or set(full_speed) != {"thermal_modes", "sources"}:
        raise ValueError(f"{profile_id}: fan_full_speed needs thermal_modes and sources")
    modes = full_speed["thermal_modes"]
    if (
        not isinstance(modes, list)
        or not modes
        or len(set(modes)) != len(modes)
        or not all(mode in _THERMAL_MODE_BITS for mode in modes)
    ):
        raise ValueError(f"{profile_id}: fan_full_speed thermal_modes must name {sorted(_THERMAL_MODE_BITS)}")
    sources = full_speed["sources"]
    if not isinstance(sources, list) or not all(isinstance(item, str) and item for item in sources):
        raise ValueError(f"{profile_id}: fan_full_speed sources must list the evidence")
    if not any(_is_hardware_result(item) for item in sources):
        raise ValueError(f"{profile_id}: fan_full_speed needs a {_HARDWARE_RESULTS_ANCHOR} source")


def _full_speed_mode_mask(profile):
    full_speed = profile.get("fan_full_speed")
    if not full_speed:
        return 0
    mask = 0
    for mode in full_speed["thermal_modes"]:
        mask |= _THERMAL_MODE_BITS[mode]
    return mask


# Reject duplicate/ambiguous identities, retired raw-write keys and invalid sensor scales.
# Non-ACPI profiles are outside this kernel-table generator.
def _validate_profiles(profiles):
    ids = set()
    identities = set()
    pci_owners = {}
    machine_owners = {}
    for profile in profiles:
        if (
            not isinstance(profile, dict)
            or type(profile.get("schema_version")) is not int
            or profile.get("schema_version") != 1
        ):
            raise ValueError("profile schema_version must be 1")
        if profile.get("kind") != "acpi":
            continue
        profile_id, machine_types, bios_families, oem_id, namespace = _validate_identity(profile)
        if profile_id in ids:
            raise ValueError(f"duplicate profile id: {profile_id}")
        ids.add(profile_id)
        for machine in machine_types:
            if machine in machine_owners and machine_owners[machine] != profile["name"]:
                raise ValueError(f"ambiguous machine type: {machine}")
            machine_owners[machine] = profile["name"]
            for bios in bios_families:
                identity = (machine, bios, oem_id)
                if identity in identities:
                    raise ValueError(f"ambiguous firmware identity: {identity}")
                identities.add(identity)
        pci_ids = profile.get("pci_subsystem_ids", [])
        if not isinstance(pci_ids, list) or not all(
            isinstance(value, str) and _PCI_RE.fullmatch(value) for value in pci_ids
        ):
            raise ValueError(f"{profile_id}: invalid Lenovo PCI subsystem IDs")
        for value in pci_ids:
            if value in pci_owners and pci_owners[value] != profile["name"]:
                raise ValueError(f"ambiguous PCI subsystem ID: {value}")
            pci_owners[value] = profile["name"]
        for retired_key in _RETIRED_MMIO_KEYS:
            if retired_key in profile:
                raise ValueError(f"{profile_id}: retired raw-MMIO/write key '{retired_key}' is not allowed")
        _validate_ec_fan_curve(profile_id, profile.get("ec_fan_curve"))
        _validate_cpu_limit_writes(profile_id, profile.get("cpu_limit_writes"))
        _validate_fan_full_speed(profile_id, profile.get("fan_full_speed"))
        sensors = profile.get("native_telemetry")
        if sensors is None:
            continue
        if (
            not isinstance(sensors, list)
            or not all(isinstance(item, dict) for item in sensors)
            or [item.get("field") for item in sensors] != list(_FIELD_ORDER)
        ):
            raise ValueError(f"{profile_id}: native_telemetry must contain {_FIELD_ORDER} in order")
        for sensor in sensors:
            scale = sensor.get("scale")
            if type(scale) is not int or not 1 <= scale <= 1000:
                raise ValueError(f"{profile_id}: invalid sensor scale: {scale}")


# Validate all source profiles, then emit deterministic rows for native telemetry only.
# One row represents each machine-type/BIOS-family pair with its optional EC fan-curve layout.
def render(profiles):
    _validate_profiles(profiles)
    rows = []
    for profile in sorted(profiles, key=lambda item: item.get("id", "")):
        if profile.get("kind") != "acpi" or "native_telemetry" not in profile:
            continue
        profile_id, machine_types, bios_families, oem_id, namespace = _validate_identity(profile)
        fields = ", ".join(json.dumps(namespace + "." + field) for field in _FIELD_ORDER)
        scales = ", ".join(str(sensor["scale"]) for sensor in profile["native_telemetry"])
        curve = profile.get("ec_fan_curve")
        layout = _EC_FAN_CURVE_LAYOUTS[curve["layout"]] if curve else 0
        ram_base = curve["ram_base"] if curve else "0x00000000"
        verified = "true" if curve and curve["verified_writes"] else "false"
        cpu_writes = profile.get("cpu_limit_writes")
        cpu_writes_verified = "true" if cpu_writes and cpu_writes["verified_writes"] else "false"
        full_speed_modes = f"0x{_full_speed_mode_mask(profile):02X}"
        for machine in machine_types:
            for bios in bios_families:
                rows.append(
                    f'    {{"{profile_id}", {json.dumps(profile["name"])}, '
                    f'{json.dumps(oem_id)}, {json.dumps(machine)}, {json.dumps(bios)}, '
                    f'{{{fields}}}, {{{scales}}}, {json.dumps("|".join(profile.get("pci_subsystem_ids", [])))}, '
                    f'{layout}, {ram_base}, {verified}, {full_speed_modes}, {_firmware_table(profile)}, '
                    f'{cpu_writes_verified}}},'
                )
    if not rows:
        raise ValueError("No native telemetry profiles found")
    return (
        """// SPDX-License-Identifier: GPL-2.0-only
// Generated by Scripts/generate_firmware_profiles.py; edit HardwareProfiles instead.
#ifndef ReYogaFirmwareProfiles_hpp
#define ReYogaFirmwareProfiles_hpp

#include <stdint.h>

/* Reviewed model identity, read-only named-field telemetry and an optional EC fan-curve
 * layout. Matching a row never authorizes firmware writes by itself: an EC layout needs
 * ecFanCurveVerified, or the -reyecfan test opt-in, plus the runtime ERAX region check.
 * String storage and this table have static lifetime; consumers borrow them.
 */
struct ReYogaNativeProfile {
    const char *id;             // Stable HardwareProfiles JSON identifier, not a display label.
    const char *name;           // Canonical model name shown after identity matching.
    const char *oemTableID;     // Profile OEM table ID, compared to the DSDT ID after trailing padding is removed.
    const char *machineType;    // Four-character Lenovo machine type.
    const char *biosFamily;     // Four-character BIOS version prefix; not a complete BIOS version.
    const char *fields[4];      // Absolute ACPI paths ordered fan 1, fan 2, CPU, GPU.
    unsigned scales[4];         // Multiply raw fields by these factors to obtain RPM or Celsius.
    const char *pciSubsystemIDs;// Optional model-specific Lenovo IDs (17aa:xxxx), separated by |.
    unsigned ecFanCurveLayout;  // 0 for none, 1 for the Legion Gen 6 EC layout (LegionFan::ECv0).
    uint32_t ecRAMBase;         // Physical base of the DSDT ERAX SystemMemory region.
    bool ecFanCurveVerified;    // EC fan-curve writes confirmed on the target hardware.
    uint8_t fullSpeedModeMask;  // Thermal modes in which firmware runs Full Speed; 0 when not measured.
    uint8_t ecFirmwareSpeedCount;      // Points in ecFirmwareSpeeds; 0 when no firmware table was recorded.
    uint8_t ecFirmwareSpeeds[2][10];   // Firmware EC fan table per fan, 100 RPM units, read before any write.
    uint8_t ecFirmwareCPUCelsius[2][10]; // CPU upper then lower thresholds of that table, Celsius.
    uint16_t ecFirmwarePointCounts;    // Bit N set: the EC loads that table at N points (LegionFan::firmwareTableAt).
    bool cpuLimitWritesVerified;// Gen 7+ WMB3 CPU limit writes confirmed on the target hardware.
};

// fullSpeedModeMask bits, one per Game Zone thermal mode.
enum : uint8_t {
""" + "".join(
            f"    kFullSpeedMode{mode.capitalize()} = 0x{bit:02X},\n" for mode, bit in _THERMAL_MODE_BITS.items()
        )
        + """};

// One deterministic row per reviewed machine-type/BIOS-family pair with native telemetry.
static constexpr ReYogaNativeProfile ReYogaNativeProfiles[] = {
"""
        + "\n".join(rows)
        + """
};

#endif
"""
    )


# Regenerate the checked-in header, or fail --check when its exact bytes are stale.
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    profiles = [
        json.loads(path.read_text(encoding="utf-8")) for path in sorted((ROOT / "HardwareProfiles").glob("*.json"))
    ]
    result = render(profiles)
    if args.check:
        current = OUTPUT.read_text(encoding="utf-8") if OUTPUT.exists() else ""
        if current != result:
            raise SystemExit(
                "ReYogaFirmwareProfiles.hpp is out of date. Run python3 Scripts/generate_firmware_profiles.py"
            )
        print("Firmware profile table is up to date.")
        return
    OUTPUT.write_text(result, encoding="utf-8", newline="\n")
    print(f"Generated {OUTPUT}")


if __name__ == "__main__":
    main()
