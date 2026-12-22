//  SPDX-License-Identifier: GPL-2.0-only
//
//  IdeaVPC.hpp
//  ReYogaSMC
//
//  Created by Zhen on 2020/7/11.
//  Copyright © 2020 Zhen. All rights reserved.
//

#ifndef IdeaVPC_hpp
#define IdeaVPC_hpp

#include "ReYogaVPC.hpp"
#include "../FirmwareIdentity.hpp"
#include <pexpert/pexpert.h>

#define BR_POLLING_INTERVAL 2000

// from linux/drivers/platform/x86/ideapad-laptop.c

enum {
    CFG_WIRELESS_COEX_BIT = 0, /* 0 */
    CFG_RESERVED_BIT = 1,      /* 1 */
    CFG_PROCESSOR_BIT = 2,     /* 2 */
    CFG_QUITE_BIT = 3,         /* 3 */
    CFG_TOUCH_BIT = 4,         /* 4 */
    CFG_SUPER_PERF_BIT = 5,    /* 5 */
    CFG_UNDERCLOCK_BIT = 6,    /* 6 */
    CFG_DCR_BIT = 7,           /* 7 */
    CFG_GRAPHICS_3BIT = 8,     /* 8 */
    CFG_HDMI_BIT = 11,
    CFG_ACTIVE_VGA_BIT = 12, /* 12 */
    CFG_EQ_BUTTON_3BIT = 13, /* 13 */
    CFG_BT_BIT = 16,
    CFG_3G_BIT = 17,            /* 17 */
    CFG_WIFI_BIT = 18,          /* 18 */
    CFG_CAMERA_BIT = 19,        /* 19 */
    CFG_USER_BUTTON_3BIT = 20,  /* 20 */
    CFG_COLOR_ENGINE_BIT = 23,  /* 23 */
    CFG_PRODUCT_INFO_2BIT = 24, /* 24 */
    CFG_TOUCHPAD_OSD_BIT = 26,  /* 26 */
    CFG_NUMLK_OSD_BIT = 27,     /* 27 */
    CFG_CAPSLK_OSD_BIT = 28,    /* 28 */
    CFG_MIC_OSD_BIT = 29,       /* 29 */
    CFG_TOUCHPAD_BIT = 30,      /* 30 */
    CFG_CAMERA_OSD_BIT = 31,    /* 31 */
};

enum {
    BM0_CALIBRATION_BIT = 0,      /* 0 */
    BM_STORAGEMODE_SEL_BIT = 1,   /* 1 */
    BM_RAPIDCHARGE_BIT = 2,       /* 2 */
    BM0_BATTERYBAD_BIT = 3,       /* 3 */
    BM1_BATTERYBAD_BIT = 4,       /* 4 */
    BM0_CONSERVATION_BIT = 5,     /* 5 */
    BM1_CONSERVATION_BIT = 6,     /* 6 */
    BM0_ILLEGAL_BIT = 7,          /* 7 */
    BM0_PERF_DEGRADE_BIT = 8,     /* 8 */
    BM0_STORAGEMODE_STA_BIT = 9,  /* 9 */
    BM1_ILLEGAL_BIT = 10,         /* 10 */
    BM0_NORMAL_BIT = 11,          /* 11 */
    BM1_NORMAL_BIT = 12,          /* 12 */
    BM1_PERF_DEGRADE_BIT = 13,    /* 13 */
    BM_BATTERYNUM_BIT = 14,       /* 14 */
    BM_ADAPTER_TYPE_2BIT = 15,    /* 15 */
    BM_RAPIDCHARGE_CAP = 17,      /* 17 */
    BM_SHIPMODE_CAP = 18,         /* 18 */
    BM_ADAPTER_TYPE_CAP = 19,     /* 19 */
    BM1_CALIBRATION_BIT = 20,     /* 20 */
    BM1_STORAGEMODE_STA_BIT = 21, /* 21 */
    BM_SHIPMODE_BIT = 22,         /* 22 */
    BM_CHARGE_THRES_BIT = 23,     /* 23 */
};

static_assert(BM_RAPIDCHARGE_CAP == 17, "GBMD capability bit 17 follows a two-bit adapter field");
static_assert((0x10060020U & (1U << BM_RAPIDCHARGE_CAP)) != 0, "Reviewed Legion GBMD supports rapid charge");

