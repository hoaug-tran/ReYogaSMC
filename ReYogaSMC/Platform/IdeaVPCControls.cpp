// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaVPC.hpp"
#include "ControlRequest.hpp"
#include "../WMI/IdeaWMI.hpp"

// Borrowed number; a wider one is refused rather than cut to 32 bits.
static LIBKERN_RETURNS_NOT_RETAINED OSNumber *number32(const OSDictionary *dictionary, const char *key) {
    auto number = ReYogaProperty::get<OSNumber>(dictionary, key);

    return number && number->unsigned64BitValue() <= UINT32_MAX ? number : nullptr;
}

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
                OSNumber *nval = number32(dict, alwaysOnUSBPrompt);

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

                ECLock = value->getValue();
                AlwaysLog("direct VPC EC reads are %s", ECLock ? "locked" : "unlocked");
            } else if (key->isEqualTo(readECPrompt)) {
                if (ECLock)
                    continue;
                auto value = number32(dict, readECPrompt);

                if (value == nullptr) {
                    AlwaysLog(valueInvalid, readECPrompt);
                    continue;
                }

                // read_ec_data sends the command as is; a write command would write whatever VDAT holds.
                switch (value->unsigned32BitValue()) {
                case VPCCMD_R_VPC1:
                case VPCCMD_R_BL_MAX:
                case VPCCMD_R_BL:
                case VPCCMD_R_WIFI:
                case VPCCMD_R_BT:
                case VPCCMD_R_BL_POWER:
                case VPCCMD_R_NOVO:
                case VPCCMD_R_VPC2:
                case VPCCMD_R_TOUCHPAD:
                case VPCCMD_R_CAMERA:
                case VPCCMD_R_3G:
                case VPCCMD_R_ODD:
                case VPCCMD_R_RF:
                case VPCCMD_R_FAN:
                case VPCCMD_R_SPECIAL_BUTTONS:
                    break;
                default:
                    AlwaysLog("%s 0x%x is not a VPC read command", readECPrompt, value->unsigned32BitValue());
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
            } else if (key->isEqualTo(muteLEDPrompt)) {
                auto value = ReYogaProperty::get<OSBoolean>(dict, muteLEDPrompt);

                if (value == nullptr) {
                    AlwaysLog(valueInvalid, muteLEDPrompt);
                    continue;
                }

                setMuteLED(value->getValue());
            } else if (key->isEqualTo(micMuteLEDPrompt)) {
                auto value = number32(dict, micMuteLEDPrompt);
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
    IOReturn ret = evaluateIntegerParam(setKeyboardMode, &result, state == 0 ? HACMD_AOUSB_OFF : HACMD_AOUSB_ON);

    if (ret == kIOReturnSuccess && alwaysOnUSBBatCap)
        ret = evaluateIntegerParam(setKeyboardMode, &result, state == 2 ? HACMD_AOUSBBAT_ON : HACMD_AOUSBBAT_OFF);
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

bool IdeaVPC::setLightingControl(bool enable, bool (IdeaWMIGameZone::*setter)(bool),
                                 bool (IdeaWMIGameZone::*getter)(bool *), bool &mode, const char *property) {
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
    return setLightingControl(enable, &IdeaWMIGameZone::setYLogoStatus, &IdeaWMIGameZone::getYLogoStatus, yLogoMode,
                              yLogoPrompt);
}

bool IdeaVPC::setPortLighting(bool enable) {
    return setLightingControl(enable, &IdeaWMIGameZone::setPortLightingStatus, &IdeaWMIGameZone::getPortLightingStatus,
                              portLightingMode, portLightingPrompt);
}

bool IdeaVPC::toggleBatteryMode(bool &current, bool &other, bool (IdeaVPC::*disableOther)(), UInt32 defaultOn,
                                UInt32 defaultOff, const char *acpiOn, const char *acpiOff, const char *prompt,
                                bool emitBatteryNotification) {
    if (!current && other) {
        if (!(this->*disableOther)())
            return false;

        // The two modes exclude each other, so the first has to read as off before the second is set.
        bool known = false;

        for (unsigned attempt = 0; (!known || other) && attempt < kBatteryOffReads; ++attempt) {
            if (attempt)
                IOSleep(kBatteryOffDelayMS);
            known = updateBattery(false);
        }

        if (!known)
            return false;

        // Slow firmware can still show the old mode, so the request goes on and its own readback decides.
        if (other)
            AlwaysLog("%s: the other battery mode still reads on", prompt);
    }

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
    // The capability is part of the battery status that each caller has just read.
    if (!conservationMode && getProperty("ConservationCapability") == kOSBooleanFalse)
        return false;

    return toggleBatteryMode(conservationMode, rapidChargeMode, &IdeaVPC::toggleRapidCharge, BMCMD0_CONSERVATION_ON,
                             BMCMD0_CONSERVATION_OFF, "RYCO", "RYCF", conservationPrompt, true);
}

bool IdeaVPC::toggleRapidCharge() {
    if (!rapidChargeCap)
        return false;

    return toggleBatteryMode(rapidChargeMode, conservationMode, &IdeaVPC::toggleConservation, BMCMD0_RAPIDCHARGE_ON,
                             BMCMD0_RAPIDCHARGE_OFF, "RYRO", "RYRF", rapidChargePrompt, false);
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
    DebugLog(toggleSuccess, backlightPrompt, (backlightLevel ? HACMD_BACKLIGHT_ON : HACMD_BACKLIGHT_OFF),
             (backlightLevel ? "on" : "off"));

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

    // The notification shows the mode to the user, so it waits for the state firmware reports.
    // A failed backlight read says nothing about Fn Lock; without its own state the property is gone.
    updateKeyboard(false);

    if (getProperty(FnKeyPrompt) && FnlockMode == enable) {
        DebugLog(toggleSuccess, FnKeyPrompt, (FnlockMode ? HACMD_FNLOCK_ON : HACMD_FNLOCK_OFF),
                 (FnlockMode ? "on" : "off"));
        notifyClient(0x11, FnlockMode);
    }

    return true;
}

bool IdeaVPC::gameZoneCoolingAllowed() {
    UInt32 capability = 0;

    if (!wmig)
        return false;

    if (wmig->getGameZoneData(GAME_ZONE_WMI_CAP_FAN_COOLING, &capability)) {
        gzCoolingRefused = capability == 0;
        setProperty("FanCoolingCapability", capability, 32);
    } else {
        removeProperty("FanCoolingCapability");
    }

    return !gzCoolingRefused;
}

bool IdeaVPC::gameZoneFullSpeedRoute(bool &gameZoneCooling) {
    gameZoneCooling = gameZoneCoolingAllowed();

    return wmig && (wmig->hasFanMethod || (gameZoneCooling && wmig->supportsFanFullSpeed()));
}

bool IdeaVPC::applyFanFullSpeed(bool enable) {
    bool gameZoneCooling = false;

    if (gameZoneFullSpeedRoute(gameZoneCooling))
        return wmig->setFanFullSpeed(enable, gameZoneCooling);

    if (wmig && wmig->supportsOtherModeFanFullSpeed())
        return wmig->setOtherModeFanFullSpeed(enable);

    if (wmio && wmio->supportsFanFullSpeed())
        return wmio->setFanFullSpeed(enable);

    return false;
}

bool IdeaVPC::readFanFullSpeed(bool &enabled) {
    bool gameZoneCooling = false;

    if (gameZoneFullSpeedRoute(gameZoneCooling))
        return wmig->getFanFullSpeed(&enabled, gameZoneCooling);

    if (wmig && wmig->supportsOtherModeFanFullSpeed())
        return wmig->getOtherModeFanFullSpeed(&enabled);

    if (wmio && wmio->supportsFanFullSpeed())
        return wmio->getFanFullSpeed(&enabled);

    return false;
}

bool IdeaVPC::fullSpeedAllowedInMode(UInt32 mode) const {
    if (!nativeProfile || !nativeProfile->fullSpeedModeMask)
        return true;
    uint8_t bit = 0;

    switch (mode) {
    case kGameZoneThermalModeQuiet:
        bit = kFullSpeedModeQuiet;
        break;
    case kGameZoneThermalModeBalanced:
        bit = kFullSpeedModeBalanced;
        break;
    case kGameZoneThermalModePerformance:
        bit = kFullSpeedModePerformance;
        break;
    case kGameZoneThermalModeExtreme:
        bit = kFullSpeedModeExtreme;
        break;
    case kGameZoneThermalModeCustom:
        bit = kFullSpeedModeCustom;
        break;
    default:
        return false;
    }

    return (nativeProfile->fullSpeedModeMask & bit) != 0;
}

bool IdeaVPC::reapplyFanFullSpeed() {
    const bool modeRestricted = nativeProfile && nativeProfile->fullSpeedModeMask;
    UInt32 mode = 0;
    const bool allowed = !modeRestricted || (wmig && wmig->getThermalMode(&mode) && fullSpeedAllowedInMode(mode));
    bool engaged = false;

    if (allowed) {
        if (!applyFanFullSpeed(true))
            return false;
        if (!readFanFullSpeed(engaged) || engaged)
            return true;
    }

    const bool cleared = applyFanFullSpeed(false);
    setProperty(fullFanPrompt, false);
    if (cleared)
        AlwaysLog("Full speed not kept in thermal mode %u; off sent", mode);
    else
        AlwaysLog("Full speed not kept in thermal mode %u; off failed", mode);
    return cleared;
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

    const int cpuLimitIdx = LegionCustomLimits::cpuLimitIndexForKey(key);

    if (cpuLimitIdx >= 0) {
        if (number == nullptr || !wmig)
            return kIOReturnBadArgument;

        UInt32 currentProfile = 0;

        if (!wmig->getThermalMode(&currentProfile))
            return kIOReturnIOError;

        if (currentProfile != kGameZoneThermalModeCustom)
            return kIOReturnNotReady;

        if (powerLimitsSaved && (powerLimitsGlobal || currentProfile != powerLimitsProfile))
            return kIOReturnNotReady;

        const unsigned limit = static_cast<unsigned>(cpuLimitIdx);
        UInt32 range[5] = {};
        // This read replaces the cached reading, also when the request is then refused.
        cpuLimitDiagValid = false;

        if (!wmig->getCPULimit(limit, currentProfile, range))
            return kIOReturnUnsupported;

        if (!LegionCustomLimits::isValidTarget(target, range))
            return kIOReturnBadArgument;

        const unsigned slot = kBasePowerLimitCount + limit;

        if (!powerLimitModified[slot]) {
            if (!LegionCustomLimits::isValidTarget(range[0], range))
                return kIOReturnNotReady;
            // Save before calling WMI SET: firmware may apply the value even if readback fails.
            originalPowerLimits[slot] = range[0];
            powerLimitModified[slot] = true;

            if (!powerLimitsSaved) {
                powerLimitsProfile = currentProfile;
                powerLimitsUseNative = false;
                powerLimitsGlobal = false;
                powerLimitsSaved = true;
            }
        }

        const bool ok = wmig->setCPULimit(limit, target);

        if (ok)
            setProperty(key, target, 32);

        return ok ? kIOReturnSuccess : kIOReturnIOError;
    }

    if (!strcmp(key, "CPUBoostPower") || !strcmp(key, "CPUSustainedPower")) {
        if (number == nullptr || (!wmig && !wmio))
            return kIOReturnBadArgument;
        unsigned index = !strcmp(key, "CPUSustainedPower") ? 1 : 0;
        const bool basePowerLimitsSaved = hasModifiedPowerLimit(0, kBasePowerLimitCount);

        if (nativePowerLimitMask[index] || (basePowerLimitsSaved && powerLimitsUseNative)) {
            UInt32 activeThermalMode = 0;

            if (wmig && !(basePowerLimitsSaved && powerLimitsGlobal) && !wmig->getThermalMode(&activeThermalMode))
                return kIOReturnIOError;

            if ((basePowerLimitsSaved && !powerLimitsUseNative) ||
                (powerLimitsSaved && activeThermalMode != powerLimitsProfile))
                return kIOReturnNotReady;
            const UInt8 featureId = otherModeCPUPowerFeature(index);
            UInt32 range[4] = {};
            bool writable = false, customModeOnly = false;
            const bool saved = powerLimitModified[index];
            const bool useWMIG =
                (!saved || !powerLimitUsesWMIO[index]) && wmig &&
                wmig->getOtherModePowerLimit(featureId, activeThermalMode, range, &writable, &customModeOnly);
            const bool useWMIO =
                (!saved || powerLimitUsesWMIO[index]) && !useWMIG && wmio &&
                wmio->getOtherModePowerLimit(featureId, activeThermalMode, range, &writable, &customModeOnly);

            if ((!useWMIG && !useWMIO) || !writable)
                return kIOReturnUnsupported;

            if (!LegionCustomLimits::onStep(target, range[1], range[2], range[3]))
                return kIOReturnBadArgument;

            if (!saved) {
                if (!LegionCustomLimits::onStep(range[0], range[1], range[2], range[3]))
                    return kIOReturnNotReady;
                // Save before the call: firmware may apply a write even when readback fails.
                originalPowerLimits[index] = range[0];
                powerLimitUsesWMIO[index] = useWMIO;
                powerLimitModified[index] = true;
                powerLimitsUseNative = true;

                if (!powerLimitsSaved) {
                    powerLimitsProfile = activeThermalMode;
                    powerLimitsGlobal = !wmig;
                    powerLimitsSaved = true;
                }
            }

            const bool ok = useWMIG ? wmig->setOtherModePowerLimit(featureId, target, activeThermalMode)
                                    : wmio->setOtherModePowerLimit(featureId, target, activeThermalMode);

            return ok ? kIOReturnSuccess : kIOReturnIOError;
        }

        if (!wmig)
            return kIOReturnBadArgument;

        if (basePowerLimitsSaved && powerLimitsUseNative)
            return kIOReturnNotReady;
        UInt32 currentProfile = 0;

        if (!getPowerLimitMode(&currentProfile))
            return kIOReturnIOError;

        if (powerLimitsSaved && (powerLimitsGlobal || currentProfile != powerLimitsProfile))
            return kIOReturnNotReady;
        UInt32 range[4] = {};

        if (!wmig->getPowerLimit(cpuPowerGetter(index), range))
            return kIOReturnIOError;

        if (!LegionCustomLimits::onStep(target, range[1], range[2], range[3]))
            return kIOReturnBadArgument;

        if (!powerLimitModified[index]) {
            if (!LegionCustomLimits::onStep(range[0], range[1], range[2], range[3]))
                return kIOReturnNotReady;
            originalPowerLimits[index] = range[0];
            powerLimitModified[index] = true;
            powerLimitsUseNative = false;

            if (!powerLimitsSaved) {
                powerLimitsProfile = currentProfile;
                powerLimitsGlobal = false;
                powerLimitsSaved = true;
            }
        }

        return wmig->setPowerLimit(cpuPowerSetter(index), target) ? kIOReturnSuccess : kIOReturnIOError;
    }

    // Levels and the curve go through the fan userclient.
    if (!strcmp(key, "CustomFanCurve") || !strcmp(key, fanMinimumPrompt))
        return kIOReturnUnsupported;

    if (!strcmp(key, "FanControlMode")) {
        if (number == nullptr || target != 0)
            return number == nullptr ? kIOReturnBadArgument : kIOReturnUnsupported;
        const bool anySupported = (wmig && (wmig->supportsFanTarget(0) || wmig->supportsFanTarget(1))) ||
                                  (wmio && (wmio->supportsFanTarget(0) || wmio->supportsFanTarget(1)));

        if (!anySupported)
            return kIOReturnUnsupported;

        for (UInt32 fan = 0; fan < 2; ++fan) {
            if (!(wmiFanRestoreMask & (1U << fan)) &&
                ((wmig && wmig->supportsFanTarget(fan)) || (wmio && wmio->supportsFanTarget(fan)))) {
                wmiFanUsesWMIO[fan] = !(wmig && wmig->supportsFanTarget(fan));
                wmiFanRestoreMask |= static_cast<UInt8>(1U << fan);
            }
        }

        wmiFanManualModified = true;
        restorePlatformFans();

        // Auto is reported only once both the manual targets and any curve are back with firmware.
        return !wmiFanManualModified && fanCurveReturned() ? kIOReturnSuccess : kIOReturnIOError;
    }

    if (!strcmp(key, "Fan1TargetRPM") || !strcmp(key, "Fan2TargetRPM")) {
        if (number == nullptr)
            return kIOReturnBadArgument;
        const UInt32 fan = !strcmp(key, "Fan1TargetRPM") ? 0 : 1;
        const bool pending = (wmiFanRestoreMask & (1U << fan)) != 0;
        const bool useWMIG = (!pending || !wmiFanUsesWMIO[fan]) && wmig && wmig->supportsFanTarget(fan);
        const bool useWMIO = (!pending || wmiFanUsesWMIO[fan]) && !useWMIG && wmio && wmio->supportsFanTarget(fan);

        if (!useWMIG && !useWMIO)
            return kIOReturnUnsupported;

        LenovoFanRange range{};

        const bool hasRange = useWMIG ? wmig->getFanRange(fan, &range) : wmio->getFanRange(fan, &range);

        if (!hasRange || (target != 0 && (target < range.minRPM || target > range.maxRPM || (target % 100U) != 0)))
            return kIOReturnBadArgument;

        // A level or curve owns the fans until firmware control is confirmed; FanControlMode returns both.
        if (!fanCurveReturned())
            return kIOReturnBusy;

        // A target firmware refuses to take back needs the watchdog to retry it.
        if (target != 0 && !fanCurveWatchdog)
            return kIOReturnNotReady;

        wmiFanUsesWMIO[fan] = useWMIO;
        wmiFanRestoreMask |= static_cast<UInt8>(1U << fan);
        wmiFanManualModified = true;

        const bool ok = useWMIG ? wmig->setFanTarget(fan, target) : wmio->setFanTarget(fan, target);

        if (!ok) {
            if (target == 0) {
                fanTargetRestorePending |= static_cast<UInt8>(1U << fan);
                superviseFanCurve();
            }

            return kIOReturnIOError;
        }
        setProperty(key, target, 32);

        // An accepted target replaces this fan's pending return to firmware.
        fanTargetRestorePending &= static_cast<UInt8>(~(1U << fan));

        if (target == 0)
            wmiFanRestoreMask &= static_cast<UInt8>(~(1U << fan));
        wmiFanManualModified = wmiFanRestoreMask != 0;
        setProperty("FanControlMode", static_cast<UInt32>(wmiFanManualModified ? 1 : 0), 32);

        return kIOReturnSuccess;
    }

    if (!strcmp(key, smartFanPrompt)) {
        const bool allowedCustom = gzCustomThermalCap && target == kGameZoneThermalModeCustom;

        if (number == nullptr ||
            (!allowedCustom && (target < kGameZoneThermalModeQuiet || target > kGameZoneThermalModePerformance)))
            return kIOReturnBadArgument;

        if (!gzSmartFanCap && supportsThermalProfiles())
            return restorePowerLimits() && setThermalProfile(target) ? kIOReturnSuccess : kIOReturnIOError;
        auto currentFullFan = getProperty(fullFanPrompt);
        const bool keepFullFan = currentFullFan == kOSBooleanTrue;
        UInt32 currentProfile = 0;

        if (powerLimitsSaved && !powerLimitsGlobal && wmig && wmig->getThermalMode(&currentProfile) &&
            currentProfile != powerLimitsProfile) {
            if (target != powerLimitsProfile)
                return kIOReturnNotReady;

            if (!wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
                return kIOReturnIOError;
            setProperty(smartFanPrompt, target, 32);
            const bool limitsRestored = restorePowerLimits();
            const bool fullFanRestored = !keepFullFan || reapplyFanFullSpeed();

            return limitsRestored && fullFanRestored ? kIOReturnSuccess : kIOReturnIOError;
        }

        if (!restorePowerLimits())
            return kIOReturnIOError;

        if (!wmig || !wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
            return kIOReturnIOError;
        setProperty(smartFanPrompt, target, 32);

        if (keepFullFan && !reapplyFanFullSpeed())
            return kIOReturnIOError;

        return kIOReturnSuccess;
    }

    if (!strcmp(key, alwaysOnUSBStatePrompt)) {
        if (number == nullptr || target > 2)
            return kIOReturnBadArgument;

        // No firmware call is made without the capability bit, so report it as unsupported, not as a failed call.
        if (!alwaysOnUSBCap || (target == 2 && !alwaysOnUSBBatCap))
            return kIOReturnUnsupported;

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

    if (!strcmp(key, fanRampPrompt)) {
        if (number == nullptr ||
            (target != 0 && (target > LegionFan::kRampSlowest || !LegionFan::validRamp(static_cast<uint8_t>(target)))))
            return kIOReturnBadArgument;

        if (fanCurveBackend != FanCurveBackend::ecTable)
            return kIOReturnUnsupported;
        // The fan watchdog writes it on the driver's table within one period; firmware control keeps
        // the firmware's ramp, and a ramp the EC does not keep falls back to it.
        ecRampTarget = static_cast<UInt8>(target);
        setProperty(fanRampPrompt, ecRampTarget, 8);

        return kIOReturnSuccess;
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
        bool gameZoneCooling = false;
        const bool useWMIG = gameZoneFullSpeedRoute(gameZoneCooling);
        const bool useWMIGOtherMode = !useWMIG && wmig && wmig->supportsOtherModeFanFullSpeed();
        const bool useWMIO = !useWMIG && !useWMIGOtherMode && wmio && wmio->supportsFanFullSpeed();

        if (!useWMIG && !useWMIGOtherMode && !useWMIO)
            return kIOReturnUnsupported;
        const bool modeRestricted = nativeProfile && nativeProfile->fullSpeedModeMask;
        UInt32 mode = 0;

        // Turning it off is always allowed; turning it on waits for a mode the profile lists.
        if (target != 0 && modeRestricted && !(wmig && wmig->getThermalMode(&mode) && fullSpeedAllowedInMode(mode)))
            return kIOReturnNotReady;
        setProperty("FanFullSpeedCommandBackend",
                    useWMIG ? "WMI / firmware discards EC return status" : "WMI Other Mode");
        bool res = useWMIG            ? wmig->setFanFullSpeed(target != 0, gameZoneCooling)
                   : useWMIGOtherMode ? wmig->setOtherModeFanFullSpeed(target != 0)
                                      : wmio->setFanFullSpeed(target != 0);

        if (res) {
            bool state = !target;
            const bool readOk = useWMIG            ? wmig->getFanFullSpeed(&state, gameZoneCooling)
                                : useWMIGOtherMode ? wmig->getOtherModeFanFullSpeed(&state)
                                                   : wmio->getFanFullSpeed(&state);
            const bool confirmed = readOk && state == (target != 0);
            setProperty("FanFullSpeedReadbackLatched", confirmed);

            // A manual choice takes full speed over from the curve, which keeps an off that is not confirmed.
            if (target != 0 || confirmed)
                curveFullSpeed = false;

            // Firmware that ignored the request is told to stop, so no pending request is left in the EC.
            if (target != 0 && readOk && !state) {
                const bool cleared = useWMIG            ? wmig->setFanFullSpeed(false, gameZoneCooling)
                                     : useWMIGOtherMode ? wmig->setOtherModeFanFullSpeed(false)
                                                        : wmio->setFanFullSpeed(false);

                if (cleared)
                    AlwaysLog("Full speed was ignored by firmware in this thermal mode; off sent");
                else
                    AlwaysLog("Full speed was ignored by firmware in this thermal mode; off failed");
            }

            // Without a readback the state is unknown; telemetry publishes it on the next refresh.
            if (readOk)
                setProperty(fullFanPrompt, state);
        }

        return res ? kIOReturnSuccess : kIOReturnIOError;
    }

    if (!strcmp(key, aiEnginePrompt)) {
        if (number == nullptr || target > 1)
            return kIOReturnBadArgument;

        if (!wmig || !gzAIEngineCap)
            return kIOReturnUnsupported;
        UInt32 mode = 0;

        // Firmware ignores the sub-mode outside Balanced, so a write there could never be confirmed.
        if (!wmig->getThermalMode(&mode) || mode != kGameZoneThermalModeBalanced)
            return kIOReturnNotReady;
        const UInt32 subMode = target != 0 ? kGameZoneAIEngineOn : 0;
        UInt32 actual = 0;

        if (!wmig->runGameZoneCommand(GAME_ZONE_WMI_SET_INTELLIGENT_SUB_MODE, subMode) ||
            !wmig->getGameZoneData(GAME_ZONE_WMI_GET_INTELLIGENT_SUB_MODE, &actual)) {
            AlwaysLog("AI Engine sub-mode %u was not confirmed", subMode);
            return kIOReturnIOError;
        }
        setProperty(aiEnginePrompt, actual != 0 ? 1U : 0U, 32);

        if (actual != subMode) {
            AlwaysLog("AI Engine sub-mode %u read back as %u", subMode, actual);
            return kIOReturnIOError;
        }
        AlwaysLog("AI Engine %s", subMode != 0 ? "on" : "off");

        return kIOReturnSuccess;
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
        // Without a readback the state is read again on the next refresh.
        touchpadStateKnown = false;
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
    const char *name = key->getCStringNoCopy();
    const bool fullSpeed = !strcmp(name, fullFanPrompt);

    // Full Speed reads back as a Boolean.
    if (auto number = fullSpeed ? OSDynamicCast(OSNumber, envelope.value) : nullptr) {
        if (number->unsigned64BitValue() <= 1)
            envelope.value = number->unsigned64BitValue() ? kOSBooleanTrue : kOSBooleanFalse;
    }

    auto value = envelope.value;
    removeProperty("BatteryCommand");
    removeProperty("BatteryCommandResult");
    updateFeatureStatus();
    UInt32 thermalMode = 0;
    const bool cpuLimit = !strcmp(name, "CPUBoostPower") || !strcmp(name, "CPUSustainedPower") ||
                          LegionCustomLimits::cpuLimitIndexForKey(name) >= 0;
    // Fn+Q may have changed the mode since the value was chosen, and each mode has its own limits.
    const bool otherProfile = cpuLimit && envelope.powerProfile && gzSmartFanCap && wmig &&
                              wmig->getThermalMode(&thermalMode) &&
                              thermalMode != envelope.powerProfile->unsigned32BitValue();
    IOReturn ret = otherProfile ? kIOReturnNotReady : setControl(name, value);
    const IOReturn commandStatus = ret;

    if (ret == kIOReturnSuccess || ret == kIOReturnIOError || powerLimitsSaved || wmiFanManualModified ||
        (wmig && !cpuLimitDiagValid))
        updateAll();
    OSObject *actual = getProperty(name);
    auto level = OSDynamicCast(OSNumber, value), actualLevel = OSDynamicCast(OSNumber, actual);

    // SALS has no command for the brighter level, so any request above off is met once the light is on.
    if (!strcmp(name, backlightPrompt) && kbdBacklightType == 0 && level && level->unsigned32BitValue() &&
        actualLevel && actualLevel->unsigned32BitValue())
        envelope.value = actualLevel;
    auto result = ReYogaControl::makeControlResult(envelope, actual, commandStatus, ret);

    if (!result)
        return;
    const bool readbackPending = commandStatus == kIOReturnSuccess && ret == kIOReturnIOError;
    const bool notReady = ret == kIOReturnNotReady;
    const bool busy = ret == kIOReturnBusy;
    ReYogaProperty::setString(
        result, "Reason",
        ret == kIOReturnSuccess       ? "Firmware readback matched"
        : ret == kIOReturnUnsupported ? "Feature unavailable; inspect FeatureStatus"
        : ret == kIOReturnBadArgument ? "Invalid type or value"
        : notReady ? "Control is temporarily unavailable; inspect FeatureStatus and pending CPU power profile"
        : busy ? "A fan level or curve controls the fans; return them to Auto first"
        : readbackPending
            ? "Firmware accepted the request but readback differs or is missing; export diagnostics with the requested and actual values"
            : "Firmware command failed");
    ReYogaProperty::setString(result, "Code",
                              ret == kIOReturnSuccess       ? "confirmed"
                              : ret == kIOReturnUnsupported ? "unsupported"
                              : ret == kIOReturnBadArgument ? "invalid_request"
                              : notReady                    ? "not_ready"
                              : busy                        ? "busy"
                              : readbackPending             ? "readback_mismatch"
                                                            : "firmware_call_failed");
    ReYogaProperty::setString(result, "Stage",
                              ret == kIOReturnSuccess || readbackPending ? "readback"
                              : ret == kIOReturnUnsupported || ret == kIOReturnBadArgument || notReady || busy
                                  ? "validation"
                                  : "firmware");
    const bool fanTarget = !strcmp(name, "Fan1TargetRPM") || !strcmp(name, "Fan2TargetRPM");

    if (!strcmp(name, fanRampPrompt) && ret == kIOReturnSuccess) {
        // The value is stored here; the fan watchdog writes it while the driver's table runs.
        ReYogaProperty::setString(result, "Code", "command_accepted");
        ReYogaProperty::setString(result, "Stage", "validation");
        ReYogaProperty::setString(result, "Reason",
                                  "Fan ramp saved; the fan watchdog writes it while the custom curve runs");
        ReYogaProperty::setBoolean(result, "FirmwareReadbackConfirmed", false);
    }

    if (fanTarget && ret == kIOReturnSuccess) {
        ReYogaProperty::setString(result, "Code", "command_accepted");
        ReYogaProperty::setString(result, "Stage", "firmware");
        ReYogaProperty::setString(result, "Reason",
                                  "Firmware accepted the fan target; measured RPM is reported separately");
        ReYogaProperty::setBoolean(result, "FirmwareReadbackConfirmed", false);
    }

    if (fullSpeed) {
        if (auto backend = getProperty("FanFullSpeedCommandBackend"))
            result->setObject("Backend", backend);

        if (auto raw = getProperty("FanFullSpeedRaw"))
            result->setObject("FirmwareStateRaw", raw);

        if (auto capability = getProperty("FanCoolingCapability"))
            result->setObject("CoolingCapability", capability);

        if (readbackPending) {
            ReYogaProperty::setString(result, "Code", actual ? "fan_state_unchanged" : "fan_state_unknown");
            ReYogaProperty::setString(
                result, "Reason",
                actual
                    ? "The vendor command completed, but the firmware full-speed flag did not change. EC return 0 only means no command-port timeout; it does not confirm fan activation."
                    : "The vendor command completed, but the firmware full-speed flag could not be read back.");

            if (actual && value == kOSBooleanTrue && gzCoolingRefused) {
                ReYogaProperty::setString(result, "Code", "firmware_mode_ignored");
                ReYogaProperty::setString(
                    result, "Reason",
                    "Firmware did not turn on Full Speed in this power profile. Some Legion models run it only in Custom.");
            }
        }

        if (auto ecStatus = OSDynamicCast(OSNumber, getProperty("FanFullSpeedECResult"))) {
            result->setObject("ECResult", ecStatus);

            if (ecStatus->unsigned32BitValue() != 0) {
                ReYogaProperty::setString(result, "Code", "ec_command_failed");
                ReYogaProperty::setString(result, "Stage", "ec_handshake");
                ReYogaProperty::setString(result, "Reason",
                                          "The vendor EC command returned an error; no full-speed state was confirmed");
            }
        }
    }

    if (!strcmp(name, conservationPrompt) || !strcmp(name, rapidChargePrompt)) {
        if (auto command = getProperty("BatteryCommand"))
            result->setObject("BatteryCommand", command);

        if (auto status = getProperty("BatteryCommandResult"))
            result->setObject("BatteryCommandResult", status);

        if (auto raw = getProperty("BatteryModeRaw"))
            result->setObject("BatteryModeRaw", raw);
    }

    if (ret == kIOReturnUnsupported) {
        auto flags = OSDynamicCast(OSDictionary, getProperty("FeatureStatus"));
        auto feature = flags ? OSDynamicCast(OSDictionary, flags->getObject(name)) : nullptr;

        if (feature && feature->getObject("Reason"))
            result->setObject("Reason", feature->getObject("Reason"));
    }

    if (!strcmp(name, yLogoPrompt) || !strcmp(name, portLightingPrompt)) {
        if (auto owner = OSDynamicCast(OSNumber, getProperty("LightingControlOwner"))) {
            result->setObject("LightingOwner", owner);

            if (commandStatus == kIOReturnSuccess && owner->unsigned32BitValue() != 1) {
                ret = kIOReturnIOError;
                ReYogaProperty::setNumber(result, "Status", ret, 32);
                ReYogaProperty::setBoolean(result, "ReadbackPending", false);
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
    AlwaysLog("control id=%s property=%s status=0x%x", id->getCStringNoCopy(), name, ret);
}

bool IdeaVPC::getPowerLimitMode(UInt32 *mode) {
    return wmig && (wmig->getThermalMode(mode) || wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, mode));
}

bool IdeaVPC::restorePowerLimits() {
    if (!powerLimitsSaved)
        return true;
    const bool customModified = hasModifiedPowerLimit(kBasePowerLimitCount, kPowerLimitCount);
    const bool globalLimits = powerLimitsUseNative && powerLimitsGlobal;
    const UInt32 profile = powerLimitsProfile;
    // Fn+Q can change the mode between two writes, and each mode holds its own limits.
    auto profileActive = [&]() {
        UInt32 active = 0;

        return globalLimits ? wmig || wmio : getPowerLimitMode(&active) && active == profile;
    };

    if (!profileActive()) {
        setProperty("CPUPowerRestoreReason", "Return to the modified power profile before restoring its saved limits");

        return false;
    }

    removeProperty("CPUPowerRestoreReason");

    for (unsigned i = 0; i < kBasePowerLimitCount; ++i) {
        if (!powerLimitModified[i])
            continue;
        bool confirmed = false;

        if (!profileActive()) {
            // The saved value stays for the mode it came from.
        } else if (powerLimitsUseNative) {
            const UInt8 featureId = otherModeCPUPowerFeature(i);
            UInt32 range[4] = {};
            bool writable = false, customOnly = false;
            // Never redirect recovery to a different WMI provider after a query failure.
            if (powerLimitUsesWMIO[i]) {
                confirmed = wmio && wmio->getOtherModePowerLimit(featureId, profile, range, &writable, &customOnly) &&
                            writable && wmio->setOtherModePowerLimit(featureId, originalPowerLimits[i], profile);
            } else {
                confirmed = wmig && wmig->getOtherModePowerLimit(featureId, profile, range, &writable, &customOnly) &&
                            writable && wmig->setOtherModePowerLimit(featureId, originalPowerLimits[i], profile);
            }
        } else {
            UInt32 actual[4] = {};
            confirmed = wmig->setPowerLimit(cpuPowerSetter(i), originalPowerLimits[i]) &&
                        wmig->getPowerLimit(cpuPowerGetter(i), actual) && actual[0] == originalPowerLimits[i];
        }

        if (confirmed && profileActive())
            powerLimitModified[i] = false;
        else
            AlwaysLog("CPU power-limit restoration failed attribute=%u native=%d", i, powerLimitsUseNative);
    }

    if (customModified) {
        for (unsigned i = 0; i < LegionCustomLimits::kCount; ++i) {
            const unsigned slot = kBasePowerLimitCount + i;

            if (!powerLimitModified[slot])
                continue;
            const auto &desc = LegionCustomLimits::kDescriptors[i];
            const bool confirmed =
                profileActive() && wmig && wmig->setCPULimit(i, originalPowerLimits[slot]) && profileActive();

            if (confirmed) {
                powerLimitModified[slot] = false;
                setProperty(desc.key, originalPowerLimits[slot], 32);
            } else {
                AlwaysLog("CPU limit restoration failed key=%s", desc.key);
            }
        }

        cpuLimitDiagValid = false;
    }

    const bool anyBaseRemaining = hasModifiedPowerLimit(0, kBasePowerLimitCount);
    const bool anyCustomRemaining = hasModifiedPowerLimit(kBasePowerLimitCount, kPowerLimitCount);
    powerLimitsSaved = anyBaseRemaining || anyCustomRemaining;

    if (!anyBaseRemaining) {
        powerLimitsUseNative = false;
        powerLimitsGlobal = false;
    }

    return !powerLimitsSaved;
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
