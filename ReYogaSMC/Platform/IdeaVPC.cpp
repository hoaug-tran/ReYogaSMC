//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/7/11.
//  Copyright © 2020 Zhen. All rights reserved.
#include "IdeaVPC.hpp"
#include "ReYogaWMI.hpp"
#include "../WMI/IdeaWMI.hpp"
OSDefineMetaClassAndStructors(IdeaVPC, ReYogaVPC);

void IdeaVPC::updateAll() {
    if (safeMode)
        return;
    const bool trace = firmwareTrace && firmwareRefreshTraces < kTracedFirmwareRefreshes;

    if (trace)
        ++firmwareRefreshTraces;

    if (trace)
        AlwaysLog("Firmware begin: battery state");
    updateBattery();

    if (trace)
        AlwaysLog("Firmware end: battery state; begin: keyboard state");
    updateKeyboard();

    if (trace)
        AlwaysLog("Firmware end: keyboard state; begin: VPC event handshake");
    updateVPC();

    if (trace)
        AlwaysLog("Firmware end: VPC event handshake");

    if (wmig) {
        UInt32 val = 0;

        if (wmig->getThermalMode(&val))
            setProperty(smartFanPrompt, val, 32);

        if (wmig->getGameZoneData(GAME_ZONE_WMI_GET_OVER_DRIVE, &val))
            setProperty(overDrivePrompt, val, 32);

        if (wmig->getGameZoneData(GAME_ZONE_WMI_GET_TOUCHPAD, &val))
            setProperty(touchpadLockPrompt, val, 32);

        if (wmig->hasLightingMethod) {
            bool en = false;

            if (wmig->getYLogoStatus(&en)) {
                yLogoMode = en;
                setProperty(yLogoPrompt, yLogoMode);
            }

            if (wmig->getPortLightingStatus(&en)) {
                portLightingMode = en;
                setProperty(portLightingPrompt, portLightingMode);
            }
        }
    }

    super::updateAll();
    updateTelemetry();

    if (trace)
        AlwaysLog("Firmware begin: feature status");
    updateFeatureStatus();

    if (trace)
        AlwaysLog("Firmware end: feature status");
}

bool IdeaVPC::start(IOService *provider) {
    if (!super::start(provider))
        return false;

    if (safeMode)
        return true;

    if (!telemetryPoller) {
        telemetryPoller = IOTimerEventSource::timerEventSource(this, [](OSObject *owner, IOTimerEventSource *timer) {
            auto self = OSDynamicCast(IdeaVPC, owner);

            if (self && !self->stopping && self->telemetryAwake) {
                // The PCI subsystem ID used for identity (dGPU 17aa:3a58) may
                // not be published yet when initVPC runs; retry matching.
                if (!self->nativeProfile && self->profileRetriesLeft) {
                    auto stage = OSDynamicCast(OSString, self->getProperty("ProfileMatchStage"));

                    if (stage && stage->isEqualTo("identity_unavailable")) {
                        if ((self->profileRetriesLeft-- % 4) == 0) {
                            self->initNativeProfile();
                            self->initBridge();
                            self->syncLegionFanCapability();

                            if (self->nativeProfile) {
                                self->setProperty("ProfileMatchDeferred", true);
                                self->updateAll();
                            }
                        }
                    } else
                        self->profileRetriesLeft = 0;
                }

                self->updateTelemetry();
                armPollingTimer(timer, self->telemetryIntervalMS);
            }
        });

        if (telemetryPoller && workLoop->addEventSource(telemetryPoller) == kIOReturnSuccess) {
            telemetryPoller->enable();
            armPollingTimer(telemetryPoller, telemetryIntervalMS);
        } else
            OSSafeReleaseNULL(telemetryPoller);
    }

    return true;
}

