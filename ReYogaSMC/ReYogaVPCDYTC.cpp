// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.

#include "ReYogaVPC.hpp"
#include <pexpert/pexpert.h>

bool ReYogaVPC::DYTCCommand(DYTC_CMD command, DYTC_RESULT *result, UInt8 ICFunc, UInt8 ICMode, bool ValidF) {
    if (DYTCLock) {
        setProperty("DYTCBusyRejected", command.raw, 32);
        return false;
    }

    DYTCLock = true;
    if (command.raw == DYTC_CMD_SET) {
        command.ICFunc = ICFunc;
        command.ICMode = ICMode;
        command.validF = ValidF;
    }

    result->raw = 0;
    const IOReturn transport = evaluateIntegerParam(setThermalControl, &(result->raw), command.raw);
    auto diagnostic = OSDictionary::withCapacity(8);
    if (diagnostic) {
        UInt64 uptime = 0, nanoseconds = 0;
        clock_get_uptime(&uptime);
        absolutetime_to_nanoseconds(uptime, &nanoseconds);
        ReYogaProperty::setNumber(diagnostic, "UptimeMS", nanoseconds / 1000000, 64);
        ReYogaProperty::setNumber(diagnostic, "CommandRaw", command.raw, 32);
        ReYogaProperty::setNumber(diagnostic, "TransportStatus", transport, 32);
        ReYogaProperty::setNumber(diagnostic, "ResultRaw", result->raw, 32);
        diagnostic->setObject("ResultValid", transport == kIOReturnSuccess ? kOSBooleanTrue : kOSBooleanFalse);
        if (transport == kIOReturnSuccess)
            ReYogaProperty::setNumber(diagnostic, "FirmwareError", result->errorcode, 8);
        ReYogaProperty::setNumber(diagnostic, "Revision", DYTCRevision, 8);
        ReYogaProperty::setNumber(diagnostic, "Capabilities", DYTCCap, 16);
        setProperty("LastDYTCCommand", diagnostic);
        const UInt32 opcode = command.raw & 0xfff;
        if (opcode == DYTC_CMD_GET)
            setProperty("LastDYTCGet", diagnostic);
        if ((opcode == DYTC_CMD_SET && command.ICFunc != DYTC_FUNCTION_CQL) || opcode == DYTC_CMD_RESET)
            setProperty("LastDYTCMutation", diagnostic);
        diagnostic->release();
    }
    if (transport != kIOReturnSuccess) {
        AlwaysLog(toggleFailure, DYTCPrompt);
        DYTCLock = false;
        return false;
    }

    switch (result->errorcode) {
    case DYTC_SUCCESS:
        DebugLog("%s command 0x%x result 0x%08x", DYTCPrompt, command.raw, result->raw);
        break;

    case DYTC_UNSUPPORTED:
    case DYTC_DPTF_UNAVAILABLE:
        AlwaysLog("%s command 0x%x result 0x%08x (unavailable for this command)", DYTCPrompt, command.raw, result->raw);
        break;

    case DYTC_FUNC_INVALID:
    case DYTC_CMD_INVALID:
    case DYTC_MODE_INVALID:
        AlwaysLog("%s command 0x%x result 0x%08x (invalid argument)", DYTCPrompt, command.raw, result->raw);
        break;

    case DYTC_EXCEPTION:
    default:
        AlwaysLog("%s command 0x%x result 0x%08x error %d", DYTCPrompt, command.raw, result->raw, result->errorcode);
        break;
    }

    DYTCLock = false;
    return (result->errorcode == DYTC_SUCCESS);
}

