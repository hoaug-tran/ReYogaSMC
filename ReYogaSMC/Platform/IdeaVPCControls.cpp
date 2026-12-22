// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.

#include "IdeaVPC.hpp"
#include "ControlRequest.hpp"
#include "../WMI/IdeaWMI.hpp"

void IdeaVPC::setPropertiesGated(OSObject *props) {
    OSDictionary *dict = OSDynamicCast(OSDictionary, props);
    if (!dict)
        return;
    if (safeMode) {
        AlwaysLog("Ignoring property request while safe mode is enabled");
        return;
    }
    if (auto request = OSDynamicCast(OSDictionary, dict->getObject("ControlRequest"))) {
        controlRequest(request);
        return;
    }
    if (auto value = OSDynamicCast(OSBoolean, dict->getObject("DetailedTelemetry"))) {
        detailedTelemetry = value->getValue();
        setProperty("DetailedTelemetry", detailedTelemetry);
        AlwaysLog("diagnostics detailedTelemetry=%d", detailedTelemetry);
        return;
    }
    if (dict->getObject("RefreshSensors")) {
        updateTelemetry();
        return;
    }

    OSCollectionIterator *i = OSCollectionIterator::withCollection(dict);

    if (i) {
        while (OSString *key = OSDynamicCast(OSString, i->getNextObject())) {
            auto features = OSDynamicCast(OSDictionary, getProperty("FeatureStatus"));
            if (features && features->getObject(key->getCStringNoCopy())) {
                auto request = OSDictionary::withCapacity(3);
                if (request) {
                    char requestID[32];
                    snprintf(requestID, sizeof(requestID), "legacy-%llu", sampleSequence);
                    auto id = OSString::withCString(requestID);
                    if (id) {
                        request->setObject("RequestID", id);
                        request->setObject("Property", key);
                        request->setObject("Value", dict->getObject(key));
                        controlRequest(request);
                        id->release();
                    }
                    request->release();
                }
                continue;
            }
            if (key->isEqualTo(alwaysOnUSBPrompt)) {
                OSBoolean *bval = OSDynamicCast(OSBoolean, dict->getObject(alwaysOnUSBPrompt));
                OSNumber *nval = OSDynamicCast(OSNumber, dict->getObject(alwaysOnUSBPrompt));
                if (nval != nullptr)
                    setAlwaysOnUSBState(nval->unsigned32BitValue());
                else if (bval != nullptr)
                    setAlwaysOnUSBState(bval->getValue() ? 1 : 0);
                else
                    AlwaysLog(valueInvalid, alwaysOnUSBPrompt);
            } else if (key->isEqualTo(ECLockPrompt)) {
                auto value = ReYogaProperty::get<OSBoolean>(dict, ECLockPrompt);
                if (value == nullptr) {
                    AlwaysLog(valueInvalid, ECLockPrompt);
                    continue;
                }
                if (value->getValue())
                    continue;

                ECLock = false;
                AlwaysLog("direct VPC EC manipulation is unlocked");
            } else if (key->isEqualTo(readECPrompt)) {
                if (ECLock)
                    continue;
                auto value = ReYogaProperty::get<OSNumber>(dict, readECPrompt);
                if (value == nullptr) {
                    AlwaysLog(valueInvalid, readECPrompt);
                    continue;
                }

                UInt32 result;
                UInt32 retries = 0;

                if (read_ec_data(value->unsigned32BitValue(), &result, &retries))
                    AlwaysLog("%s 0x%x result: 0x%x %d", readECPrompt, value->unsigned32BitValue(), result, retries);
                else
                    AlwaysLog("%s failed 0x%x %d", readECPrompt, value->unsigned32BitValue(), retries);
            } else if (key->isEqualTo(writeECPrompt)) {
                AlwaysLog("Raw VPC writes are unsupported; use a capability-checked control");
            } else if (key->isEqualTo(batteryPrompt)) {
                auto value = ReYogaProperty::get<OSBoolean>(dict, batteryPrompt);
                if (value == nullptr) {
                    AlwaysLog(valueInvalid, batteryPrompt);
                    continue;
                }
                conservationModeLock = value->getValue();
            } else if (key->isEqualTo(muteLEDPrompt)) {
                auto value = ReYogaProperty::get<OSBoolean>(dict, muteLEDPrompt);
                if (value == nullptr) {
                    AlwaysLog(valueInvalid, muteLEDPrompt);
                    continue;
                }
                setMuteLED(value->getValue());
            } else if (key->isEqualTo(micMuteLEDPrompt)) {
                auto value = ReYogaProperty::get<OSNumber>(dict, micMuteLEDPrompt);
                auto bval = OSDynamicCast(OSBoolean, dict->getObject(micMuteLEDPrompt));
                if (value != nullptr)
                    setMicMuteLED(value->unsigned32BitValue() != 0);
                else if (bval != nullptr)
                    setMicMuteLED(bval->getValue());
                else
                    AlwaysLog(valueInvalid, micMuteLEDPrompt);
            } else if (key->isEqualTo(updatePrompt)) {
                updateAll();
            } else if (key->isEqualTo(resetPrompt)) {
                updateKeyboardCapability();
                updateBatteryCapability();
            } else {
                setPropertyGated(key->getCStringNoCopy(), dict->getObject(key));
            }
        }
        i->release();
    }

    return;
}