bool IdeaVPC::initVPC() {
    if (safeMode) {
        telemetryAwake = false;
        setProperty("SafeMode", kOSBooleanTrue);
        setProperty("SafeModeReason", "-reysafe: ACPI, EC and WMI hardware access disabled");
        AlwaysLog("Safe mode enabled; skipping ACPI/EC initialization");

        return true;
    }

    setProperty("FirmwareTraceEnabled", firmwareTrace);
    setProperty("FirmwareTraceCallLimit", WMI::kFirmwareTraceCallLimit, 32);
    setProperty("WMIProbeDisabled", !vendorWMISupport);
    setProperty("ACPIBridgeDisabled", bridgeDisabled);
    AlwaysLog("Boot stage: checking EC readiness");

    if (!initEC())
        return false;
    AlwaysLog("Boot stage: EC ready; initializing base VPC");
    super::initVPC();
    AlwaysLog("Boot stage: base VPC initialized; reading _CFG");
    UInt32 config = 0;
    const bool configAvailable = vpc->evaluateInteger(getVPCConfig, &config) == kIOReturnSuccess;
    setProperty("VPCConfigAvailable", configAvailable);

    if (!configAvailable)
        AlwaysLog("_CFG unavailable; discovering individual ACPI/WMI capabilities");

    DebugLog(updateSuccess, VPCPrompt, config);
    setProperty(VPCPrompt, config, 32);

    OSDictionary *capabilities = OSDictionary::withCapacity(6);

    if (!capabilities)
        return false;

    ReYogaProperty::setBoolean(capabilities, "Bluetooth", (config >> CFG_BT_BIT) & 0x1);
    ReYogaProperty::setBoolean(capabilities, "3G", (config >> CFG_3G_BIT) & 0x1);
    ReYogaProperty::setBoolean(capabilities, "Wireless", (config >> CFG_WIFI_BIT) & 0x1);
    ReYogaProperty::setBoolean(capabilities, "Camera", (config >> CFG_CAMERA_BIT) & 0x1);
    ReYogaProperty::setBoolean(capabilities, "Touchpad", (config >> CFG_TOUCHPAD_BIT) & 0x1);

    UInt8 cap_graphics = config >> CFG_GRAPHICS_3BIT & 0x7;

    switch (cap_graphics) {
    case 1:
        ReYogaProperty::setString(capabilities, "Graphics", "Intel");
        break;

    case 2:
        ReYogaProperty::setString(capabilities, "Graphics", "ATI");
        break;

    case 3:
        ReYogaProperty::setString(capabilities, "Graphics", "Nvidia");
        break;

    case 4:
        ReYogaProperty::setString(capabilities, "Graphics", "Intel and ATI");
        break;

    case 5:
        ReYogaProperty::setString(capabilities, "Graphics", "Intel and Nvidia");
        break;

    default:
        char Unknown[10];
        snprintf(Unknown, 10, "Unknown:%1x", cap_graphics);
        ReYogaProperty::setString(capabilities, "Graphics", Unknown);
        break;
    }

    setProperty("Capability", capabilities);
    capabilities->release();

    AlwaysLog("Boot stage: _CFG read; reading keyboard capabilities");
    touchpadCap = configAvailable && ((config >> CFG_TOUCHPAD_BIT) & 0x1) &&
                  vpc->validateObject(readVPCStatus) == kIOReturnSuccess &&
                  vpc->validateObject(writeVPCStatus) == kIOReturnSuccess;

    if (touchpadCap) {
        UInt32 tpState = 0, retries = 0;

        if (read_ec_data(VPCCMD_R_TOUCHPAD, &tpState, &retries)) {
            TouchPadEnabledHW = (tpState != 0);
            touchpadStateKnown = true;
            setProperty(touchpadLockPrompt, static_cast<UInt32>(TouchPadEnabledHW ? 0 : 1), 32);
        }
    }

    cameraCap = configAvailable && ((config >> CFG_CAMERA_BIT) & 0x1) &&
                vpc->validateObject(readVPCStatus) == kIOReturnSuccess &&
                vpc->validateObject(writeVPCStatus) == kIOReturnSuccess;

    if (cameraCap) {
        UInt32 camState = 0, retries = 0;

        if (read_ec_data(VPCCMD_R_CAMERA, &camState, &retries))
            setProperty("CameraEnabled", camState != 0);
    }

    updateKeyboardCapability();
    AlwaysLog("Boot stage: keyboard capabilities read; reading battery capabilities");
    updateBatteryCapability();
    AlwaysLog("Boot stage: battery capabilities read; reading adapter state");
    isPowerChanged();
    AlwaysLog("Boot stage: adapter state read");

    // Some IdeaPad brightness keys change the EC brightness without an ACPI event; this polls the
    // VPC event register and turns brightness changes into key presses.
    int bootArgument = 0;

    if (PE_parse_boot_argn("-reyideabr", &bootArgument, sizeof(bootArgument))) {
        brightnessPoller = IOTimerEventSource::timerEventSource(
            this, OSMemberFunctionCast(IOTimerEventSource::Action, this, &IdeaVPC::brightnessAction));

        if (!brightnessPoller || workLoop->addEventSource(brightnessPoller) != kIOReturnSuccess) {
            AlwaysLog("Failed to add brightnessPoller");
            OSSafeReleaseNULL(brightnessPoller);
        } else {
            armPollingTimer(brightnessPoller, BR_POLLING_INTERVAL);
            brightnessPoller->enable();
            AlwaysLog("BrightnessPoller enabled");
        }
    }

    initNativeProfile();
    initBridge();
    syncLegionFanCapability();
    setProperty("ControlProtocolVersion", 1, 32);
    setProperty("TelemetryIntervalMS", telemetryIntervalMS, 32);
    setProperty("FeaturePollingVersion", 1, 32);

    return true;
}