void ReYogaVPC::initDYTC() {
    DYTC_RESULT result;
    if (!DYTCCommand(dytc_query_cmd, &result)) {
        setProperty("DYTC", "error");
        AlwaysLog(updateFailure, DYTCPrompt);
        return;
    }

    if (!result.query.enable) {
        AlwaysLog("%s not enabled", DYTCPrompt);
        return;
    }

    DYTCRevision = result.query.rev;

    DYTCCap = BIT(DYTC_FUNCTION_STD);
    if (DYTCRevision < 5)
        DYTCCap |= BIT(DYTC_FUNCTION_MMC) | BIT(DYTC_FUNCTION_CQL);

    DYTCVersion = OSDictionary::withCapacity(3);
    if (!DYTCVersion) {
        DYTCCap = 0;
        return;
    }
    ReYogaProperty::setNumber(DYTCVersion, "Revision", result.query.rev, 4);
    ReYogaProperty::setNumber(DYTCVersion, "SubRevision", (result.query.subrev_hi << 8) + result.query.subrev_lo, 12);

    if (DYTCRevision >= 5 && DYTCCommand(dytc_func_cap_cmd, &result)) {
        DYTCCap = result.func_cap.bitmap;
#ifdef DEBUG
        ReYogaProperty::setNumber(DYTCVersion, "FCAP", result.func_cap.bitmap, 16);
#endif
    }

    mmcGetCap = false;
    if (DYTCRevision >= 6 && (DYTCCap & BIT(DYTC_FUNCTION_MMC))) {
        if (DYTCCommand(dytc_mmc_get_cmd, &result))
            mmcGetCap = true;
    }

    UInt32 bootArgument = 0;
    disableLapMode = PE_parse_boot_argn("-reynolap", &bootArgument, sizeof(bootArgument));
    disableSTPMode = PE_parse_boot_argn("-reynostp", &bootArgument, sizeof(bootArgument));
    if (disableLapMode)
        setProperty("NoLapMode", true);
    if (disableSTPMode)
        setProperty("NoSTPMode", true);

    if (disableSTPMode && (DYTCCap & BIT(DYTC_FUNCTION_STP)) && !clearSTP())
        AlwaysLog("DYTC STP clear failed");
    if (disableLapMode && (DYTCCap & BIT(DYTC_FUNCTION_CQL)) && !clearCQL())
        AlwaysLog("DYTC CQL clear failed");

    setProperty("DYTC", DYTCVersion);
}

