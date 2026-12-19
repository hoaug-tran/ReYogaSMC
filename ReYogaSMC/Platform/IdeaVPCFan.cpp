// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.

#include "IdeaVPC.hpp"
#include "SensorDescriptors.hpp"
#include "../WMI/IdeaWMI.hpp"

void IdeaVPC::initPlatformControls() {
    // Raw EC MMIO fan-curve writing is retired; firmware owns fan tables on IdeaVPC.
}

void IdeaVPC::exitPlatformControls() {
}

IOReturn IdeaVPC::accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]) {
    (void)fan;
    (void)request;
    (void)output;
    return kIOReturnUnsupported;
}

IOReturn IdeaVPC::accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) {
    (void)fan;
    (void)request;
    (void)output;
    return kIOReturnUnsupported;
}

IOReturn IdeaVPC::readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) {
    if (fan > 1)
        return kIOReturnBadArgument;
    if (safeMode)
        return kIOReturnUnsupported;
    if (fan && !legionBridge && !nativeProfile && wmig && wmig->fanCount > 0 && fan >= wmig->fanCount)
        return kIOReturnUnsupported;

    const unsigned sensorIndex = fan == 0 ? ReYogaSensor::Fan1 : ReYogaSensor::Fan2;
    UInt32 readRPM = 0;
    bool gotRPM = false;

    if (legionBridge && ec) {
        const char *bridgeMethod = ReYogaSensor::descriptors[sensorIndex].bridgeMethod;
        UInt32 raw = 0;
        if (ec->evaluateInteger(bridgeMethod, &raw) == kIOReturnSuccess && raw < 20000) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM && nativeProfile) {
        const char *path = nativeProfile->fields[sensorIndex];
        if (path && path[0] != '\0') {
            const char *leaf = ReYogaFirmware::leafName(path);
            UInt32 raw = 0;
            bool ok = false;
            if (ec && leaf[0] != '\0')
                ok = ec->evaluateInteger(leaf, &raw) == kIOReturnSuccess;
            if (!ok && vpc && leaf[0] != '\0')
                ok = vpc->evaluateInteger(leaf, &raw) == kIOReturnSuccess;
            if (!ok && leaf != path) {
                if (ec)
                    ok = ec->evaluateInteger(path, &raw) == kIOReturnSuccess;
                if (!ok && vpc)
                    ok = vpc->evaluateInteger(path, &raw) == kIOReturnSuccess;
            }
            if (ok && ReYogaFirmware::validSample(sensorIndex, raw, nativeProfile->scales[sensorIndex], readRPM) && readRPM < 20000)
                gotRPM = true;
        }
    }

    if (!gotRPM && wmig) {
        UInt32 raw = 0;
        const bool ok = wmig->hasFanMethod
                            ? wmig->getFanSpeed(fan, &raw)
                            : wmig->getGameZoneData(fan == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, &raw);
        if (ok && raw < 20000) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM || readRPM >= 20000 || readRPM == 0xFFFF) {
        rpm = 0;
        if (control)
            *control = 0xff;
        return kIOReturnUnderrun;
    }

    rpm = readRPM;
    if (control)
        *control = 0xff;
    return kIOReturnSuccess;
}

void IdeaVPC::restorePlatformFans() {
}