void IdeaVPC::brightnessAction(OSObject *owner, IOTimerEventSource *timer) {
    if (stopping || !telemetryAwake || !brightnessPoller)
        return;
    updateVPC();

    if (armPollingTimer(brightnessPoller, BR_POLLING_INTERVAL) != kIOReturnSuccess)
        AlwaysLog("Failed to set poller");
    else
        DebugLog("Poller set");
}

bool IdeaVPC::exitVPC() {
    telemetryAwake = false;
    restorePlatformFans();
    restorePowerLimits();
    wmig = nullptr;
    wmio = nullptr;
    wmih = nullptr;
    removeProperty("Game Zone");

    if (telemetryPoller) {
        telemetryPoller->cancelTimeout();
        telemetryPoller->disable();
        workLoop->removeEventSource(telemetryPoller);
        OSSafeReleaseNULL(telemetryPoller);
    }

    if (brightnessPoller) {
        brightnessPoller->cancelTimeout();
        brightnessPoller->disable();
        workLoop->removeEventSource(brightnessPoller);
    }

    OSSafeReleaseNULL(brightnessPoller);

    return super::exitVPC();
}

IOReturn IdeaVPC::message(UInt32 type, IOService *provider, void *argument) {
    if (safeMode)
        return super::message(type, provider, argument);

    switch (type) {
    case kSMC_YogaEvent:
    case kSMC_FnlockEvent:
    case kSMC_getConservation:
    case kSMC_setConservation:
        break;
    case kIOACPIMessageDeviceNotification:
        if (argument && *(reinterpret_cast<UInt32 *>(argument)) == kIOACPIMessageReserved)
            break;

        return super::message(type, provider, argument);
    default:
        return super::message(type, provider, argument);
    }

    if (!commandGate || isInactive())
        return kIOReturnNotReady;

    return commandGate->runAction(
        [](OSObject *owner, void *msgType, void *prov, void *arg, void *) -> IOReturn {
            auto self = static_cast<IdeaVPC *>(owner);

            if (self->stopping || self->isInactive() || !self->isFirmwareAwake())
                return kIOReturnNotReady;

            return self->messageGated(*static_cast<UInt32 *>(msgType), static_cast<IOService *>(prov), arg);
        },
        &type, provider, argument);
}

