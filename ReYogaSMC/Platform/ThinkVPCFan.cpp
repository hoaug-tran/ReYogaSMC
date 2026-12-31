// SPDX-License-Identifier: GPL-2.0-only
// Original work: Copyright (c) 2020 Zhen.
#include "ThinkVPC.hpp"
#include <pexpert/pexpert.h>

void ThinkVPC::updateFans() {
    const unsigned count = getProperty("Dual fan") == kOSBooleanTrue ? 2 : 1;
    auto telemetry = OSDictionary::withCapacity(3);

    for (unsigned fan = 0; fan < count; ++fan) {
        UInt32 rpm = 0;
        UInt8 control = ReYogaControl::kThinkFanControlUnavailable;
        const char *property = fan == 0 ? "Fan1RPM" : "Fan2RPM";
        const IOReturn status = readThinkFanRPM(fan, rpm, &control);
        const bool validRPM = status == kIOReturnSuccess;

        if (validRPM)
            setProperty(property, rpm, 32);
        else
            removeProperty(property);

        if (!telemetry)
            continue;
        auto reading = OSDictionary::withCapacity(2);

        if (reading) {
            if (validRPM)
                ReYogaProperty::setNumber(reading, "RPM", rpm, 32);

            if (control != ReYogaControl::kThinkFanControlUnavailable)
                ReYogaProperty::setNumber(reading, "Control", control, 8);
            telemetry->setObject(fan == 0 ? "Fan1" : "Fan2", reading);
            reading->release();
        }
    }

    if (telemetry) {
        ReYogaProperty::setNumber(telemetry, "SensorSampleTimeMS", uptimeMilliseconds(), 64);
        setProperty("ThinkFanTelemetry", telemetry);
        telemetry->release();
    } else {
        removeProperty("ThinkFanTelemetry");
    }
}

bool ThinkVPC::updateFanControl(UInt32 status, bool logChanges) {
    if (evaluateIntegerParam(getThermalControl, &thermalstate, status) != kIOReturnSuccess) {
        AlwaysLog(updateFailure, __func__);

        return false;
    }

    if (logChanges) {
        DebugLog(updateSuccess, __func__, thermalstate);
    }

    setProperty(fanControlPrompt, thermalstate, 32);

    return true;
}

void ThinkVPC::initPlatformControls() {
    thinkFanWatchdog = IOTimerEventSource::timerEventSource(
        this, OSMemberFunctionCast(IOTimerEventSource::Action, this, &ThinkVPC::expireThinkFanCurve));

    if (thinkFanWatchdog && workLoop->addEventSource(thinkFanWatchdog) == kIOReturnSuccess) {
        thinkFanWatchdog->enable();
        setProperty("ThinkFanCurveVersion", 1, 32);
    } else {
        OSSafeReleaseNULL(thinkFanWatchdog);
    }
}

void ThinkVPC::exitPlatformControls() {
    if (thinkFanWatchdog) {
        thinkFanWatchdog->cancelTimeout();
        thinkFanWatchdog->disable();
        workLoop->removeEventSource(thinkFanWatchdog);
        OSSafeReleaseNULL(thinkFanWatchdog);
    }
}

IOReturn ThinkVPC::renewThinkFanLease(UInt32 fan) {
    const bool running = thinkFanLease.active();
    thinkFanLease.renew(fan, ReYogaVPC::uptimeMilliseconds());

    if (running)
        return kIOReturnSuccess;
    const IOReturn armed = thinkFanWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS);

    if (armed != kIOReturnSuccess) {
        thinkFanLease.cancel(fan);
        removeProperty("ThinkFanCurveVersion");
        setProperty("ThinkFanCurveStatus", "Watchdog timer unavailable; curve writes disabled until driver restart");
    }

    return armed;
}

