//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/6/23.
//  Copyright © 2020 Zhen. All rights reserved.
#include "IdeaWMI.hpp"
#include "../ControlValidation.hpp"

ReYogaWMI *ReYogaWMI::withIdeaWMI(WMI *provider) {
    ReYogaWMI *dev = nullptr;

    if ((provider->hasMethod(GSENSOR_WMI_EVENT, ACPI_WMI_EVENT) && provider->hasMethod(GSENSOR_DATA_WMI_METHOD)) ||
        (provider->hasMethod(GSENSOR_WMI_EVENT_EXT, ACPI_WMI_EVENT) &&
         provider->hasMethod(GSENSOR_DATA_WMI_METHOD_EXT))) {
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
// Lenovo OtherMode WMxx method IDs: 17 reads attribute, 18 writes attribute.
// Attribute dword packs device, feature, mode, type in descending byte order.
// See LenovoLegionToolkit OtherMode feature protocol; writes remain cap/mode gated.
constexpr UInt32 kOtherModeGetMethod = 17U;
constexpr UInt32 kOtherModeSetMethod = 18U;
// Device 4, feature 3, mode 0, types 1..4 are candidate target/RPM attributes;
// discovery validates meaning/support instead of assuming one universal fan map.
constexpr UInt32 kOtherModeFanAttrCandidates[4] = {0x04030001U, 0x04030002U, 0x04030003U, 0x04030004U};
// Device 4/feature 2 full-speed Boolean; temperature device 5 uses feature 4 CPU,
// feature 5 GPU, mode/type zero. Values are firmware attributes, not EC offsets.
constexpr UInt32 kOtherModeFanFullSpeedAttr = 0x04020000U;
constexpr UInt32 kOtherModeCPUTempAttr = 0x05040000U;
constexpr UInt32 kOtherModeGPUTempAttr = 0x05050000U;
// CPU power limits are device 1 with the feature IDs in IdeaWMI.hpp and type 0. The mode byte is a
// Game Zone thermal mode, or 0 for a value that applies in every mode.
constexpr UInt8 kOtherModeDeviceCPU = 0x01U;
constexpr UInt8 kOtherModeAllModes = 0x00U;
constexpr UInt8 kOtherModeCustomMode = static_cast<UInt8>(kGameZoneThermalModeCustom);
constexpr UInt8 kOtherModeTypeValue = 0x00U;
// Capability cumulative requirements: bit 0 valid, bits 0..1 readable,
// bits 0..2 writable. Do not equate any nonzero support word with write access.
constexpr UInt32 kCapDataValidMask = 0x1U;
constexpr UInt32 kCapDataReadableMask = 0x3U;
constexpr UInt32 kCapDataWritableMask = 0x7U;
// Defensive parser ceilings: CAPDATA00 64, CAPDATA01 128, FAN_TEST 8 records;
// these bound malformed firmware work and are not physical-device limits.
constexpr UInt8 kCapDataMaxInstances = 64U;
constexpr UInt8 kCapData01MaxInstances = 128U;
constexpr UInt32 kFanTestMaxFans = 8U;
// CAPDATA01 scans before a record that never reads is skipped like one that is not there.
constexpr UInt8 kCapData01ProbeAttempts = 5U;
// OtherMode fan attribute scale: one firmware unit represents 100 RPM.
constexpr UInt32 kOtherModeFanDiv = 100U;
// Super Hotkey method 1 queries version/support, method 2 sets LED command.
// Mic query 20 expects support marker 25; audio query 26 expects marker 27.
// These marker values are firmware protocol codes, not Boolean replies.
constexpr UInt32 kSuperHotkeyVersionMethod = 1U;
constexpr UInt32 kSuperHotkeyLEDMethod = 2U;
constexpr UInt64 kSuperHotkeyMicQuery = 20ULL;
constexpr UInt32 kSuperHotkeyMicSupported = 25U;
constexpr UInt64 kSuperHotkeyAudioQuery = 26ULL;
constexpr UInt32 kSuperHotkeyAudioSupported = 27U;
// Lenovo FN_KEYS payload codes: 0x3d performance, 0x46 mode picker,
// 0x0c camera on, 0x0d camera off. Performance codes request refresh, not a write.
constexpr UInt32 kFnKeyPerformanceToggle = 0x3dU;
constexpr UInt32 kFnKeyModePicker = 0x46U;
constexpr UInt32 kFnKeyCameraOn = 0x0cU;
constexpr UInt32 kFnKeyCameraOff = 0x0dU;

inline UInt32 readLE32(const UInt8 *bytes) {
    return UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24);
}

inline void writeLE32(UInt8 *bytes, UInt32 value) {
    bytes[0] = static_cast<UInt8>(value & 0xFFU);
    bytes[1] = static_cast<UInt8>((value >> 8) & 0xFFU);
    bytes[2] = static_cast<UInt8>((value >> 16) & 0xFFU);
    bytes[3] = static_cast<UInt8>((value >> 24) & 0xFFU);
}

/* Pack four protocol bytes without host struct layout/endian assumptions. */
inline UInt32 makeOtherModeAttrId(UInt8 deviceId, UInt8 featureId, UInt8 modeId, UInt8 typeId) {
    return (UInt32(deviceId) << 24) | (UInt32(featureId) << 16) | (UInt32(modeId) << 8) | UInt32(typeId);
}

bool capData00GetAttrSupport(WMI *wmi, UInt32 attrId, UInt32 *supportedOut) {
    if (!wmi || !supportedOut)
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

        if (auto array = OSDynamicCast(OSArray, result)) {
            auto idObj = OSDynamicCast(OSNumber, array->getObject(0));
            auto supObj = OSDynamicCast(OSNumber, array->getObject(1));

            if (idObj && supObj && idObj->unsigned32BitValue() == attrId) {
                matched = true;
                *supportedOut = supObj->unsigned32BitValue();
            }
        } else if (auto data = OSDynamicCast(OSData, result)) {
            const unsigned length = data->getLength();
            const auto *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

            if (bytes && length >= 12 && (length % 12) == 0) {
                for (unsigned off = 0; length - off >= 12; off += 12) {
                    if (readLE32(bytes + off) == attrId) {
                        matched = true;
                        *supportedOut = readLE32(bytes + off + 4);
                        break;
                    }
                }
            }
        }

        result->release();

        if (matched)
            return true;
    }

    return false;
}