IOReturn IdeaVPC::messageGated(UInt32 type, IOService *provider, void *argument) {
    switch (type) {
    case kSMC_YogaEvent: {
        if (!argument)
            return kIOReturnBadArgument;
        UInt32 mode = *(reinterpret_cast<UInt32 *>(argument));
        DebugLog("message: %s Yoga mode 0x%x", provider->getName(), mode);

        if (yogaModeWMI) {
            const char *posture = mode == 1   ? "Laptop"
                                  : mode == 2 ? "Tablet"
                                  : mode == 3 ? "Stand"
                                  : mode == 4 ? "Tent"
                                              : nullptr;

            if (posture)
                setProperty("YogaMode", posture);
        }

        notifyClient(0x10, mode); // Since vpc_bit is less than 16

        if (backlightCap && automaticBacklightMode & kAutoBacklightConvertible) {
            updateKeyboard();

            if (mode != 1) {
                if (backlightLevel)
                    backlightLevelSaved = backlightLevel;

                if (backlightLevel)
                    backlightAutomaticOff = setBacklight(0);
            } else {
                if (backlightLevelSaved != backlightLevel && setBacklight(backlightLevelSaved))
                    backlightAutomaticOff = false;
            }
        }
    } break;

    case kSMC_FnlockEvent:
        DebugLog("message: %s Fnlock event", provider->getName());
        updateFnLock();
        setFnLock(!FnlockMode);
        break;

    case kSMC_getConservation:
        if (!argument)
            return kIOReturnBadArgument;

        if (!updateBattery(false))
            return kIOReturnIOError;
        *(reinterpret_cast<bool *>(argument)) = conservationMode;
        DebugLog("message: %s get conservation mode %d", provider->getName(), conservationMode);
        break;

    case kSMC_setConservation:
        if (!argument)
            return kIOReturnBadArgument;

        if (!updateBattery(false))
            return kIOReturnIOError;
        AlwaysLog("message: %s set conservation mode %d -> %d", provider->getName(), conservationMode,
                  *(reinterpret_cast<bool *>(argument)));

        if (*(reinterpret_cast<bool *>(argument)) != conservationMode && !conservationModeLock)
            toggleConservation();
        break;

    case kIOACPIMessageDeviceNotification:
        updateVPC();
        break;

    default:
        return kIOReturnUnsupported;
    }

    return kIOReturnSuccess;
}

