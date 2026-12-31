// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaWMI.hpp"
#include "../ControlValidation.hpp"
#include "../Platform/LegionFanCurve.hpp"
#include <i386/cpuid.h>

OSDefineMetaClassAndStructors(IdeaWMIGameZone, ReYogaWMI);

static bool isAMDProcessor() {
    uint32_t registers[4] = {};
    do_cpuid(0, registers);

    // The first four letters of "AuthenticAMD".
    return registers[ebx] == 0x68747541;
}

const char *IdeaWMIGameZone::registerEvent(OSString *guid, UInt32 id) {
    if (guid->isEqualTo(GAME_ZONE_TEMP_WMI_EVENT))
        tempEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_OC_WMI_EVENT))
        OCEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_GPU_WMI_EVENT))
        GPUEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_FAN_WMI_EVENT))
        fanEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_KEY_WMI_EVENT))
        keyEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_SMART_FAN_EVENT))
        smartFanEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_THERMAL_EVENT))
        thermalEvent = id;
    else if (guid->isEqualTo(GAME_ZONE_CHARGE_EVENT))
        chargeEvent = id;
    else
        return nullptr;

    return feature;
}

bool IdeaWMIGameZone::getGameZoneData(UInt32 query, UInt32 *result) {
    IOReturn ret;
    OSNumber *in;

    in = OSNumber::withNumber(0ULL, 32);

    if (in == nullptr)
        return false;
    ret = YWMI->evaluateInteger(GAME_ZONE_DATA_WMI_METHOD, 0, query, result, in, true);
    OSSafeReleaseNULL(in);

    if (ret != kIOReturnSuccess)
        AlwaysLog("Query %d evaluation failed", query);

    return (ret == kIOReturnSuccess);
}

bool IdeaWMIGameZone::setGameZoneData(UInt32 query, UInt32 value) {
    IOReturn ret;
    OSNumber *in;
    UInt32 result = 0;

    in = OSNumber::withNumber(static_cast<uint64_t>(value), 32);

    if (in == nullptr)
        return false;
    ret = YWMI->evaluateInteger(GAME_ZONE_DATA_WMI_METHOD, 0, query, &result, in, true);
    OSSafeReleaseNULL(in);

    if (ret != kIOReturnSuccess)
        AlwaysLog("Set query %d evaluation failed", query);

    return (ret == kIOReturnSuccess);
}

bool IdeaWMIGameZone::runGameZoneCommand(UInt32 query, UInt32 value) {
    OSObject *result = nullptr;
    OSNumber *in = OSNumber::withNumber(static_cast<uint64_t>(value), 32);

    if (in == nullptr)
        return false;
    const IOReturn ret = YWMI->evaluateMethod(GAME_ZONE_DATA_WMI_METHOD, 0, query, &result, in, true);
    OSSafeReleaseNULL(in);
    OSSafeReleaseNULL(result);

    if (ret != kIOReturnSuccess)
        AlwaysLog("Command query %d evaluation failed", query);

    return ret == kIOReturnSuccess;
}

bool IdeaWMIGameZone::getFanSpeed(UInt32 fanId, UInt32 *result) {
    if (!result)
        return false;

    if (!hasFanMethod)
        return getOtherModeFanSpeed(fanId, result);
    IOReturn ret;
    OSNumber *in = OSNumber::withNumber(static_cast<uint64_t>(fanId), 32);

    if (in == nullptr)
        return false;
    ret = YWMI->evaluateInteger(LENOVO_FAN_METHOD, 0, 7, result, in, true);
    OSSafeReleaseNULL(in);

    if (ret == kIOReturnSuccess && *result < ReYogaControl::kMaxValidFanRPM)
        return true;

    // Discovery fell back to Game Zone 8/9 when method 7 failed; keep reading the source it verified.
    if (gameZoneFanSpeed &&
        getGameZoneData(fanId == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, result) &&
        *result < ReYogaControl::kMaxValidFanRPM)
        return true;

    return getOtherModeFanSpeed(fanId, result);
}

