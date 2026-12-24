// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "ThinkVPC.hpp"
#include "../FirmwareIdentity.hpp"

void ThinkVPC::updateNotificationMask() {
    if (hotkey_legacy) {
        OSObject *result = nullptr;

        if (vpc->evaluateObject(getHKEYmask, &result) != kIOReturnSuccess)
            AlwaysLog(toggleFailure, "LegacyNotificationMask");
        else
            setProperty("HKEY Setting", result);
        OSSafeReleaseNULL(result);
    } else {
        OSDictionary *KBDPresent = OSDictionary::withCapacity(3);

        if (KBDPresent) {
            getNotificationMask(1, KBDPresent);
            getNotificationMask(2, KBDPresent);
            getNotificationMask(3, KBDPresent);
            setProperty("HKEY Setting", KBDPresent);
            KBDPresent->release();
        }
    }
}

void ThinkVPC::getNotificationMask(UInt32 index, OSDictionary *KBDPresent) {
    UInt32 result;

    if (evaluateIntegerParam(getHKEYmask, &result, index) != kIOReturnSuccess) {
        AlwaysLog(toggleFailure, __func__);

        return;
    }

    switch (index) {
    case 1:
        ReYogaProperty::setNumber(KBDPresent, "DHKN", result, 32);
        break;

    case 2:
        ReYogaProperty::setNumber(KBDPresent, "DHKE", result, 32);
        break;

    case 3:
        ReYogaProperty::setNumber(KBDPresent, "DHKF", result, 32);
        break;

    default:
        break;
    }
}

void ThinkVPC::enableNotificationMasks() {
    // MHKA reports one bit per HKEY event in each 32-bit bank. Stop a bank at its first failure.
    constexpr UInt32 kHotkeyMaskBits = 32;

    for (UInt32 i = 0; i < kHotkeyMaskBits; ++i) {
        if ((hotkey_all_mask & BIT(i)) && !setNotificationMask(i, DHKN_MASK_offset))
            break;
    }

    for (UInt32 i = 0; i < kHotkeyMaskBits; ++i) {
        if ((hotkey_alter_all_mask & BIT(i)) && !setNotificationMask(i, DHKF_MASK_offset))
            break;
    }
}

bool ThinkVPC::setNotificationMask(UInt32 i, UInt32 offset, bool enable) {
    OSObject *params[] = {
        OSNumber::withNumber(i + offset + 1, 32),
        OSNumber::withNumber(enable, 32),
    };

    if (!params[0] || !params[1]) {
        OSSafeReleaseNULL(params[0]);
        OSSafeReleaseNULL(params[1]);

        return false;
    }

    IOReturn ret = vpc->evaluateObject(setHKEYmask, nullptr, params, 2);
    params[0]->release();
    params[1]->release();

    if (ret != kIOReturnSuccess) {
        AlwaysLog("set HKEY mask BIT %x failed", i);

        return false;
    }

    DebugLog("set HKEY mask BIT %x", i);

    return true;
}

void ThinkVPC::exportACPITables() {
    // DSDT plus up to 255 SSDTs; a 257th table marks the export incomplete.
    constexpr unsigned kMaximumExportedTables = 256;
    // Combined export bound so a malformed table set cannot pin unbounded registry memory.
    constexpr unsigned kMaximumExportedBytes = 16 * 1024 * 1024;
    auto tables = OSArray::withCapacity(16);
    auto evidence = OSDictionary::withCapacity(10);
    bool complete = tables && evidence && vpc && ec && getProperty("SafeMode") != kOSBooleanTrue;
    unsigned total = 0;

    if (complete) {
        ReYogaProperty::setNumber(evidence, "FanControlOffset", ReYogaControl::kThinkFanControlOffset, 32);
        ReYogaProperty::setNumber(evidence, "FanRPMOffset", ReYogaControl::kThinkFanRPMOffset, 32);
        ReYogaProperty::setNumber(evidence, "FanSelectorOffset", ReYogaControl::kThinkFanSelectorOffset, 32);
        complete = getProperty("ACPIECPath") && getProperty("ACPIHKEYPath");
    }

    if (complete) {
        for (unsigned index = 0; index <= kMaximumExportedTables; ++index) {
            const OSData *table = vpc->getACPITableData(index ? "SSDT" : "DSDT", index ? index - 1 : 0);

            if (!table) {
                if (!index)
                    complete = false;
                break;
            }

            if (index == kMaximumExportedTables || !ReYogaFirmware::validACPITableLength(table->getLength()) ||
                total + table->getLength() > kMaximumExportedBytes) {
                complete = false;
                break;
            }

            total += table->getLength();

            if (!tables->setObject(const_cast<OSData *>(table))) {
                complete = false;
                break;
            }
        }
    }

    if (complete) {
        // CSSI belongs to HKEY; the byte/buffer EC helpers belong to the EC device.
        evidence->setObject("CSSI", vpc->validateObject("CSSI") == kIOReturnSuccess ? kOSBooleanTrue : kOSBooleanFalse);

        static constexpr const char *ecHelpers[]{"RE1B", "WE1B", "RECB", "WECB"};

        for (const char *helper : ecHelpers)
            evidence->setObject(helper,
                                ec->validateObject(helper) == kIOReturnSuccess ? kOSBooleanTrue : kOSBooleanFalse);
        evidence->setObject("ECPath", getProperty("ACPIECPath"));
        evidence->setObject("HKEYPath", getProperty("ACPIHKEYPath"));

        if (auto capability = getProperty("EC Capability"))
            evidence->setObject("ECCapability", capability);
        setProperty("ExportedACPITables", tables);
        setProperty("ThinkPadACPIEvidence", evidence);
    }

    setProperty("ACPIExportStatus", static_cast<UInt32>(complete ? kIOReturnSuccess : kIOReturnNotReady), 32);
    AlwaysLog("ACPI namespace export complete=%u tables=%u bytes=%u", complete, tables ? tables->getCount() : 0, total);
    OSSafeReleaseNULL(tables);
    OSSafeReleaseNULL(evidence);
}