void ThinkVPC::recoverThinkFan(UInt32 fan) {
    UInt8 output[3]{};

    if (accessThinkFanGated(fan, ReYogaControl::kThinkFanLevelAutoRestore, output) == kIOReturnSuccess) {
        thinkFanLease.cancel(fan);

        return;
    }

    if (thinkFanWatchdog && getProperty("ThinkFanCurveVersion") && renewThinkFanLease(fan) == kIOReturnSuccess)
        setProperty("ThinkFanStatus", "Fan request failed; automatic fan restoration pending");
    else
        setProperty("ThinkFanStatus", "Fan request and BIOS Auto recovery failed; select Auto and export diagnostics");
}

IOReturn ThinkVPC::accessPlatformFanCurve(UInt32 fan, UInt32 requested, UInt8 output[3]) {
    if (!output || fan > 1 || !ReYogaControl::validThinkFanCurveLevel(requested))
        return kIOReturnBadArgument;

    if (!thinkFanWatchdog || !getProperty("ThinkFanCurveVersion") || getProperty("SafeMode") == kOSBooleanTrue)
        return kIOReturnUnsupported;

    if (fan && getProperty("Dual fan") != kOSBooleanTrue)
        return kIOReturnUnsupported;

    if (!commandGate || isInactive())
        return kIOReturnNotReady;
    struct Request {
        UInt32 fan, target;
        UInt8 *output;
    } request{fan, requested, output};

    return commandGate->runAction(
        [](OSObject *owner, void *context, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ThinkVPC *>(owner);
            auto request = static_cast<Request *>(context);

            if (self->stopping || self->isInactive())
                return kIOReturnNotAttached;

            if (!self->getProperty("ThinkFanCurveVersion"))
                return kIOReturnUnsupported;
            // Arm before the write: failed transport may still have changed the EC.
            const IOReturn armed = self->renewThinkFanLease(request->fan);

            if (armed != kIOReturnSuccess)
                return armed;

            return self->accessThinkFanGated(request->fan, request->target, request->output);
        },
        &request);
}

void ThinkVPC::expireThinkFanCurve(OSObject *, IOTimerEventSource *) {
    if (!commandGate)
        return;
    commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
        auto self = static_cast<ThinkVPC *>(owner);

        if (self->stopping || !self->thinkFanWatchdog || !self->getProperty("ThinkFanCurveVersion"))
            return kIOReturnNotAttached;
        // Asleep: leave the EC alone; the wake transition retries any failed sleep restoration.
        const bool awake = self->isFirmwareAwake();

        for (unsigned fan = 0; fan < 2; ++fan) {
            if (!awake || !self->thinkFanLease.expired(fan, ReYogaVPC::uptimeMilliseconds()))
                continue;
            UInt8 output[3]{};

            if (self->accessThinkFanGated(fan, ReYogaControl::kThinkFanLevelAutoRestore, output) == kIOReturnSuccess) {
                self->thinkFanLease.cancel(fan);
                self->setProperty("ThinkFanCurveStatus", "Watchdog confirmed BIOS Auto");
            } else {
                self->setProperty("ThinkFanStatus", "Curve watchdog: automatic fan restoration pending");
            }
        }

        if (self->thinkFanLease.active() &&
            self->thinkFanWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS) != kIOReturnSuccess) {
            self->removeProperty("ThinkFanCurveVersion");
            self->setProperty("ThinkFanCurveStatus",
                              "Watchdog timer unavailable; curve writes disabled until driver restart");
            bool restored = true;

            for (unsigned fan = 0; fan < 2; ++fan) {
                if (!self->thinkFanLease.deadline[fan])
                    continue;
                UInt8 output[3]{};

                if (awake && self->accessThinkFanGated(fan, ReYogaControl::kThinkFanLevelAutoRestore, output) ==
                                 kIOReturnSuccess)
                    self->thinkFanLease.cancel(fan);
                else
                    restored = false;
            }

            self->setProperty(
                "ThinkFanStatus",
                restored
                    ? "Watchdog timer failed; BIOS Auto restored. Restart the driver before using Custom Curve."
                    : "Watchdog timer and BIOS Auto recovery failed; select Auto and export diagnostics. Curve writes are disabled.");
        }

        return kIOReturnSuccess;
    });
}