bool IdeaWMIGameZone::getOtherModeFanSpeed(UInt32 fanId, UInt32 *result) {
    return queryLenovoOtherModeFanRPM(YWMI, fanId, result, otherModeCache);
}

bool IdeaWMIGameZone::getFanTable(LegionFan::LevelTable &table) {
    if (!hasFanMethod)
        return false;
    const UInt8 selector[2] = {LegionFan::kGetTableFanID, LegionFan::kGetTableSensorID};
    OSData *input = OSData::withBytes(selector, sizeof(selector));

    if (input == nullptr)
        return false;
    OSObject *result = nullptr;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_FAN_METHOD, 0, LegionFan::kGetTableMethod, &result, input, true);
    input->release();
    auto data = OSDynamicCast(OSData, result);
    const bool ok =
        ret == kIOReturnSuccess && data &&
        LegionFan::decodeGetTable(static_cast<const uint8_t *>(data->getBytesNoCopy()), data->getLength(), table);
    OSSafeReleaseNULL(result);

    return ok;
}

bool IdeaWMIGameZone::setFanTable(const LegionFan::LevelTable &table) {
    if (!hasFanMethod || !LegionFan::validLevelTable(table))
        return false;
    uint8_t payload[LegionFan::kSetTableBytes];
    LegionFan::encodeSetTable(table, payload);
    OSData *input = OSData::withBytes(payload, sizeof(payload));

    if (input == nullptr)
        return false;
    OSObject *result = nullptr;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_FAN_METHOD, 0, LegionFan::kSetTableMethod, &result, input, true);
    input->release();
    OSSafeReleaseNULL(result);

    return ret == kIOReturnSuccess;
}

bool IdeaWMIGameZone::getSensorTemperature(UInt32 sensorId, UInt32 *result) {
    if (!hasFanMethod)
        return false;
    IOReturn ret;
    OSNumber *in = OSNumber::withNumber(static_cast<uint64_t>(sensorId), 32);

    if (in == nullptr)
        return false;
    ret = YWMI->evaluateInteger(LENOVO_FAN_METHOD, 0, 8, result, in, true);
    OSSafeReleaseNULL(in);

    return (ret == kIOReturnSuccess);
}

bool IdeaWMIGameZone::getCPUTemperature(UInt32 *result) {
    bool ok = hasFanMethod && getSensorTemperature(3, result);

    if (!ok || !result || *result >= 125)
        ok = getGameZoneData(GAME_ZONE_WMI_GET_TMP_CPU, result);

    if (ok && result && *result < 125)
        return true;

    return queryLenovoOtherModeTemperature(YWMI, 0x05040000U, result, otherModeCache.cpuTempState);
}

bool IdeaWMIGameZone::getGPUTemperature(UInt32 *result) {
    bool ok = hasFanMethod && getSensorTemperature(4, result);

    if (!ok || !result || *result >= 125)
        ok = getGameZoneData(GAME_ZONE_WMI_GET_TMP_GPU, result);
    // A powered-off dGPU may return zero; the telemetry layer labels it.
    if (ok && result && *result < 125)
        return true;

    return queryLenovoOtherModeTemperature(YWMI, 0x05050000U, result, otherModeCache.gpuTempState);
}

bool IdeaWMIGameZone::getThermalMode(UInt32 *result) {
    if (!result)
        return false;
    auto isValidThermalMode = [](UInt32 mode) {
        return mode == kGameZoneThermalModeQuiet || mode == kGameZoneThermalModeBalanced ||
               mode == kGameZoneThermalModePerformance || mode == kGameZoneThermalModeExtreme ||
               mode == kGameZoneThermalModeCustom;
    };

    UInt32 mode = 0;

    if (getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &mode) && isValidThermalMode(mode)) {
        *result = mode;

        return true;
    }

    if (getGameZoneData(GAME_ZONE_WMI_GET_THERMAL_MODE, &mode) && isValidThermalMode(mode)) {
        *result = mode;

        return true;
    }

    return false;
}