bool IdeaVPC::toggleAlwaysOnUSB() {
    if (!alwaysOnUSBCap)
        return true;

    return setAlwaysOnUSBState(alwaysOnUSBMode ? 0 : 1);
}

bool IdeaVPC::setAlwaysOnUSBState(UInt32 state) {
    if (!alwaysOnUSBCap || state > 2 || (state == 2 && !alwaysOnUSBBatCap))
        return false;

    UInt32 result = 0;
    IOReturn ret = evaluateIntegerParam(setKeyboardMode, &result,
                                        state == 0 ? HACMD_AOUSB_OFF : HACMD_AOUSB_ON);
    if (ret == kIOReturnSuccess && alwaysOnUSBBatCap)
        ret = evaluateIntegerParam(setKeyboardMode, &result,
                                   state == 2 ? HACMD_AOUSBBAT_ON : HACMD_AOUSBBAT_OFF);
    updateKeyboard(false);
    if (ret != kIOReturnSuccess) {
        AlwaysLog(toggleError, alwaysOnUSBPrompt, ret);
        return false;
    }
    return alwaysOnUSBState == state;
}

bool IdeaVPC::setMuteLED(bool muted) {
    if (!muteLEDSupport || !wmih)
        return false;
    if (!wmih->setMuteLED(muted))
        return false;
    muteLEDState = muted;
    setProperty(muteLEDPrompt, muted);
    return true;
}

bool IdeaVPC::setMicMuteLED(bool muted) {
    if (!micMuteLEDSupport || !wmih)
        return false;
    if (!wmih->setMicMuteLED(muted))
        return false;
    micMuteLEDState = muted;
    setProperty(micMuteLEDPrompt, muted ? 2 : 0, 32);
    return true;
}

bool IdeaVPC::setLightingControl(bool enable, bool (IdeaWMIGameZone::*setter)(bool), bool (IdeaWMIGameZone::*getter)(bool *), bool &mode, const char *property) {
    if (!wmig)
        return false;
    bool ok = (wmig->*setter)(enable);
    bool actual = false;
    if (ok && (wmig->*getter)(&actual)) {
        mode = actual;
        setProperty(property, actual);
    } else {
        removeProperty(property);
    }
    return ok;
}

bool IdeaVPC::setYLogo(bool enable) {
    return setLightingControl(enable, &IdeaWMIGameZone::setYLogoStatus, &IdeaWMIGameZone::getYLogoStatus, yLogoMode, yLogoPrompt);
}

bool IdeaVPC::setPortLighting(bool enable) {
    return setLightingControl(enable, &IdeaWMIGameZone::setPortLightingStatus, &IdeaWMIGameZone::getPortLightingStatus, portLightingMode, portLightingPrompt);
}

