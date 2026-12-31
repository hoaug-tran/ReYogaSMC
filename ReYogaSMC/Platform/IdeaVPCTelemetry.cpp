// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaVPC.hpp"
#include "SensorDescriptors.hpp"
#include <libkern/libkern.h>
#include "../WMI/IdeaWMI.hpp"

namespace {
// GBID reports a missing cycle count or battery ID as all ones in the low 16 bits.
constexpr UInt16 kBatteryFieldUnavailable = 0xffff;

/* Read a 16-bit cycle count from an integer or a little-endian buffer element. */
UInt16 extractBatteryCycle(OSObject *raw) {
    UInt16 ret = kBatteryFieldUnavailable;
    OSNumber *number;
    OSData *data;

    if ((number = OSDynamicCast(OSNumber, raw)) != nullptr)
        ret = number->unsigned16BitValue();
    else if ((data = OSDynamicCast(OSData, raw)) != nullptr && data->getLength() >= sizeof(ret) &&
             data->getBytesNoCopy() != nullptr)
        memcpy(&ret, data->getBytesNoCopy(), sizeof(ret));

    return ret;
}

/* Read a 64-bit battery ID from an integer or a little-endian buffer element. */
UInt64 extractBatteryID(OSObject *raw) {
    UInt64 ret = kBatteryFieldUnavailable;
    OSNumber *number;
    OSData *data;

    if ((number = OSDynamicCast(OSNumber, raw)) != nullptr)
        ret = number->unsigned64BitValue();
    else if ((data = OSDynamicCast(OSData, raw)) != nullptr && data->getLength() >= sizeof(ret) &&
             data->getBytesNoCopy() != nullptr)
        memcpy(&ret, data->getBytesNoCopy(), sizeof(ret));

    return ret;
}
} // namespace

bool IdeaVPC::updateBatteryID(OSDictionary *bat0, OSDictionary *bat1) {
    OSObject *result = nullptr;

    if (vpc->evaluateObject(getBatteryID, &result) != kIOReturnSuccess) {
        AlwaysLog(updateFailure, "Battery ID");

        return false;
    }
#ifdef DEBUG
    setProperty("raw battery ID", result);
#endif
    OSArray *data;
    data = OSDynamicCast(OSArray, result);

    if (!data) {
        AlwaysLog("Battery ID not OSArray");
        OSSafeReleaseNULL(result);

        return false;
    }

    // GBID package: elements 0-1 are the cycle counts of batteries 0 and 1, elements 2-3 their IDs.
    // A missing primary battery field is logged; a missing secondary battery is normal.
    OSDictionary *batteries[] = {bat0, bat1};
    char batString[20];

    for (unsigned index = 0; index < 2; ++index) {
        const UInt16 cycle = extractBatteryCycle(data->getObject(index));

        if (cycle != kBatteryFieldUnavailable) {
            snprintf(batString, sizeof(batString), "%u", cycle);
            ReYogaProperty::setString(batteries[index], "Cycle count", batString);
            DebugLog("Battery %u cycle count %u", index, cycle);
        } else if (index == 0) {
            AlwaysLog("Battery 0 cycle not exist");
        } else {
            DebugLog("Battery %u cycle not exist", index);
        }
    }

    for (unsigned index = 0; index < 2; ++index) {
        const UInt64 id = extractBatteryID(data->getObject(2 + index));

        if ((id & 0xffff) != kBatteryFieldUnavailable) {
            // Print the four 16-bit words from least to most significant.
            snprintf(batString, sizeof(batString), "%04x %04x %04x %04x", static_cast<unsigned>(id & 0xffff),
                     static_cast<unsigned>((id >> 16) & 0xffff), static_cast<unsigned>((id >> 32) & 0xffff),
                     static_cast<unsigned>(id >> 48));
            ReYogaProperty::setString(batteries[index], "ID", batString);
            DebugLog("Battery %u ID %s", index, batString);
        } else if (index == 0) {
            AlwaysLog("Battery 0 ID not exist");
        } else {
            DebugLog("Battery %u ID not exist", index);
        }
    }

    data->release();

    return true;
}

OSData *IdeaVPC::extractBatteryInfo(UInt32 index) {
    OSData *data = nullptr;
    OSObject *result = nullptr;

    OSObject *params[1] = {
        OSNumber::withNumber(index, 32),
    };

    if (!params[0])
        return nullptr;
    IOReturn ret = vpc->evaluateObject(getBatteryInfo, &result, params, 1);
    params[0]->release();

    if (ret == kIOReturnSuccess) {
        if ((data = OSDynamicCast(OSData, result)) != nullptr && data->getLength() >= 10 * sizeof(UInt16) &&
            data->getBytesNoCopy() != nullptr) {
            UInt64 header = 0;
            memcpy(&header, data->getBytesNoCopy(), sizeof(header));

            if (header != 0) {
                data->retain();
            } else {
                data = nullptr;
                DebugLog("Battery Info %d is empty", index);
            }
        } else {
            data = nullptr;
            DebugLog("Battery Info %d invalid type or length", index);
        }
    } else {
        DebugLog(updateFailure, "Battery Info");
    }

    OSSafeReleaseNULL(result);

    return data;
}

bool IdeaVPC::updateBatteryInfo(OSDictionary *bat0, OSDictionary *bat1) {
    OSData *data;

    if (!(data = extractBatteryInfo(0)) && !(data = extractBatteryInfo(1)))
        return false;

#ifdef DEBUG
    setProperty("raw battery Info", data);
#endif
    const UInt16 *bdata = reinterpret_cast<const UInt16 *>(data->getBytesNoCopy());

    if (!bdata) {
        data->release();

        return false;
    }

    if (bdata[7] != 0) {
        SInt16 celsius = bdata[7] - 2731;

        if (celsius < 0 || celsius > 600)
            AlwaysLog("Battery 0 temperature critical! %d", celsius);
        char temperature0[16];
        snprintf(temperature0, sizeof(temperature0), "%d.%d℃", celsius / 10, celsius % 10);
        ReYogaProperty::setString(bat0, "Temperature", temperature0);
        DebugLog("Battery 0 temperature %s", temperature0);
    }

    if (bdata[8] != 0) {
        char date0[11];
        snprintf(date0, 11, "%4d/%02d/%02d", (bdata[8] >> 9) + 1980, (bdata[8] >> 5) & 0x0f, bdata[8] & 0x1f);
        ReYogaProperty::setString(bat0, "Manufacture date", date0);
        DebugLog("Battery 0 manufacture date %s", date0);
    }

    if (bdata[9] != 0) {
        char date1[11];
        snprintf(date1, 11, "%4d/%02d/%02d", (bdata[9] >> 9) + 1980, (bdata[9] >> 5) & 0x0f, bdata[9] & 0x1f);
        ReYogaProperty::setString(bat1, "Manufacture date", date1);
        DebugLog("Battery 1 manufacture date %s", date1);
    }

    data->release();

    return true;
}