bool IdeaWMIGameZone::getFanRange(UInt32 fanId, LenovoFanRange *range) {
    return queryLenovoOtherModeFanRange(YWMI, fanId, range, otherModeCache);
}

bool IdeaWMIGameZone::supportsFanTarget(UInt32 fanId) {
    return supportsLenovoOtherModeFanTarget(YWMI, fanId, otherModeCache);
}

bool IdeaWMIGameZone::setFanTarget(UInt32 fanId, UInt32 targetRPM) {
    return setLenovoOtherModeFanTarget(YWMI, fanId, targetRPM, otherModeCache);
}

UInt32 IdeaWMIGameZone::getFanTarget(UInt32 fanId) const {
    return fanId < 2 ? otherModeCache.fanTargetRPM[fanId] : 0;
}

bool IdeaWMIGameZone::getOtherModePowerLimit(UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4], bool *writable,
                                             bool *customModeOnly) {
    if (featureId != 0x01U && featureId != 0x02U)
        return false;

    return queryLenovoOtherModePowerLimit(YWMI, featureId, activeThermalMode, range, writable, customModeOnly,
                                          otherModeCache.powerCache[featureId - 1U]);
}

bool IdeaWMIGameZone::setOtherModePowerLimit(UInt8 featureId, UInt32 watts, UInt32 activeThermalMode) {
    if (featureId != 0x01U && featureId != 0x02U)
        return false;

    return setLenovoOtherModePowerLimit(YWMI, featureId, watts, activeThermalMode,
                                        otherModeCache.powerCache[featureId - 1U]);
}

bool IdeaWMIGameZone::supportsFanFullSpeed() {
    return hasFanMethod || (YWMI && YWMI->hasMethod(GAME_ZONE_DATA_WMI_METHOD)) || supportsOtherModeFanFullSpeed();
}

bool IdeaWMIGameZone::supportsOtherModeFanFullSpeed() {
    return supportsLenovoOtherModeFanFullSpeed(YWMI, otherModeCache);
}

bool IdeaWMIGameZone::setOtherModeFanFullSpeed(bool enable) {
    return setLenovoOtherModeFanFullSpeed(YWMI, enable, otherModeCache);
}

bool IdeaWMIGameZone::getOtherModeFanFullSpeed(bool *enabled) {
    removeProperty("FanFullSpeedRaw");

    if (!enabled)
        return false;

    if (!getLenovoOtherModeFanFullSpeed(YWMI, enabled, otherModeCache))
        return false;
    setProperty("FanFullSpeedRaw", *enabled ? 1U : 0U, 32);

    return true;
}

bool IdeaWMIGameZone::setFanFullSpeed(bool enable, bool gameZoneCooling) {
    IOReturn ret = kIOReturnUnsupported;
    OSObject *result = nullptr;
    OSNumber *in = OSNumber::withNumber(enable ? 1ULL : 0ULL, 32);

    if (in == nullptr)
        return false;

    if (hasFanMethod) {
        // On Legion WMB2 (LENOVO_FAN_METHOD): Method 2 is SET full speed
        ret = YWMI->evaluateMethod(LENOVO_FAN_METHOD, 0, 2, &result, in, true);
    }

    if (ret != kIOReturnSuccess && gameZoneCooling && YWMI->hasMethod(GAME_ZONE_DATA_WMI_METHOD)) {
        OSSafeReleaseNULL(result);
        // On Legion WMAA (GAME_ZONE_DATA_WMI_METHOD): Method 0x0D is SET full speed
        ret = YWMI->evaluateMethod(GAME_ZONE_DATA_WMI_METHOD, 0, GAME_ZONE_WMI_SET_FAN_COOLING, &result, in, true);
    }

    OSSafeReleaseNULL(result);
    OSSafeReleaseNULL(in);

    if (ret == kIOReturnSuccess)
        return true;

    return setLenovoOtherModeFanFullSpeed(YWMI, enable, otherModeCache);
}