IOReturn ThinkVPC::accessPlatformFan(UInt32 fan, UInt32 requested, UInt8 output[3]) {
    if (!output || fan > 1 ||
        (requested != ReYogaControl::kThinkFanQueryRPM && !ReYogaControl::validThinkFanLevel(requested)))
        return kIOReturnBadArgument;

    if (getProperty("SafeMode") == kOSBooleanTrue)
        return kIOReturnUnsupported;
    int bootArgument = 0;

    if (requested == 0 && !PE_parse_boot_argn("-reyfanstop", &bootArgument, sizeof(bootArgument)))
        return kIOReturnNotPermitted;

    if (!commandGate || isInactive())
        return kIOReturnNotReady;
    struct Request {
        UInt32 fan;
        UInt32 target;
        UInt8 *output;
    } request{fan, requested, output};

    return commandGate->runAction(
        [](OSObject *owner, void *context, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ThinkVPC *>(owner);
            auto request = static_cast<Request *>(context);

            if (self->stopping || self->isInactive())
                return kIOReturnNotAttached;

            // After sleep or shutdown preparation the EC belongs to firmware; even a query moves the fan selector.
            if (!self->isFirmwareAwake())
                return kIOReturnNotReady;
            bool controlWritten = false;
            const IOReturn status =
                self->accessThinkFanGated(request->fan, request->target, request->output, &controlWritten);

            if (status == kIOReturnSuccess && request->target != ReYogaControl::kThinkFanQueryRPM)
                self->thinkFanLease.cancel(request->fan);
            else if (status != kIOReturnSuccess && controlWritten)
                self->recoverThinkFan(request->fan);

            return status;
        },
        &request);
}

IOReturn ThinkVPC::accessThinkFanGated(UInt32 fan, UInt32 requested, UInt8 output[3], bool *controlWritten) {
    // Only a reviewed service configuration may declare the EC selector layout.
    const bool hasSelector = getProperty("Dual fan") == kOSBooleanTrue;

    if (fan && !hasSelector)
        return kIOReturnUnsupported;
    IOReturn transport = kIOReturnSuccess;
    unsigned failedOffset = 0;
    const char *failedOperation = "readback";
    const auto result = ReYogaControl::transactThinkFan(
        fan, requested, output, hasSelector, thinkFans,
        [&](unsigned offset, UInt8 &value) {
            const IOReturn status = method_re1b(offset, &value, false);

            if (status != kIOReturnSuccess) {
                transport = status;
                failedOffset = offset;
                failedOperation = "read";
            }

            return status == kIOReturnSuccess;
        },
        [&](unsigned offset, UInt8 value) {
            // A failed transport can still have reached the EC; without write access nothing is sent.
            if (controlWritten && offset == ReYogaControl::kThinkFanControlOffset && (ECAccessCap & ECWriteCap))
                *controlWritten = true;
            const IOReturn status = method_we1b(offset, value, false);

            if (status != kIOReturnSuccess) {
                transport = status;
                failedOffset = offset;
                failedOperation = "write";
            }

            return status == kIOReturnSuccess;
        });
    setProperty("ThinkFanAccessFailed", thinkFans.selectorRestorePending);
    IOReturn status = kIOReturnSuccess;

    switch (result) {
    case ReYogaControl::ThinkFanResult::ok:
        removeProperty("ThinkFanStatus");
        break;
    case ReYogaControl::ThinkFanResult::invalid:
        status = kIOReturnBadArgument;
        break;
    case ReYogaControl::ThinkFanResult::restoreFailed:
        setProperty("ThinkFanStatus", "Fan selector restoration pending; Auto recovery will retry with readback");
        status = kIOReturnIOError;
        break;
    default:
        status = transport != kIOReturnSuccess ? transport : kIOReturnIOError;
        break;
    }

    const bool poll = requested == ReYogaControl::kThinkFanQueryRPM;
    const bool changed = poll && thinkFans.pollStatusChanged(fan, static_cast<unsigned>(status));

    if (status != kIOReturnSuccess && (!poll || changed))
        AlwaysLog("ThinkFan %u target 0x%x failed 0x%x (transport 0x%x, %s @ 0x%02x, result %u)", fan, requested,
                  status, transport, failedOperation, failedOffset, static_cast<unsigned>(result));
    else if (changed)
        AlwaysLog("ThinkFan %u polling recovered", fan);

    return status;
}

