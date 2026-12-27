// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 1/7/21.
//  Copyright © 2021 Zhen. All rights reserved.
#ifndef DYVPC_hpp
#define DYVPC_hpp

#include "ReYogaVPC.hpp"

// from linux/drivers/platform/x86/hp-wmi.c
// HP input event GUID and BIOS query GUID from Linux hp-wmi; match _WDG first.
#define INPUT_WMI_EVENT "95f24279-4d7b-4334-9387-accdc67ef61c"
#define BIOS_QUERY_WMI_METHOD "5fb7f034-2c63-45e9-be91-3d44e2c707e4"

// HP wireless radio type byte: Wi-Fi, Bluetooth, WWAN or GPS.
enum hp_wmi_radio {
    HPWMI_WIFI = 0x0,
    HPWMI_BLUETOOTH = 0x1,
    HPWMI_WWAN = 0x2,
    HPWMI_GPS = 0x3,
};

// hpqBEvnt event IDs.
enum hp_wmi_event_ids {
    HPWMI_DOCK_EVENT = 0x01,
    HPWMI_PARK_HDD = 0x02,
    HPWMI_SMART_ADAPTER = 0x03, // _PSR
    HPWMI_BEZEL_BUTTON = 0x04,
    HPWMI_WIRELESS = 0x05, // _L62 / HWWB
    HPWMI_CPU_BATTERY_THROTTLE = 0x06,
    HPWMI_LOCK_SWITCH = 0x07,
    HPWMI_LID_SWITCH = 0x08,
    HPWMI_SCREEN_ROTATION = 0x09,
    HPWMI_COOLSENSE_SYSTEM_MOBILE = 0x0A,
    HPWMI_COOLSENSE_SYSTEM_HOT = 0x0B,
    HPWMI_PROXIMITY_SENSOR = 0x0C,
    HPWMI_BACKLIT_KB_BRIGHTNESS = 0x0D,
    HPWMI_PEAKSHIFT_PERIOD = 0x0F,      // HVWP / _Q20
    HPWMI_BATTERY_CHARGE_PERIOD = 0x10, // HVWP / _Q20
};

// hpqBIntM request: signature 0x55434553; datasize is the payload length in bytes.
struct bios_args {
    UInt32 signature;
    UInt32 command;
    UInt32 commandtype;
    UInt32 datasize;
    UInt8 data[128];
};

// HP BIOS commandtype selectors. Query payload formats are command-specific;
// enum membership alone does not make an operation supported by this firmware.
enum hp_wmi_commandtype {
    HPWMI_DISPLAY_QUERY = 0x01,
    HPWMI_HDDTEMP_QUERY = 0x02,
    HPWMI_ALS_QUERY = 0x03,
    HPWMI_HARDWARE_QUERY = 0x04, // r:WGDS
    HPWMI_WIRELESS_QUERY = 0x05,
    HPWMI_BATTERY_QUERY = 0x07, // r:WGBI, ToInteger (DerefOf (Arg3 [Zero]))
    HPWMI_BIOS_QUERY = 0x09,    // r:GHKS, w:SHKS, Arg3
    HPWMI_FEATURE_QUERY = 0x0b,
    HPWMI_HOTKEY_QUERY = 0x0c,
    HPWMI_FEATURE2_QUERY = 0x0d,
    HPWMI_WIRELESS2_QUERY = 0x1b, // r:WGWS; w:GVWE
    HPWMI_POSTCODEERROR_QUERY = 0x2a,
    HPWMI_THERMAL_POLICY_QUERY = 0x4c,
};

// BIOS command direction: read, write or ODM-specific operation.
enum hp_wmi_command {
    HPWMI_READ = 0x01,  // VRBC
    HPWMI_WRITE = 0x02, // VWBC
    HPWMI_ODM = 0x03,
};

// Hardware-query reply bits used to detect docking and tablet state.
enum hp_wmi_hardware_mask {
    HPWMI_DOCK_MASK = 0x01,
    HPWMI_TABLET_MASK = 0x04,
};

// hpqBDataOut header precedes the variable-length payload.
// sigpass is 0x4C494146 (FAIL) or 0x53534150 (PASS), encoded little-endian.
struct bios_return {
    UInt32 sigpass;
    UInt32 return_code;
};