enum {
    BMCMD0_CALIBRATION_END = 0,  /* 0 */
    BMCMD0_CALIBRATION_INIT = 1, /* 1 */
    BMCMD0_CONSERVATION_ON = 3,
    BMCMD0_CONSERVATION_OFF = 5,
    BMCMD0_STORAGEMODE_CLR = 6,   /* 6 */
    BMCMD0_RAPIDCHARGE_ON = 7,    /* 7 */
    BMCMD0_RAPIDCHARGE_OFF = 8,   /* 8 */
    BMCMD_SHIPMODE_ENTER = 9,     /* 9 */
    BMCMD1_CALIBRATION_END = 10,  /* 10 */
    BMCMD1_CALIBRATION_INIT = 11, /* 11 */
    BMCMD1_CONSERVATION_ON = 13,
    BMCMD1_CONSERVATION_OFF = 15,
    BMCMD_SHIPMODE_EXIT = 16, /* 16 */
};

enum {
    HA_ALS_BIT = 0,       /* 0 */
    HA_ALSKBC_BIT = 1,    /* 1 */
    HA_ALSKBC_CAP = 2,    /* 2 */
    HA_ALS_CAP = 3,       /* 3 */
    HA_BACKLIGHT_CAP = 4, /* 4 */
    HA_BACKLIGHT_BIT = 5, /* 5 */
    HA_AOUSB_CAP = 6,     /* 6 */
    HA_AOUSB_BIT = 7,     /* 7 */
    HA_AUTODIS_CAP = 8,   /* 8 */
    HA_FNLOCK_CAP = 9,    /* 9 */
    HA_FNLOCK_BIT = 10,   /* 10 */
    HA_PRIMEKEY_BIT = 11, /* 11 */
    HA_S0IL_CAP = 12,     /* 12 */
    HA_ITS_BIT = 13,      /* 13 */
    HA_AOUSBBAT_CAP = 14, /* 14 */
    HA_AOUSBBAT_BIT = 15, /* 15 */
};

enum {
    HACMD_S0IL_OFF = 0, /* 0 */
    HACMD_S0IL_ON = 1,  /* 1 */
    HACMD_COLOR_ENG_ON = 4,
    HACMD_COLOR_ENG_OFF = 5, /* 5 */
    HACMD_ALS_OFF = 6,       /* 6 */
    HACMD_ALS_ON = 7,        /* 7 */
    HACMD_BACKLIGHT_ON = 8,  /* 8 */
    HACMD_BACKLIGHT_OFF = 9, /* 9 */
    HACMD_AOUSB_ON = 10,     /* 10 */
    HACMD_AOUSB_OFF = 11,    /* 11 */
    HACMD_AUTOKT_ON = 12,    /* 12 */
    HACMD_AUTOKT_OFF = 13,   /* 13 */
    HACMD_FNLOCK_ON = 14,    /* 14 */
    HACMD_FNLOCK_OFF = 15,   /* 15 */
    HACMD_S0IL_ENTER = 16,   /* 16 */
    HACMD_S0IL_EXIT = 17,    /* 17 */
    HACMD_AOUSBBAT_OFF = 18, /* 18 */
    HACMD_AOUSBBAT_ON = 19,  /* 19 */
};

enum {
    VPCCMD_R_VPC1 = 0x10,
    VPCCMD_R_BL_MAX = 0x11,   /* 0x11 */
    VPCCMD_R_BL = 0x12,       /* 0x12 */
    VPCCMD_W_BL = 0x13,       /* 0x13 */
    VPCCMD_R_WIFI = 0x14,     /* 0x14 */
    VPCCMD_W_WIFI = 0x15,     /* 0x15 */
    VPCCMD_R_BT = 0x16,       /* 0x16 */
    VPCCMD_W_BT = 0x17,       /* 0x17 */
    VPCCMD_R_BL_POWER = 0x18, /* 0x18 */
    VPCCMD_R_NOVO = 0x19,     /* 0x19 */
    VPCCMD_R_VPC2 = 0x1A,     /* 0x1A */
    VPCCMD_R_TOUCHPAD = 0x1B, /* 0x1B */
    VPCCMD_W_TOUCHPAD = 0x1C, /* 0x1C */
    VPCCMD_R_CAMERA = 0x1D,   /* 0x1D */
    VPCCMD_W_CAMERA = 0x1E,   /* 0x1E */
    VPCCMD_R_3G = 0x1F,       /* 0x1F */
    VPCCMD_W_3G = 0x20,       /* 0x20 */
    VPCCMD_R_ODD = 0x21,      /* 0x21 */
    VPCCMD_W_FAN = 0x22,      /* 0x22 */
    VPCCMD_R_RF = 0x23,       /* 0x23 */
    VPCCMD_W_RF = 0x24,       /* 0x24 */
    VPCCMD_R_FAN = 0x2B,
    VPCCMD_R_SPECIAL_BUTTONS = 0x31,
    VPCCMD_W_BL_POWER = 0x33,
} VPCCMD;

