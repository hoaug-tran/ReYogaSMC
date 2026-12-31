//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/6/23.
//  Copyright © 2020 Zhen. All rights reserved.
#ifndef IdeaWMI_hpp
#define IdeaWMI_hpp

#include <stdatomic.h>
#include "ReYogaWMI.hpp"
#include "../Platform/LegionCustomLimits.hpp"

// Battery string-block instance indices: manufacturer, hardware ID, manufacture
// date for batteries 0 then 1. These are indices, not battery command selectors.
#define WBAT_BAT0_BatMaker 0
#define WBAT_BAT0_HwId 1
#define WBAT_BAT0_MfgDate 2
#define WBAT_BAT1_BatMaker 3
#define WBAT_BAT1_HwId 4
#define WBAT_BAT1_MfgDate 5

/* Lenovo _WDG GUID vocabulary. BAT_INFO is battery text; GSENSOR is posture
 * data/event (EXT is the alternate interface); PAPER_LOOKING and SUPER_RES are
 * display events. GAME_ZONE selects legacy gaming queries/events. LENOVO_FAN,
 * CPU/GPU, LIGHTING and OTHER_MODE are separate transports, not aliases.
 * CAPDATA00/01 and FAN_TEST describe attribute support/ranges; FAN_TABLE is
 * operating-point data, never a physical fan count. SUPER_HOTKEY/FN_KEYS carry
 * input/LED policy. All capabilities require discovered GUIDs and valid replies.
 * Interface semantics follow existing Lenovo firmware/LenovoLegionToolkit paths;
 * presence alone never grants model-wide writes.
 */
// Battery identity/date string data block.
#define BAT_INFO_WMI_STRING "c3a03776-51ac-49aa-ad0f-f2f7d62c3f3c"
// Legacy Yoga posture/axis query interface.
#define GSENSOR_DATA_WMI_METHOD "09b0ee6e-c3fd-4243-8da1-7911ff80bb8c"
// Legacy Yoga posture-change event.
#define GSENSOR_WMI_EVENT "06129d99-6083-4164-81ad-f092f9d773a6"
// Alternate Yoga posture/axis query interface.
#define GSENSOR_DATA_WMI_METHOD_EXT "abbc0f6f-8ea1-11d1-00a0-c90629100000"
// Alternate Yoga posture-change event.
#define GSENSOR_WMI_EVENT_EXT "abbc0f72-8ea1-11d1-00a0-c90629100000"
// Paper-display state event.
#define PAPER_LOOKING_WMI_EVENT "56322276-8493-4ce8-a783-98c991274f5e"
// Legacy GameZone query/set method interface.
#define GAME_ZONE_DATA_WMI_METHOD "887b54e3-dddc-4b2c-8b88-68a26a8835d0"
// GameZone temperature notification.
#define GAME_ZONE_TEMP_WMI_EVENT "bfd42481-aee3-4501-a107-afb68425c5f8"
// GameZone overclock-policy notification; no write authorization.
#define GAME_ZONE_OC_WMI_EVENT "d062906b-12d4-4510-999d-4831ee80e985"
// GameZone GPU state notification.
#define GAME_ZONE_GPU_WMI_EVENT "bfd42481-aee3-4502-a107-afb68425c5f8"
// GameZone fan state notification.
#define GAME_ZONE_FAN_WMI_EVENT "bc72a435-e8c1-4275-b3e2-d8b8074aba59"
// GameZone key notification.
#define GAME_ZONE_KEY_WMI_EVENT "10afc6d9-ea8b-4590-a2e7-1cd3c84bb4b1"
// Separate fan RPM/temperature method interface.
#define LENOVO_FAN_METHOD "92549549-4bde-4f06-ac04-ce8bf898dbaa"
// Fan operating-point table; instances are not physical fans.
#define LENOVO_FAN_TABLE_DATA "87fb2a6d-d802-48e7-9208-4576c5f5c8d8"
// CPU power-limit range/query/set interface.
#define LENOVO_CPU_METHOD "14afd777-106f-4c9b-b334-d388dc7809be"
// GPU method interface retained for descriptor recognition.
#define LENOVO_GPU_METHOD "da7547f1-824d-405f-be79-d9903e29ced7"
// Lighting data descriptor, separate from state method interface.
#define LENOVO_LIGHTING_DATA "4dd5bd84-15a9-47e2-ad65-cc61a5c62fd0"
// Component lighting state query/set method interface.
#define LENOVO_LIGHTING_METHOD "8c5b9127-ecd4-4657-980f-851019f99ca5"
// Packed attribute-based OtherMode query/set interface.
#define LENOVO_OTHER_MODE_METHOD "dc2a8805-3a8c-41ba-a6f7-092e0089cd3b"
// Attribute support-bit records.
#define LENOVO_CAPDATA00_DATA "362a3afe-3d96-4665-8530-96dad5bb300e"
// Attribute default/step/min/max capability records.
#define LENOVO_CAPDATA01_DATA "7a8f5407-cb67-4d6e-b547-39b3be018154"
// Fan attribute/test ranges, not physical fan enumeration.
#define LENOVO_FAN_TEST_DATA "b642801b-3d21-45de-90ae-6e86f164fb21"
// Super Hotkey support/version and LED method interface.
#define LENOVO_SUPER_HOTKEY_METHOD "ce6c0974-0407-4f50-88ba-4fc3b6559ad8"
// Super Hotkey key-event payload interface.
#define LENOVO_FN_KEYS_WMI_EVENT "8fc0de0c-b4e4-43fd-b0f3-8871711c1294"
// Smart-fan policy change notification.
#define GAME_ZONE_SMART_FAN_EVENT "d320289e-8fea-41e0-86f9-611d83151b5f"
// Thermal mode change notification.
#define GAME_ZONE_THERMAL_EVENT "d320289e-8fea-41e0-86f9-911d83151b5f"
// Charge-policy change notification.
#define GAME_ZONE_CHARGE_EVENT "d320289e-8fea-41e0-86f9-711d83151b5f"
// Super Resolution query/capability/start/stop interface.
#define SUPER_RES_DATA_WMI_METHOD "77e614ed-f19e-46d6-a613-a8669fee1ff0"
// Super Resolution state notification.
#define SUPER_RES_WMI_EVENT "95d1df76-d6c0-4e16-9193-7b2a849f3df2"

