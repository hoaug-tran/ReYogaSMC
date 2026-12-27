// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 4/24/21.
//  Copyright © 2021 Zhen. All rights reserved.
#ifndef DYWMI_hpp
#define DYWMI_hpp

#include "ReYogaWMI.hpp"

// HP BIOS numeric-sensor data block and BIOS event method GUIDs; _WDG validates presence.
#define SENSOR_DATA_WMI_ARRAY "8f1f6435-9f42-42c8-badc-0e9424f20c9a"
#define SENSOR_EVENT_WMI_METHOD "2b814318-4be8-4707-9d84-a190a859b5d0"

// Default HP sensor notify value, replaced by discovered event metadata.
#define kIOACPIMessageDYSensor 0xd0

// HP BIOS event severity scale: unknown=0, normal=5, degraded/warning=10.
#define EVENT_SEVERITY_UNKNOWN 0
#define EVENT_SEVERITY_OK 5
#define EVENT_SEVERITY_WARNING 10

/**
 * BIOS Event (index start from 1)
 *
 * 0x1: Name
 * 0x2: Description
 * 0x3: Category
 *   0: Unknown
 *   1: Configuration Change
 *   2: Button Pressed
 *   3: Sensor
 *   4: BIOS Settings
 * 0x4: Severity
 *   0: Unknown
 *   5: OK
 *  10: Degraded/Warning
 *  15: Minor Failure
 *  20: Major Failure
 *  25: Critical Failure
 *  30: Non-recoverable Error
 * 0x5: Status
 *   0: Unknown
 *   1: Other
 *   2: OK
 *   4: Stressed
 *   5: Predictive Failure
 *  10: Stopped
 *  12: Aborted
 */
class DYWMI : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(DYWMI)

private:
    // Stable personality label published in registry and used for provider matching.
    static constexpr const char *feature = "Sensor";
    UInt32 sensorEvent{0xa0};

    /* Validate/decode borrowed HP event package; log firmware severity/status. */
    void processBIOSEvent(OSObject *result);

    // _WDG instance count bounds sensor index queries, not sensor quality.
    UInt8 sensorRange{0};

    /* Query zero-based sensor instance under this service's gate; result receives a
     * caller-owned ACPI object. Fails without querying once the service is stopping. */
    bool getSensorInfo(UInt8 index, OSObject **result);

    /* Apply supported diagnostic sensor properties while commandGate is held. */
    virtual void setPropertiesGated(OSObject *props);

    friend class DYSMC;

    /* Discover HP sensor block instance count and publish personality support. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Fetch _WED only for registered sensor notify value and validate event payload. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known HP sensor GUID to discovered notify byte; return static label. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;

public:
    /* Validate dictionary and serialize mutable sensor properties on commandGate. */
    virtual IOReturn setProperties(OSObject *props) APPLE_KEXT_OVERRIDE;
};
#endif