bool IdeaVPC::updateBattery(bool logChanges) {
    UInt32 state;

    if (vpc->evaluateInteger(getBatteryMode, &state) != kIOReturnSuccess) {
        AlwaysLog(updateFailure, batteryPrompt);
        rapidChargeCap = false;
        removeProperty("BatteryModeRaw");
        removeProperty(conservationPrompt);
        removeProperty(rapidChargePrompt);

        return false;
    }

    if (logChanges) {
        DebugLog(updateSuccess, batteryPrompt, state);
    }

    setProperty("BatteryModeRaw", state, 32);
    rapidChargeCap = (state & BIT(BM_RAPIDCHARGE_CAP)) != 0;

    UInt32 conservationMask = BIT(BM0_CONSERVATION_BIT), rapidMask = BIT(BM_RAPIDCHARGE_BIT);
    UInt32 mappedConservation = 0, mappedRapid = 0;
    const bool mapped = legionBridge && ec && ec->validateObject("RYCM") == kIOReturnSuccess &&
                        ec->validateObject("RYRM") == kIOReturnSuccess &&
                        ec->evaluateInteger("RYCM", &mappedConservation) == kIOReturnSuccess &&
                        ec->evaluateInteger("RYRM", &mappedRapid) == kIOReturnSuccess && mappedConservation &&
                        mappedRapid && !(mappedConservation & (mappedConservation - 1)) &&
                        !(mappedRapid & (mappedRapid - 1)) && !(mappedConservation & mappedRapid);

    if (mapped) {
        conservationMask = mappedConservation;
        rapidMask = mappedRapid;
    }

    UInt32 commands[4] = {};
    const char *commandMethods[] = {"RYCO", "RYCF", "RYRO", "RYRF"};
    UInt32 mappingVersion = 0;
    bool mappedCommands = mapped && ec->validateObject("RYBV") == kIOReturnSuccess &&
                          ec->evaluateInteger("RYBV", &mappingVersion) == kIOReturnSuccess && mappingVersion == 4;

    for (unsigned i = 0; i < 4 && mappedCommands; ++i) {
        mappedCommands = ec->validateObject(commandMethods[i]) == kIOReturnSuccess &&
                         ec->evaluateInteger(commandMethods[i], &commands[i]) == kIOReturnSuccess && commands[i] > 0 &&
                         commands[i] <= 0xFF;

        for (unsigned j = 0; j < i; ++j)
            if (commands[i] == commands[j])
                mappedCommands = false;
    }

    UInt32 conservationCapMask = 0, rapidCapMask = 0;
    mappedCommands = mappedCommands && ec->validateObject("RYQC") == kIOReturnSuccess &&
                     ec->validateObject("RYQR") == kIOReturnSuccess &&
                     ec->evaluateInteger("RYQC", &conservationCapMask) == kIOReturnSuccess &&
                     ec->evaluateInteger("RYQR", &rapidCapMask) == kIOReturnSuccess;

    if (mappedCommands)
        rapidChargeCap = !rapidCapMask || (state & rapidCapMask) != 0;
    const bool conservationCap = !mappedCommands || !conservationCapMask || (state & conservationCapMask) != 0;
    setProperty("ConservationCapability", conservationCap);
    setProperty("RapidChargeCapability", rapidChargeCap);
    setProperty("BatteryStateSchemaVersion", mappedCommands ? 4 : (mapped ? 2 : 1), 32);
    setProperty("ConservationStateMask", conservationMask, 32);
    setProperty("RapidChargeStateMask", rapidMask, 32);
    conservationMode = (conservationMask & state) != 0;
    setProperty(conservationPrompt, conservationMode);
    rapidChargeMode = rapidChargeCap && (rapidMask & state) != 0;

    if (rapidChargeCap)
        setProperty(rapidChargePrompt, rapidChargeMode);
    else
        removeProperty(rapidChargePrompt);

    return true;
}

bool IdeaVPC::updateKeyboard(bool fromKeyboardEvent) {
    if (!FnlockCap && !backlightCap && !alwaysOnUSBCap)
        return true;

    bool ok = true;

    // SALS turns the light on and off; its brightness changes only from the keyboard.
    if (backlightCap)
        setProperty("KeyboardBacklightMaxLevel", kbdBacklightType != 0 ? 2 : 1, 32);

    if (kbdBacklightType != 0) {
        UInt32 kblcValue = 0;
        const UInt32 cmd = (UInt32(kbdBacklightType) << 4) | KBD_BL_COMMAND_GET;

        if (evaluateIntegerParam(kbdBacklightControl, &kblcValue, cmd) == kIOReturnSuccess && (kblcValue & 0x1U) != 0) {
            const UInt32 level = (kblcValue >> 1) & 0x7FFFU;

            if (level <= 2) {
                backlightLevel = level;
                setProperty(backlightPrompt, backlightLevel, 32);
            } else if (level == 3) {
                // Auto mode reports as off (matching ideapad-laptop).
                backlightLevel = 0;
                setProperty(backlightPrompt, backlightLevel, 32);
            } else {
                AlwaysLog(updateFailure, backlightPrompt);
                removeProperty(backlightPrompt);
                ok = false;
            }
        } else {
            AlwaysLog(updateFailure, backlightPrompt);
            removeProperty(backlightPrompt);
            ok = false;
        }
    }

    const bool needHals = FnlockCap || alwaysOnUSBCap || (backlightCap && kbdBacklightType == 0);

    if (!needHals)
        return ok;

    UInt32 state;

    if (vpc->evaluateInteger(getKeyboardMode, &state) != kIOReturnSuccess) {
        AlwaysLog(updateFailure, keyboardPrompt);

        if (kbdBacklightType == 0)
            removeProperty(backlightPrompt);
        removeProperty(FnKeyPrompt);
        removeProperty(alwaysOnUSBStatePrompt);

        return false;
    }

    if (backlightCap && kbdBacklightType == 0) {
        // Preserve low / high level on non keyboard triggered events
        if (!fromKeyboardEvent && backlightLevel)
            backlightLevel -= 1;
        // Inference from brightness cycle: 0 -> 1 -> 2 -> 0
        backlightLevel = (BIT(HA_BACKLIGHT_BIT) & state) ? (backlightLevel ? 2 : 1) : 0;
    }

    if (fromKeyboardEvent) {
        DebugLog(updateSuccess, keyboardPrompt, state);
    }

    if (backlightCap && kbdBacklightType == 0)
        setProperty(backlightPrompt, backlightLevel, 32);

    if (FnlockCap) {
        FnlockMode = BIT(HA_FNLOCK_BIT) & state;
        setProperty(FnKeyPrompt, FnlockMode);
    }

    if (alwaysOnUSBCap) {
        alwaysOnUSBMode = (BIT(HA_AOUSB_BIT) & state) != 0;

        if (!alwaysOnUSBMode)
            alwaysOnUSBState = 0;
        else if (alwaysOnUSBBatCap && (BIT(HA_AOUSBBAT_BIT) & state))
            alwaysOnUSBState = 2;
        else
            alwaysOnUSBState = 1;
        setProperty(alwaysOnUSBPrompt, alwaysOnUSBMode);
        setProperty(alwaysOnUSBStatePrompt, alwaysOnUSBState, 32);
    }

    return ok;
}

bool IdeaVPC::isPowerChanged() {
    bool ret = false;
    UInt32 powerState = adapterConnected;

    if (ec->validateObject("RPWR") == kIOReturnSuccess && ec->evaluateInteger("RPWR", &powerState) == kIOReturnSuccess)
        ret = (powerState != adapterConnected);

    adapterConnected = powerState;

    return ret;
}