/* GameZone method IDs. GET/CAP query integer state/support; SET transports a
 * UInt32 argument. Fan values are RPM, temperature values Celsius; thermal mode
 * codes remain firmware values. Legacy OC/water-cooling selectors are retained
 * vocabulary, not blanket authorization to issue those operations.
 */
enum {
    GAME_ZONE_WMI_GET_TMP_IR = 0x01,
    GAME_ZONE_WMI_GET_THERMAL_TABLE = 0x02,
    GAME_ZONE_WMI_SET_THERMAL_TABLE = 0x03,
    GAME_ZONE_WMI_CAP_GPU_OC = 0x04,
    GAME_ZONE_WMI_GET_GPU_GPS = 0x05,
    GAME_ZONE_WMI_SET_GPU_GPS = 0x06,
    GAME_ZONE_WMI_GET_FAN_NUM = 0x07,
    GAME_ZONE_WMI_GET_FAN_ONE = 0x08,
    GAME_ZONE_WMI_GET_FAN_TWO = 0x09,
    GAME_ZONE_WMI_GET_FAN_MAX = 0x0A,
    GAME_ZONE_WMI_GET_VERSION = 0x0B,
    GAME_ZONE_WMI_CAP_FAN_COOLING = 0x0C,
    GAME_ZONE_WMI_SET_FAN_COOLING = 0x0D,
    GAME_ZONE_WMI_CAP_CPU_OC = 0x0E,
    GAME_ZONE_WMI_CAP_BIOS_OC = 0x0F,
    GAME_ZONE_WMI_SET_BIOS_OC = 0x10,
    GAME_ZONE_WMI_GET_TMP_TRIGGER = 0x11,
    GAME_ZONE_WMI_GET_TMP_CPU = 0x12,
    GAME_ZONE_WMI_GET_TMP_GPU = 0x13,
    GAME_ZONE_WMI_GET_FAN_STA = 0x14,
    GAME_ZONE_WMI_CAP_WIN_KEY = 0x15,
    GAME_ZONE_WMI_SET_WIN_KEY = 0x16,
    GAME_ZONE_WMI_GET_WIN_KEY = 0x17,
    GAME_ZONE_WMI_CAP_TOUCHPAD = 0x18,
    GAME_ZONE_WMI_SET_TOUCHPAD = 0x19,
    GAME_ZONE_WMI_GET_TOUCHPAD = 0x1A,
    GAME_ZONE_WMI_GET_GPU_NORM_MAX = 0x1B,
    GAME_ZONE_WMI_GET_GPU_OC_MAX = 0x1C,
    GAME_ZONE_WMI_GET_GPU_OC_TYPE = 0x1D,
    GAME_ZONE_WMI_CAP_KEYBOARD = 0x1E,
    GAME_ZONE_WMI_CAP_MEM_OC_INFO = 0x1F,
    GAME_ZONE_WMI_CAP_WATER_COOLING = 0x20,
    GAME_ZONE_WMI_SET_WATER_COOLING = 0x21,
    GAME_ZONE_WMI_GET_WATER_COOLING = 0x22,
    GAME_ZONE_WMI_CAP_LIGHTING = 0x23,
    GAME_ZONE_WMI_SET_LIGHTING = 0x24,
    GAME_ZONE_WMI_GET_LIGHTING = 0x25,
    GAME_ZONE_WMI_GET_MARCOKEY_CODE = 0x26,
    GAME_ZONE_WMI_GET_MARCOKEY_CNT = 0x27,
    GAME_ZONE_WMI_CAP_GSYNC = 0x28,
    GAME_ZONE_WMI_GET_GSYNC = 0x29,
    GAME_ZONE_WMI_SET_GSYNC = 0x2A,
    GAME_ZONE_WMI_CAP_SMARTFAN = 0x2B,
    GAME_ZONE_WMI_SET_SMARTFAN_MODE = 0x2C,
    GAME_ZONE_WMI_GET_SMARTFAN_MODE = 0x2D,
    GAME_ZONE_WMI_GET_SMARTFAN_STA = 0x2E,
    GAME_ZONE_WMI_GET_CHARGE_MODE = 0x2F,
    GAME_ZONE_WMI_CAP_OVER_DRIVE = 0x31,
    GAME_ZONE_WMI_GET_OVER_DRIVE = 0x32,
    GAME_ZONE_WMI_SET_OVER_DRIVE = 0x33,
    GAME_ZONE_WMI_SET_LIGHT_CTL = 0x34,
    GAME_ZONE_WMI_SET_DDS_CTL = 0x35,
    GAME_ZONE_WMI_RET_OC_VAL = 0x36,
    GAME_ZONE_WMI_GET_THERMAL_MODE = 0x37,
    // AI Engine sub-mode of Balanced: 0 is off; firmware applies other values only in Balanced and
    // clears them when the thermal mode changes.
    GAME_ZONE_WMI_SET_INTELLIGENT_SUB_MODE = 0x39,
    GAME_ZONE_WMI_GET_INTELLIGENT_SUB_MODE = 0x3A,
    // Number of AI Engine sub-modes; firmware without the AI Engine does not implement it.
    GAME_ZONE_WMI_GET_LEARNING_PROFILE_COUNT = 0x3D,
    // IsACFitForOC: 1 when a full-power adapter is connected (GKCN returns ACTY() == 1).
    GAME_ZONE_WMI_GET_AC_FIT_FOR_OC = 0x3E
};

