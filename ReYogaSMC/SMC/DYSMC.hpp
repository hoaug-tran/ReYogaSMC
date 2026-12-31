// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 4/28/21.
//  Copyright © 2021 Zhen. All rights reserved.
#ifndef DYSMC_hpp
#define DYSMC_hpp

#include "DYWMI.hpp"
#include "ReYogaSMC.hpp"

// HP/CIM sensor type IDs: temperature=2, airflow=12 (RPM in supported schema).
#define SENSOR_TYPE_TEMPERATURE 2
#define SENSOR_TYPE_AIR_FLOW 12

/**
 * BIOS Numeric Sensor (index start from 1)
 *
 * 0x1: Name
 * 0x2: Description
 * 0x3: SensorType
 *   0: Unknown
 *   1: Other
 *   2: Temperature
 *   5: Tachometer
 *  11: Presence
 *  12: Air Flow
 * 0x4: OtherSensorType
 * 0x5: OperationalStatus
 *   0: Unknown
 *   1: Other
 *   2: OK
 *   3: Degraded
 *   5: Predictive Failure
 *   6: Error
 *  10: Stopped
 *  12: No Contact
 * 0x6: Size
 * 0x7: PossibleStates[Size]
 * 0x8: CurrentState
 *
 * 0x9: BaseUnits
 *   1: Other
 *   2: Degrees C
 *  19: RPM
 * 0xa: UnitModifier (sint32)
 * 0xb: CurrentReading
 * 0xc: RateUnits
 *   0: None
 *   1: Per Microsecond
 *   2: Per Millisecond
 *   3: Per Second
 *   4: Per Minute
 *   5: Per Hour
 *   6: Per Day
 *   7: Per Week
 *   8: Per Month
 *   9: Per Year
 */
class DYSMC : public ReYogaSMC {
    typedef ReYogaSMC super;
    OSDeclareDefaultStructors(DYSMC)

private:
    // Retained discovered HP sensor personality; released during stop/free.
    DYWMI *wmis{nullptr};

    // Cache slot to HP WMI instance/type/key mapping; only sensorCount slots active.
    UInt8 sensorIndex[MAX_SENSOR]{};
    UInt32 sensorType[MAX_SENSOR]{};
    const char *sensorLabel[MAX_SENSOR]{}; // Static preset label matched at discovery.
    SMC_KEY fanKeys[MAX_SENSOR]{};

    /* Register named HP airflow sensor as bounded indexed fan key; fan is zero-based. */
    bool addTachometerKey(OSString *name, UInt8 fan);

    /* Match HP sensor label to supported SMC temperature key; no guessed key fallback. */
    bool addTemperatureKey(OSString *name);

    /* Discover validated HP numeric sensor schema and create matching SMC caches. */
    void addVSMCKey() APPLE_KEXT_OVERRIDE;

    /* Decode unit modifier/status per sample; expose milli-Celsius or RPM atomics. */
    void updateECVendor() APPLE_KEXT_OVERRIDE;

    /* Retain compatible HP sensor provider for polling lifetime. */
    void getWMISensor(IOService *provider) APPLE_KEXT_OVERRIDE;

public:
    /* End polling before releasing retained WMI sensor provider. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Release any remaining retained sensor provider after partial start failure. */
    void free() APPLE_KEXT_OVERRIDE;
};

#endif