bool IdeaWMIGameZone::getFanFullSpeed(bool *enabled, bool gameZoneCooling) {
    removeProperty("FanFullSpeedRaw");

    if (!enabled)
        return false;
    IOReturn ret = kIOReturnUnsupported;
    UInt32 result = 0;

    if (hasFanMethod) {
        // On Legion WMB2 (LENOVO_FAN_METHOD): Method 1 is GET full speed (FCST & 1)
        ret = YWMI->evaluateInteger(LENOVO_FAN_METHOD, 0, 1, &result, nullptr, true);
    }

    if (ret != kIOReturnSuccess && gameZoneCooling && YWMI->hasMethod(GAME_ZONE_DATA_WMI_METHOD)) {
        // On Legion WMAA (GAME_ZONE_DATA_WMI_METHOD): Method 0x14 is GET full speed
        ret = YWMI->evaluateInteger(GAME_ZONE_DATA_WMI_METHOD, 0, GAME_ZONE_WMI_GET_FAN_STA, &result, nullptr, true);
    }

    if (ret == kIOReturnSuccess) {
        setProperty("FanFullSpeedRaw", result, 32);
        *enabled = (result & 1) != 0;

        return true;
    }

    if (getLenovoOtherModeFanFullSpeed(YWMI, enabled, otherModeCache)) {
        setProperty("FanFullSpeedRaw", *enabled ? 1U : 0U, 32);

        return true;
    }

    return false;
}

bool IdeaWMIGameZone::supportsStateLighting(UInt8 component) {
    const char *reasonKey = component == 3 ? "LogoLightingReason" : "PortLightingReason";
    const UInt8 count = YWMI->getInstanceCount(LENOVO_LIGHTING_DATA);

    if (!count || count > 32) {
        setProperty(reasonKey,
                    !count ? "LENOVO_LIGHTING_DATA provider unavailable" : "Invalid lighting capability count");

        return false;
    }

    bool anyQueryFailed = false;

    for (UInt32 instance = 0; instance < count; ++instance) {
        OSObject *result = nullptr;
        IOReturn status = YWMI->queryBlock(LENOVO_LIGHTING_DATA, instance, &result, true);

        if (status != kIOReturnSuccess) {
            anyQueryFailed = true;
            OSSafeReleaseNULL(result);
            continue;
        }

        auto data = OSDynamicCast(OSData, result);

        if (data && data->getLength() == 7 && data->getBytesNoCopy() != nullptr) {
            const auto bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

            if (bytes[0] == component) {
                setProperty(component == 3 ? "LogoLightingCapability" : "PortLightingCapability", data);
                const bool supported = bytes[1] == 1 && bytes[2] == 0 && bytes[3] >= 2;
                setProperty(reasonKey,
                            supported ? "State-control interface advertised"
                            : bytes[1] != 1
                                ? "Firmware assigns this light to another control interface; USB RGB may provide it"
                            : bytes[2] != 0 ? "Firmware does not advertise an on/off lighting type"
                                            : "Firmware does not advertise two lighting states");
                result->release();

                return supported;
            }
        }

        OSSafeReleaseNULL(result);
    }

    setProperty(reasonKey, anyQueryFailed ? "Lighting capability query failed"
                                          : "Firmware does not advertise this lighting component");

    return false;
}

bool IdeaWMIGameZone::getComponentLighting(UInt8 component, const char *rawStateKey, const char *rawBrightnessKey,
                                           const char *reasonKey, bool *enabled) {
    removeProperty(rawStateKey);
    removeProperty(rawBrightnessKey);

    if (!hasLightingMethod || !supportsStateLighting(component) || !enabled)
        return false;
    OSData *in = OSData::withBytes(&component, sizeof(component));

    if (in == nullptr)
        return false;
    OSObject *result = nullptr;
    IOReturn ret = YWMI->evaluateMethod(LENOVO_LIGHTING_METHOD, 0, 1, &result, in, true);
    OSSafeReleaseNULL(in);

    if (ret == kIOReturnSuccess && result) {
        OSData *data = OSDynamicCast(OSData, result);

        if (data && data->getLength() == 2 && data->getBytesNoCopy() != nullptr) {
            const UInt8 *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());
            setProperty(rawStateKey, bytes[0], 8);
            setProperty(rawBrightnessKey, bytes[1], 8);
            // LCST uses 1=on; older EC fields return 0 for off and newer ones may return 2.
            if (bytes[0] > 2) {
                result->release();

                return false;
            }

            *enabled = bytes[0] == 1;
            result->release();

            return true;
        }

        result->release();
    }

    setProperty(reasonKey, "WMI lighting state read failed or returned an invalid record");

    return false;
}

