// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaVPC.hpp"
#include "../WMI/IdeaWMI.hpp"
#include <IOKit/IODeviceTreeSupport.h>

bool IdeaVPC::initEC() {
    // One readiness budget is shared by all probes: ECAV/OKEC polling stops after five
    // attempts in total, and the VPC fallback continues until ten (about one second).
    constexpr UInt32 kReadinessPollMS = 100;
    constexpr UInt32 kRegionAttempts = 5;
    constexpr UInt32 kTotalAttempts = 10;
    UInt32 state, attempts = 0;

    // _REG records region availability in ECAV, or OKEC on older firmware.
    if (ec->validateObject(getECStatus) == kIOReturnSuccess) {
        do {
            if (ec->evaluateInteger(getECStatus, &state) == kIOReturnSuccess && state != 0) {
                if (attempts != 0)
                    setProperty("EC Access Retries", attempts, 8);

                return true;
            }

            IOSleep(kReadinessPollMS);
        } while (++attempts < kRegionAttempts);
        AlwaysLog(updateFailure, getECStatus);
    }

    if (ec->validateObject(getECStatusLegacy) == kIOReturnSuccess) {
        do {
            if (ec->evaluateInteger(getECStatusLegacy, &state) == kIOReturnSuccess && state != 0) {
                if (attempts != 0)
                    setProperty("EC Access Retries", attempts, 8);

                return true;
            }

            IOSleep(kReadinessPollMS);
        } while (++attempts < kRegionAttempts);
        AlwaysLog(updateFailure, getECStatusLegacy);
    }

    // Some firmware exposes battery mode but no keyboard mode for the readiness probe.
    do {
        if (vpc->evaluateInteger(getBatteryMode, &state) == kIOReturnSuccess ||
            vpc->evaluateInteger(getKeyboardMode, &state) == kIOReturnSuccess) {
            setProperty("EC Access Retries", attempts, 8);

            return true;
        }

        IOSleep(kReadinessPollMS);
    } while (++attempts < kTotalAttempts);
    AlwaysLog(initFailure, getBatteryMode);

    return false;
}

void IdeaVPC::updateKeyboardCapability() {
    UInt32 kbdState = 0;
    const bool hasHals = vpc->evaluateInteger(getKeyboardMode, &kbdState) == kIOReturnSuccess;

    if (!hasHals)
        AlwaysLog(toggleError, keyboardPrompt, kIOReturnError);

    backlightCap = hasHals && (BIT(HA_BACKLIGHT_CAP) & kbdState);
    kbdBacklightType = 0;

    if (vpc->validateObject(kbdBacklightControl) == kIOReturnSuccess) {
        UInt32 kblcType = 0;

        if (evaluateIntegerParam(kbdBacklightControl, &kblcType, KBD_BL_QUERY_TYPE) == kIOReturnSuccess) {
            if (kblcType == KBD_BL_TRISTATE_TYPE) {
                kbdBacklightType = KBD_BL_TRISTATE;
                backlightCap = true;
            } else if (kblcType == KBD_BL_TRISTATE_AUTO_TYPE) {
                kbdBacklightType = KBD_BL_TRISTATE_AUTO;
                backlightCap = true;
            }
        }
    }

    if (!backlightCap)
        setProperty(backlightPrompt, "unsupported");
    setProperty(autoBacklightPrompt, automaticBacklightMode, 8);

    FnlockCap = hasHals && (BIT(HA_FNLOCK_CAP) & kbdState);

    if (!FnlockCap)
        setProperty(FnKeyPrompt, "unsupported");

    if (hasHals) {
        if (BIT(HA_PRIMEKEY_BIT) & kbdState)
            setProperty("PrimeKeyType", "HotKey");
        else
            setProperty("PrimeKeyType", "FnKey");
    }

    alwaysOnUSBCap = hasHals && (BIT(HA_AOUSB_CAP) & kbdState);
    alwaysOnUSBBatCap = hasHals && (BIT(HA_AOUSBBAT_CAP) & kbdState);
    setProperty("AlwaysOnUSBBatteryCap", alwaysOnUSBBatCap);

    if (!alwaysOnUSBCap)
        setProperty(alwaysOnUSBPrompt, "unsupported");
}

