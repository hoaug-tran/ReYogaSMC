# SPDX-License-Identifier: GPL-2.0-only
"""Replay production lease entry and expiry methods with a controllable clock/EC."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import kernel_sources, function
except ImportError:
    from source_tools import kernel_sources, function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class CurveWatchdogTests(unittest.TestCase):
    def test_expiry_failure_retry_and_independent_fans(self):
        production = kernel_sources('ThinkVPC')
        bodies = []
        for signature in (
            'IOReturn ThinkVPC::renewThinkFanLease(',
            'IOReturn ThinkVPC::accessPlatformFanCurve(',
            'void ThinkVPC::expireThinkFanCurve(',
        ):
            bodies.append(function(production, signature))
        base = kernel_sources('ReYogaVPC')
        bodies.extend(
            function(base, signature)
            for signature in ('IOReturn ReYogaVPC::accessThinkFanCurve(', 'IOReturn ReYogaVPC::accessPlatformFanCurve(')
        )
        fixture = r'''
#include "ReYogaSMC/ControlValidation.hpp"
#include <cassert>
#include <cstring>
using UInt32 = unsigned; using UInt8 = unsigned char; using IOReturn = int;
constexpr int kIOReturnSuccess=0, kIOReturnBadArgument=1, kIOReturnUnsupported=2, kIOReturnNotReady=3;
constexpr int kIOReturnNotAttached=4, kIOReturnNoResources=5;
void *const kOSBooleanTrue = reinterpret_cast<void *>(1);
struct OSObject {};
struct IOTimerEventSource { unsigned arms=0; IOReturn status=kIOReturnSuccess; IOReturn setTimeoutMS(unsigned) { ++arms; return status; } };
struct Gate {
    OSObject *owner;
    using Action = IOReturn (*)(OSObject *, void *, void *, void *, void *);
    IOReturn runAction(Action action, void *context=nullptr) { return action(owner, context, nullptr, nullptr, nullptr); }
};
static unsigned long long nowMS=0;
struct ReYogaVPC {
    static unsigned long long uptimeMilliseconds() { return nowMS; }
    IOReturn accessThinkFanCurve(UInt32, UInt32, UInt8 *);
    virtual IOReturn accessPlatformFanCurve(UInt32, UInt32, UInt8 *);
};
struct ThinkVPC : OSObject {
    IOTimerEventSource timer; IOTimerEventSource *thinkFanWatchdog=&timer;
    Gate gate{this}; Gate *commandGate=&gate;
    ReYogaControl::ThinkFanLease thinkFanLease;
    bool safe=false, dual=true, inactive=false, fail=false, think=true, stopping=false, curveSupported=true, awake=true;
    unsigned failMask=0;
    unsigned levels[2]{0x84,0x84}, writes=0, warnings=0;
    void *metaCast(const char *) { return think ? this : nullptr; }
    void *getProperty(const char *key) {
        return (!strcmp(key,"SafeMode") ? safe : !strcmp(key,"ThinkFanCurveVersion") ? curveSupported : dual) ? kOSBooleanTrue : nullptr;
    }
    bool isInactive() { return inactive; }
    bool isFirmwareAwake() const { return awake; }
    void setProperty(const char *, const char *) { ++warnings; }
    void removeProperty(const char *key) { if (!strcmp(key,"ThinkFanCurveVersion")) curveSupported=false; }
    IOReturn accessThinkFanGated(unsigned fan, unsigned target, UInt8 *) {
        ++writes; levels[fan]=target; return fail || (failMask & (1U << fan)) ? kIOReturnNotReady : kIOReturnSuccess;
    }
    IOReturn renewThinkFanLease(UInt32);
    IOReturn accessPlatformFanCurve(UInt32, UInt32, UInt8 *);
    void expireThinkFanCurve(OSObject *, IOTimerEventSource *);
};
// PRODUCTION
int main() {
    UInt8 output[3]{}; ThinkVPC device;
    device.stopping=true;
    assert(device.accessPlatformFanCurve(0,7,output)==kIOReturnNotAttached && device.writes==0);
    device.expireThinkFanCurve(nullptr,nullptr);assert(device.writes==0 && device.timer.arms==0);
    device.stopping=false;
    assert(device.accessPlatformFanCurve(0,0,output)==kIOReturnBadArgument && device.writes==0);
    const unsigned invalidLevels[] {8U, 0x40U, 0x80U, 0x84U, 0x100U};
    for (auto level : invalidLevels)
        assert(device.accessPlatformFanCurve(0,level,output)==kIOReturnBadArgument && device.writes==0);
    assert(device.accessPlatformFanCurve(2,7,output)==kIOReturnBadArgument && device.writes==0);
    assert(device.accessPlatformFanCurve(0,7,nullptr)==kIOReturnBadArgument && device.writes==0);
    ReYogaVPC unsupported;
    assert(unsupported.accessThinkFanCurve(0,4,output)==kIOReturnUnsupported);
    device.thinkFanWatchdog=nullptr;
    assert(device.accessPlatformFanCurve(0,4,output)==kIOReturnUnsupported && device.writes==0);
    device.thinkFanWatchdog=&device.timer; device.inactive=true;
    assert(device.accessPlatformFanCurve(0,4,output)==kIOReturnNotReady && device.writes==0);
    device.inactive=false;
    device.safe=true;
    assert(device.accessPlatformFanCurve(0,4,output)==kIOReturnUnsupported && device.writes==0);
    device.safe=false; device.dual=false;
    assert(device.accessPlatformFanCurve(1,4,output)==kIOReturnUnsupported && device.writes==0);
    device.dual=true;
    assert(device.accessPlatformFanCurve(0,4,output)==0);
    assert(device.timer.arms==1);
    nowMS=1000; assert(device.accessPlatformFanCurve(1,7,output)==0);
    assert(device.timer.arms==1); // Renewals must not postpone the watchdog's tick.
    nowMS=6000; device.fail=true;
    device.expireThinkFanCurve(nullptr,nullptr);
    assert(device.thinkFanLease.expired(0,nowMS) && device.warnings==1);
    assert(device.levels[1]==7);
    device.fail=false; nowMS=6100;
    device.expireThinkFanCurve(nullptr,nullptr);
    assert(device.levels[0]==0x84 && device.thinkFanLease.deadline[0]==0);
    assert(device.thinkFanLease.deadline[1]!=0);
    nowMS=7000; device.expireThinkFanCurve(nullptr,nullptr);
    assert(device.levels[1]==0x84 && !device.thinkFanLease.active());
    device.fail=true; nowMS=8000;
    assert(device.accessPlatformFanCurve(0,7,output)!=0 && device.thinkFanLease.active());
    device.fail=false; nowMS=14000; device.expireThinkFanCurve(nullptr,nullptr);
    assert(device.levels[0]==0x84 && !device.thinkFanLease.active());

    // First-arm failure cannot permit an unprotected EC write.
    ThinkVPC firstArm; firstArm.timer.status=kIOReturnNoResources;
    assert(firstArm.accessPlatformFanCurve(0,7,output)==kIOReturnNoResources);
    assert(firstArm.writes==0 && !firstArm.thinkFanLease.active() && !firstArm.curveSupported);
    firstArm.timer.status=kIOReturnSuccess;
    assert(firstArm.accessPlatformFanCurve(0,7,output)==kIOReturnUnsupported && firstArm.writes==0);

    // A failed tick rearm restores all active fans immediately, even before expiry.
    ThinkVPC rearm; nowMS=20000;
    assert(rearm.accessPlatformFanCurve(0,4,output)==0);
    assert(rearm.accessPlatformFanCurve(1,7,output)==0);
    rearm.timer.status=kIOReturnNoResources; nowMS=21000;
    rearm.expireThinkFanCurve(nullptr,nullptr);
    assert(rearm.levels[0]==0x84 && rearm.levels[1]==0x84);
    assert(!rearm.thinkFanLease.active() && !rearm.curveSupported);
    unsigned arms=rearm.timer.arms;
    rearm.expireThinkFanCurve(nullptr,nullptr);
    assert(rearm.timer.arms==arms);

    // Failed emergency Auto must retain recovery state without a busy rearm loop.
    ThinkVPC pending; nowMS=30000;
    assert(pending.accessPlatformFanCurve(0,4,output)==0);
    assert(pending.accessPlatformFanCurve(1,7,output)==0);
    pending.timer.status=kIOReturnNoResources; pending.failMask=2; nowMS=31000;
    pending.expireThinkFanCurve(nullptr,nullptr);
    assert(!pending.curveSupported && pending.thinkFanLease.deadline[0]==0);
    assert(pending.thinkFanLease.deadline[1]!=0 && pending.timer.arms==2);
    assert(pending.accessPlatformFanCurve(0,4,output)==kIOReturnUnsupported);

    // Asleep: an expired lease keeps the watchdog armed without touching the EC.
    ThinkVPC asleep; nowMS=40000;
    assert(asleep.accessPlatformFanCurve(0,4,output)==0 && asleep.writes==1);
    asleep.awake=false; nowMS=47000;
    asleep.expireThinkFanCurve(nullptr,nullptr);
    assert(asleep.writes==1 && asleep.thinkFanLease.active() && asleep.timer.arms==2);
    asleep.timer.status=kIOReturnNoResources;
    asleep.expireThinkFanCurve(nullptr,nullptr);
    assert(asleep.writes==1 && asleep.thinkFanLease.active() && !asleep.curveSupported);
}
'''.replace('// PRODUCTION', '\n'.join(bodies))
        self.run_fixture(fixture)

    def test_failed_direct_request_returns_to_auto(self):
        production = kernel_sources('ThinkVPC')
        bodies = [
            function(production, signature)
            for signature in (
                'IOReturn ThinkVPC::renewThinkFanLease(',
                'void ThinkVPC::recoverThinkFan(',
                'void ThinkVPC::expireThinkFanCurve(',
                'IOReturn ThinkVPC::accessPlatformFan(',
                'IOReturn ThinkVPC::accessThinkFanGated(',
            )
        ]
        fixture = r'''
#include "ReYogaSMC/ControlValidation.hpp"
#include <cassert>
#include <cstring>
using UInt32 = unsigned; using UInt8 = unsigned char; using IOReturn = int;
constexpr int kIOReturnSuccess=0, kIOReturnBadArgument=1, kIOReturnUnsupported=2, kIOReturnNotReady=3;
__attribute__((unused)) constexpr int kIOReturnNotAttached=4, kIOReturnNoResources=5, kIOReturnIOError=6, kIOReturnNotPermitted=7;
constexpr int kReadFault=20, kWriteFault=21;
constexpr UInt32 ECReadCap=1, ECWriteCap=2;
#define AlwaysLog(...) ((void)0)
void *const kOSBooleanTrue = reinterpret_cast<void *>(1);
bool PE_parse_boot_argn(const char *, void *, int) { return false; }
struct OSObject {};
struct IOTimerEventSource { unsigned arms=0; IOReturn status=kIOReturnSuccess; IOReturn setTimeoutMS(unsigned) { ++arms; return status; } };
struct Gate {
    OSObject *owner;
    using Action = IOReturn (*)(OSObject *, void *, void *, void *, void *);
    IOReturn runAction(Action action, void *context=nullptr) { return action(owner, context, nullptr, nullptr, nullptr); }
};
static unsigned long long nowMS=0;
struct ReYogaVPC { static unsigned long long uptimeMilliseconds() { return nowMS; } };
struct ThinkVPC : OSObject {
    IOTimerEventSource timer; IOTimerEventSource *thinkFanWatchdog=&timer;
    Gate gate{this}; Gate *commandGate=&gate;
    ReYogaControl::ThinkFanLease thinkFanLease;
    ReYogaControl::ThinkFanState thinkFans;
    bool dual=false, inactive=false, stopping=false, curveSupported=true, awake=true;
    UInt8 ECAccessCap=ECReadCap|ECWriteCap, selector=0, levels[2]{0x84,0x84};
    unsigned controlWrites=0, tachFaults=0, writeFaults=0, selectorFaults=0;
    bool writeLost=false;
    const char *fanStatus=nullptr;
    void *getProperty(const char *key) {
        return (!strcmp(key,"SafeMode") ? false : !strcmp(key,"ThinkFanCurveVersion") ? curveSupported : dual) ? kOSBooleanTrue : nullptr;
    }
    bool isInactive() { return inactive; }
    bool isFirmwareAwake() const { return awake; }
    void setProperty(const char *key, const char *value) { if (!strcmp(key,"ThinkFanStatus")) fanStatus=value; }
    void setProperty(const char *, bool) {}
    void removeProperty(const char *key) {
        if (!strcmp(key,"ThinkFanCurveVersion")) curveSupported=false;
        if (!strcmp(key,"ThinkFanStatus")) fanStatus=nullptr;
    }
    IOReturn method_re1b(unsigned offset, UInt8 *value, bool) {
        if (offset==ReYogaControl::kThinkFanSelectorOffset) {
            if (selectorFaults && selectorFaults--) return kReadFault;
            *value=selector;
        } else if (offset==ReYogaControl::kThinkFanControlOffset) *value=levels[selector&1];
        else { if (tachFaults && tachFaults--) return kReadFault; *value=0x10; }
        return kIOReturnSuccess;
    }
    IOReturn method_we1b(unsigned offset, UInt8 value, bool) {
        if (!(ECAccessCap & ECWriteCap)) return kIOReturnUnsupported;
        if (offset==ReYogaControl::kThinkFanSelectorOffset) { selector=value; return kIOReturnSuccess; }
        ++controlWrites;
        const bool fault = writeFaults && writeFaults--;
        if (!fault || !writeLost) levels[selector&1]=value;
        return fault ? kWriteFault : kIOReturnSuccess;
    }
    IOReturn renewThinkFanLease(UInt32);
    void recoverThinkFan(UInt32);
    void expireThinkFanCurve(OSObject *, IOTimerEventSource *);
    IOReturn accessPlatformFan(UInt32, UInt32, UInt8 *);
    IOReturn accessThinkFanGated(UInt32, UInt32, UInt8 *, bool *controlWritten=nullptr);
};
// PRODUCTION
int main() {
    UInt8 output[3]{0xee,0xee,0xee}; nowMS=10000;
    // A confirmed manual level stays, without a lease.
    ThinkVPC good;
    assert(good.accessPlatformFan(0,1,output)==0 && good.levels[0]==1 && good.controlWrites==1);
    assert(!good.thinkFanLease.active() && good.timer.arms==0);
    // A query or a request that fails before the control write leaves that level alone.
    good.tachFaults=1;
    assert(good.accessPlatformFan(0,ReYogaControl::kThinkFanQueryRPM,output)==kReadFault);
    good.dual=true; good.selectorFaults=1;
    assert(good.accessPlatformFan(0,5,output)==kReadFault);
    good.ECAccessCap=ECReadCap;
    assert(good.accessPlatformFan(0,5,output)==kIOReturnUnsupported);
    good.awake=false;
    assert(good.accessPlatformFan(0,5,output)==kIOReturnNotReady);
    assert(good.levels[0]==1 && good.controlWrites==1 && !good.thinkFanLease.active() && good.timer.arms==0);

    // The EC took the level but the tachometer read failed: Auto at once, original error kept.
    ThinkVPC tach; tach.tachFaults=1; output[0]=0xee;
    assert(tach.accessPlatformFan(0,1,output)==kReadFault && output[0]==0xee);
    assert(tach.levels[0]==0x84 && tach.thinkFans.modifiedMask==0 && !tach.thinkFanLease.active());

    // The EC stays busy: the watchdog keeps trying until firmware confirms Auto.
    ThinkVPC busy; busy.dual=true; busy.writeFaults=1; busy.tachFaults=2;
    busy.writeLost=false;
    assert(busy.accessPlatformFan(1,1,output)==kWriteFault);
    assert(busy.thinkFanLease.deadline[1] && !busy.thinkFanLease.deadline[0] && busy.timer.arms==1 && busy.fanStatus);
    nowMS+=ReYogaControl::kThinkFanLeaseDurationMS;
    busy.expireThinkFanCurve(nullptr,nullptr);
    assert(busy.thinkFanLease.active() && busy.timer.arms==2);
    busy.expireThinkFanCurve(nullptr,nullptr);
    assert(busy.levels[1]==0x84 && !busy.thinkFanLease.active() && busy.thinkFans.modifiedMask==0 && !busy.fanStatus);

    // An Auto request that is lost keeps being retried, and no EC access happens while asleep.
    ThinkVPC lost; assert(lost.accessPlatformFan(0,2,output)==0);
    lost.writeLost=true; lost.writeFaults=2;
    assert(lost.accessPlatformFan(0,0x84,output)==kWriteFault && lost.levels[0]==2 && lost.thinkFanLease.active());
    const unsigned writes=lost.controlWrites; lost.awake=false;
    nowMS+=ReYogaControl::kThinkFanLeaseDurationMS;
    lost.expireThinkFanCurve(nullptr,nullptr);
    assert(lost.controlWrites==writes && lost.thinkFanLease.active());
    lost.awake=true; lost.expireThinkFanCurve(nullptr,nullptr);
    assert(lost.levels[0]==0x84 && !lost.thinkFanLease.active());

    // Without a watchdog the single Auto attempt still runs and the pending fan stays recorded.
    ThinkVPC bare; bare.thinkFanWatchdog=nullptr; bare.tachFaults=2;
    assert(bare.accessPlatformFan(0,1,output)==kReadFault);
    assert(bare.levels[0]==0x84 && bare.thinkFans.modifiedMask==1 && !bare.thinkFanLease.active() && bare.fanStatus);
}
'''.replace('// PRODUCTION', '\n'.join(bodies))
        self.run_fixture(fixture)

    def run_fixture(self, fixture):
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'watchdog.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'watchdog.exe'
            result = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    '-std=c++14',
                    '-Wall',
                    '-Wextra',
                    '-Werror',
                    '-I',
                    str(ROOT),
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