bool IdeaWMIGameZone::getYLogoStatus(bool *enabled) {
    return getComponentLighting(3, "YLogoRawState", "YLogoRawBrightness", "LogoLightingReason", enabled);
}

bool IdeaWMIGameZone::setYLogoStatus(bool enable) {
    return setComponentLighting(3, enable);
}

bool IdeaWMIGameZone::getPortLightingStatus(bool *enabled) {
    return getComponentLighting(5, "PortLightingRawState", "PortLightingRawBrightness", "PortLightingReason", enabled);
}

bool IdeaWMIGameZone::setPortLightingStatus(bool enable) {
    return setComponentLighting(5, enable);
}

bool IdeaWMIGameZone::setComponentLighting(UInt8 component, bool enable) {
    if (!hasLightingMethod)
        return false;

    if (component != 3 && component != 5)
        return false;

    if (!supportsStateLighting(component))
        return false;
    // Acquire the firmware's software-lighting owner before applying a state.
    if (!setGameZoneData(GAME_ZONE_WMI_SET_LIGHT_CTL, 1)) {
        setProperty("LightingCommandStage", "ownership");

        return false;
    }

    setProperty("LightingCommandStage", "state");
    auto input = OSData::withBytes(&component, sizeof(component));

    if (input == nullptr)
        return false;
    OSObject *result = nullptr;
    IOReturn ret = YWMI->evaluateMethod(LENOVO_LIGHTING_METHOD, 0, 1, &result, input, true);
    input->release();
    auto data = OSDynamicCast(OSData, result);

    if (ret != kIOReturnSuccess || !data || data->getLength() != 2 || data->getBytesNoCopy() == nullptr) {
        OSSafeReleaseNULL(result);

        return false;
    }
    // Toolkit's panel-logo and ports features use state 1/2 with level 0.
    // https://github.com/LenovoLegionToolkit-Team/LenovoLegionToolkit/blob/master/LenovoLegionToolkit.Lib/Features/PortsBacklightFeature.cs
    const auto current = static_cast<const UInt8 *>(data->getBytesNoCopy());

    if (current[0] > 2) {
        result->release();

        return false;
    }

    UInt8 bytes[3] = {component, static_cast<UInt8>(enable ? 1 : 2), 0};
    OSSafeReleaseNULL(result);
    auto payload = OSData::withBytes(bytes, sizeof(bytes));

    if (!payload)
        return false;
    ret = YWMI->evaluateMethod(LENOVO_LIGHTING_METHOD, 0, 2, &result, payload, true);
    payload->release();
    OSSafeReleaseNULL(result);

    return ret == kIOReturnSuccess;
}

