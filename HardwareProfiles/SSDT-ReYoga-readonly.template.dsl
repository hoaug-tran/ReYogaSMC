// SPDX-License-Identifier: GPL-2.0-only
// Reviewed named-field telemetry bridge. No raw offsets or firmware writes.
// Profile: {{profile_name}}
DefinitionBlock ("", "SSDT", 2, "REYOGA", "RYLG", 0x00000001)
{
    // External declarations bind only reviewed existing EC fields; no new OperationRegion is defined.
    External ({{ec_path}}, DeviceObj)
    External ({{ec_path}}.FANS, FieldUnitObj)
    External ({{ec_path}}.FA2S, FieldUnitObj)
    External ({{ec_path}}.CPUT, FieldUnitObj)
    External ({{ec_path}}.GPUT, FieldUnitObj)
    External ({{ec_path}}.{{lighting_owner_field}}, FieldUnitObj)
    Scope ({{ec_path}})
    {
        // Return the raw firmware lighting-owner field; this method never changes ownership.
        Method (RYLO, 0, Serialized) { Return ({{lighting_owner_field}}) }
        // Battery mapping schema version; masks/commands below are profile data, not executable setters.
        Method (RYBV, 0, Serialized) { Return ({{battery_mapping_version}}) }
        // Conservation-state mask for the firmware GBMD result.
        Method (RYCM, 0, Serialized) { Return ({{battery_conservation_mask}}) }
        // Rapid-charge-state mask for the firmware GBMD result.
        Method (RYRM, 0, Serialized) { Return ({{battery_rapidcharge_mask}}) }
        // Conservation support mask in the firmware battery capability result.
        Method (RYQC, 0, Serialized) { Return ({{battery_conservation_capability_mask}}) }
        // Rapid-charge support mask in the firmware battery capability result.
        Method (RYQR, 0, Serialized) { Return ({{battery_rapidcharge_capability_mask}}) }
        // Reviewed SBMC conservation-enable command; exported as metadata only.
        Method (RYCO, 0, Serialized) { Return ({{battery_conservation_on}}) }
        // Reviewed SBMC conservation-disable command; exported as metadata only.
        Method (RYCF, 0, Serialized) { Return ({{battery_conservation_off}}) }
        // Reviewed SBMC rapid-charge-enable command; exported as metadata only.
        Method (RYRO, 0, Serialized) { Return ({{battery_rapidcharge_on}}) }
        // Reviewed SBMC rapid-charge-disable command; exported as metadata only.
        Method (RYRF, 0, Serialized) { Return ({{battery_rapidcharge_off}}) }
        // Exact read-only named-field bridge-v1 identifier accepted by the driver (0x52590101).
        Method (RYID, 0, Serialized) { Return (0x52590101) }
        // Stable profile ID used to reject a bridge that conflicts with independently collected identity.
        Method (RYPN, 0, Serialized) { Return ("{{id}}") }
        // Canonical model display name; not sufficient evidence for model-specific access.
        Method (RYNM, 0, Serialized) { Return ("{{profile_name}}") }
        // Fan 1 RPM: scale the reviewed FANS field by the profile multiplier.
        Method (RYF0, 0, Serialized) { Return (FANS * {{rpm_scale}}) }
        // Fan 2 RPM: scale the reviewed FA2S field by the profile multiplier.
        Method (RYF1, 0, Serialized) { Return (FA2S * {{rpm_scale}}) }
        // CPU temperature in Celsius from the reviewed CPUT field.
        Method (RYT0, 0, Serialized) { Return (CPUT) }
        // GPU temperature in Celsius from the reviewed GPUT field.
        Method (RYT1, 0, Serialized) { Return (GPUT) }
    }
}