bool capData00HasReadableAttr(WMI *wmi, UInt32 attrId) {
    UInt32 supported = 0;

    return capData00GetAttrSupport(wmi, attrId, &supported) &&
           (supported & kCapDataReadableMask) == kCapDataReadableMask;
}

bool decodeWMIUInt32(OSObject *obj, UInt32 *out) {
    if (!obj || !out)
        return false;

    if (auto num = OSDynamicCast(OSNumber, obj)) {
        *out = num->unsigned32BitValue();

        return true;
    }

    if (auto data = OSDynamicCast(OSData, obj)) {
        const auto *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

        if (bytes && data->getLength() >= 4) {
            *out = readLE32(bytes);

            return true;
        }
    }

    return false;
}

bool evaluateOtherModeAttr(WMI *wmi, UInt32 attrId, UInt32 *result) {
    if (!wmi || !result)
        return false;
    // Upstream wmi_method_args_32 passes {arg0, arg1} as 8 little-endian bytes.
    UInt8 payload[8]{};
    writeLE32(payload, attrId);
    OSData *in = OSData::withBytes(payload, sizeof(payload));

    if (!in)
        return false;
    OSObject *obj = nullptr;
    const IOReturn ret = wmi->evaluateMethod(LENOVO_OTHER_MODE_METHOD, 0, kOtherModeGetMethod, &obj, in, true);
    in->release();
    const bool ok = ret == kIOReturnSuccess && decodeWMIUInt32(obj, result);
    OSSafeReleaseNULL(obj);

    return ok;
}

