"""Regression tests for retired IdeaVPC raw MMIO fan-curve writes and IdeaVPC BacklightTimeout."""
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


class LegionFanRetirementStaticTests(unittest.TestCase):
    def test_retired_mmio_and_write_bridge_absent_from_ideavpc(self):
        files = [
            'ReYogaSMC/Platform/IdeaVPC.hpp',
            'ReYogaSMC/Platform/IdeaVPC.cpp',
            'ReYogaSMC/Platform/IdeaVPCIdentity.cpp',
            'ReYogaSMC/Platform/IdeaVPCControls.cpp',
            'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp',
            'ReYogaSMC/Platform/IdeaVPCFan.cpp',
            'ReYogaSMC/FirmwareIdentity.hpp',
            'ReYogaSMC/ReYogaFirmwareProfiles.hpp',
        ]
        forbidden = (
            'IOMemoryDescriptor', 'writeMMIO8', 'readMMIO8', 'readMMIO16', 'mmioBase',
            'verifiedWrites', 'verified_writes', 'RYVW', 'RYFS', 'RYFA', 'RYFF', 'RYER',
            '0x52590102', 'FanWritesValidated', 'hasSystemMemoryRegion',
            'dsdtMMIOVerified', 'ECMMIORegionVerified', 'FirmwareDSDTSHA256', '0xFE00D400',
        )
        for rel in files:
            text = (ROOT / rel).read_text(encoding='utf-8')
            for token in forbidden:
                self.assertNotIn(token, text, f'{rel} must not reference retired symbol {token}')

    def test_ideavpc_fan_writes_fail_closed_and_preserve_readonly_rpm(self):
        fan_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCFan.cpp').read_text(encoding='utf-8')
        identity_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCIdentity.cpp').read_text(encoding='utf-8')
        controls_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCControls.cpp').read_text(encoding='utf-8')
        telemetry_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')

        self.assertIn('return kIOReturnUnsupported;', function(fan_src, 'IOReturn IdeaVPC::accessPlatformFan('))
        self.assertIn('return kIOReturnUnsupported;', function(fan_src, 'IOReturn IdeaVPC::accessPlatformFanCurve('))
        rpm_fn = function(fan_src, 'IOReturn IdeaVPC::readPlatformFanRPM(')
        self.assertIn('readRPM >= ReYogaControl::kMaxValidFanRPM || readRPM == 0xFFFF', rpm_fn)
        self.assertIn('return kIOReturnUnderrun;', rpm_fn)
        self.assertIn('*control = 0xff;', rpm_fn)

        self.assertIn('bridgeID == 0x52590101', identity_src)
        for cleared in ('ThinkFanProtocolVersion', 'ThinkFanAuthorizationVersion',
                        'ThinkFanCurveVersion', 'ThinkFanTelemetryVersion',
                        'CustomFanCurve', 'Dual fan', 'ThinkFanStatus'):
            self.assertIn(f'removeProperty("{cleared}")', identity_src)

        set_ctrl_fn = function(controls_src, 'IOReturn IdeaVPC::setControl(')
        for key in ('Fan1TargetRPM', 'Fan2TargetRPM', 'FanControlMode', 'CustomFanCurve'):
            self.assertIn(f'"{key}"', set_ctrl_fn)
        self.assertIn('wmig->setFanFullSpeed', set_ctrl_fn)
        self.assertIn('GAME_ZONE_WMI_SET_SMARTFAN_MODE', set_ctrl_fn)
        self.assertIn('wmig->setPowerLimit', set_ctrl_fn)
        self.assertIn('setYLogo(', set_ctrl_fn)
        self.assertIn('setPortLighting(', set_ctrl_fn)

        status_fn = function(telemetry_src, 'void IdeaVPC::updateFeatureStatus(')
        for key in ('FanControlMode', 'Fan1TargetRPM', 'Fan2TargetRPM', 'CustomFanCurve'):
            self.assertIn(f'add("{key}", false', status_fn)

    def test_ideavpc_backlight_timeout_descriptor_and_control(self):
        telemetry_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        controls_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCControls.cpp').read_text(encoding='utf-8')

        status_fn = function(telemetry_src, 'void IdeaVPC::updateFeatureStatus(')
        self.assertIn('const bool backlightAvailable = backlightCap && (kbdBacklightType != 0 || keyboardSetter) && getProperty(backlightPrompt);', status_fn)
        self.assertIn('const bool backlightTimeoutAvailable = backlightAvailable && backlightPoller && backlightWakeObserved;', status_fn)
        self.assertIn('add(backlightTimeoutPrompt, backlightTimeoutAvailable,', status_fn)

        set_ctrl_fn = function(controls_src, 'IOReturn IdeaVPC::setControl(')
        self.assertIn('if (!strcmp(key, backlightTimeoutPrompt))', set_ctrl_fn)
        self.assertIn('target > maximumBacklightTimeoutSeconds', set_ctrl_fn)
        self.assertIn('setBacklightTimeout(target)', set_ctrl_fn)

    def test_thinkpad_controls_preserved(self):
        think_src = kernel_sources('ThinkVPC')
        self.assertIn('ThinkVPC::accessPlatformFan(', think_src)
        self.assertIn('ThinkVPC::accessPlatformFanCurve(', think_src)
        self.assertIn('ThinkVPC::readPlatformFanRPM(', think_src)
        self.assertIn('backlightTimeoutPrompt', think_src)


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class LegionFanRetirementCompiledTests(unittest.TestCase):
    def test_compiled_ideavpc_fan_and_backlight_timeout_controls(self):
        production = kernel_sources('IdeaVPC')
        prod_code = '\n'.join([
            function(production, 'IOReturn IdeaVPC::accessPlatformFan('),
            function(production, 'IOReturn IdeaVPC::accessPlatformFanCurve('),
            function(production, 'IOReturn IdeaVPC::readPlatformFanRPM('),
            function(production, 'bool IdeaVPC::evaluateProfileField('),
            function(production, 'void IdeaVPC::restorePlatformFans('),
            function(production, 'bool IdeaVPC::applyFanFullSpeed('),
            function(production, 'IOReturn IdeaVPC::setControl('),
        ])

        fixture = r'''
#include "ReYogaSMC/FirmwareIdentity.hpp"
#include "ReYogaSMC/SensorDescriptors.hpp"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

#ifndef __APPLE__
static const char *strnstr(const char *haystack, const char *needle, size_t len) {
    const size_t nlen = strlen(needle);
    if (nlen == 0) return haystack;
    for (size_t i = 0; i + nlen <= len && haystack[i]; ++i) {
        if (!strncmp(haystack + i, needle, nlen)) return haystack + i;
    }
    return nullptr;
}
#endif

using UInt32 = uint32_t;
using UInt64 = uint64_t;
using UInt8 = uint8_t;
using IOReturn = int;

constexpr int kIOReturnSuccess = 0;
constexpr int kIOReturnBadArgument = 1;
constexpr int kIOReturnUnsupported = 2;
constexpr int kIOReturnNotReady = 3;
constexpr int kIOReturnIOError = 5;
constexpr int kIOReturnUnderrun = 6;

enum {
    GAME_ZONE_WMI_CAP_SMARTFAN = 0x2B,
    GAME_ZONE_WMI_GET_SMARTFAN_MODE = 0x2D,
    GAME_ZONE_WMI_SET_SMARTFAN_MODE = 0x2C,
    GAME_ZONE_WMI_CAP_FAN_COOLING = 0x0C,
    GAME_ZONE_WMI_GET_FAN_ONE = 0x3A,
    GAME_ZONE_WMI_GET_FAN_TWO = 0x3B,
    GAME_ZONE_WMI_SET_OVER_DRIVE = 0x33,
    GAME_ZONE_WMI_CAP_TOUCHPAD = 0x18,
    GAME_ZONE_WMI_SET_TOUCHPAD = 0x19,
    VPCCMD_R_TOUCHPAD = 0x1B,
    VPCCMD_W_TOUCHPAD = 0x1C,
};

static const char *smartFanPrompt = "SmartFanMode";
static const char *fullFanPrompt = "FanFullSpeed";
static const char *alwaysOnUSBStatePrompt = "AlwaysOnUSBState";
static const char *backlightPrompt = "BacklightLevel";
static const char *backlightTimeoutPrompt = "BacklightTimeout";
static const char *conservationPrompt = "ConservationMode";
static const char *rapidChargePrompt = "RapidChargeMode";
static const char *overDrivePrompt = "DisplayOverDrive";
static const char *touchpadLockPrompt = "TouchpadLock";
static const char *yLogoPrompt = "YLogoStatus";
static const char *portLightingPrompt = "PortLighting";
static const char *FnKeyPrompt = "FnlockMode";

struct OSObject {
    virtual ~OSObject() = default;
};
struct OSBoolean : OSObject {
    bool val{false};
    explicit OSBoolean(bool v) : val(v) {}
    bool getValue() const { return val; }
};
static OSBoolean gBoolTrue(true);
OSObject *const kOSBooleanTrue = &gBoolTrue;

struct OSNumber : OSObject {
    UInt64 value{0};
    explicit OSNumber(UInt64 v) : value(v) {}
    UInt32 unsigned32BitValue() const { return static_cast<UInt32>(value); }
    UInt64 unsigned64BitValue() const { return value; }
};

struct OSDictionary : OSObject {
    OSDictionary *child{nullptr};
    bool isLeaf{false};
    OSObject *getObject(const char *key) const {
        if (isLeaf)
            return !strcmp(key, "Available") ? kOSBooleanTrue : nullptr;
        return child;
    }
};

template <typename T> T *OSDynamicCastImpl(OSObject *obj);
template <> OSNumber *OSDynamicCastImpl<OSNumber>(OSObject *obj) { return dynamic_cast<OSNumber *>(obj); }
template <> OSBoolean *OSDynamicCastImpl<OSBoolean>(OSObject *obj) { return dynamic_cast<OSBoolean *>(obj); }
template <> OSDictionary *OSDynamicCastImpl<OSDictionary>(OSObject *obj) { return dynamic_cast<OSDictionary *>(obj); }
#define OSDynamicCast(Type, obj) OSDynamicCastImpl<Type>(static_cast<OSObject *>(obj))

struct MockACPI {
    UInt32 ryf0{2400};
    UInt32 ryf1{2600};
    UInt32 fansRaw{31};
    bool hasRYF{true};
    IOReturn evaluateInteger(const char *name, UInt32 *out) {
        if (!out) return kIOReturnBadArgument;
        if (hasRYF && !strcmp(name, "RYF0")) { *out = ryf0; return kIOReturnSuccess; }
        if (hasRYF && !strcmp(name, "RYF1")) { *out = ryf1; return kIOReturnSuccess; }
        if (!strcmp(name, "FANS")) { *out = fansRaw; return kIOReturnSuccess; }
        return kIOReturnUnsupported;
    }
};

struct LenovoFanRange {
    UInt32 minRPM{0};
    UInt32 maxRPM{0};
    bool valid{false};
};

struct IdeaWMIGameZone {
    bool hasFanMethod{false};
    UInt32 fanCount{2};
    bool fullFan{false};
    bool fanTargetSupported[2]{false, false};
    UInt32 fanTarget[2]{0, 0};
    LenovoFanRange fanRange[2]{{1600, 5200, true}, {1700, 5400, true}};
    bool getFanSpeed(UInt32, UInt32 *) { return false; }
    bool getOtherModeFanSpeed(UInt32, UInt32 *) { return false; }
    bool getThermalMode(UInt32 *out) { if (out) *out = 2; return true; }
    bool getOtherModePowerLimit(UInt8, UInt32, UInt32[4], bool *writable, bool *customOnly) {
        if (writable) *writable = false;
        if (customOnly) *customOnly = false;
        return false;
    }
    bool setOtherModePowerLimit(UInt8, UInt32, UInt32) { return false; }
    bool supportsFanFullSpeed() const { return true; }
    bool supportsOtherModeFanFullSpeed() const { return false; }
    bool setFanFullSpeed(bool on) { fullFan = on; return true; }
    bool getFanFullSpeed(bool *on) { if (on) *on = fullFan; return true; }
    bool setOtherModeFanFullSpeed(bool) { return false; }
    bool getOtherModeFanFullSpeed(bool *) { return false; }
    bool supportsFanTarget(UInt32 fan) const { return fan < 2 && fanTargetSupported[fan]; }
    bool getFanRange(UInt32 fan, LenovoFanRange *r) const {
        if (fan >= 2 || !fanRange[fan].valid || !r) return false;
        *r = fanRange[fan];
        return true;
    }
    bool setFanTarget(UInt32 fan, UInt32 rpm) {
        if (!supportsFanTarget(fan)) return false;
        fanTarget[fan] = rpm;
        return true;
    }
    UInt32 getFanTarget(UInt32 fan) const { return fan < 2 ? fanTarget[fan] : 0; }
    bool getGameZoneData(UInt32, UInt32 *) { return false; }
    bool setGameZoneData(UInt32, UInt32) { return false; }
    bool getPowerLimit(UInt32, UInt32[4]) { return false; }
    bool setPowerLimit(UInt32, UInt32) { return false; }
};

namespace ReYogaControl {
constexpr unsigned kMaxValidFanRPM = 20000;
}

struct IdeaWMIOtherMode {
    UInt32 rpm[2]{0, 0};
    bool readable[2]{false, false};
    bool fanTargetSupported[2]{false, false};
    UInt32 fanTarget[2]{0, 0};
    LenovoFanRange fanRange[2]{{1600, 5200, true}, {1700, 5400, true}};
    bool getFanSpeed(UInt32 fan, UInt32 *out) {
        if (fan > 1 || !readable[fan] || !out) return false;
        *out = rpm[fan];
        return true;
    }
    bool getOtherModePowerLimit(UInt8, UInt32, UInt32[4], bool *writable, bool *customOnly) {
        if (writable) *writable = false;
        if (customOnly) *customOnly = false;
        return false;
    }
    bool setOtherModePowerLimit(UInt8, UInt32, UInt32) { return false; }
    bool supportsFanFullSpeed() const { return false; }
    bool setFanFullSpeed(bool) { return false; }
    bool getFanFullSpeed(bool *) { return false; }
    bool supportsFanTarget(UInt32 fan) const { return fan < 2 && fanTargetSupported[fan]; }
    bool getFanRange(UInt32 fan, LenovoFanRange *r) const {
        if (fan >= 2 || !fanRange[fan].valid || !r) return false;
        *r = fanRange[fan];
        return true;
    }
    bool setFanTarget(UInt32 fan, UInt32 target) {
        if (!supportsFanTarget(fan)) return false;
        fanTarget[fan] = target;
        return true;
    }
    UInt32 getFanTarget(UInt32 fan) const { return fan < 2 ? fanTarget[fan] : 0; }
};

class IdeaVPC {
public:
    static constexpr UInt32 maximumBacklightTimeoutSeconds = 3600;
    MockACPI mockEC;
    MockACPI *ec = &mockEC;
    MockACPI *vpc = &mockEC;
    IdeaWMIGameZone mockWMI;
    IdeaWMIGameZone *wmig = &mockWMI;
    IdeaWMIOtherMode mockWMIO;
    IdeaWMIOtherMode *wmio{nullptr};
    const ReYogaNativeProfile *nativeProfile{nullptr};
    bool safeMode{false};
    bool legionBridge{true};
    bool powerLimitsSaved{false};
    bool powerLimitsUseNative{false};
    UInt32 powerLimitsProfile{0};
    UInt32 originalPowerLimits[2]{0, 0};
    bool conservationMode{false};
    bool rapidChargeMode{false};
    bool touchpadCap{false};
    bool touchpadStateKnown{false};
    bool TouchPadEnabledHW{true};
    bool gzSmartFanCap{false};
    bool gzCustomThermalCap{false};
    bool gzTouchpadCap{false};
    bool nativePowerLimitActive{false};
    bool nativePowerLimitMask[2]{false, false};
    bool wmiFanManualModified{false};
    bool dytcSupported{false};
    UInt32 lastThermalProfile{0};
    UInt32 lastTouchpadLockProp{99};
    UInt32 ecTouchpad{1};
    UInt32 lastBacklightTimeout{0xFFFFFFFFu};
    OSDictionary featureDict;
    OSDictionary featureEntry;

    IdeaVPC() {
        featureEntry.isLeaf = true;
        featureDict.child = &featureEntry;
    }

    OSObject *getProperty(const char *key) {
        if (!strcmp(key, "FeatureStatus")) return &featureDict;
        return nullptr;
    }
    void setProperty(const char *, const char *) {}
    void setProperty(const char *key, UInt32 val, unsigned) {
        if (!strcmp(key, "TouchpadLock")) lastTouchpadLockProp = val;
    }
    void setProperty(const char *, bool) {}
    void removeProperty(const char *) {}

    bool supportsThermalProfiles() const { return dytcSupported; }
    bool setThermalProfile(UInt32 profile) { lastThermalProfile = profile; return true; }
    bool write_ec_data(UInt32 cmd, UInt32 value, UInt32 *) {
        if (cmd == VPCCMD_W_TOUCHPAD) { ecTouchpad = value; return true; }
        return false;
    }
    bool read_ec_data(UInt32 cmd, UInt32 *result, UInt32 *) {
        if (cmd == VPCCMD_R_TOUCHPAD && result) { *result = ecTouchpad; return true; }
        return false;
    }

    bool restorePowerLimits() { return true; }
    bool setAlwaysOnUSBState(UInt32) { return false; }
    bool setUserBacklight(UInt32) { return false; }
    bool setBacklightTimeout(UInt32 seconds) { lastBacklightTimeout = seconds; return true; }
    bool updateBattery(bool) { return false; }
    bool toggleConservation() { return false; }
    bool toggleRapidCharge() { return false; }
    bool setYLogo(bool) { return false; }
    bool setPortLighting(bool) { return false; }
    bool setFnLock(bool) { return false; }

    bool evaluateProfileField(unsigned sensorIndex, UInt32 &value);
    IOReturn accessPlatformFan(UInt32 fan, UInt32 request, UInt8 output[3]);
    IOReturn accessPlatformFanCurve(UInt32 fan, UInt32 request, UInt8 output[3]);
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control);
    void restorePlatformFans();
    bool applyFanFullSpeed(bool enable);
    IOReturn setControl(const char *key, OSObject *value);
};

// PRODUCTION_INJECTIONS

int main() {
    IdeaVPC dev;
    UInt8 out[3]{0xAA, 0xAA, 0xAA};

    // Fan write entry points must fail closed with kIOReturnUnsupported
    assert(dev.accessPlatformFan(0, 5, out) == kIOReturnUnsupported);
    assert(dev.accessPlatformFanCurve(0, 5, out) == kIOReturnUnsupported);
    dev.restorePlatformFans();

    // Control requests for manual fan / custom curve must fail closed when WMI fan target is unsupported
    OSNumber one(1);
    assert(dev.setControl("Fan1TargetRPM", &one) == kIOReturnUnsupported);
    assert(dev.setControl("Fan2TargetRPM", &one) == kIOReturnUnsupported);
    assert(dev.setControl("FanControlMode", &one) == kIOReturnUnsupported);
    assert(dev.setControl("CustomFanCurve", &one) == kIOReturnUnsupported);

    // WMI OtherMode FanTargetRPM when advertised by CapData00 + FanTestData [1600..5200]
    dev.mockWMI.fanTargetSupported[0] = true;
    OSNumber lowRPM(1000), highRPM(6000), oddRPM(2050), validRPM(2400), zero(0);
    assert(dev.setControl("Fan1TargetRPM", &lowRPM) == kIOReturnBadArgument);
    assert(dev.setControl("Fan1TargetRPM", &highRPM) == kIOReturnBadArgument);
    assert(dev.setControl("Fan1TargetRPM", &oddRPM) == kIOReturnBadArgument);
    assert(dev.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess);
    assert(dev.mockWMI.fanTarget[0] == 2400 && dev.wmiFanManualModified);
    // Restore to BIOS Auto clears manual flag and sends 0 RPM
    assert(dev.setControl("FanControlMode", &zero) == kIOReturnSuccess);
    assert(dev.mockWMI.fanTarget[0] == 0 && !dev.wmiFanManualModified);
    dev.mockWMI.fanTargetSupported[0] = false;

    // BacklightTimeout accepts 0..3600 and rejects >3600 or non-number
    OSNumber maxSec(3600), overSec(3601);
    OSBoolean flag(true);
    assert(dev.setControl("BacklightTimeout", &zero) == kIOReturnSuccess && dev.lastBacklightTimeout == 0);
    assert(dev.setControl("BacklightTimeout", &maxSec) == kIOReturnSuccess && dev.lastBacklightTimeout == 3600);
    assert(dev.setControl("BacklightTimeout", &overSec) == kIOReturnBadArgument);
    assert(dev.setControl("BacklightTimeout", &flag) == kIOReturnBadArgument);

    // WinKeyLock is removed (Windows-only, maps to Command on macOS).
    assert(dev.setControl("WinKeyLock", &one) == kIOReturnUnsupported);

    // DYTC SmartFanMode fallback when GameZone does not support it.
    dev.wmig = nullptr;
    dev.dytcSupported = true;
    OSNumber three(3);
    assert(dev.setControl("SmartFanMode", &three) == kIOReturnSuccess && dev.lastThermalProfile == 3);
    dev.dytcSupported = false;
    assert(dev.setControl("SmartFanMode", &three) == kIOReturnIOError);

    // TouchpadLock VPC fallback preserves inverted polarity (1=locked <-> VPCR 0=disabled).
    dev.touchpadCap = true;
    assert(dev.setControl("TouchpadLock", &one) == kIOReturnSuccess);
    assert(dev.ecTouchpad == 0 && !dev.TouchPadEnabledHW && dev.lastTouchpadLockProp == 1);
    assert(dev.setControl("TouchpadLock", &zero) == kIOReturnSuccess);
    assert(dev.ecTouchpad == 1 && dev.TouchPadEnabledHW && dev.lastTouchpadLockProp == 0);
    dev.touchpadCap = false;
    assert(dev.setControl("TouchpadLock", &one) == kIOReturnUnsupported);

    // Read-only RPM fallback through IdeaWMIOtherMode when bridge/native/GameZone unavailable.
    UInt32 rpm = 0;
    UInt8 ctrl = 0;
    dev.legionBridge = false;
    dev.wmig = nullptr;
    dev.mockWMIO.readable[0] = true;
    dev.mockWMIO.rpm[0] = 3100;
    dev.wmio = &dev.mockWMIO;
    assert(dev.readPlatformFanRPM(0, rpm, &ctrl) == kIOReturnSuccess && rpm == 3100 && ctrl == 0xff);
    // wmio Fan2 must not be suppressed by wmig->fanCount == 1
    dev.mockWMI.fanCount = 1;
    dev.wmig = &dev.mockWMI;
    dev.mockWMIO.readable[1] = true;
    dev.mockWMIO.rpm[1] = 2800;
    assert(dev.readPlatformFanRPM(1, rpm, &ctrl) == kIOReturnSuccess && rpm == 2800 && ctrl == 0xff);
    dev.mockWMI.fanCount = 2;
    dev.wmio = nullptr;
    dev.legionBridge = true;
    dev.wmig = &dev.mockWMI;
    // Read-only RPM readback and sanitization
    assert(dev.readPlatformFanRPM(0, rpm, &ctrl) == kIOReturnSuccess && rpm == 2400 && ctrl == 0xff);
    dev.mockEC.ryf0 = 20000;
    assert(dev.readPlatformFanRPM(0, rpm, &ctrl) == kIOReturnUnderrun && rpm == 0 && ctrl == 0xff);
    dev.mockEC.ryf0 = 0xFFFF;
    assert(dev.readPlatformFanRPM(0, rpm, &ctrl) == kIOReturnUnderrun && rpm == 0 && ctrl == 0xff);
    assert(dev.readPlatformFanRPM(2, rpm, &ctrl) == kIOReturnBadArgument);
    dev.safeMode = true;
    assert(dev.readPlatformFanRPM(0, rpm, &ctrl) == kIOReturnUnsupported);
    return 0;
}
'''.replace('// PRODUCTION_INJECTIONS', prod_code)

        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'ideavpc_retirement_test.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'ideavpc_retirement_test.exe'
            compiler = shutil.which('g++') or shutil.which('clang++')
            build = subprocess.run([compiler, '-std=c++14', '-Wall', '-Wextra', '-Werror',
                                    '-I', str(ROOT), str(source), '-o', str(executable)],
                                   capture_output=True, text=True, timeout=30)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run_result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run_result.returncode, 0, run_result.stdout + run_result.stderr)


if __name__ == '__main__':
    unittest.main()