// Game Zone Smart Fan thermal modes (GetSmartFanMode). Other Mode attribute IDs use the same values
// as their mode byte. Balanced is the only mode that applies AI Engine sub-modes.
static constexpr UInt32 kGameZoneThermalModeQuiet = 1;
static constexpr UInt32 kGameZoneThermalModeBalanced = 2;
static constexpr UInt32 kGameZoneThermalModePerformance = 3;
static constexpr UInt32 kGameZoneThermalModeExtreme = 0xE0;
static constexpr UInt32 kGameZoneThermalModeCustom = 0xFF;

// CPU power limits, in watts. IdeaVPC indexes them 0 = boost, 1 = sustained. CapData01 names them by
// feature ID; the legacy CPU method (LENOVO_CPU_METHOD, WMB3) by getter and setter method IDs. GKCN
// WMB3 passes the setter value to ALIB function 0x0C as parameter 7 (boost) or 5 (sustained), in mW.
static constexpr UInt8 kOtherModeFeatureCPUBoost = 0x01;
static constexpr UInt8 kOtherModeFeatureCPUSustained = 0x02;
static constexpr unsigned kOtherModeCPUFeatureCount = 6; // Highest CPU feature ID read, for the per-feature caches.
static constexpr UInt32 kCPUMethodGetBoost = 3;
static constexpr UInt32 kCPUMethodSetBoost = 4;
static constexpr UInt32 kCPUMethodGetSustained = 5;
static constexpr UInt32 kCPUMethodSetSustained = 6;

