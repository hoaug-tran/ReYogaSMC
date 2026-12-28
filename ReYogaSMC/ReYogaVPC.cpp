//  SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 2020/7/10.
//  Copyright © 2020 Zhen. All rights reserved.
#include "ReYogaVPC.hpp"
#include "ControlRequest.hpp"
#include "ControlValidation.hpp"
#include "FirmwareIdentity.hpp"
#include "ReYogaWMI.hpp"
#include <IOKit/IODeviceTreeSupport.h>
#include <pexpert/pexpert.h>

OSDefineMetaClassAndStructors(ReYogaVPC, ReYogaBaseService);

bool ReYogaVPC::isStandaloneVPC() const {
    return !strcmp(getMetaClass()->getClassName(), "ReYogaVPC");
}

IOService *ReYogaVPC::initWMI(WMI *candidate) {
    return isStandaloneVPC() ? ReYogaWMI::withIdeaWMI(candidate) : nullptr;
}

IOService *ReYogaVPC::probe(IOService *provider, SInt32 *score) {
    if (!super::probe(provider, score))
        return nullptr;

    if (!probeVPC(provider))
        return nullptr;

    DebugLog("Probing");

    if (!(vpc = OSDynamicCast(IOACPIPlatformDevice, provider)))
        return nullptr;

    if ((ec = OSDynamicCast(IOACPIPlatformDevice, vpc->getParentEntry(gIOACPIPlane)))) {
        DebugLog("Parent ACPI device: %s", ec->getName());
    }

    if (!findPNP(PnpDeviceIdEC, &ec)) {
        AlwaysLog("Failed to find EC");

        return nullptr;
    }

    setProperty("ECDevice", ec);
    isPMsupported = true;

    int isolationArgument = 0;

    if (PE_parse_boot_argn("-reysafe", &isolationArgument, sizeof(isolationArgument))) {
        setProperty("SafeMode", true);
        setProperty("SafeModeReason", "-reysafe: ACPI, EC and WMI hardware access disabled");
        vendorWMISupport = false;
    } else if (isStandaloneVPC()) {
        vendorWMISupport = !PE_parse_boot_argn("-reynowmi", &isolationArgument, sizeof(isolationArgument));
    }

    if (vendorWMISupport)
        probeWMI();

    return this;
}

void ReYogaVPC::probeWMI() {
    auto iterator = IORegistryIterator::iterateOver(gIOACPIPlane, kIORegistryIterateRecursively);

    if (!iterator) {
        AlwaysLog("findWMI failed");

        return;
    }

    auto pnp = OSString::withCString(PnpDeviceIdWMI);
    IOACPIPlatformDevice *dev;
    WMICollection = OSOrderedSet::withCapacity(1);
    WMIProvCollection = OSOrderedSet::withCapacity(1);

    if (!pnp || !WMICollection || !WMIProvCollection) {
        OSSafeReleaseNULL(pnp);
        OSSafeReleaseNULL(WMICollection);
        OSSafeReleaseNULL(WMIProvCollection);
        iterator->release();

        return;
    }

    while (auto entry = iterator->getNextObject()) {
        if (entry->compareName(pnp) && (dev = OSDynamicCast(IOACPIPlatformDevice, entry))) {
            if (dev == vpc) {
                DebugLog("Skip VPC interface");
                continue;
            }

            WMI *candidate = new WMI(dev);
            AlwaysLog("Boot stage: reading WMI descriptors from %s", dev->getName());

            if (!candidate || !candidate->initialize()) {
                delete candidate;
                continue;
            }

            AlwaysLog("Boot stage: WMI descriptors read from %s", dev->getName());

            if (candidate->hasMethod(TBT_WMI_GUID)) {
                DebugLog("Skip Thunderbolt interface");
                delete candidate;
                continue;
            }

            if (auto wmi = initWMI(candidate)) {
                DebugLog("WMI available at %s", dev->getName());

                if (!WMICollection->setObject(wmi)) {
                    AlwaysLog("Failed to retain WMI service");
                } else if (!WMIProvCollection->setObject(dev)) {
                    WMICollection->removeObject(wmi);
                    AlwaysLog("Failed to retain WMI provider");
                }

                wmi->release();
            } else {
                DebugLog("WMI init failed at %s", dev->getName());
                delete candidate;
            }
        }
    }

    if (WMICollection->getCount() == 0) {
        OSSafeReleaseNULL(WMICollection);
        OSSafeReleaseNULL(WMIProvCollection);
    } else {
        setProperty("ReYogaWMISupported", true);
    }

    iterator->release();
    pnp->release();
}