bool ReYogaVPC::parseDYTC(DYTC_RESULT result) {
    if (!DYTCVersion)
        return false;
    OSDictionary *DYTCStatus = OSDictionary::withDictionary(DYTCVersion);
    if (!DYTCStatus)
        return false;

    bool lapmode = false;
    bool stpmode = false;

    OSDictionary *functionStatus = OSDictionary::withCapacity(16);
    if (!functionStatus) {
        DYTCStatus->release();
        return false;
    }
    for (int func_bit = 0; func_bit < 16; func_bit++) {
        if (BIT(func_bit) & DYTCCap) {
            bool func_status = (BIT(func_bit) & result.get.func_sta);
            switch (func_bit) {
            case DYTC_FUNCTION_STD:
                ReYogaProperty::setBoolean(functionStatus, "STD", func_status);
                break;

            case DYTC_FUNCTION_CQL:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_CQL on");
                ReYogaProperty::setBoolean(functionStatus, "CQL", func_status);
                ReYogaProperty::setBoolean(DYTCStatus, "lapmode", func_status);
                lapmode = func_status;
                break;

            case DYTC_FUNCTION_MYH:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_MYH on");
                ReYogaProperty::setBoolean(functionStatus, "MYH", func_status);
                break;

            case DYTC_FUNCTION_STP:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_STP on");
                ReYogaProperty::setBoolean(functionStatus, "STP", func_status);
                ReYogaProperty::setBoolean(DYTCStatus, "stpmode", func_status);
                stpmode = func_status;
                break;

            case DYTC_FUNCTION_MMC:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_MMC on");
                ReYogaProperty::setBoolean(functionStatus, "MMC", func_status);
                break;

            case DYTC_FUNCTION_MSC:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_MSC on");
                ReYogaProperty::setBoolean(functionStatus, "MSC", func_status);
                break;

            case DYTC_FUNCTION_PSC:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_PSC on");
                ReYogaProperty::setBoolean(functionStatus, "PSC", func_status);
                break;

            case DYTC_FUNCTION_CSC:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_CSC on");
                ReYogaProperty::setBoolean(functionStatus, "CSC", func_status);
                break;

            case DYTC_FUNCTION_AMT:
                if (func_status)
                    DebugLog("DYTC_FUNCTION_AMT on");
                ReYogaProperty::setBoolean(functionStatus, "AMT", func_status);
                break;

            default:
                if (func_status)
                    AlwaysLog("Unknown DYTC Function 0x%X on", func_bit);
                break;
            }
        }
    }
#ifdef DEBUG
    ReYogaProperty::setNumber(functionStatus, "raw", result.get.func_sta, 16);
#endif
    DYTCStatus->setObject("Function Status", functionStatus);
    functionStatus->release();

    unsigned readbackFunction = result.get.funcmode;
    ReYogaProperty::setString(DYTCStatus, "ReadbackSource", "DYTC GET");
    if (readbackFunction == DYTC_FUNCTION_CQL || readbackFunction == DYTC_FUNCTION_CSC || readbackFunction == DYTC_FUNCTION_STP) {
        const bool mmcActive = (result.get.func_sta & DYTCCap & BIT(DYTC_FUNCTION_MMC)) != 0;
        const bool pscActive = (result.get.func_sta & DYTCCap & BIT(DYTC_FUNCTION_PSC)) != 0;
        const bool mmcReadable = mmcActive || ((readbackFunction == DYTC_FUNCTION_CSC || readbackFunction == DYTC_FUNCTION_STP) && supportsMMCThermal());
        const bool pscReadable = pscActive || (!supportsMMCThermal() && (DYTCCap & BIT(DYTC_FUNCTION_PSC)) != 0);
        UInt32 mode = 0;
        if (mmcActive && mmcGetCap) {
            DYTC_RESULT mmcResult;
            if (DYTCCommand(dytc_mmc_get_cmd, &mmcResult)) {
                UInt32 mmcMode = mmcResult.get.perfmode;
                if (mmcMode == 0 || mmcMode == DYTC_MODE_PERFORM || mmcMode == DYTC_MODE_QUIET || mmcMode == DYTC_MODE_BALANCE) {
                    readbackFunction = DYTC_FUNCTION_MMC;
                    result.get.perfmode = mmcMode;
                    ReYogaProperty::setString(DYTCStatus, "ReadbackSource", "DYTC MMC_GET");
                }
            }
        }
        if (readbackFunction == DYTC_FUNCTION_CQL || readbackFunction == DYTC_FUNCTION_CSC || readbackFunction == DYTC_FUNCTION_STP) {
            if (mmcReadable && evaluateNamedThermalMode("SMMC", &mode) &&
                (mode == 0 || mode == DYTC_MODE_PERFORM || mode == DYTC_MODE_QUIET || mode == DYTC_MODE_BALANCE)) {
                readbackFunction = DYTC_FUNCTION_MMC;
                result.get.perfmode = mode;
                ReYogaProperty::setString(DYTCStatus, "ReadbackSource", "ACPI SMMC");
            } else if (!mmcActive && pscReadable && evaluateNamedThermalMode("SPSC", &mode) &&
                       (DYTCRevision < 9 ? mode >= 1 && mode <= 8 : mode == 1 || mode == 3 || mode == 4)) {
                readbackFunction = DYTC_FUNCTION_PSC;
                result.get.perfmode = mode;
                ReYogaProperty::setString(DYTCStatus, "ReadbackSource", "ACPI SPSC");
            } else if ((readbackFunction == DYTC_FUNCTION_STP && pscReadable) ||
                       (readbackFunction == DYTC_FUNCTION_CQL && pscActive)) {
                readbackFunction = DYTC_FUNCTION_PSC;
                const UInt32 profile = (activeThermalProfile >= 1 && activeThermalProfile <= 3) ? activeThermalProfile : 2;
                result.get.perfmode = pscThermalMode(profile);
                ReYogaProperty::setString(DYTCStatus, "ReadbackSource", activeThermalProfile ? "Configured profile" : "Platform default profile");
            } else if (readbackFunction == DYTC_FUNCTION_STP && mmcReadable) {
                readbackFunction = DYTC_FUNCTION_MMC;
                const UInt32 profile = (activeThermalProfile >= 1 && activeThermalProfile <= 3) ? activeThermalProfile : 2;
                result.get.perfmode = profile == 1 ? DYTC_MODE_QUIET : profile == 2 ? DYTC_MODE_BALANCE
                                                                                    : DYTC_MODE_PERFORM;
                ReYogaProperty::setString(DYTCStatus, "ReadbackSource", activeThermalProfile ? "Configured profile" : "Platform default profile");
            } else if ((readbackFunction == DYTC_FUNCTION_CQL || readbackFunction == DYTC_FUNCTION_STP) && !mmcActive && !pscActive) {
                readbackFunction = DYTC_FUNCTION_STD;
                ReYogaProperty::setString(DYTCStatus, "ReadbackSource", "DYTC function status");
            }
        }
    }

    switch (readbackFunction) {
    case DYTC_FUNCTION_STD:
        activeThermalProfile = 2;
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Standard");
        ReYogaProperty::setString(DYTCStatus, "PerfMode", "Balance");
        if (!activeThermalProfile)
            activeThermalProfile = 2;
        break;

    case DYTC_FUNCTION_CQL:
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Lap");
        ReYogaProperty::setString(DYTCStatus, "PerfMode", "Unavailable while lap mode masks the thermal profile");
        break;

    case DYTC_FUNCTION_MMC:
        ReYogaProperty::setString(DYTCStatus, "FuncMode", lapmode ? "Lap" : "Desk");
        switch (result.get.perfmode) {
        case DYTC_MODE_PERFORM:
            ReYogaProperty::setString(DYTCStatus, "PerfMode",
                                      stpmode   ? "Performance (Reduced as thermal protection active)"
                                      : lapmode ? "Performance (Reduced as lapmode active)"
                                                : "Performance");
            if (!lapmode && !stpmode)
                activeThermalProfile = 3;
            else if (!activeThermalProfile)
                activeThermalProfile = 3;
            break;

        case DYTC_MODE_QUIET:
            activeThermalProfile = 1;
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Quiet");
            if (!lapmode && !stpmode)
                activeThermalProfile = 1;
            else if (!activeThermalProfile)
                activeThermalProfile = 1;
            break;

        case 0:
        case DYTC_MODE_BALANCE:
            activeThermalProfile = 2;
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Balance");
            if (!lapmode && !stpmode)
                activeThermalProfile = 2;
            else if (!activeThermalProfile)
                activeThermalProfile = 2;
            break;

        default:
            AlwaysLog(valueUnknown, DYTCPerfPrompt, result.get.perfmode);
            char Unknown[16];
            snprintf(Unknown, 16, "UnknownPerf:0x%x", result.get.perfmode);
            ReYogaProperty::setString(DYTCStatus, "PerfMode", Unknown);
            break;
        }
        break;

    case DYTC_FUNCTION_PSC:
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Controlled");
        ReYogaProperty::setNumber(DYTCStatus, "PerfLevel", result.get.perfmode, 16);
        if ((DYTCRevision >= 9 && result.get.perfmode == pscThermalMode(1)) ||
            (DYTCRevision < 9 && result.get.perfmode >= 1 && result.get.perfmode <= 4)) {
            activeThermalProfile = 1;
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Quiet");
            if (!lapmode && !stpmode)
                activeThermalProfile = 1;
            else if (!activeThermalProfile)
                activeThermalProfile = 1;
        } else if ((DYTCRevision >= 9 && result.get.perfmode == pscThermalMode(2)) ||
                   (DYTCRevision < 9 && result.get.perfmode >= 5 && result.get.perfmode <= 6)) {
            activeThermalProfile = 2;
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Balance");
            if (!lapmode && !stpmode)
                activeThermalProfile = 2;
            else if (!activeThermalProfile)
                activeThermalProfile = 2;
        } else if ((DYTCRevision >= 9 && result.get.perfmode == pscThermalMode(3)) ||
                   (DYTCRevision < 9 && result.get.perfmode >= 7 && result.get.perfmode <= 8)) {
            ReYogaProperty::setString(DYTCStatus, "PerfMode",
                                      stpmode   ? "Performance (Reduced as thermal protection active)"
                                      : lapmode ? "Performance (Reduced as lapmode active)"
                                                : "Performance");
            if (!lapmode && !stpmode)
                activeThermalProfile = 3;
            else if (!activeThermalProfile)
                activeThermalProfile = 3;
        } else {
            AlwaysLog(valueUnknown, DYTCPerfPrompt, result.get.perfmode);
            char Unknown[16];
            snprintf(Unknown, 16, "UnknownPerf:0x%x", result.get.perfmode);
            ReYogaProperty::setString(DYTCStatus, "PerfMode", Unknown);
        }
        break;

    case DYTC_FUNCTION_CSC:
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Custom");
        ReYogaProperty::setString(DYTCStatus, "PerfMode", "Unavailable while custom mode masks the thermal profile");
        break;

    case DYTC_FUNCTION_STP:
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Skin");
        switch (result.get.perfmode) {
        case DYTC_MODE_PERFORM:
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Performance (Reduced as thermal protection active)");
            break;

        case DYTC_MODE_QUIET:
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Quiet");
            break;

        case 0:
        case DYTC_MODE_BALANCE:
        default:
            ReYogaProperty::setString(DYTCStatus, "PerfMode", "Balance");
            break;
        }
        break;

    default:
        AlwaysLog(valueUnknown, DYTCFuncPrompt, result.get.funcmode);
        AlwaysLog(valueUnknown, DYTCPerfPrompt, result.get.perfmode);
        char Unknown[16];
        snprintf(Unknown, 16, "UnknownFunc:0x%x", result.get.funcmode);
        ReYogaProperty::setString(DYTCStatus, "FuncMode", Unknown);
        snprintf(Unknown, 16, "UnknownPerf:0x%x", result.get.perfmode);
        ReYogaProperty::setString(DYTCStatus, "PerfMode", Unknown);
        break;
    }

    // STP wins over CQL in firmware; retain both flags without mislabeling the active protection.
    if (stpmode)
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Skin");
    else if (lapmode)
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Lap");
    else if ((result.get.func_sta & DYTCCap & BIT(DYTC_FUNCTION_CSC)) != 0)
        ReYogaProperty::setString(DYTCStatus, "FuncMode", "Custom");

    setProperty("DYTC", DYTCStatus);
    DYTCStatus->release();
    return true;
}