static constexpr UInt8 otherModeCPUPowerFeature(unsigned limit) {
    return limit == 0 ? kOtherModeFeatureCPUBoost : kOtherModeFeatureCPUSustained;
}

static constexpr UInt32 cpuPowerGetter(unsigned limit) {
    return limit == 0 ? kCPUMethodGetBoost : kCPUMethodGetSustained;
}

static constexpr UInt32 cpuPowerSetter(unsigned limit) {
    return limit == 0 ? kCPUMethodSetBoost : kCPUMethodSetSustained;
}
// The AI Engine sub-mode Lenovo software selects to turn the AI Engine on; others are workload tiers.
static constexpr UInt32 kGameZoneAIEngineOn = 1;

// Yoga sensor query IDs: posture then three axes and firmware angle fields.
// Axis/angle values retain firmware representation; no universal unit assumed.
enum {
    GSENSOR_DATA_WMI_UASGE_MODE = 1,
    GSENSOR_DATA_WMI_AXIS_X = 2,
    GSENSOR_DATA_WMI_AXIS_Y = 3,
    GSENSOR_DATA_WMI_AXIS_Z = 4,
    GSENSOR_DATA_WMI_ANGLE_4 = 5,
    GSENSOR_DATA_WMI_ANGLE_5 = 6,
    GSENSOR_DATA_WMI_ANGLE_6 = 7
};

// Stable Lenovo posture codes; angle annotations are historical observations,
// not a geometry-only classifier or proof of keyboard-disable capability.
enum {
    kYogaMode_laptop = 1, // 0-90 degree
    kYogaMode_tablet = 2, // 0/360 degree
    kYogaMode_stand = 3,  // 180-360 degree, ∠ , screen face up
    kYogaMode_tent = 4    // 180-360 degree, ∧ , screen upside down, trigger rotation?
} kYogaMode;

// Super Resolution method IDs: value, start, stop and capability; reserved
// selectors have no established operational contract and must not be inferred.
enum {
    SUPER_RES_DATA_WMI_VALUE = 1,
    SUPER_RES_DATA_WMI_START = 2,
    SUPER_RES_DATA_WMI_STOP = 3,
    SUPER_RES_DATA_WMI_CAP = 4,
    SUPER_RES_DATA_WMI_RESERVED1 = 5,
    SUPER_RES_DATA_WMI_RESERVED2 = 6
};

/* Yoga posture personality; legacy and extended GUID pairs are distinct paths. */
class IdeaWMIYoga : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIYoga)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Yoga Mode Control";
    UInt32 YogaEvent{0xd0};
    bool extension{false};
    int YogaMode{kYogaMode_laptop};
    // Sleep enabled the top case in a tablet-like posture; wake disables it again if the posture holds.
    bool topCaseEnabledForSleep{false};

    /* Read posture and update shared top-case/event state from valid mode only; false when no valid
     * posture was read.
     */
    bool updateYogaMode();
    /* Sleep and wake top-case handling; runs on commandGate, where posture events update YogaMode. */
    void setPowerStateGated(unsigned long powerStateOrdinal);

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Decode registered notify value; fetch/validate firmware event data before use. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known GUID to discovered notify byte; return borrowed feature label or null. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;

public:
    /* Disable posture notification policy before inherited service teardown. */
    void stop(IOService *provider) APPLE_KEXT_OVERRIDE;

    /* Update posture notification policy on registered Off/On power transitions. */
    IOReturn setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE;
};

/* Paper-display event personality; reports registered firmware events. */
class IdeaWMIPaper : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIPaper)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Paper Display";
    UInt32 paperEvent{0x80};

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Decode registered notify value; fetch/validate firmware event data before use. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known GUID to discovered notify byte; return borrowed feature label or null. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;
};

/* Super Resolution personality; serializes supported property operations. */
class IdeaWMISuperRes : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMISuperRes)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Super Resolution";
    UInt32 SREvent{0xd0};

    /* Apply supported Super Resolution properties while commandGate serializes state. */
    virtual IOReturn setPropertiesGated(OSObject *props);

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Decode registered notify value; fetch/validate firmware event data before use. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known GUID to discovered notify byte; return borrowed feature label or null. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;

public:
    /* Validate dictionary and enter gate before display firmware control. */
    virtual IOReturn setProperties(OSObject *props) APPLE_KEXT_OVERRIDE;
};

/* Read-only Lenovo battery string personality; no battery-policy ownership. */
class IdeaWMIBattery : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIBattery)

    /* Read indexed manufacturer/hardware/date strings into borrowed battery array. */
    bool getBatteryInfo(UInt32 index, OSArray *bat);

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;
};

