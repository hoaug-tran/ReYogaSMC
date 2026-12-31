// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaVPC.hpp"
#include "SensorDescriptors.hpp"
#include "../WMI/IdeaWMI.hpp"

static_assert(LegionFan::kECPoints == ReYogaControl::kThinkFanCurveRows,
              "A row-table curve request carries one level per EC fan-table point");

void IdeaVPC::initPlatformControls() {
    fanCurveWatchdog = IOTimerEventSource::timerEventSource(
        this, OSMemberFunctionCast(IOTimerEventSource::Action, this, &IdeaVPC::expireFanCurve));

    if (fanCurveWatchdog && workLoop->addEventSource(fanCurveWatchdog) == kIOReturnSuccess)
        fanCurveWatchdog->enable();
    else
        OSSafeReleaseNULL(fanCurveWatchdog);
}

void IdeaVPC::exitPlatformControls() {
    if (fanCurveWatchdog) {
        fanCurveWatchdog->cancelTimeout();
        fanCurveWatchdog->disable();
        workLoop->removeEventSource(fanCurveWatchdog);
        OSSafeReleaseNULL(fanCurveWatchdog);
    }

    fanCurveBackend = FanCurveBackend::none;
    unmapECFanWindow();
}

const char *IdeaVPC::fanCurveBackendName(FanCurveBackend backend) {
    switch (backend) {
    case FanCurveBackend::otherModeTarget:
        return "WMI Other Mode";
    case FanCurveBackend::firmwareTable:
        return "WMI Fan Table";
    case FanCurveBackend::ecTable:
        return "EC Fan Table";
    case FanCurveBackend::none:
        break;
    }

    return "Unavailable";
}

IdeaVPC::FanCurveBackend IdeaVPC::selectFanCurveBackend(const char **reason) {
    if (safeMode) {
        *reason = "Safe Mode blocks fan control. Disable -reysafe and restart macOS.";

        return FanCurveBackend::none;
    }

    if (!fanCurveWatchdog) {
        *reason = "Watchdog timer unavailable; curve writes disabled until driver restart";

        return FanCurveBackend::none;
    }

    if ((wmig && wmig->supportsFanTarget(0)) || (wmio && wmio->supportsFanTarget(0)))
        return FanCurveBackend::otherModeTarget;

    LegionFan::LevelTable table{};

    if (readFanTable(table))
        return FanCurveBackend::firmwareTable;

    // No reason is set: this firmware has no fan curve interface at all.
    if (!nativeProfile || nativeProfile->ecFanCurveLayout != 1)
        return FanCurveBackend::none;
    int bootArgument = 0;

    if (!nativeProfile->ecFanCurveVerified && !PE_parse_boot_argn("-reyecfan", &bootArgument, sizeof(bootArgument))) {
        *reason = "EC fan table writes are not yet verified on this model; boot with -reyecfan to test them";

        return FanCurveBackend::none;
    }

    if (!mapECFanWindow(reason))
        return FanCurveBackend::none;
    LegionFan::ECCurve curve{};
    const char *cause = nullptr;

    if (!readECCurve(curve, &cause)) {
        AlwaysLog("EC fan table rejected: %s", cause);
        unmapECFanWindow();
        *reason = "EC fan table is locked or not plausible; firmware keeps fan control";

        return FanCurveBackend::none;
    }

    // A pinned table is never the firmware's own, so it is not taken as the base.
    if (!LegionFan::pinnedCurve(curve))
        captureFirmwareTable(curve);

    if (!restoreLeftoverECTable(curve, reason)) {
        unmapECFanWindow();

        return FanCurveBackend::none;
    }

    return FanCurveBackend::ecTable;
}

IdeaVPC::FanCurveBackend IdeaVPC::runningFanBackend() const {
    return fanMinimumActive ? FanCurveBackend::firmwareTable : fanCurveBackend;
}

UInt32 IdeaVPC::currentFanTableMode(bool *known) const {
    UInt32 mode = 0;
    const bool read = wmig && wmig->getThermalMode(&mode);

    if (known)
        *known = read;

    return read ? mode : fanTableMode;
}

bool IdeaVPC::readFanTable(LegionFan::LevelTable &table) {
    if (!wmig || !wmig->hasFanMethod)
        return false;
    // In Extreme, Fan_Get_Table on Legion Gen 10 (83F5, 83RU) returns a fixed table while Fan_Set_Table still
    // writes the EC fields, so there the fields come first.
    const bool fieldsFirst = currentFanTableMode() == kGameZoneThermalModeExtreme;

    if (fieldsFirst && readFanTableFields(table))
        return true;

    // The fixed table must not stand for fields that only failed this once: it would become the base.
    if (fieldsFirst && fanTableHasFields)
        return false;

    return wmig->getFanTable(table) || (!fieldsFirst && readFanTableFields(table));
}

bool IdeaVPC::readFanTableFields(LegionFan::LevelTable &table) {
    LegionFan::LevelTable samples[2]{};

    // Each entry is its own EC read, so two passes catch a table the EC is reloading.
    for (auto &sample : samples) {
        for (unsigned i = 0; i < LegionFan::kTablePoints; ++i) {
            UInt32 level = 0;

            if (!ec || ec->evaluateInteger(LegionFan::kTableFields[i], &level) != kIOReturnSuccess ||
                level > LegionFan::kTableHighestLevel)
                return false;
            sample.level[i] = static_cast<uint16_t>(level);
        }
    }

    if (!LegionFan::sameLevelTable(samples[0], samples[1]))
        return false;
    LegionFan::fillEmptyLevelTable(samples[0]);

    if (!LegionFan::validLevelTable(samples[0]))
        return false;
    table = samples[0];
    fanTableHasFields = true;

    return true;
}

bool IdeaVPC::writeFanTable(const LegionFan::LevelTable &table) {
    LegionFan::LevelTable readback{};

    return wmig && wmig->setFanTable(table) && readFanTable(readback) && LegionFan::sameLevelTable(readback, table);
}

void IdeaVPC::publishFanTable() {
    char text[96];
    size_t length = 0;
    text[0] = '\0';

    auto append = [&](const char *label, const LegionFan::LevelTable &table) {
        for (unsigned i = 0; i < LegionFan::kTablePoints && length < sizeof(text); ++i) {
            const int written =
                snprintf(text + length, sizeof(text) - length, "%s%u", i ? "," : label, table.level[i]);
            length = written > 0 ? length + static_cast<size_t>(written) : sizeof(text);
        }
    };

    append("firmware=", fanTableBase);

    if (fanTableModified)
        append(" written=", fanTableWritten);
    setProperty("FanTableLevels", text);
}

void IdeaVPC::rewriteFanTableAfterModeChange(UInt32 mode) {
    const UInt64 now = ReYogaVPC::uptimeMilliseconds();

    if (mode != fanTableMode) {
        fanTableMode = mode;
        fanTableRewriteDue = now + kFanTableRewriteDelayMS;
        fanTableRewritesLeft = kFanTableRewriteAttempts;

        return;
    }

    if (!fanTableRewritesLeft || now < fanTableRewriteDue)
        return;
    --fanTableRewritesLeft;

    // A running curve renews its table every second, and Extreme runs a table of its own.
    if (runningFanBackend() != FanCurveBackend::firmwareTable || !fanCurveLevel[0] || fanCurveLease.active() ||
        fanCurveRestorePending || mode == kGameZoneThermalModeExtreme) {
        fanTableRewritesLeft = 0;

        return;
    }

    if (commitFanCurve(fanCurveLevel[0])) {
        fanTableRewritesLeft = 0;
    } else if (!fanTableRewritesLeft || !fanCurveLevel[0] || fanCurveRestorePending) {
        // A level still held means the table could not be read; the next sample tries again.
        fanTableRewritesLeft = 0;
        setProperty("ThinkFanStatus", "Firmware did not accept the fan level");
        superviseFanCurve();
    }
}