void IdeaVPC::updateFeatureStatus() {
    auto features = OSDictionary::withCapacity(18);

    if (!features)
        return;
    auto add = [&](const char *key, bool available, const char *reason, const char *backend,
                   ReYogaControl::CapabilityState state = ReYogaControl::CapabilityState::unsupported) {
        auto entry = OSDictionary::withCapacity(5);

        if (!entry)
            return;
        const auto finalState = available ? ReYogaControl::CapabilityState::readWrite : state;
        entry->setObject("Available", available ? kOSBooleanTrue : kOSBooleanFalse);
        ReYogaProperty::setString(entry, "State", ReYogaControl::capabilityStateName(finalState));
        ReYogaProperty::setString(entry, "Reason", reason);
        ReYogaProperty::setString(entry, "Backend", backend);
        features->setObject(key, entry);
        entry->release();
    };

    const bool battery = getProperty("BatteryModeRaw") && vpc->validateObject(getBatteryMode) == kIOReturnSuccess &&
                         vpc->validateObject(setBatteryMode) == kIOReturnSuccess;
    auto schema = OSDynamicCast(OSNumber, getProperty("BatteryStateSchemaVersion"));
    const bool mappingReady = schema == nullptr || schema->unsigned32BitValue() != 2;
    const bool conservationCap = getProperty("ConservationCapability") != kOSBooleanFalse;
    const bool keyboardSetter = vpc->validateObject(setKeyboardMode) == kIOReturnSuccess;
    add(conservationPrompt, battery && mappingReady && conservationCap,
        !mappingReady      ? "Battery setter mapping requires the updated SSDT"
        : !conservationCap ? "Firmware conservation capability is clear"
        : battery          ? ""
                           : "ACPI GBMD/SBMC missing",
        "ACPI",
        !mappingReady ? ReYogaControl::CapabilityState::firmwareBlocked : ReYogaControl::CapabilityState::unsupported);
    add(rapidChargePrompt, battery && mappingReady && rapidChargeCap,
        !mappingReady    ? "Battery setter mapping requires the updated SSDT"
        : rapidChargeCap ? ""
                         : "Battery charge-mode capability is clear in GBMD",
        "ACPI",
        !mappingReady ? ReYogaControl::CapabilityState::firmwareBlocked : ReYogaControl::CapabilityState::unsupported);
    add(alwaysOnUSBStatePrompt, alwaysOnUSBCap && keyboardSetter && getProperty(alwaysOnUSBStatePrompt),
        alwaysOnUSBCap ? "" : "HALS Always-On USB capability is clear", "ACPI");
    add(FnKeyPrompt, FnlockCap && keyboardSetter && getProperty(FnKeyPrompt),
        FnlockCap ? "" : "HALS Fn Lock capability is clear", "ACPI");
    const bool backlightAvailable =
        backlightCap && (kbdBacklightType != 0 || keyboardSetter) && getProperty(backlightPrompt);
    add(backlightPrompt, backlightAvailable, backlightCap ? "" : "ACPI backlight unavailable; RGB may use USB HID",
        "ACPI");
    const bool backlightTimeoutAvailable = backlightAvailable && backlightPoller && backlightWakeObserved;
    add(backlightTimeoutPrompt, backlightTimeoutAvailable,
        !backlightAvailable      ? "ACPI backlight unavailable; RGB may use USB HID"
        : !backlightPoller       ? "Backlight idle timer unavailable"
        : !backlightWakeObserved ? "Keyboard idle timeout requires a compatible keyboard wake notification"
                                 : "",
        "ACPI",
        (backlightAvailable && backlightPoller && !backlightWakeObserved)
            ? ReYogaControl::CapabilityState::temporarilyUnavailable
            : ReYogaControl::CapabilityState::unsupported);
    UInt32 cap = 0, actual = 0;
    auto wmi = [&](const char *key, UInt32 capability, UInt32 getter) {
        cap = actual = 0;
        const bool capabilityRead = wmig && wmig->getGameZoneData(capability, &cap);
        const bool ok = capabilityRead && cap && wmig->getGameZoneData(getter, &actual);
        const char *reason = !wmig             ? "WMI Game Zone provider unavailable"
                             : !capabilityRead ? "WMI capability query failed; inspect the kernel WMI status"
                             : !cap            ? "Firmware reports this capability unavailable"
                             : !ok             ? "WMI state getter failed; inspect the kernel WMI status"
                                               : "";
        add(key, ok, reason, "WMI Game Zone");

        if (ok)
            setProperty(key, actual, 32);
        else
            removeProperty(key);
    };

    UInt32 smartFanCap = 0, smartFanActual = 0;
    const bool gzSmartFan = wmig && wmig->getGameZoneData(GAME_ZONE_WMI_CAP_SMARTFAN, &smartFanCap) && smartFanCap &&
                            wmig->getThermalMode(&smartFanActual);
    gzSmartFanCap = gzSmartFan;
    gzCustomThermalCap = gzSmartFan && smartFanCap >= 4;

    if (smartFanCap > 0)
        setProperty("SmartFanVersion", smartFanCap, 32);
    else
        removeProperty("SmartFanVersion");
    setProperty("CustomThermalModeSupported", gzCustomThermalCap);

    if (gzSmartFan) {
        add(smartFanPrompt, true, "", "WMI Game Zone");
        setProperty(smartFanPrompt, smartFanActual, 32);
    } else if (supportsThermalProfiles()) {
        const UInt32 profile = thermalProfileFromDYTC();
        add(smartFanPrompt, true, "", "ACPI DYTC");

        if (profile != 0)
            setProperty(smartFanPrompt, profile, 32);
        else
            removeProperty(smartFanPrompt);
    } else {
        const bool hasDYTCEvidence = !wmig && dytcThermalState != ReYogaControl::CapabilityState::unknown;
        const auto thermalState = hasDYTCEvidence ? dytcThermalState : ReYogaControl::CapabilityState::unsupported;
        const char *reason =
            hasDYTCEvidence && dytcThermalReason && dytcThermalReason[0] != '\0'
                ? dytcThermalReason
                : (!wmig ? "WMI Game Zone provider unavailable" : "Firmware reports this capability unavailable");
        add(smartFanPrompt, false, reason, !wmig ? "ACPI DYTC" : "WMI Game Zone", thermalState);
        removeProperty(smartFanPrompt);
    }

    if (wmig && gzAIEngineProbesLeft) {
        UInt32 subModeCount = 0;
        const bool countRead = wmig->getGameZoneData(GAME_ZONE_WMI_GET_LEARNING_PROFILE_COUNT, &subModeCount);
        gzAIEngineCap = gzSmartFan && countRead && subModeCount >= 2;
        // A failed read says nothing about the firmware, so it is tried again.
        gzAIEngineProbesLeft = gzSmartFan && countRead ? 0 : gzAIEngineProbesLeft - 1;
        AlwaysLog("AI Engine sub-modes: %s count=%u, %s", countRead ? "read" : "unread", subModeCount,
                  gzAIEngineCap ? "available" : "unavailable");
    }

    UInt32 aiSubMode = 0;
    const bool aiReadable =
        wmig && gzAIEngineCap && wmig->getGameZoneData(GAME_ZONE_WMI_GET_INTELLIGENT_SUB_MODE, &aiSubMode);
    const bool balanced = smartFanActual == kGameZoneThermalModeBalanced;

    if (!gzAIEngineCap) {
        add(aiEnginePrompt, false, "Firmware has no AI Engine sub-modes", "WMI Game Zone");
        removeProperty(aiEnginePrompt);
    } else if (!aiReadable) {
        add(aiEnginePrompt, false, "WMI state getter failed; inspect the kernel WMI status", "WMI Game Zone",
            ReYogaControl::CapabilityState::temporarilyUnavailable);
        removeProperty(aiEnginePrompt);
    } else {
        add(aiEnginePrompt, balanced, balanced ? "" : "Firmware applies the AI Engine only in Balanced",
            "WMI Game Zone", ReYogaControl::CapabilityState::temporarilyUnavailable);
        setProperty(aiEnginePrompt, aiSubMode != 0 ? 1U : 0U, 32);
    }

    wmi(overDrivePrompt, GAME_ZONE_WMI_CAP_OVER_DRIVE, GAME_ZONE_WMI_GET_OVER_DRIVE);

    // IsACFitForOC and GetPowerChargeMode both report 1 only on a full-power adapter; Lenovo Legion
    // Toolkit reads the pair the same way. Without one, GKCN SetSmartFanMode runs Performance and
    // Custom as Balanced, while GetSmartFanMode still reports the requested mode.
    UInt32 adapterFit = 0, chargeMode = 0;

    if (wmig && wmig->getGameZoneData(GAME_ZONE_WMI_GET_AC_FIT_FOR_OC, &adapterFit) &&
        wmig->getGameZoneData(GAME_ZONE_WMI_GET_CHARGE_MODE, &chargeMode))
        setProperty(adapterFullPowerPrompt, adapterFit == 1 && chargeMode == 1 ? 1U : 0U, 32);
    else
        removeProperty(adapterFullPowerPrompt);
    UInt32 tpCap = 0, tpActual = 0;
    const bool gzTouchpad = wmig && wmig->getGameZoneData(GAME_ZONE_WMI_CAP_TOUCHPAD, &tpCap) && tpCap &&
                            wmig->getGameZoneData(GAME_ZONE_WMI_GET_TOUCHPAD, &tpActual);
    gzTouchpadCap = gzTouchpad;

    if (!gzTouchpad && touchpadCap && !touchpadStateKnown) {
        UInt32 tpState = 0, retries = 0;

        if (read_ec_data(VPCCMD_R_TOUCHPAD, &tpState, &retries)) {
            TouchPadEnabledHW = (tpState != 0);
            touchpadStateKnown = true;
        }
    }

    if (gzTouchpad) {
        add(touchpadLockPrompt, true, "", "WMI Game Zone");
        setProperty(touchpadLockPrompt, tpActual, 32);
    } else if (touchpadCap && touchpadStateKnown) {
        add(touchpadLockPrompt, true, "", "ACPI VPC");
        setProperty(touchpadLockPrompt, static_cast<UInt32>(TouchPadEnabledHW ? 0 : 1), 32);
    } else {
        const char *reason = !wmig ? "Touchpad control unavailable" : "Firmware reports this capability unavailable";
        add(touchpadLockPrompt, false, reason, !wmig ? "ACPI VPC" : "WMI Game Zone");
        removeProperty(touchpadLockPrompt);
    }

    bool state = false;
    // The capability covers only WMAA SetFanCooling; LENOVO_FAN_METHOD full speed (WMB2 1/2)
    // is a separate interface and is confirmed by its own getter below.
    bool gameZoneCooling = false;
    const bool gzCooling = gameZoneFullSpeedRoute(gameZoneCooling);
    const bool omCooling =
        !gzCooling && ((wmig && wmig->supportsOtherModeFanFullSpeed()) || (wmio && wmio->supportsFanFullSpeed()));
    const bool wmiCoolingSupported = gzCooling || omCooling;
    bool ok = false;

    if (gzCooling)
        ok = wmig->getFanFullSpeed(&state, gameZoneCooling);
    else if (omCooling)
        // Ask the provider that receives the command.
        ok = wmig && wmig->supportsOtherModeFanFullSpeed() ? wmig->getOtherModeFanFullSpeed(&state)
                                                           : wmio->getFanFullSpeed(&state);
    const bool coolingAvailable = ok && wmiCoolingSupported;
    // A profile that lists the modes firmware runs Full Speed in makes it wait for one of them;
    // Full Speed that is still on stays available so it can be turned off.
    const bool modeRestricted = nativeProfile && nativeProfile->fullSpeedModeMask;
    const bool modeAllowed = !modeRestricted || (gzSmartFan && fullSpeedAllowedInMode(smartFanActual));

    if (coolingAvailable && !modeAllowed && !state)
        add(fullFanPrompt, false,
            nativeProfile->fullSpeedModeMask == kFullSpeedModeCustom
                ? "Firmware runs Full Speed only in Custom on this model"
                : "Firmware does not run Full Speed in this power profile",
            gzCooling ? "WMI Fan" : "WMI Other Mode", ReYogaControl::CapabilityState::temporarilyUnavailable);
    else
        add(fullFanPrompt, coolingAvailable,
            !wmiCoolingSupported ? "Firmware does not advertise fan cooling control"
            : ok                 ? ""
                                 : "Fan full-speed getter failed or interface missing",
            gzCooling ? "WMI Fan" : "WMI Other Mode");

    if (coolingAvailable && ok)
        setProperty(fullFanPrompt, state);
    else
        removeProperty(fullFanPrompt);
    UInt32 lightingOwner = 0;

    if (legionBridge && ec && ec->validateObject("RYLO") == kIOReturnSuccess &&
        ec->evaluateInteger("RYLO", &lightingOwner) == kIOReturnSuccess)
        setProperty("LightingControlOwner", lightingOwner, 32);
    else
        removeProperty("LightingControlOwner");
    auto lightReason = [&](const char *key) -> const char * {
        auto text = wmig ? OSDynamicCast(OSString, wmig->getProperty(key)) : nullptr;

        return text ? text->getCStringNoCopy() : "WMI lighting provider unavailable";
    };

    ok = wmig && wmig->getYLogoStatus(&state);
    add(yLogoPrompt, ok, ok ? "" : lightReason("LogoLightingReason"), "WMI Lighting");

    if (ok)
        setProperty(yLogoPrompt, state);
    else
        removeProperty(yLogoPrompt);
    ok = wmig && wmig->getPortLightingStatus(&state);
    add(portLightingPrompt, ok, ok ? "" : lightReason("PortLightingReason"), "WMI Lighting");

    if (ok)
        setProperty(portLightingPrompt, state);
    else
        removeProperty(portLightingPrompt);
    bool wmiFanTargetCap[2]{false, false};
    UInt32 wmiFanTargets[2]{0, 0};
    LenovoFanRange wmiFanRanges[2]{};

    for (UInt32 fan = 0; fan < 2; ++fan) {
        const bool pending = (wmiFanRestoreMask & (1U << fan)) != 0;

        if ((!pending || !wmiFanUsesWMIO[fan]) && wmig && wmig->supportsFanTarget(fan)) {
            wmiFanTargetCap[fan] = true;
            wmiFanTargets[fan] = wmig->getFanTarget(fan);
            wmig->getFanRange(fan, &wmiFanRanges[fan]);
        } else if ((!pending || wmiFanUsesWMIO[fan]) && wmio && wmio->supportsFanTarget(fan)) {
            wmiFanTargetCap[fan] = true;
            wmiFanTargets[fan] = wmio->getFanTarget(fan);
            wmio->getFanRange(fan, &wmiFanRanges[fan]);
        }

        // A target set by a level or the curve is not a manual one.
        if (fanCurveBackend == FanCurveBackend::otherModeTarget && fanCurveLevel[fan])
            wmiFanTargets[fan] = 0;
    }

    const bool anyWMIFanTarget = wmiFanTargetCap[0] || wmiFanTargetCap[1];

    if (anyWMIFanTarget) {
        setProperty("ManualFanProtocolVersion", 1, 32);
        setProperty("FanControlMode",
                    static_cast<UInt32>((wmiFanManualModified || wmiFanTargets[0] > 0 || wmiFanTargets[1] > 0) ? 1 : 0),
                    32);
        add("FanControlMode", true, "", "WMI Other Mode");
        const char *targetKeys[2] = {"Fan1TargetRPM", "Fan2TargetRPM"};
        const char *stepKeys[2] = {"Fan1TargetRPMStep", "Fan2TargetRPMStep"};
        const char *minKeys[2] = {"Fan1MinRPM", "Fan2MinRPM"};
        const char *maxKeys[2] = {"Fan1MaxRPM", "Fan2MaxRPM"};

        for (UInt32 fan = 0; fan < 2; ++fan) {
            if (wmiFanTargetCap[fan]) {
                setProperty(targetKeys[fan], wmiFanTargets[fan], 32);
                setProperty(stepKeys[fan], 100U, 32);
                setProperty(minKeys[fan], wmiFanRanges[fan].minRPM, 32);
                setProperty(maxKeys[fan], wmiFanRanges[fan].maxRPM, 32);
                add(targetKeys[fan], true, "", "WMI Other Mode");
            } else {
                removeProperty(targetKeys[fan]);
                removeProperty(stepKeys[fan]);
                add(targetKeys[fan], false, "Firmware does not advertise writable WMI fan target for this fan",
                    "Unavailable");
            }
        }
    } else {
        removeProperty("ManualFanProtocolVersion");
        removeProperty("FanControlMode");
        removeProperty("Fan1TargetRPM");
        removeProperty("Fan2TargetRPM");
        removeProperty("Fan1TargetRPMStep");
        removeProperty("Fan2TargetRPMStep");
        add("FanControlMode", false, kUnsupportedManualFanReason, "Unavailable");
        add("Fan1TargetRPM", false, kUnsupportedManualFanReason, "Unavailable");
        add("Fan2TargetRPM", false, kUnsupportedManualFanReason, "Unavailable");
    }

    const char *rawKeys[] = {
        "YLogoRawState",   "YLogoRawBrightness",     "PortLightingRawState",   "PortLightingRawBrightness",
        "FanFullSpeedRaw", "LogoLightingCapability", "PortLightingCapability", "LightingCommandStage"};

    for (const char *raw : rawKeys) {
        auto value = wmig ? wmig->getProperty(raw) : nullptr;

        if (value)
            setProperty(raw, value);
        else
            removeProperty(raw);
    }

    auto ranges = OSDictionary::withCapacity(2);
    bool powerSupported[kBasePowerLimitCount] = {false, false};
    nativePowerLimitActive = false;
    nativePowerLimitMask[0] = false;
    nativePowerLimitMask[1] = false;
    const char *powerKeys[] = {"CPUBoostPower", "CPUSustainedPower"};
    UInt32 activeThermalMode = 0;
    // Profile 0 denotes global CapData01 attributes saved before Game Zone discovery.
    const bool basePowerLimitsSaved = hasModifiedPowerLimit(0, kBasePowerLimitCount);
    const bool globalPowerLimits = basePowerLimitsSaved && powerLimitsUseNative && powerLimitsGlobal;
    const bool thermalModeKnown = globalPowerLimits || !wmig || wmig->getThermalMode(&activeThermalMode);
    UInt32 limitMode = activeThermalMode;
    const bool limitProfileMatches = !powerLimitsSaved || ((thermalModeKnown || getPowerLimitMode(&limitMode)) &&
                                                           limitMode == powerLimitsProfile);
    auto publishRange = [&](const char *key, const UInt32 range[4], bool hasDefault = false, UInt32 defVal = 0) {
        if (!ranges || !range[1] || range[2] >= range[3])
            return;
        auto item = OSDictionary::withCapacity(hasDefault ? 4 : 3);

        if (item) {
            ReYogaProperty::setNumber(item, "Step", range[1], 32);
            ReYogaProperty::setNumber(item, "Min", range[2], 32);
            ReYogaProperty::setNumber(item, "Max", range[3], 32);

            if (hasDefault)
                ReYogaProperty::setNumber(item, "Default", defVal, 32);
            ranges->setObject(key, item);
            item->release();
        }
    };

    // CapData01 describes its own writability, so it is preferred over the legacy CPU method,
    // whose getters also initialize firmware SystemMemory fields. A saved journal stays bound
    // to the transport that modified it until the limits are restored.
    for (unsigned i = 0; i < kBasePowerLimitCount; ++i) {
        const bool legacyBound = basePowerLimitsSaved && !powerLimitsUseNative;
        const bool nativeBound = basePowerLimitsSaved && powerLimitsUseNative && powerLimitModified[i];
        UInt32 nativeRange[4] = {};
        bool nativeWritable = false;
        bool customModeOnly = false;
        const UInt8 featureId = otherModeCPUPowerFeature(i);
        // A bound journal keeps its provider; otherwise Game Zone is asked before Other Mode.
        const bool askGameZone = !legacyBound && wmig && (!nativeBound || !powerLimitUsesWMIO[i]);
        const bool askOtherMode = !legacyBound && wmio && (!nativeBound || powerLimitUsesWMIO[i]);
        bool hasNative = askGameZone && wmig->getOtherModePowerLimit(featureId, activeThermalMode, nativeRange,
                                                                     &nativeWritable, &customModeOnly);

        if (!hasNative && askOtherMode)
            hasNative = wmio->getOtherModePowerLimit(featureId, activeThermalMode, nativeRange, &nativeWritable,
                                                     &customModeOnly);

        if (hasNative && !thermalModeKnown)
            nativeWritable = false;
        UInt32 legacyRange[4] = {};
        const bool hasLegacy = !(hasNative && nativeWritable) && !nativeBound && wmig &&
                               wmig->getPowerLimit(cpuPowerGetter(i), legacyRange);

        if (hasLegacy) {
            powerSupported[i] = true;
            const bool legacyEditsAllowed = limitProfileMatches && (!basePowerLimitsSaved || !powerLimitsUseNative);
            const bool restorable = powerLimitModified[i] || LegionCustomLimits::onStep(legacyRange[0], legacyRange[1],
                                                                                        legacyRange[2], legacyRange[3]);
            add(powerKeys[i], legacyEditsAllowed && restorable,
                !legacyEditsAllowed
                    ? "Return to the modified power profile and reset its limits before making further edits"
                : !restorable ? kUnrestorableLimitReason
                              : "",
                "WMI CPU", ReYogaControl::CapabilityState::temporarilyUnavailable);
            publishRange(powerKeys[i], legacyRange);
            setProperty(powerKeys[i], legacyRange[0], 32);
            continue;
        }

        if (hasNative) {
            nativePowerLimitMask[i] = nativeWritable;
            nativePowerLimitActive = nativePowerLimitActive || nativeWritable;
            powerSupported[i] = nativeWritable;
            const bool nativeEditsAllowed = limitProfileMatches && (!basePowerLimitsSaved || powerLimitsUseNative);
            const bool restorable = powerLimitModified[i] || LegionCustomLimits::onStep(nativeRange[0], nativeRange[1],
                                                                                        nativeRange[2], nativeRange[3]);
            const auto nativeState = !(nativeEditsAllowed && restorable) && nativeWritable
                                         ? ReYogaControl::CapabilityState::temporarilyUnavailable
                                     : nativeWritable ? ReYogaControl::CapabilityState::readWrite
                                     : customModeOnly ? ReYogaControl::CapabilityState::temporarilyUnavailable
                                                      : ReYogaControl::CapabilityState::readOnly;
            const char *nativeReason =
                !nativeEditsAllowed && nativeWritable
                    ? "Return to the modified power profile and reset its limits before making further edits"
                : nativeWritable ? restorable ? "" : kUnrestorableLimitReason
                : customModeOnly ? "Firmware allows CPU power-limit edits only in Custom thermal mode"
                                 : "Firmware reports CPU power limit as read-only";
            add(powerKeys[i], nativeWritable && nativeEditsAllowed && restorable, nativeReason, "WMI CapData01", nativeState);
            publishRange(powerKeys[i], nativeRange);
            setProperty(powerKeys[i], nativeRange[0], 32);
            continue;
        }

        add(powerKeys[i], false, "CPU WMI power-limit range unavailable", "Unavailable",
            ReYogaControl::CapabilityState::unsupported);
        removeProperty(powerKeys[i]);
    }

    const bool cpuLimitDiagStale =
        !cpuLimitDiagValid || (thermalModeKnown && activeThermalMode != cpuLimitDiagMode);

    if (!wmig) {
        cpuLimitDiagValid = false;
        cpuLimitDiagHasTransientError = false;
        removeProperty("CPUPowerLimitDiagnostics");
    } else if (cpuLimitDiagStale || (cpuLimitDiagHasTransientError && cpuLimitDiagRetriesLeft > 0)) {
        cpuLimitDiagRetriesLeft = cpuLimitDiagStale ? kCPULimitDiagRetries : cpuLimitDiagRetriesLeft - 1;
        auto diag = OSDictionary::withCapacity(LegionCustomLimits::kCount);
        bool anyTransient = false;

        if (diag != nullptr) {
            for (unsigned i = 0; i < LegionCustomLimits::kCount; ++i) {
                const auto &desc = LegionCustomLimits::kDescriptors[i];
                auto entry = OSDictionary::withCapacity(8);

                if (entry == nullptr)
                    continue;
                UInt32 values[5] = {};
                bool hasDefault = false;
                OSData *raw = nullptr;
                LegionCustomLimits::ReadStatus status = LegionCustomLimits::ReadStatus::unsupported;
                const bool ok = wmig->getCPULimit(i, activeThermalMode, values, &hasDefault, &raw, &status);

                if (!ok && status == LegionCustomLimits::ReadStatus::transientError)
                    anyTransient = true;

                if (wmig->cpuLimitUsesOtherMode(i))
                    ReYogaProperty::setNumber(entry, "FeatureID", desc.otherModeFeature, 8);
                else
                    ReYogaProperty::setNumber(entry, "MethodID", desc.getMethod, 32);

                if (auto interface = OSString::withCString(wmig->cpuLimitBackend(i))) {
                    entry->setObject("Interface", interface);
                    interface->release();
                }

                const char *statusText = ok ? "ok"
                                         : status == LegionCustomLimits::ReadStatus::transientError
                                             ? "temporarily_unavailable"
                                             : "unsupported";

                if (auto statusStr = OSString::withCString(statusText)) {
                    entry->setObject("Status", statusStr);
                    statusStr->release();
                }

                if (raw != nullptr) {
                    entry->setObject("Raw", raw);
                    raw->release();
                }

                if (ok) {
                    auto curNum = OSNumber::withNumber(values[0], 32);
                    auto stepNum = OSNumber::withNumber(values[1], 32);
                    auto minNum = OSNumber::withNumber(values[2], 32);
                    auto maxNum = OSNumber::withNumber(values[3], 32);

                    if (curNum && stepNum && minNum && maxNum) {
                        entry->setObject("Current", curNum);
                        entry->setObject("Step", stepNum);
                        entry->setObject("Min", minNum);
                        entry->setObject("Max", maxNum);
                    }

                    OSSafeReleaseNULL(curNum);
                    OSSafeReleaseNULL(stepNum);
                    OSSafeReleaseNULL(minNum);
                    OSSafeReleaseNULL(maxNum);

                    if (hasDefault) {
                        if (auto defNum = OSNumber::withNumber(values[4], 32)) {
                            entry->setObject("Default", defNum);
                            defNum->release();
                        }
                    }
                }

                diag->setObject(desc.key, entry);
                entry->release();
            }

            setProperty("CPUPowerLimitDiagnostics", diag);
            diag->release();
            cpuLimitDiagValid = true;
            cpuLimitDiagHasTransientError = anyTransient;
            cpuLimitDiagMode = thermalModeKnown ? activeThermalMode : 0;
        }
    }

    // Publish extended CPU limits (LegionCustomLimits::kDescriptors).
    {
        const bool inCustomMode = thermalModeKnown && activeThermalMode == kGameZoneThermalModeCustom;
        const bool cpuProfileMatches = limitProfileMatches && !powerLimitsGlobal;
        auto cachedDiag = OSDynamicCast(OSDictionary, getProperty("CPUPowerLimitDiagnostics"));

        for (unsigned i = 0; i < LegionCustomLimits::kCount; ++i) {
            const auto &desc = LegionCustomLimits::kDescriptors[i];
            auto entry = cachedDiag ? OSDynamicCast(OSDictionary, cachedDiag->getObject(desc.key)) : nullptr;
            auto statusStr = entry ? OSDynamicCast(OSString, entry->getObject("Status")) : nullptr;
            const bool ok = statusStr && statusStr->isEqualTo("ok");
            const bool transient = statusStr && statusStr->isEqualTo("temporarily_unavailable");

            if (!ok) {
                removeProperty(desc.key);
                add(desc.key, false,
                    transient ? "CPU limit temporarily unavailable" : "Limit not reported by this firmware", "WMI CPU",
                    transient ? ReYogaControl::CapabilityState::temporarilyUnavailable
                              : ReYogaControl::CapabilityState::unsupported);
                continue;
            }

            auto curNum = OSDynamicCast(OSNumber, entry->getObject("Current"));
            auto minNum = OSDynamicCast(OSNumber, entry->getObject("Min"));
            auto maxNum = OSDynamicCast(OSNumber, entry->getObject("Max"));
            auto stepNum = OSDynamicCast(OSNumber, entry->getObject("Step"));
            auto defNum = OSDynamicCast(OSNumber, entry->getObject("Default"));

            if (curNum != nullptr)
                setProperty(desc.key, curNum->unsigned32BitValue(), 32);

            const char *backend = wmig ? wmig->cpuLimitBackend(i) : "WMI CPU";
            bool restorable = powerLimitModified[kBasePowerLimitCount + i];

            if (minNum != nullptr && maxNum != nullptr && stepNum != nullptr) {
                const UInt32 limitRange[4] = {curNum != nullptr ? curNum->unsigned32BitValue() : 0,
                                              stepNum->unsigned32BitValue(), minNum->unsigned32BitValue(),
                                              maxNum->unsigned32BitValue()};
                publishRange(desc.key, limitRange, defNum != nullptr,
                             defNum != nullptr ? defNum->unsigned32BitValue() : 0);
                restorable = restorable ||
                             LegionCustomLimits::onStep(limitRange[0], limitRange[1], limitRange[2], limitRange[3]);
            }

            if (!inCustomMode) {
                add(desc.key, false, "Available only in Custom thermal mode (0xFF)", backend,
                    ReYogaControl::CapabilityState::temporarilyUnavailable);
            } else if (!cpuProfileMatches) {
                add(desc.key, false,
                    "Return to the modified power profile and reset its limits before making further edits", backend,
                    ReYogaControl::CapabilityState::temporarilyUnavailable);
            } else if (!restorable) {
                add(desc.key, false, kUnrestorableLimitReason, backend,
                    ReYogaControl::CapabilityState::temporarilyUnavailable);
            } else {
                add(desc.key, true, "", backend, ReYogaControl::CapabilityState::readWrite);
            }
        }
    }

    const bool nativeMode = basePowerLimitsSaved ? powerLimitsUseNative : nativePowerLimitActive;
    // The extended limits reset through the interface that changed them, whatever the cached reading says.
    const bool resetAvailable = powerLimitsSaved && limitProfileMatches &&
                                (!powerLimitModified[0] || powerSupported[0]) &&
                                (!powerLimitModified[1] || powerSupported[1]);
    add("CPUPowerReset", resetAvailable,
        !limitProfileMatches ? "Return to the modified power profile before resetting its limits"
        : resetAvailable     ? ""
                             : "CPU profile reset interface unavailable",
        nativeMode ? "WMI CapData01" : "WMI CPU",
        !limitProfileMatches ? ReYogaControl::CapabilityState::temporarilyUnavailable
                             : ReYogaControl::CapabilityState::unsupported);
    setProperty("CPUPowerModified", powerLimitsSaved);

    if (powerLimitsSaved)
        setProperty("CPUPowerPendingProfile", powerLimitsProfile, 32);
    else
        removeProperty("CPUPowerPendingProfile");
    setProperty("CPUPowerReset", static_cast<UInt64>(0), 32);

    if (ranges) {
        setProperty("PowerLimitRanges", ranges);
        ranges->release();
    }

    if (fanCurveBackend == FanCurveBackend::none)
        add("CustomFanCurve", false, fanCurveReason ? fanCurveReason : kUnsupportedManualFanReason,
            fanCurveBackendName(fanCurveBackend),
            fanCurveReason ? ReYogaControl::CapabilityState::readOnly : ReYogaControl::CapabilityState::unsupported);
    else
        add("CustomFanCurve", true, "", fanCurveBackendName(fanCurveBackend));

    if (fanMinimumSupported || fanCurveBackend == FanCurveBackend::firmwareTable ||
        fanCurveBackend == FanCurveBackend::ecTable)
        add(fanMinimumPrompt, true, "",
            fanCurveBackendName(fanMinimumSupported ? FanCurveBackend::firmwareTable : fanCurveBackend));
    else
        add(fanMinimumPrompt, false, "Firmware has no fan table to raise", "Unavailable");

    if (fanCurveBackend == FanCurveBackend::ecTable) {
        add(fanRampPrompt, true, "", fanCurveBackendName(fanCurveBackend));
        setProperty(fanRampPrompt, ecRampTarget, 8);
    } else {
        add(fanRampPrompt, false, "Fan ramp needs the EC fan table backend", fanCurveBackendName(fanCurveBackend));
        removeProperty(fanRampPrompt);
    }

    setProperty("FeatureStatus", features);
    features->release();
}