#define IDEAPAD_EC_TIMEOUT (200) /* in ms */

// KBLC keyboard backlight protocol (from linux/drivers/platform/x86/lenovo/ideapad-laptop.c)
enum {
    KBD_BL_STANDARD = 1,
    KBD_BL_TRISTATE = 2,
    KBD_BL_TRISTATE_AUTO = 3,
    KBD_BL_QUERY_TYPE = 0x1,
    KBD_BL_TRISTATE_TYPE = 0x5,
    KBD_BL_TRISTATE_AUTO_TYPE = 0x7,
    KBD_BL_COMMAND_GET = 0x2,
    KBD_BL_COMMAND_SET = 0x3,
};

class IdeaVPC : public ReYogaVPC {
    typedef ReYogaVPC super;
OSDeclareDefaultStructors(IdeaVPC)

    private :
    /**
     *  Related ACPI methods
     */
    static constexpr const char *getECStatus = "ECAV";
    static constexpr const char *getECStatusLegacy = "OKEC";
    static constexpr const char *getVPCConfig = "_CFG";
    static constexpr const char *getBatteryID = "GBID";
    static constexpr const char *getBatteryInfo = "GSBI";
    static constexpr const char *getBatteryMode = "GBMD";
    static constexpr const char *setBatteryMode = "SBMC";
    static constexpr const char *getKeyboardMode = "HALS";
    static constexpr const char *setKeyboardMode = "SALS";
    static constexpr const char *kbdBacklightControl = "KBLC";
    static constexpr const char *readVPCStatus = "VPCR";
    static constexpr const char *writeVPCStatus = "VPCW";

    bool initVPC() APPLE_KEXT_OVERRIDE;
    void setPropertiesGated(OSObject *props) APPLE_KEXT_OVERRIDE;
    void updateAll() APPLE_KEXT_OVERRIDE;
    void updateVPC(UInt32 event = 0) APPLE_KEXT_OVERRIDE;
    bool exitVPC() APPLE_KEXT_OVERRIDE;

    class IdeaWMIGameZone *wmig{nullptr};
    class IdeaWMIOtherMode *wmio{nullptr};
    class IdeaWMIHotkey *wmih{nullptr};
    IOTimerEventSource *telemetryPoller{nullptr};
    bool telemetryAwake{true};
    bool safeMode{false};
    bool firmwareTrace{false};
    UInt32 firmwareRefreshTraces{0};
    bool bridgeDisabled{false};
    bool detailedTelemetry{false};
    UInt64 sampleSequence{0};
    UInt32 telemetryIntervalMS{500};
    bool legionBridge{false};
    UInt32 legionBridgeVersion{0};
    // Retry PCI matching (~60 s at 500 ms ticks) if dGPU was published late
    UInt32 profileRetriesLeft{120};
    bool powerLimitsSaved{false};
    bool powerLimitsUseNative{false};
    bool powerLimitsGlobal{false};
    bool powerLimitModified[2]{false, false};
    bool powerLimitUsesWMIO[2]{false, false};
    UInt32 originalPowerLimits[2]{0, 0};
    UInt32 powerLimitsProfile{0};
    IOReturn setPowerStateGated(unsigned long state, IOService *device);
    bool restorePowerLimits();
    bool applyFanFullSpeed(bool enable);
    void restoreUserControls() APPLE_KEXT_OVERRIDE;
    void updateTelemetry();
    bool readSMCSensorGated(UInt8 code, UInt32 &value) APPLE_KEXT_OVERRIDE;
    bool evaluateProfileField(unsigned sensorIndex, UInt32 &value);
    void initNativeProfile();
    void initBridge();
    void syncLegionFanCapability();
    void mergeWMIFanCount(IOService *provider);
    const ReYogaNativeProfile *nativeProfile{nullptr};
    void updateFeatureStatus();
    void onBacklightWakeObserved() APPLE_KEXT_OVERRIDE { updateFeatureStatus(); }
    void controlRequest(OSDictionary *request);
    IOReturn setControl(const char *key, OSObject *value);
    IOReturn setPowerState(unsigned long state, IOService *device) APPLE_KEXT_OVERRIDE;