void IdeaVPC::updateVPC(UInt32 event) {
    if (vpc->validateObject(readVPCStatus) != kIOReturnSuccess ||
        vpc->validateObject(writeVPCStatus) != kIOReturnSuccess)
        return;
    UInt32 vpc1, vpc2, result;
    UInt32 retries = 0;

    if (!read_ec_data(VPCCMD_R_VPC1, &vpc1, &retries)) {
        AlwaysLog("Failed to read VPC1 after %d attempts", retries);

        return;
    }

    if (!read_ec_data(VPCCMD_R_VPC2, &vpc2, &retries)) {
        AlwaysLog("Failed to read VPC2 after %d attempts", retries);
    } else {
        vpc1 = (vpc2 << 8) | vpc1;
    }

    if (!vpc1) {
        if (!brightnessPoller)
            DebugLog("empty EC event: %d", retries);

        return;
    }

    if (!brightnessPoller)
        DebugLog("read VPC EC result: 0x%x %d", vpc1, retries);

    UInt64 time = 0;

    for (int vpc_bit = 0; vpc_bit < 16; vpc_bit++) {
        if (BIT(vpc_bit) & vpc1) {
            UInt32 data = 0;

            switch (vpc_bit) {
            case 0:
                if (!read_ec_data(VPCCMD_R_SPECIAL_BUTTONS, &result, &retries)) {
                    AlwaysLog("Failed to read VPCCMD_R_SPECIAL_BUTTONS %d", retries);
                } else {
                    switch (result) {
                    case 0x01:
                    case 0x40: // KEY_PROG4
                        DebugLog("Fn+Q cooling 0x%x", result);
                        break;

                    case 0x02: // KEY_PROG3
                        DebugLog("OneKey Theater");
                        break;

                    default:
                        AlwaysLog("Special button 0x%x", result);
                        break;
                    }

                    data = result;
                }

                time = 1;
                break;

            case 1: // ENERGY_EVENT_GENERAL / ENERGY_EVENT_KEYBDLED_OLD

                if (isPowerChanged()) {
                    DebugLog("AC %s", adapterConnected ? "connected" : "disconnected");
                    continue;
                }

                DebugLog("Fn+Space keyboard backlight old");
                updateKeyboard(true);
                data = backlightLevel;

                if (isActive(&backlightStimulation))
                    data |= 0x10;
                rememberBacklight(backlightLevel);
                time = 1;
                break;

            case 2:
                if (!read_ec_data(VPCCMD_R_BL_POWER, &result, &retries)) {
                    AlwaysLog("Failed to read VPCCMD_R_BL_POWER %d", retries);
                    break;
                }

                DebugLog("Open lid? 0x%x %s", result, result ? "on" : "off");
                data = result;
                break;

            case 3: // long_pressed ? KEY_PROG2 : KEY_PROG1

                if (!read_ec_data(VPCCMD_R_NOVO, &result, &retries)) {
                    AlwaysLog("Failed to read VPCCMD_R_NOVO %d", retries);
                } else {
                    DebugLog("NOVO button 0x%x", result);
                    data = result;
                }

                time = 1;
                break;

            case 4:
                if (!brightnessPoller)
                    continue;

                if (!read_ec_data(VPCCMD_R_BL, &result, &retries)) {
                    AlwaysLog("Failed to read VPCCMD_R_BL %d", retries);
                } else {
                    if (result == 0 || result < brightnessSaved) {
                        DebugLog("Brightness down? 0x%x -> 0x%x", brightnessSaved, result);
                        dispatchKeyEvent(ADB_BRIGHTNESS_DOWN, true, false);
                        dispatchKeyEvent(ADB_BRIGHTNESS_DOWN, false, false);
                    } else {
                        DebugLog("Brightness up? 0x%x -> 0x%x", brightnessSaved, result);
                        dispatchKeyEvent(ADB_BRIGHTNESS_UP, true, false);
                        dispatchKeyEvent(ADB_BRIGHTNESS_UP, false, false);
                    }

                    brightnessSaved = result;
                    data = result;
                }

                time = 1;
                break;

            case 5:
                if (!read_ec_data(VPCCMD_R_TOUCHPAD, &result, &retries)) {
                    AlwaysLog("Failed to read VPCCMD_R_TOUCHPAD %d", retries);
                    break;
                }

                DebugLog("Fn+F6 touchpad 0x%x %s", result, result ? "on" : "off");

                if (TouchPadEnabledHW == (result != 0)) {
                    DebugLog("Skip duplicate touchpad report");
                    continue;
                }

                TouchPadEnabledHW = (result != 0);
                touchpadStateKnown = true;

                if (touchpadCap && !gzTouchpadCap)
                    setProperty(touchpadLockPrompt, static_cast<UInt32>(TouchPadEnabledHW ? 0 : 1), 32);
                data = result;
                time = 1;
                break;

            case 6: // KEY_SWITCHVIDEOMODE
                DebugLog("Fn+F10 mirror");
                time = 1;
                break;

            case 7:
                if (cameraCap && read_ec_data(VPCCMD_R_CAMERA, &result, &retries)) {
                    setProperty("CameraEnabled", result != 0);
                    data = result;
                }

                DebugLog("Fn+F8 camera");
                time = 1;
                break;

            case 8: // ENERGY_EVENT_MIC
                DebugLog("Fn+F4 mic");
                time = 1;
                break;

            case 9: // RFKILL
                DebugLog("Fn rfkill");
                time = 1;
                break;

            case 10:
                DebugLog("Touchpad on");
                time = 1;
                break;

            case 11: // KEY_F16
                DebugLog("Fn F16");
                time = 1;
                break;

            case 12: // ENERGY_EVENT_KEYBDLED
                DebugLog("Fn+Space keyboard backlight?");
                updateKeyboard(true);
                data = backlightLevel;

                if (isActive(&backlightStimulation))
                    data |= 0x10;
                rememberBacklight(backlightLevel);
                time = 1;
                break;

            case 13:
                DebugLog("Fn+F7 airplane mode");
                time = 1;
                break;

            default:
                AlwaysLog("Unknown VPC event %d", vpc_bit);
                break;
            }

            notifyClient(vpc_bit, data);
        }
    }

    if (time != 0) {
        clock_get_uptime(&time);
        dispatchMessage(kPS2M_notifyKeyTime, &time);
    }
}