bool setOtherModeAttr(WMI *wmi, UInt32 attrId, UInt32 value) {
    if (!wmi)
        return false;
    UInt8 payload[8]{};
    writeLE32(payload, attrId);
    writeLE32(payload + 4, value);
    OSData *in = OSData::withBytes(payload, sizeof(payload));

    if (!in)
        return false;
    OSObject *obj = nullptr;
    const IOReturn ret = wmi->evaluateMethod(LENOVO_OTHER_MODE_METHOD, 0, kOtherModeSetMethod, &obj, in, true);
    in->release();

    if (ret != kIOReturnSuccess) {
        OSSafeReleaseNULL(obj);

        return false;
    }

    if (!obj)
        return true;
    UInt32 status = 0;
    const bool ok = decodeWMIUInt32(obj, &status) && (status == 0 || status == 1);
    OSSafeReleaseNULL(obj);

    return ok;
}

bool querySuperHotkeyVersion(WMI *wmi, UInt32 queryId, UInt32 *versionOut) {
    if (!wmi || !versionOut)
        return false;
    // Linux lenovo-wmi-hotkey-utilities passes a 4-byte LE buffer for CreateDWordField(Arg2, Zero, ...).
    UInt8 payload[4]{};
    writeLE32(payload, queryId);
    OSData *dataIn = OSData::withBytes(payload, sizeof(payload));

    if (dataIn) {
        OSObject *obj = nullptr;
        const IOReturn ret =
            wmi->evaluateMethod(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyVersionMethod, &obj, dataIn, true);
        dataIn->release();
        const bool ok = ret == kIOReturnSuccess && decodeWMIUInt32(obj, versionOut);
        OSSafeReleaseNULL(obj);

        if (ok)
            return true;
    }

    OSNumber *numIn = OSNumber::withNumber(queryId, 32);

    if (numIn == nullptr)
        return false;
    OSObject *obj = nullptr;
    const IOReturn ret =
        wmi->evaluateMethod(LENOVO_SUPER_HOTKEY_METHOD, 0, kSuperHotkeyVersionMethod, &obj, numIn, true);
    numIn->release();
    const bool ok = ret == kIOReturnSuccess && decodeWMIUInt32(obj, versionOut);
    OSSafeReleaseNULL(obj);

    return ok;
}
} // namespace

bool queryLenovoCapData01(WMI *wmi, UInt32 attrId, LenovoCapData01 *out, bool *complete) {
    if (!wmi || !out)
        return false;
    *complete = true;
    const UInt8 count = wmi->getInstanceCount(LENOVO_CAPDATA01_DATA);

    if (!count || count > kCapData01MaxInstances)
        return false;

    for (UInt32 instance = 0; instance < count; ++instance) {
        OSObject *result = nullptr;

        if (wmi->queryBlock(LENOVO_CAPDATA01_DATA, instance, &result, true) != kIOReturnSuccess || !result) {
            OSSafeReleaseNULL(result);
            *complete = false;
            continue;
        }

        bool matched = false;

        if (auto array = OSDynamicCast(OSArray, result)) {
            auto idObj = OSDynamicCast(OSNumber, array->getObject(0));
            auto supObj = OSDynamicCast(OSNumber, array->getObject(1));
            auto defObj = OSDynamicCast(OSNumber, array->getObject(2));
            auto stepObj = OSDynamicCast(OSNumber, array->getObject(3));
            auto minObj = OSDynamicCast(OSNumber, array->getObject(4));
            auto maxObj = OSDynamicCast(OSNumber, array->getObject(5));

            if (idObj && supObj && defObj && stepObj && minObj && maxObj && idObj->unsigned32BitValue() == attrId) {
                out->id = idObj->unsigned32BitValue();
                out->supported = supObj->unsigned32BitValue();
                out->defaultValue = defObj->unsigned32BitValue();
                out->step = stepObj->unsigned32BitValue();
                out->minValue = minObj->unsigned32BitValue();
                out->maxValue = maxObj->unsigned32BitValue();
                matched = true;
            }
        } else if (auto data = OSDynamicCast(OSData, result)) {
            const unsigned length = data->getLength();
            const auto *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

            if (bytes && length >= 24 && (length % 24) == 0) {
                for (unsigned off = 0; length - off >= 24; off += 24) {
                    if (readLE32(bytes + off) == attrId) {
                        out->id = readLE32(bytes + off);
                        out->supported = readLE32(bytes + off + 4);
                        out->defaultValue = readLE32(bytes + off + 8);
                        out->step = readLE32(bytes + off + 12);
                        out->minValue = readLE32(bytes + off + 16);
                        out->maxValue = readLE32(bytes + off + 20);
                        matched = true;
                        break;
                    }
                }
            }
        }

        result->release();

        if (matched)
            return true;
    }

    return false;
}