void IdeaWMIGameZone::processWMI() {
    setProperty("Feature", feature);

    hasFanMethod = YWMI->hasMethod(LENOVO_FAN_METHOD);
    hasLightingMethod = YWMI->hasMethod(LENOVO_LIGHTING_METHOD);

    if (hasFanMethod)
        setProperty("LenovoFanMethod", true);

    if (hasLightingMethod)
        setProperty("LenovoLightingMethod", true);

    UInt32 result;

    if (getGameZoneData(GAME_ZONE_WMI_GET_VERSION, &result))
        setProperty("Game Zone Version", result, 32);
    else
        AlwaysLog("Failed to get version");

    // LENOVO_FAN_TABLE_DATA is a curve/trip-points table data block (which may have
    // 10 to 15 instances for operating points), not physical fan count. We verify actual
    // fan readability before claiming fan telemetry.
    fanCount = 0;
    gameZoneFanSpeed = false;

    if (hasFanMethod && getFanSpeed(0, &result)) {
        setProperty("Fan1Speed", result, 32);

        if (getFanSpeed(1, &result)) {
            setProperty("Fan2Speed", result, 32);
            fanCount = 2;
        } else {
            fanCount = 1;
        }
    } else if (getGameZoneData(GAME_ZONE_WMI_GET_FAN_NUM, &result) && result > 0 && result <= 2) {
        fanCount = result;
        gameZoneFanSpeed = true;

        if (getGameZoneData(GAME_ZONE_WMI_GET_FAN_ONE, &result))
            setProperty("Fan1Speed", result, 32);

        if (fanCount > 1 && getGameZoneData(GAME_ZONE_WMI_GET_FAN_TWO, &result))
            setProperty("Fan2Speed", result, 32);
    } else if (getGameZoneData(GAME_ZONE_WMI_GET_FAN_ONE, &result)) {
        gameZoneFanSpeed = true;
        setProperty("Fan1Speed", result, 32);

        if (getGameZoneData(GAME_ZONE_WMI_GET_FAN_TWO, &result)) {
            setProperty("Fan2Speed", result, 32);
            fanCount = 2;
        } else {
            fanCount = 1;
        }
    } else if (getOtherModeFanSpeed(0, &result)) {
        setProperty("Fan1Speed", result, 32);

        if (getOtherModeFanSpeed(1, &result)) {
            setProperty("Fan2Speed", result, 32);
            fanCount = 2;
        } else {
            fanCount = 1;
        }
    }

    if (fanCount)
        setProperty("Fan number", fanCount, 32);
    else {
        removeProperty("Fan number");
        AlwaysLog("WMI does not provide readable fan telemetry on this firmware");
    }

    LenovoFanRange fanRange{};

    if (getFanRange(0, &fanRange)) {
        setProperty("Fan1MinRPM", fanRange.minRPM, 32);
        setProperty("Fan1MaxRPM", fanRange.maxRPM, 32);
    }

    if (getFanRange(1, &fanRange)) {
        setProperty("Fan2MinRPM", fanRange.minRPM, 32);
        setProperty("Fan2MaxRPM", fanRange.maxRPM, 32);
    }

    if (getGameZoneData(GAME_ZONE_WMI_CAP_KEYBOARD, &result))
        setProperty("Keyboard Feature", result, 32);
    else
        AlwaysLog("Failed to get keyboard feature");

    if (getThermalMode(&result))
        setProperty("SmartFanMode", result, 32);

    if (getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_STA, &result))
        setProperty("SmartFanStatus", result, 32);

    if (getGameZoneData(GAME_ZONE_WMI_GET_CHARGE_MODE, &result))
        setProperty("ACAdapterChargeMode", result, 32);

    if (getGameZoneData(GAME_ZONE_WMI_GET_OVER_DRIVE, &result))
        setProperty("DisplayOverDrive", result, 32);
}

void IdeaWMIGameZone::ACPIEvent(UInt32 argument) {
    if (argument == smartFanEvent) {
        UInt32 mode = 0;

        if (getThermalMode(&mode))
            setProperty("SmartFanMode", mode, 32);

        return;
    }

    if (argument == keyEvent) {
        UInt32 state = 0;

        if (getGameZoneData(GAME_ZONE_WMI_GET_TOUCHPAD, &state))
            setProperty("TouchpadLock", state, 32);

        return;
    }

    OSObject *result = nullptr;
    OSNumber *id;

    if (YWMI->getEventData(argument, &result) && (id = (OSDynamicCast(OSNumber, result))))
        DebugLog("message: ACPI notification 0x%04x - 0x%04x", argument, id->unsigned32BitValue());
    else
        AlwaysLog("message: Unknown ACPI notification 0x%04x", argument);
    OSSafeReleaseNULL(result);
}

