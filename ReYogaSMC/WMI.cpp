// SPDX-License-Identifier: GPL-2.0-or-later
/*
 *  Released under "The GNU General Public License (GPL-2.0)"
 *
 *  This program is free software; you can redistribute it and/or modify it
 *  under the terms of the GNU General Public License as published by the
 *  Free Software Foundation; either version 2 of the License, or (at your
 *  option) any later version.
 *
 *  This program is distributed in the hope that it will be useful, but
 *  WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
 *  or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License
 *  for more details.
 *
 *  You should have received a copy of the GNU General Public License along
 *  with this program; if not, write to the Free Software Foundation, Inc.,
 *  59 Temple Place, Suite 330, Boston, MA 02111-1307 USA
 *
 * Based on Dolnor's IOWMIFamily (https://github.com/Dolnor/IOWMIFamily/)
 * and the-darkvoid's revision (https://github.com/the-darkvoid/macOS-IOElectrify/)
 */

#include "bmfparser.hpp"
#include "common.h"

#include "WMI.h"
#include <uuid/uuid.h>
#include <libkern/OSAtomic.h>
#include <pexpert/pexpert.h>

// ACPI-WMI mapper method names per ACPI-WMI convention: _WDG descriptors,
// _WED event data, WQxx query, WSxx set, WMxx method, WExx event enable,
// WCxx expensive collection. xx comes from a validated two-character descriptor.
#define kWMIMethod "_WDG"

#define ACPINotifyName "_WED"  // Arg0 = notification code
#define ACPIBufferName "WQ%s"  // MOF
#define ACPIDataSetName "WS%s" // Arg0 = index, Arg1 = buffer
#define ACPIMethodName "WM%s"  // ACPI_WMI_METHOD, Arg0 = index, Arg1 = ID, Arg2 = input
#define ACPIEventName "WE%02X" // ACPI_WMI_EXPENSIVE, Arg0 = 0 to disable and 1 to enable
#define ACPICollectName "WC%s" // Arg0 = 0 to disable and 1 to enable

struct __attribute__((packed)) WMI_DATA {
    uuid_t guid;
    union {
        char object_id[2];
        struct {
            unsigned char notify_id;
            unsigned char reserved;
        };
    };

    UInt8 instance_count;
    UInt8 flags;
};

// Native descriptor size includes GUID, object/notify union, instance count and flags;
// _WDG parser rejects incomplete records and caps the number processed at 256.
#define WMI_DATA_SIZE sizeof(WMI_DATA)

extern "C" int ds_dec(void *pin, int lin, void *pout, int lout, int flg);

// Compressed BMOF container (pali/bmfdec): little-endian words "FOMB", version 1,
// compressed payload length and decompressed length, followed by DS-01 data.
static constexpr uint32_t kBMOFSignature = 0x424D4F46;
static constexpr uint32_t kBMOFVersion = 1;
static constexpr uint32_t kBMOFHeaderBytes = 16;
// The decoded image starts with five header words; larger images are diagnostic only.
static constexpr uint32_t kBMOFMinimumDecodedBytes = 20;
static constexpr uint32_t kBMOFMaximumDecodedBytes = 1024 * 1024;

void le_uuid_dec(uuid_t *in, uuid_t *out) {
    auto source = reinterpret_cast<const UInt8 *>(in);
    auto destination = reinterpret_cast<UInt8 *>(out);

    for (unsigned i = 0; i < 4; ++i)
        destination[i] = source[3 - i];
    destination[4] = source[5];
    destination[5] = source[4];
    destination[6] = source[7];
    destination[7] = source[6];
    memcpy(destination + 8, source + 8, 8);
}

OSString *parseWMIFlags(UInt8 flags) {
    char output[80];

    memset(&output, 0, sizeof(output));

    if (flags != 0) {
        if (flags & ACPI_WMI_EXPENSIVE) {
            strlcat(output, "ACPI_WMI_EXPENSIVE ", 80);
        }

        if (flags & ACPI_WMI_METHOD) {
            strlcat(output, "ACPI_WMI_METHOD ", 80);
        }

        if (flags & ACPI_WMI_STRING) {
            strlcat(output, "ACPI_WMI_STRING ", 80);
        }

        if (flags & ACPI_WMI_EVENT) {
            strlcat(output, "ACPI_WMI_EVENT ", 80);
        }
    } else {
        strlcat(output, "NONE ", 6);
    }

    return (OSString::withCString(output));
}

