//  SPDX-License-Identifier: GPL-2.0-only
//
//  IdeaSMC.hpp
//  ReYogaSMC
//
//  Created by Zhen on 8/25/20.
//  Copyright © 2020 Zhen. All rights reserved.
//

#ifndef IdeaSMC_hpp
#define IdeaSMC_hpp

#include "../WMI/IdeaWMI.hpp"
#include "ReYogaSMC.hpp"

class ReYogaVPC;

class IdeaSMC : public ReYogaSMC {
    typedef ReYogaSMC super;
OSDeclareDefaultStructors(IdeaSMC)

    private :
    /**
     *  WMI device, in place of provider and direct ACPI evaluations
     */
    ReYogaVPC *sensorProvider { nullptr }; // Borrowed IOService provider; outlives stop().
    bool readWMISensor(UInt8 code, UInt32 &value);

    /**
     *  Corresponding sensor index
     */
    enum SensorCode : UInt8 {
        CPUTemperatureMethod = 0xE0,
        GPUTemperatureMethod = 0xE1,
        FanMethodBase = 0xF0
    };
    UInt8 sensorIndex[MAX_SENSOR];

    void addVSMCKey() APPLE_KEXT_OVERRIDE;
    void updateECVendor() APPLE_KEXT_OVERRIDE;

    void getWMISensor(IOService *provider) APPLE_KEXT_OVERRIDE;

public:
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;
    void free() APPLE_KEXT_OVERRIDE;
};

#endif /* IdeaSMC_hpp */