bool ReYogaVPC::updateDYTC() {
    if (!DYTCCap)
        return true;

    auto unavailable = [&]() {
        if (DYTCVersion)
            setProperty("DYTC", DYTCVersion);
        return false;
    };
    DYTC_RESULT result;
    if (!DYTCCommand(dytc_get_cmd, &result))
        return unavailable();

    if (disableSTPMode && (DYTCCap & BIT(DYTC_FUNCTION_STP)) &&
        (result.get.funcmode == DYTC_FUNCTION_STP || (result.get.func_sta & BIT(DYTC_FUNCTION_STP)) != 0)) {
        if (!clearSTP() || !DYTCCommand(dytc_get_cmd, &result) ||
            result.get.funcmode == DYTC_FUNCTION_STP || (result.get.func_sta & BIT(DYTC_FUNCTION_STP)))
            return unavailable();
    }

    if (disableLapMode && (DYTCCap & BIT(DYTC_FUNCTION_CQL)) &&
        (result.get.funcmode == DYTC_FUNCTION_CQL || (result.get.func_sta & BIT(DYTC_FUNCTION_CQL)) != 0)) {
        if (!clearCQL() || !DYTCCommand(dytc_get_cmd, &result) ||
            result.get.funcmode == DYTC_FUNCTION_CQL || (result.get.func_sta & BIT(DYTC_FUNCTION_CQL)))
            return unavailable();
    }

    // X1C7 X1C7 X1C7 X1C7 X1C7 X1C7 X1C7 X1C7
    if (result.get.funcmode == DYTC_FUNCTION_CQL && supportsMMCThermal() && !mmcGetCap) {
        UInt32 dummyMode = 0;
        if (!evaluateNamedThermalMode("SMMC", &dummyMode)) {
            result.get.funcmode = DYTC_FUNCTION_MMC;
            result.get.perfmode = activeThermalProfile == 1 ? DYTC_MODE_QUIET : activeThermalProfile == 3 ? DYTC_MODE_PERFORM
                                                                                                          : DYTC_MODE_BALANCE;
        }
    } else if (result.get.funcmode == DYTC_FUNCTION_CSC && supportsMMCThermal() && !mmcGetCap) {
        UInt32 dummyMode = 0;
        if (!evaluateNamedThermalMode("SMMC", &dummyMode)) {
            const bool mmcActive = (result.get.func_sta & DYTCCap & BIT(DYTC_FUNCTION_MMC)) != 0;
            result.get.funcmode = DYTC_FUNCTION_MMC;
            if (!mmcActive) {
                result.get.perfmode = DYTC_MODE_BALANCE;
            } else if (activeThermalProfile == 1) {
                result.get.perfmode = DYTC_MODE_QUIET;
            } else if (activeThermalProfile == 3) {
                result.get.perfmode = DYTC_MODE_PERFORM;
            } else {
                result.get.perfmode = DYTC_MODE_BALANCE;
            }
        }
    }

    return parseDYTC(result) || unavailable();
}

