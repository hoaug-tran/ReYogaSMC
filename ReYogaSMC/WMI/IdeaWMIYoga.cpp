// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaWMI.hpp"

OSDefineMetaClassAndStructors(IdeaWMIYoga, ReYogaWMI);

const char *IdeaWMIYoga::registerEvent(OSString *guid, UInt32 id) {
    if (!guid->isEqualTo(GSENSOR_WMI_EVENT)) {
        if (!guid->isEqualTo(GSENSOR_WMI_EVENT_EXT))
            return nullptr;
        extension = true;
    }

    YogaEvent = id;

    return feature;
}

void IdeaWMIYoga::ACPIEvent(UInt32 argument) {
    if (argument != YogaEvent) {
        super::ACPIEvent(argument);

        return;
    }

    DebugLog("message: ACPI notification 0x%02X", argument);
    updateYogaMode();
}

void IdeaWMIYoga::processWMI() {
    setProperty("Feature", feature);
}

bool IdeaWMIYoga::updateYogaMode() {
    IOReturn ret;
    OSNumber *in;
    UInt32 value;

    in = OSNumber::withNumber(0ULL, 32);

    if (in == nullptr)
        return false;
    ret = YWMI->evaluateInteger(extension ? GSENSOR_DATA_WMI_METHOD_EXT : GSENSOR_DATA_WMI_METHOD, 0,
                                GSENSOR_DATA_WMI_UASGE_MODE, &value, in, true);
    OSSafeReleaseNULL(in);

    if (ret != kIOReturnSuccess) {
        setProperty("YogaMode", false);
        AlwaysLog(updateFailure, "YogaMode");

        return false;
    }

    DebugLog("YogaMode: %d", value);
    bool sync = updateTopCase();

    if (YogaMode == value && sync)
        return true;

    bool clamshellMode = false;

    switch (value) {
    case kYogaMode_laptop:
        setTopCase(true);
        setProperty("YogaMode", "Laptop");
        break;

    case kYogaMode_tablet:
        if (YogaMode == kYogaMode_laptop || !sync)
            setTopCase(clamshellMode);
        setProperty("YogaMode", "Tablet");
        break;

    case kYogaMode_stand:
        if (YogaMode == kYogaMode_laptop || !sync)
            setTopCase(clamshellMode);
        setProperty("YogaMode", "Stand");
        break;

    case kYogaMode_tent:
        if (YogaMode == kYogaMode_laptop || !sync)
            setTopCase(clamshellMode);
        setProperty("YogaMode", "Tent");
        break;

    default:
        AlwaysLog("Unknown yoga mode: %d", value);
        setProperty("YogaMode", value, 32);

        return false;
    }

    YogaMode = value;
    dispatchMessage(kSMC_YogaEvent, &YogaMode);

    return true;
}

void IdeaWMIYoga::stop(IOService *provider) {
    if (YogaMode != kYogaMode_laptop) {
        DebugLog("Re-enabling top case");
        setTopCase(true);
    }

    super::stop(provider);
}

IOReturn IdeaWMIYoga::setPowerState(unsigned long powerStateOrdinal, IOService *whatDevice) {
    if (isInactive())
        return kIOPMAckImplied;

    if (super::setPowerState(powerStateOrdinal, whatDevice) != kIOPMAckImplied)
        return kIOReturnInvalid;

    if (!commandGate)
        return kIOPMAckImplied;

    // Posture events update YogaMode on commandGate, so sleep and wake decide on the same gate.
    commandGate->runAction(
        [](OSObject *owner, void *ordinal, void *, void *, void *) -> IOReturn {
            auto self = static_cast<IdeaWMIYoga *>(owner);

            if (self->stopping)
                return kIOReturnSuccess;

            if (*static_cast<unsigned long *>(ordinal) == 0) {
                if (self->YogaMode != kYogaMode_laptop) {
                    DebugLog("Re-enabling top case");
                    self->setTopCase(true);
                    self->topCaseEnabledForSleep = true;
                }
            } else {
                // An unchanged tablet-like posture reads as in sync after sleep enabled the top case, so
                // updateYogaMode leaves it on. Only a posture read now turns it off again; after a failed read
                // the keyboard stays on.
                if (self->updateYogaMode() && self->topCaseEnabledForSleep && self->YogaMode != kYogaMode_laptop)
                    self->setTopCase(false);
                self->topCaseEnabledForSleep = false;
            }

            return kIOReturnSuccess;
        },
        &powerStateOrdinal);

    return kIOPMAckImplied;
}