bool IdeaVPC::restoreLeftoverECTable(const LegionFan::ECCurve &current, const char **reason) {
    const bool pinned = LegionFan::pinnedCurve(current);
    LegionFan::ECCurve firmware{};
    const bool known =
        nativeProfile && LegionFan::firmwareTableAt(nativeProfile->ecFirmwareSpeeds, nativeProfile->ecFirmwareCPUCelsius,
                                                    nativeProfile->ecFirmwareSpeedCount,
                                                    nativeProfile->ecFirmwarePointCounts, current.points, firmware);

    if (!pinned && (!known || !(LegionFan::raisedAbove(current, firmware.speed, firmware.points) ||
                                LegionFan::driverLeftover(current, firmware))))
        return true;
    const char *cause = nullptr;

    if (!known) {
        // No firmware table of this size was recorded, so its thresholds cannot be written back. The
        // pinned thresholds hold the EC on its last point; the firmware table's top speeds there keep
        // the fans cooling until a power mode change loads a firmware table. As in pinCurve, the pass
        // points keep the firmware's lower speeds and the last point the firmware's upper threshold.
        const unsigned count = nativeProfile ? nativeProfile->ecFirmwareSpeedCount : 0;
        LegionFan::ECCurve top = current;

        for (unsigned i = 0; count && i < current.points; ++i) {
            for (unsigned fan = 0; fan < 2; ++fan)
                top.speed[fan][i] =
                    LegionFan::pinnedPointSpeed(i, current.points, nativeProfile->ecFirmwareSpeeds[fan][i],
                                                nativeProfile->ecFirmwareSpeeds[fan][count - 1]);
        }

        if (count && current.points > 0)
            top.upper[current.points - 1] = nativeProfile->ecFirmwareCPUCelsius[0][count - 1];

        const bool written = count && writeECTable(top, &cause);
        AlwaysLog("EC fan table was left pinned at %u points with no firmware table of that size; top speed %s",
                  current.points, written ? "written" : (cause ? cause : "unknown"));
        *reason = written ? kPinnedLeftoverTopSpeedReason : kPinnedLeftoverReason;

        return false;
    }

    // EC RAM keeps a written table across restarts, so a raised, pinned or partly pinned table found
    // here was left by an earlier session. The profile's firmware table becomes the base and is written back.
    firmware.powerMode = current.powerMode;
    ecFactoryCurve = firmware;
    ecFactoryProfile = 0;
    ecWrittenCurve = current;
    ecCurveModified = true;

    if (writeECTable(firmware, &cause)) {
        ecCurveModified = false;
        AlwaysLog("EC fan table was left %s; firmware table restored", pinned ? "pinned" : "modified");
    } else {
        // syncLegionFanCapability arms the watchdog that retries it, once this backend is selected.
        fanCurveRestorePending = true;
        AlwaysLog("EC fan table was left %s; restore failed: %s", pinned ? "pinned" : "modified", cause);
    }

    publishFanCurveTable();

    return true;
}

bool IdeaVPC::mapECFanWindow(const char **reason) {
    if (ecFanWindow)
        return true;
    const OSData *table = vpc ? vpc->getACPITableData("DSDT", 0) : nullptr;

    // The layout's offsets are relative to the ERAX SystemMemory region; a firmware that
    // does not declare it at the profile's base uses a different EC memory map.
    if (!table || !LegionFan::declaresSystemMemoryRegion(static_cast<const uint8_t *>(table->getBytesNoCopy()),
                                                         table->getLength(), "ERAX", nativeProfile->ecRAMBase)) {
        *reason = "Firmware does not declare the expected EC RAM region; fan table writes stay disabled";
        AlwaysLog("EC fan table disabled: DSDT does not declare ERAX at 0x%08x", nativeProfile->ecRAMBase);

        return false;
    }

    // Uncached device memory: every access below reaches the EC, as the firmware's own
    // SystemMemory field accesses do.
    IOMemoryDescriptor *memory =
        IOMemoryDescriptor::withPhysicalAddress(nativeProfile->ecRAMBase, LegionFan::kECWindowBytes, kIODirectionInOut);

    if (memory) {
        ecFanMap = memory->map(kIOMapInhibitCache);
        memory->release();
    }

    if (!ecFanMap) {
        *reason = "EC RAM window could not be mapped";
        AlwaysLog("EC fan table disabled: mapping 0x%x bytes at 0x%08x failed", LegionFan::kECWindowBytes,
                  nativeProfile->ecRAMBase);

        return false;
    }

    ecFanWindow = reinterpret_cast<volatile UInt8 *>(ecFanMap->getVirtualAddress());

    return true;
}

void IdeaVPC::unmapECFanWindow() {
    if (!stoppedAsleep())
        restoreECRamp();
    ecFanWindow = nullptr;
    OSSafeReleaseNULL(ecFanMap);
    publishFanCurveTable();
}

bool IdeaVPC::readECCurve(LegionFan::ECCurve &curve, const char **cause) {
    if (!ecFanWindow) {
        *cause = "EC RAM window is not mapped";

        return false;
    }
    LegionFan::ECCurve samples[2]{};

    // Two passes catch a table the EC is reloading while it is read.
    for (auto &sample : samples) {
        if (ecFanWindow[LegionFan::ECv0::kLockFan] != 0) {
            *cause = "EC fan controller is locked";

            return false;
        }

        sample.powerMode = ecFanWindow[LegionFan::ECv0::kPowerMode] & LegionFan::ECv0::kPowerModeMask;
        sample.points = ecFanWindow[LegionFan::ECv0::kCurveSize];

        for (unsigned i = 0; i < LegionFan::kECPoints; ++i) {
            sample.speed[0][i] = ecFanWindow[LegionFan::ECv0::kFan1Speed + i];
            sample.speed[1][i] = ecFanWindow[LegionFan::ECv0::kFan2Speed + i];
            sample.upper[i] = ecFanWindow[LegionFan::ECv0::kCPUUpper + i];
            sample.lower[i] = ecFanWindow[LegionFan::ECv0::kCPULower + i];
        }
    }

    // Compare every byte read, active or not: the point count is not validated yet.
    bool stable = samples[0].powerMode == samples[1].powerMode && samples[0].points == samples[1].points;

    for (unsigned i = 0; stable && i < LegionFan::kECPoints; ++i)
        stable = samples[0].speed[0][i] == samples[1].speed[0][i] && samples[0].speed[1][i] == samples[1].speed[1][i] &&
                 samples[0].upper[i] == samples[1].upper[i] && samples[0].lower[i] == samples[1].lower[i];

    if (!stable) {
        *cause = "EC fan table changed while it was read";

        return false;
    }

    if (!LegionFan::validFactoryCurve(samples[0])) {
        *cause = "EC fan table is not plausible";

        return false;
    }

    curve = samples[0];

    return true;
}