bool queryLenovoFanTestData(WMI *wmi, const UInt32 fanAttrIds[2], LenovoFanRange out[2]) {
    if (!wmi || !fanAttrIds || !out)
        return false;
    out[0] = LenovoFanRange{};
    out[1] = LenovoFanRange{};

    if (!wmi->getInstanceCount(LENOVO_FAN_TEST_DATA))
        return false;
    OSObject *result = nullptr;

    if (wmi->queryBlock(LENOVO_FAN_TEST_DATA, 0, &result, true) != kIOReturnSuccess || !result) {
        OSSafeReleaseNULL(result);

        return false;
    }

    bool foundAny = false;

    if (auto data = OSDynamicCast(OSData, result)) {
        const unsigned length = data->getLength();
        const auto *bytes = static_cast<const UInt8 *>(data->getBytesNoCopy());

        if (bytes && length >= 4) {
            const UInt32 nr = readLE32(bytes);

            if (nr >= 1 && nr <= kFanTestMaxFans && length == 4U + 12U * nr) {
                const UInt8 *ids = bytes + 4U;
                const UInt8 *maxes = ids + 4U * nr;
                const UInt8 *mins = maxes + 4U * nr;

                for (UInt32 slot = 0; slot < 2; ++slot) {
                    const UInt32 targetType = fanAttrIds[slot] & 0xFFU;

                    if (targetType == 0)
                        continue;

                    for (UInt32 i = 0; i < nr; ++i) {
                        if (readLE32(ids + 4U * i) == targetType) {
                            const UInt32 maxRPM = readLE32(maxes + 4U * i);
                            const UInt32 minRPM = readLE32(mins + 4U * i);

                            if (maxRPM > 0 && minRPM <= maxRPM && maxRPM < ReYogaControl::kMaxValidFanRPM) {
                                out[slot].minRPM = minRPM;
                                out[slot].maxRPM = maxRPM;
                                out[slot].valid = true;
                                foundAny = true;
                            }

                            break;
                        }
                    }
                }
            }
        }
    }

    result->release();

    return foundAny;
}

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

bool queryLenovoOtherModeFanRange(WMI *wmi, UInt32 fanId, LenovoFanRange *range, LenovoOtherModeCache &cache) {
    if (!wmi || !range || fanId > 1)
        return false;

    if (!cache.fansProbed) {
        UInt32 dummy = 0;
        queryLenovoOtherModeFanRPM(wmi, 0, &dummy, cache);
    }

    if (!cache.fanRangesProbed) {
        cache.fanRangesProbed = true;
        queryLenovoFanTestData(wmi, cache.fanAttrs, cache.fanRanges);
    }

    if (!cache.fanRanges[fanId].valid)
        return false;
    *range = cache.fanRanges[fanId];

    return true;
}

bool supportsLenovoOtherModeFanTarget(WMI *wmi, UInt32 fanId, LenovoOtherModeCache &cache) {
    if (!wmi || fanId > 1 || !wmi->hasMethod(LENOVO_OTHER_MODE_METHOD))
        return false;

    if (cache.fanTargetSupport[fanId] == 0) {
        LenovoFanRange range{};
        UInt32 supported = 0;
        const bool ok = queryLenovoOtherModeFanRange(wmi, fanId, &range, cache) && cache.fanAttrs[fanId] != 0 &&
                        capData00GetAttrSupport(wmi, cache.fanAttrs[fanId], &supported) &&
                        (supported & kCapDataWritableMask) == kCapDataWritableMask;
        cache.fanTargetSupport[fanId] = ok ? 2 : 1;
    }

    return cache.fanTargetSupport[fanId] == 2;
}