bool IdeaWMIGameZone::getPowerLimit(UInt32 query, UInt32 range[4]) {
    if ((query != kCPUMethodGetBoost && query != kCPUMethodGetSustained) || !range)
        return false;

    if (!YWMI->hasMethod(LENOVO_CPU_METHOD))
        return false;
    OSObject *result = nullptr;
    auto input = OSNumber::withNumber(0ULL, 32);

    if (input == nullptr)
        return false;
    IOReturn ret = YWMI->evaluateMethod(LENOVO_CPU_METHOD, 0, query, &result, input, true);
    input->release();
    auto data = OSDynamicCast(OSData, result);
    bool valid = ret == kIOReturnSuccess && data && data->getLength() == 16 && data->getBytesNoCopy() != nullptr;

    if (valid) {
        const auto bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

        for (unsigned i = 0; i < 4; ++i)
            range[i] = UInt32(bytes[i * 4]) | UInt32(bytes[i * 4 + 1]) << 8 | UInt32(bytes[i * 4 + 2]) << 16 |
                       UInt32(bytes[i * 4 + 3]) << 24;
        valid = range[1] > 0 && range[2] <= range[0] && range[0] <= range[3] && range[2] < range[3];
    }

    OSSafeReleaseNULL(result);

    return valid;
}

bool IdeaWMIGameZone::setCPUMethodData(UInt32 methodId, UInt32 value) {
    if (!YWMI || !YWMI->hasMethod(LENOVO_CPU_METHOD))
        return false;
    OSObject *result = nullptr;
    auto input = OSNumber::withNumber(static_cast<UInt64>(value), 32);

    if (input == nullptr)
        return false;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_CPU_METHOD, 0, methodId, &result, input, true);
    input->release();
    OSSafeReleaseNULL(result);

    return ret == kIOReturnSuccess;
}

bool IdeaWMIGameZone::setPowerLimit(UInt32 query, UInt32 watts) {
    if (query != kCPUMethodSetBoost && query != kCPUMethodSetSustained)
        return false;

    if (!setCPUMethodData(query, watts))
        return false;
    UInt32 readback[4] = {};

    return getPowerLimit(query - 1, readback) && readback[0] == watts;
}

LegionCustomLimits::ReadStatus IdeaWMIGameZone::readCPUMethodLimit(const LegionCustomLimits::Descriptor &desc,
                                                                   UInt32 out[5], bool *hasDefault, OSData **rawOut) {
    using LegionCustomLimits::ReadStatus;

    if (!YWMI || !YWMI->hasMethod(LENOVO_CPU_METHOD))
        return ReadStatus::unsupported;

    // sPPT is an AMD limit. The Intel 82TF DSDT answers this getter with a fixed 50 W and has no setter.
    if (desc.getMethod == LegionCustomLimits::kCPUMethodGetAPUsPPT && !isAMDProcessor())
        return ReadStatus::unsupported;
    OSObject *result = nullptr;
    auto input = OSNumber::withNumber(0ULL, 32);

    if (input == nullptr)
        return ReadStatus::transientError;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_CPU_METHOD, 0, desc.getMethod, &result, input, true);
    input->release();

    if (ret != kIOReturnSuccess) {
        OSSafeReleaseNULL(result);

        return ReadStatus::transientError;
    }
    auto data = OSDynamicCast(OSData, result);
    bool valid = false;

    if (data && data->getBytesNoCopy() != nullptr) {
        if (rawOut)
            *rawOut = OSData::withBytes(data->getBytesNoCopy(), data->getLength());
        valid = LegionCustomLimits::parseBuffer(static_cast<const uint8_t *>(data->getBytesNoCopy()),
                                                static_cast<uint32_t>(data->getLength()), out, hasDefault, true);
    }

    OSSafeReleaseNULL(result);

    return valid ? ReadStatus::ok : ReadStatus::unsupported;
}