bool ReYogaVPC::start(IOService *provider) {
    if (!super::start(provider))
        return false;
    DebugLog("Starting");

    const bool safeMode = getProperty("SafeMode") == kOSBooleanTrue;
    AlwaysLog("Boot stage: initializing VPC");

    if (!safeMode && !initVPC()) {
        commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ReYogaVPC *>(owner);
            self->stopping = true;
            self->exitVPC();

            return kIOReturnSuccess;
        });
        super::stop(provider);

        return false;
    }

    if (safeMode)
        setProperty("ControlProtocolVersion", 1, 32);
    AlwaysLog("Boot stage: VPC initialized");

    if (!safeMode) {
        AlwaysLog("Boot stage: validating EC sensor access");
        validateEC();
        AlwaysLog("Boot stage: EC sensor access validated");
    }

    setProperty("ACPIExportVersion", 1, 32);
    setProperty("DriverLogVersion", 1, 32);

    if (!safeMode && !getProperty("FirmwareMachineType")) {
        ReYogaFirmware::Identity identity;
        collectFirmwareIdentity(identity, false, true);
    }

    if (!safeMode) {
        AlwaysLog("Boot stage: initial firmware state refresh");
        updateAll();
        AlwaysLog("Boot stage: initial firmware state refreshed");
    }

    if (!safeMode && WMICollection) {
        for (int i = WMICollection->getCount() - 1; i >= 0; i--) {
            IOService *wmi = OSDynamicCast(IOService, WMICollection->getObject(i));
            IOService *prov = OSDynamicCast(IOService, WMIProvCollection->getObject(i));

            if (!wmi || !prov) {
                AlwaysLog("Invalid WMI service/provider pair");
                continue;
            }

            AlwaysLog("Boot stage: attaching WMI provider %s", prov->getName());

            if (!wmi->attach(prov)) {
                AlwaysLog("Failed to attach WMI instance on %s", prov->getName());
                WMICollection->removeObject(wmi);
                WMIProvCollection->removeObject(prov);
            } else if (!wmi->start(prov)) {
                wmi->detach(prov);
                AlwaysLog("Failed to start WMI instance on %s", prov->getName());
                WMICollection->removeObject(wmi);
                WMIProvCollection->removeObject(prov);
            } else {
                examineWMI(wmi);
                AlwaysLog("Boot stage: WMI provider %s ready", prov->getName());
            }
        }
    }

    setProperty(kDeliverNotifications, kOSBooleanTrue);
    registerService();
    AlwaysLog("Boot stage: VPC service published (safe=%d)", safeMode);

    return true;
}

bool ReYogaVPC::initVPC() {
    if (vpc->validateObject(getClamshellMode) == kIOReturnSuccess &&
        vpc->validateObject(setClamshellMode) == kIOReturnSuccess)
        clamshellCap = true;

    if (vpc->validateObject(setThermalControl) == kIOReturnSuccess)
        initDYTC();

    initPlatformControls();

    backlightPoller = IOTimerEventSource::timerEventSource(
        this, OSMemberFunctionCast(IOTimerEventSource::Action, this, &ReYogaVPC::backlightRest));

    if (!backlightPoller || workLoop->addEventSource(backlightPoller) != kIOReturnSuccess) {
        AlwaysLog("Failed to add brightnessPoller");
        OSSafeReleaseNULL(backlightPoller);
    } else {
        backlightPoller->enable();
        setProperty(backlightTimeoutPrompt, backlightTimeout, 32);
        DebugLog("BrightnessPoller enabled");
    }

    if (isStandaloneVPC())
        setProperty("ControlProtocolVersion", 1, 32);

    return true;
}