void IdeaVPC::updateBatteryCapability() {
    UInt32 batState;
    IOReturn ret;

    ret = vpc->evaluateInteger(getBatteryMode, &batState);

    if (ret != kIOReturnSuccess) {
        AlwaysLog(toggleError, batteryPrompt, ret);

        return;
    }

    rapidChargeCap = BIT(BM_RAPIDCHARGE_CAP) & batState;

    if (!rapidChargeCap)
        setProperty(rapidChargePrompt, "unsupported");

    OSDictionary *bat0 = OSDictionary::withCapacity(5);
    OSDictionary *bat1 = OSDictionary::withCapacity(5);

    if (!bat0 || !bat1) {
        OSSafeReleaseNULL(bat0);
        OSSafeReleaseNULL(bat1);

        return;
    }

    if (BIT(BM0_BATTERYBAD_BIT) & batState) {
        bat0->setObject("Critical", kOSBooleanTrue);
        setProperty("Battery", "Critical");
        AlwaysLog("Battery 0 critical!");
    }

    if (BIT(BM1_BATTERYBAD_BIT) & batState) {
        bat1->setObject("Critical", kOSBooleanTrue);
        setProperty("Battery", "Critical");
        AlwaysLog("Battery 1 critical!");
    }

    if (updateBatteryID(bat0, bat1) && updateBatteryInfo(bat0, bat1)) {
        if (bat0->getCount())
            setProperty("Battery 0", bat0);

        if (bat1->getCount())
            setProperty("Battery 1", bat1);
    }

    bat0->release();
    bat1->release();
}

