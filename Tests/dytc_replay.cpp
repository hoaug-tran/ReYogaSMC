// SPDX-License-Identifier: GPL-2.0-only
#include <cassert>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include "ReYogaSMC/Platform/DYTC.h"
#include "ReYogaSMC/ControlValidation.hpp"
#include "ReYogaSMC/SensorDescriptors.hpp"

// Minimal host IOKit substitutes for extracted production methods; statuses below are replay sentinels,
// not an alternate public ABI. Shared DYTC selectors/layouts come from the production headers.
using IOReturn = int;
constexpr int kIOReturnSuccess = 0;
constexpr int kIOReturnUnsupported = -1;
#define BIT(n) (1U << (n))
#define AlwaysLog(...)                                                                                                 \
    do {                                                                                                               \
    } while (0)
#define DebugLog(...)                                                                                                  \
    do {                                                                                                               \
    } while (0)
// Deterministic nanosecond clock: absolute-time conversion is identity in this host replay.
UInt64 replayUptime = 1234000000;
void clock_get_uptime(UInt64 *out) {
    *out = replayUptime;
}

void absolutetime_to_nanoseconds(UInt64 value, UInt64 *out) {
    *out = value;
}

// Registry/logging stand-ins retain the production property names without invoking IOKit or firmware.
const bool kOSBooleanTrue = true, kOSBooleanFalse = false;
const char *DYTCPerfPrompt = "DYTCPerf", *DYTCFuncPrompt = "DYTCFunc", *DYTCPrompt = "DYTC";
const char *updateFailure = "updateFailure";
static inline bool PE_parse_boot_argn(const char *, void *, int) {
    return false;
}

struct OSDictionary {
    std::map<std::string, UInt64> numbers;
    std::map<std::string, std::string> strings;
    static OSDictionary *withCapacity(unsigned) {
        return new OSDictionary;
    }

    static OSDictionary *withDictionary(OSDictionary *other) {
        return new OSDictionary(*other);
    }

    void setObject(const char *, OSDictionary *) {
    }

    void setObject(const char *key, bool value) {
        numbers[key] = value;
    }

    void release() {
        delete this;
    }
};

namespace ReYogaProperty {
void setNumber(OSDictionary *d, const char *key, UInt64 value, unsigned) {
    d->numbers[key] = value;
}

void setString(OSDictionary *d, const char *key, const char *value) {
    d->strings[key] = value;
}

void setBoolean(OSDictionary *d, const char *key, bool value) {
    d->numbers[key] = value;
}
} // namespace ReYogaProperty

// SET/GET protocol model from supplied ACPI; SMI, EC timing and completion are not emulated.
struct Firmware {
    bool lap = true, mmc = false, psc = false, csc = false, amt = false, fieldsAvailable = true;
    bool amtReportsFunction = false; // Some PSC firmware names AMT as the active GET function while it is on.
    bool rejectPSC = false; // Inject command-specific firmware rejection, not a model capability.
    bool transportFailure = false, ignoreClear = false;
    bool fcapSupported = true, dptePresent = false;
    bool rejectAllMMC = false, rejectInvalidMMC = false, mmcLegacyQuietOnly = false;
    // Defaults exercise a multi-function protocol fixture, not model-wide hardware capabilities.
    // Case-specific captures override revision, capability bitmap and failure injection as needed.
    unsigned dytcQueryRev = 5, dytcQuerySubrev = 0, fcapBitmap = 0x7913, dpteValue = 1;
    unsigned failCommand = 0, rejectedFunction = 16, getStatus = 1;
    unsigned mmcMode = 0, pscMode = 0, amtMode = 0, otherActive = BIT(0), resets = 0;
    std::vector<unsigned> commands;
    int validateObject(const char *name) const {
        if (!strcmp(name, "\\_SB.IETM.DPTE") && dptePresent)
            return kIOReturnSuccess;

        return kIOReturnUnsupported;
    }

    int evaluateInteger(const char *name, UInt32 *out) {
        if (!strcmp(name, "\\_SB.IETM.DPTE") && dptePresent) {
            *out = dpteValue;

            return kIOReturnSuccess;
        }

        if (!fieldsAvailable)
            return kIOReturnUnsupported;

        if (!strcmp(name, "\\SMMC") || !strcmp(name, "SMMC") || !strcmp(name, "^SMMC"))
            *out = mmcMode;
        else if (!strcmp(name, "\\SPSC") || !strcmp(name, "SPSC") || !strcmp(name, "^SPSC"))
            *out = pscMode;
        else
            return kIOReturnUnsupported;

        return kIOReturnSuccess;
    }