bool ReYogaVPC::setThermalProfile(UInt32 profile) {
    if (profile < 1 || profile > 3 || !supportsThermalProfiles())
        return false;
    const UInt32 previousProfile = activeThermalProfile;
    activeThermalProfile = profile;
    const bool useMMC = supportsMMCThermal();
    const int func = useMMC ? DYTC_FUNCTION_MMC : DYTC_FUNCTION_PSC;
    const int mode = useMMC ? (profile == 1 ? DYTC_MODE_QUIET : profile == 2 ? DYTC_MODE_BALANCE
                                                                             : DYTC_MODE_PERFORM)
                            : pscThermalMode(profile);
    const bool ok = setDYTC(func, mode);
    if (!ok) {
        activeThermalProfile = previousProfile;
        return false;
    }
    if (!useMMC && (DYTCCap & BIT(DYTC_FUNCTION_AMT))) {
        const bool enableAmt = (profile == 2);
        DYTC_RESULT result;
        const int amtMode = enableAmt ? DYTC_MODE_AMT_ENABLE : DYTC_MODE_AMT_DISABLE;
        return DYTCCommand(dytc_set_cmd, &result, DYTC_FUNCTION_AMT, amtMode, enableAmt);
    }
    return true;
}

bool ReYogaVPC::setDYTC(int funcmode, int perfmode) {
    if (!DYTCCap || funcmode < 0 || funcmode >= 16 || !(DYTCCap & BIT(funcmode)) || perfmode < 0 || perfmode > 0xf)
        return false;

    DYTC_RESULT result;

    const bool enabled = !(funcmode == DYTC_FUNCTION_MMC && perfmode == DYTC_MODE_BALANCE);
    if (!DYTCCommand(dytc_set_cmd, &result, funcmode, perfmode, enabled))
        return false;

    return updateDYTC();
}