    IOReturn accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;
    IOReturn accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) APPLE_KEXT_OVERRIDE;
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) APPLE_KEXT_OVERRIDE;
    void restorePlatformFans() APPLE_KEXT_OVERRIDE;
    void initPlatformControls() APPLE_KEXT_OVERRIDE;
    void exitPlatformControls() APPLE_KEXT_OVERRIDE;

    /**
     *  Always on USB mode capability, will be update on init
     */
    bool alwaysOnUSBCap{false};
    bool alwaysOnUSBBatCap{false};
    bool alwaysOnUSBMode{false};
    UInt32 alwaysOnUSBState{0};
    UInt8 kbdBacklightType{0};
    bool touchpadCap{false};
    bool touchpadStateKnown{false};
    bool cameraCap{false};
    bool yogaModeWMI{false};
    bool nativePowerLimitActive{false};
    bool nativePowerLimitMask[2]{false, false};
    bool wmiFanManualModified{false};
    UInt8 wmiFanRestoreMask{0};
    bool wmiFanUsesWMIO[2]{false, false};
    bool gzCustomThermalCap{false};
    bool gzSmartFanCap{false};
    bool gzTouchpadCap{false};
    bool muteLEDSupport{false};
    bool micMuteLEDSupport{false};
    bool muteLEDState{false};
    bool muteLEDStateSaved{false};
    bool micMuteLEDState{false};
    bool micMuteLEDStateSaved{false};
    bool yLogoMode{false};
    bool portLightingMode{false};
    IOReturn messageGated(UInt32 type, IOService *provider, void *argument);
    bool setMuteLED(bool muted);
    bool setMicMuteLED(bool muted);

    /**
     *  Saved brightness level
     */
    UInt32 brightnessSaved{0};

    /**
     *  Firmware brightness recovery timer
     */
    IOTimerEventSource *brightnessPoller{nullptr};

    /**
     *  Action for brightness poller
     */
    void brightnessAction(OSObject *owner, IOTimerEventSource *timer);

    /**
     *  Battery conservation mode status
     */
    bool conservationMode{false};

    /**
     *  Prohibit early conservation mode manipulation
     */
    bool conservationModeLock{true};

    /**
     *  Prohibit diirect EC manipulate by default
     */
    bool ECLock{true};

    /**
     *  Fn lock mode capability, will be update on init
     */
    bool FnlockCap{false};

    /**
     *  Rapid charge mode capability, will be update on init
     */
    bool rapidChargeCap{false};

    /**
     *  Rapid charge mode status
     */
    bool rapidChargeMode{false};

    /**
     *  Current TouchPad status
     */
    bool TouchPadEnabledHW{true};

    /**
     *  Initialize VPC EC status
     *
     *  @return true if success
     */
    bool initEC();

    inline bool probeVPC(IOService *provider) APPLE_KEXT_OVERRIDE {
        int bootArgument = 0;
        safeMode = PE_parse_boot_argn("-reysafe", &bootArgument, sizeof(bootArgument));
        firmwareTrace = PE_parse_boot_argn("-reytrace", &bootArgument, sizeof(bootArgument));
        bridgeDisabled = PE_parse_boot_argn("-reynobridge", &bootArgument, sizeof(bootArgument));
        vendorWMISupport = !safeMode && !PE_parse_boot_argn("-reynowmi", &bootArgument, sizeof(bootArgument));
        return true;
    };

    IOService *initWMI(WMI *instance) APPLE_KEXT_OVERRIDE;
    bool examineWMI(IOService *provider) APPLE_KEXT_OVERRIDE;

    /**
     *  Update battery ID
     *
     *  Method(GBID, 0, Serialized) will return a package in following format, while value
     *  with 0xff may be considered invalid. Four groups of 16 bits in ID field are filled
     *  with following values:
     *
     *  BMIL/BMIH Battery Manufacturer
     *  HIDL/HIDH Hardware ID
     *  FMVL/FMVH Firmware Version
     *  DAVL/DAVH ?
     *
     *  Name (BFIF, Package (0x04)
     *  {
     *      Buffer (0x02)
     *      {
     *           0x00, 0x00                                       // Battery 0 Cycle Count
     *      },
     *
     *      Buffer (0x02)
     *      {
     *           0xFF, 0xFF                                       // Battery 1 Cycle Count
     *      },
     *
     *      Buffer (0x08)
     *      {
     *           0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00   // Battery 0 ID
     *      },
     *
     *      Buffer (0x08)
     *      {
     *           0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF   // Battery 1 ID
     *      }
     *  })
     *
     *  @param bat0 Dictionary for Battery 0
     *  @param bat1 Dictionary for Battery 1
     *
     *  @return true if success
     */
    bool updateBatteryID(OSDictionary *bat0, OSDictionary *bat1);

    /**
     *  Extract battery information
     *
     *  @param index Battery index
     *
     *  @return raw battery info
     */
    OSData *extractBatteryInfo(UInt32 index);

    /**
     *  Update battery information
     *
     *  @param bat0 Dictionary for Battery 0
     *  @param bat1 Dictionary for Battery 1
     *
     *  @return true if success
     */
    bool updateBatteryInfo(OSDictionary *bat0, OSDictionary *bat1);

    /**
     *  Update battery capability
     */
    void updateBatteryCapability();

    /**
     *  Update keyboard capability
     */
    void updateKeyboardCapability();
    /**
     *  Update battery conservation mode status
     *
     *  @param logChanges emit change diagnostics when true
     *
     *  @return true if success
     */
    bool updateBattery(bool logChanges = true);

    /**
     *  Update Keyboard status
     *
     *  @param fromKeyboardEvent advance the inferred backlight cycle when true
     *
     *  @return true if success
     */
    bool updateKeyboard(bool fromKeyboardEvent = false);

    inline bool updateBacklight(bool fromKeyboardEvent = false) APPLE_KEXT_OVERRIDE { return updateKeyboard(fromKeyboardEvent); };
    bool setBacklight(UInt32 level) APPLE_KEXT_OVERRIDE;

    inline bool updateFnLock(bool fromKeyboardEvent = false) APPLE_KEXT_OVERRIDE { return updateKeyboard(fromKeyboardEvent); };
    bool setFnLock(bool enable) APPLE_KEXT_OVERRIDE;

    /**
     *  Toggle always on USB mode
     *
     *  @return true if success
     */
    bool toggleAlwaysOnUSB();
    bool setAlwaysOnUSBState(UInt32 state);
    bool setLightingControl(bool enable, bool (IdeaWMIGameZone::*setter)(bool), bool (IdeaWMIGameZone::*getter)(bool *), bool &mode, const char *property);
    bool setYLogo(bool enable);
    bool setPortLighting(bool enable);
    bool toggleBatteryMode(bool &current, bool &other, bool (IdeaVPC::*disableOther)(),
                           UInt32 defaultOn, UInt32 defaultOff, const char *acpiOn, const char *acpiOff,
                           const char *prompt, bool emitBatteryNotification);

    /**
     *  Toggle battery conservation mode
     *
     *  @return true if success
     */
    bool toggleConservation();

    /**
     *  Toggle rapid charge mode
     *
     *  @return true if success
     */
    bool toggleRapidCharge();

    /**
     *  Read EC data
     *
     *  @param cmd see VPCCMD
     *  @param result EC read result
     *  @param retries number of retries when reading, timeout after 5 retires or IDEAPAD_EC_TIMEOUT
     *
     *  @return true if success
     */
    bool read_ec_data(UInt32 cmd, UInt32 *result, UInt32 *retries);

    /**
     *  Write EC data
     *
     *  @param cmd see VPCCMD
     *  @param value EC write value
     *  @param retries number of retries when writing, timeout after 5 retires or IDEAPAD_EC_TIMEOUT
     *
     *  @return true if success
     */
    bool write_ec_data(UInt32 cmd, UInt32 value, UInt32 *retries);

    /**
     *  Write EC data
     *
     *  @param cmd 0 for value, 1 for VMCCMD
     *  @param data EC value or VMCCMD
     *
     *  @return true if success
     */
    bool method_vpcw(UInt32 cmd, UInt32 data);

    /**
     *  Read EC data
     *
     *  @param cmd 1 for status, 0 for value
     *  @param result write status (0) or EC value
     *
     *  @return true if success
     */
    bool method_vpcr(UInt32 cmd, UInt32 *result);

    /**
     *  Adapter status
     */
    bool adapterConnected{false};

    /**
     *  Toggle battery conservation mode
     *
     *  @return true if changed
     */
    bool isPowerChanged();

public:
    bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
    IOReturn message(UInt32 type, IOService *provider, void *argument) APPLE_KEXT_OVERRIDE;
};

#endif /* IdeaVPC_hpp */
