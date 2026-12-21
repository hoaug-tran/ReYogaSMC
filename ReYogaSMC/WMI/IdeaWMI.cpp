//  SPDX-License-Identifier: GPL-2.0-only
//
//  IdeaWMI.cpp
//  ReYogaSMC
//
//  Created by Zhen on 2020/6/23.
//  Copyright © 2020 Zhen. All rights reserved.
//

#include "IdeaWMI.hpp"

ReYogaWMI *ReYogaWMI::withIdeaWMI(WMI *provider) {
    ReYogaWMI *dev = nullptr;

    if ((provider->hasMethod(GSENSOR_WMI_EVENT, ACPI_WMI_EVENT) && provider->hasMethod(GSENSOR_DATA_WMI_METHOD)) ||
        (provider->hasMethod(GSENSOR_WMI_EVENT_EXT, ACPI_WMI_EVENT) && provider->hasMethod(GSENSOR_DATA_WMI_METHOD_EXT))) {
        dev = OSTypeAlloc(IdeaWMIYoga);
        if (dev)
            dev->isPMsupported = true;
    } else if (provider->hasMethod(PAPER_LOOKING_WMI_EVENT, ACPI_WMI_EVENT)) {
        dev = OSTypeAlloc(IdeaWMIPaper);
    } else if (provider->hasMethod(SUPER_RES_WMI_EVENT, ACPI_WMI_EVENT)) {
        dev = OSTypeAlloc(IdeaWMISuperRes);
    } else if (provider->hasMethod(BAT_INFO_WMI_STRING, ACPI_WMI_EXPENSIVE | ACPI_WMI_STRING)) {
        dev = OSTypeAlloc(IdeaWMIBattery);
    } else if (provider->hasMethod(GAME_ZONE_DATA_WMI_METHOD) || provider->hasMethod(LENOVO_FAN_METHOD)) {
        dev = OSTypeAlloc(IdeaWMIGameZone);
    } else if (provider->hasMethod(LENOVO_OTHER_MODE_METHOD)) {
        dev = OSTypeAlloc(IdeaWMIOtherMode);
    } else if (provider->hasMethod(LENOVO_SUPER_HOTKEY_METHOD)) {
        dev = OSTypeAlloc(IdeaWMIHotkey);
    } else {
        dev = OSTypeAlloc(ReYogaWMI);
    }

    OSDictionary *dictionary = OSDictionary::withCapacity(1);
    if (!dev || !dictionary) {
        OSSafeReleaseNULL(dev);
        OSSafeReleaseNULL(dictionary);
        return nullptr;
    }

    dev->iname = provider->getName();
    dev->YWMI = provider;

    if (!dev->init(dictionary))
        OSSafeReleaseNULL(dev);

    dictionary->release();
    if (dev)
        dev->ownsWMI_ = true;
    return dev;
}

// Firmware supplies current/step/min/max as four little-endian dwords.