bool IdeaVPC::evaluateProfileField(unsigned sensorIndex, UInt32 &value) {
    if (!nativeProfile || sensorIndex >= ReYogaSensor::Count)
        return false;
    const char *path = nativeProfile->fields[sensorIndex];

    if (!path || path[0] == '\0')
        return false;
    UInt32 raw = 0;
    bool ok = false;
    const char *leaf = ReYogaFirmware::leafName(path);

    if (ec && leaf[0] != '\0')
        ok = ec->evaluateInteger(leaf, &raw) == kIOReturnSuccess;

    if (!ok && vpc && leaf[0] != '\0')
        ok = vpc->evaluateInteger(leaf, &raw) == kIOReturnSuccess;

    if (!ok && leaf != path) {
        if (ec)
            ok = ec->evaluateInteger(path, &raw) == kIOReturnSuccess;

        if (!ok && vpc)
            ok = vpc->evaluateInteger(path, &raw) == kIOReturnSuccess;

        if (!ok) {
            auto tryEval = [&](const char *candidate) -> bool {
                return (ec && ec->evaluateInteger(candidate, &raw) == kIOReturnSuccess) ||
                       (vpc && vpc->evaluateInteger(candidate, &raw) == kIOReturnSuccess);
            };

            auto tryWithECFallback = [&](const char *candidate) -> bool {
                if (tryEval(candidate))
                    return true;
                const char *ec0 = strnstr(const_cast<char *>(candidate), ".EC0.", strlen(candidate));

                if (ec0 && strlen(candidate) < 64) {
                    char ecAlt[64]{};
                    const size_t pre = static_cast<size_t>(ec0 - candidate);
                    memcpy(ecAlt, candidate, pre);
                    snprintf(ecAlt + pre, sizeof(ecAlt) - pre, ".EC.%s", ec0 + 5);

                    return tryEval(ecAlt);
                }

                return false;
            };

            ok = tryWithECFallback(path);

            if (!ok) {
                char alt[64]{};
                const char *intelBridge = strnstr(const_cast<char *>(path), "PC00.LPCB", strlen(path));
                const char *amdBridge = strnstr(const_cast<char *>(path), "PCI0.LPC0", strlen(path));

                if (intelBridge && strlen(path) < sizeof(alt)) {
                    const size_t pre = static_cast<size_t>(intelBridge - path);
                    memcpy(alt, path, pre);
                    snprintf(alt + pre, sizeof(alt) - pre, "PCI0.LPC0%s", intelBridge + 9);
                    ok = tryWithECFallback(alt);
                } else if (amdBridge && strlen(path) < sizeof(alt)) {
                    const size_t pre = static_cast<size_t>(amdBridge - path);
                    memcpy(alt, path, pre);
                    snprintf(alt + pre, sizeof(alt) - pre, "PC00.LPCB%s", amdBridge + 9);
                    ok = tryWithECFallback(alt);
                }
            }

            if (!ok) {
                char alt[64]{};
                const char *pci0 = strnstr(const_cast<char *>(path), "PCI0", strlen(path));
                const char *pc00 = strnstr(const_cast<char *>(path), "PC00", strlen(path));

                if (pci0 && !pc00 && strlen(path) < sizeof(alt)) {
                    const size_t pre = static_cast<size_t>(pci0 - path);
                    memcpy(alt, path, pre);
                    snprintf(alt + pre, sizeof(alt) - pre, "PC00%s", pci0 + 4);
                    ok = tryWithECFallback(alt);
                } else if (pc00 && !pci0 && strlen(path) < sizeof(alt)) {
                    const size_t pre = static_cast<size_t>(pc00 - path);
                    memcpy(alt, path, pre);
                    snprintf(alt + pre, sizeof(alt) - pre, "PCI0%s", pc00 + 4);
                    ok = tryWithECFallback(alt);
                }
            }
        }
    }

    if (!ok)
        return false;

    return ReYogaFirmware::validSample(sensorIndex, raw, nativeProfile->scales[sensorIndex], value);
}