bool WMI::traceFirmwareCall() {
    if (!firmwareTrace)
        return false;
    UInt32 calls = firmwareTraceCalls;

    while (calls < kFirmwareTraceCallLimit) {
        if (OSCompareAndSwap(calls, calls + 1, &firmwareTraceCalls)) {
            if (calls + 1 == kFirmwareTraceCallLimit)
                AlwaysLog("Firmware trace limit reached; suppressing subsequent calls");

            return true;
        }

        calls = firmwareTraceCalls;
    }

    return false;
}

bool WMI::initialize() {
    if (!mDevice)
        return false;

    iname = mDevice->getName();
    int bootArgument = 0;
    firmwareTrace = kDebugBuild || PE_parse_boot_argn("-reytrace", &bootArgument, sizeof(bootArgument));
    mData = OSDictionary::withCapacity(1);
    mEvent = OSDictionary::withCapacity(1);

    if (!mData || !mEvent || !extractData()) {
        AlwaysLog("WMI method %s not found", kWMIMethod);

        return false;
    }

    return true;
}

WMI::~WMI() {
    OSSafeReleaseNULL(mData);
    OSSafeReleaseNULL(mEvent);
}

bool WMI::extractData() {
    OSObject *wdg = nullptr;
    OSData *data;

    const bool trace = traceFirmwareCall();

    if (trace)
        AlwaysLog("Firmware begin: ACPI=%s", kWMIMethod);
    const IOReturn status = mDevice->evaluateObject(kWMIMethod, &wdg);

    if (trace)
        AlwaysLog("Firmware end: ACPI=%s status=0x%x", kWMIMethod, status);

    if (status != kIOReturnSuccess) {
        AlwaysLog("Failed to evaluate ACPI object %s", kWMIMethod);
        OSSafeReleaseNULL(wdg);

        return false;
    }

    data = OSDynamicCast(OSData, wdg);

    if (!data) {
        AlwaysLog("%s did not return a data blob", kWMIMethod);
        OSSafeReleaseNULL(wdg);

        return false;
    }

    if (data->getLength() > WMI_DATA_SIZE * 256 || data->getLength() % WMI_DATA_SIZE != 0) {
        AlwaysLog("Malformed _WDG length=%u entrySize=%lu", data->getLength(), sizeof(WMI_DATA));
        data->release();

        return false;
    }

    int count = data->getLength() / WMI_DATA_SIZE;

    for (int i = 0; i < count; i++) {
        if (!parseWDGEntry((struct WMI_DATA *)data->getBytesNoCopy(i * WMI_DATA_SIZE, WMI_DATA_SIZE))) {
            data->release();

            return false;
        }
    }

    data->release();

    return true;
}

bool WMI::parseWDGEntry(struct WMI_DATA *block) {
    if (!block)
        return false;
    char guid_string[37];
    char notify_id_string[3];
    char object_id_string[3];
    OSDictionary *dict = OSDictionary::withCapacity(7);

    if (!dict)
        return false;
    OSObject *value = parseWMIFlags(block->flags);

    if (!value) {
        dict->release();

        return false;
    }

    uuid_t hostUUID;

    le_uuid_dec(&block->guid, &hostUUID);
    uuid_unparse_lower(hostUUID, guid_string);

    bool complete = ReYogaProperty::setString(dict, kWMIGuid, guid_string);

    if (block->flags & ACPI_WMI_EVENT) {
        complete = ReYogaProperty::setNumber(dict, kWMINotifyId, block->notify_id, 8) && complete;
        snprintf(notify_id_string, 3, "%02x", block->notify_id);
    } else {
        snprintf(object_id_string, 3, "%c%c", block->object_id[0], block->object_id[1]);
        complete = ReYogaProperty::setString(dict, kWMIObjectId, object_id_string) && complete;
    }

    complete = ReYogaProperty::setNumber(dict, kWMIInstanceCount, block->instance_count, 8) && complete;
    complete = ReYogaProperty::setNumber(dict, kWMIFlags, block->flags, 8) && complete;
    const bool flagsStored = dict->setObject(kWMIFlagsText, value);
    value->release();
#ifdef DEBUG
    ReYogaProperty::setBytes(dict, "raw", block, WMI_DATA_SIZE);
#endif
    const bool stored = complete && flagsStored && mData->setObject(guid_string, dict) &&
                        (!(block->flags & ACPI_WMI_EVENT) || mEvent->setObject(notify_id_string, dict));
    dict->release();

    return stored;
}