namespace {
constexpr UInt32 kOtherModeGetMethod = 17U;
constexpr UInt32 kOtherModeFanAttrCandidates[3] = {0x04030001U, 0x04030002U, 0x04030004U};
constexpr UInt32 kOtherModeCPUTempAttr = 0x05040000U;
constexpr UInt32 kOtherModeGPUTempAttr = 0x05050000U;
constexpr UInt32 kCapDataReadableMask = 0x3U;
constexpr UInt8 kCapDataMaxInstances = 64U;
constexpr UInt32 kSuperHotkeyVersionMethod = 1U;
constexpr UInt32 kSuperHotkeyLEDMethod = 2U;
constexpr UInt64 kSuperHotkeyMicQuery = 20ULL;
constexpr UInt32 kSuperHotkeyMicSupported = 25U;
constexpr UInt64 kSuperHotkeyAudioQuery = 26ULL;
constexpr UInt32 kSuperHotkeyAudioSupported = 27U;
constexpr UInt32 kFnKeyPerformanceToggle = 0x3dU;
constexpr UInt32 kFnKeyModePicker = 0x46U;

bool capData00HasReadableAttr(WMI *wmi, UInt32 attrId) {
    if (!wmi)
        return false;
    const UInt8 count = wmi->getInstanceCount(LENOVO_CAPDATA00_DATA);
    if (!count || count > kCapDataMaxInstances)
        return false;
    for (UInt32 instance = 0; instance < count; ++instance) {
        OSObject *result = nullptr;
        if (wmi->queryBlock(LENOVO_CAPDATA00_DATA, instance, &result, true) != kIOReturnSuccess || !result) {
            OSSafeReleaseNULL(result);
            continue;
        }
        bool matched = false;
        bool readable = false;
        if (auto array = OSDynamicCast(OSArray, result)) {
            auto idObj = OSDynamicCast(OSNumber, array->getObject(0));
            auto supObj = OSDynamicCast(OSNumber, array->getObject(1));
            if (idObj && supObj && idObj->unsigned32BitValue() == attrId) {
                matched = true;
                readable = (supObj->unsigned32BitValue() & kCapDataReadableMask) == kCapDataReadableMask;
            }
        } else if (auto data = OSDynamicCast(OSData, result)) {
            const unsigned length = data->getLength();
            if (length >= 12 && (length % 12) == 0) {
                const auto *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());
                for (unsigned off = 0; off + 12 <= length; off += 12) {
                    const UInt32 id = UInt32(bytes[off]) | UInt32(bytes[off + 1]) << 8 |
                                      UInt32(bytes[off + 2]) << 16 | UInt32(bytes[off + 3]) << 24;
                    const UInt32 supported = UInt32(bytes[off + 4]) | UInt32(bytes[off + 5]) << 8 |
                                             UInt32(bytes[off + 6]) << 16 | UInt32(bytes[off + 7]) << 24;
                    if (id == attrId) {
                        matched = true;
                        readable = (supported & kCapDataReadableMask) == kCapDataReadableMask;
                        break;
                    }
                }
            }
        }
        result->release();
        if (matched)
            return readable;
    }
    return false;
}

bool evaluateOtherModeAttr(WMI *wmi, UInt32 attrId, UInt32 *result) {
    OSNumber *in = OSNumber::withNumber(static_cast<uint64_t>(attrId), 32);
    if (in == nullptr)
        return false;
    const IOReturn ret = wmi->evaluateInteger(LENOVO_OTHER_MODE_METHOD, 0, kOtherModeGetMethod, result, in, true);
    in->release();
    return ret == kIOReturnSuccess;
}
} // namespace

bool queryLenovoOtherModeFanRPM(WMI *wmi, UInt32 fanId, UInt32 *result, LenovoOtherModeCache &cache) {
    if (!wmi || !result || fanId > 1 || !wmi->hasMethod(LENOVO_OTHER_MODE_METHOD))
        return false;
    if (!cache.fansProbed) {
        cache.fansProbed = true;
        unsigned found = 0;
        for (UInt32 candidate : kOtherModeFanAttrCandidates) {
            if (found >= 2)
                break;
            if (capData00HasReadableAttr(wmi, candidate))
                cache.fanAttrs[found++] = candidate;
        }
    }
    const UInt32 attrId = cache.fanAttrs[fanId];
    if (attrId == 0)
        return false;
    return evaluateOtherModeAttr(wmi, attrId, result);
}

bool queryLenovoOtherModeTemperature(WMI *wmi, UInt32 attrId, UInt32 *result, UInt8 &state) {
    if (!wmi || !result || !wmi->hasMethod(LENOVO_OTHER_MODE_METHOD))
        return false;
    if (state == 0)
        state = capData00HasReadableAttr(wmi, attrId) ? 2 : 1;
    if (state != 2)
        return false;
    return evaluateOtherModeAttr(wmi, attrId, result) && *result < 125;
}

OSDefineMetaClassAndStructors(IdeaWMIOtherMode, ReYogaWMI);

void IdeaWMIOtherMode::processWMI() {
    setProperty("Feature", feature);
    UInt32 value = 0;
    fanCount = 0;
    if (getFanSpeed(0, &value)) {
        setProperty("Fan1Speed", value, 32);
        fanCount = 1;
    }
    if (getFanSpeed(1, &value)) {
        setProperty("Fan2Speed", value, 32);
        fanCount = 2;
    }
    if (fanCount)
        setProperty("Fan number", fanCount, 32);
    if (getCPUTemperature(&value))
        setProperty("CPUTemp", value, 32);
    if (getGPUTemperature(&value))
        setProperty("GPUTemp", value, 32);
}