/* Parsed capability record for one packed attribute ID: support flags, default,
 * step and inclusive min/max in that attribute's units (RPM or watts here).
 */
struct LenovoCapData01 {
    UInt32 id{0};
    UInt32 supported{0};
    UInt32 defaultValue{0};
    UInt32 step{0};
    UInt32 minValue{0};
    UInt32 maxValue{0};
};

// Validated inclusive RPM bounds; valid=false means no usable firmware range.
struct LenovoFanRange {
    UInt32 minRPM{0};
    UInt32 maxRPM{0};
    bool valid{false};
};

/* Per-limit discovery cache. cdModeId identifies capability data mode;
 * cvModeId identifies readable current-value mode. Neither implies writability.
 */
struct LenovoOtherModePowerCache {
    bool probed{false};
    bool hasCapData{false};
    bool cvModeFound{false};
    // The driver wrote a value through cvModeId, which must not move while it may need restoring.
    bool valueWritten{false};
    UInt8 failedProbes{0};
    UInt8 cdModeId{0};
    UInt8 cvModeId{0};
    LenovoCapData01 cap{};
};

/* Per-transport bounded discovery/readback cache for two fans and CPU/GPU.
 * State bytes memoize support probes; targets record successful requested RPM,
 * not an independently measured fan speed. Keep distinct providers' caches separate.
 */
struct LenovoOtherModeCache {
    bool fansProbed{false};
    bool fanRangesProbed{false};
    UInt32 fanAttrs[2]{0, 0};
    UInt32 fanTargetRPM[2]{0, 0};
    UInt8 fanTargetSupport[2]{0, 0};
    LenovoFanRange fanRanges[2]{};
    UInt8 cpuTempState{0};
    UInt8 gpuTempState{0};
    UInt8 fullSpeedState{0};
    LenovoOtherModePowerCache powerCache[kOtherModeCPUFeatureCount]{};
};

namespace LegionFan {
struct LevelTable;
}

/* Legacy GameZone plus separately discovered Lenovo fan/lighting/OtherMode
 * interfaces. Readability and capability data are checked before exposing controls.
 */
class IdeaWMIGameZone : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIGameZone)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Game Zone";
    UInt32 tempEvent{0xd0};
    UInt32 OCEvent{0xd1};
    UInt32 GPUEvent{0xe0};
    UInt32 fanEvent{0xe1};
    UInt32 keyEvent{0xe2};
    UInt32 smartFanEvent{0xe3};
    UInt32 thermalEvent{0xe4};
    UInt32 chargeEvent{0xe5};
    // Fan discovery read Game Zone 8/9 because method 7 and Other Mode failed.
    bool gameZoneFanSpeed{false};

    /* Write value to a LENOVO_CPU_METHOD setter; caller validates methodId and performs readback. */
    bool setCPUMethodData(UInt32 methodId, UInt32 value);

    /* Read an extended CPU limit from the CPU method (WMB3) and validate its buffer. */
    LegionCustomLimits::ReadStatus readCPUMethodLimit(const LegionCustomLimits::Descriptor &desc, UInt32 out[5],
                                                      bool *hasDefault, OSData **rawOut);

    /* Read an extended CPU limit that CapData01 describes as writable. */
    LegionCustomLimits::ReadStatus readOtherModeLimit(const LegionCustomLimits::Descriptor &desc,
                                                      UInt32 activeThermalMode, UInt32 out[5], bool *hasDefault);

    LegionCustomLimits::Interface cpuLimitInterface[LegionCustomLimits::kCount]{};

