// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "IdeaVPC.hpp"
#include "SensorDescriptors.hpp"
#include "../WMI/IdeaWMI.hpp"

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

    if ((wmig && wmig->supportsFanTarget(0)) || (wmio && wmio->supportsFanTarget(0))) {
        fanCurveDualFan = (wmig && wmig->supportsFanTarget(1)) || (wmio && wmio->supportsFanTarget(1));

        return FanCurveBackend::otherModeTarget;
    }

    LegionFan::LevelTable table{};

    if (wmig && wmig->getFanTable(table)) {
        fanCurveDualFan = false;

        return FanCurveBackend::firmwareTable;
    }

    if (!nativeProfile || nativeProfile->ecFanCurveLayout != 1) {
        *reason = kUnsupportedManualFanReason;

        return FanCurveBackend::none;
    }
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

    ecFactoryCurve = curve;
    // Both fans follow one table indexed by a single temperature point, so one level drives both.
    fanCurveDualFan = false;

    return FanCurveBackend::ecTable;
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

bool IdeaVPC::writeECSpeeds(const LegionFan::ECCurve &curve, const char **cause) {
    LegionFan::ECCurve current{};

    if (!readECCurve(current, cause))
        return false;

    // A different mode or point count means the firmware loaded another table; speeds
    // derived from the previous one must not be written into it.
    if (current.powerMode != curve.powerMode || current.points != curve.points) {
        *cause = "EC loaded a different fan table";

        return false;
    }

    const UInt32 bases[2] = {LegionFan::ECv0::kFan1Speed, LegionFan::ECv0::kFan2Speed};

    // Raise from the last point down, then lower from the first point up, so the table
    // the EC reads stays non-decreasing after every single-byte write.
    for (unsigned fan = 0; fan < 2; ++fan) {
        for (unsigned i = curve.points; i-- > 0;) {
            if (ecFanWindow[bases[fan] + i] < curve.speed[fan][i])
                ecFanWindow[bases[fan] + i] = curve.speed[fan][i];
        }

        for (unsigned i = 0; i < curve.points; ++i) {
            if (ecFanWindow[bases[fan] + i] > curve.speed[fan][i])
                ecFanWindow[bases[fan] + i] = curve.speed[fan][i];
        }
    }

    LegionFan::ECCurve readback{};

    if (!readECCurve(readback, cause))
        return false;

    if (readback.powerMode != curve.powerMode || !LegionFan::sameSpeeds(readback, curve)) {
        *cause = "EC fan table readback differs from the write";

        return false;
    }

    return true;
}

void IdeaVPC::publishFanCurveTable() {
    if (fanCurveBackend != FanCurveBackend::ecTable || !ecFanWindow) {
        removeProperty("FanCurveFirmwareTable");

        return;
    }

    // Diagnostics: the firmware table the curve levels are derived from, as the EC loaded it.
    const LegionFan::ECCurve &table = ecFactoryCurve;
    static const char *const labels[4] = {" fan1=%u", " fan2=%u", " cpuUpper=%u", " cpuLower=%u"};
    const uint8_t *const rows[4] = {table.speed[0], table.speed[1], table.upper, table.lower};
    char text[256];
    size_t length = 0;

    auto append = [&](const char *format, unsigned value) {
        if (length >= sizeof(text))
            return;
        const int written = snprintf(text + length, sizeof(text) - length, format, value);
        length = written > 0 ? length + static_cast<size_t>(written) : sizeof(text);
    };

    append("mode=%u", table.powerMode);
    append(" points=%u", table.points);

    for (unsigned row = 0; row < 4; ++row) {
        for (unsigned i = 0; i < table.points; ++i)
            append(i ? ",%u" : labels[row], rows[row][i]);
    }

    setProperty("FanCurveFirmwareTable", text);
}