bool IdeaWMIOtherMode::getFanSpeed(UInt32 fanId, UInt32 *result) {
    return queryLenovoOtherModeFanRPM(YWMI, fanId, result, cache);
}

bool IdeaWMIOtherMode::getCPUTemperature(UInt32 *result) {
    return queryLenovoOtherModeTemperature(YWMI, kOtherModeCPUTempAttr, result, cache.cpuTempState);
}

bool IdeaWMIOtherMode::getGPUTemperature(UInt32 *result) {
    return queryLenovoOtherModeTemperature(YWMI, kOtherModeGPUTempAttr, result, cache.gpuTempState);
}

OSDefineMetaClassAndStructors(IdeaWMIHotkey, ReYogaWMI);

const char *IdeaWMIHotkey::registerEvent(OSString *guid, UInt32 id) {
    if (!guid || !guid->isEqualTo(LENOVO_FN_KEYS_WMI_EVENT))
        return nullptr;
    fnKeyEvent = id;
    return feature;
}

void IdeaWMIHotkey::ACPIEvent(UInt32 argument) {
    if (argument != fnKeyEvent) {
        super::ACPIEvent(argument);
        return;
    }
    OSObject *result = nullptr;
    if (YWMI && YWMI->getEventData(argument, &result)) {
        if (auto number = OSDynamicCast(OSNumber, result)) {
            const UInt32 code = number->unsigned32BitValue();
            setProperty("LastFnKeyEvent", code, 32);
            if (code == kFnKeyPerformanceToggle || code == kFnKeyModePicker)
                atomic_store_explicit(&thermalRefreshPending, true, memory_order_release);
            DebugLog("Super Hotkey Fn-key event: 0x%x", code);
        }
    }
    OSSafeReleaseNULL(result);
}

bool IdeaWMIHotkey::consumeThermalRefresh() {
    return atomic_exchange_explicit(&thermalRefreshPending, false, memory_order_acq_rel);
}

void IdeaWMIHotkey::processWMI() {
    atomic_init(&thermalRefreshPending, false);
    setProperty("Feature", feature);
    UInt32 version = 0;
    OSNumber *micQuery = OSNumber::withNumber(kSuperHotkeyMicQuery, 32);
    if (micQuery != nullptr) {
        if (YWMI->evaluateInteger(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyVersionMethod, &version, micQuery, true) == kIOReturnSuccess)
            micMuteLEDSupport = (version == kSuperHotkeyMicSupported);
        micQuery->release();
    }
    version = 0;
    OSNumber *audioQuery = OSNumber::withNumber(kSuperHotkeyAudioQuery, 32);
    if (audioQuery != nullptr) {
        if (YWMI->evaluateInteger(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyVersionMethod, &version, audioQuery, true) == kIOReturnSuccess)
            muteLEDSupport = (version == kSuperHotkeyAudioSupported);
        audioQuery->release();
    }
    setProperty("MicMuteLEDSupport", micMuteLEDSupport);
    setProperty("MuteLEDSupport", muteLEDSupport);
}

bool IdeaWMIHotkey::setMuteLED(bool muted) {
    if (!muteLEDSupport || !YWMI)
        return false;
    const UInt8 payload[4] = {static_cast<UInt8>(muted ? 4 : 5), 0, 0, 0};
    OSData *in = OSData::withBytes(payload, sizeof(payload));
    if (!in)
        return false;
    OSObject *result = nullptr;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyLEDMethod, &result, in, true);
    in->release();
    OSSafeReleaseNULL(result);
    return ret == kIOReturnSuccess;
}

bool IdeaWMIHotkey::setMicMuteLED(bool muted) {
    if (!micMuteLEDSupport || !YWMI)
        return false;
    const UInt8 payload[4] = {static_cast<UInt8>(muted ? 1 : 2), 0, 0, 0};
    OSData *in = OSData::withBytes(payload, sizeof(payload));
    if (!in)
        return false;
    OSObject *result = nullptr;
    const IOReturn ret = YWMI->evaluateMethod(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyLEDMethod, &result, in, true);
    in->release();
    OSSafeReleaseNULL(result);
    return ret == kIOReturnSuccess;
}