void IdeaVPC::initNativeProfile() {
    nativeProfile = nullptr;
    removeProperty("HardwareProfile");
    removeProperty("HardwareProfileName");
    removeProperty("ThinkFanProtocolVersion");
    removeProperty("ThinkFanAuthorizationVersion");
    removeProperty("ThinkFanCurveVersion");
    removeProperty("ThinkFanTelemetryVersion");
    removeProperty("CustomFanCurve");
    setProperty("NativeTelemetryProfile", false);
    setProperty("ProfileMatchState", "unmatched");
    setProperty("ProfileMatchStage", "start");
    setProperty("ProfileMatchReason", bridgeDisabled ? "ACPI profile discovery disabled by -reynobridge"
                                                     : "No compatible hardware profile matched; WMI remains available");
    setProperty("NativeTelemetryReason", bridgeDisabled
                                             ? "ACPI profile discovery disabled by -reynobridge"
                                             : "No compatible hardware profile matched; WMI remains available");

    if (bridgeDisabled || !ec) {
        setProperty("ProfileMatchStage", bridgeDisabled ? "disabled_by_boot_argument" : "ec_unavailable");
        AlwaysLog("Profile match skipped: %s", bridgeDisabled ? "disabled by -reynobridge" : "EC unavailable");

        return;
    }

    const OSData *table = vpc->getACPITableData("DSDT", 0);

    if (!table || !ReYogaFirmware::validACPITableLength(table->getLength())) {
        setProperty("ProfileMatchStage", "dsdt_unavailable");
        setProperty("ProfileMatchReason", "DSDT unavailable or outside the validated size range");
        AlwaysLog("Profile match failed: DSDT unavailable or invalid size (%u)", table ? table->getLength() : 0);

        return;
    }

    const auto bytes = static_cast<const UInt8 *>(table->getBytesNoCopy());
    const UInt32 length = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24;

    if (memcmp(bytes, "DSDT", 4) || length != table->getLength()) {
        setProperty("ProfileMatchStage", "dsdt_header_invalid");
        setProperty("ProfileMatchReason", "DSDT header or length is invalid");
        AlwaysLog("Profile match failed: DSDT header/length invalid (declared=%u actual=%u)", length,
                  table->getLength());

        return;
    }

    // Nothing here depends on the DSDT checksum or a hash: BIOS updates and patched tables change them.
    setProperty("FirmwareDSDTLength", length, 32);
    char oemTableID[9] = {};
    memcpy(oemTableID, bytes + 16, 8);

    for (int i = 7; i >= 0 && (oemTableID[i] == ' ' || oemTableID[i] == 0); --i)
        oemTableID[i] = 0;
    setProperty("FirmwareDSDTOEMTableID", oemTableID);
    setProperty("ProfileMatchStage", "identity_collected");
    AlwaysLog("Profile match evidence: DSDT length=%u oem_table_id=%s", length, oemTableID);

    ReYogaFirmware::Identity identity;
    collectFirmwareIdentity(identity, true, false);
    constexpr unsigned checked = sizeof(ReYogaNativeProfiles) / sizeof(ReYogaNativeProfiles[0]);
    setProperty("ProfileMatchProfilesChecked", checked, 32);

    if (memcmp(bytes + 10, "LENOVO", 6)) {
        setProperty("ProfileMatchStage", "vendor_unverified");
        setProperty("ProfileMatchReason", "DSDT OEM vendor is not LENOVO; generic interfaces remain available");

        return;
    }

    const auto match = ReYogaFirmware::select(ReYogaNativeProfiles, checked, identity, oemTableID);
    setProperty("ProfileMatchOEMMatches", match.oemMatches, 32);
    const ReYogaNativeProfile *candidate = match.profile;
    const bool pciMatched = match.pciMatched;

    if (!candidate) {
        const char *state = "unmatched";
        const char *stage = "unsupported_firmware";
        const char *reason = "No matching machine type, BIOS family and OEM table; unsupported firmware is likely";

        switch (match.state) {
        case ReYogaFirmware::MatchState::missingIdentity:
            stage = "identity_unavailable";
            reason = "Original machine type or BIOS family unavailable; generic ACPI/WMI interfaces remain available";
            // The app waits for a late PCI match only while the start poller can still retry.
            setProperty("ProfileMatchPending", profileRetriesLeft > 0);
            break;
        case ReYogaFirmware::MatchState::conflict:
            state = "conflict";
            stage = "identity_conflict";
            reason = "Firmware identity sources disagree; model-specific access disabled";
            break;
        case ReYogaFirmware::MatchState::ambiguous:
            state = "ambiguous";
            stage = "ambiguous";
            reason = "More than one distinct hardware profile matches; model-specific access disabled";
            break;
        default:
            break;
        }

        setProperty("ProfileMatchState", state);
        setProperty("ProfileMatchStage", stage);
        setProperty("ProfileMatchReason", reason);
        setProperty("NativeTelemetryReason", reason);
        AlwaysLog("Profile not verified: state=%s stage=%s machine=%s bios=%s oem_matches=%u", state, stage,
                  identity.machine, identity.bios, match.oemMatches);

        return;
    }
    // Identity and telemetry availability are independent: a powered-off GPU
    // or a missing second fan must not erase an otherwise identified model.
    nativeProfile = candidate;
    setProperty("HardwareProfile", candidate->id);
    setProperty("HardwareProfileName", candidate->name);
    setProperty("NativeTelemetryProfile", true);
    setProperty("ProfileMatchState", pciMatched ? "pci_matched" : "identity_matched");
    setProperty("ProfileMatchStage", "identified");
    setProperty("ProfileMatchReason",
                pciMatched ? "PCI subsystem ID and DSDT OEM table matched" : "Machine type and DSDT OEM table matched");
    setProperty("NativeTelemetryReason", "Sensor reads are validated individually; profiles are read-only");
    UInt32 profileFanCount = 0;

    if (candidate->fields[ReYogaSensor::Fan2][0] != '\0')
        profileFanCount = 2;
    else if (candidate->fields[ReYogaSensor::Fan1][0] != '\0')
        profileFanCount = 1;

    if (profileFanCount > 0)
        setProperty("Fan number", profileFanCount, 32);
    publishFullSpeedModes();
    AlwaysLog("Profile identified: id=%s machine=%s bios=%s fans=%u", candidate->id, identity.machine, identity.bios,
              profileFanCount);
}