IOReturn ThinkVPC::readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control) {
    if (control)
        *control = ReYogaControl::kThinkFanControlUnavailable;
    UInt8 sample[3]{};
    const IOReturn status = accessThinkFan(fan, ReYogaControl::kThinkFanQueryRPM, sample);

    if (status == kIOReturnSuccess) {
        if (control)
            *control = sample[2];
        rpm = ReYogaControl::thinkFanRPM(sample[0], sample[1]);

        return rpm != ReYogaControl::kThinkFanRPMUnavailable ? kIOReturnSuccess : kIOReturnUnderrun;
    }

    if (fan != 0 || !commandGate)
        return status;

    return commandGate->runAction(
        [](OSObject *owner, void *context, void *, void *, void *) -> IOReturn {
            auto self = static_cast<ThinkVPC *>(owner);

            if (self->stopping || self->isInactive() || self->getProperty("SafeMode") == kOSBooleanTrue ||
                self->thinkFans.selectorRestorePending)
                return kIOReturnNotReady;

            if (!self->ec || self->ec->validateObject("HSPD") != kIOReturnSuccess)
                return kIOReturnUnsupported;
            UInt32 raw = 0;
            const IOReturn result = self->ec->evaluateInteger("HSPD", &raw);

            if (result != kIOReturnSuccess)
                return result;

            if (raw >= ReYogaControl::kThinkFanRPMUnavailable)
                return kIOReturnUnderrun;
            *static_cast<UInt32 *>(context) = raw;

            return kIOReturnSuccess;
        },
        &rpm);
}

void ThinkVPC::restorePlatformFans() {
    if (!commandGate || getProperty("SafeMode") == kOSBooleanTrue)
        return;
    commandGate->runAction([](OSObject *owner, void *, void *, void *, void *) -> IOReturn {
        auto self = static_cast<ThinkVPC *>(owner);

        if (!ReYogaControl::restoreThinkFanSelector(
                self->thinkFans,
                [&](unsigned offset, UInt8 &value) { return self->method_re1b(offset, &value) == kIOReturnSuccess; },
                [&](unsigned offset, UInt8 value) { return self->method_we1b(offset, value) == kIOReturnSuccess; })) {
            self->setProperty("ThinkFanAccessFailed", true);
            self->setProperty("ThinkFanStatus", "Fan selector recovery failed; automatic restoration remains pending");

            return kIOReturnIOError;
        }

        self->setProperty("ThinkFanAccessFailed", false);
        IOReturn status = kIOReturnSuccess;

        for (unsigned fan = 0; fan < 2; ++fan) {
            if (!(self->thinkFans.modifiedMask & (1U << fan)))
                continue;
            UInt8 output[3]{};
            // Cleanup also runs during stop(), after normal client access ends.
            if (self->accessThinkFanGated(fan, ReYogaControl::kThinkFanLevelAutoRestore, output) != kIOReturnSuccess) {
                status = kIOReturnIOError;
            } else {
                self->thinkFanLease.cancel(fan);
            }
        }

        if (status != kIOReturnSuccess)
            self->setProperty("ThinkFanStatus", "Automatic fan restoration failed; inspect firmware and restart");

        return status;
    });
}