public:
    bool hasFanMethod{false};
    UInt32 fanCount{0};
    bool hasLightingMethod{false};

    /* Query one GameZone method at instance 0 using zero UInt32 input.
     * result receives low 32 bits of integer reply on transport/type success.
     */
    bool getGameZoneData(UInt32 query, UInt32 *result);

    /* Send UInt32 to one GameZone method; true means integer transport success,
     * not independently confirmed state. Caller performs required readback.
     */
    bool setGameZoneData(UInt32 query, UInt32 value);
    /* For Game Zone setters whose AML branch returns nothing, such as SetIntelligentSubMode on GKCN.
     * Only the transport is checked; the caller must confirm the result with the matching getter.
     */
    bool runGameZoneCommand(UInt32 query, UInt32 value);

    /* Return valid raw firmware mode: 1/2/3, 0xe0 or custom 0xff; prefer smart-fan query. */
    bool getThermalMode(UInt32 *result);

    /* Read state/brightness for component and publish raw diagnostic keys/reason.
     * enabled reflects validated state only; transport does not own UI presentation.
     */
    bool getComponentLighting(UInt8 component, const char *rawStateKey, const char *rawBrightnessKey,
                              const char *reasonKey, bool *enabled);

    /* Read zero-based fan 0/1 in RPM through supported interface/fallbacks. */
    bool getFanSpeed(UInt32 fanId, UInt32 *result);

    /* Read OtherMode fan 0/1 into validated RPM using this transport's cache. */
    bool getOtherModeFanSpeed(UInt32 fanId, UInt32 *result);

    /* Return discovered inclusive RPM bounds; false leaves range unavailable. */
    bool getFanRange(UInt32 fanId, LenovoFanRange *range);

    /* Query target writability/range for fan 0/1 without changing its speed. */
    bool supportsFanTarget(UInt32 fanId);

    /* Apply validated target RPM; cache transport-accepted target, not measured speed. */
    bool setFanTarget(UInt32 fanId, UInt32 targetRPM);

    /* Return cached transport-accepted target RPM, not current tachometer speed. */
    UInt32 getFanTarget(UInt32 fanId) const;
    LenovoOtherModeCache otherModeCache{};

    /* Read the active firmware fan table through Fan_Get_Table; false unless the
     * firmware returns ten valid, non-decreasing table levels.
     */
    bool getFanTable(LegionFan::LevelTable &table);

    /* Send a valid table through Fan_Set_Table; the caller confirms it with a read. */
    bool setFanTable(const LegionFan::LevelTable &table);

    /* Query Lenovo fan-method sensor ID (CPU=3, GPU=4); caller validates Celsius range. */
    bool getSensorTemperature(UInt32 sensorId, UInt32 *result);

    /* Set supported component state (1=on, 2=off, level=0); no brightness guessing. */
    bool setComponentLighting(UInt8 component, bool enable);

    /* Require discovered interface and readable supported state before state writes. */
    bool supportsStateLighting(UInt8 component);

    /* Query a legacy CPU method getter (kCPUMethodGet*) into [current, step, min, max], in watts. Only a
     * 16-byte record with step > 0, min < max and min <= current <= max is accepted.
     * Some firmware initializes cached SystemMemory fields inside these getters.
     */
    bool getPowerLimit(UInt32 query, UInt32 range[4]);

    /* Send a legacy CPU method setter (kCPUMethodSet*) and confirm the paired getter reads back watts. */
    bool setPowerLimit(UInt32 query, UInt32 watts);

    /* Query extended CPU limit index (LegionCustomLimits::kDescriptors) into [current, step, min, max, default],
     * from the CPU method (WMB3) or, when that has no valid reply, from a writable CapData01 feature.
     * When rawOut is non-null and the CPU method returned an OSData buffer, *rawOut receives a retained copy
     * even when the buffer fails range validation so diagnostics exports preserve raw firmware bytes.
     */
    bool getCPULimit(unsigned index, UInt32 activeThermalMode, UInt32 out[5], bool *hasDefault = nullptr,
                     OSData **rawOut = nullptr, LegionCustomLimits::ReadStatus *status = nullptr);

    /* Write an extended CPU limit through the interface that reported it and verify the readback.
     * Callers must check that Custom mode (0xFF) is active.
     */
    bool setCPULimit(unsigned index, UInt32 value);

    /* Name the interface bound to an extended CPU limit for diagnostics. */
    const char *cpuLimitBackend(unsigned index) const;

    /* Whether the limit comes from CapData01 and Other Mode rather than the CPU method. */
    bool cpuLimitUsesOtherMode(unsigned index) const;

    /* Query a CapData01 CPU feature (kOtherModeFeatureCPU*) into [current, step, min, max] watts and its
     * thermal mode write policy. */
    bool getOtherModePowerLimit(UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4], bool *writable,
                                bool *customModeOnly);

    /* Validate a CapData01 CPU feature, watts and the active thermal mode before Other Mode SET. */
    bool setOtherModePowerLimit(UInt8 featureId, UInt32 watts, UInt32 activeThermalMode);

    /* Discover full-speed support without applying control. */
    bool supportsFanFullSpeed();

    /* Probe OtherMode full-speed attribute support without writing it. */
    bool supportsOtherModeFanFullSpeed();

    /* Read validated CPU Celsius sample; consume output only on success. */
    bool getCPUTemperature(UInt32 *result);

    /* Read GPU Celsius sample; zero may represent sleeping GPU at telemetry layer. */
    bool getGPUTemperature(UInt32 *result);

    /* Apply full speed through LENOVO_FAN_METHOD (WMB2 2), then WMAA SetFanCooling when
     * gameZoneCooling is true, then OtherMode. Caller owns recovery and required readback.
     */
    bool setFanFullSpeed(bool enable, bool gameZoneCooling);

    /* Read full speed through the same interfaces; failure is not equivalent to disabled. */
    bool getFanFullSpeed(bool *enabled, bool gameZoneCooling);

    /* Set OtherMode full-speed Boolean using discovered support; caller confirms state. */
    bool setOtherModeFanFullSpeed(bool enable);

    /* Read validated OtherMode full-speed Boolean; result valid only on success. */
    bool getOtherModeFanFullSpeed(bool *enabled);

    /* Read panel-logo lighting component through validated state-only protocol. */
    bool getYLogoStatus(bool *enabled);

    /* Set panel-logo state; caller performs app-level readback/recovery tracking. */
    bool setYLogoStatus(bool enable);

    /* Read ports-lighting state through validated state-only protocol. */
    bool getPortLightingStatus(bool *enabled);

    /* Set ports-lighting state; caller performs app-level readback/recovery tracking. */
    bool setPortLightingStatus(bool enable);

    friend class IdeaVPC;

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Decode registered notify value; fetch/validate firmware event data before use. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known GUID to discovered notify byte; return borrowed feature label or null. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;
};