bool ReYogaVPC::exitVPC() {
    exitPlatformControls();

    if (backlightPoller) {
        backlightPoller->cancelTimeout();
        backlightPoller->disable();
        workLoop->removeEventSource(backlightPoller);
    }

    OSSafeReleaseNULL(backlightPoller);

    if (clamshellMode) {
        AlwaysLog("Disabling clamshell mode");
        toggleClamshell();
    }

    OSSafeReleaseNULL(DYTCVersion);

    return true;
}

void ReYogaVPC::stop(IOService *provider) {
    DebugLog("Stopping");

    if (commandGate)
        commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ReYogaVPC *>(owner);

            if (self->stopping)
                return kIOReturnSuccess;
            self->stopping = true;

            if (self->getProperty("SafeMode") != kOSBooleanTrue) {
                self->restoreThinkFans();
                self->exitVPC();
            }

            return kIOReturnSuccess;
        });

    if (WMICollection) {
        for (int i = WMICollection->getCount() - 1; i >= 0; i--) {
            IOService *wmi = OSDynamicCast(IOService, WMICollection->getObject(i));
            IOService *prov = OSDynamicCast(IOService, WMIProvCollection->getObject(i));

            if (wmi && prov) {
                wmi->stop(prov);
                wmi->detach(prov);
            }
        }

        OSSafeReleaseNULL(WMICollection);
        OSSafeReleaseNULL(WMIProvCollection);
    }

    super::stop(provider);
}

void ReYogaVPC::free() {
    OSSafeReleaseNULL(WMICollection);
    OSSafeReleaseNULL(WMIProvCollection);
    OSSafeReleaseNULL(DYTCVersion);
    super::free();
}

void ReYogaVPC::updateAll() {
    updateBacklight();
    updateClamshell();

    if (!updateDYTC())
        AlwaysLog("Update DYTC failed");

    if (isStandaloneVPC())
        updateStandaloneFeatureStatus();
}

void ReYogaVPC::updateStandaloneFeatureStatus() {
    auto features = OSDictionary::withCapacity(4);

    if (!features)
        return;
    auto add = [&](const char *key, bool available, const char *reason, const char *backend,
                   ReYogaControl::CapabilityState state = ReYogaControl::CapabilityState::unsupported) {
        auto entry = OSDictionary::withCapacity(4);

        if (!entry)
            return;
        const auto finalState = available ? ReYogaControl::CapabilityState::readWrite : state;
        entry->setObject("Available", available ? kOSBooleanTrue : kOSBooleanFalse);
        ReYogaProperty::setString(entry, "State", ReYogaControl::capabilityStateName(finalState));
        ReYogaProperty::setString(entry, "Reason", available ? "" : reason);
        ReYogaProperty::setString(entry, "Backend", backend);
        features->setObject(key, entry);
        entry->release();
    };

    const bool thermalSupported = supportsThermalProfiles();
    const auto thermalState = thermalSupported ? ReYogaControl::CapabilityState::readWrite
                              : dytcThermalState == ReYogaControl::CapabilityState::unknown
                                  ? ReYogaControl::CapabilityState::unsupported
                                  : dytcThermalState;
    const char *thermalReason =
        (dytcThermalReason && dytcThermalReason[0] != '\0') ? dytcThermalReason : "DYTC thermal profiles unavailable";
    add(smartFanPrompt, thermalSupported, thermalReason, "ACPI DYTC", thermalState);

    if (thermalSupported) {
        const UInt32 profile = thermalProfileFromDYTC();

        if (profile != 0)
            setProperty(smartFanPrompt, profile, 32);
        else
            removeProperty(smartFanPrompt);
    } else {
        removeProperty(smartFanPrompt);
    }

    add(backlightPrompt, backlightCap && getProperty(backlightPrompt) != nullptr, "Keyboard backlight not advertised",
        "ACPI VPC");
    add(backlightTimeoutPrompt, backlightCap && backlightPoller && backlightWakeObserved,
        "Keyboard idle timeout requires a compatible keyboard wake notification", "ACPI VPC",
        (backlightCap && backlightPoller && !backlightWakeObserved)
            ? ReYogaControl::CapabilityState::temporarilyUnavailable
            : ReYogaControl::CapabilityState::unsupported);
    setProperty("FeatureStatus", features);
    features->release();
}