bool setLenovoOtherModeFanTarget(WMI *wmi, UInt32 fanId, UInt32 targetRPM, LenovoOtherModeCache &cache) {
    if (!supportsLenovoOtherModeFanTarget(wmi, fanId, cache))
        return false;
    const LenovoFanRange &range = cache.fanRanges[fanId];

    if (targetRPM != 0 && (targetRPM < range.minRPM || targetRPM > range.maxRPM || (targetRPM % kOtherModeFanDiv) != 0))
        return false;

    if (!setOtherModeAttr(wmi, cache.fanAttrs[fanId], targetRPM))
        return false;
    cache.fanTargetRPM[fanId] = targetRPM;

    return true;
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

bool supportsLenovoOtherModeFanFullSpeed(WMI *wmi, LenovoOtherModeCache &cache) {
    if (!wmi || !wmi->hasMethod(LENOVO_OTHER_MODE_METHOD))
        return false;

    if (cache.fullSpeedState == 0) {
        UInt32 supported = 0;
        cache.fullSpeedState = (capData00GetAttrSupport(wmi, kOtherModeFanFullSpeedAttr, &supported) &&
                                (supported & kCapDataWritableMask) == kCapDataWritableMask)
                                   ? 2
                                   : 1;
    }

    return cache.fullSpeedState == 2;
}

bool getLenovoOtherModeFanFullSpeed(WMI *wmi, bool *enabled, LenovoOtherModeCache &cache) {
    if (!enabled || !supportsLenovoOtherModeFanFullSpeed(wmi, cache))
        return false;
    UInt32 value = 0;

    if (!evaluateOtherModeAttr(wmi, kOtherModeFanFullSpeedAttr, &value))
        return false;
    *enabled = (value & 1U) != 0;

    return true;
}

bool setLenovoOtherModeFanFullSpeed(WMI *wmi, bool enable, LenovoOtherModeCache &cache) {
    if (!supportsLenovoOtherModeFanFullSpeed(wmi, cache))
        return false;

    return setOtherModeAttr(wmi, kOtherModeFanFullSpeedAttr, enable ? 1U : 0U);
}

bool queryLenovoOtherModePowerLimit(WMI *wmi, UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4],
                                    bool *writable, bool *customModeOnly, LenovoOtherModePowerCache &cache) {
    if (!wmi || !range || !writable || !customModeOnly ||
        featureId == 0 || featureId > kOtherModeCPUFeatureCount ||
        !wmi->hasMethod(LENOVO_OTHER_MODE_METHOD))
        return false;
    *writable = false;
    *customModeOnly = false;

    if (!cache.probed) {
        bool scansComplete = true;
        const UInt8 cdModes[2] = {kOtherModeCustomMode, kOtherModeAllModes};

        for (UInt8 mode : cdModes) {
            LenovoCapData01 cap{};
            bool complete = false;
            const bool found = queryLenovoCapData01(
                wmi, makeOtherModeAttrId(kOtherModeDeviceCPU, featureId, mode, kOtherModeTypeValue), &cap, &complete);

            if (found && (cap.supported & kCapDataValidMask) != 0) {
                cache.cap = cap;
                cache.cdModeId = mode;
                cache.hasCapData = true;
                break;
            }

            // A record that could not be read may be the one wanted, so only the last scan goes on without it.
            if (!found && !complete && cache.failedProbes + 1 < kCapData01ProbeAttempts) {
                scansComplete = false;
                break;
            }
        }

        cache.probed = cache.hasCapData || scansComplete;

        if (!cache.probed)
            ++cache.failedProbes;
    }

    if (!cache.hasCapData)
        return false;

    if (!cache.cvModeFound) {
        const bool allModesFirst = cache.cdModeId == kOtherModeAllModes;
        const UInt8 cvModes[2] = {allModesFirst ? kOtherModeAllModes : kOtherModeCustomMode,
                                  allModesFirst ? kOtherModeCustomMode : kOtherModeAllModes};
        UInt32 sample = 0;

        for (UInt8 mode : cvModes) {
            if (evaluateOtherModeAttr(
                    wmi, makeOtherModeAttrId(kOtherModeDeviceCPU, featureId, mode, kOtherModeTypeValue), &sample) &&
                sample > 0) {
                cache.cvModeId = mode;
                cache.cvModeFound = true;
                break;
            }
        }

        if (!cache.cvModeFound)
            return false;
    } else if (!cache.valueWritten && cache.cdModeId == kOtherModeCustomMode && cache.cvModeId == kOtherModeAllModes &&
               activeThermalMode == kGameZoneThermalModeCustom) {
        UInt32 sample = 0;

        if (evaluateOtherModeAttr(
                wmi, makeOtherModeAttrId(kOtherModeDeviceCPU, featureId, kOtherModeCustomMode, kOtherModeTypeValue),
                &sample) &&
            sample > 0)
            cache.cvModeId = kOtherModeCustomMode;
    }

    UInt32 current = 0;
    const bool useActiveMode =
        cache.cvModeId != kOtherModeAllModes && activeThermalMode != 0 && activeThermalMode <= UINT8_MAX;
    const bool readOk =
        (useActiveMode &&
         evaluateOtherModeAttr(wmi,
                               makeOtherModeAttrId(kOtherModeDeviceCPU, featureId,
                                                   static_cast<UInt8>(activeThermalMode), kOtherModeTypeValue),
                               &current)) ||
        evaluateOtherModeAttr(
            wmi, makeOtherModeAttrId(kOtherModeDeviceCPU, featureId, cache.cvModeId, kOtherModeTypeValue), &current);

    if (!readOk)
        return false;
    const bool validRange = cache.cap.step > 0 && cache.cap.minValue < cache.cap.maxValue;
    const bool hasSet = (cache.cap.supported & kCapDataWritableMask) == kCapDataWritableMask && validRange;

    if (hasSet) {
        // Firmware accepts writes only in Custom, or in any mode for a mode-independent capability.
        const bool allowsWrite = activeThermalMode != 0 ? activeThermalMode == kGameZoneThermalModeCustom
                                                        : cache.cdModeId == kOtherModeAllModes;

        if (allowsWrite)
            *writable = true;
        else
            *customModeOnly = true;
    }

    range[0] = current;
    range[1] = cache.cap.step;
    range[2] = cache.cap.minValue;
    range[3] = cache.cap.maxValue;

    return true;
}