OSDictionary *WMI::getMethod(const char *guid, UInt8 flg, bool mute) {
    if (mData && mData->getCount() > 0) {
        OSDictionary *entry = OSDynamicCast(OSDictionary, mData->getObject(guid));

        if (!entry)
            return nullptr;

        OSNumber *flags = OSDynamicCast(OSNumber, entry->getObject(kWMIFlags));

        if (flags && (!flg || (flags->unsigned32BitValue() & flg)))
            return entry;
    }

    return nullptr;
}

bool WMI::hasMethod(const char *guid, UInt8 flg) {
    OSDictionary *method = getMethod(guid, flg);

    if (!method)
        return false;

    if (flg == ACPI_WMI_EVENT) {
        DebugLog("Found event with guid %s", guid);

        return true;
    }

    OSString *methodId = OSDynamicCast(OSString, method->getObject(kWMIObjectId));

    if (methodId) {
        DebugLog("Found method %s with guid %s", methodId->getCStringNoCopy(), guid);

        return true;
    }

    return false;
}

bool WMI::executeMethod(const char *guid, OSObject **result, OSObject *params[], IOItemCount paramCount, bool mute) {
    char methodName[5];

    OSDictionary *method = getMethod(guid, 0, mute);

    if (!method)
        return false;

    OSNumber *flags = OSDynamicCast(OSNumber, method->getObject(kWMIFlags));

    if (flags == nullptr)
        return false;

    OSString *objectId = OSDynamicCast(OSString, method->getObject(kWMIObjectId));
    OSNumber *notifyId = OSDynamicCast(OSNumber, method->getObject(kWMINotifyId));

    if (flags->unsigned8BitValue() & ACPI_WMI_METHOD) {
        if (!objectId)
            return false;
        snprintf(methodName, 5, ACPIMethodName, objectId->getCStringNoCopy());
    } else if (flags->unsigned8BitValue() & ACPI_WMI_STRING) {
        if (!objectId)
            return false;
        snprintf(methodName, 5, ACPIBufferName, objectId->getCStringNoCopy());
    } else if (flags->unsigned8BitValue() & ACPI_WMI_EVENT) {
        if (notifyId == nullptr)
            return false;
        snprintf(methodName, 5, ACPIEventName, notifyId->unsigned8BitValue());

        if (mDevice->validateObject(methodName) == kIOReturnNotFound)
            return true;
    } else {
        if (!objectId)
            return false;

        if (!mute)
            DebugLog("Type 0x%x not implemented, trying buffer type", flags->unsigned8BitValue());
        snprintf(methodName, 5, ACPIBufferName, objectId->getCStringNoCopy());

        if (mDevice->validateObject(methodName) == kIOReturnNotFound)
            return false;
    }

    if (!mute)
        DebugLog("Calling method %s", methodName);
    const bool trace = traceFirmwareCall();

    if (trace)
        AlwaysLog("Firmware begin: ACPI=%s guid=%s", methodName, guid);
    const IOReturn status = mDevice->evaluateObject(methodName, result, params, paramCount);

    if (trace)
        AlwaysLog("Firmware end: ACPI=%s guid=%s status=0x%x", methodName, guid, status);

    if (status != kIOReturnSuccess)
        return false;

    return true;
}

bool WMI::executeInteger(const char *guid, UInt32 *result, OSObject *params[], IOItemCount paramCount, bool mute) {
    bool ret = false;
    OSObject *obj = nullptr;

    if (executeMethod(guid, &obj, params, paramCount, mute)) {
        OSNumber *num = OSDynamicCast(OSNumber, obj);

        if (num != nullptr) {
            ret = true;
            *result = num->unsigned32BitValue();
        }
    }

    if (obj)
        obj->release();

    return ret;
}