bool IdeaVPC::commitFanCurve(const UInt8 levels[2]) {
    const bool committed = commitFanCurveTable(levels);
    const bool tableBackend =
        fanCurveBackend == FanCurveBackend::firmwareTable || fanCurveBackend == FanCurveBackend::ecTable;

    // A failed commit leaves firmware control or a pending restore, never full speed.
    if (tableBackend && !syncCurveFullSpeed(committed ? levels[0] : 0))
        return false;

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

    // Full speed the user enabled separately stays theirs.
    if (wanted && getProperty(fullFanPrompt) == kOSBooleanTrue)
        return true;

    // While turning it off fails, curveFullSpeed stays set and every commit retries it.
    if (!applyFanFullSpeed(wanted)) {
        AlwaysLog("Curve firmware full speed %s was not accepted", wanted ? "on" : "off");

        return false;
    }

    if (wanted) {
        bool engaged = false;

        if (!readFanFullSpeed(engaged) || !engaged) {
            const bool cleared = applyFanFullSpeed(false);
            curveFullSpeedRejectedMode = mode;
            AlwaysLog("Curve firmware full speed ignored in thermal mode %u; off %s, kept at the table top", mode,
                      cleared ? "sent" : "failed");

            // The table top still holds, so the commit stands; a failed off is reported.
            return cleared;
        }
    }

    curveFullSpeed = wanted;
    setProperty(fullFanPrompt, wanted);
    AlwaysLog("Curve firmware full speed %s", wanted ? "on" : "off");

    return true;
}

bool IdeaVPC::commitFanCurveTable(const UInt8 levels[2]) {
    const bool restoring = !levels[0] && !levels[1];

    if (fanCurveRestorePending && !restoring)
        return false;

    switch (fanCurveBackend) {
    case FanCurveBackend::otherModeTarget: {
        bool ok = true;

        for (UInt32 fan = 0; fan < 2; ++fan) {
            if (levels[fan] == fanCurveLevel[fan])
                continue;
            // A fan keeps the provider that changed it until firmware control is restored.
            const bool useWMIO = fanCurveLevel[fan] ? fanCurveUsesWMIO[fan] : !(wmig && wmig->supportsFanTarget(fan));
            IdeaWMIGameZone *gameZone = useWMIO ? nullptr : wmig;
            IdeaWMIOtherMode *otherMode = useWMIO ? wmio : nullptr;
            UInt32 target = 0;

            if (levels[fan]) {
                LenovoFanRange range{};
                const bool hasRange =
                    gameZone ? gameZone->getFanRange(fan, &range) : (otherMode && otherMode->getFanRange(fan, &range));
                target = hasRange ? LegionFan::targetRPM(levels[fan], range.minRPM, range.maxRPM, 100) : 0;

                if (!target) {
                    AlwaysLog("Fan %u has no WMI target range for level %u", fan + 1, levels[fan]);
                    ok = false;
                    continue;
                }
            }

            fanCurveUsesWMIO[fan] = useWMIO;
            const bool written =
                gameZone ? gameZone->setFanTarget(fan, target) : (otherMode && otherMode->setFanTarget(fan, target));

            if (written) {
                fanCurveLevel[fan] = levels[fan];
            } else {
                AlwaysLog("Fan %u WMI target %u RPM was not accepted", fan + 1, target);
                ok = false;
            }
        }

        fanCurveRestorePending = !ok && (fanCurveLevel[0] || fanCurveLevel[1]);

        return ok;
    }
    case FanCurveBackend::firmwareTable: {
        LegionFan::LevelTable current{};

        if (!wmig || !wmig->getFanTable(current)) {
            AlwaysLog("WMI fan table read failed for level %u", levels[0]);

            return false;
        }

        // A table that differs from the last write was reloaded by firmware, for example
        // after a thermal-mode change, and becomes the new base.
        if (!fanCurveRestorePending && (!fanTableModified || !LegionFan::sameLevelTable(current, fanTableWritten))) {
            fanTableBase = current;
            fanTableModified = false;
        }

        if (restoring && !fanTableModified) {
            fanCurveLevel[0] = 0;
            fanCurveRestorePending = false;

            return true;
        }

        LegionFan::LevelTable next = fanTableBase;

        if (!restoring && !LegionFan::raiseLevelTable(fanTableBase, levels[0], next)) {
            AlwaysLog("WMI fan table has no entry for level %u", levels[0]);

            return false;
        }
        fanTableWritten = next;
        fanTableModified = true;

        if (wmig->setFanTable(next)) {
            fanTableModified = !restoring;
            fanCurveLevel[0] = levels[0];
            fanCurveRestorePending = false;

            return true;
        }

        AlwaysLog("WMI fan table write for level %u was not accepted", levels[0]);
        fanCurveRestorePending = !wmig->setFanTable(fanTableBase);
        fanTableModified = fanCurveRestorePending;
        fanCurveLevel[0] = 0;

        if (fanCurveRestorePending)
            AlwaysLog("WMI fan table restore was not accepted");

        return false;
    }
    case FanCurveBackend::ecTable: {
        LegionFan::ECCurve current{};
        const char *cause = nullptr;

        if (!readECCurve(current, &cause)) {
            AlwaysLog("EC fan table unavailable for level %u: %s", levels[0], cause);

            return false;
        }

        // The firmware loads a new table when its power mode changes. That table is the
        // firmware's own state: it replaces the captured base and ends any pending restore.
        // Within one mode, a table that differs from the last write was reloaded as well,
        // unless a failed write left it partly changed (restore pending).
        const bool modeChanged = current.powerMode != ecFactoryCurve.powerMode;

        if (modeChanged ||
            (!fanCurveRestorePending && (!ecCurveModified || !LegionFan::sameSpeeds(current, ecWrittenCurve)))) {
            if (ecCurveModified || fanCurveRestorePending)
                AlwaysLog("EC fan table reloaded by firmware: mode %u to %u", ecFactoryCurve.powerMode,
                          current.powerMode);
            const bool changed = modeChanged || !LegionFan::sameSpeeds(current, ecFactoryCurve);
            ecFactoryCurve = current;
            ecCurveModified = false;
            fanCurveRestorePending = false;

            if (changed)
                publishFanCurveTable();
        }

        if (restoring && !ecCurveModified) {
            fanCurveLevel[0] = 0;

            return true;
        }

        const uint8_t floors[2] = {LegionFan::levelSpeed(ecFactoryCurve, 0, levels[0]),
                                   LegionFan::levelSpeed(ecFactoryCurve, 1, levels[0])};
        LegionFan::ECCurve next{};

        if (!LegionFan::raiseCurve(ecFactoryCurve, floors, next)) {
            AlwaysLog("EC fan table has no speeds for level %u", levels[0]);

            return false;
        }

        ecWrittenCurve = next;
        ecCurveModified = true;

        if (writeECSpeeds(next, &cause)) {
            ecCurveModified = !restoring;
            fanCurveLevel[0] = levels[0];
            fanCurveRestorePending = false;

            return true;
        }

        AlwaysLog("EC fan table write for level %u failed: %s", levels[0], cause);
        fanCurveLevel[0] = 0;

        // A reload during the write already returned the firmware's own table.
        if (readECCurve(current, &cause) && current.powerMode != ecFactoryCurve.powerMode) {
            ecCurveModified = false;
            fanCurveRestorePending = false;

            return false;
        }

        fanCurveRestorePending = !writeECSpeeds(ecFactoryCurve, &cause);
        ecCurveModified = fanCurveRestorePending;

        if (fanCurveRestorePending)
            AlwaysLog("EC fan table restore failed: %s", cause);

        return false;
    }
    case FanCurveBackend::none:
        return restoring;
    }

    return false;
}