bool IdeaVPC::writeECTable(const LegionFan::ECCurve &curve, const char **cause) {
    LegionFan::ECCurve current{};

    if (!LegionFan::validFactoryCurve(curve)) {
        *cause = "EC fan table to write is not plausible";

        return false;
    }

    if (!readECCurve(current, cause))
        return false;

    // A mode or point count that changed after the caller read the table may come with a
    // firmware load; nothing is written until the caller has read the new table.
    if (current.powerMode != curve.powerMode || current.points != curve.points) {
        *cause = "EC loaded a different fan table";

        return false;
    }

    // Curve commits repeat while a curve runs; an unchanged table is not touched.
    if (LegionFan::sameTable(current, curve))
        return true;

    namespace EC = LegionFan::ECv0;
    struct Row {
        UInt32 base;
        const uint8_t *values;
    };

    // LegionFanControl writes only the table rows; the EC's point, sensor points and update
    // counters stay the EC's own. Each row is raised from the last point down, then lowered from
    // the first point up, so every row the EC reads stays non-decreasing after each single-byte
    // write, and an interrupted write leaves a table the next read accepts. Speeds go first, so any
    // point the thresholds move the EC to already has its speed. A point's upper threshold rises
    // before its lower one and falls after it, so the lower one never passes it.
    auto moveRows = [&](const Row (&rows)[2]) {
        for (unsigned i = curve.points; i-- > 0;) {
            for (const Row &row : rows) {
                if (ecFanWindow[row.base + i] < row.values[i])
                    ecFanWindow[row.base + i] = row.values[i];
            }
        }

        for (unsigned i = 0; i < curve.points; ++i) {
            for (unsigned r = 2; r-- > 0;) {
                if (ecFanWindow[rows[r].base + i] > rows[r].values[i])
                    ecFanWindow[rows[r].base + i] = rows[r].values[i];
            }
        }
    };

    const Row speeds[2] = {{EC::kFan1Speed, curve.speed[0]}, {EC::kFan2Speed, curve.speed[1]}};
    const Row thresholds[2] = {{EC::kCPUUpper, curve.upper}, {EC::kCPULower, curve.lower}};
    moveRows(speeds);
    moveRows(thresholds);

    LegionFan::ECCurve readback{};

    if (!readECCurve(readback, cause))
        return false;

    if (readback.powerMode != curve.powerMode || !LegionFan::sameTable(readback, curve)) {
        *cause = "EC fan table readback differs from the write";

        return false;
    }

    return true;
}

// Diagnostics text for an EC fan table: power mode, point count, per-fan speeds in 100 RPM and
// the CPU thresholds in degrees Celsius.
static void formatECCurve(const LegionFan::ECCurve &table, char (&text)[256]) {
    static const char *const labels[4] = {" fan1=%u", " fan2=%u", " cpuUpper=%u", " cpuLower=%u"};
    const uint8_t *const rows[4] = {table.speed[0], table.speed[1], table.upper, table.lower};
    const unsigned points = table.points < LegionFan::kECPoints ? table.points : LegionFan::kECPoints;
    size_t length = 0;
    text[0] = '\0';

    auto append = [&](const char *format, unsigned value) {
        if (length >= sizeof(text))
            return;
        const int written = snprintf(text + length, sizeof(text) - length, format, value);
        length = written > 0 ? length + static_cast<size_t>(written) : sizeof(text);
    };

    append("mode=%u", table.powerMode);
    append(" points=%u", table.points);

    for (unsigned row = 0; row < 4; ++row) {
        for (unsigned i = 0; i < points; ++i)
            append(i ? ",%u" : labels[row], rows[row][i]);
    }
}

void IdeaVPC::recordFirmwareTable(const LegionFan::ECCurve &table) {
    static constexpr unsigned kRecordedModes = 4;

    if (table.powerMode >= kRecordedModes)
        return;
    char key[32];
    char text[256];
    snprintf(key, sizeof(key), "FanCurveFirmwareTableMode%u", table.powerMode);
    formatECCurve(table, text);
    setProperty(key, text);
}

void IdeaVPC::publishFanCurveTable() {
    if (fanCurveBackend != FanCurveBackend::ecTable || !ecFanWindow) {
        removeProperty("FanCurveFirmwareTable");
        removeProperty("FanCurveRowTable");
        removeProperty("FanCurveFirmwarePoints");
        removeProperty("FanCurveFirmwareProfile");

        return;
    }

    // Diagnostics: the firmware table the curve levels are derived from, as the EC loaded it.
    char text[256];
    formatECCurve(ecFactoryCurve, text);
    setProperty("FanCurveFirmwareTable", text);
    setProperty("FanCurveRowTable", true);

    // The firmware curve as entry temperature and level pairs, for the app to offer it as a curve
    // and to place row-table levels on the EC's own temperature points.
    LegionFan::FirmwarePoint points[LegionFan::kECPoints];
    const unsigned count = LegionFan::firmwarePoints(ecFactoryCurve, points);
    auto pairs = count && ecFactoryProfile ? OSArray::withCapacity(count * 2) : nullptr;

    if (!pairs) {
        removeProperty("FanCurveFirmwarePoints");
        removeProperty("FanCurveFirmwareProfile");

        return;
    }

    for (unsigned i = 0; i < count; ++i) {
        const UInt32 values[2] = {points[i].entryCelsius, points[i].level};

        for (const UInt32 value : values) {
            auto number = OSNumber::withNumber(value, 32);

            if (number != nullptr) {
                pairs->setObject(number);
                number->release();
            }
        }
    }

    if (pairs->getCount() == count * 2) {
        setProperty("FanCurveFirmwarePoints", pairs);
        setProperty("FanCurveFirmwareProfile", ecFactoryProfile, 32);
    } else {
        removeProperty("FanCurveFirmwarePoints");
        removeProperty("FanCurveFirmwareProfile");
    }

    pairs->release();
}

void IdeaVPC::captureFirmwareTable(const LegionFan::ECCurve &table) {
    UInt32 mode = 0;
    ecFactoryCurve = table;
    ecFactoryProfile = wmig && wmig->getThermalMode(&mode) ? mode : 0;
    publishFanCurveTable();
}

void IdeaVPC::publishLiveECTable() {
    char text[256];
    LegionFan::ECCurve live{};
    bool readable = false;

    if (fanCurveBackend != FanCurveBackend::ecTable || !ecFanWindow) {
        text[0] = '\0';
    } else {
        const char *cause = nullptr;
        readable = readECCurve(live, &cause);

        if (readable)
            formatECCurve(live, text);
        else
            snprintf(text, sizeof(text), "unreadable: %s", cause);
    }

    const bool unchanged = !strncmp(text, ecLiveTableText, sizeof(text));

    // Without a driver write the EC holds the firmware's own table. Firmware loads it about a
    // second after a mode change, so a table is taken as the base only once two samples agree.
    // A base whose Smart Fan mode could not be read is taken again once the mode reads back. A
    // pinned table is never the firmware's own.
    if (unchanged && readable && !ecCurveModified && !fanCurveRestorePending && !LegionFan::pinnedCurve(live)) {
        UInt32 mode = 0;
        const bool tableChanged =
            live.powerMode != ecFactoryCurve.powerMode || !LegionFan::sameTable(live, ecFactoryCurve);

        if (tableChanged)
            recordFirmwareTable(live);

        if (tableChanged || (!ecFactoryProfile && wmig && wmig->getThermalMode(&mode)))
            captureFirmwareTable(live);
    }

    if (unchanged)
        return;
    strlcpy(ecLiveTableText, text, sizeof(ecLiveTableText));

    if (text[0])
        setProperty("FanCurveECTable", text);
    else
        removeProperty("FanCurveECTable");
}