void ReYogaVPC::handleStandaloneControlRequest(OSDictionary *request) {
    ReYogaControl::ControlEnvelope envelope;

    if (!ReYogaControl::parseControlEnvelope(request, envelope))
        return;
    auto key = envelope.property;
    auto number = OSDynamicCast(OSNumber, envelope.value);
    updateAll();
    auto features = OSDynamicCast(OSDictionary, getProperty("FeatureStatus"));
    auto feature = features ? OSDynamicCast(OSDictionary, features->getObject(key)) : nullptr;
    IOReturn status = kIOReturnUnsupported;

    if (feature && feature->getObject("Available") == kOSBooleanTrue && number != nullptr) {
        status = kIOReturnBadArgument;
        const UInt64 raw = number->unsigned64BitValue();

        if (key->isEqualTo(smartFanPrompt) && raw >= 1 && raw <= 3)
            status = setThermalProfile(static_cast<UInt32>(raw)) ? kIOReturnSuccess : kIOReturnIOError;
        else if (key->isEqualTo(backlightPrompt) && raw <= 2)
            status = setUserBacklight(static_cast<UInt32>(raw)) ? kIOReturnSuccess : kIOReturnIOError;
        else if (key->isEqualTo(backlightTimeoutPrompt) && raw <= maximumBacklightTimeoutSeconds)
            status = setBacklightTimeout(static_cast<UInt32>(raw)) ? kIOReturnSuccess : kIOReturnIOError;
    }

    const IOReturn commandStatus = status;

    if (status == kIOReturnSuccess)
        updateAll();
    OSObject *actual = getProperty(key->getCStringNoCopy());
    auto actualNumber = OSDynamicCast(OSNumber, actual);
    const bool readbackMatched = status == kIOReturnSuccess && number != nullptr && actualNumber != nullptr &&
                                 actualNumber->unsigned64BitValue() == number->unsigned64BitValue();

    if (status == kIOReturnSuccess && !readbackMatched)
        status = kIOReturnIOError;
    auto result = ReYogaControl::makeControlResult(envelope, actual, commandStatus, status);

    if (!result)
        return;
    ReYogaProperty::setString(result, "Reason",
                              readbackMatched                  ? "Firmware readback matched"
                              : status == kIOReturnBadArgument ? "Invalid type or value"
                              : status == kIOReturnUnsupported ? "Feature unavailable; inspect FeatureStatus"
                                                               : "Firmware command failed or readback did not match");
    setProperty("LastControlResult", result);
    result->release();
}

bool ReYogaVPC::notifyBattery() {
    if (ec->validateObject("NBAT") == kIOReturnSuccess && ec->evaluateObject("NBAT") != kIOReturnSuccess) {
        DebugLog(toggleFailure, "NBAT");

        return false;
    }

    return true;
}

IOReturn ReYogaVPC::setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) {
    if (!commandGate)
        return kIOPMAckImplied;

    return commandGate->runAction(
        [](OSObject *owner, void *ordinal, void *device, void *, void *) -> IOReturn {
            return static_cast<ReYogaVPC *>(owner)->setBacklightPowerState(*static_cast<unsigned long *>(ordinal),
                                                                           static_cast<IOService *>(device));
        },
        &powerStateOrdinal, whatDevice);
}