    int command(unsigned raw, UInt32 *out) {
        commands.push_back(raw);

        if (commands.size() == failCommand)
            return kIOReturnUnsupported;

        if (transportFailure) {
            transportFailure = false;

            return kIOReturnUnsupported;
        }

        const unsigned command = raw & 0x1ff;

        if (command == DYTC_CMD_QUERY) {
            *out = 1 | (1U << 8) | (dytcQuerySubrev << 16) | (dytcQueryRev << 28);
        } else if (command == DYTC_CMD_FCAP) {
            *out = fcapSupported ? (1U | (fcapBitmap << 16)) : 4U;
        } else if (command == DYTC_CMD_GET) {
            unsigned function = 0, mode = 15;
            // Captured X1C7 responses select CSC even with CQL active.
            if (otherActive & BIT(4))
                function = 4;
            else if (csc)
                function = 14;
            else if (lap)
                function = 1;
            else if (amt && amtReportsFunction) {
                function = 15;
                mode = amtMode;
            } else if (mmc) {
                function = 11;
                mode = mmcMode;
            } else if (psc) {
                function = 13;
                mode = pscMode;
            }

            const unsigned active =
                otherActive | (lap ? BIT(1) : 0) | (mmc ? BIT(11) : 0) | (psc ? BIT(13) : 0) | (csc ? BIT(14) : 0);
            *out = getStatus | (function << 8) | (mode << 12) | (active << 16);
        } else if (command == DYTC_CMD_MMC_GET) {
            *out = 1 | (11 << 8) | (mmcMode << 12) | (1 << 16);
        } else if (command == DYTC_CMD_RESET) {
            ++resets;
            lap = mmc = psc = csc = false;
            otherActive = BIT(0);
            *out = 1;
        } else if (command == DYTC_CMD_SET) {
            const unsigned function = (raw >> 12) & 15, mode = (raw >> 16) & 15;
            const bool enabled = (raw & BIT(20)) != 0;
            *out = 1;

            if (ignoreClear && (function == 1 || function == 4))
                return kIOReturnSuccess;

            if (function == rejectedFunction || (function == 13 && rejectPSC) || (function == 11 && rejectAllMMC))
                *out = 6;
            else if (function == 11 && rejectInvalidMMC)
                *out = 10;
            else if (function == 11) {
                if (mmcLegacyQuietOnly) {
                    if ((enabled && (mode == 1 || mode == 2)) || (!enabled && mode == 15)) {
                        mmc = enabled;
                        mmcMode = enabled ? mode : 0;
                    } else
                        *out = 10;
                } else if ((enabled && (mode == 2 || mode == 3)) || (!enabled && mode == 15)) {
                    mmc = enabled;
                    mmcMode = enabled ? mode : 0;
                } else
                    *out = 10;
            } else if (function == 13) {
                if ((enabled && mode >= 1 && mode <= 8) || (!enabled && mode == 15)) {
                    psc = enabled;
                    pscMode = enabled ? mode : 0;
                } else
                    *out = 10;
            } else if (function == 15) {
                amt = enabled;
                amtMode = mode;
            } else if (function == 1 && mode == 15)
                lap = enabled;
            else if (function == 4 && mode == 15) {
                if (enabled)
                    otherActive |= BIT(4);
                else
                    otherActive &= ~BIT(4);
            } else
                *out = 2;
        } else
            *out = 4;

        return kIOReturnSuccess;
    }
};

struct ReYogaVPC {
    Firmware firmware;
    Firmware *vpc = &firmware;
    UInt16 DYTCCap = 0x7913;
    UInt8 DYTCRevision = 5;
    ReYogaControl::CapabilityState dytcThermalState = ReYogaControl::CapabilityState::unknown;
    const char *dytcThermalReason = "DYTC thermal profiles unavailable";
    bool dytcHasFCAP = false;
    UInt8 lastDYTCError = 0, dytcSetError = 0;
    UInt8 mmcQuietMode = DYTC_MODE_QUIET;
    bool DYTCLock = false, disabled = false, mmcGetCap = false;
    bool disableLapMode = false, disableSTPMode = false;
    UInt32 activeThermalProfile = 2;
    OSDictionary version, published, lastMutation, lastReadback, lastGet, lastWakeRecovery;
    OSDictionary *DYTCVersion = &version;

    ~ReYogaVPC() {
        if (DYTCVersion != &version)
            DYTCVersion->release();
    }
    const char *setThermalControl = "DYTC";
    int evaluateIntegerParam(const char *, UInt32 *out, unsigned raw) {
        return firmware.command(raw, out);
    }

    void setProperty(const char *, unsigned, unsigned) {
    }

    void setProperty(const char *, const char *) {
    }

    void setProperty(const char *key, bool value) {
        if (!strcmp(key, "DYTC"))
            disabled = !value;
    }

    void setProperty(const char *key, OSDictionary *d) {
        if (!strcmp(key, "DYTC")) {
            published = *d;
            disabled = false;
        }

        if (!strcmp(key, "LastDYTCMutation"))
            lastMutation = *d;

        if (!strcmp(key, "LastDYTCReadback"))
            lastReadback = *d;

        if (!strcmp(key, "LastDYTCGet"))
            lastGet = *d;

        if (!strcmp(key, "LastThermalWakeRecovery"))
            lastWakeRecovery = *d;
    }
    // Production thermal helpers are inserted here by test_dytc_replay.py.
    bool DYTCCommand(DYTC_CMD command, DYTC_RESULT *result, UInt8 function = 0, UInt8 mode = 0, bool enabled = false);
    void initDYTC();
    bool evaluateNamedThermalMode(const char *name, UInt32 *out);
    bool parseDYTC(DYTC_RESULT result, const char *readbackSource = "DYTC GET");
    bool updateDYTC();
    bool setDYTC(int function, int mode);
    bool setThermalProfile(UInt32 profile);
    bool clearSTP();
    bool clearCQL();
    bool restoreThermalOnWake();
};