void IdeaVPC::publishLiveECState() {
    if (fanCurveBackend != FanCurveBackend::ecTable || !ecFanWindow) {
        if (ecLiveStateText[0]) {
            ecLiveStateText[0] = '\0';
            removeProperty("FanCurveECState");
        }

        return;
    }

    namespace EC = LegionFan::ECv0;
    const volatile UInt8 *const ec = ecFanWindow;
    char text[sizeof(ecLiveStateText)];
    // The ramp bytes of the point the EC runs show whether a selected fan ramp is held.
    const unsigned running = ec[EC::kCurrentPoint];
    const unsigned point = running < LegionFan::kECPoints ? running : 0;
    snprintf(text, sizeof(text),
             "spmo=0x%02x lock=%u point=%u levels=%u/%u/%u target=%u/%u speed=%u/%u rpm=%u/%u "
             "temps=%u/%u/%u counters=%u/%u adapter=0x%02x power=0x%02x thrt=%u tlvl=0x%02x ramp=%u/%u",
             ec[EC::kPowerMode], ec[EC::kLockFan], running, ec[EC::kFanLevels], ec[EC::kFanLevels + 1],
             ec[EC::kFanLevels + 2], ec[EC::kFan1TargetSpeed], ec[EC::kFan2TargetSpeed], ec[EC::kFan1SpeedNow],
             ec[EC::kFan2SpeedNow], static_cast<unsigned>(ec[EC::kFan1RPM] | ec[EC::kFan1RPM + 1] << 8),
             static_cast<unsigned>(ec[EC::kFan2RPM] | ec[EC::kFan2RPM + 1] << 8), ec[EC::kCPUTempInput],
             ec[EC::kGPUTempInput], ec[EC::kICTempInput], ec[EC::kUpdateCounters], ec[EC::kUpdateCounters + 1],
             ec[EC::kAdapterFlags], ec[EC::kPowerFlags], ec[EC::kThrottle], ec[EC::kThermalLevel],
             ec[EC::kFanAccel + point], ec[EC::kFanDecel + point]);

    if (!strncmp(text, ecLiveStateText, sizeof(text)))
        return;
    strlcpy(ecLiveStateText, text, sizeof(ecLiveStateText));
    setProperty("FanCurveECState", text);
}

bool IdeaVPC::commitFanCurve(UInt8 level) {
    // Every return to firmware control commits level 0; the firmware's ramp goes back with its table.
    if (!level)
        restoreECRamp();
    const FanCurveBackend backend = runningFanBackend();
    const bool committed = commitFanCurveTable(level);
    const bool tableBackend = backend == FanCurveBackend::firmwareTable || backend == FanCurveBackend::ecTable;

    // A failed write put the firmware table back, so its ramp goes back too.
    if (level && !committed && !fanCurveLevel[0])
        restoreECRamp();

    // A failed commit leaves firmware control or a pending restore, never full speed. Without its full
    // speed state the table alone is not what was asked for, so the watchdog returns both to firmware.
    if (tableBackend && !syncCurveFullSpeed(committed ? level : 0)) {
        fanCurveRestorePending = true;

        return false;
    }

    if (backend == FanCurveBackend::firmwareTable)
        publishFanTable();

    if (!level && committed && fanCurveReturned())
        fanMinimumActive = false;

    return committed;
}

bool IdeaVPC::syncCurveFullSpeed(UInt8 level) {
    bool gameZoneCooling = false;
    UInt32 mode = 0;
    const bool modeKnown = wmig && wmig->getThermalMode(&mode);
    // Without a known thermal mode a rejection could not be remembered, so full speed is not tried.
    const bool wanted = level == LegionFan::kFullSpeedLevel && modeKnown && fullSpeedAllowedInMode(mode) &&
                        mode != curveFullSpeedRejectedMode && gameZoneFullSpeedRoute(gameZoneCooling);

    if (wanted && curveFullSpeed) {
        bool engaged = false;

        // The EC drops full speed when it leaves the thermal mode that allowed it; an unreadable
        // state is left alone rather than resending the command every commit.
        if (!readFanFullSpeed(engaged) || engaged)
            return true;
        curveFullSpeed = false;
        setProperty(fullFanPrompt, false);
        AlwaysLog("Curve firmware full speed was dropped by firmware in thermal mode %u", mode);
    }

    if (wanted == curveFullSpeed)
        return true;

    // Full speed the user enabled separately stays theirs. Before telemetry has published it, firmware
    // tells whether it already runs.
    if (wanted) {
        bool engaged = false;

        if (getProperty(fullFanPrompt) == kOSBooleanTrue ||
            (!getProperty(fullFanPrompt) && readFanFullSpeed(engaged) && engaged))
            return true;
    }

    // While turning it off fails, curveFullSpeed stays set and every commit retries it. A turn-on
    // without a reply may still have reached firmware, so it is owned like an accepted one.
    if (!applyFanFullSpeed(wanted)) {
        AlwaysLog("Curve firmware full speed %s was not accepted", wanted ? "on" : "off");
        curveFullSpeed = curveFullSpeed || wanted;

        return false;
    }

    if (wanted) {
        bool engaged = false;
        const bool readable = readFanFullSpeed(engaged);

        if (!readable || !engaged) {
            const bool cleared = applyFanFullSpeed(false);

            // A failed read says nothing about the mode, so only repeated ones count as a rejection.
            if (readable || ++curveFullSpeedUnreadable >= kCurveFullSpeedReadAttempts) {
                curveFullSpeedRejectedMode = mode;
                curveFullSpeedUnreadable = 0;
            }
            AlwaysLog("Curve firmware full speed ignored in thermal mode %u; off %s, kept at the table top", mode,
                      cleared ? "sent" : "failed");

            // The table top still holds, so the commit stands; a failed off is reported. Full speed may
            // still run, so the curve keeps owning it and the return to firmware control retries the off.
            if (!cleared)
                curveFullSpeed = true;

            return cleared;
        }
        curveFullSpeedUnreadable = 0;
    } else {
        bool engaged = false;

        // A running curve keeps owning it and sends the off again with its next level; only a return to
        // firmware control waits for the confirmation.
        if (readFanFullSpeed(engaged) && engaged) {
            AlwaysLog("Curve firmware full speed off was accepted but still reads on");

            return level != 0;
        }
    }

    curveFullSpeed = wanted;
    setProperty(fullFanPrompt, wanted);
    AlwaysLog("Curve firmware full speed %s", wanted ? "on" : "off");

    return true;
}