// Nonzero hpqBDataOut return_code values; zero denotes BIOS command success.
enum hp_return_value {
    HPWMI_RET_WRONG_SIGNATURE = 0x02,
    HPWMI_RET_UNKNOWN_COMMAND = 0x03,
    HPWMI_RET_UNKNOWN_CMDTYPE = 0x04,
    HPWMI_RET_INVALID_PARAMETERS = 0x05,
};

// Wireless2 power byte. BIOS and hardware permission bits must both be set;
// soft permission is separate from the current powered state.
enum hp_wireless2_bits {
    HPWMI_POWER_STATE = 0x01,
    HPWMI_POWER_SOFT = 0x02,
    HPWMI_POWER_BIOS = 0x04,
    HPWMI_POWER_HARD = 0x08,
    HPWMI_POWER_FW_OR_HW = HPWMI_POWER_BIOS | HPWMI_POWER_HARD,
};

// Hardware-blocked includes firmware/BIOS refusal; software block is independent.
#define IS_HWBLOCKED(x) ((x & HPWMI_POWER_FW_OR_HW) != HPWMI_POWER_FW_OR_HW)
#define IS_SWBLOCKED(x) !(x & HPWMI_POWER_SOFT)

/* Legacy HP wireless2 record: radio/bus IDs, little-endian PCI identifiers,
 * rfkill selector and power flags. Unknown bytes remain uninterpreted.
 */
struct bios_rfkill2_device_state {
    UInt8 radio_type;
    UInt8 bus_type;
    UInt16 vendor_id;
    UInt16 product_id;
    UInt16 subsys_vendor_id;
    UInt16 subsys_product_id;
    UInt8 rfkill_id;
    UInt8 power;
    UInt8 unknown[4];
};

/* 7 devices fit into the 128 byte buffer */
#define HPWMI_MAX_RFKILL2_DEVICES 7

// Wireless2 reply header plus bounded device array; unknown/pad bytes are opaque.
struct bios_rfkill2_state {
    UInt8 unknown[7];
    UInt8 count;
    UInt8 pad[8];
    struct bios_rfkill2_device_state device[HPWMI_MAX_RFKILL2_DEVICES];
};

/* HP ACPI-WMI backend. BIOS transport success and return_code acceptance are
 * checked independently; optional MOF sizes diagnose, not authorize, operations.
 */
class DYVPC : public ReYogaVPC {
    typedef ReYogaVPC super;
    OSDeclareDefaultStructors(DYVPC)

private:
    /* Discover HP backend prerequisites without issuing user control writes. */
    bool probeVPC(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Initialize EC/WMI capabilities and publish supported HP state. */
    bool initVPC() APPLE_KEXT_OVERRIDE;

    /* Apply supported HP property requests under the VPC command gate. */
    void setPropertiesGated(OSObject *props) APPLE_KEXT_OVERRIDE;

    /* Refresh HP state for one firmware notify value. */
    void updateVPC(UInt32 event) APPLE_KEXT_OVERRIDE;

    /* Release HP backend initialization state during VPC shutdown. */
    bool exitVPC() APPLE_KEXT_OVERRIDE;

    /* Locate/validate EC access required by this backend. */
    bool initEC();

    /* Select HP WMI personality; successful factory owns the supplied transport. */
    IOService *initWMI(WMI *instance) APPLE_KEXT_OVERRIDE;

    /* Inspect discovered WMI provider for input/BIOS query capabilities. */
    bool examineWMI(IOService *provider) APPLE_KEXT_OVERRIDE;

    bool inputCap{false};

    bool BIOSCap{false};

    OSArray *readCommandDateSize{nullptr};

    OSArray *writeCommandDateSize{nullptr};

    /* Execute hpqBIntM using method ID selected by output size (0..4096 bytes).
     * @param buffer Shared input/output storage, at least max(insize,outsize) bytes.
     * @param insize Input payload bytes, at most 128; outsize excludes reply header.
     * @return true after response type/length and BIOS return_code validation.
     *         Successful writes do not imply independent hardware readback.
     */
    bool WMIQuery(UInt32 query, void *buffer, enum hp_wmi_command command = HPWMI_READ, UInt32 insize = sizeof(UInt32),
                  UInt32 outsize = sizeof(UInt32));

public:
    /* Release retained HP command-size metadata before final base cleanup. */
    void free() APPLE_KEXT_OVERRIDE;

    /* Process ACPI/HP input notifications, forwarding unrelated service messages. */
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;
};
#endif