LegionCustomLimits::ReadStatus IdeaWMIGameZone::readOtherModeLimit(const LegionCustomLimits::Descriptor &desc,
                                                                   UInt32 activeThermalMode, UInt32 out[5],
                                                                   bool *hasDefault) {
    using LegionCustomLimits::ReadStatus;

    auto &cache = otherModeCache.powerCache[desc.otherModeFeature - 1U];
    UInt32 range[4] = {};
    bool writable = false, customModeOnly = false;

    if (!queryLenovoOtherModePowerLimit(YWMI, desc.otherModeFeature, activeThermalMode, range, &writable,
                                        &customModeOnly, cache))
        return cache.hasCapData || (!cache.probed && cache.failedProbes) ? ReadStatus::transientError
                                                                         : ReadStatus::unsupported;
    const UInt32 limit[5] = {range[0], range[1], range[2], range[3], cache.cap.defaultValue};

    if ((!writable && !customModeOnly) || !LegionCustomLimits::validNormalizedRange(limit, false, true))
        return ReadStatus::unsupported;
    memcpy(out, limit, sizeof(limit));

    if (hasDefault)
        *hasDefault = LegionCustomLimits::validNormalizedRange(limit, true, true);

    return ReadStatus::ok;
}

bool IdeaWMIGameZone::getCPULimit(unsigned index, UInt32 activeThermalMode, UInt32 out[5], bool *hasDefault,
                                  OSData **rawOut, LegionCustomLimits::ReadStatus *status) {
    using LegionCustomLimits::Interface;
    using LegionCustomLimits::ReadStatus;

    if (rawOut)
        *rawOut = nullptr;

    if (hasDefault)
        *hasDefault = false;
    ReadStatus outcome = ReadStatus::unsupported;

    if (out && index < LegionCustomLimits::kCount) {
        const auto &desc = LegionCustomLimits::kDescriptors[index];
        Interface &bound = cpuLimitInterface[index];

        if (bound != Interface::otherMode) {
            outcome = readCPUMethodLimit(desc, out, hasDefault, rawOut);

            // A current value of 0 is kept for diagnostics but cannot be edited, so CapData01 is tried first.
            if (outcome == ReadStatus::ok && LegionCustomLimits::validNormalizedRange(out, false, false))
                bound = Interface::cpuMethod;
        }

        if (bound != Interface::cpuMethod) {
            const ReadStatus other = readOtherModeLimit(desc, activeThermalMode, out, hasDefault);

            if (other == ReadStatus::ok)
                bound = Interface::otherMode;

            if (bound == Interface::otherMode || (other == ReadStatus::transientError && outcome != ReadStatus::ok))
                outcome = other;

            // The rejected CPU method reply does not describe this limit.
            if (bound == Interface::otherMode && rawOut)
                OSSafeReleaseNULL(*rawOut);
        }
    }

    if (status)
        *status = outcome;

    return outcome == ReadStatus::ok;
}

bool IdeaWMIGameZone::setCPULimit(unsigned index, UInt32 value) {
    if (index >= LegionCustomLimits::kCount)
        return false;
    const auto &desc = LegionCustomLimits::kDescriptors[index];

    if (cpuLimitInterface[index] == LegionCustomLimits::Interface::otherMode)
        return setLenovoOtherModePowerLimit(YWMI, desc.otherModeFeature, value, kGameZoneThermalModeCustom,
                                            otherModeCache.powerCache[desc.otherModeFeature - 1U]);

    if (!setCPUMethodData(desc.setMethod, value))
        return false;
    UInt32 readback[5] = {};

    return getCPULimit(index, kGameZoneThermalModeCustom, readback) && readback[0] == value;
}

bool IdeaWMIGameZone::cpuLimitUsesOtherMode(unsigned index) const {
    return index < LegionCustomLimits::kCount && cpuLimitInterface[index] == LegionCustomLimits::Interface::otherMode;
}

const char *IdeaWMIGameZone::cpuLimitBackend(unsigned index) const {
    return cpuLimitUsesOtherMode(index) ? "WMI CapData01" : "WMI CPU";
}