bool IdeaVPC::commitFanCurveTable(UInt8 level) {
    const bool restoring = !level;

    if (fanCurveRestorePending && !restoring)
        return false;

    switch (runningFanBackend()) {
    case FanCurveBackend::otherModeTarget: {
        bool ok = true;

        for (UInt32 fan = 0; fan < 2; ++fan) {
            if (level == fanCurveLevel[fan])
                continue;

            // Fan 2 follows fan 1's level where firmware takes a target for it.
            if (fan && !fanCurveLevel[fan] && !(wmig && wmig->supportsFanTarget(fan)) &&
                !(wmio && wmio->supportsFanTarget(fan)))
                continue;
            // A fan keeps the provider that changed it until firmware control is restored.
            const bool useWMIO = fanCurveLevel[fan] ? fanCurveUsesWMIO[fan] : !(wmig && wmig->supportsFanTarget(fan));
            IdeaWMIGameZone *gameZone = useWMIO ? nullptr : wmig;
            IdeaWMIOtherMode *otherMode = useWMIO ? wmio : nullptr;
            UInt32 target = 0;

            if (level) {
                LenovoFanRange range{};
                const bool hasRange =
                    gameZone ? gameZone->getFanRange(fan, &range) : (otherMode && otherMode->getFanRange(fan, &range));
                target = hasRange ? LegionFan::targetRPM(level, range.minRPM, range.maxRPM, 100) : 0;

                // A second fan without a usable range stays with firmware, as one without a target does.
                if (!target && fan && !fanCurveLevel[fan])
                    continue;

                if (!target) {
                    AlwaysLog("Fan %u has no WMI target range for level %u", fan + 1, level);
                    ok = false;
                    continue;
                }
            }

            fanCurveUsesWMIO[fan] = useWMIO;
            const bool written =
                gameZone ? gameZone->setFanTarget(fan, target) : (otherMode && otherMode->setFanTarget(fan, target));

            // A target without a reply may still have reached firmware, so it is recorded as set and
            // the restore that follows sends 0 again.
            if (written || level)
                fanCurveLevel[fan] = level;

            if (!written) {
                // A pending restore is retried every watchdog period; its first failure was logged.
                if (!fanCurveRestorePending)
                    AlwaysLog("Fan %u WMI target %u RPM was not accepted", fan + 1, target);
                ok = false;
            }
        }

        fanCurveRestorePending = !ok && (fanCurveLevel[0] || fanCurveLevel[1]);

        return ok;
    }
    case FanCurveBackend::firmwareTable: {
        LegionFan::LevelTable current{};

        if (!readFanTable(current)) {
            AlwaysLog("WMI fan table read failed for level %u", level);

            return false;
        }

        // A table that differs from the last write was reloaded by firmware, for example
        // after a thermal-mode change, and becomes the new base. A pending restore may have left a
        // partial write, so there the thermal mode must have changed too.
        bool modeKnown = false;
        const UInt32 mode = currentFanTableMode(&modeKnown);
        const bool foreign = !LegionFan::sameLevelTable(current, fanTableWritten) &&
                             !(fanCurveRestorePending && LegionFan::sameLevelTable(current, fanTableReplaced));

        // Without the mode a table the driver never wrote could be the new mode's own; the restore waits.
        if (fanCurveRestorePending && foreign && !modeKnown && fanTableBaseMode &&
            !LegionFan::sameLevelTable(current, fanTableBase))
            return false;
        const bool reloaded = fanCurveRestorePending ? foreign && mode != fanTableBaseMode &&
                                                           !LegionFan::sameLevelTable(current, fanTableBase)
                                                     : foreign;

        if (!fanTableModified || reloaded) {
            fanTableBase = current;
            fanTableBaseMode = mode;
            fanTableModified = false;
        }

        if (restoring && !fanTableModified) {
            fanCurveLevel[0] = 0;
            fanCurveRestorePending = false;

            return true;
        }

        LegionFan::LevelTable next = fanTableBase;

        if (!restoring && !LegionFan::raiseLevelTable(fanTableBase, level, next)) {
            AlwaysLog("WMI fan table has no entry for level %u", level);

            return false;
        }

        if (!restoring) {
            fanTableReplaced = fanTableModified ? fanTableWritten : fanTableBase;
            fanTableWritten = next;
        }
        fanTableModified = true;

        if (writeFanTable(next)) {
            fanTableModified = !restoring;
            fanCurveLevel[0] = level;
            fanCurveRestorePending = false;

            return true;
        }

        AlwaysLog("WMI fan table write for level %u was not accepted", level);
        fanCurveRestorePending = !writeFanTable(fanTableBase);
        fanTableModified = fanCurveRestorePending;
        fanCurveLevel[0] = 0;

        if (fanCurveRestorePending) {
            AlwaysLog("WMI fan table restore was not accepted");
            LegionFan::LevelTable left{};

            // What the failed writes left there, so a later firmware load can be told apart from it. While
            // it cannot be read, either the last table or the one before it may still be there.
            if (readFanTable(left))
                fanTableWritten = fanTableReplaced = left;
        }

        return false;
    }
    case FanCurveBackend::ecTable: {
        LegionFan::ECCurve current{};
        const char *cause = nullptr;

        if (!readECCurve(current, &cause)) {
            // A pending restore is retried every watchdog period; its first failure was logged.
            if (!fanCurveRestorePending)
                AlwaysLog("EC fan table unavailable for level %u: %s", level, cause);
            fanCurveRestorePending = restoring && (fanCurveRestorePending || ecCurveModified);

            return false;
        }

        // A power mode change can leave the table as it is: on the Legion 7 16ACHg6 the EC changes
        // SPMO and keeps the table the driver wrote. Only firmware thresholds, or speeds that differ
        // from the last write, show the firmware loaded a table of its own; that table replaces the
        // captured base. While the driver controls the fans only its own writes pin the thresholds,
        // so a pinned table that differs from the last write is a write that did not finish. A
        // pending restore on a table of the base's size may hold a partial write too, so it is
        // written back rather than taken as a base; a table of another size can only come from
        // firmware.
        const bool pinned = LegionFan::pinnedCurve(current);
        const bool modeChanged = current.powerMode != ecFactoryCurve.powerMode;
        const bool driverTable = ecCurveModified && (pinned || LegionFan::sameTable(current, ecWrittenCurve));
        const bool partialWrite = fanCurveRestorePending && current.points == ecFactoryCurve.points;

        if (driverTable || partialWrite) {
            if (modeChanged) {
                AlwaysLog("EC power mode %u to %u kept the driver's table; firmware table kept as base",
                          ecFactoryCurve.powerMode, current.powerMode);
                ecFactoryCurve.powerMode = current.powerMode;
                ecWrittenCurve.powerMode = current.powerMode;
                ecFactoryProfile = 0;
                publishFanCurveTable();
            }

            if (LegionFan::sameTable(current, ecFactoryCurve)) {
                ecCurveModified = false;
                fanCurveRestorePending = false;
            }
        } else if (pinned) {
            // Pinned thresholds the driver has no write for were left by an earlier session; no
            // firmware table of this size is known to write back.
            AlwaysLog("EC fan table holds pinned thresholds this session did not write");

            return false;
        } else if (fanCurveRestorePending || modeChanged || !LegionFan::sameTable(current, ecFactoryCurve)) {
            if (ecCurveModified || fanCurveRestorePending)
                AlwaysLog("EC fan table reloaded by firmware: mode %u to %u", ecFactoryCurve.powerMode,
                          current.powerMode);
            ecCurveModified = false;
            fanCurveRestorePending = false;
            recordFirmwareTable(current);
            captureFirmwareTable(current);
        }

        if (restoring && !ecCurveModified) {
            fanCurveLevel[0] = 0;

            return true;
        }

        LegionFan::ECCurve next = ecFactoryCurve;

        if (!restoring) {
            // The EC still runs the firmware table, so its own sensor points start the ones the
            // driver tracks from now on.
            if (!ecCurveModified) {
                for (unsigned sensor = 0; sensor < LegionFan::ECv0::kFanLevelCount; ++sensor)
                    ecSensorPoints[sensor] = ecFanWindow[LegionFan::ECv0::kFanLevels + sensor];
            }

            if (!pinnedECTable(level, next)) {
                AlwaysLog("EC fan table has no speeds for level %u", level);

                return false;
            }
        }

        ecWrittenCurve = next;
        ecCurveModified = true;

        if (writeECTable(next, &cause)) {
            ecCurveModified = !restoring;
            fanCurveLevel[0] = level;
            fanCurveRestorePending = false;

            return true;
        }

        const bool retry = fanCurveRestorePending;

        if (!retry)
            AlwaysLog("EC fan table write for level %u failed: %s", level, cause);
        fanCurveLevel[0] = 0;
        fanCurveRestorePending = !writeECTable(ecFactoryCurve, &cause);
        ecCurveModified = fanCurveRestorePending;

        if (fanCurveRestorePending && !retry)
            AlwaysLog("EC fan table restore failed: %s", cause);

        return false;
    }
    case FanCurveBackend::none:
        return restoring;
    }

    return false;
}