bool IdeaVPC::restoreFanCurve() {
    fanCurveLease.cancel(0);
    fanCurveLease.cancel(1);

    if (fanCurveWatchdog)
        fanCurveWatchdog->cancelTimeout();

    if (!fanCurveLevel[0] && !fanCurveLevel[1] && !fanCurveRestorePending && !fanTableModified && !ecCurveModified &&
        !curveFullSpeed)
        return true;
    const UInt8 automatic[2] = {0, 0};

    if (commitFanCurve(automatic)) {
        removeProperty("ThinkFanStatus");

        return true;
    }

    setProperty("ThinkFanStatus", "Fan curve recovery failed; select Auto and export diagnostics");
    AlwaysLog("Fan curve recovery failed on backend %u", static_cast<unsigned>(fanCurveBackend));

    return false;
}

IOReturn IdeaVPC::accessFanCurveGated(UInt32 fan, UInt32 request, UInt8 output[3]) {
    if (fanCurveBackend == FanCurveBackend::none || (fan && !fanCurveDualFan))
        return kIOReturnUnsupported;

    if (request != ReYogaControl::kThinkFanQueryRPM) {
        const bool automatic = ReYogaControl::isThinkFanAutoLevel(request);

        // Manual RPM targets and the curve share firmware fan control; one owner at a time.
        if (!automatic && wmiFanRestoreMask)
            return kIOReturnBusy;

        if (!automatic && !LegionFan::validLevel(request))
            return kIOReturnNotPermitted;
        UInt8 levels[2] = {fanCurveLevel[0], fanCurveLevel[1]};
        levels[fan] = automatic ? 0 : static_cast<UInt8>(request);

        if (!commitFanCurve(levels)) {
            setProperty("ThinkFanStatus", fanCurveRestorePending
                                              ? "Fan curve recovery failed; select Auto and export diagnostics"
                                              : "Firmware did not accept the fan level");

            return kIOReturnIOError;
        }

        removeProperty("ThinkFanStatus");
    }

    UInt32 rpm = 0;
    const IOReturn status = readPlatformFanRPM(fan, rpm, nullptr);

    if (status != kIOReturnSuccess)
        return status;
    output[0] = static_cast<UInt8>(rpm & 0xff);
    output[1] = static_cast<UInt8>(rpm >> 8);
    output[2] = fanCurveLevel[fan] ? fanCurveLevel[fan] : static_cast<UInt8>(ReYogaControl::kThinkFanLevelAuto);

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

            return status;
        },
        &context);
}

