"""IdeaVPC Custom Curve backends, retired raw-access paths and IdeaVPC BacklightTimeout."""

import pathlib
import re
import shutil
import sys
import subprocess
import tempfile
import unittest

try:
    from .source_tools import game_zone_constants, normalized_code, kernel_sources, function
except ImportError:
    from source_tools import game_zone_constants, normalized_code, kernel_sources, function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class IdeaVPCFanCurveStaticTests(unittest.TestCase):
    def test_retired_bridge_and_hardcoded_ec_access_absent(self):
        files = [
            'ReYogaSMC/Platform/IdeaVPC.hpp',
            'ReYogaSMC/Platform/IdeaVPC.cpp',
            'ReYogaSMC/Platform/IdeaVPCIdentity.cpp',
            'ReYogaSMC/Platform/IdeaVPCControls.cpp',
            'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp',
            'ReYogaSMC/Platform/IdeaVPCFan.cpp',
            'ReYogaSMC/Platform/LegionFanCurve.hpp',
            'ReYogaSMC/FirmwareIdentity.hpp',
        ]
        forbidden = (
            'writeMMIO8',
            'readMMIO8',
            'readMMIO16',
            'mmioBase',
            'RYVW',
            'RYFS',
            'RYFA',
            'RYFF',
            'RYER',
            '0x52590102',
            'FanWritesValidated',
            'FirmwareDSDTSHA256',
            '0xFE00D400',
            '-reyfancurve',
        )
        for rel in files:
            text = (ROOT / rel).read_text(encoding='utf-8')
            for token in forbidden:
                self.assertNotIn(token, text, f'{rel} must not reference retired symbol {token}')

    def test_ec_table_needs_generated_layout_opt_in_and_dsdt_region(self):
        fan_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCFan.cpp').read_text(encoding='utf-8')
        select = function(fan_src, 'IdeaVPC::FanCurveBackend IdeaVPC::selectFanCurveBackend(')
        self.assertIn('nativeProfile->ecFanCurveLayout != 1', select)
        self.assertIn('!nativeProfile->ecFanCurveVerified', select)
        self.assertIn('PE_parse_boot_argn("-reyecfan"', select)
        self.assertLess(select.index('ecFanCurveVerified'), select.index('mapECFanWindow('))
        self.assertLess(select.index('supportsFanTarget(0)'), select.index('getFanTable(table)'))
        self.assertLess(select.index('getFanTable(table)'), select.index('mapECFanWindow('))
        mapping = function(fan_src, 'bool IdeaVPC::mapECFanWindow(')
        self.assertIn('declaresSystemMemoryRegion(', mapping)
        self.assertIn('"ERAX", nativeProfile->ecRAMBase', mapping)
        self.assertIn('kIOMapInhibitCache', mapping)
        self.assertLess(mapping.index('declaresSystemMemoryRegion('), mapping.index('withPhysicalAddress('))

        # Only fan speed bytes are written; size, lock, temperature and EC state bytes are read-only.
        writes = re.findall(r'ecFanWindow\[((?:[^\[\]]|\[[^\]]*\])+)\]\s*=(?!=)', fan_src)
        self.assertTrue(writes)
        self.assertEqual(set(writes), {'bases[fan] + i'})
        write_fn = function(fan_src, 'bool IdeaVPC::writeECSpeeds(')
        # The table is re-read before writing and nothing is written into another mode's table.
        self.assertLess(write_fn.index('readECCurve(current, cause)'), write_fn.index('ecFanWindow[bases[fan] + i] ='))
        self.assertLess(write_fn.index('current.powerMode != curve.powerMode'), write_fn.index('ecFanWindow[bases[fan] + i] ='))
        self.assertIn('LegionFan::sameSpeeds(readback, curve)', write_fn)
        read_fn = function(fan_src, 'bool IdeaVPC::readECCurve(')
        self.assertIn('LegionFan::ECv0::kPowerModeMask', read_fn)
        self.assertLess(read_fn.index('kLockFan'), read_fn.index('kFan1Speed'))

        profiles = (ROOT / 'ReYogaSMC/ReYogaFirmwareProfiles.hpp').read_text(encoding='utf-8')
        rows = [line for line in profiles.splitlines() if line.startswith('    {"')]
        self.assertTrue(rows)
        # Only profiles with recorded hardware results enable EC table writes without -reyecfan.
        hardware_verified = ('{"legion7-16achg6-gkcn",',)
        for row in rows:
            verified = row.strip().startswith(hardware_verified)
            written_flag = row.rstrip('},').rsplit(', ', 2)[1]
            self.assertEqual(written_flag, 'true' if verified else 'false', f'EC fan table flag wrong: {row}')

    def test_curve_lifecycle_restores_firmware_control(self):
        fan_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCFan.cpp').read_text(encoding='utf-8')
        ideavpc_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPC.cpp').read_text(encoding='utf-8')
        identity_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCIdentity.cpp').read_text(encoding='utf-8')

        init = function(fan_src, 'void IdeaVPC::initPlatformControls(')
        self.assertIn('IOTimerEventSource::timerEventSource(', init)
        exit_fn = function(fan_src, 'void IdeaVPC::exitPlatformControls(')
        self.assertLess(exit_fn.index('removeEventSource(fanCurveWatchdog)'), exit_fn.index('unmapECFanWindow()'))
        restore = function(fan_src, 'void IdeaVPC::restorePlatformFans(')
        self.assertIn('restoreFanCurve();', restore)
        exit_vpc = function(ideavpc_src, 'bool IdeaVPC::exitVPC(')
        self.assertLess(exit_vpc.index('restorePlatformFans()'), exit_vpc.index('wmig = nullptr'))

        curve = function(fan_src, 'IOReturn IdeaVPC::accessPlatformFanCurve(')
        self.assertIn('commandGate->runAction(', curve)
        self.assertLess(curve.index('fanCurveLease.renew('), curve.index('accessFanCurveGated('))
        direct = function(fan_src, 'IOReturn IdeaVPC::accessPlatformFan(')
        self.assertIn('fanCurveLease.cancel(request->fan)', direct)
        expire = function(fan_src, 'void IdeaVPC::expireFanCurve(')
        self.assertIn('fanCurveLease.expired(fan, now)', expire)
        self.assertIn('restoreFanCurve()', expire)

        sync = function(identity_src, 'void IdeaVPC::syncLegionFanCapability(')
        self.assertIn('setProperty("ThinkFanAuthorizationVersion", kRYSMCFanAuthorizationVersion, 32)', sync)
        self.assertIn('setProperty("ThinkFanCurveVersion", 1, 32)', sync)
        self.assertIn('removeProperty("ThinkFanProtocolVersion")', sync)
        self.assertLess(sync.index('curveActive'), sync.index('selectFanCurveBackend('))

        telemetry_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        status_fn = function(telemetry_src, 'void IdeaVPC::updateFeatureStatus(')
        self.assertIn('add("CustomFanCurve", true, "", fanCurveBackendName(fanCurveBackend))', status_fn)
        names = function(fan_src, 'const char *IdeaVPC::fanCurveBackendName(')
        for backend in ('WMI Other Mode', 'WMI Fan Table', 'EC Fan Table', 'Unavailable'):
            self.assertIn(f'"{backend}"', names)
        self.assertIn('publishFanCurveTable()', sync)

    @unittest.skipUnless(shutil.which('clang++') or shutil.which('g++'), 'C++ compiler required')
    def test_curve_policy_host_matrix(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = pathlib.Path(directory) / ('legion-fan-curve.exe' if sys.platform == 'win32' else 'legion-fan-curve')
            compiler = (
                shutil.which('clang++') if sys.platform != 'win32' else (shutil.which('g++') or shutil.which('clang++'))
            )
            sanitizers = ['-fsanitize=address,undefined', '-fno-omit-frame-pointer'] if sys.platform != 'win32' else []
            build = subprocess.run(
                [
                    compiler or shutil.which('g++'),
                    '-std=c++14',
                    '-Wall',
                    '-Wextra',
                    '-Werror',
                    *sanitizers,
                    str(ROOT / 'Tests/legion_fan_curve.cpp'),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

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
class IdeaVPCFanCurveCompiledTests(unittest.TestCase):
    def test_compiled_ideavpc_fan_and_backlight_timeout_controls(self):
        production = kernel_sources('IdeaVPC')
        prod_code = '\n'.join(
            [
                function(production, 'bool IdeaVPC::readECCurve('),
                function(production, 'bool IdeaVPC::writeECSpeeds('),
                function(production, 'void IdeaVPC::publishFanCurveTable('),
                function(production, 'bool IdeaVPC::commitFanCurve('),
                function(production, 'bool IdeaVPC::syncCurveFullSpeed('),
                function(production, 'bool IdeaVPC::commitFanCurveTable('),
                function(production, 'bool IdeaVPC::restoreFanCurve('),
                function(production, 'IOReturn IdeaVPC::accessFanCurveGated('),
                function(production, 'IOReturn IdeaVPC::readPlatformFanRPM('),
                function(production, 'bool IdeaVPC::evaluateProfileField('),
                function(production, 'void IdeaVPC::restorePlatformFans('),
                function(production, 'bool IdeaVPC::gameZoneFullSpeedRoute('),
                function(production, 'bool IdeaVPC::applyFanFullSpeed('),
                function(production, 'bool IdeaVPC::readFanFullSpeed('),
                function(production, 'bool IdeaVPC::fullSpeedAllowedInMode('),
                function(production, 'bool IdeaVPC::reapplyFanFullSpeed('),
                function(production, 'IOReturn IdeaVPC::setControl('),
                function(production, 'bool IdeaVPC::restorePowerLimits('),
            ]
        )

        telemetry = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        power_status = telemetry.split('    auto ranges = OSDictionary::withCapacity(2);', 1)[1].split(
            '    if (fanCurveBackend == FanCurveBackend::none)', 1
        )[0]
        prod_code += (
            '\nvoid IdeaVPC::updatePowerStatus() {\n    auto ranges = OSDictionary::withCapacity(2);\n'
            + power_status
            + '\n}\n'
        )

        fixture = r'''
#include "ReYogaSMC/ControlValidation.hpp"
#include "ReYogaSMC/FirmwareIdentity.hpp"
#include "ReYogaSMC/Platform/LegionFanCurve.hpp"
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
constexpr int kIOReturnBusy = 7;
constexpr int kIOReturnNotPermitted = 8;

struct IOTimerEventSource {
    unsigned cancels{0};
    void cancelTimeout() { ++cancels; }
};
struct IOMemoryMap;
inline void OSSafeReleaseNULL(IOMemoryMap *&map) { map = nullptr; }

enum {
    GAME_ZONE_WMI_CAP_SMARTFAN = 0x2B,
    GAME_ZONE_WMI_GET_SMARTFAN_MODE = 0x2D,
    GAME_ZONE_WMI_SET_SMARTFAN_MODE = 0x2C,
    GAME_ZONE_WMI_CAP_FAN_COOLING = 0x0C,
    GAME_ZONE_WMI_SET_INTELLIGENT_SUB_MODE = 0x39,
    GAME_ZONE_WMI_GET_INTELLIGENT_SUB_MODE = 0x3A,
    GAME_ZONE_WMI_GET_FAN_ONE = 0x08,
    GAME_ZONE_WMI_GET_FAN_TWO = 0x09,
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
static const char *aiEnginePrompt = "AIEngine";
// GAME_ZONE_CONSTANTS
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
    bool tablePresent{false};
    bool tableWriteFails{false};
    bool tableIgnoresWrites{false};
    unsigned tableWrites{0};
    LegionFan::LevelTable fanTable{{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}};
    bool getFanTable(LegionFan::LevelTable &table) {
        if (!tablePresent) return false;
        table = fanTable;
        return true;
    }
    bool setFanTable(const LegionFan::LevelTable &table) {
        ++tableWrites;
        if (!tablePresent || tableWriteFails) return false;
        if (!tableIgnoresWrites) fanTable = table;
        return LegionFan::sameLevelTable(fanTable, table);
    }
    bool legacyPresent[2]{false, false};
    UInt32 fanCount{2};
    bool fullFan{false};
    bool fullFanWriteFails{false};
    bool coolingReadable{false};
    UInt32 coolingCapability{0};
    bool lastGameZoneCooling{true};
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
    // Firmware that accepts full speed but ignores it, as the 82N6 EC does outside Custom.
    bool fullFanIgnored{false};
    unsigned fullFanWrites{0};
    bool setFanFullSpeed(bool on, bool gameZoneCooling) {
        lastGameZoneCooling = gameZoneCooling;
        ++fullFanWrites;
        if (fullFanWriteFails || (!hasFanMethod && !gameZoneCooling)) return false;
        fullFan = on && !fullFanIgnored;
        return true;
    }
    bool getFanFullSpeed(bool *on, bool gameZoneCooling) {
        if (!hasFanMethod && !gameZoneCooling) return false;
        if (on) *on = fullFan;
        return true;
    }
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
    // Firmware keeps the AI Engine sub-mode only in Balanced and clears it on a thermal mode change.
    UInt32 aiSubMode{0};
    bool aiIgnoresWrites{false};
    unsigned aiWrites{0};
    bool getGameZoneData(UInt32 query, UInt32 *out) {
        if (query == GAME_ZONE_WMI_CAP_FAN_COOLING) { *out = coolingCapability; return coolingReadable; }
        if (query == GAME_ZONE_WMI_GET_INTELLIGENT_SUB_MODE) { *out = aiSubMode; return true; }
        if (query != GAME_ZONE_WMI_GET_SMARTFAN_MODE) return false;
        *out = thermalMode;
        return thermalReadable;
    }
    // GKCN SetIntelligentSubMode returns no value, so only the command path reaches it.
    bool runGameZoneCommand(UInt32 query, UInt32 mode) {
        if (query != GAME_ZONE_WMI_SET_INTELLIGENT_SUB_MODE) return false;
        ++aiWrites;
        if (!aiIgnoresWrites && thermalMode == kGameZoneThermalModeBalanced) aiSubMode = mode;
        return true;
    }
    bool setGameZoneData(UInt32 query, UInt32 mode) {
        if (query != GAME_ZONE_WMI_SET_SMARTFAN_MODE) return false;
        thermalMode = mode; fullFan = false; aiSubMode = 0; return true;
    }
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
    bool gzAIEngineCap{false};
    bool gzCustomThermalCap{false};
    bool gzTouchpadCap{false};
    bool nativePowerLimitActive{false};
    bool nativePowerLimitMask[2]{false, false};
    bool wmiFanManualModified{false};
    UInt8 wmiFanRestoreMask{0};
    bool wmiFanUsesWMIO[2]{false, false};
    enum class FanCurveBackend : UInt8 { none, otherModeTarget, firmwareTable, ecTable };
    FanCurveBackend fanCurveBackend{FanCurveBackend::none};
    bool fanCurveDualFan{false};
    IOTimerEventSource watchdog;
    IOTimerEventSource *fanCurveWatchdog{&watchdog};
    ReYogaControl::ThinkFanLease fanCurveLease{};
    UInt8 fanCurveLevel[2]{0, 0};
    bool fanCurveUsesWMIO[2]{false, false};
    bool fanCurveRestorePending{false};
    LegionFan::LevelTable fanTableBase{};
    LegionFan::LevelTable fanTableWritten{};
    bool fanTableModified{false};
    UInt8 ecRAM[LegionFan::kECWindowBytes]{};
    volatile UInt8 *ecFanWindow{nullptr};
    LegionFan::ECCurve ecFactoryCurve{};
    LegionFan::ECCurve ecWrittenCurve{};
    bool ecCurveModified{false};
    bool curveFullSpeed{false};
    UInt32 curveFullSpeedRejectedMode{0};
    std::string fanStatus;
    std::map<std::string, std::string> textProperties;
    bool dytcSupported{false};
    UInt32 lastThermalProfile{0};
    UInt32 lastTouchpadLockProp{99};
    UInt32 ecTouchpad{1};
    UInt32 lastBacklightTimeout{0xFFFFFFFFu};
    OSDictionary featureDict;
    OSDictionary featureEntry;
    std::map<std::string, OSDictionary> powerFeatures;
    std::map<std::string, OSObject *> properties;
    std::map<std::string, bool> boolProperties;
    std::map<std::string, UInt32> numberProperties;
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
    void setProperty(const char *key, const char *value) {
        if (!strcmp(key, "ThinkFanStatus")) fanStatus = value;
        textProperties[key] = value;
    }
    void setProperty(const char *key, UInt32 val, unsigned) {
        if (!strcmp(key, "TouchpadLock")) lastTouchpadLockProp = val;
        numberProperties[key] = val;
    }
    void setProperty(const char *key, bool value) { boolProperties[key] = value; }
    void setProperty(const char *key, OSObject *value) { properties[key] = value; }
    void removeProperty(const char *key) {
        if (!strcmp(key, "ThinkFanStatus")) fanStatus.clear();
        textProperties.erase(key);
    }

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
    bool readECCurve(LegionFan::ECCurve &curve, const char **cause);
    bool writeECSpeeds(const LegionFan::ECCurve &curve, const char **cause);
    void publishFanCurveTable();
    bool commitFanCurve(const UInt8 levels[2]);
    bool commitFanCurveTable(const UInt8 levels[2]);
    bool syncCurveFullSpeed(UInt8 level);
    bool restoreFanCurve();
    IOReturn accessFanCurveGated(UInt32 fan, UInt32 request, UInt8 output[3]);
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control);
    void restorePlatformFans();
    bool gameZoneFullSpeedRoute(bool &gameZoneCooling);
    bool applyFanFullSpeed(bool enable);
    bool readFanFullSpeed(bool &enabled);
    bool fullSpeedAllowedInMode(UInt32 mode) const;
    bool reapplyFanFullSpeed();
    IOReturn setControl(const char *key, OSObject *value);
};

// PRODUCTION_INJECTIONS

int main() {
    IdeaVPC dev;
    UInt8 out[3]{0xAA, 0xAA, 0xAA};

    // Without a backend every curve request, including an RPM query, fails closed.
    assert(dev.accessFanCurveGated(0, 5, out) == kIOReturnUnsupported);
    assert(dev.accessFanCurveGated(0, ReYogaControl::kThinkFanQueryRPM, out) == kIOReturnUnsupported);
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

    // WMI Other Mode fan targets: level 4 maps to 3400 RPM inside the 1600-5200 RPM range.
    IdeaVPC target;
    target.mockWMI.fanTargetSupported[0] = true;
    target.fanCurveBackend = IdeaVPC::FanCurveBackend::otherModeTarget;
    assert(target.accessFanCurveGated(1, 4, out) == kIOReturnUnsupported);
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    assert(target.mockWMI.fanTarget[0] == 3400 && out[2] == 4 && (out[0] | out[1] << 8) == 2400);
    assert(target.setControl("Fan1TargetRPM", &validRPM) == kIOReturnBusy && target.wmiFanRestoreMask == 0);
    assert(target.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess);
    assert(target.mockWMI.fanTarget[0] == 5200 && out[2] == 0x47);
    assert(target.accessFanCurveGated(0, 0, out) == kIOReturnNotPermitted);
    assert(target.accessFanCurveGated(0, 0x84, out) == kIOReturnSuccess);
    assert(target.mockWMI.fanTarget[0] == 0 && out[2] == 0x80 && target.fanCurveLevel[0] == 0);
    // Manual RPM control owns the targets until it returns them to Auto.
    assert(target.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess);
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnBusy && target.mockWMI.fanTarget[0] == 2400);
    assert(target.setControl("FanControlMode", &zero) == kIOReturnSuccess);
    // A failed write keeps the earlier level pending until restoration succeeds.
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    target.mockWMI.fanWriteFails[0] = true;
    assert(target.accessFanCurveGated(0, 6, out) == kIOReturnIOError && target.fanCurveRestorePending);
    assert(!target.fanStatus.empty());
    target.restorePlatformFans();
    assert(target.fanCurveRestorePending && target.mockWMI.fanTarget[0] == 3400);
    target.mockWMI.fanWriteFails[0] = false;
    target.restorePlatformFans();
    assert(!target.fanCurveRestorePending && target.mockWMI.fanTarget[0] == 0 && target.fanStatus.empty());
    assert(target.watchdog.cancels > 0 && !target.fanCurveLease.active());

    // Firmware fan table: levels only raise the base table and Auto writes the base back.
    IdeaVPC firmware;
    firmware.mockWMI.tablePresent = true;
    firmware.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    const LegionFan::LevelTable factoryTable{{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}};
    assert(firmware.accessFanCurveGated(1, 4, out) == kIOReturnUnsupported);
    assert(firmware.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && out[2] == 4);
    assert(LegionFan::sameLevelTable(firmware.mockWMI.fanTable, {{6, 6, 6, 6, 6, 6, 7, 8, 9, 10}}));
    assert(firmware.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && out[2] == 0x80);
    assert(LegionFan::sameLevelTable(firmware.mockWMI.fanTable, factoryTable) && !firmware.fanTableModified);
    // A table reloaded by firmware, for example after a thermal-mode change, becomes the new base.
    assert(firmware.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    const LegionFan::LevelTable reloaded{{2, 2, 3, 4, 5, 6, 7, 8, 9, 10}};
    firmware.mockWMI.fanTable = reloaded;
    assert(firmware.accessFanCurveGated(0, 1, out) == kIOReturnSuccess);
    assert(LegionFan::sameLevelTable(firmware.mockWMI.fanTable, reloaded));
    assert(firmware.accessFanCurveGated(0, 0x84, out) == kIOReturnSuccess);
    assert(LegionFan::sameLevelTable(firmware.mockWMI.fanTable, reloaded) && !firmware.fanTableModified);
    // Firmware that ignores the write fails the readback and keeps its own table.
    firmware.mockWMI.tableIgnoresWrites = true;
    assert(firmware.accessFanCurveGated(0, 7, out) == kIOReturnIOError);
    assert(!firmware.fanCurveRestorePending && firmware.fanCurveLevel[0] == 0);
    firmware.mockWMI.tableIgnoresWrites = false;
    // A failed write whose recovery also fails allows only restoration.
    assert(firmware.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    firmware.mockWMI.tableWriteFails = true;
    assert(firmware.accessFanCurveGated(0, 3, out) == kIOReturnIOError && firmware.fanCurveRestorePending);
    firmware.mockWMI.tableWriteFails = false;
    const unsigned writesBefore = firmware.mockWMI.tableWrites;
    assert(firmware.accessFanCurveGated(0, 4, out) == kIOReturnIOError && firmware.mockWMI.tableWrites == writesBefore);
    firmware.restorePlatformFans();
    assert(!firmware.fanCurveRestorePending && LegionFan::sameLevelTable(firmware.mockWMI.fanTable, reloaded));

    // Gen 6 EC table: per-fan speed floors over the firmware curve, restored byte for byte.
    // The table is the GKCN65WW one LenovoLegionLinux read from a Legion 5 15ACH6H in EC power
    // mode 0 (issue #386).
    IdeaVPC ecDevice;
    const UInt8 fan1[9] = {0, 17, 19, 22, 23, 26, 29, 35, 38};
    const UInt8 fan2[9] = {0, 19, 20, 21, 24, 27, 30, 35, 38};
    const UInt8 upper[9] = {48, 54, 58, 62, 71, 76, 81, 90, 127};
    const UInt8 lower[9] = {0, 45, 51, 55, 59, 68, 72, 78, 87};
    UInt8 *const ecFan1 = ecDevice.ecRAM + LegionFan::ECv0::kFan1Speed;
    UInt8 *const ecFan2 = ecDevice.ecRAM + LegionFan::ECv0::kFan2Speed;
    // SPMO is the low nibble; the high nibble holds unrelated firmware flags.
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x30;
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 9;
    memcpy(ecFan1, fan1, sizeof(fan1));
    memcpy(ecFan2, fan2, sizeof(fan2));
    memcpy(ecDevice.ecRAM + LegionFan::ECv0::kCPUUpper, upper, sizeof(upper));
    memcpy(ecDevice.ecRAM + LegionFan::ECv0::kCPULower, lower, sizeof(lower));
    UInt8 pristine[LegionFan::kECWindowBytes];
    memcpy(pristine, ecDevice.ecRAM, sizeof(pristine));
    ecDevice.ecFanWindow = ecDevice.ecRAM;
    ecDevice.fanCurveBackend = IdeaVPC::FanCurveBackend::ecTable;
    const char *cause = nullptr;
    assert(ecDevice.readECCurve(ecDevice.ecFactoryCurve, &cause) && ecDevice.ecFactoryCurve.powerMode == 0);
    // One table drives both fans: fan 1's level raises both speed columns, and fan 2 has no
    // level of its own.
    assert(ecDevice.accessFanCurveGated(1, 4, out) == kIOReturnUnsupported);
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess && out[2] == 7);
    for (unsigned i = 0; i < 9; ++i)
        assert(ecFan1[i] == 38 && ecFan2[i] == 38);
    // Level 4 raises every point to at least 29 on fan 1 and 30 on fan 2: level 4 of 7 within
    // each column's running speeds, snapped up to a speed that column already uses.
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && out[2] == 4);
    for (unsigned i = 0; i < 9; ++i) {
        assert(ecFan1[i] == (fan1[i] > 29 ? fan1[i] : 29) && ecFan2[i] == (fan2[i] > 30 ? fan2[i] : 30));
    }
    // Points past the active size are never written.
    assert(ecFan1[9] == 0 && ecFan2[9] == 0);
    assert(ecDevice.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && !ecDevice.ecCurveModified);
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    // The full-speed level raises the table to its top speed and engages firmware full speed;
    // a lower level and Auto turn it off again. A failed turn-off keeps restoration pending.
    ecDevice.mockWMI.hasFanMethod = true;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && out[2] == 0x47);
    assert(ecDevice.mockWMI.fullFan && ecDevice.curveFullSpeed && ecFan1[0] == 38 && ecFan2[0] == 38);
    assert(ecDevice.accessFanCurveGated(0, 6, out) == kIOReturnSuccess);
    assert(!ecDevice.mockWMI.fullFan && !ecDevice.curveFullSpeed);
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecDevice.mockWMI.fullFan);
    ecDevice.mockWMI.fullFanWriteFails = true;
    assert(!ecDevice.restoreFanCurve() && ecDevice.mockWMI.fullFan && ecDevice.curveFullSpeed);
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnIOError && ecDevice.mockWMI.fullFan);
    ecDevice.mockWMI.fullFanWriteFails = false;
    assert(ecDevice.restoreFanCurve() && !ecDevice.mockWMI.fullFan && !ecDevice.curveFullSpeed);
    assert(!ecDevice.fanCurveRestorePending && !memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    // Firmware that ignores full speed in this thermal mode gets one request and an off, the table
    // top still holds, and later commits in that mode never resend the EC command.
    ecDevice.mockWMI.thermalMode = 3;
    ecDevice.mockWMI.fullFanIgnored = true;
    ecDevice.mockWMI.fullFanWrites = 0;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecFan1[0] == 38);
    assert(!ecDevice.mockWMI.fullFan && !ecDevice.curveFullSpeed && ecDevice.mockWMI.fullFanWrites == 2);
    assert(ecDevice.curveFullSpeedRejectedMode == 3);
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecDevice.mockWMI.fullFanWrites == 2);
    // Custom honors it, so the same level engages full speed there.
    ecDevice.mockWMI.thermalMode = 0xFF;
    ecDevice.mockWMI.fullFanIgnored = false;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecDevice.mockWMI.fullFan);
    // Leaving Custom drops full speed in the EC; the next commit sees it by readback, tries once in
    // the new mode and then leaves that mode alone.
    ecDevice.mockWMI.thermalMode = 2;
    ecDevice.mockWMI.fullFan = false;
    ecDevice.mockWMI.fullFanIgnored = true;
    ecDevice.mockWMI.fullFanWrites = 0;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && !ecDevice.curveFullSpeed);
    assert(ecDevice.curveFullSpeedRejectedMode == 2 && ecDevice.mockWMI.fullFanWrites == 2);
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecDevice.mockWMI.fullFanWrites == 2);
    ecDevice.mockWMI.fullFanIgnored = false;
    assert(ecDevice.restoreFanCurve() && !ecDevice.mockWMI.fullFan && !ecDevice.curveFullSpeed);
    ecDevice.mockWMI.hasFanMethod = false;
    // A locked fan controller or an implausible table is never written.
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 1;
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnIOError);
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 0;
    ecFan1[8] = 61;
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnIOError);
    ecFan1[8] = 38;
    // An out-of-range point count is rejected before any table byte is compared or written.
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 0xFF;
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnIOError);
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 9;
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    // A table reloaded in the same mode while raised becomes the curve that Auto restores.
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    // The firmware reloads both speed columns together.
    const UInt8 reloadedFan1[9] = {0, 16, 18, 20, 22, 24, 26, 30, 34};
    memcpy(ecFan1, reloadedFan1, sizeof(reloadedFan1));
    memcpy(ecFan2, fan2, sizeof(fan2));
    ecDevice.restorePlatformFans();
    assert(!memcmp(ecFan1, reloadedFan1, sizeof(reloadedFan1)) && !memcmp(ecFan2, fan2, sizeof(fan2)));
    assert(!ecDevice.ecCurveModified && ecDevice.fanCurveLevel[0] == 0);
    // A power-mode change while raised loads the firmware's own table, which is never
    // overwritten with speeds derived from the previous mode.
    memcpy(ecFan1, fan1, sizeof(fan1));
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    const UInt8 quietFan1[8] = {0, 15, 17, 19, 21, 23, 25, 28};
    const UInt8 quietFan2[8] = {0, 16, 18, 20, 22, 24, 26, 29};
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x31;
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 8;
    memcpy(ecFan1, quietFan1, sizeof(quietFan1));
    memcpy(ecFan2, quietFan2, sizeof(quietFan2));
    UInt8 quietMode[LegionFan::kECWindowBytes];
    memcpy(quietMode, ecDevice.ecRAM, sizeof(quietMode));
    LegionFan::ECCurve stale = ecDevice.ecWrittenCurve;
    assert(stale.powerMode == 0 && !ecDevice.writeECSpeeds(stale, &cause));
    assert(!strcmp(cause, "EC loaded a different fan table") && !memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)));
    ecDevice.restorePlatformFans();
    assert(!memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)) && !ecDevice.ecCurveModified);
    assert(ecDevice.ecFactoryCurve.powerMode == 1 && ecDevice.ecFactoryCurve.points == 8);
    assert(ecDevice.textProperties["FanCurveFirmwareTable"].rfind("mode=1 points=8 fan1=0,15,17,19,21,23,25,28 fan2=0,16,", 0) == 0);
    // Curves started in the new mode derive their levels from its table.
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    for (unsigned i = 0; i < 8; ++i)
        assert(ecFan1[i] == 28 && ecFan2[i] == 29);
    // A pending restore ends once the firmware loads another mode's table, without a write.
    ecDevice.fanCurveRestorePending = true;
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x32;
    memcpy(ecFan1, quietFan1, sizeof(quietFan1));
    memcpy(quietMode, ecDevice.ecRAM, sizeof(quietMode));
    ecDevice.restorePlatformFans();
    assert(!ecDevice.fanCurveRestorePending && !ecDevice.ecCurveModified && ecDevice.fanCurveLevel[0] == 0);
    assert(!memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)));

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

    // The AI Engine writes only in Balanced, needs the firmware sub-mode count and reports a
    // write that firmware did not keep.
    IdeaVPC aiEngine;
    OSNumber aiOn(1), aiOff(0), aiInvalid(2);
    aiEngine.mockWMI.thermalMode = 2;
    assert(aiEngine.setControl(aiEnginePrompt, &aiOn) == kIOReturnUnsupported && aiEngine.mockWMI.aiWrites == 0);
    aiEngine.gzAIEngineCap = true;
    assert(aiEngine.setControl(aiEnginePrompt, &aiInvalid) == kIOReturnBadArgument);
    aiEngine.mockWMI.thermalMode = 3;
    assert(aiEngine.setControl(aiEnginePrompt, &aiOn) == kIOReturnNotReady && aiEngine.mockWMI.aiWrites == 0);
    aiEngine.mockWMI.thermalMode = 2;
    assert(aiEngine.setControl(aiEnginePrompt, &aiOn) == kIOReturnSuccess && aiEngine.mockWMI.aiSubMode == 1);
    assert(aiEngine.numberProperties[aiEnginePrompt] == 1);
    assert(aiEngine.setControl(aiEnginePrompt, &aiOff) == kIOReturnSuccess && aiEngine.mockWMI.aiSubMode == 0);
    assert(aiEngine.numberProperties[aiEnginePrompt] == 0);
    aiEngine.mockWMI.aiIgnoresWrites = true;
    assert(aiEngine.setControl(aiEnginePrompt, &aiOn) == kIOReturnIOError);
    assert(aiEngine.numberProperties[aiEnginePrompt] == 0);

    // A firmware that reports no Game Zone fan cooling (82N6: IsSupportFanCooling 0) still
    // drives full speed through LENOVO_FAN_METHOD, and never falls back to WMAA SetFanCooling.
    IdeaVPC fanMethodOnly;
    fanMethodOnly.mockWMI.coolingReadable = true;
    fanMethodOnly.mockWMI.hasFanMethod = true;
    OSNumber fullOn(1), fullOff(0);
    assert(fanMethodOnly.setControl(fullFanPrompt, &fullOn) == kIOReturnSuccess && fanMethodOnly.mockWMI.fullFan);
    assert(!fanMethodOnly.mockWMI.lastGameZoneCooling);
    assert(fanMethodOnly.setControl(fullFanPrompt, &fullOff) == kIOReturnSuccess && !fanMethodOnly.mockWMI.fullFan);
    fanMethodOnly.mockWMI.hasFanMethod = false;
    assert(fanMethodOnly.setControl(fullFanPrompt, &fullOn) == kIOReturnUnsupported && !fanMethodOnly.mockWMI.fullFan);

    // A profile that lists only Custom for Full Speed turns it off, and publishes off, when the
    // thermal mode leaves Custom; a mode it lists keeps Full Speed on.
    ReYogaNativeProfile customOnly{};
    customOnly.fullSpeedModeMask = kFullSpeedModeCustom;
    IdeaVPC modeLimited;
    modeLimited.nativeProfile = &customOnly;
    modeLimited.gzSmartFanCap = modeLimited.gzCustomThermalCap = true;
    modeLimited.mockWMI.coolingReadable = true;
    modeLimited.mockWMI.hasFanMethod = true;
    modeLimited.mockWMI.thermalMode = 0xFF;
    modeLimited.mockWMI.fullFan = true;
    modeLimited.properties[fullFanPrompt] = kOSBooleanTrue;
    OSNumber balancedProfile(2);
    assert(modeLimited.setControl("SmartFanMode", &balancedProfile) == kIOReturnSuccess);
    assert(modeLimited.mockWMI.thermalMode == 2 && !modeLimited.mockWMI.fullFan);
    assert(modeLimited.boolProperties.count(fullFanPrompt) && !modeLimited.boolProperties[fullFanPrompt]);
    customOnly.fullSpeedModeMask = kFullSpeedModeCustom | kFullSpeedModeBalanced;
    modeLimited.boolProperties.erase(fullFanPrompt);
    modeLimited.mockWMI.thermalMode = 0xFF;
    modeLimited.mockWMI.fullFan = true;
    modeLimited.properties[fullFanPrompt] = kOSBooleanTrue;
    assert(modeLimited.setControl("SmartFanMode", &balancedProfile) == kIOReturnSuccess);
    assert(modeLimited.mockWMI.fullFan && modeLimited.boolProperties.count(fullFanPrompt) == 0);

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
'''.replace('// PRODUCTION_INJECTIONS', prod_code).replace('// GAME_ZONE_CONSTANTS', game_zone_constants())

        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'ideavpc_fan_curve_test.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'ideavpc_fan_curve_test.exe'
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