bool IdeaVPC::pinnedECTable(UInt8 level, LegionFan::ECCurve &out) {
    namespace EC = LegionFan::ECv0;
    const uint8_t floors[2] = {LegionFan::levelSpeed(ecFactoryCurve, 0, level),
                               LegionFan::levelSpeed(ecFactoryCurve, 1, level)};
    LegionFan::ECCurve raised{};
    const bool valid = ecRowTable ? LegionFan::raiseCurveRows(ecFactoryCurve, ecRowLevels, raised)
                                  : LegionFan::raiseCurve(ecFactoryCurve, floors, raised);

    if (!valid)
        return false;
    // The EC's own CPU rows hold the pinned values, so the CPU point follows the firmware rows
    // captured with the base. The driver never writes the GPU and sensor rows; they are read live.
    uint8_t rows[EC::kFanLevelCount][2][LegionFan::kECPoints]{};
    const UInt32 bases[EC::kFanLevelCount][2] = {
        {0, 0}, {EC::kGPUUpper, EC::kGPULower}, {EC::kSensorUpper, EC::kSensorLower}};
    const UInt32 inputs[EC::kFanLevelCount] = {EC::kCPUTempInput, EC::kGPUTempInput, EC::kICTempInput};
    memcpy(rows[0][0], ecFactoryCurve.upper, sizeof(rows[0][0]));
    memcpy(rows[0][1], ecFactoryCurve.lower, sizeof(rows[0][1]));
    unsigned point = 0;

    for (unsigned sensor = 0; sensor < EC::kFanLevelCount; ++sensor) {
        for (unsigned i = 0; sensor && i < LegionFan::kECPoints; ++i) {
            rows[sensor][0][i] = ecFanWindow[bases[sensor][0] + i];
            rows[sensor][1][i] = ecFanWindow[bases[sensor][1] + i];
        }

        ecSensorPoints[sensor] = static_cast<uint8_t>(LegionFan::stepPoint(
            rows[sensor][0], rows[sensor][1], raised.points, ecSensorPoints[sensor], ecFanWindow[inputs[sensor]]));

        if (ecSensorPoints[sensor] > point)
            point = ecSensorPoints[sensor];
    }

    ecPinnedPoint = static_cast<uint8_t>(point);

    return LegionFan::pinCurve(ecFactoryCurve, raised, point, out);
}

void IdeaVPC::stepPinnedECTable() {
    if (fanCurveBackend != FanCurveBackend::ecTable || !ecFanWindow || !ecCurveModified || fanCurveRestorePending ||
        !fanCurveLevel[0]) {
        ecUnchangedTicks = 0;
        ecUnreadableTicks = 0;
        ecForeignSeen = false;
        publishRunningLevel(0);

        return;
    }
    watchECReadings();
    LegionFan::ECCurve current{};
    LegionFan::ECCurve next{};
    const char *cause = nullptr;

    if (!readECCurve(current, &cause)) {
        // The pinned speed no longer follows the temperature, so firmware gets the fans back once the EC
        // answers again.
        if (++ecUnreadableTicks >= kECUnreadableTicks) {
            AlwaysLog("EC fan table unreadable for %u periods: %s", ecUnreadableTicks, cause);
            ecUnreadableTicks = 0;
            restoreFanCurve();
        }

        return;
    }
    ecUnreadableTicks = 0;

    // Any other table is a firmware load, as after a power profile change, or a write that did not
    // finish; a power mode change that kept the driver's table needs the new mode on later writes,
    // which writeECTable otherwise refuses. A table firmware is still writing reads differently from
    // one period to the next, so only a table that reads the same in two periods is acted on: the held
    // level is committed again, which tells these apart, takes a firmware table as the new base and
    // pins it. A curve's next request would do the same, but a manual level has none, so without this
    // the fans would stay on firmware's table, or return to it at the next point change, while the
    // driver reports the level.
    if (current.powerMode != ecWrittenCurve.powerMode || !LegionFan::sameTable(current, ecWrittenCurve)) {
        const bool settled = ecForeignSeen && current.powerMode == ecForeignCurve.powerMode &&
                             LegionFan::sameTable(current, ecForeignCurve);
        ecForeignCurve = current;
        ecForeignSeen = !settled;

        if (!settled)
            return;
        const UInt8 level = fanCurveLevel[0];

        if (commitFanCurve(level)) {
            AlwaysLog("EC fan table mode %u replaced the driver's; level %u pinned again", current.powerMode,
                      level);
        } else {
            AlwaysLog("EC fan table mode %u replaced the driver's; level %u could not be pinned again",
                      current.powerMode, level);
            restoreFanCurve();
        }

        return;
    }
    ecForeignSeen = false;

    if (!pinnedECTable(fanCurveLevel[0], next))
        return;
    // A row table runs the level of the point it is pinned at, not the level it tops out at.
    publishRunningLevel(ecRowTable ? ecRowLevels[ecPinnedPoint] : 0);
    keepECRamp(current.points);

    if (LegionFan::sameTable(next, ecWrittenCurve))
        return;
    ecWrittenCurve = next;

    if (writeECTable(next, &cause))
        return;

    // A table the driver cannot keep in step goes back to firmware control.
    AlwaysLog("EC fan table point change failed: %s", cause);
    restoreFanCurve();
}

bool IdeaVPC::writeECRamp(const UInt8 (&rows)[2][LegionFan::kECPoints], UInt16 mask) {
    namespace EC = LegionFan::ECv0;
    const UInt32 bases[2] = {EC::kFanAccel, EC::kFanDecel};

    if (!ecFanWindow || ecFanWindow[EC::kLockFan] != 0)
        return false;

    for (unsigned row = 0; row < 2; ++row) {
        for (unsigned i = 0; i < LegionFan::kECPoints; ++i) {
            if ((mask & 1U << i) && ecFanWindow[bases[row] + i] != rows[row][i])
                ecFanWindow[bases[row] + i] = rows[row][i];
        }
    }

    for (unsigned row = 0; row < 2; ++row) {
        for (unsigned i = 0; i < LegionFan::kECPoints; ++i) {
            if ((mask & 1U << i) && ecFanWindow[bases[row] + i] != rows[row][i])
                return false;
        }
    }

    return true;
}

void IdeaVPC::keepECRamp(unsigned points) {
    namespace EC = LegionFan::ECv0;

    if (!ecRampTarget) {
        restoreECRamp();

        return;
    }
    const UInt32 bases[2] = {EC::kFanAccel, EC::kFanDecel};
    UInt8 rows[2][LegionFan::kECPoints];
    UInt16 active = 0;
    bool held = true;

    for (unsigned row = 0; row < 2; ++row) {
        for (unsigned i = 0; i < LegionFan::kECPoints; ++i)
            rows[row][i] = ecFanWindow[bases[row] + i];
    }

    for (unsigned i = 0; i < points && i < LegionFan::kECPoints; ++i) {
        const UInt16 bit = static_cast<UInt16>(1U << i);

        if (!(ecRampCaptured & bit)) {
            // A point firmware already runs at the target is not the driver's to restore.
            if (rows[0][i] == ecRampTarget && rows[1][i] == ecRampTarget)
                continue;

            for (unsigned row = 0; row < 2; ++row)
                ecFirmwareRamp[row][i] = rows[row][i];
            ecRampCaptured |= bit;
        }
        active |= bit;
    }

    for (unsigned row = 0; row < 2; ++row) {
        for (unsigned i = 0; i < points && i < LegionFan::kECPoints; ++i) {
            held = held && rows[row][i] == ecRampTarget;
            rows[row][i] = ecRampTarget;
        }
    }

    if (held || writeECRamp(rows, active))
        return;
    AlwaysLog("EC fan ramp %u was not kept; firmware ramp restored", ecRampTarget);
    ecRampTarget = 0;
    setProperty(fanRampPrompt, ecRampTarget, 8);
    restoreECRamp();
}

void IdeaVPC::restoreECRamp() {
    if (!ecRampCaptured)
        return;

    // A failed restore keeps the captured points, so the next return to firmware control retries them
    // and a later curve does not capture the driver's ramp as the firmware's. Points the driver never
    // wrote keep what firmware holds there now.
    if (writeECRamp(ecFirmwareRamp, ecRampCaptured)) {
        ecRampCaptured = 0;
        ecRampRestoreFailures = 0;

        return;
    }
    AlwaysLog("EC fan ramp restore failed");

    // An unlocked EC that never keeps the bytes runs a ramp of its own, so there is nothing left to restore.
    if (ecFanWindow && ecFanWindow[LegionFan::ECv0::kLockFan] == 0 &&
        ++ecRampRestoreFailures >= kECRampRestoreAttempts) {
        AlwaysLog("EC keeps its own fan ramp; restore ended");
        ecRampCaptured = 0;
        ecRampRestoreFailures = 0;
    }
}