// Production method bodies are inserted here by test_dytc_replay.py.
int main(int argc, char **argv) {
    assert(argc == 2);
    static_assert(ReYogaSensor::Fan1 == 0 && ReYogaSensor::Fan2 == 1 && ReYogaSensor::CPU == 2 &&
                      ReYogaSensor::GPU == 3 && ReYogaSensor::Count == 4,
                  "Keep generated profile sensor order");
    assert(!strcmp(ReYogaSensor::descriptors[ReYogaSensor::CPU].bridgeMethod, "RYT0"));
    assert(ReYogaSensor::descriptors[ReYogaSensor::Fan2].isFan);
    assert(!ReYogaSensor::descriptors[ReYogaSensor::GPU].isFan);
    assert(ReYogaControl::validControlEnvelopeLengths(64, 64));
    assert(!ReYogaControl::validControlEnvelopeLengths(65, 64));
    assert(!ReYogaControl::validControlEnvelopeLengths(64, 65));
    DYTC_CMD encoding = dytc_set_cmd;
    encoding.ICFunc = 13;
    encoding.ICMode = 3;
    encoding.validF = true;
    assert(encoding.raw == 0x13d001);
    ReYogaVPC device;
    const std::string test = argv[1];

    if (test == "thermal-failures") {
        for (bool skin : {false, true}) {
            ReYogaVPC session;
            session.activeThermalProfile = 3;
            session.disableSTPMode = skin;
            session.disableLapMode = !skin;
            session.firmware.lap = !skin;

            if (skin)
                session.firmware.otherActive |= BIT(4);
            session.published.strings["PerfMode"] = "Performance";
            session.firmware.failCommand = 3;
            assert(!session.updateDYTC());
            assert(session.activeThermalProfile == 3);
            assert(session.firmware.commands.size() == 3);
            assert(!session.published.strings.count("PerfMode"));
            session.firmware.ignoreClear = true;
            session.firmware.lap = !skin;

            if (skin)
                session.firmware.otherActive |= BIT(4);
            assert(!session.updateDYTC());
            session.firmware.ignoreClear = false;
            session.firmware.rejectedFunction = skin ? 4 : 1;
            assert(!session.restoreThermalOnWake());
            assert(!session.lastWakeRecovery.numbers.at("Success"));
            assert(!session.lastWakeRecovery.numbers.count("RestoredProfile"));
        }

        device.DYTCCap = 0xa013;
        device.firmware.rejectedFunction = 15;
        assert(!device.setThermalProfile(2));
        assert(device.firmware.psc && !device.firmware.amt);
    } else if (test == "protected-wake") {
        device.firmware.otherActive |= BIT(4);
        device.firmware.lap = true;
        assert(device.restoreThermalOnWake());
        assert(device.firmware.otherActive & BIT(4));
        assert(device.firmware.lap);

        for (unsigned raw : device.firmware.commands) {
            if ((raw & 0x1ff) != DYTC_CMD_SET)
                continue;
            const unsigned function = (raw >> 12) & 15;
            assert(function != 1 && function != 4);
        }
    } else if (test == "stp-wake-recovery") {
        device.DYTCCap = 0x2013;
        device.DYTCRevision = 5;
        device.activeThermalProfile = 3;
        device.firmware.fieldsAvailable = false;
        device.firmware.lap = false;
        device.firmware.otherActive |= BIT(4);
        assert(device.updateDYTC());
        assert(device.published.strings.at("FuncMode") == "Skin");
        assert(device.published.strings.at("PerfMode") == "Performance (Reduced as thermal protection active)");
        assert(device.published.numbers.at("stpmode") == 1);

        device.disableSTPMode = device.disableLapMode = true;
        device.firmware.commands.clear();
        assert(device.restoreThermalOnWake());
        assert((device.firmware.otherActive & BIT(4)) == 0);
        assert(device.published.strings.at("FuncMode") == "Controlled");
        assert(device.published.strings.at("PerfMode") == "Performance");
        assert(device.published.numbers.at("stpmode") == 0);
        assert(device.firmware.commands.size() >= 3);
        assert(device.firmware.commands[0] == 0x000f4001);
        assert(device.firmware.commands[1] == 0x000f1001);
        assert(device.firmware.commands[2] == 0x0017d001);
        assert(device.lastWakeRecovery.numbers.at("UptimeMS") == 1234);
        assert(device.lastWakeRecovery.numbers.at("STPCapable") == 1);
        assert(device.lastWakeRecovery.numbers.at("STPCleared") == 1);
        assert(device.lastWakeRecovery.numbers.at("CQLCapable") == 1);
        assert(device.lastWakeRecovery.numbers.at("CQLCleared") == 1);
        assert(device.lastWakeRecovery.numbers.at("RestoredProfile") == 3);

        device.DYTCCap = 0x7913;
        device.activeThermalProfile = 2;
        device.firmware.psc = false;
        device.firmware.pscMode = 0;
        device.firmware.lap = true;
        device.firmware.otherActive |= BIT(4);
        assert(device.restoreThermalOnWake());
        assert((device.firmware.otherActive & BIT(4)) == 0);
        assert(!device.firmware.lap);
        assert(device.published.strings.at("FuncMode") == "Standard");
        assert(device.published.strings.at("PerfMode") == "Balance");
        assert(device.published.numbers.at("stpmode") == 0);
        assert(device.published.numbers.at("lapmode") == 0);

        device.firmware.lap = true;
        device.disableLapMode = true;
        assert(device.updateDYTC());
        assert(!device.firmware.lap);
        assert(device.published.numbers.at("lapmode") == 0);

        device.firmware.otherActive |= BIT(4);
        device.disableSTPMode = true;
        assert(device.updateDYTC());
        assert((device.firmware.otherActive & BIT(4)) == 0);
        assert(device.published.numbers.at("stpmode") == 0);

        device.DYTCCap = 0x803;
        device.firmware.commands.clear();
        assert(device.restoreThermalOnWake());

        for (unsigned raw : device.firmware.commands)
            assert(((raw >> 12) & 15) != 4);

        device.DYTCCap = 0;
        assert(!device.restoreThermalOnWake());
    } else if (test == "stp-precedes-lap") {
        device.DYTCCap = 0x2013;
        device.firmware.fieldsAvailable = false;
        device.activeThermalProfile = 3;
        DYTC_RESULT result{};
        // T490 XYTC gives STP priority over CQL, including when PSC is active.
        for (unsigned raw : {0x0013f401U, 0x2013f401U}) {
            result.raw = raw;
            assert(device.parseDYTC(result));
            assert(device.published.strings.at("FuncMode") == "Skin");
            assert(device.published.strings.at("PerfMode") == "Performance (Reduced as thermal protection active)");
            assert(device.published.numbers.at("lapmode") == 1);
            assert(device.published.numbers.at("stpmode") == 1);
        }

        assert(device.firmware.commands.empty());
    } else if (test == "get-diagnostics") {
        device.DYTCCap = 0x2013;
        DYTC_RESULT result{};
        assert(device.DYTCCommand(dytc_get_cmd, &result));
        const unsigned raw = result.raw;
        assert(device.lastGet.numbers.at("CommandRaw") == DYTC_CMD_GET);
        assert(device.lastGet.numbers.at("ResultRaw") == raw);
        assert(device.lastGet.numbers.at("ResultValid") == 1);
        assert(device.lastGet.numbers.at("UptimeMS") == 1234);
        assert(device.DYTCCommand(dytc_set_cmd, &result, 13, 7, true));
        assert(device.lastGet.numbers.at("ResultRaw") == raw);
        device.firmware.transportFailure = true;
        assert(!device.DYTCCommand(dytc_get_cmd, &result));
        assert(device.lastGet.numbers.at("ResultValid") == 0);
        assert(device.lastGet.numbers.at("ResultRaw") == 0);
        replayUptime = 0x100000000ULL * 1000000;
        assert(device.DYTCCommand(dytc_get_cmd, &result));
        assert(device.lastGet.numbers.at("UptimeMS") == 0x100000000ULL);
    } else if (test == "captured-readbacks") {
        struct Capture {
            unsigned revision, capabilities, raw;
            const char *expected;
        };

        const Capture captures[] = {
            {4, 0x2d13, 0x08012b01, "Performance"},
            {5, 0x7913, 0x0003f101, "Balance"},
            {5, 0x7913, 0x0803f101, "Unavailable while lap mode masks the thermal profile"},
            {5, 0x7913, 0x4003fe01, "Unavailable while custom mode masks the thermal profile"},
            {5, 0x7913, 0x4803fe01, "Unavailable while custom mode masks the thermal profile"},
            {5, 0x7913, 0x4001fe01, "Unavailable while custom mode masks the thermal profile"},
            {5, 0x7913, 0x0001f001, "Balance"},
            {5, 0x7913, 0x08012b01, "Performance"},
            {5, 0x2013, 0x20017d01, "Performance"},
            {5, 0x2013, 0x20015d01, "Balance"},
            {5, 0x2013, 0x0001f001, "Balance"},
            {5, 0x2013, 0x0001f101, "Balance"},
            {5, 0x2013, 0x0011f401, "Balance"},
        };

        device.firmware.fieldsAvailable = false;

        for (const auto &capture : captures) {
            device.DYTCRevision = capture.revision;
            device.DYTCCap = capture.capabilities;
            DYTC_RESULT result;
            result.raw = capture.raw;
            assert(device.parseDYTC(result));
            assert(device.published.strings.at("PerfMode") == capture.expected);
        }

        assert(device.firmware.commands.empty());
    } else if (test == "mutation-diagnostics") {
        device.DYTCCap = 0x2013;
        device.firmware.lap = false;
        assert(device.setThermalProfile(1));
        assert(device.lastMutation.numbers.at("CommandRaw") == 0x13d001);
        assert(device.lastMutation.numbers.at("FirmwareStatus") == 1);
        assert(device.lastMutation.numbers.at("FirmwareSuccess") == 1);
        device.firmware.transportFailure = true;
        assert(!device.setThermalProfile(3));
        assert(device.lastMutation.numbers.at("CommandRaw") == 0x17d001);
        assert(device.lastMutation.numbers.at("ResultValid") == 0);
        assert(!device.lastMutation.numbers.count("FirmwareStatus"));
        assert(!device.lastMutation.numbers.count("FirmwareSuccess"));
        device.firmware.rejectPSC = true;
        assert(!device.setThermalProfile(1));
        assert(device.lastMutation.numbers.at("FirmwareStatus") == 6);
        assert(device.lastMutation.numbers.at("FirmwareSuccess") == 0);
        assert(device.updateDYTC());
        assert(device.lastMutation.numbers.at("FirmwareStatus") == 6);
        assert(device.lastMutation.numbers.at("CommandRaw") == 0x13d001);
        DYTC_RESULT result;
        assert(device.DYTCCommand(dytc_reset_cmd, &result));
        assert(device.lastMutation.numbers.at("CommandRaw") == DYTC_CMD_RESET);
    } else if (test == "psc-mode-validation") {
        device.DYTCCap = 0x2013;
        device.firmware.lap = false;

        for (int mode = 0; mode <= 15; ++mode) {
            const bool valid = mode >= 1 && mode <= 8;
            assert(device.setDYTC(13, mode) == valid);
            assert(device.lastMutation.numbers.at("FirmwareStatus") == (valid ? 1U : 10U));
            assert(device.lastMutation.numbers.at("FirmwareSuccess") == (valid ? 1U : 0U));
        }

        assert(device.setThermalProfile(3));
        assert(device.published.strings.at("PerfMode") == "Performance");
    } else if (test == "profile-transition-matrix") {
        struct Machine {
            unsigned revision, capabilities;
            bool lap;
        };

        for (const Machine machine :
             {Machine{5, 0x2013, false}, Machine{5, 0x7913, true}, Machine{4, 0x2d13, false}, Machine{5, 0, false}}) {
            device.firmware = Firmware{};
            device.DYTCRevision = machine.revision;
            device.DYTCCap = machine.capabilities;
            device.firmware.lap = machine.lap;

            for (unsigned from : {1U, 2U, 3U}) {
                for (unsigned to : {1U, 2U, 3U}) {
                    const auto before = device.firmware.commands.size();

                    if (!machine.capabilities || machine.revision < 5) {
                        assert(!device.setThermalProfile(to));
                        assert(device.firmware.commands.size() == before);
                        continue;
                    }

                    assert(device.setThermalProfile(from));
                    assert(device.setThermalProfile(to));
                    assert(device.published.strings.at("PerfMode") == (to == 1   ? "Quiet"
                                                                       : to == 2 ? "Balance"
                                                                       : machine.lap
                                                                           ? "Performance (Reduced as lapmode active)"
                                                                           : "Performance"));
                    assert(device.firmware.lap == machine.lap && device.firmware.resets == 0);
                }
            }
        }
    } else if (test == "x1-profiles") {
        device.firmware.otherActive |= BIT(4);

        for (unsigned profile : {1U, 3U, 2U}) {
            assert(device.setThermalProfile(profile));
            assert(device.published.strings["PerfMode"] ==
                   (profile == 1   ? "Quiet"
                    : profile == 2 ? "Balance"
                                   : "Performance (Reduced as thermal protection active)"));
            assert(device.published.strings.at("FuncMode") == "Skin");
            assert(device.firmware.lap && device.firmware.resets == 0 && (device.firmware.otherActive & BIT(4)));
        }

        for (unsigned raw : device.firmware.commands)
            if ((raw & 0x1ff) == 1)
                assert(((raw >> 12) & 15) == 11);
    } else if (test == "capability-recovery") {
        device.firmware.rejectPSC = true;
        assert(!device.setDYTC(13, 3));
        assert(device.DYTCCap == 0x7913 && !device.disabled);
        assert(device.updateDYTC());
        assert(device.setThermalProfile(1));
    } else if (test == "balanced-no-reset") {
        device.firmware.lap = false;
        device.firmware.mmc = true;
        device.firmware.mmcMode = 3;
        assert(device.setDYTC(11, 15));
        assert(device.firmware.resets == 0 && !device.firmware.mmc);
        assert(device.published.strings["PerfMode"] == "Balance");
    } else if (test == "masked-readback") {
        device.firmware.mmc = true;
        device.firmware.mmcMode = 3;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.lastReadback.numbers.at("ValueValid") == 1);
        assert(device.lastReadback.numbers.at("Value") == 3);
        assert(device.firmware.commands.size() == 1 && device.firmware.commands[0] == 2);
        device.firmware.fieldsAvailable = false;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.lastReadback.strings.at("Field") == "SMMC");
        assert(device.lastReadback.numbers.at("ValueValid") == 0);
        assert(device.lastReadback.numbers.count("RootStatus"));
        assert(device.lastReadback.numbers.count("ParentStatus"));
        assert(!device.lastReadback.numbers.count("Value"));
        device.firmware.fieldsAvailable = true;
        device.firmware.mmcMode = 0x1000;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Unavailable while lap mode masks the thermal profile");
    } else if (test == "t490-profiles") {
        device.DYTCCap = 0x2013;
        device.firmware.lap = false;

        for (unsigned profile : {1U, 2U, 3U}) {
            assert(device.setThermalProfile(profile));
            assert(device.firmware.pscMode == (profile == 1 ? 3U : profile == 2 ? 5U : 7U));
        }

        device.firmware.lap = true;
        assert(device.setThermalProfile(1));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.firmware.lap && !device.firmware.resets);
        device.firmware.psc = false;
        assert(device.setThermalProfile(3));
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.published.strings["ReadbackSource"] == "ACPI SPSC");
        device.firmware.fieldsAvailable = false;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        assert(device.setThermalProfile(1));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        assert(device.setThermalProfile(2));
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        assert(device.setThermalProfile(3));
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        device.activeThermalProfile = 0;
        device.firmware.psc = true;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["ReadbackSource"] == "Platform default profile");
        device.firmware.psc = false;
        DYTC_RESULT captured{};
        captured.raw = 0x0001f101;
        assert(device.parseDYTC(captured));
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["ReadbackSource"] == "DYTC function status");
        device.activeThermalProfile = 3;
        captured.raw = 0x0011f401;
        assert(device.parseDYTC(captured));
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as thermal protection active)");
        assert(device.published.strings["FuncMode"] == "Skin");
        assert(device.published.numbers["stpmode"] == 1);
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        device.activeThermalProfile = 0;
        assert(device.parseDYTC(captured));
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["ReadbackSource"] == "Platform default profile");
        device.firmware.fieldsAvailable = true;
        device.DYTCRevision = 9;

        for (unsigned profile : {1U, 2U, 3U}) {
            assert(device.setThermalProfile(profile));
            assert(device.firmware.pscMode == (profile == 1 ? 1U : profile == 2 ? 3U : 4U));
        }

        device.firmware.fieldsAvailable = false;
        device.firmware.lap = true;
        assert(device.setThermalProfile(1));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        assert(device.setThermalProfile(3));
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.published.strings["ReadbackSource"] == "Configured profile");
        device.firmware.fieldsAvailable = true;
    } else if (test == "transport-recovery") {
        device.firmware.transportFailure = true;
        assert(!device.updateDYTC());
        assert(device.DYTCCap == 0x7913 && !device.disabled);
        assert(device.updateDYTC());
    } else if (test == "invalid-input") {
        assert(!device.setThermalProfile(0) && !device.setThermalProfile(4));
        assert(!device.setDYTC(11, 16) && !device.setDYTC(11, -1));
        assert(!device.setDYTC(16, 3) && !device.setDYTC(-1, 3));
        assert(device.firmware.commands.empty());
    } else if (test == "x1-csc-with-lap") {
        device.firmware.csc = true;
        device.firmware.mmc = true;
        device.firmware.mmcMode = 3;
        device.firmware.fieldsAvailable = false;
        UInt32 captured = 0;
        assert(device.firmware.command(2, &captured) == kIOReturnSuccess);
        assert(captured == 0x4803fe01);
        assert(device.setThermalProfile(3));
        assert(device.lastMutation.numbers.at("FirmwareStatus") == 1);
        assert(device.lastMutation.numbers.at("FirmwareSuccess") == 1);
        assert(device.published.strings.at("PerfMode") ==
               (device.firmware.lap ? "Performance (Reduced as lapmode active)" : "Performance"));
        assert(device.firmware.csc && device.firmware.lap && !device.firmware.resets);
        assert(device.setThermalProfile(1));
        assert(device.published.strings.at("PerfMode") == "Quiet");
        assert(device.setThermalProfile(2));
        assert(device.published.strings.at("PerfMode") == "Balance");
    } else if (test == "x1-csc-cold-boot-without-fields") {
        device.firmware.fieldsAvailable = false;
        device.firmware.csc = true;
        device.firmware.lap = false;
        device.firmware.mmc = false;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["FuncMode"] == "Custom");
        assert(device.setThermalProfile(3));
        assert(device.published.strings["PerfMode"] == "Performance");
        assert(device.published.strings["FuncMode"] == "Custom");
        assert(device.setThermalProfile(1));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.published.strings["FuncMode"] == "Custom");
        assert(device.setThermalProfile(2));
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["FuncMode"] == "Custom");
    } else if (test == "csc-balance") {
        device.firmware.lap = false;
        device.firmware.mmc = false;
        device.firmware.csc = true;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["ReadbackSource"] == "ACPI SMMC");
    } else if (test == "csc-captured-quiet") {
        device.firmware.mmcMode = 3;
        DYTC_RESULT captured;
        captured.raw = 0x4803fe01;
        assert(device.parseDYTC(captured));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.published.strings["ReadbackSource"] == "ACPI SMMC");
        device.firmware.fieldsAvailable = false;
        assert(device.parseDYTC(captured));
        assert(device.published.strings["PerfMode"] == "Unavailable while custom mode masks the thermal profile");
    } else if (test == "masked-request-not-readback") {
        device.firmware.fieldsAvailable = false;

        for (unsigned requested : {3U, 1U, 3U}) {
            assert(device.setThermalProfile(requested));
            assert(device.published.strings["PerfMode"] ==
                   (requested == 1 ? "Quiet" : "Performance (Reduced as lapmode active)"));
            assert(device.published.strings["ReadbackSource"] != "Driver cached profile");
            // Firmware cannot report the masked MMC mode, so the published mode names its source.
            assert(device.published.strings["ReadbackSource"] == "Configured profile");
        }
    } else if (test == "x1-cold-boot-and-switch-without-fields") {
        device.firmware.fieldsAvailable = false;
        device.firmware.lap = true;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.published.strings["FuncMode"] == "Lap");
        assert(device.published.numbers["lapmode"] == 1);
        assert(device.setThermalProfile(3));
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.firmware.lap);
        assert(device.setThermalProfile(1));
        assert(device.published.strings["PerfMode"] == "Quiet");
        assert(device.firmware.lap);
        assert(device.setThermalProfile(2));
        assert(device.published.strings["PerfMode"] == "Balance");
        assert(device.firmware.lap);
    } else if (test == "mmc-get-lapmode") {
        device.DYTCRevision = 6;
        device.mmcGetCap = true;
        device.firmware.mmc = true;
        device.firmware.mmcMode = 2;
        device.firmware.fieldsAvailable = false;
        assert(device.updateDYTC());
        assert(device.published.strings["PerfMode"] == "Performance (Reduced as lapmode active)");
        assert(device.published.strings["ReadbackSource"] == "DYTC MMC_GET");
    } else if (test == "rev4-readonly") {
        // Unprobed DYTC rev 4 fails closed until initDYTC probes firmware support.
        device.DYTCRevision = 4;
        device.DYTCCap = 0x2d13;
        device.firmware.commands.clear();
        assert(!device.supportsThermalProfiles());
        assert(!device.supportsMMCThermal());

        for (unsigned profile : {1U, 2U, 3U}) {
            assert(!device.setThermalProfile(profile));
        }

        assert(device.firmware.commands.empty());
    } else if (test == "rev4-dptf-blocked") {
        // Legacy DYTC rev 4 without FCAP: inactive DPTF blocks writes before any SET.
        ReYogaVPC x1;
        x1.firmware.dytcQueryRev = 4;
        x1.firmware.fcapSupported = false;
        x1.firmware.lap = false;
        x1.firmware.dptePresent = true;
        x1.firmware.dpteValue = 0;
        x1.initDYTC();
        assert(x1.dytcThermalState == ReYogaControl::CapabilityState::firmwareBlocked);
        assert(!x1.supportsThermalProfiles());

        for (unsigned raw : x1.firmware.commands)
            assert((raw & 0x1ff) != DYTC_CMD_SET);
        // When DPTE is absent, probe SET(MMC, BALANCE, false) hits 0x06 and blocks cleanly.
        ReYogaVPC x1NoDPTE;
        x1NoDPTE.firmware.dytcQueryRev = 4;
        x1NoDPTE.firmware.fcapSupported = false;
        x1NoDPTE.firmware.lap = false;
        x1NoDPTE.firmware.rejectAllMMC = true;
        x1NoDPTE.initDYTC();
        assert(x1NoDPTE.dytcThermalState == ReYogaControl::CapabilityState::firmwareBlocked);
        assert(!x1NoDPTE.supportsThermalProfiles());
        assert(x1NoDPTE.published.strings.at("ThermalCapabilityState") == "firmware_blocked");
        const auto before = x1NoDPTE.firmware.commands.size();
        assert(!x1NoDPTE.setThermalProfile(3));
        assert(x1NoDPTE.firmware.commands.size() == before);
    } else if (test == "rev4-ideapad-writable") {
        // IdeaPad 3/5: DYTC rev 4.0 without FCAP or DPTF dependency, accepting standard MMC.
        ReYogaVPC idea;
        idea.firmware.dytcQueryRev = 4;
        idea.firmware.fcapSupported = false;
        idea.firmware.lap = false;
        idea.firmware.fieldsAvailable = false;
        idea.initDYTC();
        assert(idea.dytcThermalState == ReYogaControl::CapabilityState::readWrite);
        assert(idea.supportsThermalProfiles());
        assert(idea.supportsMMCThermal());
        assert(idea.setThermalProfile(3));
        assert(idea.published.strings.at("PerfMode") == "Performance");
        assert(idea.setThermalProfile(1));
        assert(idea.published.strings.at("PerfMode") == "Quiet");
        assert(idea.setThermalProfile(2));
        assert(idea.published.strings.at("PerfMode") == "Balance");
    } else if (test == "rev4-runtime-demotion") {
        // A mode-specific rejection must not disable other previously discovered profiles.
        ReYogaVPC dev;
        dev.firmware.dytcQueryRev = 4;
        dev.firmware.fcapSupported = false;
        dev.firmware.lap = false;
        dev.initDYTC();
        assert(dev.supportsThermalProfiles());
        dev.firmware.rejectInvalidMMC = true;
        assert(!dev.setThermalProfile(3));
        assert(dev.dytcThermalState == ReYogaControl::CapabilityState::readWrite);
        assert(dev.supportsThermalProfiles());
        dev.firmware.rejectInvalidMMC = false;
        assert(dev.setThermalProfile(2));
        assert(dev.setThermalProfile(1));
        dev.firmware.rejectedFunction = DYTC_FUNCTION_MMC;
        assert(!dev.setThermalProfile(3));
        assert(dev.dytcThermalState == ReYogaControl::CapabilityState::firmwareBlocked);
        assert(!dev.supportsThermalProfiles());
    } else if (test == "x1-tablet-fcap-dptf-rejection") {
        // X1 Tablet Gen 3 captured BIOS 1.51: rev 4.2, FCAP 0x3c15.
        // Its DYTC SET path returns 0x06 when DPTE is absent/clear, despite FCAP.
        ReYogaVPC tablet;
        tablet.firmware.dytcQueryRev = 4;
        tablet.firmware.dytcQuerySubrev = 2;
        tablet.firmware.fcapBitmap = 0x3c15;
        tablet.firmware.lap = false;
        tablet.firmware.dptePresent = true;
        tablet.firmware.dpteValue = 0;
        tablet.firmware.rejectAllMMC = true;
        tablet.firmware.mmcLegacyQuietOnly = true;
        tablet.initDYTC();
        assert(tablet.dytcHasFCAP && tablet.supportsThermalProfiles());
        assert(!tablet.setThermalProfile(1));
        assert(tablet.activeThermalProfile == 2 && !tablet.firmware.mmc);
        assert(tablet.dytcThermalState == ReYogaControl::CapabilityState::firmwareBlocked);
        assert(!tablet.supportsThermalProfiles());
        assert(tablet.published.strings.at("ThermalCapabilityState") == "firmware_blocked");
        const auto rejectedCommands = tablet.firmware.commands.size();
        assert(!tablet.setThermalProfile(3));
        assert(tablet.firmware.commands.size() == rejectedCommands);
        assert(tablet.updateDYTC());
        assert(tablet.published.strings.at("ThermalCapabilityState") == "firmware_blocked");
        tablet.firmware.commands.clear();
        assert(tablet.restoreThermalOnWake());

        for (unsigned command : tablet.firmware.commands)
            assert((command & 0x1ff) != DYTC_CMD_SET);

        // Missing dependency evidence cannot clear the recorded rejection.
        tablet.firmware.dptePresent = false;
        assert(tablet.updateDYTC());
        assert(!tablet.supportsThermalProfiles());
        tablet.firmware.dptePresent = true;

        // Polling may recover only after firmware reports its DPTF dependency ready.
        tablet.firmware.dpteValue = 1;
        tablet.firmware.rejectAllMMC = false;
        tablet.firmware.commands.clear();
        assert(tablet.updateDYTC());
        assert(tablet.supportsThermalProfiles());

        for (unsigned command : tablet.firmware.commands)
            assert((command & 0x1ff) != DYTC_CMD_SET);
        assert(tablet.setThermalProfile(1));
        assert(tablet.mmcQuietMode == 1);

        // A new driver instance is independent of the formerly blocked one.
        ReYogaVPC ready;
        ready.firmware.dytcQueryRev = 4;
        ready.firmware.dytcQuerySubrev = 2;
        ready.firmware.fcapBitmap = 0x3c15;
        ready.firmware.lap = false;
        ready.firmware.mmcLegacyQuietOnly = true;
        ready.initDYTC();
        ready.firmware.rejectInvalidMMC = true;
        assert(!ready.setThermalProfile(3));
        assert(ready.supportsThermalProfiles());
        ready.firmware.rejectInvalidMMC = false;
        ready.firmware.transportFailure = true;
        assert(!ready.setThermalProfile(3));
        assert(ready.supportsThermalProfiles());

        for (unsigned profile : {1U, 3U, 2U})
            assert(ready.setThermalProfile(profile));
    } else if (test == "fcap-dependency-recovery-matrix") {
        // Protocol regressions across MMC/PSC revisions, not model compatibility claims.
        for (unsigned revision : {4U, 5U, 6U, 9U}) {
            for (unsigned function : {11U, 13U}) {
                ReYogaVPC controller;
                controller.firmware.dytcQueryRev = revision;
                controller.firmware.fcapBitmap = BIT(0) | BIT(function);
                controller.firmware.lap = false;
                controller.firmware.dptePresent = true;
                controller.firmware.dpteValue = 0;
                controller.initDYTC();
                assert(controller.supportsThermalProfiles());
                controller.firmware.rejectAllMMC = controller.firmware.rejectPSC = true;
                assert(!controller.setThermalProfile(3));
                assert(!controller.supportsThermalProfiles());
                assert(controller.updateDYTC());
                assert(!controller.supportsThermalProfiles());
                controller.firmware.dpteValue = 1;
                controller.firmware.rejectAllMMC = controller.firmware.rejectPSC = false;
                controller.firmware.commands.clear();
                assert(controller.updateDYTC());
                assert(controller.supportsThermalProfiles());

                for (unsigned command : controller.firmware.commands)
                    assert((command & 0x1ff) != DYTC_CMD_SET);
                assert(controller.setThermalProfile(3));
                assert(controller.activeThermalProfile == 3);
            }
        }
    } else if (test == "rev4-mmc-quiet-mode1") {
        // Rev 4.x firmware encoding Quiet as 0x01 instead of 0x03 retries cleanly and locks mmcQuietMode.
        ReYogaVPC legacy;
        legacy.firmware.dytcQueryRev = 4;
        legacy.firmware.fcapSupported = false;
        legacy.firmware.lap = false;
        legacy.firmware.mmcLegacyQuietOnly = true;
        legacy.firmware.fieldsAvailable = false;
        legacy.initDYTC();
        assert(legacy.supportsThermalProfiles());
        assert(legacy.setThermalProfile(1));
        assert(legacy.mmcQuietMode == 1);
        assert(legacy.published.strings.at("PerfMode") == "Quiet");
        assert(legacy.setThermalProfile(3));
        assert(legacy.published.strings.at("PerfMode") == "Performance");
        assert(legacy.setThermalProfile(1));
        assert(legacy.published.strings.at("PerfMode") == "Quiet");
    } else if (test == "t480-rev42-quiet") {
        // Supplied T480 BIOS 1.51 DSDT: DYTC MMC accepts enabled modes 1/2 and disabled mode 15.
        // https://github.com/user-attachments/files/36765205/ReYoga-diagnostics.zip
        ReYogaVPC t480;
        t480.firmware.dytcQueryRev = 4;
        t480.firmware.dytcQuerySubrev = 2;
        t480.firmware.fcapSupported = true;
        t480.firmware.fcapBitmap = 0x2d13;
        t480.firmware.lap = false;
        t480.firmware.mmcLegacyQuietOnly = true;
        t480.initDYTC();
        assert(t480.supportsThermalProfiles());
        assert(t480.DYTCCap == 0x2d13);

        DYTC_RESULT rejected{};
        assert(!t480.DYTCCommand(dytc_set_cmd, &rejected, DYTC_FUNCTION_MMC, DYTC_MODE_QUIET));
        assert(rejected.raw == 0x0a);

        bool firstQuiet = true;
        const unsigned profiles[] = {1, 3, 1, 2, 1};

        for (unsigned profile : profiles) {
            t480.firmware.commands.clear();
            assert(t480.setThermalProfile(profile));
            assert(t480.activeThermalProfile == profile);
            assert(t480.published.strings.at("PerfMode") == (profile == 1   ? "Quiet"
                                                             : profile == 3 ? "Performance"
                                                                            : "Balance"));
            assert(t480.mmcQuietMode == 1);
            assert(t480.firmware.mmcMode == (profile == 1 ? 1 : profile == 3 ? 2 : 0));
            assert(t480.firmware.resets == 0);

            std::vector<unsigned> mutations;

            for (unsigned command : t480.firmware.commands) {
                if ((command & 0x1ff) == DYTC_CMD_SET) {
                    assert(((command >> 12) & 15) == DYTC_FUNCTION_MMC);
                    mutations.push_back(command);
                }
            }

            if (profile == 1) {
                const std::vector<unsigned> expected =
                    firstQuiet ? std::vector<unsigned>{0x13b001, 0x11b001} : std::vector<unsigned>{0x11b001};
                assert(mutations == expected);
                firstQuiet = false;
            } else
                assert(mutations == std::vector<unsigned>{profile == 3 ? 0x12b001U : 0x0fb001U});
        }

        t480.firmware.lap = true;
        assert(t480.updateDYTC());
        assert(t480.activeThermalProfile == 1);
        t480.firmware.lap = false;
        assert(t480.updateDYTC());
        assert(t480.published.strings.at("PerfMode") == "Quiet");
    } else if (test == "rev4-quiet-readback-rejected") {
        // Quiet 0x03 was accepted and only its readback failed; 0x01 must not be written over it.
        ReYogaVPC dev;
        dev.firmware.dytcQueryRev = 4;
        dev.firmware.fcapBitmap = 0x2d13;
        dev.firmware.lap = false;
        dev.initDYTC();
        dev.firmware.getStatus = DYTC_MODE_INVALID;
        dev.firmware.commands.clear();
        assert(!dev.setThermalProfile(1));
        assert(dev.firmware.commands == (std::vector<unsigned>{0x13b001, DYTC_CMD_GET}));
        assert(dev.firmware.mmcMode == DYTC_MODE_QUIET && dev.mmcQuietMode == DYTC_MODE_QUIET);
        assert(dev.supportsThermalProfiles());
        dev.firmware.getStatus = 1;
        assert(dev.setThermalProfile(1) && dev.published.strings.at("PerfMode") == "Quiet");
        // A firmware that rejects the 0x03 SET itself still falls back, whatever an earlier readback said.
        dev.firmware.mmcLegacyQuietOnly = true;
        assert(dev.setThermalProfile(1) && dev.mmcQuietMode == 1);
    } else if (test == "amt-psc-toggle") {
        device.DYTCCap = 0xa013;
        device.firmware.lap = false;
        assert(device.setThermalProfile(2));
        assert(device.firmware.amt && device.firmware.amtMode == 1);
        assert(device.published.strings.at("PerfMode") == "Balance");
        assert(device.setThermalProfile(1));
        assert(!device.firmware.amt && device.firmware.amtMode == 15);
        assert(device.published.strings.at("PerfMode") == "Quiet");
        assert(device.setThermalProfile(3));
        assert(!device.firmware.amt && device.firmware.amtMode == 15);
        assert(device.published.strings.at("PerfMode") == "Performance");
    } else if (test == "amt-readback") {
        device.DYTCCap = 0xa013;
        device.firmware.lap = false;
        device.firmware.amtReportsFunction = true;
        assert(device.setThermalProfile(2));
        assert(device.firmware.amt);
        assert(device.updateDYTC());
        assert(device.activeThermalProfile == 2);
        assert(device.published.strings.at("FuncMode") == "Auto");
        assert(device.published.strings.at("PerfMode") == "Balance");
    } else if (test == "t14g1-profiles") {
        // ThinkPad T14 Gen 1 (Intel, 20S0/20S1, BIOS N2XET44W): DYTC rev 6.0, FCAP=0x7813, MMC_GET.
        ReYogaVPC t14;
        t14.firmware.dytcQueryRev = 6;
        t14.firmware.fcapSupported = true;
        t14.firmware.fcapBitmap = 0x7813;
        t14.firmware.lap = false;
        t14.firmware.mmc = false;
        t14.initDYTC();
        assert(t14.DYTCRevision == 6 && t14.DYTCCap == 0x7813 && t14.mmcGetCap);
        assert(t14.dytcThermalState == ReYogaControl::CapabilityState::readWrite);
        assert(t14.supportsThermalProfiles() && t14.supportsMMCThermal());
        assert(t14.setThermalProfile(1) && t14.published.strings.at("PerfMode") == "Quiet");
        assert(t14.setThermalProfile(3) && t14.published.strings.at("PerfMode") == "Performance");
        t14.firmware.lap = true;
        assert(t14.updateDYTC());
        assert(t14.published.strings.at("ReadbackSource") == "DYTC MMC_GET");
        assert(t14.published.strings.at("FuncMode") == "Lap");
        assert(t14.published.strings.at("PerfMode") == "Performance (Reduced as lapmode active)");
    } else if (test == "rev4-cql-recovery") {
        // Rev 4.0 without FCAP booting in CQL stays temporarily_unavailable and re-probes once CQL clears.
        ReYogaVPC dev;
        dev.firmware.dytcQueryRev = 4;
        dev.firmware.fcapSupported = false;
        dev.firmware.lap = true;
        dev.firmware.fieldsAvailable = false;
        dev.initDYTC();
        assert(dev.dytcThermalState == ReYogaControl::CapabilityState::temporarilyUnavailable);
        assert(!dev.supportsThermalProfiles());
        assert(dev.published.strings.at("ThermalCapabilityState") == "temporarily_unavailable");
        // Still in CQL: updateDYTC keeps temporarily_unavailable.
        assert(dev.updateDYTC());
        assert(dev.dytcThermalState == ReYogaControl::CapabilityState::temporarilyUnavailable);
        // Once CQL clears back to STD, updateDYTC re-probes non-destructively and promotes to read_write.
        dev.firmware.lap = false;
        assert(dev.updateDYTC());
        assert(dev.dytcThermalState == ReYogaControl::CapabilityState::readWrite);
        assert(dev.supportsThermalProfiles());
        assert(dev.published.strings.at("ThermalCapabilityState") == "read_write");
        assert(dev.setThermalProfile(3) && dev.published.strings.at("PerfMode") == "Performance");
    } else

        return 2;
    puts("PASS production DYTC replay");
}