IOReturn IdeaVPC::accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]) {
    if (!output || fan > 1 || !ReYogaControl::validThinkFanCurveLevel(request))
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

            if (self->fanCurveBackend == FanCurveBackend::none || !self->fanCurveWatchdog)
                return kIOReturnUnsupported;
            // Arm before the write: a failed transport may still have changed fan control.
            const bool running = self->fanCurveLease.active();
            self->fanCurveLease.renew(request->fan, ReYogaVPC::uptimeMilliseconds());

            if (!running) {
                const IOReturn armed = self->fanCurveWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS);

                if (armed != kIOReturnSuccess) {
                    self->fanCurveLease.cancel(request->fan);

                    return armed;
                }
            }

            return self->accessFanCurveGated(request->fan, request->target, request->output);
        },
        &context);
}

void IdeaVPC::expireFanCurve(OSObject *, IOTimerEventSource *) {
    if (stopping || !fanCurveWatchdog)
        return;
    const UInt64 now = ReYogaVPC::uptimeMilliseconds();
    UInt8 levels[2] = {fanCurveLevel[0], fanCurveLevel[1]};
    bool expired = false;

    for (unsigned fan = 0; fan < 2; ++fan) {
        if (!fanCurveLease.expired(fan, now))
            continue;
        levels[fan] = 0;
        expired = true;
    }

    if (expired) {
        if (commitFanCurve(levels)) {
            for (unsigned fan = 0; fan < 2; ++fan) {
                if (fanCurveLease.expired(fan, now))
                    fanCurveLease.cancel(fan);
            }

            setProperty("ThinkFanCurveStatus", "Watchdog confirmed BIOS Auto");
        } else {
            setProperty("ThinkFanStatus", "Curve watchdog: automatic fan restoration pending");
        }
    }

    if (fanCurveLease.active() &&
        fanCurveWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS) != kIOReturnSuccess)
        restoreFanCurve();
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
        bool ok = wmig->hasFanMethod
                      ? wmig->getFanSpeed(fan, &raw)
                      : wmig->getGameZoneData(fan == 0 ? GAME_ZONE_WMI_GET_FAN_ONE : GAME_ZONE_WMI_GET_FAN_TWO, &raw);

        if (!ok)
            ok = wmig->getOtherModeFanSpeed(fan, &raw);

        if (ok && raw < ReYogaControl::kMaxValidFanRPM) {
            readRPM = raw;
            gotRPM = true;
        }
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
    restoreFanCurve();

    if (!wmiFanRestoreMask)
        return;

    for (UInt32 fan = 0; fan < 2; ++fan) {
        const UInt8 mask = static_cast<UInt8>(1U << fan);

        if (!(wmiFanRestoreMask & mask))
            continue;
        bool restored = false;

        if (!wmiFanUsesWMIO[fan] && wmig && wmig->supportsFanTarget(fan))
            restored = wmig->setFanTarget(fan, 0);
        else if (wmiFanUsesWMIO[fan] && wmio && wmio->supportsFanTarget(fan))
            restored = wmio->setFanTarget(fan, 0);

        if (restored) {
            wmiFanRestoreMask &= static_cast<UInt8>(~mask);
            setProperty(fan == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM", static_cast<UInt64>(0), 32);
        }
    }

    wmiFanManualModified = wmiFanRestoreMask != 0;
    setProperty("FanControlMode", static_cast<UInt32>(wmiFanManualModified ? 1 : 0), 32);
}