bool IdeaVPC::toggleBatteryMode(bool &current, bool &other, bool (IdeaVPC::*disableOther)(),
                                UInt32 defaultOn, UInt32 defaultOff, const char *acpiOn, const char *acpiOff,
                                const char *prompt, bool emitBatteryNotification) {
    if (!current && other && !(this->*disableOther)())
        return false;
    UInt32 firmwareResult = 0;
    UInt32 command = current ? defaultOff : defaultOn;
    auto schema = OSDynamicCast(OSNumber, getProperty("BatteryStateSchemaVersion"));
    if (schema && schema->unsigned32BitValue() >= 2) {
        if (schema->unsigned32BitValue() < 4 || !ec ||
            ec->evaluateInteger(current ? acpiOff : acpiOn, &command) != kIOReturnSuccess)
            return false;
    }
    setProperty("BatteryCommand", command, 32);
    IOReturn ret = evaluateIntegerParam(setBatteryMode, &firmwareResult, command);
    setProperty("BatteryCommandResult", firmwareResult, 32);
    if (ret != kIOReturnSuccess || firmwareResult != 0) {
        AlwaysLog("SBMC firmware status=0x%x", firmwareResult);
        AlwaysLog(toggleError, prompt, ret);
        return false;
    }

    current = !current;
    DebugLog(toggleSuccess, prompt, (current ? defaultOn : defaultOff), (current ? "on" : "off"));
    setProperty(prompt, current);

    updateBattery(false);
    if (emitBatteryNotification)
        notifyBattery();
    return true;
}

bool IdeaVPC::toggleConservation() {
    return toggleBatteryMode(conservationMode, rapidChargeMode, &IdeaVPC::toggleRapidCharge,
                             BMCMD0_CONSERVATION_ON, BMCMD0_CONSERVATION_OFF, "RYCO", "RYCF",
                             conservationPrompt, true);
}

bool IdeaVPC::toggleRapidCharge() {
    if (!rapidChargeCap)
        return false;
    return toggleBatteryMode(rapidChargeMode, conservationMode, &IdeaVPC::toggleConservation,
                             BMCMD0_RAPIDCHARGE_ON, BMCMD0_RAPIDCHARGE_OFF, "RYRO", "RYRF",
                             rapidChargePrompt, false);
}

bool IdeaVPC::setBacklight(UInt32 level) {
    if (!backlightCap)
        return true;

    if (kbdBacklightType != 0) {
        if (level > 2)
            return false;
        const UInt32 cmd = (level << 16) | (UInt32(kbdBacklightType) << 4) | KBD_BL_COMMAND_SET;
        IOReturn ret = evaluateIntegerParam(kbdBacklightControl, nullptr, cmd);
        if (ret != kIOReturnSuccess) {
            AlwaysLog(toggleError, backlightPrompt, ret);
            return false;
        }
        backlightLevel = level;
        setProperty(backlightPrompt, backlightLevel, 32);
        return true;
    }

    IOReturn ret = evaluateIntegerParam(setKeyboardMode, nullptr, level ? HACMD_BACKLIGHT_ON : HACMD_BACKLIGHT_OFF);
    if (ret != kIOReturnSuccess) {
        AlwaysLog(toggleError, backlightPrompt, ret);
        return false;
    }

    if (level && backlightLevel)
        // Preserve low / high level on non keyboard triggered events
        backlightLevel -= 1;
    // Don't update internal value since it will trigger another event
    DebugLog(toggleSuccess, backlightPrompt, (backlightLevel ? HACMD_BACKLIGHT_ON : HACMD_BACKLIGHT_OFF), (backlightLevel ? "on" : "off"));
    return true;
}

bool IdeaVPC::setFnLock(bool enable) {
    if (!FnlockCap)
        return true;

    IOReturn ret = evaluateIntegerParam(setKeyboardMode, nullptr, enable ? HACMD_FNLOCK_ON : HACMD_FNLOCK_OFF);
    if (ret != kIOReturnSuccess) {
        AlwaysLog(toggleError, FnKeyPrompt, ret);
        return false;
    }

    FnlockMode = enable;
    DebugLog(toggleSuccess, FnKeyPrompt, (FnlockMode ? HACMD_FNLOCK_ON : HACMD_FNLOCK_OFF), (FnlockMode ? "on" : "off"));
    setProperty(FnKeyPrompt, FnlockMode);

    notifyClient(0x11, FnlockMode);
    return true;
}

bool IdeaVPC::applyFanFullSpeed(bool enable) {
    UInt32 coolingCapability = 0;
    const bool gzBlocked = wmig && wmig->getGameZoneData(GAME_ZONE_WMI_CAP_FAN_COOLING, &coolingCapability) && coolingCapability == 0;
    if (!gzBlocked && wmig && wmig->supportsFanFullSpeed())
        return wmig->setFanFullSpeed(enable);
    if (wmig && wmig->supportsOtherModeFanFullSpeed())
        return wmig->setOtherModeFanFullSpeed(enable);
    if (wmio && wmio->supportsFanFullSpeed())
        return wmio->setFanFullSpeed(enable);
    return false;
}