IOReturn ReYogaVPC::setBacklightPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) {
    if (stopping)
        return kIOPMAckImplied;

    if (getProperty("SafeMode") == kOSBooleanTrue)
        return kIOPMAckImplied;

    if (super::setPowerState(powerStateOrdinal, whatDevice) != kIOPMAckImplied)
        return kIOReturnInvalid;

    firmwareAwake = powerStateOrdinal != 0;

    if (isStandaloneVPC() && firmwareAwake)
        restoreThermalOnWake();

    if (!backlightCap)
        return kIOPMAckImplied;

    if (automaticBacklightMode & kAutoBacklightSleep || backlightTimeout != 0) {
        updateBacklight();

        if (powerStateOrdinal == 0) {
            if (backlightTimeout != 0 && backlightPoller)
                backlightPoller->cancelTimeout();
            else
                backlightLevelSaved = backlightLevel;

            if (backlightLevel)
                backlightAutomaticOff = setBacklight(0);
        } else {
            if (!backlightLevel && backlightLevelSaved && setBacklight(backlightLevelSaved))
                backlightAutomaticOff = false;

            if (backlightTimeout != 0 && backlightPoller)
                backlightPoller->setTimeout(backlightTimeout, kSecondScale);
        }
    }

    return kIOPMAckImplied;
}

void ReYogaVPC::rememberBacklight(UInt32 level) {
    if (backlightAutomaticOff && !level)
        return;
    backlightAutomaticOff = false;
    backlightLevelSaved = level;

    if (backlightPoller) {
        backlightPoller->cancelTimeout();

        if (backlightTimeout && level)
            backlightPoller->setTimeout(backlightTimeout, kSecondScale);
    }
}

bool ReYogaVPC::setUserBacklight(UInt32 level) {
    if (level > 2 || !backlightCap || !setBacklight(level))
        return false;
    backlightAutomaticOff = false;
    rememberBacklight(level);

    return true;
}

void ReYogaVPC::backlightRest(OSObject *owner, IOTimerEventSource *timer) {
    if (stopping || !backlightTimeout || !backlightLevel)
        return;
    DebugLog("backlight %x saved %x", backlightLevel, backlightLevelSaved);
    backlightLevelSaved = backlightLevel;
    clock_get_uptime(&backlightStimulation);
    backlightAutomaticOff = setBacklight(0);
}

IOReturn ReYogaVPC::message(UInt32 type, IOService *provider, void *argument) {
    if (getProperty("SafeMode") == kOSBooleanTrue)
        return kIOReturnUnsupported;

    switch (type) {
    case kSMC_setDisableTouchpad:
    case kSMC_getDisableTouchpad:
    case kPS2M_notifyKeyTime:
    case kPS2M_resetTouchpad:
    case kSMC_setKeyboardStatus:
    case kSMC_getKeyboardStatus:
    case kSMC_notifyKeystroke:
        break;

    case kPS2M_notifyKeyPressed:
        if (commandGate)
            commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
                auto controller = static_cast<ReYogaVPC *>(owner);

                if (controller->stopping || !controller->firmwareAwake)
                    return kIOReturnNotReady;

                if (!controller->backlightWakeObserved) {
                    controller->backlightWakeObserved = true;
                    controller->setProperty("BacklightWakeSource", "PS2");
                    controller->onBacklightWakeObserved();
                }

                controller->stimulateBacklight();

                return kIOReturnSuccess;
            });
        break;

    case kIOACPIMessageDeviceNotification:
        if (!argument)
            AlwaysLog("message: Unknown ACPI notification");
        else
            AlwaysLog("message: Unknown ACPI notification 0x%04x", *(reinterpret_cast<UInt32 *>(argument)));
        break;

    default:
        if (argument)
            AlwaysLog("message: type=%x, provider=%s, argument=0x%04x", type, provider->getName(),
                      *(reinterpret_cast<UInt32 *>(argument)));
        else
            AlwaysLog("message: type=%x, provider=%s", type, provider->getName());
    }

    return kIOReturnSuccess;
}

void ReYogaVPC::stimulateBacklight() {
    if (stopping || !backlightPoller || !backlightTimeout || !backlightLevelSaved)
        return;
    backlightPoller->cancelTimeout();

    if (!backlightLevel) {
        clock_get_uptime(&backlightStimulation);

        if (setBacklight(backlightLevelSaved))
            backlightAutomaticOff = false;
    }

    backlightPoller->setTimeout(backlightTimeout, kSecondScale);
}