void IdeaVPC::publishRunningLevel(UInt8 level) {
    if (level == ecRunningLevel)
        return;
    ecRunningLevel = level;

    if (level)
        setProperty("FanCurveRunningLevel", level, 8);
    else
        removeProperty("FanCurveRunningLevel");
}

void IdeaVPC::watchECReadings() {
    namespace EC = LegionFan::ECv0;
    const UInt8 readings[kECReadingBytes] = {ecFanWindow[EC::kFan1RPM],      ecFanWindow[EC::kFan1RPM + 1],
                                             ecFanWindow[EC::kFan2RPM],      ecFanWindow[EC::kFan2RPM + 1],
                                             ecFanWindow[EC::kCPUTempInput], ecFanWindow[EC::kGPUTempInput]};
    // A stopped fan reads 0 RPM at idle for good reason; only a running tachometer is expected to move.
    const bool running = readings[0] || readings[1] || readings[2] || readings[3];

    if (!running || memcmp(readings, ecReadings, sizeof(readings)) != 0) {
        memcpy(ecReadings, readings, sizeof(readings));
        ecUnchangedTicks = 0;

        return;
    }

    if (ecUnchangedTicks >= kECUnchangedLogTicks || ++ecUnchangedTicks < kECUnchangedLogTicks)
        return;
    AlwaysLog("EC fan readings unchanged for %u s while the pinned table is active: fans %u/%u RPM, CPU %u C, GPU %u C",
              kECUnchangedLogTicks * ReYogaControl::kThinkFanWatchdogPeriodMS / 1000,
              static_cast<unsigned>(readings[0] | readings[1] << 8),
              static_cast<unsigned>(readings[2] | readings[3] << 8), readings[4], readings[5]);
}

bool IdeaVPC::fanCurveReturned() const {
    return !fanCurveLevel[0] && !fanCurveLevel[1] && !fanCurveRestorePending && !fanTableModified && !ecCurveModified &&
           !ecRampCaptured && !curveFullSpeed;
}

bool IdeaVPC::restoreFanCurve() {
    const bool retry = fanCurveRestorePending;
    fanCurveLease.cancel(0);
    ecRowTable = false;
    publishRunningLevel(0);

    if (fanCurveReturned() || (commitFanCurve(0) && fanCurveReturned())) {
        removeProperty("ThinkFanStatus");

        return true;
    }

    // Firmware control is not confirmed, so the restore stays pending and the watchdog retries it.
    fanCurveRestorePending = true;
    setProperty("ThinkFanStatus", "Fan curve recovery failed; select Auto and export diagnostics");

    if (!retry)
        AlwaysLog("Fan curve recovery failed on backend %u; retrying", static_cast<unsigned>(fanCurveBackend));
    superviseFanCurve();

    return false;
}

bool IdeaVPC::superviseFanCurve() {
    const bool needed = fanCurveLease.active() || fanCurveRestorePending || fanTargetRestorePending ||
                        (fanCurveBackend == FanCurveBackend::ecTable && ecCurveModified);

    if (!needed || fanCurveWatchdogArmed || stopping)
        return true;

    if (fanCurveWatchdog &&
        fanCurveWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS) == kIOReturnSuccess) {
        fanCurveWatchdogArmed = true;

        return true;
    }

    // Asleep, the firmware is not touched; wake arms the timer for whatever is still held.
    if (!isFirmwareAwake())
        return false;
    AlwaysLog("Fan curve watchdog could not be armed; restoring firmware fan control");
    fanCurveLease.cancel(0);
    ecRowTable = false;

    if (!commitFanCurve(0) || !fanCurveReturned()) {
        fanCurveRestorePending = true;
        setProperty("ThinkFanStatus", "Fan curve recovery failed; select Auto and export diagnostics");
    }

    return false;
}

IOReturn IdeaVPC::accessFanCurveGated(UInt32 fan, UInt32 request, UInt8 output[3], bool fromCurve) {
    // One level drives both fans, so only fan 1 takes requests.
    if (fanCurveBackend == FanCurveBackend::none || fan)
        return kIOReturnUnsupported;

    if (request != ReYogaControl::kThinkFanQueryRPM) {
        const bool automatic = ReYogaControl::isThinkFanAutoLevel(request);

        const bool rowTable = ReYogaControl::validThinkFanCurveRowTable(request);

        // Row tables follow the EC's own temperature points, which only the EC table backend has.
        if (rowTable && fanCurveBackend != FanCurveBackend::ecTable)
            return kIOReturnUnsupported;

        if (!automatic && !rowTable && !LegionFan::validLevel(request))
            return kIOReturnNotPermitted;

        // A level and a manual RPM target both set the fans, so a level starts only once the targets are back in Auto.
        if (!automatic && !restoreFanTargets())
            return kIOReturnBusy;

        if (!automatic) {
            const bool minimum = fanMinimumSupported && !fromCurve && request != LegionFan::kFullSpeedLevel;

            // The minimum and the curve use different firmware interfaces, so one ends before the other starts.
            if (minimum != fanMinimumActive && !fanCurveReturned() && (!commitFanCurve(0) || !fanCurveReturned()))
                return kIOReturnBusy;
            fanMinimumActive = minimum;
        }
        UInt8 level = automatic ? 0 : static_cast<UInt8>(request);
        const bool previousRowTable = ecRowTable;
        uint8_t previousRowLevels[LegionFan::kECPoints];
        memcpy(previousRowLevels, ecRowLevels, sizeof(previousRowLevels));
        ecRowTable = rowTable;

        if (!rowTable)
            publishRunningLevel(0);

        if (rowTable) {
            for (unsigned row = 0; row < LegionFan::kECPoints; ++row)
                ecRowLevels[row] = static_cast<uint8_t>(ReYogaControl::thinkFanCurveRowLevel(request, row));
            // The reply reports the level of the highest point, the one the curve tops out at.
            level = ecRowLevels[LegionFan::kECPoints - 1];
        }

        // Auto stays pending until firmware confirms it, like every other return to firmware control.
        if (automatic) {
            if (!restoreFanCurve())
                return kIOReturnIOError;
        } else if (!commitFanCurve(level)) {
            // The table still running, if any, keeps the levels it was written with.
            ecRowTable = previousRowTable;
            memcpy(ecRowLevels, previousRowLevels, sizeof(previousRowLevels));
            setProperty("ThinkFanStatus", fanCurveRestorePending
                                              ? "Fan curve recovery failed; select Auto and export diagnostics"
                                              : "Firmware did not accept the fan level");

            return kIOReturnIOError;
        }

        removeProperty("ThinkFanStatus");
    } else if (!fanCurveLevel[0] && !fanCurveReturned()) {
        // Neither a level nor Auto is confirmed while a restore is pending.
        return kIOReturnNotReady;
    }

    UInt32 rpm = 0;
    const IOReturn status = readPlatformFanRPM(fan, rpm, nullptr);

    // A level the firmware already accepted is still reported; only the tachometer reading is missing.
    if (status != kIOReturnSuccess) {
        if (request == ReYogaControl::kThinkFanQueryRPM)
            return status;
        rpm = ReYogaControl::kThinkFanRPMUnavailable;
    }
    output[0] = static_cast<UInt8>(rpm & 0xff);
    output[1] = static_cast<UInt8>(rpm >> 8);
    output[2] = fanCurveLevel[0] ? fanCurveLevel[0] : static_cast<UInt8>(ReYogaControl::kThinkFanLevelAuto);

    return kIOReturnSuccess;
}