IOReturn IdeaVPC::setControl(const char *key, OSObject *value) {
    auto flags = OSDynamicCast(OSDictionary, getProperty("FeatureStatus"));
    auto feature = flags ? OSDynamicCast(OSDictionary, flags->getObject(key)) : nullptr;
    if (!feature || feature->getObject("Available") != kOSBooleanTrue)
        return kIOReturnUnsupported;
    auto number = OSDynamicCast(OSNumber, value);
    auto boolean = OSDynamicCast(OSBoolean, value);
    if (number == nullptr && boolean == nullptr)
        return kIOReturnBadArgument;
    if (number != nullptr && number->unsigned64BitValue() > 0xffffffffULL)
        return kIOReturnBadArgument;
    UInt32 target = number != nullptr ? number->unsigned32BitValue() : (boolean->getValue() ? 1 : 0);
    if (!strcmp(key, "CPUPowerReset")) {
        if (number == nullptr || target != 0)
            return kIOReturnBadArgument;
        return restorePowerLimits() ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, "CPUBoostPower") || !strcmp(key, "CPUSustainedPower")) {
        if (number == nullptr || (!wmig && !wmio))
            return kIOReturnBadArgument;
        unsigned index = !strcmp(key, "CPUSustainedPower") ? 1 : 0;
        if (nativePowerLimitMask[index] || (powerLimitsSaved && powerLimitsUseNative)) {
            UInt32 activeThermalMode = 0;
            if (wmig && !wmig->getThermalMode(&activeThermalMode))
                return kIOReturnIOError;
            if (powerLimitsSaved && (!powerLimitsUseNative || activeThermalMode != powerLimitsProfile))
                return kIOReturnNotReady;
            const UInt8 featureId = index == 0 ? 0x01U : 0x02U;
            const UInt8 otherFeatureId = index == 0 ? 0x02U : 0x01U;
            UInt32 range[4] = {};
            bool writable = false, customModeOnly = false;
            const bool useWMIG = wmig && wmig->getOtherModePowerLimit(featureId, activeThermalMode, range, &writable, &customModeOnly);
            const bool useWMIO = !useWMIG && wmio && wmio->getOtherModePowerLimit(featureId, activeThermalMode, range, &writable, &customModeOnly);
            if ((!useWMIG && !useWMIO) || !writable)
                return kIOReturnUnsupported;
            if (!range[1] || range[2] > range[3] || target < range[2] || target > range[3] || (target - range[2]) % range[1])
                return kIOReturnBadArgument;
            if (!powerLimitsSaved) {
                UInt32 other[4] = {};
                bool otherWritable = false, otherCustomOnly = false;
                const bool otherQueried = useWMIG
                                              ? wmig->getOtherModePowerLimit(otherFeatureId, activeThermalMode, other, &otherWritable, &otherCustomOnly)
                                              : wmio->getOtherModePowerLimit(otherFeatureId, activeThermalMode, other, &otherWritable, &otherCustomOnly);
                if (!otherQueried)
                    return kIOReturnIOError;
                originalPowerLimits[index] = range[0];
                originalPowerLimits[1 - index] = other[0];
                powerLimitsProfile = activeThermalMode;
                powerLimitsUseNative = true;
                powerLimitsSaved = true;
            }
            const bool ok = useWMIG ? wmig->setOtherModePowerLimit(featureId, target, activeThermalMode)
                                    : wmio->setOtherModePowerLimit(featureId, target, activeThermalMode);
            return ok ? kIOReturnSuccess : kIOReturnIOError;
        }
        if (!wmig)
            return kIOReturnBadArgument;
        UInt32 currentProfile = 0;
        if (!wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile))
            return kIOReturnIOError;
        if (powerLimitsSaved && (powerLimitsUseNative || currentProfile != powerLimitsProfile))
            return kIOReturnNotReady;
        UInt32 range[4] = {};
        if (!wmig->getPowerLimit(index == 0 ? 3 : 5, range))
            return kIOReturnIOError;
        if (!range[1] || range[2] > range[3] || target < range[2] || target > range[3] || (target - range[2]) % range[1])
            return kIOReturnBadArgument;
        if (!powerLimitsSaved) {
            UInt32 other[4] = {};
            if (!wmig->getPowerLimit(index == 0 ? 5 : 3, other))
                return kIOReturnIOError;
            if (!wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &powerLimitsProfile))
                return kIOReturnIOError;
            originalPowerLimits[index] = range[0];
            originalPowerLimits[1 - index] = other[0];
            powerLimitsUseNative = false;
            powerLimitsSaved = true;
        }
        return wmig->setPowerLimit(index == 0 ? 4 : 6, target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, "CustomFanCurve"))
        return kIOReturnUnsupported;
    if (!strcmp(key, "FanControlMode")) {
        if (number == nullptr || target != 0)
            return number == nullptr ? kIOReturnBadArgument : kIOReturnUnsupported;
        const bool anySupported = (wmig && (wmig->supportsFanTarget(0) || wmig->supportsFanTarget(1))) ||
                                  (wmio && (wmio->supportsFanTarget(0) || wmio->supportsFanTarget(1)));
        if (!anySupported)
            return kIOReturnUnsupported;
        wmiFanManualModified = true;
        restorePlatformFans();
        return !wmiFanManualModified ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, "Fan1TargetRPM") || !strcmp(key, "Fan2TargetRPM")) {
        if (number == nullptr)
            return kIOReturnBadArgument;
        const UInt32 fan = !strcmp(key, "Fan1TargetRPM") ? 0 : 1;
        const bool useWMIG = wmig && wmig->supportsFanTarget(fan);
        const bool useWMIO = !useWMIG && wmio && wmio->supportsFanTarget(fan);
        if (!useWMIG && !useWMIO)
            return kIOReturnUnsupported;
        LenovoFanRange range{};
        const bool hasRange = useWMIG ? wmig->getFanRange(fan, &range) : wmio->getFanRange(fan, &range);
        if (!hasRange || (target != 0 && (target < range.minRPM || target > range.maxRPM || (target % 100U) != 0)))
            return kIOReturnBadArgument;
        const bool ok = useWMIG ? wmig->setFanTarget(fan, target) : wmio->setFanTarget(fan, target);
        if (!ok)
            return kIOReturnIOError;
        setProperty(key, target, 32);
        UInt32 t0 = (wmig && wmig->supportsFanTarget(0)) ? wmig->getFanTarget(0) : (wmio && wmio->supportsFanTarget(0)) ? wmio->getFanTarget(0) : 0;
        UInt32 t1 = (wmig && wmig->supportsFanTarget(1)) ? wmig->getFanTarget(1) : (wmio && wmio->supportsFanTarget(1)) ? wmio->getFanTarget(1) : 0;
        wmiFanManualModified = (t0 > 0 || t1 > 0);
        setProperty("FanControlMode", static_cast<UInt32>(wmiFanManualModified ? 1 : 0), 32);
        return kIOReturnSuccess;
    }
    if (!strcmp(key, smartFanPrompt)) {
        const bool allowedCustom = gzCustomThermalCap && target == 0xFFU;
        if (number == nullptr || (!allowedCustom && (target < 1 || target > 3)))
            return kIOReturnBadArgument;
        if (!gzSmartFanCap && supportsThermalProfiles())
            return setThermalProfile(target) ? kIOReturnSuccess : kIOReturnIOError;
        UInt32 currentProfile = 0;
        if (powerLimitsSaved && wmig &&
            (powerLimitsUseNative ? wmig->getThermalMode(&currentProfile) : wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile)) &&
            currentProfile != powerLimitsProfile) {
            if (target != powerLimitsProfile)
                return kIOReturnNotReady;
            if (!wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
                return kIOReturnIOError;
            setProperty(smartFanPrompt, target, 32);
            return restorePowerLimits() ? kIOReturnSuccess : kIOReturnIOError;
        }
        if (!restorePowerLimits())
            return kIOReturnIOError;
        auto currentFullFan = getProperty(fullFanPrompt);
        const bool keepFullFan = currentFullFan && currentFullFan == kOSBooleanTrue;
        if (!wmig || !wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
            return kIOReturnIOError;
        if (keepFullFan)
            applyFanFullSpeed(true);
        setProperty(smartFanPrompt, target, 32);
        return kIOReturnSuccess;
    }
    if (!strcmp(key, alwaysOnUSBStatePrompt)) {
        if (number == nullptr || target > 2)
            return kIOReturnBadArgument;
        return setAlwaysOnUSBState(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, backlightPrompt)) {
        if (number == nullptr || target > 2)
            return kIOReturnBadArgument;
        return setUserBacklight(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, backlightTimeoutPrompt)) {
        if (number == nullptr || target > maximumBacklightTimeoutSeconds)
            return kIOReturnBadArgument;
        return setBacklightTimeout(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (target > 1)
        return kIOReturnBadArgument;
    if (!strcmp(key, conservationPrompt)) {
        if (boolean == nullptr)
            return kIOReturnBadArgument;
        if (!updateBattery(false))
            return kIOReturnIOError;
        return target == conservationMode || toggleConservation() ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, rapidChargePrompt)) {
        if (boolean == nullptr)
            return kIOReturnBadArgument;
        if (!updateBattery(false))
            return kIOReturnIOError;
        return target == rapidChargeMode || toggleRapidCharge() ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, fullFanPrompt)) {
        if ((boolean == nullptr && number == nullptr) || target > 1)
            return kIOReturnBadArgument;
        removeProperty("FanFullSpeedECResult");
        UInt32 coolingCapability = 0;
        const bool gzBlocked = wmig && wmig->getGameZoneData(GAME_ZONE_WMI_CAP_FAN_COOLING, &coolingCapability) && coolingCapability == 0;
        const bool useWMIG = !gzBlocked && wmig && wmig->supportsFanFullSpeed();
        const bool useWMIGOtherMode = !useWMIG && wmig && wmig->supportsOtherModeFanFullSpeed();
        const bool useWMIO = !useWMIG && !useWMIGOtherMode && wmio && wmio->supportsFanFullSpeed();
        if (!useWMIG && !useWMIGOtherMode && !useWMIO)
            return kIOReturnUnsupported;
        setProperty("FanFullSpeedCommandBackend", useWMIG ? "WMI / firmware discards EC return status" : "WMI Other Mode");
        bool res = useWMIG ? wmig->setFanFullSpeed(target != 0)
                   : useWMIGOtherMode ? wmig->setOtherModeFanFullSpeed(target != 0)
                                      : wmio->setFanFullSpeed(target != 0);
        if (res) {
            setProperty(fullFanPrompt, target != 0);
            bool state = !target;
            const bool readOk = useWMIG ? wmig->getFanFullSpeed(&state)
                                : useWMIGOtherMode ? wmig->getOtherModeFanFullSpeed(&state)
                                                   : wmio->getFanFullSpeed(&state);
            setProperty("FanFullSpeedReadbackLatched", readOk && state == (target != 0));
        }
        return res ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, overDrivePrompt)) {
        if (number == nullptr || target > 1)
            return kIOReturnBadArgument;
        if (!wmig)
            return kIOReturnUnsupported;
        return wmig->setGameZoneData(GAME_ZONE_WMI_SET_OVER_DRIVE, target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, touchpadLockPrompt)) {
        if (number == nullptr || target > 1)
            return kIOReturnBadArgument;
        if (gzTouchpadCap && wmig)
            return wmig->setGameZoneData(GAME_ZONE_WMI_SET_TOUCHPAD, target) ? kIOReturnSuccess : kIOReturnIOError;
        if (!touchpadCap)
            return kIOReturnUnsupported;
        UInt32 retries = 0, actual = 0;
        // VPC polarity: 1 = touchpad enabled, 0 = locked (inverted vs TouchpadLock).
        if (!write_ec_data(VPCCMD_W_TOUCHPAD, target == 0 ? 1 : 0, &retries) ||
            !read_ec_data(VPCCMD_R_TOUCHPAD, &actual, &retries))
            return kIOReturnIOError;
        TouchPadEnabledHW = (actual != 0);
        touchpadStateKnown = true;
        setProperty(touchpadLockPrompt, static_cast<UInt32>(TouchPadEnabledHW ? 0 : 1), 32);
        return (TouchPadEnabledHW ? 0U : 1U) == target ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, yLogoPrompt)) {
        if (boolean == nullptr || target > 1)
            return kIOReturnBadArgument;
        return setYLogo(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, portLightingPrompt)) {
        if (boolean == nullptr || target > 1)
            return kIOReturnBadArgument;
        return setPortLighting(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    if (!strcmp(key, FnKeyPrompt)) {
        if (boolean == nullptr || target > 1)
            return kIOReturnBadArgument;
        return setFnLock(target) ? kIOReturnSuccess : kIOReturnIOError;
    }
    return kIOReturnUnsupported;
}

void IdeaVPC::controlRequest(OSDictionary *request) {
    ReYogaControl::ControlEnvelope envelope;
    if (!ReYogaControl::parseControlEnvelope(request, envelope))
        return;
    auto key = envelope.property;
    auto id = envelope.requestID;
    auto value = envelope.value;
    updateFeatureStatus();
    IOReturn ret = setControl(key->getCStringNoCopy(), value);
    const IOReturn commandStatus = ret;
    if (ret == kIOReturnSuccess || powerLimitsSaved)
        updateAll();
    OSObject *actual = getProperty(key->getCStringNoCopy());
    auto result = ReYogaControl::makeControlResult(envelope, actual, commandStatus, ret);
    if (!result)
        return;
    const bool readbackPending = commandStatus == kIOReturnSuccess && ret == kIOReturnIOError;
    ReYogaProperty::setString(result, "Reason", ret == kIOReturnSuccess ? "Firmware readback matched" : ret == kIOReturnUnsupported ? "Feature unavailable; inspect FeatureStatus"
                                                                                                    : ret == kIOReturnBadArgument   ? "Invalid type or value"
                                                                                                    : readbackPending               ? "Firmware accepted the request but readback differs or is missing; export diagnostics with the requested and actual values"
                                                                                                                                    : "Firmware command failed");
    ReYogaProperty::setString(result, "Code", ret == kIOReturnSuccess ? "confirmed" : ret == kIOReturnUnsupported ? "unsupported"
                                                                                  : ret == kIOReturnBadArgument   ? "invalid_request"
                                                                                  : readbackPending               ? "readback_mismatch"
                                                                                                                  : "firmware_call_failed");
    ReYogaProperty::setString(result, "Stage", ret == kIOReturnSuccess || readbackPending ? "readback" : ret == kIOReturnUnsupported || ret == kIOReturnBadArgument ? "validation"
                                                                                                                                                                    : "firmware");
    if (!strcmp(key->getCStringNoCopy(), fullFanPrompt)) {
        if (auto backend = getProperty("FanFullSpeedCommandBackend"))
            result->setObject("Backend", backend);
        if (auto raw = getProperty("FanFullSpeedRaw"))
            result->setObject("FirmwareStateRaw", raw);
        if (auto capability = getProperty("FanCoolingCapability"))
            result->setObject("CoolingCapability", capability);
        if (readbackPending) {
            ReYogaProperty::setString(result, "Code", "fan_state_unchanged");
            ReYogaProperty::setString(result, "Reason", "The vendor command completed, but the firmware full-speed flag did not change. EC return 0 only means no command-port timeout; it does not confirm fan activation.");
            auto cap = OSDynamicCast(OSNumber, getProperty("FanCoolingCapability"));
            if (cap && cap->unsigned32BitValue() == 0) {
                ReYogaProperty::setString(result, "Code", "firmware_capability_absent");
                ReYogaProperty::setString(result, "Reason", "BIOS reports no fan-cooling capability (Game Zone 0x0C = 0); the EC ignored NCMD 0x59 and FCST stayed 0");
            }
        }
        if (auto ecStatus = OSDynamicCast(OSNumber, getProperty("FanFullSpeedECResult"))) {
            result->setObject("ECResult", ecStatus);
            if (ecStatus->unsigned32BitValue() != 0) {
                ReYogaProperty::setString(result, "Code", "ec_command_failed");
                ReYogaProperty::setString(result, "Stage", "ec_handshake");
                ReYogaProperty::setString(result, "Reason", "The vendor EC command returned an error; no full-speed state was confirmed");
            }
        }
    }
    if (!strcmp(key->getCStringNoCopy(), conservationPrompt) || !strcmp(key->getCStringNoCopy(), rapidChargePrompt)) {
        if (auto command = getProperty("BatteryCommand"))
            result->setObject("BatteryCommand", command);
        if (auto status = getProperty("BatteryCommandResult"))
            result->setObject("BatteryCommandResult", status);
        if (auto raw = getProperty("BatteryModeRaw"))
            result->setObject("BatteryModeRaw", raw);
    }
    if (ret == kIOReturnUnsupported) {
        auto flags = OSDynamicCast(OSDictionary, getProperty("FeatureStatus"));
        auto feature = flags ? OSDynamicCast(OSDictionary, flags->getObject(key->getCStringNoCopy())) : nullptr;
        if (feature && feature->getObject("Reason"))
            result->setObject("Reason", feature->getObject("Reason"));
    }
    if (!strcmp(key->getCStringNoCopy(), yLogoPrompt) || !strcmp(key->getCStringNoCopy(), portLightingPrompt)) {
        if (auto owner = OSDynamicCast(OSNumber, getProperty("LightingControlOwner"))) {
            result->setObject("LightingOwner", owner);
            if (commandStatus == kIOReturnSuccess && owner->unsigned32BitValue() != 1) {
                ret = kIOReturnIOError;
                ReYogaProperty::setNumber(result, "Status", ret, 32);
                ReYogaProperty::setString(result, "Code", "lighting_owner_mismatch");
                ReYogaProperty::setString(result, "Stage", "ownership_readback");
                ReYogaProperty::setString(result, "Reason", "Firmware did not retain software lighting ownership");
            }
        }
        if (wmig) {
            if (auto stage = wmig->getProperty("LightingCommandStage"))
                result->setObject("LightingStage", stage);
        }
    }
    setProperty("LastControlResult", result);
    result->release();
    AlwaysLog("control id=%s property=%s status=0x%x", id->getCStringNoCopy(), key->getCStringNoCopy(), ret);
}

bool IdeaVPC::restorePowerLimits() {
    if (!powerLimitsSaved)
        return true;
    if (powerLimitsUseNative) {
        if (!wmig && !wmio)
            return false;
        UInt32 profile = 0;
        if (wmig && !wmig->getThermalMode(&profile))
            return false;
        if (profile != powerLimitsProfile) {
            setProperty("CPUPowerRestoreReason", "Return to the modified power profile before restoring its saved limits");
            return false;
        }
        UInt32 dummy[4] = {};
        bool w0 = false, c0 = false, w1 = false, c1 = false;
        const bool useWMIG0 = wmig && wmig->getOtherModePowerLimit(0x01U, profile, dummy, &w0, &c0);
        const bool useWMIO0 = !useWMIG0 && wmio && wmio->getOtherModePowerLimit(0x01U, profile, dummy, &w0, &c0);
        const bool useWMIG1 = wmig && wmig->getOtherModePowerLimit(0x02U, profile, dummy, &w1, &c1);
        const bool useWMIO1 = !useWMIG1 && wmio && wmio->getOtherModePowerLimit(0x02U, profile, dummy, &w1, &c1);
        bool boost = useWMIG0 ? wmig->setOtherModePowerLimit(0x01U, originalPowerLimits[0], profile)
                              : (useWMIO0 && wmio->setOtherModePowerLimit(0x01U, originalPowerLimits[0], profile));
        bool sustained = useWMIG1 ? wmig->setOtherModePowerLimit(0x02U, originalPowerLimits[1], profile)
                                  : (useWMIO1 && wmio->setOtherModePowerLimit(0x02U, originalPowerLimits[1], profile));
        if (boost && sustained) {
            powerLimitsSaved = false;
            powerLimitsUseNative = false;
            removeProperty("CPUPowerRestoreReason");
            return true;
        }
        AlwaysLog("CPU power-limit restoration failed boost=%d sustained=%d", boost, sustained);
        return false;
    }
    if (!wmig)
        return false;
    UInt32 profile = 0;
    if (!wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &profile))
        return false;
    if (profile != powerLimitsProfile) {
        setProperty("CPUPowerRestoreReason", "Return to the modified power profile before restoring its saved limits");
        return false;
    }
    bool boost = wmig->setPowerLimit(4, originalPowerLimits[0]);
    bool sustained = wmig->setPowerLimit(6, originalPowerLimits[1]);
    UInt32 actualBoost[4] = {}, actualSustained[4] = {};
    bool confirmed = boost && sustained && wmig->getPowerLimit(3, actualBoost) && wmig->getPowerLimit(5, actualSustained) &&
                     actualBoost[0] == originalPowerLimits[0] && actualSustained[0] == originalPowerLimits[1];
    if (confirmed) {
        powerLimitsSaved = false;
        removeProperty("CPUPowerRestoreReason");
    } else
        AlwaysLog("CPU power-limit restoration failed boost=%d sustained=%d confirmed=%d", boost, sustained, confirmed);
    return confirmed;
}

void IdeaVPC::restoreUserControls() {
    if (safeMode || !commandGate)
        return;
    commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
        auto self = static_cast<IdeaVPC *>(owner);
        self->restorePlatformFans();
        self->restorePowerLimits();
        return kIOReturnSuccess;
    });
}