bool ReYogaVPC::setBacklightTimeout(UInt32 seconds) {
    if (stopping || seconds > maximumBacklightTimeoutSeconds || !backlightPoller || !backlightCap ||
        (seconds != 0 && !backlightWakeObserved) || !updateBacklight())
        return false;
    // Disabling idle-off must recover the user's level before changing policy.
    if (seconds == 0 && backlightAutomaticOff && backlightLevelSaved && !setBacklight(backlightLevelSaved))
        return false;
    backlightTimeout = seconds;
    setProperty(backlightTimeoutPrompt, seconds, 32);
    backlightPoller->cancelTimeout();
    rememberBacklight(backlightLevel);

    return true;
}

IOReturn ReYogaVPC::evaluateIntegerParam(const char *objectName, UInt32 *resultInt32, UInt32 paramInt32) {
    IOReturn ret;

    if (!vpc || !objectName)
        return kIOReturnBadArgument;
    OSObject *params[] = {OSNumber::withNumber(paramInt32, 32)};

    if (!params[0])
        return kIOReturnNoMemory;

    if (resultInt32 != nullptr) {
        ret = vpc->evaluateInteger(objectName, resultInt32, params, 1);
    } else {
        ret = vpc->evaluateObject(objectName, nullptr, params, 1);
    }

    params[0]->release();

    return ret;
}

void ReYogaVPC::notifyClient(UInt32 event, UInt32 data) {
    if (!commandGate)
        return;
    commandGate->runAction(
        [](OSObject *owner, void *event, void *data, void *, void *) -> IOReturn {
            auto self = static_cast<ReYogaVPC *>(owner);

            if (self->stopping || self->isInactive() || !self->client)
                return kIOReturnNotReady;

            return self->client->sendNotification(*static_cast<UInt32 *>(event), *static_cast<UInt32 *>(data));
        },
        &event, &data);
}

// Preserve public entry points used by the user client and ThinkSMC.
IOReturn ReYogaVPC::accessThinkFan(UInt32 fan, UInt32 request, UInt8 output[3]) {
    return accessPlatformFan(fan, request, output);
}

IOReturn ReYogaVPC::accessThinkFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) {
    return accessPlatformFanCurve(fan, request, output);
}

IOReturn ReYogaVPC::readThinkFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) {
    return readPlatformFanRPM(fan, rpm, control);
}

void ReYogaVPC::systemWillShutdown(IOOptionBits specifier) {
    if (commandGate && getProperty("SafeMode") != kOSBooleanTrue)
        commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ReYogaVPC *>(owner);

            // Asleep, fans were already returned to firmware by setPowerState.
            if (self->stopping || self->isInactive() || !self->firmwareAwake)
                return kIOReturnSuccess;
            self->firmwareAwake = false;
            self->prepareForShutdownGated();

            return kIOReturnSuccess;
        });

    super::systemWillShutdown(specifier);
}

void ReYogaVPC::restoreThinkFans() {
    restorePlatformFans();
}

// Unsupported by default; ThinkVPC owns EC selectors and recovery state.
IOReturn ReYogaVPC::accessPlatformFan(UInt32, UInt32, UInt8[3]) {
    return kIOReturnUnsupported;
}

IOReturn ReYogaVPC::accessPlatformFanCurve(UInt32, UInt32, UInt8[3]) {
    return kIOReturnUnsupported;
}

IOReturn ReYogaVPC::readPlatformFanRPM(UInt32, UInt32 &, UInt8 *control) {
    if (control)
        *control = ReYogaControl::kThinkFanControlUnavailable;

    return kIOReturnUnsupported;
}

UInt64 ReYogaVPC::uptimeMilliseconds() {
    UInt64 uptime = 0, nanoseconds = 0;
    clock_get_uptime(&uptime);
    absolutetime_to_nanoseconds(uptime, &nanoseconds);

    return nanoseconds / 1000000;
}