IOReturn IdeaVPC::accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]) {
    if (!output || fan > 1 ||
        (request != ReYogaControl::kThinkFanQueryRPM && !ReYogaControl::validThinkFanLevel(request)))
        return kIOReturnBadArgument;

    if (safeMode)
        return kIOReturnUnsupported;

    if (!commandGate || isInactive())
        return kIOReturnNotReady;
    struct Request {
        UInt32 fan, target;
        UInt8 *output;
    } context{fan, request, output};

    return commandGate->runAction(
        [](OSObject *owner, void *argument, void *, void *, void *) -> IOReturn {
            auto self = static_cast<IdeaVPC *>(owner);
            auto request = static_cast<Request *>(argument);

            if (self->stopping || self->isInactive() || !self->isFirmwareAwake())
                return kIOReturnNotAttached;
            const IOReturn status = self->accessFanCurveGated(request->fan, request->target, request->output);

            if (status == kIOReturnSuccess && request->target != ReYogaControl::kThinkFanQueryRPM)
                self->fanCurveLease.cancel(request->fan);

            // A manual level has no lease, but a pinned EC table still needs its points stepped.
            if (!self->superviseFanCurve())
                return kIOReturnNoResources;

            return status;
        },
        &context);
}

IOReturn IdeaVPC::accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) {
    if (!output || fan > 1 ||
        (!ReYogaControl::validThinkFanCurveLevel(request) && !ReYogaControl::validThinkFanCurveRowTable(request)))
        return kIOReturnBadArgument;

    if (safeMode)
        return kIOReturnUnsupported;

    if (!commandGate || isInactive())
        return kIOReturnNotReady;
    struct Request {
        UInt32 fan, target;
        UInt8 *output;
    } context{fan, request, output};

    return commandGate->runAction(
        [](OSObject *owner, void *argument, void *, void *, void *) -> IOReturn {
            auto self = static_cast<IdeaVPC *>(owner);
            auto request = static_cast<Request *>(argument);

            if (self->stopping || self->isInactive() || !self->isFirmwareAwake())
                return kIOReturnNotAttached;

            // Row tables follow the EC's own temperature points, which only the EC table backend has.
            if (self->fanCurveBackend == FanCurveBackend::none || !self->fanCurveWatchdog || request->fan ||
                (ReYogaControl::validThinkFanCurveRowTable(request->target) &&
                 self->fanCurveBackend != FanCurveBackend::ecTable))
                return kIOReturnUnsupported;
            // Arm before the write: a failed transport may still have changed fan control.
            self->fanCurveLease.renew(request->fan, ReYogaVPC::uptimeMilliseconds());

            if (!self->superviseFanCurve())
                return kIOReturnNoResources;

            const IOReturn status = self->accessFanCurveGated(request->fan, request->target, request->output, true);
            self->superviseFanCurve();

            return status;
        },
        &context);
}

void IdeaVPC::expireFanCurve(OSObject *, IOTimerEventSource *) {
    fanCurveWatchdogArmed = false;

    if (stopping || !fanCurveWatchdog)
        return;

    // Firmware is not touched while it sleeps; the timer runs again after wake.
    if (isFirmwareAwake()) {
        const bool expired = fanCurveLease.expired(0, ReYogaVPC::uptimeMilliseconds());

        if (expired || fanCurveRestorePending) {
            const bool restored = restoreFanCurve();

            if (restored && expired)
                setProperty("ThinkFanCurveStatus", "Watchdog confirmed BIOS Auto");
            else if (restored)
                AlwaysLog("Fan curve recovery confirmed on retry");
            else if (expired)
                setProperty("ThinkFanStatus", "Curve watchdog: automatic fan restoration pending");
        }

        if (fanTargetRestorePending && restoreFanTargets(fanTargetRestorePending))
            AlwaysLog("Manual fan target recovery confirmed on retry");

        stepPinnedECTable();
    }

    superviseFanCurve();
}

IOReturn IdeaVPC::readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) {
    if (fan > 1)
        return kIOReturnBadArgument;

    if (safeMode)
        return kIOReturnUnsupported;

    if (fan && !legionBridge && !nativeProfile && wmig && !wmio && wmig->fanCount > 0 && fan >= wmig->fanCount)
        return kIOReturnUnsupported;

    const unsigned sensorIndex = fan == 0 ? ReYogaSensor::Fan1 : ReYogaSensor::Fan2;
    UInt32 readRPM = 0;
    bool gotRPM = false;

    if (legionBridge && ec) {
        const char *bridgeMethod = ReYogaSensor::descriptors[sensorIndex].bridgeMethod;
        UInt32 raw = 0;

        if (ec->evaluateInteger(bridgeMethod, &raw) == kIOReturnSuccess && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM && nativeProfile && evaluateProfileField(sensorIndex, readRPM) &&
        readRPM < ReYogaControl::kMaxValidFanRPM)
        gotRPM = true;

    if (!gotRPM && wmig) {
        UInt32 raw = 0;
        gotRPM = (wmig->hasFanMethod
                      ? wmig->getFanSpeed(fan, &raw)
                      : wmig->getGameZoneData(fan == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, &raw)) &&
                 raw < ReYogaControl::kMaxValidFanRPM;

        if (!gotRPM)
            gotRPM = wmig->getOtherModeFanSpeed(fan, &raw) && raw < ReYogaControl::kMaxValidFanRPM;

        if (gotRPM)
            readRPM = raw;
    }

    if (!gotRPM && wmio) {
        UInt32 raw = 0;

        if (wmio->getFanSpeed(fan, &raw) && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
    }

    if (!gotRPM || readRPM >= ReYogaControl::kMaxValidFanRPM) {
        rpm = 0;

        if (control)
            *control = ReYogaControl::kThinkFanControlUnavailable;

        return kIOReturnUnderrun;
    }

    rpm = readRPM;

    if (control)
        *control = ReYogaControl::kThinkFanControlUnavailable;

    return kIOReturnSuccess;
}

void IdeaVPC::restorePlatformFans() {
    // Sleep already returned the fans, and firmware does not answer until it wakes.
    if (stoppedAsleep())
        return;
    restoreFanCurve();
    restoreFanTargets();
}

bool IdeaVPC::restoreFanTargets(UInt8 fans) {
    fans &= wmiFanRestoreMask;
    fanTargetRestorePending &= wmiFanRestoreMask;

    if (!fans)
        return true;
    const bool retry = (fanTargetRestorePending & fans) == fans;

    for (UInt32 fan = 0; fan < 2; ++fan) {
        const UInt8 mask = static_cast<UInt8>(1U << fan);

        if (!(fans & mask))
            continue;
        bool restored = false;

        if (!wmiFanUsesWMIO[fan] && wmig && wmig->supportsFanTarget(fan))
            restored = wmig->setFanTarget(fan, 0);
        else if (wmiFanUsesWMIO[fan] && wmio && wmio->supportsFanTarget(fan))
            restored = wmio->setFanTarget(fan, 0);

        if (restored) {
            wmiFanRestoreMask &= static_cast<UInt8>(~mask);
            fanTargetRestorePending &= static_cast<UInt8>(~mask);
            setProperty(fan == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM", static_cast<UInt64>(0), 32);
        } else {
            fanTargetRestorePending |= mask;
        }
    }

    wmiFanManualModified = wmiFanRestoreMask != 0;
    setProperty("FanControlMode", static_cast<UInt32>(wmiFanManualModified ? 1 : 0), 32);

    if (!(wmiFanRestoreMask & fans))
        return true;

    if (!retry)
        AlwaysLog("Manual fan target restore was not accepted; retrying");
    superviseFanCurve();

    return false;
}
