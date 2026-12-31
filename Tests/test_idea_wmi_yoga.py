# SPDX-License-Identifier: GPL-2.0-only
"""Run the Yoga posture and Super Resolution WMI handlers against scripted firmware replies."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]

PRELUDE = r'''
#include <cassert>
#include <initializer_list>
#include <map>
#include <string>
#include <vector>
using UInt32 = unsigned; using IOReturn = int;
__attribute__((unused)) constexpr int kIOReturnSuccess = 0, kIOReturnBadArgument = 1, kIOReturnNoMemory = 2, kIOReturnIOError = 3;
__attribute__((unused)) constexpr int kIOReturnNotReady = 4, kIOReturnNotAttached = 5, kIOReturnNotPermitted = 6, kFirmwareFault = 20;
#define AlwaysLog(...) ((void)0)
#define DebugLog(...) ((void)0)
#define OSDynamicCast(type, object) dynamic_cast<type *>(object)
#define OSSafeReleaseNULL(p) do { delete (p); (p) = nullptr; } while (0)
struct OSObject { virtual ~OSObject() {} };
struct OSString : OSObject {
    std::string text; OSString(const char *value) : text(value) {}
    bool isEqualTo(const char *value) const { return text == value; }
    const char *getCStringNoCopy() const { return text.c_str(); }
};
struct OSBoolean : OSObject { bool value; OSBoolean(bool v) : value(v) {} bool getValue() { return value; } };
static bool failNumber = false;
struct OSNumber : OSObject {
    static OSNumber *withNumber(unsigned long long, unsigned) { return failNumber ? nullptr : new OSNumber; }
};
'''


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class IdeaWMIYogaTests(unittest.TestCase):
    def test_posture_state_recovers_after_failed_reads(self):
        source = (ROOT / 'ReYogaSMC/WMI/IdeaWMIYoga.cpp').read_text(encoding='utf-8')
        methods = '\n'.join(
            function(source, signature)
            for signature in ('bool IdeaWMIYoga::updateYogaMode(', 'void IdeaWMIYoga::setPowerStateGated(')
        )
        fixture = PRELUDE + r'''
enum { kYogaMode_laptop = 1, kYogaMode_tablet, kYogaMode_stand, kYogaMode_tent };
constexpr int GSENSOR_DATA_WMI_UASGE_MODE = 1, kSMC_YogaEvent = 501;
const char *GSENSOR_DATA_WMI_METHOD = "", *GSENSOR_DATA_WMI_METHOD_EXT = "";
struct Firmware {
    unsigned mode = 1; IOReturn status = 0;
    IOReturn evaluateInteger(const char *, int, int, UInt32 *out, OSNumber *, bool) { *out = mode; return status; }
};
struct IdeaWMIYoga {
    Firmware firmware, *YWMI = &firmware;
    bool extension = false, stopping = false, topCaseEnabledForSleep = false;
    bool keyboard = true, touchpad = true;
    int YogaMode = kYogaMode_laptop; unsigned events = 0, topCaseWrites = 0;
    OSObject *published = nullptr;
    ~IdeaWMIYoga() { delete published; }
    void publish(OSObject *value) { delete published; published = value; }
    void setProperty(const char *, const char *value) { publish(new OSString(value)); }
    void setProperty(const char *, bool value) { publish(new OSBoolean(value)); }
    void setProperty(const char *, UInt32, int) { publish(new OSNumber); }
    OSObject *getProperty(const char *) { return published; }
    bool posture(const char *name) { auto text = OSDynamicCast(OSString, published); return text && text->isEqualTo(name); }
    void setTopCase(bool enabled) { keyboard = touchpad = enabled; ++topCaseWrites; }
    bool updateTopCase() { return keyboard == touchpad; }
    void dispatchMessage(int, void *) { ++events; }
    bool updateYogaMode();
    void setPowerStateGated(unsigned long);
};
METHODS
int main() {
    // Wake with a readable, unchanged posture: inputs off again, no extra posture event.
    IdeaWMIYoga yoga; yoga.firmware.mode = kYogaMode_tablet;
    assert(yoga.updateYogaMode() && !yoga.keyboard && yoga.events == 1);
    yoga.setPowerStateGated(0);
    assert(yoga.keyboard && yoga.touchpad);
    yoga.updateYogaMode(); // An event during sleep entry must not turn the inputs off.
    assert(yoga.keyboard);
    yoga.setPowerStateGated(1);
    assert(!yoga.keyboard && !yoga.touchpad && yoga.events == 1 && yoga.posture("Tablet"));

    for (unsigned posture : {2U, 3U, 4U}) {
        for (bool unknown : {false, true}) {
            IdeaWMIYoga dev; dev.firmware.mode = posture;
            assert(dev.updateYogaMode() && !dev.keyboard);
            dev.setPowerStateGated(0);
            dev.firmware.status = unknown ? 0 : kFirmwareFault;
            dev.firmware.mode = unknown ? 9 : posture;
            dev.setPowerStateGated(1);
            assert(dev.keyboard && dev.touchpad); // Unknown posture leaves the keyboard usable.
            dev.firmware.status = 0; dev.firmware.mode = posture;
            assert(dev.updateYogaMode());
            assert(!dev.keyboard && !dev.touchpad && dev.events == 1);
            assert(dev.posture(posture == 2 ? "Tablet" : posture == 3 ? "Stand" : "Tent"));
            const unsigned writes = dev.topCaseWrites;
            assert(dev.updateYogaMode() && dev.topCaseWrites == writes);
        }
    }

    // Opened to laptop after the failed wake: inputs stay on.
    IdeaWMIYoga opened; opened.firmware.mode = kYogaMode_tablet; opened.updateYogaMode();
    opened.setPowerStateGated(0); opened.firmware.status = kFirmwareFault; opened.setPowerStateGated(1);
    opened.firmware.status = 0; opened.firmware.mode = kYogaMode_laptop;
    assert(opened.updateYogaMode() && opened.keyboard && opened.events == 2 && !opened.topCaseEnabledForSleep);

    // A failed read outside sleep republishes the name without touching inputs the user switched.
    IdeaWMIYoga user; user.firmware.mode = kYogaMode_tablet; user.updateYogaMode();
    user.keyboard = user.touchpad = true; const unsigned writes = user.topCaseWrites;
    user.firmware.status = kFirmwareFault; assert(!user.updateYogaMode());
    user.firmware.status = 0; assert(user.updateYogaMode());
    assert(user.posture("Tablet") && user.keyboard && user.topCaseWrites == writes && user.events == 1);
}
'''.replace('METHODS', methods)
        self.run_fixture(fixture)

    def test_ec_monitor_reports_firmware_refusal(self):
        source = (ROOT / 'ReYogaSMC/WMI/IdeaWMISuperRes.cpp').read_text(encoding='utf-8')
        methods = '\n'.join(
            function(source, signature)
            for signature in (
                'IOReturn IdeaWMISuperRes::setProperties(',
                'IOReturn IdeaWMISuperRes::setPropertiesGated(',
            )
        )
        fixture = PRELUDE + r'''
constexpr int SUPER_RES_DATA_WMI_START = 2, SUPER_RES_DATA_WMI_STOP = 3, kIOClientPrivilegeAdministrator = 0;
const char *SUPER_RES_DATA_WMI_METHOD = "";
struct OSDictionary : OSObject { std::map<std::string, OSObject *> values; };
static bool failIterator = false;
struct OSCollectionIterator {
    std::vector<OSString *> keys; unsigned next = 0;
    static OSCollectionIterator *withCollection(OSDictionary *dict) {
        if (failIterator) return nullptr;
        auto i = new OSCollectionIterator;
        for (auto &pair : dict->values) i->keys.push_back(new OSString(pair.first.c_str()));
        return i;
    }
    OSObject *getNextObject() { return next < keys.size() ? keys[next++] : nullptr; }
    void release() { for (auto key : keys) delete key; delete this; }
};
namespace ReYogaProperty {
template <typename T> T *get(OSDictionary *dict, const char *key) { return dynamic_cast<T *>(dict->values[key]); }
}
struct IOUserClient { static IOReturn clientHasPrivilege(int, int) { return kIOReturnSuccess; } };
int current_task() { return 0; }
struct Firmware {
    unsigned reply = 1; IOReturn status = 0; std::vector<int> commands;
    IOReturn evaluateInteger(const char *, int, int command, UInt32 *out, OSNumber *, bool) {
        commands.push_back(command); *out = reply; return status;
    }
};
struct Gate {
    OSObject *owner;
    using Action = IOReturn (*)(OSObject *, void *, void *, void *, void *);
    IOReturn runAction(Action action, void *context) { return action(owner, context, nullptr, nullptr, nullptr); }
};
struct IdeaWMISuperRes : OSObject {
    Firmware firmware, *YWMI = &firmware; Gate gate{this}, *commandGate = &gate;
    bool stopping = false, started = false;
    bool isInactive() { return false; }
    void setProperty(const char *, OSBoolean *) { started = true; }
    void removeProperty(const char *) { started = false; }
    IOReturn setProperties(OSObject *);
    IOReturn setPropertiesGated(OSObject *);
};
METHODS
int main() {
    IdeaWMISuperRes dev; OSBoolean on(true), off(false); OSString text("true"); OSDictionary request;
    request.values["ECMonitor"] = &on;
    assert(dev.setProperties(&request) == kIOReturnSuccess && dev.started);
    dev.firmware.reply = 0;
    assert(dev.setProperties(&request) == kIOReturnIOError && !dev.started);
    dev.firmware.reply = 1; dev.firmware.status = kFirmwareFault;
    assert(dev.setProperties(&request) == kFirmwareFault && !dev.started);
    dev.firmware.status = 0; const auto sent = dev.firmware.commands.size();
    failNumber = true; assert(dev.setProperties(&request) == kIOReturnNoMemory); failNumber = false;
    failIterator = true; assert(dev.setProperties(&request) == kIOReturnNoMemory); failIterator = false;
    request.values["ECMonitor"] = &text;
    assert(dev.setProperties(&request) == kIOReturnBadArgument && dev.firmware.commands.size() == sent);
    request.values["ECMonitor"] = &off;
    assert(dev.setProperties(&request) == kIOReturnSuccess);
    assert(dev.firmware.commands.back() == SUPER_RES_DATA_WMI_STOP);
}
'''.replace('METHODS', methods)
        self.run_fixture(fixture)

    def run_fixture(self, fixture):
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'yoga.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = source.with_suffix('.exe')
            build = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    '-std=c++14',
                    '-Wall',
                    '-Werror',
                    '-Wno-sign-compare',
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
