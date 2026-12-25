//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 8/30/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ThinkSMC_hpp
#define ThinkSMC_hpp

#include "ReYogaSMC.hpp"

class ReYogaVPC;

/* ThinkPad VirtualSMC adapter for reviewed temperature methods and gated fan
 * telemetry. dualFan records discovered support, never write authorization.
 */
class ThinkSMC : public ReYogaSMC {
    typedef ReYogaSMC super;
    OSDeclareDefaultStructors(ThinkSMC)

private:
    /* Register supported ThinkPad temperature/fan keys within MAX_SENSOR. */
    void addVSMCKey() APPLE_KEXT_OVERRIDE;

    /* Refresh EC/provider readings into atomic SMC caches, preserving invalid states. */
    void updateECVendor() APPLE_KEXT_OVERRIDE;

    bool dualFan{false};

    // Borrowed IOService provider used for gated fan reads; no independent EC owner.
    ReYogaVPC *sensorProvider{nullptr};

    /* Resolve matching VPC provider and discovered fan count for read-only telemetry. */
    void getWMISensor(IOService *provider) APPLE_KEXT_OVERRIDE;
};

#endif
