# SPDX-License-Identifier: GPL-2.0-only
"""Replay production IdeaVPC control requests, battery modes and Fn Lock against firmware stubs."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]

FIXTURE = r'''
#include "ReYogaSMC/ControlValidation.hpp"
#include "ReYogaSMC/Platform/LegionCustomLimits.hpp"
#include <cassert>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
using UInt64 = std::uint64_t;
using UInt32 = std::uint32_t;
using UInt8 = std::uint8_t;
#define LIBKERN_CONSUMED
using IOReturn = std::int32_t;
constexpr IOReturn kIOReturnSuccess = 0;
constexpr IOReturn kIOReturnIOError = -1;
constexpr IOReturn kIOReturnUnsupported = -2;
constexpr IOReturn kIOReturnBadArgument = -3;
constexpr IOReturn kIOReturnNotReady = -4;
constexpr IOReturn kIOReturnBusy = -5;
#define OSDynamicCast(type, value) dynamic_cast<type *>(static_cast<OSObject *>(value))
#define AlwaysLog(...) ((void)0)
#define DebugLog(...) ((void)0)
static unsigned sleeps = 0;
static void IOSleep(UInt32) { ++sleeps; }

struct OSObject {
    int references = 1;
    virtual ~OSObject() { assert(references == 0); }
    void retain() { ++references; }
    void release() { assert(references > 0); if (--references == 0) delete this; }
    virtual bool isEqualTo(const OSObject *other) const { return this == other; }
};
struct OSString : OSObject {
    std::string value;
    explicit OSString(std::string text) : value(text) {}
    static OSString *withCString(const char *text) { return new OSString(text); }
    unsigned getLength() const { return static_cast<unsigned>(value.size()); }
    const char *getCStringNoCopy() const { return value.c_str(); }
};
struct OSNumber : OSObject {
    UInt64 value;
    explicit OSNumber(UInt64 number) : value(number) {}
    static OSNumber *withNumber(UInt64 number, unsigned) { return new OSNumber(number); }
    UInt32 unsigned32BitValue() const { return static_cast<UInt32>(value); }
    UInt64 unsigned64BitValue() const { return value; }
    bool isEqualTo(const OSObject *other) const override {
        auto number = dynamic_cast<const OSNumber *>(other);
        return number && value == number->value;
    }
};
struct OSBoolean : OSObject { bool value; explicit OSBoolean(bool flag) : value(flag) {} };
OSBoolean *kOSBooleanTrue = new OSBoolean(true), *kOSBooleanFalse = new OSBoolean(false);
struct OSDictionary : OSObject {
    std::map<std::string, OSObject *> objects;
    static OSDictionary *withCapacity(unsigned) { return new OSDictionary; }
    ~OSDictionary() override { for (const auto &entry : objects) entry.second->release(); }
    OSObject *getObject(const char *key) const {
        auto found = objects.find(key);
        return found == objects.end() ? nullptr : found->second;
    }
    bool setObject(const char *key, OSObject *object) {
        object->retain();
        removeObject(key);
        objects[key] = object;
        return true;
    }
    void removeObject(const char *key) {
        auto object = getObject(key);
        if (object) { objects.erase(key); object->release(); }
    }
};
namespace ReYogaProperty {
// PROPERTY_HELPERS
}
namespace ReYogaControl {
// CONTROL_FUNCTIONS
}

static const char *fullFanPrompt = "FanFullSpeed";
static const char *fanRampPrompt = "FanCurveRamp";
static const char *conservationPrompt = "ConservationMode";
static const char *rapidChargePrompt = "RapidChargeMode";
static const char *yLogoPrompt = "YLogoStatus";
static const char *portLightingPrompt = "PortLighting";
static const char *backlightPrompt = "BacklightLevel";
static const char *FnKeyPrompt = "FnlockMode";
static const char *batteryPrompt = "Battery";
enum { BMCMD0_CONSERVATION_ON = 3, BMCMD0_CONSERVATION_OFF = 5, BMCMD0_RAPIDCHARGE_ON = 7, BMCMD0_RAPIDCHARGE_OFF = 8 };
enum { HACMD_FNLOCK_ON = 0xe, HACMD_FNLOCK_OFF = 0xf };
static const char *setBatteryMode = "SBMC", *setKeyboardMode = "SALS";

struct ACPI {
    IOReturn evaluateInteger(const char *, UInt32 *) { return kIOReturnUnsupported; }
};
struct GameZone {
    UInt32 mode{2};
    bool getThermalMode(UInt32 *out) { *out = mode; return true; }
    OSObject *getProperty(const char *) { return nullptr; }
};

struct IdeaVPC {
    OSDictionary registry;
    ACPI *ec{nullptr};
    GameZone zone, *wmig{&zone};
    bool gzSmartFanCap{true}, gzCoolingRefused{false};
    bool powerLimitsSaved{false}, wmiFanManualModified{false}, cpuLimitDiagValid{true};
    UInt8 kbdBacklightType{0};
    bool conservationMode{false}, rapidChargeMode{false}, rapidChargeCap{true};
    bool FnlockCap{true}, FnlockMode{false};
    static constexpr unsigned kBatteryOffReads = 3;
    static constexpr UInt32 kBatteryOffDelayMS = 50;

    // Firmware state and faults.
    bool fwConservation{false}, fwRapid{false}, fwFnLock{false};
    bool ignoresRapidOff{false}, ignoresFnLock{false}, batteryReadFails{false}, backlightReadFails{false};
    unsigned rapidOffLag{0}, batteryCommands{0}, notifications{0}, setCalls{0}, updates{0};
    // What setControl returns, and what the refresh after it publishes under readKey.
    IOReturn setStatus{kIOReturnSuccess};
    OSObject *readback{nullptr};
    std::string readKey;

    IdeaVPC() { registry.references = 1; }
    ~IdeaVPC() { registry.references = 0; }

    OSObject *getProperty(const char *key) { return registry.getObject(key); }
    void setProperty(const char *key, OSObject *value) { registry.setObject(key, value); }
    void setProperty(const char *key, bool value) { registry.setObject(key, value ? kOSBooleanTrue : kOSBooleanFalse); }
    void setProperty(const char *key, UInt64 value, unsigned) {
        auto number = new OSNumber(value);
        registry.setObject(key, number);
        number->release();
    }
    void removeProperty(const char *key) { registry.removeObject(key); }
    void updateFeatureStatus() {}
    void updateAll() {
        ++updates;
        if (readback) registry.setObject(readKey.c_str(), readback);
    }
    IOReturn setControl(const char *, OSObject *) { ++setCalls; return setStatus; }
    IOReturn evaluateIntegerParam(const char *method, UInt32 *result, UInt32 command) {
        if (result) *result = 0;
        if (method == setKeyboardMode) {
            if (!ignoresFnLock) fwFnLock = command == HACMD_FNLOCK_ON;
            return kIOReturnSuccess;
        }
        ++batteryCommands;
        if (command == BMCMD0_CONSERVATION_ON) fwConservation = true;
        if (command == BMCMD0_CONSERVATION_OFF) fwConservation = false;
        if (command == BMCMD0_RAPIDCHARGE_ON) fwRapid = true;
        if (command == BMCMD0_RAPIDCHARGE_OFF && !ignoresRapidOff && !rapidOffLag) fwRapid = false;
        return kIOReturnSuccess;
    }
    bool updateBattery(bool) {
        if (batteryReadFails) return false;
        conservationMode = fwConservation;
        rapidChargeMode = fwRapid;
        if (rapidOffLag && !--rapidOffLag) fwRapid = false;
        return true;
    }
    bool updateKeyboard(bool) { FnlockMode = fwFnLock; setProperty(FnKeyPrompt, FnlockMode); return !backlightReadFails; }
    void notifyBattery() {}
    void notifyClient(UInt32, bool on) { ++notifications; assert(on == fwFnLock); }
    bool toggleBatteryMode(bool &current, bool &other, bool (IdeaVPC::*disableOther)(), UInt32 defaultOn,
                           UInt32 defaultOff, const char *acpiOn, const char *acpiOff, const char *prompt,
                           bool emitBatteryNotification);
    bool toggleConservation();
    bool toggleRapidCharge();
    bool setFnLock(bool enable);
    void controlRequest(OSDictionary *request);

    OSDictionary *send(const char *key, OSObject *value, UInt32 profile = 0) {
        auto request = new OSDictionary;
        ReYogaProperty::setOwned(request, "Property", new OSString(key));
        ReYogaProperty::setOwned(request, "RequestID", new OSString("id"));
        ReYogaProperty::setOwned(request, "Value", value);
        if (profile) ReYogaProperty::setOwned(request, "PowerProfile", new OSNumber(profile));
        controlRequest(request);
        request->release();
        return static_cast<OSDictionary *>(getProperty("LastControlResult"));
    }
    void publish(const char *key, OSObject *value) {
        if (readback) readback->release();
        readback = value;
        readKey = key;
    }
};

// PRODUCTION

static std::string text(OSDictionary *result, const char *key) {
    auto string = ReYogaProperty::get<OSString>(result, key);
    return string ? string->value : "";
}
static IOReturn statusOf(OSDictionary *result) {
    return static_cast<IOReturn>(ReYogaProperty::get<OSNumber>(result, "Status")->value);
}
static OSBoolean *boolean(bool value) {
    auto flag = value ? kOSBooleanTrue : kOSBooleanFalse;
    flag->retain();
    return flag;
}

static void testPowerProfile() {
    IdeaVPC vpc;
    vpc.publish("CPUBoostPower", new OSNumber(75));
    // The mode the value was chosen in is gone: nothing reaches the firmware.
    auto result = vpc.send("CPUBoostPower", new OSNumber(75), 3);
    assert(vpc.setCalls == 0 && statusOf(result) == kIOReturnNotReady && text(result, "Code") == "not_ready");
    assert(statusOf(vpc.send("CPUTempLimit", new OSNumber(95), 0xFF)) == kIOReturnNotReady && vpc.setCalls == 0);
    result = vpc.send("CPUBoostPower", new OSNumber(75), 2);
    assert(vpc.setCalls == 1 && statusOf(result) == kIOReturnSuccess);
    // Without a mode in the request, or for other controls, there is no check.
    vpc.send("CPUBoostPower", new OSNumber(75));
    vpc.send("SmartFanMode", new OSNumber(2), 3);
    assert(vpc.setCalls == 3);
    vpc.publish("", new OSNumber(0));
}

static void testResults() {
    IdeaVPC vpc;
    vpc.setStatus = kIOReturnBusy;
    auto result = vpc.send("Fan1TargetRPM", new OSNumber(2400));
    assert(text(result, "Code") == "busy" && text(result, "Stage") == "validation");

    // A numeric Full Speed request matches its Boolean readback.
    vpc.setStatus = kIOReturnSuccess;
    vpc.publish(fullFanPrompt, boolean(true));
    assert(statusOf(vpc.send(fullFanPrompt, new OSNumber(1))) == kIOReturnSuccess);
    // Only a refused "on" is explained by the power profile.
    vpc.gzCoolingRefused = true;
    assert(text(vpc.send(fullFanPrompt, boolean(false)), "Code") == "fan_state_unchanged");
    vpc.publish(fullFanPrompt, boolean(false));
    assert(text(vpc.send(fullFanPrompt, boolean(true)), "Code") == "firmware_mode_ignored");
    vpc.publish("Other", boolean(false));
    vpc.removeProperty(fullFanPrompt);
    assert(text(vpc.send(fullFanPrompt, boolean(true)), "Code") == "fan_state_unknown");

    // Battery command details belong to the request that sent them.
    vpc.setProperty("BatteryCommand", 3, 32);
    vpc.setProperty("BatteryCommandResult", 1, 32);
    vpc.publish(conservationPrompt, boolean(true));
    result = vpc.send(conservationPrompt, boolean(true));
    assert(statusOf(result) == kIOReturnSuccess && !result->getObject("BatteryCommand") &&
           !result->getObject("BatteryCommandResult"));

    // A lighting owner the firmware did not keep is a final failure, whatever the next poll reads.
    vpc.setProperty("LightingControlOwner", 0, 32);
    vpc.publish(yLogoPrompt, boolean(false));
    result = vpc.send(yLogoPrompt, boolean(true));
    assert(text(result, "Code") == "lighting_owner_mismatch" && result->getObject("ReadbackPending") == kOSBooleanFalse);

    // A result never keeps the one before it.
    vpc.setStatus = kIOReturnUnsupported;
    vpc.send("LastControlResult", new OSNumber(1));
    assert(!vpc.send("LastControlResult", new OSNumber(1))->getObject("Actual"));

    // The on/off backlight interface has no command for the brighter level.
    vpc.setStatus = kIOReturnSuccess;
    vpc.publish(backlightPrompt, new OSNumber(1));
    assert(statusOf(vpc.send(backlightPrompt, new OSNumber(2))) == kIOReturnSuccess);
    assert(statusOf(vpc.send(backlightPrompt, new OSNumber(0))) == kIOReturnIOError);
    vpc.kbdBacklightType = 4;
    assert(statusOf(vpc.send(backlightPrompt, new OSNumber(2))) == kIOReturnIOError);

    // A refused CPU limit still refreshes a reading that was dropped.
    vpc.setStatus = kIOReturnBadArgument;
    const unsigned updates = vpc.updates;
    vpc.send("CPUTempLimit", new OSNumber(200));
    assert(vpc.updates == updates);
    vpc.cpuLimitDiagValid = false;
    vpc.send("CPUTempLimit", new OSNumber(200));
    assert(vpc.updates == updates + 1);
    vpc.publish("", new OSNumber(0));
}

static void testBatteryModes() {
    IdeaVPC vpc;
    // The other mode gets time to read as off before the new one is set.
    vpc.fwRapid = vpc.rapidChargeMode = true;
    vpc.rapidOffLag = 2;
    assert(vpc.toggleConservation() && vpc.fwConservation && !vpc.fwRapid && sleeps <= 2);
    assert(vpc.toggleConservation() && !vpc.fwConservation);
    vpc.fwRapid = vpc.rapidChargeMode = true;
    vpc.ignoresRapidOff = true;
    // Firmware that still shows the old mode gets the request, and its own readback decides.
    assert(vpc.toggleConservation() && vpc.fwConservation && vpc.fwRapid);
    assert(vpc.toggleConservation() && !vpc.fwConservation);
    vpc.batteryReadFails = true;
    vpc.rapidChargeMode = true;
    assert(!vpc.toggleConservation() && !vpc.fwConservation);
    // Firmware that withdrew the capability is not asked to turn it on, but can still turn it off.
    vpc.batteryReadFails = vpc.fwRapid = vpc.rapidChargeMode = false;
    vpc.setProperty("ConservationCapability", false);
    const unsigned commands = vpc.batteryCommands;
    assert(!vpc.toggleConservation() && vpc.batteryCommands == commands);
    vpc.fwConservation = vpc.conservationMode = true;
    assert(vpc.toggleConservation() && !vpc.fwConservation);
}

static void testFnLock() {
    IdeaVPC vpc;
    assert(vpc.setFnLock(true) && vpc.notifications == 1);
    // A backlight that cannot be read does not hide the change.
    vpc.backlightReadFails = true;
    assert(vpc.setFnLock(false) && vpc.notifications == 2 && vpc.setFnLock(true) && vpc.notifications == 3);
    vpc.ignoresFnLock = true;
    assert(vpc.setFnLock(false) && vpc.notifications == 3 && vpc.getProperty(FnKeyPrompt) == kOSBooleanTrue);
}

int main() {
    testPowerProfile();
    testResults();
    testBatteryModes();
    testFnLock();
    kOSBooleanTrue->references = kOSBooleanFalse->references = 0;
}
'''


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class IdeaVPCControlRequestTests(unittest.TestCase):
    def test_requests_battery_modes_and_fn_lock(self):
        header = (ROOT / 'ReYogaSMC/ControlRequest.hpp').read_text(encoding='utf-8')
        common = (ROOT / 'ReYogaSMC/common.h').read_text(encoding='utf-8')
        controls = (ROOT / 'ReYogaSMC/Platform/IdeaVPCControls.cpp').read_text(encoding='utf-8')
        helpers = '\n'.join(
            'template <typename ' + parameters + '>\n' + function(common, signature)
            for parameters, signature in (
                ('Value, typename Key', 'inline Value *get('),
                ('Key', 'inline bool setOwned('),
                ('Key', 'inline bool setString('),
                ('Key', 'inline bool setBoolean('),
                ('Key', 'inline bool setNumber('),
            )
        )
        request = '\n'.join(
            (
                function(header, 'struct ControlEnvelope') + ';',
                function(header, 'inline bool parseControlEnvelope('),
                function(header, 'inline OSDictionary *makeControlResult('),
            )
        )
        production = '\n'.join(
            function(controls, 'bool IdeaVPC::' + name + '(')
            for name in ('toggleBatteryMode', 'toggleConservation', 'toggleRapidCharge', 'setFnLock')
        ) + function(controls, 'void IdeaVPC::controlRequest(')
        fixture = (
            FIXTURE.replace('// PROPERTY_HELPERS', helpers)
            .replace('// CONTROL_FUNCTIONS', request)
            .replace('// PRODUCTION', production)
        )

        with tempfile.TemporaryDirectory() as folder:
            source = pathlib.Path(folder) / 'ideavpc-control-request.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(folder) / 'ideavpc-control-request.exe'
            sanitizers = ['-fsanitize=address,undefined', '-fno-omit-frame-pointer'] if sys.platform != 'win32' else []
            build = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    '-std=c++14',
                    '-Wall',
                    '-Wextra',
                    *sanitizers,
                    '-I',
                    str(ROOT),
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