bool setLenovoOtherModePowerLimit(WMI *wmi, UInt8 featureId, UInt32 watts, UInt32 activeThermalMode,
                                  LenovoOtherModePowerCache &cache) {
    UInt32 range[4]{};
    bool writable = false;
    bool customModeOnly = false;

    if (!queryLenovoOtherModePowerLimit(wmi, featureId, activeThermalMode, range, &writable, &customModeOnly, cache) ||
        !writable)
        return false;

    if (!range[1] || watts < range[2] || watts > range[3] || (watts - range[2]) % range[1] != 0)
        return false;
    UInt8 modeId = cache.cvModeId;

    if (cache.cvModeId != kOtherModeAllModes && activeThermalMode != 0 && activeThermalMode <= UINT8_MAX)
        modeId = static_cast<UInt8>(activeThermalMode);
    const UInt32 attrId = makeOtherModeAttrId(kOtherModeDeviceCPU, featureId, modeId, kOtherModeTypeValue);

    // Reset has to return the attribute that was changed, so its ID stays fixed from here on.
    cache.valueWritten = true;

    if (!setOtherModeAttr(wmi, attrId, watts))
        return false;
    UInt32 readback = 0;

    return evaluateOtherModeAttr(wmi, attrId, &readback) && readback == watts;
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
    LenovoFanRange range{};

    if (getFanRange(0, &range)) {
        setProperty("Fan1MinRPM", range.minRPM, 32);
        setProperty("Fan1MaxRPM", range.maxRPM, 32);
    }

    if (getFanRange(1, &range)) {
        setProperty("Fan2MinRPM", range.minRPM, 32);
        setProperty("Fan2MaxRPM", range.maxRPM, 32);
    }

    if (getCPUTemperature(&value))
        setProperty("CPUTemp", value, 32);

    if (getGPUTemperature(&value))
        setProperty("GPUTemp", value, 32);
}

