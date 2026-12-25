"""Regression tests for retired IdeaVPC raw MMIO fan-curve writes and IdeaVPC BacklightTimeout."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import normalized_code, kernel_sources, function
except ImportError:
    from source_tools import normalized_code, kernel_sources, function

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
            'IOMemoryDescriptor',
            'writeMMIO8',
            'readMMIO8',
            'readMMIO16',
            'mmioBase',
            'verifiedWrites',
            'verified_writes',
            'RYVW',
            'RYFS',
            'RYFA',
            'RYFF',
            'RYER',
            '0x52590102',
            'FanWritesValidated',
            'hasSystemMemoryRegion',
            'dsdtMMIOVerified',
            'ECMMIORegionVerified',
            'FirmwareDSDTSHA256',
            '0xFE00D400',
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
        for cleared in (
            'ThinkFanProtocolVersion',
            'ThinkFanAuthorizationVersion',
            'ThinkFanCurveVersion',
            'ThinkFanTelemetryVersion',
            'CustomFanCurve',
            'Dual fan',
            'ThinkFanStatus',
        ):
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
        self.assertIn(
            normalized_code(
                'const bool backlightAvailable = backlightCap && (kbdBacklightType != 0 || keyboardSetter) && getProperty(backlightPrompt);'
            ),
            normalized_code(status_fn),
        )
        self.assertIn(
            'const bool backlightTimeoutAvailable = backlightAvailable && backlightPoller && backlightWakeObserved;',
            status_fn,
        )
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
        prod_code = '\n'.join(
            [
                function(production, 'IOReturn IdeaVPC::accessPlatformFan('),
                function(production, 'IOReturn IdeaVPC::accessPlatformFanCurve('),
                function(production, 'IOReturn IdeaVPC::readPlatformFanRPM('),
                function(production, 'bool IdeaVPC::evaluateProfileField('),
                function(production, 'void IdeaVPC::restorePlatformFans('),
                function(production, 'bool IdeaVPC::applyFanFullSpeed('),
                function(production, 'IOReturn IdeaVPC::setControl('),
                function(production, 'bool IdeaVPC::restorePowerLimits('),
            ]
        )

        telemetry = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        power_status = telemetry.split('    auto ranges = OSDictionary::withCapacity(2);', 1)[1].split(
            '    add("CustomFanCurve"', 1
        )[0]
        prod_code += (
            '\nvoid IdeaVPC::updatePowerStatus() {\n    auto ranges = OSDictionary::withCapacity(2);\n'
            + power_status
            + '\n}\n'
        )

        fixture = r'''
#include "ReYogaSMC/FirmwareIdentity.hpp"
#include "ReYogaSMC/SensorDescriptors.hpp"
#include <cassert>
#include <map>
#include <string>
#define AlwaysLog(...) ((void)0)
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
static OSBoolean gBoolFalse(false);
OSObject *const kOSBooleanFalse = &gBoolFalse;

struct OSNumber : OSObject {
    UInt64 value{0};
    explicit OSNumber(UInt64 v) : value(v) {}
    UInt32 unsigned32BitValue() const { return static_cast<UInt32>(value); }
    UInt64 unsigned64BitValue() const { return value; }
};

struct OSDictionary : OSObject {
    OSDictionary *child{nullptr};
    bool isLeaf{false};
    bool available{true};
    std::map<std::string, OSObject *> objects;
    static OSDictionary *withCapacity(unsigned) { return new OSDictionary; }
    void setObject(const char *key, OSObject *value) { objects[key] = value; }
    void release() {}
    OSObject *getObject(const char *key) const {
        auto found = objects.find(key);
        if (found != objects.end()) return found->second;
        if (isLeaf)
            return !strcmp(key, "Available") ? (available ? kOSBooleanTrue : kOSBooleanFalse) : nullptr;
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
    bool cpuPowerAccessEnabled{false};
    bool legacyPresent[2]{false, false};
    UInt32 fanCount{2};
    bool fullFan{false};
    bool fullFanWriteFails{false};
    bool fanTargetSupported[2]{false, false};
    bool fanWriteFails[2]{false, false};
    UInt32 fanTarget[2]{0, 0};
    LenovoFanRange fanRange[2]{{1600, 5200, true}, {1700, 5400, true}};
    bool getFanSpeed(UInt32, UInt32 *) { return false; }
    bool getOtherModeFanSpeed(UInt32, UInt32 *) { return false; }
    UInt32 thermalMode{0xFF};
    bool thermalReadable{true};
    bool getThermalMode(UInt32 *out) { if (out) *out = thermalMode; return thermalReadable; }
    bool powerPresent[2]{false, false};
    bool powerWritable[2]{true, true};
    bool powerWriteFails[2]{false, false};
    UInt32 powerValue[2]{60, 40};
    unsigned powerWrites[2]{0, 0};
    bool getOtherModePowerLimit(UInt8 feature, UInt32, UInt32 range[4], bool *writable, bool *customOnly) {
        unsigned i = feature - 1;
        if (writable) *writable = powerWritable[i];
        if (customOnly) *customOnly = false;
        range[0] = powerValue[i]; range[1] = 5; range[2] = 10; range[3] = 100;
        return powerPresent[i];
    }
    bool setOtherModePowerLimit(UInt8 feature, UInt32 value, UInt32) {
        unsigned i = feature - 1;
        ++powerWrites[i];
        if (!powerPresent[i] || !powerWritable[i]) return false;
        powerValue[i] = value; // Transport may fail after firmware accepted write.
        return !powerWriteFails[i];
    }
    bool supportsFanFullSpeed() const { return true; }
    bool supportsOtherModeFanFullSpeed() const { return false; }
    bool setFanFullSpeed(bool on) { if (fullFanWriteFails) return false; fullFan = on; return true; }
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
        if (fanWriteFails[fan]) return false;
        fanTarget[fan] = rpm;
        return true;
    }
    UInt32 getFanTarget(UInt32 fan) const { return fan < 2 ? fanTarget[fan] : 0; }
    bool getGameZoneData(UInt32 query, UInt32 *out) { if (query != GAME_ZONE_WMI_GET_SMARTFAN_MODE) return false; *out = thermalMode; return thermalReadable; }
    bool setGameZoneData(UInt32 query, UInt32 mode) { if (query != GAME_ZONE_WMI_SET_SMARTFAN_MODE) return false; thermalMode = mode; fullFan = false; return true; }
    bool getPowerLimit(UInt32 query, UInt32 range[4]) {
        unsigned i = query == 3 ? 0 : 1;
        range[0] = powerValue[i]; range[1] = 5; range[2] = 10; range[3] = 100;
        return legacyPresent[i];
    }
    bool setPowerLimit(UInt32 query, UInt32 watts) {
        unsigned i = query == 4 ? 0 : 1; ++powerWrites[i]; powerValue[i] = watts;
        return legacyPresent[i] && !powerWriteFails[i];
    }
};

namespace ReYogaControl {
constexpr unsigned kMaxValidFanRPM = 20000;
enum class CapabilityState { unknown, unsupported, temporarilyUnavailable, readWrite, readOnly };
}
namespace ReYogaProperty {
inline void setNumber(OSDictionary *dict, const char *key, UInt32 value, unsigned) { dict->setObject(key, new OSNumber(value)); }

}

struct IdeaWMIOtherMode {
    UInt32 rpm[2]{0, 0};
    bool readable[2]{false, false};
    bool fanTargetSupported[2]{false, false};
    bool fanWriteFails[2]{false, false};
    UInt32 fanTarget[2]{0, 0};
    LenovoFanRange fanRange[2]{{1600, 5200, true}, {1700, 5400, true}};
    bool getFanSpeed(UInt32 fan, UInt32 *out) {
        if (fan > 1 || !readable[fan] || !out) return false;
        *out = rpm[fan];
        return true;
    }
    bool powerPresent[2]{false, false};
    bool powerWritable[2]{true, true};
    bool powerWriteFails[2]{false, false};
    UInt32 powerValue[2]{60, 40};
    unsigned powerWrites[2]{0, 0};
    bool getOtherModePowerLimit(UInt8 feature, UInt32, UInt32 range[4], bool *writable, bool *customOnly) {
        unsigned i = feature - 1;
        if (writable) *writable = powerWritable[i];
        if (customOnly) *customOnly = false;
        range[0] = powerValue[i]; range[1] = 5; range[2] = 10; range[3] = 100;
        return powerPresent[i];
    }
    bool setOtherModePowerLimit(UInt8 feature, UInt32 value, UInt32) {
        unsigned i = feature - 1;
        ++powerWrites[i];
        if (!powerPresent[i] || !powerWritable[i]) return false;
        powerValue[i] = value; // Transport may fail after firmware accepted write.
        return !powerWriteFails[i];
    }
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
    bool powerLimitsGlobal{false};
    bool powerLimitModified[2]{false, false};
    bool powerLimitUsesWMIO[2]{false, false};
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
    UInt8 wmiFanRestoreMask{0};
    bool wmiFanUsesWMIO[2]{false, false};
    bool dytcSupported{false};
    UInt32 lastThermalProfile{0};
    UInt32 lastTouchpadLockProp{99};
    UInt32 ecTouchpad{1};
    UInt32 lastBacklightTimeout{0xFFFFFFFFu};
    OSDictionary featureDict;
    OSDictionary featureEntry;
    std::map<std::string, OSDictionary> powerFeatures;
    std::map<std::string, OSObject *> properties;
    OSNumber profileProperty{0xFF};
    void add(const char *key, bool available, const char *, const char *, ReYogaControl::CapabilityState = ReYogaControl::CapabilityState::unsupported) {
        auto &entry = powerFeatures[key]; entry.isLeaf = true; entry.available = available;
        featureDict.setObject(key, &entry);
    }
    bool available(const char *key) { return powerFeatures[key].available; }
    void updatePowerStatus();

    IdeaVPC() {
        featureEntry.isLeaf = true;
        featureDict.child = &featureEntry;
    }

    OSObject *getProperty(const char *key) {
        if (!strcmp(key, "FeatureStatus")) return &featureDict;
        if (!strcmp(key, smartFanPrompt)) return &profileProperty;
        auto found = properties.find(key);
        return found != properties.end() ? found->second : nullptr;
    }
    void setProperty(const char *, const char *) {}
    void setProperty(const char *key, UInt32 val, unsigned) {
        if (!strcmp(key, "TouchpadLock")) lastTouchpadLockProp = val;
    }
    void setProperty(const char *, bool) {}
    void setProperty(const char *key, OSObject *value) { properties[key] = value; }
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

    bool restorePowerLimits();
    bool alwaysOnUSBCap = false, alwaysOnUSBBatCap = false;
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

    // Failed write can have reached firmware; another fan cannot erase recovery.
    IdeaVPC failedFan;
    failedFan.mockWMI.fanTargetSupported[0] = failedFan.mockWMI.fanTargetSupported[1] = true;
    failedFan.mockWMI.fanWriteFails[0] = true;
    assert(failedFan.setControl("Fan1TargetRPM", &validRPM) == kIOReturnIOError);
    assert(failedFan.wmiFanManualModified && (failedFan.wmiFanRestoreMask & 1));
    assert(failedFan.setControl("Fan2TargetRPM", &zero) == kIOReturnSuccess);
    assert(failedFan.wmiFanManualModified);
    failedFan.restorePlatformFans();
    assert(failedFan.wmiFanManualModified);
    failedFan.mockWMI.fanWriteFails[0] = false;
    failedFan.mockWMI.fanTargetSupported[0] = false;
    failedFan.restorePlatformFans();
    assert(failedFan.wmiFanManualModified);
    failedFan.mockWMI.fanTargetSupported[0] = true;
    failedFan.restorePlatformFans();
    assert(!failedFan.wmiFanManualModified && failedFan.wmiFanRestoreMask == 0);

    // Each native attribute saves and restores independently of its absent/read-only peer.
    for (unsigned index = 0; index < 2; ++index) {
        IdeaVPC power;
        power.nativePowerLimitMask[index] = true;
        power.mockWMI.powerPresent[index] = true;
        OSNumber watts(75);
        const char *key = index == 0 ? "CPUBoostPower" : "CPUSustainedPower";
        assert(power.setControl(key, &watts) == kIOReturnSuccess);
        assert(power.powerLimitsSaved);
        assert(power.restorePowerLimits());
        assert(!power.powerLimitsSaved && power.mockWMI.powerWrites[1 - index] == 0);
        assert(power.mockWMI.powerValue[index] == (index == 0 ? 60U : 40U));
        power.mockWMI.powerPresent[1 - index] = true;
        power.mockWMI.powerWritable[1 - index] = false;
        assert(power.setControl(key, &watts) == kIOReturnSuccess);
        assert(power.restorePowerLimits());
        assert(power.mockWMI.powerWrites[1 - index] == 0);
    }
    // Auto recovery remains bound to the provider that received the fan target.
    IdeaVPC fanProvider;
    fanProvider.wmio = &fanProvider.mockWMIO;
    fanProvider.mockWMIO.fanTargetSupported[0] = true;
    assert(fanProvider.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess);
    fanProvider.mockWMI.fanTargetSupported[0] = true;
    fanProvider.mockWMIO.fanTargetSupported[0] = false;
    fanProvider.restorePlatformFans();
    assert(fanProvider.wmiFanManualModified && fanProvider.mockWMIO.fanTarget[0] == 2400);
    fanProvider.mockWMIO.fanTargetSupported[0] = true;
    fanProvider.restorePlatformFans();
    assert(!fanProvider.wmiFanManualModified && fanProvider.mockWMIO.fanTarget[0] == 0);
    // Returning to the edited profile preserves a previously enabled full-speed policy.
    IdeaVPC returnProfile;
    returnProfile.mockWMI.powerPresent[0] = true;
    returnProfile.nativePowerLimitMask[0] = true;
    OSNumber powerEdit(75), customProfile(0xFF);
    assert(returnProfile.setControl("CPUBoostPower", &powerEdit) == kIOReturnSuccess);
    returnProfile.mockWMI.thermalMode = 2;
    returnProfile.mockWMI.fullFan = true;
    returnProfile.gzSmartFanCap = returnProfile.gzCustomThermalCap = true;
    returnProfile.properties[fullFanPrompt] = kOSBooleanTrue;
    assert(returnProfile.setControl("SmartFanMode", &customProfile) == kIOReturnSuccess);
    assert(returnProfile.mockWMI.fullFan && !returnProfile.powerLimitsSaved);

    // Full-speed reapply failure cannot skip power recovery after profile change.
    returnProfile.mockWMI.thermalMode = 0xFF;
    assert(returnProfile.setControl("CPUBoostPower", &powerEdit) == kIOReturnSuccess);
    returnProfile.mockWMI.thermalMode = 2;
    returnProfile.mockWMI.fullFanWriteFails = true;
    assert(returnProfile.setControl("SmartFanMode", &customProfile) == kIOReturnIOError);
    assert(!returnProfile.powerLimitsSaved && returnProfile.mockWMI.thermalMode == 0xFF);

    // Execute production capability publication, then enter the actual guarded control.
    IdeaVPC advertised;
    advertised.mockWMI.powerPresent[0] = true;
    advertised.mockWMI.powerPresent[1] = true;
    advertised.mockWMI.powerWritable[1] = false;
    advertised.updatePowerStatus();
    OSNumber edit(75);
    assert(advertised.available("CPUBoostPower") && !advertised.available("CPUSustainedPower"));
    assert(advertised.setControl("CPUBoostPower", &edit) == kIOReturnSuccess);
    advertised.updatePowerStatus();
    assert(advertised.available("CPUPowerReset"));
    assert(advertised.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);
    // Provider-bound capability reporting must match recovery, not alternate provider.
    IdeaVPC bound;
    bound.wmio = &bound.mockWMIO;
    bound.mockWMIO.powerPresent[0] = true;
    bound.updatePowerStatus();
    assert(bound.setControl("CPUBoostPower", &edit) == kIOReturnSuccess);
    bound.mockWMI.powerPresent[0] = true;
    bound.mockWMI.powerWritable[0] = false;
    bound.updatePowerStatus();
    assert(bound.available("CPUPowerReset"));
    bound.mockWMIO.powerWritable[0] = false;
    bound.mockWMI.powerWritable[0] = true;
    bound.updatePowerStatus();
    assert(!bound.available("CPUPowerReset"));
    bound.mockWMIO.powerWritable[0] = true;
    bound.updatePowerStatus();
    assert(bound.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);
    // A later Game Zone provider must not bind global attributes to a new profile.
    IdeaVPC late;
    late.wmig = nullptr; late.wmio = &late.mockWMIO;
    late.mockWMIO.powerPresent[0] = true;
    late.updatePowerStatus();
    assert(late.setControl("CPUBoostPower", &edit) == kIOReturnSuccess && late.powerLimitsProfile == 0);
    late.wmig = &late.mockWMI;
    late.updatePowerStatus();
    assert(late.available("CPUPowerReset"));
    assert(late.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);
    // Mixed legacy/native support cannot advertise edits against another pending backend.
    IdeaVPC mixed;
    mixed.mockWMI.cpuPowerAccessEnabled = true;
    mixed.mockWMI.legacyPresent[0] = true;
    mixed.mockWMI.powerPresent[1] = true;
    mixed.updatePowerStatus();
    assert(mixed.available("CPUBoostPower") && mixed.available("CPUSustainedPower"));
    assert(mixed.setControl("CPUBoostPower", &edit) == kIOReturnSuccess && !mixed.powerLimitsUseNative);
    mixed.updatePowerStatus();
    assert(!mixed.available("CPUSustainedPower") && mixed.available("CPUPowerReset"));
    assert(mixed.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);

    mixed.updatePowerStatus();
    assert(mixed.setControl("CPUSustainedPower", &edit) == kIOReturnSuccess && mixed.powerLimitsUseNative);
    mixed.updatePowerStatus();
    assert(!mixed.available("CPUBoostPower") && mixed.available("CPUPowerReset"));
    assert(mixed.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);

    // Refuse to overwrite a baseline that cannot be restored through the setter.
    IdeaVPC invalidBaseline;
    invalidBaseline.mockWMI.powerPresent[0] = true;
    invalidBaseline.nativePowerLimitMask[0] = true;
    invalidBaseline.mockWMI.powerValue[0] = 0;
    assert(invalidBaseline.setControl("CPUBoostPower", &edit) == kIOReturnNotReady);
    assert(!invalidBaseline.powerLimitsSaved && invalidBaseline.mockWMI.powerWrites[0] == 0);
    invalidBaseline.mockWMI.powerValue[0] = 61;
    assert(invalidBaseline.setControl("CPUBoostPower", &edit) == kIOReturnNotReady);
    assert(!invalidBaseline.powerLimitsSaved && invalidBaseline.mockWMI.powerWrites[0] == 0);

    // Retry only failed restorations; successful peers must not be written again.
    IdeaVPC partial;
    partial.nativePowerLimitMask[0] = partial.nativePowerLimitMask[1] = true;
    partial.mockWMI.powerPresent[0] = partial.mockWMI.powerPresent[1] = true;
    OSNumber watts(75), again(80);
    assert(partial.setControl("CPUBoostPower", &watts) == kIOReturnSuccess);
    assert(partial.setControl("CPUBoostPower", &again) == kIOReturnSuccess);
    assert(partial.setControl("CPUSustainedPower", &watts) == kIOReturnSuccess);
    partial.mockWMI.powerWriteFails[1] = true;
    assert(!partial.restorePowerLimits() && partial.powerLimitsSaved);
    unsigned boostWrites = partial.mockWMI.powerWrites[0];
    partial.mockWMI.powerWriteFails[1] = false;
    assert(partial.restorePowerLimits() && !partial.powerLimitsSaved);
    assert(partial.mockWMI.powerWrites[0] == boostWrites && partial.mockWMI.powerValue[0] == 60);
    // Failed setter may have applied firmware write; preserve baseline for recovery.
    partial.mockWMI.powerWriteFails[0] = true;
    assert(partial.setControl("CPUBoostPower", &watts) == kIOReturnIOError);
    assert(partial.powerLimitsSaved);
    partial.mockWMI.powerWriteFails[0] = false;
    assert(partial.restorePowerLimits() && partial.mockWMI.powerValue[0] == 60);
    // Recovery stays bound to original provider even if alternate provider appears.
    IdeaVPC provider;
    provider.wmio = &provider.mockWMIO;
    provider.nativePowerLimitMask[0] = true;
    provider.mockWMIO.powerPresent[0] = true;
    assert(provider.setControl("CPUBoostPower", &watts) == kIOReturnSuccess);
    provider.mockWMI.powerPresent[0] = true;
    provider.mockWMIO.powerWritable[0] = false;
    assert(!provider.restorePowerLimits() && provider.mockWMI.powerWrites[0] == 0);
    provider.mockWMIO.powerWritable[0] = true;
    provider.mockWMI.thermalMode = 2;
    assert(!provider.restorePowerLimits());
    provider.mockWMI.thermalMode = 0xFF;
    assert(provider.restorePowerLimits() && provider.mockWMIO.powerValue[0] == 60);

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
            build = subprocess.run(
                [
                    compiler,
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
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run_result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run_result.returncode, 0, run_result.stdout + run_result.stderr)


if __name__ == '__main__':
    unittest.main()
