// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 4/24/21.
//  Copyright © 2021 Zhen. All rights reserved.
#include "DYWMI.hpp"
#include <IOKit/IOUserClient.h>

extern "C" {
#include <UserNotification/KUNCUserNotifications.h>
}

OSDefineMetaClassAndStructors(DYWMI, ReYogaWMI);

ReYogaWMI *ReYogaWMI::withDYWMI(WMI *provider) {
    ReYogaWMI *dev = nullptr;

    if (provider->hasMethod(SENSOR_DATA_WMI_ARRAY, 0))
        dev = OSTypeAlloc(DYWMI);
    else
        dev = OSTypeAlloc(ReYogaWMI);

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

IOReturn DYWMI::setProperties(OSObject *props) {
    if (!commandGate || isInactive())
        return kIOReturnNotReady;

    if (!OSDynamicCast(OSDictionary, props))
        return kIOReturnBadArgument;

    if (IOUserClient::clientHasPrivilege(current_task(), kIOClientPrivilegeAdministrator) != kIOReturnSuccess)
        return kIOReturnNotPermitted;

    return commandGate->runAction(
        [](OSObject *owner, void *properties, void *, void *, void *) -> IOReturn {
            auto *self = static_cast<DYWMI *>(owner);

            if (self->stopping || self->isInactive() || !self->YWMI)
                return kIOReturnNotAttached;
            self->setPropertiesGated(static_cast<OSObject *>(properties));

            return kIOReturnSuccess;
        },
        props);
}

void DYWMI::setPropertiesGated(OSObject *props) {
    OSDictionary *dict = OSDynamicCast(OSDictionary, props);

    if (!dict)
        return;

    OSCollectionIterator *i = OSCollectionIterator::withCollection(dict);

    if (i) {
        while (OSString *key = OSDynamicCast(OSString, i->getNextObject())) {
            if (key->isEqualTo(updateSensorPrompt)) {
                auto value = ReYogaProperty::get<OSNumber>(dict, updateSensorPrompt);

                if (value == nullptr) {
                    AlwaysLog(valueInvalid, updateSensorPrompt);
                    continue;
                }

                if (value->unsigned64BitValue() >= sensorRange) {
                    AlwaysLog(valueMatched, updateSensorPrompt, sensorRange);
                    continue;
                }

                OSObject *result = nullptr;

                if (getSensorInfo(value->unsigned8BitValue(), &result)) {
                    char sensorName[10];
                    snprintf(sensorName, 10, "Sensor %d", value->unsigned8BitValue());

                    if (result) {
                        setProperty(sensorName, result);
                        DebugLog(toggleSuccess, updateSensorPrompt, value->unsigned8BitValue(), "see ioreg");
                    } else {
                        AlwaysLog("%s empty result, please check the method return", sensorName);
                    }
                } else {
                    AlwaysLog(toggleFailure, updateSensorPrompt);
                }

                OSSafeReleaseNULL(result);
            } else {
                AlwaysLog("Unknown property %s", key->getCStringNoCopy());
            }
        }

        i->release();
    }

    return;
}

void DYWMI::processWMI() {
    setProperty("Feature", feature);
    sensorRange = YWMI->getInstanceCount(SENSOR_DATA_WMI_ARRAY);
    registerService();
}

bool DYWMI::getSensorInfo(UInt8 index, OSObject **result) {
    if (!commandGate || !result)
        return false;
    struct Query {
        UInt8 index;
        OSObject **result;
    } query{index, result};
    // DYSMC calls from its own timer; check this service's gate-owned stop state under its gate.
    const IOReturn ret = commandGate->runAction(
        [](OSObject *owner, void *context, void *, void *, void *) -> IOReturn {
            auto *self = static_cast<DYWMI *>(owner);
            auto *query = static_cast<Query *>(context);

            if (self->stopping || self->isInactive() || !self->YWMI)
                return kIOReturnNotAttached;

            return self->YWMI->queryBlock(SENSOR_DATA_WMI_ARRAY, query->index, query->result, true);
        },
        &query);

    if (ret != kIOReturnSuccess && ret != kIOReturnNotAttached)
        AlwaysLog("Sensor %d evaluation failed", index);

    return ret == kIOReturnSuccess;
}

const char *DYWMI::registerEvent(OSString *guid, UInt32 id) {
    if (guid->isEqualTo(SENSOR_EVENT_WMI_METHOD)) {
        sensorEvent = id;
        setProperty("Sensor Event", true);

        return feature;
    }

    return nullptr;
}

bool DisplayUserNotification(OSString *name, OSString *desc, unsigned int flags) {
    kern_return_t notificationError;
    char header[20];
    strlcpy(header, name->getCStringNoCopy(), sizeof(header));
    char message[50];
    strlcpy(message, desc->getCStringNoCopy(), sizeof(message));
    notificationError = KUNCUserNotificationDisplayNotice(flags < kKUNCPlainAlertLevel ? 0 : 2, flags, (char *)"",
                                                          (char *)"", (char *)"", header, message, (char *)"OK");

    return (notificationError == kIOReturnSuccess);
}

void DYWMI::processBIOSEvent(OSObject *result) {
    OSArray *arr = OSDynamicCast(OSArray, result);

    if (!arr) {
        DebugLog("Unknown event");

        return;
    }

    OSString *name = OSDynamicCast(OSString, arr->getObject(0));

    if (!name) {
        DebugLog("Unknown event name");

        return;
    }

    OSString *desc = OSDynamicCast(OSString, arr->getObject(1));

    if (!desc) {
        DebugLog("Unknown event description");

        return;
    }

    OSNumber *severity = OSDynamicCast(OSNumber, arr->getObject(3));

    if (severity == nullptr) {
        DebugLog("Unknown event severity");

        return;
    }

    unsigned int flags = 0;

    switch (severity->unsigned8BitValue()) {
    case EVENT_SEVERITY_UNKNOWN:
        flags = kKUNCCautionAlertLevel;
        break;

    case EVENT_SEVERITY_OK:
        flags = kKUNCPlainAlertLevel;
        break;

    case EVENT_SEVERITY_WARNING:
        flags = kKUNCNoteAlertLevel;
        break;

    default:
        flags = kKUNCStopAlertLevel;
        break;
    }
#ifndef DEBUG
    if (flags < kKUNCPlainAlertLevel) {
#endif
        AlwaysLog("BIOS Event: %s - %s - %d", name->getCStringNoCopy(), desc->getCStringNoCopy(),
                  severity->unsigned8BitValue());

        if (!DisplayUserNotification(name, desc, flags))
            AlwaysLog("Failed to send BIOS Event");
#ifndef DEBUG
    }
#endif
}

void DYWMI::ACPIEvent(UInt32 argument) {
    if (argument != sensorEvent) {
        super::ACPIEvent(argument);

        return;
    }

    OSObject *result = nullptr;

    if (!YWMI->getEventData(argument, &result))
        AlwaysLog("message: Unknown ACPI notification 0x%04X", argument);
    else
        processBIOSEvent(result);
    OSSafeReleaseNULL(result);
}