bool ReYogaVPC::evaluateNamedThermalMode(const char *name, UInt32 *out) {
    if (!vpc || !name || !out)
        return false;
    auto diagnostic = OSDictionary::withCapacity(6);
    auto read = [&](const char *path, const char *statusKey) {
        const IOReturn status = vpc->evaluateInteger(path, out);
        if (diagnostic)
            ReYogaProperty::setNumber(diagnostic, statusKey, status, 32);
        return status == kIOReturnSuccess;
    };
    char path[16];
    bool success = read(name, "RelativeStatus");
    if (!success) {
        snprintf(path, sizeof(path), "\\%s", name);
        success = read(path, "RootStatus");
    }
    if (!success) {
        snprintf(path, sizeof(path), "^%s", name);
        success = read(path, "ParentStatus");
    }
    if (diagnostic) {
        ReYogaProperty::setString(diagnostic, "Field", name);
        ReYogaProperty::setBoolean(diagnostic, "ValueValid", success);
        if (success)
            ReYogaProperty::setNumber(diagnostic, "Value", *out, 32);
        setProperty("LastDYTCReadback", diagnostic);
        diagnostic->release();
    }
    return success;
}

bool ReYogaVPC::clearSTP() {
    if (!DYTCCap || !(DYTCCap & BIT(DYTC_FUNCTION_STP)))
        return false;
    DYTC_RESULT result;
    return DYTCCommand(dytc_set_cmd, &result, DYTC_FUNCTION_STP, 0xF, false);
}