void IdeaVPC::updateTelemetry() {
    if (!telemetryAwake)
        return;
    const bool trace = firmwareTrace && sampleSequence < kTracedFirmwareRefreshes;

    if (trace)
        AlwaysLog("Firmware begin: telemetry source=%s", legionBridge    ? "ACPI bridge"
                                                         : nativeProfile ? "Native ACPI"
                                                                         : "WMI");
    auto status = OSDictionary::withCapacity(4);
    auto sources = OSDictionary::withCapacity(4);
    static_assert(sizeof(nativeProfile->fields) / sizeof(nativeProfile->fields[0]) == ReYogaSensor::Count,
                  "Sensor descriptors must match the generated profile schema");

    for (unsigned i = ReYogaSensor::Fan1; i < ReYogaSensor::Count; ++i) {
        const auto &sensor = ReYogaSensor::descriptors[i];
        UInt32 value = 0;
        bool ok = false;

        if (sensor.isFan && !legionBridge && !nativeProfile && wmig && !wmio && wmig->fanCount > 0 &&
            i >= wmig->fanCount) {
            removeProperty(sensor.property);

            if (status)
                ReYogaProperty::setString(status, sensor.property, "not reported by the firmware fan count");

            if (sources)
                ReYogaProperty::setString(sources, sensor.property, "Unavailable");
            continue;
        }

        if (legionBridge)
            ok = ec->evaluateInteger(sensor.bridgeMethod, &value) == kIOReturnSuccess;
        else if (nativeProfile)
            ok = evaluateProfileField(i, value);
        const char *source = legionBridge ? "ACPI bridge" : nativeProfile ? "Native ACPI" : "WMI";
        auto valid = [&sensor](UInt32 sample) {
            return sensor.isFan ? sample < ReYogaControl::kMaxValidFanRPM : sample > 0 && sample < 125;
        };

        ok = ok && valid(value);

        if (!ok && wmig) {
            source = "WMI";

            if (sensor.isFan) {
                ok = wmig->hasFanMethod
                         ? wmig->getFanSpeed(i, &value)
                         : wmig->getGameZoneData(
                               i == ReYogaSensor::Fan1 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, &value);

                if (!ok || !valid(value)) {
                    source = "WMI Other Mode";
                    ok = wmig->getOtherModeFanSpeed(i, &value);
                }
            } else {
                ok = i == ReYogaSensor::CPU ? wmig->getCPUTemperature(&value) : wmig->getGPUTemperature(&value);
            }

            ok = ok && valid(value);
        }

        if (!ok && wmio) {
            source = "WMI Other Mode";

            if (sensor.isFan)
                ok = wmio->getFanSpeed(i, &value);
            else
                ok = i == ReYogaSensor::CPU ? wmio->getCPUTemperature(&value) : wmio->getGPUTemperature(&value);
            ok = ok && valid(value);
        }

        if (sources)
            ReYogaProperty::setString(sources, sensor.property, ok ? source : "Unavailable");

        if (ok)
            setProperty(sensor.property, value, 32);
        else
            removeProperty(sensor.property);

        if (status)
            ReYogaProperty::setString(status, sensor.property,
                                      ok ? "ok"
                                         : (!sensor.isFan && value == 0
                                                ? "firmware returned zero; sensor may be powered off"
                                                : "ACPI/WMI read failed or value invalid"));
    }

    // Status and source maps change only when a read fails or falls back to another source.
    // Republish them on change so a 500 ms sample does not replace two registry dictionaries.
    // The map is borrowed; setProperty retains it when it is published.
    auto publishIfChanged = [this](const char *key, OSDictionary *map) {
        OSObject *current = copyProperty(key);
        auto published = OSDynamicCast(OSDictionary, current);

        if (!published || !published->isEqualTo(map))
            setProperty(key, map);
        OSSafeReleaseNULL(current);
    };

    if (status) {
        publishIfChanged("SensorStatus", status);
        status->release();
    }

    if (sources) {
        publishIfChanged("SensorSources", sources);
        sources->release();
    }

    setProperty("TelemetrySource", legionBridge    ? "ACPI bridge / firmware RPM resolution"
                                   : nativeProfile ? "Native ACPI / reviewed field units"
                                                   : "WMI / firmware RPM resolution");
    UInt32 profile = 0;

    if (wmig && wmig->getThermalMode(&profile) &&
        ((profile >= kGameZoneThermalModeQuiet && profile <= kGameZoneThermalModePerformance) ||
         (gzCustomThermalCap && profile == kGameZoneThermalModeCustom) || profile == kGameZoneThermalModeExtreme)) {
        auto previous = OSDynamicCast(OSNumber, getProperty(smartFanPrompt));
        const bool changed = previous == nullptr || previous->unsigned32BitValue() != profile;
        setProperty(smartFanPrompt, profile, 32);

        rewriteFanTableAfterModeChange(profile);

        if (changed && sampleSequence % 4 != 0)
            updateFeatureStatus();
    }

    setProperty("CPUPowerModified", powerLimitsSaved);

    if (powerLimitsSaved)
        setProperty("CPUPowerPendingProfile", powerLimitsProfile, 32);
    else
        removeProperty("CPUPowerPendingProfile");

    if (wmih && wmih->consumeThermalRefresh() && !gzSmartFanCap && supportsThermalProfiles()) {
        updateDYTC();
        updateFeatureStatus();
    }

    if (sampleSequence % 4 == 0) {
        updateBattery(false);
        updateKeyboard(false);

        if (!gzSmartFanCap && supportsThermalProfiles())
            updateDYTC();
        updateFeatureStatus();
        publishLiveECTable();
        publishLiveECState();
    }

    const UInt64 ms = uptimeMilliseconds();
    setProperty("SensorSampleTimeMS", ms, 64);
    setProperty("SensorSampleSequence", ++sampleSequence, 64);

    if (sampleSequence == 1 || sampleSequence % (detailedTelemetry ? 4 : 20) == 0)
        DebugLog("sample=%llu source=%s timeMS=%llu", sampleSequence,
                 legionBridge    ? "ACPI-bridge"
                 : nativeProfile ? "Native ACPI"
                                 : "WMI",
                 ms);

    if (trace)
        AlwaysLog("Firmware end: telemetry");
}