UInt32 ReYogaVPC::thermalProfileFromDYTC() const {
    auto thermal = OSDynamicCast(OSDictionary, getProperty("DYTC"));
    auto mode = thermal ? OSDynamicCast(OSString, thermal->getObject("PerfMode")) : nullptr;

    if (!mode)
        return 0;

    if (mode->isEqualTo("Quiet"))
        return 1;

    if (mode->isEqualTo("Balance"))
        return 2;
    const char *text = mode->getCStringNoCopy();

    if (text && !strncmp(text, "Performance", 11))
        return 3;

    return 0;
}

bool ReYogaVPC::collectFirmwareIdentity(ReYogaFirmware::Identity &identity, bool scanSubsystems,
                                        bool publishDSDTProperties) {
    bool validDSDT = false;
    const auto table = vpc ? vpc->getACPITableData("DSDT", 0) : nullptr;

    if (table && ReYogaFirmware::validACPITableLength(table->getLength())) {
        const auto bytes = static_cast<const UInt8 *>(table->getBytesNoCopy());
        const UInt32 length = bytes[4] | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24;
        UInt8 checksum = 0;

        for (unsigned i = 0; i < table->getLength(); ++i)
            checksum += bytes[i];

        if (!memcmp(bytes, "DSDT", 4) && length == table->getLength() && checksum == 0) {
            validDSDT = true;
            ReYogaFirmware::readDSDT(bytes, length, identity);

            if (publishDSDTProperties) {
                char oemTableID[9]{};
                memcpy(oemTableID, bytes + 16, 8);

                for (int i = 7; i >= 0 && (oemTableID[i] == ' ' || oemTableID[i] == 0); --i)
                    oemTableID[i] = 0;
                setProperty("FirmwareDSDTLength", length, 32);
                setProperty("FirmwareDSDTChecksum", bytes[9], 32);
                setProperty("FirmwareDSDTOEMTableID", oemTableID);
            }
        }
    }

    auto readIdentity = [&](IORegistryEntry *entry) {
        if (!entry)
            return;
        const char *identityKeys[] = {"OEMProduct",   "OEMBoard", "product-name",  "board-product",
                                      "machine-type", "OEMBIOS",  "OEMBIOSVersion"};

        for (const char *key : identityKeys) {
            auto object = entry->getProperty(key);
            const bool bios = !strcmp(key, "OEMBIOS") || !strcmp(key, "OEMBIOSVersion");

            if (auto text = OSDynamicCast(OSString, object))
                identity.add(text->getCStringNoCopy(), text->getLength(), bios);
            else if (auto data = OSDynamicCast(OSData, object))
                identity.add(static_cast<const char *>(data->getBytesNoCopy()), data->getLength(), bios);
        }
    };

    readIdentity(vpc);
    const char *platformPaths[] = {"/", "/efi/platform"};

    for (const char *path : platformPaths) {
        auto platform = IORegistryEntry::fromPath(path, gIODTPlane);
        readIdentity(platform);
        OSSafeReleaseNULL(platform);
    }

    auto options = IORegistryEntry::fromPath("/options", gIODTPlane);
    auto properties = options ? options->dictionaryWithProperties() : nullptr;
    auto keys = properties ? OSCollectionIterator::withCollection(properties) : nullptr;

    if (keys) {
        while (auto key = OSDynamicCast(OSString, keys->getNextObject())) {
            const char *suffix = key->getCStringNoCopy();

            while (const char *colon = strchr(suffix, ':'))
                suffix = colon + 1;
            const bool bios = !strcmp(suffix, "OEMBIOSVersion");

            // OpenCore publishes the real SMBIOS names as oem-product and oem-board when
            // ExposeSensitiveData includes 0x08.
            if (!bios && strcmp(suffix, "OEMProduct") && strcmp(suffix, "oem-product") && strcmp(suffix, "oem-board"))
                continue;
            auto object = properties->getObject(key);

            if (auto text = OSDynamicCast(OSString, object))
                identity.add(text->getCStringNoCopy(), text->getLength(), bios);
            else if (auto data = OSDynamicCast(OSData, object))
                identity.add(static_cast<const char *>(data->getBytesNoCopy()), data->getLength(), bios);
        }
    }

    OSSafeReleaseNULL(keys);
    OSSafeReleaseNULL(properties);
    OSSafeReleaseNULL(options);
    auto iterator = IORegistryIterator::iterateOver(gIOServicePlane, kIORegistryIterateRecursively);

    if (iterator) {
        unsigned count = 0;

        while (auto entry = OSDynamicCast(IORegistryEntry, iterator->getNextObject())) {
            if (++count > 4096)
                break;

            if (entry->metaCast("IOPlatformExpertDevice"))
                readIdentity(entry);

            if (scanSubsystems && entry->metaCast("IOPCIDevice")) {
                auto number = [&](const char *key) -> UInt32 {
                    auto object = entry->getProperty(key);

                    if (auto value = OSDynamicCast(OSNumber, object))
                        return value->unsigned32BitValue();

                    if (auto data = OSDynamicCast(OSData, object)) {
                        const auto raw = static_cast<const UInt8 *>(data->getBytesNoCopy());

                        if (data->getLength() == 2)
                            return UInt32(raw[0]) | UInt32(raw[1]) << 8;

                        if (data->getLength() == 4)
                            return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24;
                    }

                    return 0;
                };

                UInt32 vendor = number("subsystem-vendor-id");
                UInt32 device = number("subsystem-id");

                if (!device)
                    device = number("subsystem-device-id");
                identity.addPCI(vendor, device);
            }

            if (scanSubsystems && entry->metaCast("IOACPIPlatformDevice")) {
                auto acpi = static_cast<IOACPIPlatformDevice *>(entry);
                OSObject *sub = nullptr;

                if (acpi->validateObject("_SUB") == kIOReturnSuccess &&
                    acpi->evaluateObject("_SUB", &sub) == kIOReturnSuccess && sub) {
                    if (auto text = OSDynamicCast(OSString, sub))
                        identity.addSubsystem(text->getCStringNoCopy(), text->getLength());
                    else if (auto data = OSDynamicCast(OSData, sub)) {
                        if (data->getLength() == 4) {
                            const auto raw = static_cast<const UInt8 *>(data->getBytesNoCopy());
                            uint32_t val =
                                UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24;
                            identity.addEncodedLenovoSubsystem(val);
                        } else {
                            identity.addSubsystem(static_cast<const char *>(data->getBytesNoCopy()), data->getLength());
                        }
                    } else if (auto num = OSDynamicCast(OSNumber, sub)) {
                        identity.addEncodedLenovoSubsystem(num->unsigned32BitValue());
                    }

                    sub->release();
                }
            }

            if (entry->metaCast("AppleSMBIOS")) {
                if (auto data = OSDynamicCast(OSData, entry->getProperty("SMBIOS")))
                    ReYogaFirmware::readSMBIOS(static_cast<const UInt8 *>(data->getBytesNoCopy()), data->getLength(),
                                               identity);
            }
        }

        iterator->release();
    }

    setProperty("FirmwareMachineType", identity.machine);
    setProperty("FirmwareBIOSFamily", identity.bios);
    setProperty("FirmwareIdentityConflict", identity.conflict);

    return validDSDT;
}

bool ReYogaVPC::readSMCSensor(UInt8 code, UInt32 &value) {
    value = 0;

    if (!commandGate || isInactive())
        return false;
    struct Request {
        UInt8 code;
        UInt32 value;
    } request{code, 0};
    const IOReturn status = commandGate->runAction(
        [](OSObject *owner, void *context, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ReYogaVPC *>(owner);
            auto request = static_cast<Request *>(context);

            if (self->stopping || self->isInactive() || !self->firmwareAwake ||
                self->getProperty("SafeMode") == kOSBooleanTrue)
                return kIOReturnNotReady;

            return self->readSMCSensorGated(request->code, request->value) ? kIOReturnSuccess : kIOReturnUnsupported;
        },
        &request);

    if (status != kIOReturnSuccess)
        return false;
    value = request.value;

    return true;
}
