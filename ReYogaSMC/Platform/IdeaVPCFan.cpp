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
    if (fan && !legionBridge && !nativeProfile && wmig && !wmio && wmig->fanCount > 0 && fan >= wmig->fanCount)
        return kIOReturnUnsupported;

    const unsigned sensorIndex = fan == 0 ? ReYogaSensor::Fan1 : ReYogaSensor::Fan2;
    UInt32 readRPM = 0;
    bool gotRPM = false;

    if (legionBridge && ec) {
        const char *bridgeMethod = ReYogaSensor::descriptors[sensorIndex].bridgeMethod;
        UInt32 raw = 0;
        if (ec->evaluateInteger(bridgeMethod, &raw) == kIOReturnSuccess && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM && nativeProfile && evaluateProfileField(sensorIndex, readRPM) && readRPM < ReYogaControl::kMaxValidFanRPM)
        gotRPM = true;

    if (!gotRPM && wmig) {
        UInt32 raw = 0;
        bool ok = wmig->hasFanMethod
                      ? wmig->getFanSpeed(fan, &raw)
                      : wmig->getGameZoneData(fan == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, &raw);
        if (!ok)
            ok = wmig->getOtherModeFanSpeed(fan, &raw);
        if (ok && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM && wmio) {
        UInt32 raw = 0;
        if (wmio->getFanSpeed(fan, &raw) && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM || readRPM >= ReYogaControl::kMaxValidFanRPM || readRPM == 0xFFFF) {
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
    if (!wmiFanManualModified)
        return;
    bool allRestored = true;
    bool supported[2]{false, false};
    UInt32 targets[2]{0, 0};
    for (UInt32 fan = 0; fan < 2; ++fan) {
        if (wmig && wmig->supportsFanTarget(fan)) {
            supported[fan] = true;
            if (!wmig->setFanTarget(fan, 0))
                allRestored = false;
            targets[fan] = wmig->getFanTarget(fan);
        } else if (wmio && wmio->supportsFanTarget(fan)) {
            supported[fan] = true;
            if (!wmio->setFanTarget(fan, 0))
                allRestored = false;
            targets[fan] = wmio->getFanTarget(fan);
        }
    }
    if (allRestored)
        wmiFanManualModified = false;
    setProperty("FanControlMode", static_cast<UInt32>((targets[0] > 0 || targets[1] > 0) ? 1 : 0), 32);
    if (supported[0])
        setProperty("Fan1TargetRPM", targets[0], 32);
    if (supported[1])
        setProperty("Fan2TargetRPM", targets[1], 32);
}
