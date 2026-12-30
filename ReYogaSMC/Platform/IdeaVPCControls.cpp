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

    FnlockMode = enable;
    DebugLog(toggleSuccess, FnKeyPrompt, (FnlockMode ? HACMD_FNLOCK_ON : HACMD_FNLOCK_OFF),
             (FnlockMode ? "on" : "off"));
    setProperty(FnKeyPrompt, FnlockMode);

    notifyClient(0x11, FnlockMode);

    return true;
}

bool IdeaVPC::gameZoneFullSpeedRoute(bool &gameZoneCooling) {
    UInt32 capability = 0;
    gameZoneCooling = wmig && !(wmig->getGameZoneData(GAME_ZONE_WMI_CAP_FAN_COOLING, &capability) && capability == 0);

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

        const bool extOk = restoreExtCPULimits();
        const bool baseOk = restorePowerLimits();
        return extOk && baseOk ? kIOReturnSuccess : kIOReturnIOError;
    }

    if (!strcmp(key, "APUsPPTPower"))
        return kIOReturnUnsupported;

    const int extIdx = LegionCustomLimits::writableIndexForKey(key);

    if (extIdx >= 0) {
        if (number == nullptr || !wmig)
            return kIOReturnBadArgument;

        if (!cpuLimitWritesAllowed())
            return kIOReturnUnsupported;

        UInt32 currentProfile = 0;

        if (!wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile))
            return kIOReturnIOError;

        if (currentProfile != LegionCustomLimits::kCustomThermalMode)
            return kIOReturnNotReady;

        if (extCPULimitsSaved && currentProfile != extCPULimitsProfile)
            return kIOReturnNotReady;

        const auto &desc = LegionCustomLimits::kWritableDescriptors[extIdx];
        UInt32 range[5] = {};

        if (!wmig->getCPULimitDiagnostic(desc.getMethod, range))
            return kIOReturnUnsupported;

        if (!LegionCustomLimits::isWritableValueValid(target, range))
            return kIOReturnBadArgument;

        if (!extCPULimitModified[extIdx]) {
            if (!LegionCustomLimits::isWritableValueValid(range[0], range))
                return kIOReturnNotReady;
            // Save before calling WMI SET: firmware may apply the value even if readback fails.
            originalExtCPULimits[extIdx] = range[0];
            extCPULimitModified[extIdx] = true;
            extCPULimitsProfile = currentProfile;
            extCPULimitsSaved = true;
        }

        const bool ok = wmig->setCPULimit(desc.getMethod, desc.setMethod, target);
        cpuLimitDiagValid = false;

        if (ok)
            setProperty(desc.key, target, 32);

        return ok ? kIOReturnSuccess : kIOReturnIOError;
    }

    if (!strcmp(key, "CPUBoostPower") || !strcmp(key, "CPUSustainedPower")) {
        if (number == nullptr || (!wmig && !wmio))
            return kIOReturnBadArgument;
        unsigned index = !strcmp(key, "CPUSustainedPower") ? 1 : 0;

        if (nativePowerLimitMask[index] || (powerLimitsSaved && powerLimitsUseNative)) {
            UInt32 activeThermalMode = 0;

            if (wmig && !(powerLimitsSaved && powerLimitsGlobal) && !wmig->getThermalMode(&activeThermalMode))
                return kIOReturnIOError;

            if (powerLimitsSaved && (!powerLimitsUseNative || activeThermalMode != powerLimitsProfile))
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

            if (!range[1] || range[2] > range[3] || target < range[2] || target > range[3] ||
                (target - range[2]) % range[1])
                return kIOReturnBadArgument;

            if (!saved) {
                if (range[0] < range[2] || range[0] > range[3] || (range[0] - range[2]) % range[1])
                    return kIOReturnNotReady;
                // Save before the call: firmware may apply a write even when readback fails.
                originalPowerLimits[index] = range[0];
                powerLimitUsesWMIO[index] = useWMIO;
                powerLimitModified[index] = true;

                if (!powerLimitsSaved) {
                    powerLimitsProfile = activeThermalMode;
                    powerLimitsUseNative = true;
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

        if (powerLimitsSaved && powerLimitsUseNative)
            return kIOReturnNotReady;
        UInt32 currentProfile = 0;

        if (!wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile))
            return kIOReturnIOError;

        if (powerLimitsSaved && (powerLimitsUseNative || currentProfile != powerLimitsProfile))
            return kIOReturnNotReady;
        UInt32 range[4] = {};

        if (!wmig->getPowerLimit(cpuPowerGetter(index), range))
            return kIOReturnIOError;

        if (!range[1] || range[2] > range[3] || target < range[2] || target > range[3] ||
            (target - range[2]) % range[1])
            return kIOReturnBadArgument;

        if (!powerLimitModified[index]) {
            if (range[0] < range[2] || range[0] > range[3] || (range[0] - range[2]) % range[1])
                return kIOReturnNotReady;
            originalPowerLimits[index] = range[0];
            powerLimitModified[index] = true;
            powerLimitsProfile = currentProfile;
            powerLimitsUseNative = false;
            powerLimitsGlobal = false;
            powerLimitsSaved = true;
        }

        return wmig->setPowerLimit(cpuPowerSetter(index), target) ? kIOReturnSuccess : kIOReturnIOError;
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

        // The Custom Curve owns the fan targets until it returns them to firmware control.
        if (target != 0 && (fanCurveLevel[0] || fanCurveLevel[1]))
            return kIOReturnBusy;

        wmiFanUsesWMIO[fan] = useWMIO;
        wmiFanRestoreMask |= static_cast<UInt8>(1U << fan);
        wmiFanManualModified = true;

        const bool ok = useWMIG ? wmig->setFanTarget(fan, target) : wmio->setFanTarget(fan, target);

        if (!ok)
            return kIOReturnIOError;
        setProperty(key, target, 32);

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
            return setThermalProfile(target) ? kIOReturnSuccess : kIOReturnIOError;
        auto currentFullFan = getProperty(fullFanPrompt);
        const bool keepFullFan = currentFullFan == kOSBooleanTrue;
        UInt32 currentProfile = 0;

        if (powerLimitsSaved && !powerLimitsGlobal && wmig &&
            (powerLimitsUseNative ? wmig->getThermalMode(&currentProfile)
                                  : wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile)) &&
            currentProfile != powerLimitsProfile) {
            if (target != powerLimitsProfile)
                return kIOReturnNotReady;

            if (!wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
                return kIOReturnIOError;
            setProperty(smartFanPrompt, target, 32);
            const bool extRestored = restoreExtCPULimits();
            const bool limitsRestored = restorePowerLimits();
            const bool fullFanRestored = !keepFullFan || reapplyFanFullSpeed();

            return extRestored && limitsRestored && fullFanRestored ? kIOReturnSuccess : kIOReturnIOError;
        }

        if (extCPULimitsSaved && wmig &&
            wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &currentProfile) &&
            currentProfile != extCPULimitsProfile) {
            if (target != extCPULimitsProfile)
                return kIOReturnNotReady;

            if (!wmig->setGameZoneData(GAME_ZONE_WMI_SET_SMARTFAN_MODE, target))
                return kIOReturnIOError;
            setProperty(smartFanPrompt, target, 32);
            const bool extRestored = restoreExtCPULimits();
            const bool fullFanRestored = !keepFullFan || reapplyFanFullSpeed();

            return extRestored && fullFanRestored ? kIOReturnSuccess : kIOReturnIOError;
        }

        if (!restoreExtCPULimits() || !restorePowerLimits())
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
            // A manual choice takes full speed over from the curve.
            curveFullSpeed = false;
            bool state = !target;
            const bool readOk = useWMIG            ? wmig->getFanFullSpeed(&state, gameZoneCooling)
                                : useWMIGOtherMode ? wmig->getOtherModeFanFullSpeed(&state)
                                                   : wmio->getFanFullSpeed(&state);
            const bool confirmed = readOk && state == (target != 0);
            setProperty("FanFullSpeedReadbackLatched", confirmed);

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

    if (ret == kIOReturnSuccess || ret == kIOReturnIOError || powerLimitsSaved || wmiFanManualModified)
        updateAll();
    OSObject *actual = getProperty(key->getCStringNoCopy());
    auto result = ReYogaControl::makeControlResult(envelope, actual, commandStatus, ret);

    if (!result)
        return;
    const bool readbackPending = commandStatus == kIOReturnSuccess && ret == kIOReturnIOError;
    const bool notReady = ret == kIOReturnNotReady;
    ReYogaProperty::setString(
        result, "Reason",
        ret == kIOReturnSuccess       ? "Firmware readback matched"
        : ret == kIOReturnUnsupported ? "Feature unavailable; inspect FeatureStatus"
        : ret == kIOReturnBadArgument ? "Invalid type or value"
        : notReady ? "Control is temporarily unavailable; inspect FeatureStatus and pending CPU power profile"
        : readbackPending
            ? "Firmware accepted the request but readback differs or is missing; export diagnostics with the requested and actual values"
            : "Firmware command failed");
    ReYogaProperty::setString(result, "Code",
                              ret == kIOReturnSuccess       ? "confirmed"
                              : ret == kIOReturnUnsupported ? "unsupported"
                              : ret == kIOReturnBadArgument ? "invalid_request"
                              : notReady                    ? "not_ready"
                              : readbackPending             ? "readback_mismatch"
                                                            : "firmware_call_failed");
    ReYogaProperty::setString(result, "Stage",
                              ret == kIOReturnSuccess || readbackPending                               ? "readback"
                              : ret == kIOReturnUnsupported || ret == kIOReturnBadArgument || notReady ? "validation"
                                                                                                       : "firmware");
    const bool fanTarget =
        !strcmp(key->getCStringNoCopy(), "Fan1TargetRPM") || !strcmp(key->getCStringNoCopy(), "Fan2TargetRPM");

    if (!strcmp(key->getCStringNoCopy(), fanRampPrompt) && ret == kIOReturnSuccess) {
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

    if (!strcmp(key->getCStringNoCopy(), fullFanPrompt)) {
        if (auto backend = getProperty("FanFullSpeedCommandBackend"))
            result->setObject("Backend", backend);

        if (auto raw = getProperty("FanFullSpeedRaw"))
            result->setObject("FirmwareStateRaw", raw);

        if (auto capability = getProperty("FanCoolingCapability"))
            result->setObject("CoolingCapability", capability);

        if (readbackPending) {
            ReYogaProperty::setString(result, "Code", "fan_state_unchanged");
            ReYogaProperty::setString(
                result, "Reason",
                "The vendor command completed, but the firmware full-speed flag did not change. EC return 0 only means no command-port timeout; it does not confirm fan activation.");
            auto cap = OSDynamicCast(OSNumber, getProperty("FanCoolingCapability"));

            if (cap && cap->unsigned32BitValue() == 0) {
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

bool IdeaVPC::cpuLimitWritesAllowed() const {
    int bootArgument = 0;

    return (nativeProfile && nativeProfile->cpuLimitWritesVerified) ||
           PE_parse_boot_argn("-reycpulim", &bootArgument, sizeof(bootArgument));
}

bool IdeaVPC::restoreExtCPULimits() {
    if (!extCPULimitsSaved)
        return true;

    UInt32 profile = 0;

    if (!wmig || !wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &profile))
        return false;

    if (profile != extCPULimitsProfile) {
        setProperty("CPUPowerRestoreReason", "Return to Custom mode (0xFF) before restoring its saved CPU limits");

        return false;
    }

    bool anyRemaining = false;

    for (unsigned i = 0; i < LegionCustomLimits::kWritableCount; ++i) {
        if (!extCPULimitModified[i])
            continue;

        const auto &desc = LegionCustomLimits::kWritableDescriptors[i];
        const bool confirmed = wmig->setCPULimit(desc.getMethod, desc.setMethod, originalExtCPULimits[i]);

        if (confirmed) {
            extCPULimitModified[i] = false;
            setProperty(desc.key, originalExtCPULimits[i], 32);
        } else {
            anyRemaining = true;
            AlwaysLog("Extended CPU limit restoration failed key=%s", desc.key);
        }
    }

    extCPULimitsSaved = anyRemaining;
    cpuLimitDiagValid = false;

    if (!extCPULimitsSaved && !powerLimitsSaved)
        removeProperty("CPUPowerRestoreReason");

    return !extCPULimitsSaved;
}

bool IdeaVPC::restorePowerLimits() {
    if (!powerLimitsSaved)
        return true;
    UInt32 profile = 0;

    if (powerLimitsUseNative) {
        if ((!wmig && !wmio) || (wmig && !powerLimitsGlobal && !wmig->getThermalMode(&profile)))
            return false;
    } else if (!wmig || !wmig->getGameZoneData(GAME_ZONE_WMI_GET_SMARTFAN_MODE, &profile))

        return false;

    if (profile != powerLimitsProfile) {
        setProperty("CPUPowerRestoreReason", "Return to the modified power profile before restoring its saved limits");

        return false;
    }

    for (unsigned i = 0; i < 2; ++i) {
        if (!powerLimitModified[i])
            continue;
        bool confirmed = false;

        if (powerLimitsUseNative) {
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

        if (confirmed)
            powerLimitModified[i] = false;
        else
            AlwaysLog("CPU power-limit restoration failed attribute=%u native=%d", i, powerLimitsUseNative);
    }

    powerLimitsSaved = powerLimitModified[0] || powerLimitModified[1];

    if (!powerLimitsSaved) {
        powerLimitsUseNative = false;
        powerLimitsGlobal = false;
        removeProperty("CPUPowerRestoreReason");
    }

    return !powerLimitsSaved;
}

void IdeaVPC::restoreUserControls() {
    if (safeMode || !commandGate)
        return;
    commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
        auto self = static_cast<IdeaVPC *>(owner);
        self->restorePlatformFans();
        self->restoreExtCPULimits();
        self->restorePowerLimits();

        return kIOReturnSuccess;
    });
}