bool IdeaVPC::read_ec_data(UInt32 cmd, UInt32 *result, UInt32 *retries) {
    if (!method_vpcw(1, cmd))
        return false;

    AbsoluteTime abstime, deadline, now_abs;
    nanoseconds_to_absolutetime(IDEAPAD_EC_TIMEOUT * 1000000ULL, &abstime);
    clock_get_uptime(&now_abs);

    for (clock_absolutetime_interval_to_deadline(abstime, &deadline); now_abs < deadline;) {
        if (!method_vpcr(1, result))
            return false;

        if (*result == 0)
            return method_vpcr(0, result);
        *retries = *retries + 1;
        IODelay(IDEAPAD_EC_POLL_US);
        clock_get_uptime(&now_abs);
    }

    AlwaysLog(timeoutPrompt, readECPrompt, cmd);

    return false;
}

bool IdeaVPC::write_ec_data(UInt32 cmd, UInt32 value, UInt32 *retries) {
    UInt32 result;

    if (!method_vpcw(0, value))
        return false;

    if (!method_vpcw(1, cmd))
        return false;

    AbsoluteTime abstime, deadline, now_abs;
    nanoseconds_to_absolutetime(IDEAPAD_EC_TIMEOUT * 1000000ULL, &abstime);
    clock_get_uptime(&now_abs);

    for (clock_absolutetime_interval_to_deadline(abstime, &deadline); now_abs < deadline;) {
        if (!method_vpcr(1, &result))
            return false;

        if (result == 0)
            return true;
        *retries = *retries + 1;
        IODelay(IDEAPAD_EC_POLL_US);
        clock_get_uptime(&now_abs);
    }

    AlwaysLog(timeoutPrompt, writeECPrompt, cmd);

    return false;
}

bool IdeaVPC::method_vpcr(UInt32 cmd, UInt32 *result) {
    return (evaluateIntegerParam(readVPCStatus, result, cmd) == kIOReturnSuccess);
}

bool IdeaVPC::method_vpcw(UInt32 cmd, UInt32 data) {
    UInt32 result;

    OSObject *params[2] = {
        OSNumber::withNumber(cmd, 32),
        OSNumber::withNumber(data, 32),
    };

    if (!params[0] || !params[1]) {
        OSSafeReleaseNULL(params[0]);
        OSSafeReleaseNULL(params[1]);

        return false;
    }

    IOReturn ret = vpc->evaluateInteger(writeVPCStatus, &result, params, 2);
    params[0]->release();
    params[1]->release();

    return (ret == kIOReturnSuccess);
}

IOReturn IdeaVPC::setPowerState(unsigned long state, IOService *device) {
    if (safeMode)
        return kIOPMAckImplied;

    if (!commandGate)
        return kIOPMAckImplied;

    return commandGate->runAction(
        [](OSObject *owner, void *ordinal, void *device, void *, void *) -> IOReturn {
            return static_cast<IdeaVPC *>(owner)->setPowerStateGated(*static_cast<unsigned long *>(ordinal),
                                                                     static_cast<IOService *>(device));
        },
        &state, device);
}

void IdeaVPC::prepareForShutdownGated() {
    telemetryAwake = false;

    if (telemetryPoller)
        telemetryPoller->cancelTimeout();

    if (brightnessPoller)
        brightnessPoller->cancelTimeout();
    restorePlatformFans();

    // Full Speed the user turned on is kept across sleep, but the EC would keep it after a restart.
    if (getProperty(fullFanPrompt) == kOSBooleanTrue) {
        if (applyFanFullSpeed(false))
            setProperty(fullFanPrompt, false);
        else
            AlwaysLog("Full speed off before shutdown failed");
    }

    restorePowerLimits();
}