bool WMI::enableEvent(const char *guid, bool enable) {
    OSObject *params[] = {
        OSNumber::withNumber(enable, 8),
    };

    if (!params[0])
        return false;

    bool ret = executeMethod(guid, nullptr, params, 1);
    params[0]->release();

    return ret;
}

bool WMI::getEventData(UInt32 event, OSObject **result) {
    if (!result)
        return false;
    *result = nullptr;
    OSObject *params[] = {
        OSNumber::withNumber(event, 32),
    };

    if (!params[0])
        return false;

    IOReturn ret = mDevice->evaluateObject(ACPINotifyName, result, params, 1);
    params[0]->release();

    return (ret == kIOReturnSuccess);
}

UInt8 WMI::getInstanceCount(const char *guid) {
    OSDictionary *method = getMethod(guid, 0);

    if (!method)
        return 0;

    OSNumber *instanceCount = OSDynamicCast(OSNumber, method->getObject(kWMIInstanceCount));

    if (instanceCount == nullptr)
        return 0;

    return instanceCount->unsigned8BitValue();
}

void WMI::start() {
    AlwaysLog("Boot stage: parsing WMI BMF");
    parseBMF();
    AlwaysLog("Boot stage: WMI BMF parsing finished");
    mDevice->setProperty("WDG", mData);
}

bool WMI::parseBMF() {
    OSObject *bmf = nullptr;

    if (!executeMethod(BMF_DATA_WMI_BUFFER, &bmf)) {
        AlwaysLog("Failed to evaluate BMF data");

        return false;
    }

    OSData *data;

    if (!(data = OSDynamicCast(OSData, bmf))) {
        AlwaysLog("BMF not a data blob");
        OSSafeReleaseNULL(bmf);

        return false;
    }

    uint32_t len = data->getLength();

    if (len <= kBMOFHeaderBytes) {
        AlwaysLog("BMF too short");
        data->release();

        return false;
    }

    uint32_t *pin = (uint32_t *)(data->getBytesNoCopy());

    if (pin[0] != kBMOFSignature || pin[1] != kBMOFVersion || pin[2] != len - kBMOFHeaderBytes) {
        AlwaysLog("BMF format invalid");
        data->release();

        return false;
    }

#ifdef DEBUG
    mDevice->setProperty("BMF size", data->getLength(), sizeof(unsigned int) * 8);
#endif
    uint32_t size = pin[3];
    // Bounded diagnostic metadata cannot exhaust kernel memory on malformed firmware.
    if (size < kBMOFMinimumDecodedBytes || size > kBMOFMaximumDecodedBytes) {
        AlwaysLog("BMF decoded size rejected: %u", size);
        data->release();

        return false;
    }

    char *pout = new char[size];

    if (!pout) {
        data->release();

        return false;
    }

    if (ds_dec((char *)pin + kBMOFHeaderBytes, len - kBMOFHeaderBytes, pout, size, 0) != size) {
        AlwaysLog("BMF Decompress failed");
        delete[] pout;
        data->release();

        return false;
    }

    pin = nullptr;
#ifdef DEBUG
    mDevice->setProperty("MOF size", size, sizeof(uint32_t) * 8);
#endif
    MOF mof(pout, size, mData, iname);
    mDevice->removeProperty("MOF");

    OSObject *result = mof.parse_bmf();

    if (result)
        mDevice->setProperty("MOF", result);

    if (!mof.parsed) {
        mDevice->setProperty("BMF data", data);
        AlwaysLog("WMI BMF metadata incomplete; continuing with _WDG descriptors");
    }

    OSSafeReleaseNULL(result);
    OSSafeReleaseNULL(data);

    delete[] pout;

    return true;
}

