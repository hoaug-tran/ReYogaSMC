// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 11/4/20.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef ReYogaHIDD_hpp
#define ReYogaHIDD_hpp

#include "ReYogaVPC.hpp"

// from linux/drivers/platform/x86/intel-hid.c
#define HID_EVENT_FILTER_UUID "eeec56b3-4442-408f-a792-4edd4d758054"
// Intel HID DSM revision passed as Arg1; independent of the kext/app version.
#define HIDD_DSM_REVISION 1

// Intel HID DSM function numbers; function zero is support discovery.
// Remaining indices map to legacy direct ACPI names in the table below.
enum intel_hid_dsm_fn_codes {
    INTEL_HID_DSM_FN_INVALID,
    INTEL_HID_DSM_BTNL_FN,
    INTEL_HID_DSM_HDMM_FN,
    INTEL_HID_DSM_HDSM_FN,
    INTEL_HID_DSM_HDEM_FN,
    INTEL_HID_DSM_BTNS_FN,
    INTEL_HID_DSM_BTNE_FN,
    INTEL_HID_DSM_HEBC_V1_FN,
    INTEL_HID_DSM_VGBS_FN,
    INTEL_HID_DSM_HEBC_V2_FN,
    INTEL_HID_DSM_FN_MAX
};

// Fallback direct method names; invalid index has no method. HEBC/HEEC are v1/v2.
static const char *intel_hid_dsm_fn_to_method[INTEL_HID_DSM_FN_MAX] = {NULL,   "BTNL", "HDMM", "HDSM", "HDEM",
                                                                       "BTNS", "BTNE", "HEBC", "VGBS", "HEEC"};

/* Intel HID event/filter backend. fn_mask is discovered DSM support, not
 * authorization for unrelated firmware calls. Wake/stop restore event policy.
 */
class ReYogaHIDD : public ReYogaVPC {
    typedef ReYogaVPC super;
    OSDeclareDefaultStructors(ReYogaHIDD)

    /* Discover DSM support and configure supported HID/button-array events. */
    bool initVPC() APPLE_KEXT_OVERRIDE;

    /* Disable configured HID events before base VPC teardown. */
    bool exitVPC() APPLE_KEXT_OVERRIDE;

    /* Query function zero support buffer and populate fn_mask. */
    bool initDSM();

    // ACPI 6.3, section 9.1.1: function 0 returns a supported-function bit buffer;
    // other functions return firmware-defined objects. uuid is big-endian GUID text;
    // ACPI encodes its first three fields little-endian.
    /* @param index Firmware function number; arg is a borrowed Arg3 package.
     * @param result Optional owned ACPI result; caller releases returned objects.
     * @return ACPI/argument-allocation status, not firmware payload acceptance.
     */
    IOReturn evaluateDSM(UInt32 index, OSObject **result, OSArray *arg = nullptr,
                         const char *uuid = HID_EVENT_FILTER_UUID, UInt32 revision = HIDD_DSM_REVISION);

    /* Use supported DSM function or legacy method fallback; arg < 0 means no
     * integer argument. Require integer result when value is supplied.
     */
    IOReturn evaluateHIDD(intel_hid_dsm_fn_codes index, UInt64 *value, SInt64 arg = -1);

    // Supported DSM functions from function-zero discovery, indexed by function ID.
    UInt64 fn_mask{0};

    // Discovered support for the five-button array or v2 power button.
    UInt64 arrayCap{0};

    /* Discover/enable supported v1 five-button or v2 power-button notifications. */
    void initButtonArray();

public:
    /* Decode Intel HID notify values and dispatch supported key/top-case events. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;

    /* Change HID event/filter policy for registered Off/On power states. */
    IOReturn setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE;
};

#endif