IOReturn IdeaVPC::setPowerStateGated(unsigned long state, IOService *device) {
    if (stopping)
        return kIOPMAckImplied;

    if (device != this)
        return kIOReturnInvalid;

    if (state == 0) {
        telemetryAwake = false;
        restorePlatformFans();
        restorePowerLimits();

        if (telemetryPoller)
            telemetryPoller->cancelTimeout();

        if (brightnessPoller)
            brightnessPoller->cancelTimeout();

        if ((automaticBacklightMode & kAutoBacklightMuteLED) && muteLEDSupport) {
            muteLEDStateSaved = muteLEDState;

            if (muteLEDState)
                setMuteLED(false);
        }

        if ((automaticBacklightMode & kAutoBacklightMicMuteLED) && micMuteLEDSupport) {
            micMuteLEDStateSaved = micMuteLEDState;

            if (micMuteLEDState)
                setMicMuteLED(false);
        }
    }

    IOReturn ret = setBacklightPowerState(state, device);

    if (state != 0) {
        telemetryAwake = true;
        auto currentFullFan = getProperty(fullFanPrompt);

        if (currentFullFan == kOSBooleanTrue)
            reapplyFanFullSpeed();

        if (!gzSmartFanCap && supportsThermalProfiles())
            restoreThermalOnWake();

        if (touchpadCap && !gzTouchpadCap) {
            UInt32 tpState = 0, retries = 0;

            if (read_ec_data(VPCCMD_R_TOUCHPAD, &tpState, &retries)) {
                TouchPadEnabledHW = (tpState != 0);
                touchpadStateKnown = true;
                setProperty(touchpadLockPrompt, static_cast<UInt32>(TouchPadEnabledHW ? 0 : 1), 32);
            }
        }

        if ((automaticBacklightMode & kAutoBacklightMuteLED) && muteLEDSupport && muteLEDStateSaved)
            setMuteLED(true);

        if ((automaticBacklightMode & kAutoBacklightMicMuteLED) && micMuteLEDSupport && micMuteLEDStateSaved)
            setMicMuteLED(true);
        updateFeatureStatus();
        updateTelemetry();

        if (telemetryPoller)
            armPollingTimer(telemetryPoller, telemetryIntervalMS);

        if (brightnessPoller)
            armPollingTimer(brightnessPoller, BR_POLLING_INTERVAL);
    }

    return ret;
}

bool IdeaVPC::readSMCSensorGated(UInt8 code, UInt32 &value) {
    // Keep legacy Game Zone discovery and SMC fallback reads on the VPC owner gate.
    if (!wmig)
        return false;
    // 0xE0/0xE1 and 0xF0/0xF1 are IdeaSMC::SensorCode, not firmware command IDs.
    switch (code) {
    case 0xF0:
    case 0xF1:
        return wmig->getFanSpeed(code - 0xF0U, &value);
    case 0xE0:
        return wmig->getCPUTemperature(&value);
    case 0xE1:
        return wmig->getGPUTemperature(&value);
    case GAME_ZONE_WMI_GET_FAN_ONE:
    case GAME_ZONE_WMI_GET_FAN_TWO:
        return wmig->getGameZoneData(code, &value) ||
               wmig->getOtherModeFanSpeed(code == GAME_ZONE_WMI_GET_FAN_ONE ? 0 : 1, &value);
    case GAME_ZONE_WMI_GET_TMP_CPU:
        return wmig->getGameZoneData(code, &value) || wmig->getCPUTemperature(&value);
    case GAME_ZONE_WMI_GET_TMP_GPU:
        return wmig->getGameZoneData(code, &value) || wmig->getGPUTemperature(&value);
    case GAME_ZONE_WMI_GET_FAN_NUM:
        if (wmig->fanCount) {
            value = wmig->fanCount;

            return true;
        }

        return wmig->getGameZoneData(code, &value);
    case GAME_ZONE_WMI_GET_FAN_MAX:
    case GAME_ZONE_WMI_GET_TMP_IR:
        return wmig->getGameZoneData(code, &value);
    default:
        return false;
    }
}