bool ReYogaVPC::clearCQL() {
    if (!DYTCCap || !(DYTCCap & BIT(DYTC_FUNCTION_CQL)))
        return false;
    DYTC_RESULT result;
    return DYTCCommand(dytc_set_cmd, &result, DYTC_FUNCTION_CQL, 0xF, false);
}

bool ReYogaVPC::restoreThermalOnWake() {
    if (!DYTCCap)
        return false;
    const bool requestSTP = disableSTPMode && (DYTCCap & BIT(DYTC_FUNCTION_STP));
    const bool requestCQL = disableLapMode && (DYTCCap & BIT(DYTC_FUNCTION_CQL));
    const bool clearedSTP = requestSTP && clearSTP();
    const bool clearedCQL = requestCQL && clearCQL();
    const UInt32 requested = activeThermalProfile;
    const bool restore = supportsThermalProfiles() && requested >= 1 && requested <= 3;
    const bool success = (!requestSTP || clearedSTP) && (!requestCQL || clearedCQL) &&
                         (restore ? setThermalProfile(requested) : updateDYTC());
    auto diagnostic = OSDictionary::withCapacity(10);
    if (diagnostic) {
        UInt64 uptime = 0, nanoseconds = 0;
        clock_get_uptime(&uptime);
        absolutetime_to_nanoseconds(uptime, &nanoseconds);
        ReYogaProperty::setNumber(diagnostic, "UptimeMS", nanoseconds / 1000000, 64);
        ReYogaProperty::setBoolean(diagnostic, "STPCapable", (DYTCCap & BIT(DYTC_FUNCTION_STP)) != 0);
        ReYogaProperty::setBoolean(diagnostic, "STPCleared", clearedSTP);
        ReYogaProperty::setBoolean(diagnostic, "CQLCapable", (DYTCCap & BIT(DYTC_FUNCTION_CQL)) != 0);
        ReYogaProperty::setBoolean(diagnostic, "CQLCleared", clearedCQL);
        ReYogaProperty::setBoolean(diagnostic, "STPRequested", requestSTP);
        ReYogaProperty::setBoolean(diagnostic, "CQLRequested", requestCQL);
        if (restore && success)
            ReYogaProperty::setNumber(diagnostic, "RestoredProfile", activeThermalProfile, 32);
        ReYogaProperty::setBoolean(diagnostic, "Success", success);
        setProperty("LastThermalWakeRecovery", diagnostic);
        diagnostic->release();
    }
    return success;
}