void IdeaVPC::publishFullSpeedModes() {
    if (!nativeProfile || !nativeProfile->fullSpeedModeMask) {
        removeProperty("FanFullSpeedThermalModes");

        return;
    }
    static constexpr UInt32 modes[] = {kGameZoneThermalModeQuiet, kGameZoneThermalModeBalanced,
                                       kGameZoneThermalModePerformance, kGameZoneThermalModeExtreme,
                                       kGameZoneThermalModeCustom};
    OSArray *list = OSArray::withCapacity(sizeof(modes) / sizeof(modes[0]));

    if (!list) {
        removeProperty("FanFullSpeedThermalModes");

        return;
    }

    for (const UInt32 mode : modes) {
        if (!fullSpeedAllowedInMode(mode))
            continue;
        OSNumber *number = OSNumber::withNumber(mode, 32);

        if (number != nullptr) {
            list->setObject(number);
            number->release();
        }
    }

    setProperty("FanFullSpeedThermalModes", list);
    list->release();
}

void IdeaVPC::syncLegionFanCapability() {
    // A backend that is driving the fans stays selected until firmware control returns.
    const bool curveActive = !fanCurveReturned() || fanCurveLease.active();

    if (!curveActive) {
        const char *reason = nullptr;
        const FanCurveBackend previous = fanCurveBackend;
        fanCurveBackend = selectFanCurveBackend(&reason);

        if (fanCurveBackend != previous || reason != fanCurveReason)
            AlwaysLog("Custom fan curve: %s%s%s", fanCurveBackendName(fanCurveBackend), reason ? "; " : "",
                      reason ? reason : "");
        fanCurveReason = reason;
        LegionFan::LevelTable table{};
        const bool hasFanTable = (fanCurveBackend == FanCurveBackend::otherModeTarget ||
                                  fanCurveBackend == FanCurveBackend::firmwareTable) &&
                                 readFanTable(table);
        fanMinimumSupported = hasFanTable && fanCurveBackend == FanCurveBackend::otherModeTarget;

        if (hasFanTable) {
            LegionFan::LevelTable fields{};
            // Learned here, outside a write, so a later failed read of the fields is recognized.
            readFanTableFields(fields);
            fanTableBase = table;
            fanTableBaseMode = currentFanTableMode();
            publishFanTable();
        } else {
            removeProperty("FanTableLevels");
        }

        if (fanCurveBackend != FanCurveBackend::ecTable)
            unmapECFanWindow();
        else
            publishFanCurveTable();
        // Selecting the EC table can leave a restore of an earlier session's table pending.
        superviseFanCurve();
    }

    removeProperty("ThinkFanTelemetryVersion");

    if (fanCurveBackend == FanCurveBackend::none) {
        removeProperty("ThinkFanProtocolVersion");
        removeProperty("ThinkFanAuthorizationVersion");
        removeProperty("ThinkFanCurveVersion");
        removeProperty("CustomFanCurve");
        removeProperty("ThinkFanStatus");

        return;
    }

    setProperty("ThinkFanProtocolVersion", 1, 32);
    setProperty("ThinkFanAuthorizationVersion", kRYSMCFanAuthorizationVersion, 32);
    setProperty("ThinkFanCurveVersion", 1, 32);
    setProperty("CustomFanCurve", true);
}

