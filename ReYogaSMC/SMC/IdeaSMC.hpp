//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 8/25/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef IdeaSMC_hpp
#define IdeaSMC_hpp

#include "../WMI/IdeaWMI.hpp"
#include "ReYogaSMC.hpp"

class ReYogaVPC;

/* Lenovo VirtualSMC adapter. Borrow VPC's gated telemetry rather than duplicating
 * firmware transport; atomic sample caches are owned by the SMC service.
 */
class IdeaSMC : public ReYogaSMC {
    typedef ReYogaSMC super;
    OSDeclareDefaultStructors(IdeaSMC)

private:
    ReYogaVPC *sensorProvider{nullptr}; // Borrowed IOService provider; outlives stop().

    /* Read a synthetic/provider sensor code into value; false leaves no valid sample. */
    bool readWMISensor(UInt8 code, UInt32 &value);

    // Internal cache selectors, not ACPI commands: E0/E1 CPU/GPU C, F0+fan RPM.
    enum SensorCode : UInt8 {
        CPUTemperatureMethod = 0xE0,
        GPUTemperatureMethod = 0xE1,
        FanMethodBase = 0xF0
    };

    // Per-cache selector; only entries below sensorCount are initialized/consumed.
    UInt8 sensorIndex[MAX_SENSOR];

    /* Publish discovered bounded fan/temperature keys and optional conservation key. */
    void addVSMCKey() APPLE_KEXT_OVERRIDE;

    /* Refresh provider samples into atomics; unavailable samples become unreadable. */
    void updateECVendor() APPLE_KEXT_OVERRIDE;

    /* Borrow matching ReYogaVPC provider for subsequent gated sample requests. */
    void getWMISensor(IOService *provider) APPLE_KEXT_OVERRIDE;

public:
    /* Stop polling and clear borrowed provider before base teardown. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Clear remaining borrowed provider state; base owns sensor/plugin resources. */
    void free() APPLE_KEXT_OVERRIDE;
};

#endif