IOReturn WMI::evaluateMethod(const char *guid, UInt8 instance, UInt32 methodId, OSObject **result, OSObject *input,
                             bool mute) {
    IOReturn ret;

    OSDictionary *method = getMethod(guid, ACPI_WMI_METHOD, mute);

    if (!method)
        return kIOReturnNotFound;

    OSString *objectId = OSDynamicCast(OSString, method->getObject(kWMIObjectId));

    if (!objectId)
        return kIOReturnNotFound;

    OSNumber *instanceCount = OSDynamicCast(OSNumber, method->getObject(kWMIInstanceCount));

    if (instanceCount == nullptr || instanceCount->unsigned8BitValue() <= instance)
        return kIOReturnBadArgument;

    char methodName[5];
    snprintf(methodName, 5, ACPIMethodName, objectId->getCStringNoCopy());

    OSObject *params[3] = {OSNumber::withNumber(instance, 8), OSNumber::withNumber(methodId, 32), input};

    if (!params[0] || !params[1]) {
        OSSafeReleaseNULL(params[0]);
        OSSafeReleaseNULL(params[1]);

        return kIOReturnNoMemory;
    }

    OSData *emptyInput = nullptr;

    if (!input) {
        emptyInput = OSData::withCapacity(0);

        if (!emptyInput) {
            params[0]->release();
            params[1]->release();

            return kIOReturnNoMemory;
        }

        params[2] = emptyInput;
    }

    const bool trace = traceFirmwareCall();

    if (trace)
        AlwaysLog("Firmware begin: ACPI=%s guid=%s method=%u instance=%u", methodName, guid, methodId, instance);
    // ACPI WMI WMxx methods take instance, method ID and input buffer. Firmware
    // may dereference Arg2 even for read operations; use an empty buffer, never
    // omit the third argument.
    ret = mDevice->evaluateObject(methodName, result, params, 3);

    if (trace)
        AlwaysLog("Firmware end: ACPI=%s guid=%s method=%u instance=%u status=0x%x", methodName, guid, methodId,
                  instance, ret);

    if (ret != kIOReturnSuccess)
        AlwaysLog("WMI guid=%s method=%u instance=%u ACPI=%s status=0x%x", guid, methodId, instance, methodName, ret);
    OSSafeReleaseNULL(emptyInput);
    params[0]->release();
    params[1]->release();

    return ret;
}

IOReturn WMI::evaluateInteger(const char *guid, UInt8 instance, UInt32 methodId, UInt32 *result, OSObject *input,
                              bool mute) {
    IOReturn ret;
    OSObject *obj = nullptr;

    if (!result)
        return kIOReturnBadArgument;
    ret = evaluateMethod(guid, instance, methodId, &obj, input, mute);

    if (ret == kIOReturnSuccess) {
        OSNumber *num = OSDynamicCast(OSNumber, obj);

        if (num != nullptr)
            *result = num->unsigned32BitValue();
        else
            ret = kIOReturnBadArgument;
    }

    if (obj)
        obj->release();

    return ret;
}

IOReturn WMI::queryBlock(const char *guid, UInt8 instance, OSObject **result, bool mute) {
    IOReturn ret;

    OSDictionary *method = getMethod(guid, 0, mute);

    if (!method)
        return kIOReturnNotFound;

    OSString *objectId = OSDynamicCast(OSString, method->getObject(kWMIObjectId));

    if (!objectId)
        return kIOReturnNotFound;

    OSNumber *instanceCount = OSDynamicCast(OSNumber, method->getObject(kWMIInstanceCount));

    if (instanceCount == nullptr || instanceCount->unsigned8BitValue() <= instance)
        return kIOReturnBadArgument;

    OSNumber *flags = OSDynamicCast(OSNumber, method->getObject(kWMIFlags));

    if (flags->unsigned8BitValue() & (ACPI_WMI_EVENT | ACPI_WMI_METHOD))
        return kIOReturnError;

    char methodName[5];
    snprintf(methodName, 5, ACPIBufferName, objectId->getCStringNoCopy());

    OSObject *params[1] = {
        OSNumber::withNumber(instance, 8),
    };

    if (!params[0])
        return kIOReturnNoMemory;
    const bool trace = traceFirmwareCall();

    if (trace)
        AlwaysLog("Firmware begin: ACPI=%s guid=%s instance=%u", methodName, guid, instance);
    ret = mDevice->evaluateObject(methodName, result, params, 1);

    if (trace)
        AlwaysLog("Firmware end: ACPI=%s guid=%s instance=%u status=0x%x", methodName, guid, instance, ret);
    params[0]->release();

    return ret;
}