/* Dedicated OtherMode personality with its own capability/current-mode cache;
 * never shares mutable discovery state with GameZone's separate transport.
 */
class IdeaWMIOtherMode : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIOtherMode)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Other Mode";
    LenovoOtherModeCache cache{};

public:
    UInt32 fanCount{0};

    /* Read zero-based fan 0/1 in RPM through supported interface/fallbacks. */
    bool getFanSpeed(UInt32 fanId, UInt32 *result);

    /* Return discovered inclusive RPM bounds; false leaves range unavailable. */
    bool getFanRange(UInt32 fanId, LenovoFanRange *range);

    /* Query target writability/range for fan 0/1 without changing its speed. */
    bool supportsFanTarget(UInt32 fanId);

    /* Apply validated target RPM; cache transport-accepted target, not measured speed. */
    bool setFanTarget(UInt32 fanId, UInt32 targetRPM);

    /* Return cached transport-accepted target RPM, not current tachometer speed. */
    UInt32 getFanTarget(UInt32 fanId) const;

    /* Read validated CPU Celsius sample; consume output only on success. */
    bool getCPUTemperature(UInt32 *result);

    /* Read GPU Celsius sample; zero may represent sleeping GPU at telemetry layer. */
    bool getGPUTemperature(UInt32 *result);

    /* Discover full-speed support without applying control. */
    bool supportsFanFullSpeed();

    /* Read supported full-speed Boolean; failure is not equivalent to disabled. */
    bool getFanFullSpeed(bool *enabled);

    /* Apply supported full-speed policy; caller owns recovery and required readback. */
    bool setFanFullSpeed(bool enable);

    /* Query a CapData01 CPU feature (kOtherModeFeatureCPU*) into [current, step, min, max] watts and its
     * thermal mode write policy. */
    bool getOtherModePowerLimit(UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4], bool *writable,
                                bool *customModeOnly);

    /* Validate a CapData01 CPU feature, watts and the active thermal mode before Other Mode SET. */
    bool setOtherModePowerLimit(UInt8 featureId, UInt32 watts, UInt32 activeThermalMode);

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;
};

/* Lenovo Super Hotkey LED/input personality. Thermal event is a refresh signal,
 * not permission to cycle profiles; atomic flag coalesces pending refreshes.
 */
class IdeaWMIHotkey : public ReYogaWMI {
    typedef ReYogaWMI super;
    OSDeclareDefaultStructors(IdeaWMIHotkey)

    // Stable registry feature label; not a GUID or translated UI string.
    static constexpr const char *feature = "Super Hotkey";
    UInt32 fnKeyEvent{0xd0};

    // Set by event handler and consumed once by VPC; does not execute firmware writes.
    _Atomic(bool) thermalRefreshPending;

public:
    bool muteLEDSupport{false};
    bool micMuteLEDSupport{false};