void IdeaVPC::initBridge() {
    UInt32 bridgeID = 0;
    // Only the read-only named-field ACPI bridge v1 (0x52590101) is accepted.
    legionBridge =
        !bridgeDisabled && ec->evaluateInteger("RYID", &bridgeID) == kIOReturnSuccess && bridgeID == 0x52590101;
    legionBridgeVersion = legionBridge ? 1 : 0;
    setProperty("ACPIBridgeVersion", legionBridgeVersion, 32);

    if (!legionBridge)
        return;
    OSObject *identity = nullptr;

    if (ec->evaluateObject("RYPN", &identity) == kIOReturnSuccess && OSDynamicCast(OSString, identity))
        setProperty("ACPIBridgeProfile", identity);
    OSSafeReleaseNULL(identity);

    if (ec->evaluateObject("RYNM", &identity) == kIOReturnSuccess && OSDynamicCast(OSString, identity))
        setProperty("ACPIBridgeProfileName", identity);
    OSSafeReleaseNULL(identity);
    // An installed bridge is an explicit interface, but must not contradict
    // independently collected firmware identity.
    auto bridgeProfile = OSDynamicCast(OSString, getProperty("ACPIBridgeProfile"));
    auto conflict = OSDynamicCast(OSBoolean, getProperty("FirmwareIdentityConflict"));
    auto matchState = OSDynamicCast(OSString, getProperty("ProfileMatchState"));

    if (!nativeProfile || !bridgeProfile || !matchState ||
        (!matchState->isEqualTo("pci_matched") && !matchState->isEqualTo("identity_matched")) ||
        (conflict && conflict->getValue()) || !bridgeProfile->isEqualTo(nativeProfile->id)) {
        legionBridge = false;
        legionBridgeVersion = 0;
        setProperty("ACPIBridgeVersion", static_cast<UInt64>(0), 32);
        setProperty("ACPIBridgeReason", "Bridge requires a matching hardware profile and firmware identity");
    } else {
        removeProperty("ACPIBridgeReason");
    }
}

void IdeaVPC::mergeWMIFanCount(IOService *provider) {
    auto fans = provider->getProperty("Fan number");
    auto num = OSDynamicCast(OSNumber, fans);

    if (num == nullptr || num->unsigned32BitValue() == 0 || num->unsigned32BitValue() > 2)
        return;
    auto existing = OSDynamicCast(OSNumber, getProperty("Fan number"));

    if (existing == nullptr || num->unsigned32BitValue() > existing->unsigned32BitValue())
        setProperty("Fan number", fans);
}

bool IdeaVPC::examineWMI(IOService *provider) {
    auto feature = OSDynamicCast(OSString, provider->getProperty("Feature"));
    auto copyFanBounds = [&](IOService *source) {
        const char *boundKeys[] = {"Fan1MinRPM", "Fan1MaxRPM", "Fan2MinRPM", "Fan2MaxRPM"};

        for (const char *key : boundKeys) {
            if (!getProperty(key)) {
                if (auto val = source->getProperty(key))
                    setProperty(key, val);
            }
        }
    };

    if (feature && feature->isEqualTo("Game Zone")) {
        wmig = OSDynamicCast(IdeaWMIGameZone, provider);

        if (wmig) {
            gzAIEngineProbesLeft = kAIEngineProbeAttempts;
            gzCoolingRefused = false;
            setProperty("Game Zone", provider);
            setProperty("LenovoFanMethod", wmig->hasFanMethod);
            setProperty("LenovoLightingMethod", wmig->hasLightingMethod);
            mergeWMIFanCount(provider);
            copyFanBounds(provider);
            updateAll();
            // The backend was chosen before WMI attached; Game Zone fan targets and tables come first.
            syncLegionFanCapability();
        }
    } else if (feature && feature->isEqualTo("Other Mode")) {
        wmio = OSDynamicCast(IdeaWMIOtherMode, provider);

        if (wmio) {
            mergeWMIFanCount(provider);
            copyFanBounds(provider);
            // The backend was chosen before WMI attached; Other Mode fan targets come first.
            syncLegionFanCapability();
            updateTelemetry();
            updateFeatureStatus();
        }
    } else if (feature && feature->isEqualTo("Super Hotkey")) {
        wmih = OSDynamicCast(IdeaWMIHotkey, provider);

        if (wmih) {
            muteLEDSupport = wmih->muteLEDSupport;
            micMuteLEDSupport = wmih->micMuteLEDSupport;
            setProperty("MuteLEDSupport", muteLEDSupport);
            setProperty("MicMuteLEDSupport", micMuteLEDSupport);
        }
    } else if (feature && feature->isEqualTo("Yoga Mode Control")) {
        yogaModeWMI = true;
        setProperty("YogaModeWMI", true);

        if (auto posture = provider->getProperty("YogaMode"))
            setProperty("YogaMode", posture);
    }

    return true;
}

IOService *IdeaVPC::initWMI(WMI *instance) {
    return ReYogaWMI::withIdeaWMI(instance);
};