bool IdeaWMIOtherMode::getFanSpeed(UInt32 fanId, UInt32 *result) {
    return queryLenovoOtherModeFanRPM(YWMI, fanId, result, cache);
}

bool IdeaWMIOtherMode::getFanRange(UInt32 fanId, LenovoFanRange *range) {
    return queryLenovoOtherModeFanRange(YWMI, fanId, range, cache);
}

bool IdeaWMIOtherMode::supportsFanTarget(UInt32 fanId) {
    return supportsLenovoOtherModeFanTarget(YWMI, fanId, cache);
}

bool IdeaWMIOtherMode::setFanTarget(UInt32 fanId, UInt32 targetRPM) {
    return setLenovoOtherModeFanTarget(YWMI, fanId, targetRPM, cache);
}

UInt32 IdeaWMIOtherMode::getFanTarget(UInt32 fanId) const {
    return fanId < 2 ? cache.fanTargetRPM[fanId] : 0;
}

bool IdeaWMIOtherMode::getCPUTemperature(UInt32 *result) {
    return queryLenovoOtherModeTemperature(YWMI, kOtherModeCPUTempAttr, result, cache.cpuTempState);
}

bool IdeaWMIOtherMode::getGPUTemperature(UInt32 *result) {
    return queryLenovoOtherModeTemperature(YWMI, kOtherModeGPUTempAttr, result, cache.gpuTempState);
}

bool IdeaWMIOtherMode::supportsFanFullSpeed() {
    return supportsLenovoOtherModeFanFullSpeed(YWMI, cache);
}

bool IdeaWMIOtherMode::getFanFullSpeed(bool *enabled) {
    return getLenovoOtherModeFanFullSpeed(YWMI, enabled, cache);
}

bool IdeaWMIOtherMode::setFanFullSpeed(bool enable) {
    return setLenovoOtherModeFanFullSpeed(YWMI, enable, cache);
}

bool IdeaWMIOtherMode::getOtherModePowerLimit(UInt8 featureId, UInt32 activeThermalMode, UInt32 range[4],
                                              bool *writable, bool *customModeOnly) {
    if (featureId != 0x01U && featureId != 0x02U)
        return false;

    return queryLenovoOtherModePowerLimit(YWMI, featureId, activeThermalMode, range, writable, customModeOnly,
                                          cache.powerCache[featureId - 1U]);
}

bool IdeaWMIOtherMode::setOtherModePowerLimit(UInt8 featureId, UInt32 watts, UInt32 activeThermalMode) {
    if (featureId != 0x01U && featureId != 0x02U)
        return false;

    return setLenovoOtherModePowerLimit(YWMI, featureId, watts, activeThermalMode, cache.powerCache[featureId - 1U]);
}

OSDefineMetaClassAndStructors(IdeaWMIHotkey, ReYogaWMI);

bool IdeaWMIHotkey::init(OSDictionary *dictionary) {
    if (!super::init(dictionary))
        return false;
    atomic_init(&thermalRefreshPending, false);

    return true;
}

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
            else if (code == kFnKeyCameraOn)
                setProperty("CameraShutterActive", false);
            else if (code == kFnKeyCameraOff)
                setProperty("CameraShutterActive", true);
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

    if (querySuperHotkeyVersion(YWMI, static_cast<UInt32>(kSuperHotkeyMicQuery), &version))
        micMuteLEDSupport = (version == kSuperHotkeyMicSupported);
    version = 0;

    if (querySuperHotkeyVersion(YWMI, static_cast<UInt32>(kSuperHotkeyAudioQuery), &version))
        muteLEDSupport = (version == kSuperHotkeyAudioSupported);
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