    /* Initialize inherited service and atomic refresh flag before callbacks. */
    bool init(OSDictionary *dictionary = nullptr) APPLE_KEXT_OVERRIDE;

    /* Atomically clear and return pending thermal refresh; safe for cross-callback use. */
    bool consumeThermalRefresh();

    /* Apply supported Super Hotkey audio LED command; firmware protocol-specific. */
    bool setMuteLED(bool muted);

    /* Apply supported Super Hotkey microphone LED command; not a host audio toggle. */
    bool setMicMuteLED(bool muted);

    /* Discover this personality interfaces and publish only validated capability state. */
    void processWMI() APPLE_KEXT_OVERRIDE;

    /* Decode registered notify value; fetch/validate firmware event data before use. */
    void ACPIEvent(UInt32 argument) APPLE_KEXT_OVERRIDE;
    /* Bind known GUID to discovered notify byte; return borrowed feature label or null. */
    const char *registerEvent(OSString *guid, UInt32 id) APPLE_KEXT_OVERRIDE;
};

/* Parse bounded capability records for attrId from borrowed WMI transport.
 * @param out Receives validated record; caller owns storage and consumes on success.
 */
bool queryLenovoCapData01(WMI *wmi, UInt32 attrId, LenovoCapData01 *out, bool *complete);

/* Parse bounded FAN_TEST records for two candidate attribute IDs; fill RPM ranges.
 * FAN_TEST instance count is not the number of physical fans.
 */
bool queryLenovoFanTestData(WMI *wmi, const UInt32 fanAttrIds[2], LenovoFanRange out[2]);

/* Resolve fan 0/1 attributes and read normalized RPM; cache belongs to wmi's session. */
bool queryLenovoOtherModeFanRPM(WMI *wmi, UInt32 fanId, UInt32 *result, LenovoOtherModeCache &cache);

/* Return validated inclusive RPM range for fan 0/1; no default fabricated bounds. */
bool queryLenovoOtherModeFanRange(WMI *wmi, UInt32 fanId, LenovoFanRange *range, LenovoOtherModeCache &cache);

/* Probe readable/writable target attribute plus valid RPM bounds; no fan write. */
bool supportsLenovoOtherModeFanTarget(WMI *wmi, UInt32 fanId, LenovoOtherModeCache &cache);

/* Validate RPM against discovered bounds and 100-RPM step, then write attribute;
 * update cached target after successful SET transport; no independent readback.
 */
bool setLenovoOtherModeFanTarget(WMI *wmi, UInt32 fanId, UInt32 targetRPM, LenovoOtherModeCache &cache);

/* Read attrId Celsius sample; state memoizes support. Zero is allowed for sleeping
 * GPU and interpreted by telemetry; unsupported/implausible replies return false.
 */
bool queryLenovoOtherModeTemperature(WMI *wmi, UInt32 attrId, UInt32 *result, UInt8 &state);

/* Cache CAPDATA writable capability bits for the full-speed attribute.
 * This support probe does not query the current value or establish readability.
 */
bool supportsLenovoOtherModeFanFullSpeed(WMI *wmi, LenovoOtherModeCache &cache);

/* Read full-speed attribute as validated Boolean; enabled consumed only on success. */
bool getLenovoOtherModeFanFullSpeed(WMI *wmi, bool *enabled, LenovoOtherModeCache &cache);

/* Apply supported full-speed attribute; true reports SET transport, not readback. */
bool setLenovoOtherModeFanFullSpeed(WMI *wmi, bool enable, LenovoOtherModeCache &cache);

/* Resolve CPU feature 1/2 limit capability and current-mode value.
 * @param activeThermalMode Raw firmware mode, 0 unknown, 0xff custom.
 * @param range Receives [current, step, min, max] watts on success.
 * @param writable/customModeOnly Receive discovered write policy; readable data
 *        alone must never be treated as permission to write in current mode.
 * @param cache Per-feature, per-transport discovery state; caller owns storage.
 */
bool queryLenovoOtherModePowerLimit(WMI *wmi, UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4],
                                    bool *writable, bool *customModeOnly, LenovoOtherModePowerCache &cache);

/* Requery capability/current-mode policy and validate watts range/step before SET.
 * Success also requires synchronous readback of the same attribute equal to watts.
 * featureId is CPU limit 1/2. Backend-specific caller retains restoration ownership.
 */
bool setLenovoOtherModePowerLimit(WMI *wmi, UInt8 featureId, UInt32 watts, UInt32 activeThermalMode,
                                  LenovoOtherModePowerCache &cache);

#endif
