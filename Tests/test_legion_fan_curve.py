# SPDX-License-Identifier: GPL-2.0-only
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
        self.assertLess(select.index('supportsFanTarget(0)'), select.index('readFanTable(table)'))
        self.assertLess(select.index('readFanTable(table)'), select.index('mapECFanWindow('))
        mapping = function(fan_src, 'bool IdeaVPC::mapECFanWindow(')
        self.assertIn('declaresSystemMemoryRegion(', mapping)
        self.assertIn('"ERAX", nativeProfile->ecRAMBase', mapping)
        self.assertIn('kIOMapInhibitCache', mapping)
        self.assertLess(mapping.index('declaresSystemMemoryRegion('), mapping.index('withPhysicalAddress('))

        # Only the speed rows and the CPU threshold rows are written, as LegionFanControl does; the
        # EC's point, sensor points, update counters, size, lock and other rows stay the EC's own.
        writes = re.findall(r'(?:ecFanWindow\[((?:[^\[\]]|\[[^\]]*\])+)\]|\*(upper|lower))\s*=(?!=)', fan_src)
        self.assertTrue(writes)
        self.assertEqual(
            {index or pointer for index, pointer in writes}, {'row.base + i', 'rows[r].base + i', 'bases[row] + i'}
        )
        # The ramp rows are the only other rows written, and only where the selected ramp is kept.
        ramp_fn = function(fan_src, 'bool IdeaVPC::writeECRamp(')
        self.assertIn('const UInt32 bases[2] = {EC::kFanAccel, EC::kFanDecel};', ramp_fn)
        self.assertIn('ecFanWindow[EC::kLockFan] != 0', ramp_fn)
        commit = function(fan_src, 'bool IdeaVPC::commitFanCurve(')
        self.assertLess(commit.index('restoreECRamp();'), commit.index('commitFanCurveTable(level)'))
        step = function(fan_src, 'void IdeaVPC::stepPinnedECTable(')
        self.assertLess(step.index('sameTable(current, ecWrittenCurve)'), step.index('keepECRamp(current.points)'))
        write_fn = function(fan_src, 'bool IdeaVPC::writeECTable(')
        self.assertIn('{EC::kFan1Speed, curve.speed[0]}, {EC::kFan2Speed, curve.speed[1]}', write_fn)
        # A point's upper threshold rises before its lower one and falls after it.
        self.assertIn('{EC::kCPUUpper, curve.upper}, {EC::kCPULower, curve.lower}', write_fn)
        for name in ('kUpdateCounters', 'kCurrentPoint', 'kFanLevels'):
            self.assertNotIn(name, write_fn)
        # Speeds go first, so any point the thresholds move the EC to already has its speed, and only
        # a changed table is written.
        self.assertLess(write_fn.index('sameTable(current, curve)'), write_fn.index('moveRows(speeds);'))
        self.assertLess(write_fn.index('moveRows(speeds);'), write_fn.index('moveRows(thresholds);'))
        # The table is re-read before writing and nothing is written into another mode's table.
        self.assertLess(write_fn.index('readECCurve(current, cause)'), write_fn.index('moveRows(speeds);'))
        self.assertLess(write_fn.index('current.powerMode != curve.powerMode'), write_fn.index('moveRows(speeds);'))
        self.assertIn('LegionFan::sameTable(readback, curve)', write_fn)
        # The fan watchdog, not telemetry, keeps the pinned table on the point the firmware's
        # thresholds select, so a stalled telemetry timer cannot hold a low speed.
        telemetry = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        self.assertNotIn('stepPinnedECTable', telemetry)
        expire = function(fan_src, 'void IdeaVPC::expireFanCurve(')
        self.assertLess(expire.index('isFirmwareAwake()'), expire.index('stepPinnedECTable();'))
        self.assertLess(expire.index('stepPinnedECTable();'), expire.index('superviseFanCurve();'))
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
            written_flag = re.search(r', 0x[0-9A-F]{8}, (true|false), 0x', row).group(1)
            self.assertEqual(written_flag, 'true' if verified else 'false', f'EC fan table flag wrong: {row}')

    def test_shutdown_returns_fan_control_to_firmware(self):
        # Restart skips setPowerState and the EC keeps its RAM, so shutdown restores on its own.
        base = (ROOT / 'ReYogaSMC/ReYogaVPC.cpp').read_text(encoding='utf-8')
        shutdown = normalized_code(function(base, 'void ReYogaVPC::systemWillShutdown('))
        self.assertLess(shutdown.index(normalized_code('self->firmwareAwake = false;')), shutdown.index(normalized_code('self->prepareForShutdownGated();')))
        self.assertLess(shutdown.index(normalized_code('commandGate->runAction(')), shutdown.index(normalized_code('super::systemWillShutdown(specifier);')))
        header = (ROOT / 'ReYogaSMC/ReYogaVPC.hpp').read_text(encoding='utf-8')
        self.assertIn('virtual void prepareForShutdownGated() {\n        restorePlatformFans();', header)
        idea = (ROOT / 'ReYogaSMC/Platform/IdeaVPC.cpp').read_text(encoding='utf-8')
        prepare = normalized_code(function(idea, 'void IdeaVPC::prepareForShutdownGated('))
        fans = prepare.index(normalized_code('restorePlatformFans();'))
        self.assertLess(fans, prepare.index(normalized_code('applyFanFullSpeed(false)')))
        self.assertLess(prepare.index(normalized_code('applyFanFullSpeed(false)')), prepare.index(normalized_code('restorePowerLimits();')))
        self.assertLess(prepare.index(normalized_code('telemetryAwake = false;')), fans)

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
        self.assertLess(curve.index('fanCurveLease.renew('), curve.index('superviseFanCurve()'))
        self.assertLess(curve.index('superviseFanCurve()'), curve.index('accessFanCurveGated('))
        direct = function(fan_src, 'IOReturn IdeaVPC::accessPlatformFan(')
        self.assertLess(direct.index('fanCurveLease.cancel(request->fan)'), direct.index('superviseFanCurve()'))
        expire = function(fan_src, 'void IdeaVPC::expireFanCurve(')
        self.assertIn('fanCurveLease.expired(0, ReYogaVPC::uptimeMilliseconds())', expire)
        self.assertIn('fanCurveRestorePending', expire)
        # The backend chosen at start is chosen again once Game Zone and Other Mode attach.
        examine = function(identity_src, 'bool IdeaVPC::examineWMI(')
        self.assertEqual(examine.count('syncLegionFanCapability();'), 2)

        sync = function(identity_src, 'void IdeaVPC::syncLegionFanCapability(')
        self.assertIn('setProperty("ThinkFanAuthorizationVersion", kRYSMCFanAuthorizationVersion, 32)', sync)
        self.assertIn('setProperty("ThinkFanCurveVersion", 1, 32)', sync)
        self.assertIn('removeProperty("ThinkFanProtocolVersion")', sync)
        self.assertLess(sync.index('curveActive'), sync.index('selectFanCurveBackend('))

        telemetry_src = (ROOT / 'ReYogaSMC/Platform/IdeaVPCTelemetry.cpp').read_text(encoding='utf-8')
        status_fn = function(telemetry_src, 'void IdeaVPC::updateFeatureStatus(')
        self.assertIn('add("CustomFanCurve", true, "", fanCurveBackendName(fanCurveBackend))', status_fn)
        # Only an interface that exists but is locked carries a reason, so the app can hide the rest.
        self.assertIn(
            normalized_code('fanCurveReason ? ReYogaControl::CapabilityState::readOnly : ReYogaControl::CapabilityState::unsupported'),
            normalized_code(status_fn),
        )
        self.assertNotIn('kUnsupportedManualFanReason', function(fan_src, 'IdeaVPC::FanCurveBackend IdeaVPC::selectFanCurveBackend('))
        # A target the curve set must not be published as a manual minimum.
        self.assertIn(
            normalized_code('if (fanCurveBackend == FanCurveBackend::otherModeTarget && fanCurveLevel[fan]) wmiFanTargets[fan] = 0;'),
            normalized_code(status_fn),
        )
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
        # A failed secondary-battery probe never moves the selected battery to the primary one;
        # battery writes wait until the selected battery answers.
        status = function(think_src, 'void ThinkVPC::updateControlStatus(')
        self.assertIsNone(re.search(r'\bbatnum\s*=(?!=)', status))
        self.assertIn('const bool targetConfirmed = batnum != BAT_SECONDARY || individual;', status)
        self.assertEqual(status.count('&& targetConfirmed'), 2)
        self.assertLess(status.index('targetConfirmed ='), status.index('add(keys[i]'))


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class IdeaVPCFanCurveCompiledTests(unittest.TestCase):
    def test_compiled_ideavpc_fan_and_backlight_timeout_controls(self):
        production = kernel_sources('IdeaVPC')
        prod_code = '\n'.join(
            [
                function(production, 'bool IdeaVPC::readECCurve('),
                function(production, 'bool IdeaVPC::writeECTable('),
                function(production, 'bool IdeaVPC::restoreLeftoverECTable('),
                function(production, 'bool IdeaVPC::pinnedECTable('),
                function(production, 'void IdeaVPC::stepPinnedECTable('),
                function(production, 'void IdeaVPC::watchECReadings('),
                function(production, 'void IdeaVPC::publishRunningLevel('),
                function(production, 'bool IdeaVPC::writeECRamp('),
                function(production, 'void IdeaVPC::keepECRamp('),
                function(production, 'void IdeaVPC::restoreECRamp('),
                function(production, 'static void formatECCurve('),
                function(production, 'void IdeaVPC::publishFanCurveTable('),
                function(production, 'void IdeaVPC::recordFirmwareTable('),
                function(production, 'void IdeaVPC::captureFirmwareTable('),
                function(production, 'IdeaVPC::FanCurveBackend IdeaVPC::runningFanBackend('),
                function(production, 'bool IdeaVPC::readFanTable('),
                function(production, 'UInt32 IdeaVPC::currentFanTableMode('),
                function(production, 'bool IdeaVPC::readFanTableFields('),
                function(production, 'void IdeaVPC::publishFanTable('),
                function(production, 'bool IdeaVPC::writeFanTable('),
                function(production, 'void IdeaVPC::rewriteFanTableAfterModeChange('),
                function(production, 'bool IdeaVPC::commitFanCurve('),
                function(production, 'bool IdeaVPC::syncCurveFullSpeed('),
                function(production, 'bool IdeaVPC::commitFanCurveTable('),
                function(production, 'bool IdeaVPC::fanCurveReturned('),
                function(production, 'bool IdeaVPC::restoreFanCurve('),
                function(production, 'bool IdeaVPC::superviseFanCurve('),
                function(production, 'void IdeaVPC::expireFanCurve('),
                function(production, 'IOReturn IdeaVPC::accessFanCurveGated('),
                function(production, 'IOReturn IdeaVPC::readPlatformFanRPM('),
                function(production, 'bool IdeaVPC::evaluateProfileField('),
                function(production, 'void IdeaVPC::restorePlatformFans('),
                function(production, 'bool IdeaVPC::restoreFanTargets('),
                function(production, 'bool IdeaVPC::gameZoneCoolingAllowed('),
                function(production, 'bool IdeaVPC::gameZoneFullSpeedRoute('),
                function(production, 'bool IdeaVPC::applyFanFullSpeed('),
                function(production, 'bool IdeaVPC::readFanFullSpeed('),
                function(production, 'bool IdeaVPC::fullSpeedAllowedInMode('),
                function(production, 'bool IdeaVPC::reapplyFanFullSpeed('),
                function(production, 'IOReturn IdeaVPC::setControl('),
                function(production, 'bool IdeaVPC::getPowerLimitMode('),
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
#include "ReYogaSMC/Platform/LegionCustomLimits.hpp"
#include "ReYogaSMC/SensorDescriptors.hpp"
#include <cassert>
#include <algorithm>
#include <map>
#include <vector>
#include <string>
static unsigned alwaysLogs = 0;
#define AlwaysLog(...) ((void)++alwaysLogs)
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
using UInt16 = uint16_t;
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
    unsigned arms{0};
    int armResult{0};
    void cancelTimeout() { ++cancels; }
    int setTimeoutMS(unsigned) { ++arms; return armResult; }
};
struct ReYogaVPC {
    static UInt64 &clock() {
        static UInt64 milliseconds = 0;
        return milliseconds;
    }
    static UInt64 uptimeMilliseconds() { return clock(); }
};
struct IOMemoryMap;
inline void OSSafeReleaseNULL(IOMemoryMap *&map) { map = nullptr; }
template <typename T> inline void OSSafeReleaseNULL(T *&obj) { if (obj) { obj->release(); obj = nullptr; } }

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
static const char *fanRampPrompt = "FanCurveRamp";
static const char *fanMinimumPrompt = "FanMinimumLevel";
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
    static OSNumber *withNumber(UInt64 v, unsigned) { return new OSNumber(v); }
    void release() {}
};

struct OSArray : OSObject {
    std::vector<OSNumber *> items;
    static OSArray *withCapacity(unsigned) { return new OSArray; }
    bool setObject(OSNumber *value) { items.push_back(value); return true; }
    unsigned getCount() const { return static_cast<unsigned>(items.size()); }
    void release() {}
};

struct OSDictionary : OSObject {
    OSDictionary *child{nullptr};
    bool isLeaf{false};
    bool available{true};
    std::map<std::string, OSObject *> objects;
    unsigned getCount() const { return static_cast<unsigned>(objects.size()); }
    static OSDictionary *withCapacity(unsigned) { return new OSDictionary; }
    static OSDictionary *withDictionary(const OSDictionary *src) {
        auto *copy = new OSDictionary;
        if (src) copy->objects = src->objects;
        return copy;
    }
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

struct OSData : OSObject {
    std::vector<UInt8> storage;
    OSData() = default;
    OSData(const void *p, unsigned len) {
        auto b = static_cast<const UInt8 *>(p);
        storage.assign(b, b + len);
    }
    static OSData *withBytes(const void *p, unsigned len) { return new OSData(p, len); }
    unsigned getLength() const { return static_cast<unsigned>(storage.size()); }
    const void *getBytesNoCopy() const { return storage.data(); }
    void release() {}
};

struct OSString : OSObject {
    std::string value;
    explicit OSString(std::string v) : value(std::move(v)) {}
    static OSString *withCString(const char *s) { return new OSString(s ? s : ""); }
    const char *getCStringNoCopy() const { return value.c_str(); }
    bool isEqualTo(const char *other) const { return other && value == other; }
    void release() {}
};

template <typename T> T *OSDynamicCastImpl(OSObject *obj);
template <> OSNumber *OSDynamicCastImpl<OSNumber>(OSObject *obj) { return dynamic_cast<OSNumber *>(obj); }
template <> OSData *OSDynamicCastImpl<OSData>(OSObject *obj) { return dynamic_cast<OSData *>(obj); }
template <> OSBoolean *OSDynamicCastImpl<OSBoolean>(OSObject *obj) { return dynamic_cast<OSBoolean *>(obj); }
template <> OSDictionary *OSDynamicCastImpl<OSDictionary>(OSObject *obj) { return dynamic_cast<OSDictionary *>(obj); }
template <> OSString *OSDynamicCastImpl<OSString>(OSObject *obj) { return dynamic_cast<OSString *>(obj); }
#define OSDynamicCast(Type, obj) OSDynamicCastImpl<Type>(static_cast<OSObject *>(obj))

struct MockACPI {
    UInt32 ryf0{2400};
    UInt32 ryf1{2600};
    UInt32 fansRaw{31};
    const LegionFan::LevelTable *tableFields{nullptr};
    // Field reads left before they fail, and a second table seen from a given read on.
    int fieldReadsLeft{-1};
    int fieldsReloadAfter{-1};
    bool hasRYF{true};
    IOReturn evaluateInteger(const char *name, UInt32 *out) {
        if (!out) return kIOReturnBadArgument;
        if (hasRYF && !strcmp(name, "RYF0")) { *out = ryf0; return kIOReturnSuccess; }
        if (hasRYF && !strcmp(name, "RYF1")) { *out = ryf1; return kIOReturnSuccess; }
        if (!strcmp(name, "FANS")) { *out = fansRaw; return kIOReturnSuccess; }
        if (tableFields && !strncmp(name, "F9F", 3)) {
            if (!fieldReadsLeft) return kIOReturnUnsupported;
            if (fieldReadsLeft > 0) --fieldReadsLeft;
            if (fieldsReloadAfter > 0 && !--fieldsReloadAfter) { *out = 10; return kIOReturnSuccess; }
            *out = tableFields->level[name[3] - '0'];
            return kIOReturnSuccess;
        }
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
    bool diagTransientError{false};
    bool cpuLimitWriteFails{false};
    bool cpuLimitFullSupport{false};
    unsigned diagQueries{0};
    unsigned cpuLimitWrites{0};
    bool apuLimitSupport{false};
    UInt32 cpuLimitValues[LegionCustomLimits::kCount]{90, 92, 45, 55}; // Peak, TempLimit, APU, CrossLoad
    const char *cpuLimitBackend(unsigned) const { return "WMI CPU"; }
    bool cpuLimitUsesOtherMode(unsigned) const { return false; }
    bool setCPULimit(unsigned index, UInt32 value) {
        ++cpuLimitWrites;
        cpuLimitValues[index] = value;
        // Transport/readback failure may happen after firmware accepted the write.
        return !cpuLimitWriteFails;
    }
    bool getCPULimit(unsigned index, UInt32, UInt32 out[5], bool *hasDefault = nullptr, OSData **rawOut = nullptr,
                     LegionCustomLimits::ReadStatus *status = nullptr) {
        static const UInt32 limits[LegionCustomLimits::kCount][4] = {
            {1, 35, 95, 65}, {1, 85, 100, 90}, {1, 15, 60, 45}, {1, 15, 55, 45}};
        ++diagQueries;
        if (rawOut) *rawOut = nullptr;
        const bool reported = index == 1 || (index == 2 ? apuLimitSupport : cpuLimitFullSupport);
        if (status)
            *status = diagTransientError ? LegionCustomLimits::ReadStatus::transientError
                      : reported         ? LegionCustomLimits::ReadStatus::ok
                                         : LegionCustomLimits::ReadStatus::unsupported;
        if (diagTransientError || !reported)
            return false;
        if (index == 1 && rawOut) {
            const UInt8 raw[5] = {static_cast<UInt8>(cpuLimitValues[1]), 90, 1, 85, 100};
            *rawOut = OSData::withBytes(raw, sizeof(raw));
        }
        out[0] = cpuLimitValues[index];
        for (unsigned i = 0; i < 4; ++i)
            out[i + 1] = limits[index][i];
        if (hasDefault) *hasDefault = true;
        return true;
    }
    bool tablePresent{false};
    bool tableSetOnly{false};
    bool tablePlaceholder{false};
    bool tableWriteFails{false};
    bool tableIgnoresWrites{false};
    unsigned tableWrites{0};
    LegionFan::LevelTable fanTable{{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}};
    bool getFanTable(LegionFan::LevelTable &table) {
        if (!tablePresent || tableSetOnly) return false;
        table = tablePlaceholder ? LegionFan::LevelTable{{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}} : fanTable;
        return true;
    }
    bool setFanTable(const LegionFan::LevelTable &table) {
        ++tableWrites;
        if (!tablePresent || tableWriteFails) return false;
        if (!tableIgnoresWrites) fanTable = table;
        return true;
    }
    bool legacyPresent[2]{false, false};
    UInt32 fanCount{2};
    bool fullFan{false};
    bool fullFanWriteFails{false};
    bool fullFanOffFails{false};
    bool fullFanReadFails{false};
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
    // Fn+Q to Balanced after this many mode reads, and firmware whose older mode getter always answers 0.
    int fnQAfterReads{-1};
    bool legacyModeStuck{false};
    // Older firmware whose mode getters answer with none of the known modes.
    bool noKnownMode{false};
    bool getThermalMode(UInt32 *out) {
        if (fnQAfterReads == 0) thermalMode = 2;
        if (fnQAfterReads >= 0) --fnQAfterReads;
        if (noKnownMode) return false;
        if (out) *out = thermalMode;
        return thermalReadable;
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
    bool supportsFanFullSpeed() const { return true; }
    bool supportsOtherModeFanFullSpeed() const { return false; }
    // Firmware that accepts full speed but ignores it, as the 82N6 EC does outside Custom.
    bool fullFanIgnored{false};
    // Firmware that accepts the off and keeps running.
    bool fullFanStuck{false};
    unsigned fullFanWrites{0};
    bool setFanFullSpeed(bool on, bool gameZoneCooling) {
        lastGameZoneCooling = gameZoneCooling;
        ++fullFanWrites;
        if (fullFanWriteFails || (!on && fullFanOffFails) || (!hasFanMethod && !gameZoneCooling)) return false;
        if (on || !fullFanStuck) fullFan = on && !fullFanIgnored;
        return true;
    }
    bool getFanFullSpeed(bool *on, bool gameZoneCooling) {
        if (fullFanReadFails || (!hasFanMethod && !gameZoneCooling)) return false;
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
        *out = legacyModeStuck || noKnownMode ? 0 : thermalMode;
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
    static constexpr unsigned kBasePowerLimitCount = 2;
    static constexpr unsigned kPowerLimitCount = kBasePowerLimitCount + LegionCustomLimits::kCount;
    bool powerLimitsSaved{false};
    bool powerLimitsUseNative{false};
    bool powerLimitsGlobal{false};
    bool powerLimitModified[kPowerLimitCount]{};
    bool powerLimitUsesWMIO[kBasePowerLimitCount]{false, false};
    UInt32 powerLimitsProfile{0};
    UInt32 originalPowerLimits[kPowerLimitCount]{};
    bool hasModifiedPowerLimit(unsigned first, unsigned end) const {
        for (unsigned i = first; i < end; ++i) {
            if (powerLimitModified[i])
                return true;
        }
        return false;
    }
    bool cpuLimitDiagValid{false};
    static constexpr UInt8 kCPULimitDiagRetries = 5;
    bool cpuLimitDiagHasTransientError{false};
    UInt8 cpuLimitDiagRetriesLeft{0};
    UInt32 cpuLimitDiagMode{0};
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
    bool fanMinimumSupported{false};
    bool fanMinimumActive{false};
    FanCurveBackend runningFanBackend() const;
    static constexpr UInt32 kFanTableRewriteDelayMS = 2000;
    static constexpr UInt8 kFanTableRewriteAttempts = 3;
    UInt32 fanTableMode{0};
    UInt64 fanTableRewriteDue{0};
    UInt8 fanTableRewritesLeft{0};
    bool readFanTable(LegionFan::LevelTable &table);
    bool readFanTableFields(LegionFan::LevelTable &table);
    bool fanTableHasFields{false};
    UInt32 currentFanTableMode(bool *known = nullptr) const;
    void publishFanTable();
    bool writeFanTable(const LegionFan::LevelTable &table);
    void rewriteFanTableAfterModeChange(UInt32 mode);
    IOTimerEventSource watchdog;
    IOTimerEventSource *fanCurveWatchdog{&watchdog};
    bool fanCurveWatchdogArmed{false};
    bool stopping{false};
    bool firmwareAwake{true};
    bool isFirmwareAwake() const { return firmwareAwake; }
    static constexpr const char *kPinnedLeftoverTopSpeedReason = "top speed";
    static constexpr const char *kPinnedLeftoverReason = "left";
    ReYogaControl::ThinkFanLease fanCurveLease{};
    UInt8 fanCurveLevel[2]{0, 0};
    bool fanCurveUsesWMIO[2]{false, false};
    bool fanCurveRestorePending{false};
    LegionFan::LevelTable fanTableBase{};
    LegionFan::LevelTable fanTableWritten{};
    LegionFan::LevelTable fanTableReplaced{};
    bool fanTableModified{false};
    UInt32 fanTableBaseMode{0};
    UInt8 fanTargetRestorePending{0};
    bool stoppedAsleep() const { return stopping && !isFirmwareAwake(); }
    UInt8 ecRAM[LegionFan::kECWindowBytes]{};
    volatile UInt8 *ecFanWindow{nullptr};
    LegionFan::ECCurve ecFactoryCurve{};
    UInt32 ecFactoryProfile{0};
    LegionFan::ECCurve ecWrittenCurve{};
    LegionFan::ECCurve ecForeignCurve{};
    bool ecForeignSeen{false};
    bool ecCurveModified{false};
    bool ecRowTable{false};
    uint8_t ecRowLevels[LegionFan::kECPoints]{};
    uint8_t ecSensorPoints[LegionFan::ECv0::kFanLevelCount]{};
    bool curveFullSpeed{false};
    UInt32 curveFullSpeedRejectedMode{0};
    static constexpr UInt8 kCurveFullSpeedReadAttempts = 3;
    UInt8 curveFullSpeedUnreadable{0};
    std::string fanStatus;
    std::map<std::string, std::string> textProperties;
    bool dytcSupported{false};
    UInt32 lastThermalProfile{0};
    UInt32 lastTouchpadLockProp{99};
    UInt32 ecTouchpad{1};
    bool touchpadReadFails{false};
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
        numberProperties.erase(key);
        properties.erase(key);
    }

    bool supportsThermalProfiles() const { return dytcSupported; }
    bool setThermalProfile(UInt32 profile) { lastThermalProfile = profile; return true; }
    bool write_ec_data(UInt32 cmd, UInt32 value, UInt32 *) {
        if (cmd == VPCCMD_W_TOUCHPAD) { ecTouchpad = value; return true; }
        return false;
    }
    bool read_ec_data(UInt32 cmd, UInt32 *result, UInt32 *) {
        if (cmd == VPCCMD_R_TOUCHPAD && result && !touchpadReadFails) { *result = ecTouchpad; return true; }
        return false;
    }

    bool restorePowerLimits();
    bool getPowerLimitMode(UInt32 *mode);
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
    bool writeECTable(const LegionFan::ECCurve &curve, const char **cause);
    bool pinnedECTable(UInt8 level, LegionFan::ECCurve &out);
    void stepPinnedECTable();
    void watchECReadings();
    static constexpr unsigned kECReadingBytes = 6;
    static constexpr unsigned kECUnchangedLogTicks = 60;
    UInt8 ecReadings[kECReadingBytes]{};
    unsigned ecUnchangedTicks{0};
    static constexpr unsigned kECUnreadableTicks = 10;
    unsigned ecUnreadableTicks{0};
    uint8_t ecPinnedPoint{0};
    UInt8 ecRunningLevel{0};
    void publishRunningLevel(UInt8 level);
    UInt8 ecRampTarget{0};
    UInt8 ecFirmwareRamp[2][LegionFan::kECPoints]{};
    UInt16 ecRampCaptured{0};
    static constexpr UInt8 kECRampRestoreAttempts = 10;
    UInt8 ecRampRestoreFailures{0};
    bool writeECRamp(const UInt8 (&rows)[2][LegionFan::kECPoints], UInt16 mask);
    void keepECRamp(unsigned points);
    void restoreECRamp();
    void publishFanCurveTable();
    void recordFirmwareTable(const LegionFan::ECCurve &table);
    void captureFirmwareTable(const LegionFan::ECCurve &table);
    bool commitFanCurve(UInt8 level);
    bool commitFanCurveTable(UInt8 level);
    bool restoreLeftoverECTable(const LegionFan::ECCurve &current, const char **reason);
    bool syncCurveFullSpeed(UInt8 level);
    bool fanCurveReturned() const;
    bool restoreFanCurve();
    bool superviseFanCurve();
    void expireFanCurve(OSObject *owner, IOTimerEventSource *timer);
    IOReturn accessFanCurveGated(UInt32 fan, UInt32 request, UInt8 output[3], bool fromCurve = false);
    IOReturn readPlatformFanRPM(UInt32 fan, UInt32 &rpm, UInt8 *control);
    void restorePlatformFans();
    bool restoreFanTargets(UInt8 fans = 0x3);
    bool gameZoneCoolingAllowed();
    bool gameZoneFullSpeedRoute(bool &gameZoneCooling);
    static constexpr const char *kUnrestorableLimitReason = "unrestorable";
    bool gzCoolingRefused{false};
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
    // A level the firmware accepted is reported even when the tachometer cannot be read; a query still fails.
    target.mockEC.ryf0 = 0xFFFF;
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && out[2] == 4 &&
           (out[0] | out[1] << 8) == ReYogaControl::kThinkFanRPMUnavailable);
    assert(target.accessFanCurveGated(0, ReYogaControl::kThinkFanQueryRPM, out) == kIOReturnUnderrun);
    target.mockEC.ryf0 = 2400;
    assert(target.setControl("Fan1TargetRPM", &validRPM) == kIOReturnBusy && target.wmiFanRestoreMask == 0);
    assert(target.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess);
    assert(target.mockWMI.fanTarget[0] == 5200 && out[2] == 0x47);
    assert(target.accessFanCurveGated(0, 0, out) == kIOReturnNotPermitted);
    assert(target.accessFanCurveGated(0, 0x84, out) == kIOReturnSuccess);
    assert(target.mockWMI.fanTarget[0] == 0 && out[2] == 0x80 && target.fanCurveLevel[0] == 0);
    // A level takes over from manual RPM only once firmware took the targets back.
    assert(target.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess);
    assert(target.accessFanCurveGated(0, ReYogaControl::kThinkFanQueryRPM, out) == kIOReturnSuccess);
    assert(target.accessFanCurveGated(0, 0, out) == kIOReturnNotPermitted);
    assert(target.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && target.mockWMI.fanTarget[0] == 2400);
    target.mockWMI.fanWriteFails[0] = true;
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnBusy && target.fanCurveLevel[0] == 0);
    assert(target.wmiFanRestoreMask == 1 && target.mockWMI.fanTarget[0] == 2400);
    target.mockWMI.fanWriteFails[0] = false;
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && target.mockWMI.fanTarget[0] == 3400);
    assert(target.wmiFanRestoreMask == 0 && !target.wmiFanManualModified);
    assert(target.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && target.fanCurveReturned());
    // A failed write keeps the earlier level pending until restoration succeeds.
    assert(target.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    target.mockWMI.fanWriteFails[0] = true;
    assert(target.accessFanCurveGated(0, 6, out) == kIOReturnIOError && target.fanCurveRestorePending);
    // A target without a reply may have reached firmware, so it is recorded and restored like one.
    assert(target.fanCurveLevel[0] == 6);
    assert(!target.fanStatus.empty());
    target.restorePlatformFans();
    assert(target.fanCurveRestorePending && target.mockWMI.fanTarget[0] == 3400);
    target.mockWMI.fanWriteFails[0] = false;
    target.restorePlatformFans();
    assert(!target.fanCurveRestorePending && target.mockWMI.fanTarget[0] == 0 && target.fanStatus.empty());
    assert(!target.fanCurveLease.active() && target.fanCurveReturned());
    // The watchdog stops by itself once firmware has the fans back.
    target.expireFanCurve(nullptr, nullptr);
    assert(!target.fanCurveWatchdogArmed);

    // One level drives both fans where firmware takes a target for each.
    IdeaVPC pair;
    pair.mockWMI.fanTargetSupported[0] = pair.mockWMI.fanTargetSupported[1] = true;
    pair.fanCurveBackend = IdeaVPC::FanCurveBackend::otherModeTarget;
    assert(pair.accessFanCurveGated(1, 4, out) == kIOReturnUnsupported && pair.mockWMI.fanTarget[1] == 0);
    assert(pair.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    assert(pair.mockWMI.fanTarget[0] == 3400 && pair.mockWMI.fanTarget[1] == 3600);
    assert(pair.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && pair.fanCurveReturned());
    assert(pair.mockWMI.fanTarget[0] == 0 && pair.mockWMI.fanTarget[1] == 0);
    // A fan that refuses its target takes both back to firmware control.
    pair.mockWMI.fanWriteFails[1] = true;
    assert(pair.accessFanCurveGated(0, 5, out) == kIOReturnIOError && pair.fanCurveRestorePending);
    pair.restorePlatformFans();
    assert(pair.fanCurveRestorePending && pair.mockWMI.fanTarget[0] == 0);
    assert(pair.accessFanCurveGated(0, 5, out) == kIOReturnIOError && pair.mockWMI.fanTarget[0] == 0);
    pair.mockWMI.fanWriteFails[1] = false;
    pair.restorePlatformFans();
    assert(pair.fanCurveReturned() && pair.mockWMI.fanTarget[1] == 0);
    // A curve the app stops renewing returns both fans.
    assert(pair.accessFanCurveGated(0, 6, out) == kIOReturnSuccess);
    pair.fanCurveLease.renew(0, 0);
    pair.expireFanCurve(nullptr, nullptr);
    assert(pair.mockWMI.fanTarget[0] != 0 && pair.mockWMI.fanTarget[1] != 0);
    ReYogaVPC::clock() = ReYogaControl::kThinkFanLeaseDurationMS;
    pair.expireFanCurve(nullptr, nullptr);
    ReYogaVPC::clock() = 0;
    assert(pair.fanCurveReturned() && pair.mockWMI.fanTarget[0] == 0 && pair.mockWMI.fanTarget[1] == 0);

    // Firmware fan table: levels only raise the base table and Auto writes the base back.
    IdeaVPC firmware;
    firmware.mockWMI.hasFanMethod = firmware.mockWMI.tablePresent = true;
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

    // A pending restore writes the base over what the driver left, also when only the thermal mode changed,
    // but keeps a table firmware loaded for the new mode.
    for (const bool loaded : {false, true}) {
        IdeaVPC pending;
        pending.mockWMI.hasFanMethod = pending.mockWMI.tablePresent = true;
        pending.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
        pending.mockWMI.thermalMode = kGameZoneThermalModeQuiet;
        assert(pending.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
        pending.mockWMI.tableWriteFails = true;
        assert(pending.accessFanCurveGated(0, 3, out) == kIOReturnIOError && pending.fanCurveRestorePending);
        assert(pending.accessFanCurveGated(0, 0x80, out) == kIOReturnIOError && pending.fanCurveRestorePending);
        pending.mockWMI.tableWriteFails = false;
        pending.mockWMI.thermalMode = kGameZoneThermalModePerformance;
        if (loaded)
            pending.mockWMI.fanTable = reloaded;
        pending.restorePlatformFans();
        assert(pending.fanCurveReturned());
        assert(LegionFan::sameLevelTable(pending.mockWMI.fanTable, loaded ? reloaded : factoryTable));
    }

    // Gen 7 firmware (82RD) has Fan_Set_Table without the getter; the table reads back from its EC fields,
    // which stay empty until the first write.
    IdeaVPC setOnly;
    LegionFan::LevelTable probe{};
    setOnly.mockWMI.hasFanMethod = setOnly.mockWMI.tablePresent = setOnly.mockWMI.tableSetOnly = true;
    assert(!setOnly.readFanTable(probe));
    setOnly.mockEC.tableFields = &setOnly.mockWMI.fanTable;
    setOnly.mockWMI.fanTable = {};
    assert(setOnly.readFanTable(probe) && LegionFan::sameLevelTable(probe, factoryTable));
    setOnly.mockWMI.fanTable = {{1, 2, 3, 4, 5, 6, 7, 8, 9, 11}};
    assert(!setOnly.readFanTable(probe));
    setOnly.mockWMI.fanTable = {};
    setOnly.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    assert(setOnly.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && out[2] == 4);
    const LegionFan::LevelTable raised{{6, 6, 6, 6, 6, 6, 7, 8, 9, 10}};
    assert(LegionFan::sameLevelTable(setOnly.mockWMI.fanTable, raised));
    // A held level is written once more after a thermal mode change, when the EC has handled it.
    setOnly.fanTableMode = kGameZoneThermalModeBalanced;
    const unsigned held = setOnly.mockWMI.tableWrites;
    ReYogaVPC::clock() = 0;
    for (unsigned i = 0; i < 8; ++i)
        setOnly.rewriteFanTableAfterModeChange(kGameZoneThermalModeCustom);
    ReYogaVPC::clock() = IdeaVPC::kFanTableRewriteDelayMS - 1;
    setOnly.rewriteFanTableAfterModeChange(kGameZoneThermalModeCustom);
    assert(setOnly.mockWMI.tableWrites == held);
    // A read that fails at that moment is tried again on the next sample.
    ReYogaVPC::clock() = IdeaVPC::kFanTableRewriteDelayMS;
    setOnly.mockEC.fieldReadsLeft = 0;
    setOnly.rewriteFanTableAfterModeChange(kGameZoneThermalModeCustom);
    assert(setOnly.mockWMI.tableWrites == held && setOnly.fanCurveLevel[0] == 4 && setOnly.fanStatus.empty());
    setOnly.mockEC.fieldReadsLeft = -1;
    for (unsigned i = 0; i < 8; ++i)
        setOnly.rewriteFanTableAfterModeChange(kGameZoneThermalModeCustom);
    assert(setOnly.mockWMI.tableWrites == held + 1 && LegionFan::sameLevelTable(setOnly.mockWMI.fanTable, raised));
    assert(setOnly.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && setOnly.fanCurveReturned());
    assert(LegionFan::sameLevelTable(setOnly.mockWMI.fanTable, factoryTable));
    const unsigned idle = setOnly.mockWMI.tableWrites;
    for (unsigned i = 0; i < 8; ++i) {
        ReYogaVPC::clock() += IdeaVPC::kFanTableRewriteDelayMS;
        setOnly.rewriteFanTableAfterModeChange(kGameZoneThermalModeQuiet);
    }
    assert(setOnly.mockWMI.tableWrites == idle);
    ReYogaVPC::clock() = 0;
    // A table the EC reloads while its fields are read is not accepted.
    setOnly.mockEC.fieldsReloadAfter = LegionFan::kTablePoints + 1;
    assert(!setOnly.readFanTable(probe));
    assert(setOnly.readFanTable(probe) && LegionFan::sameLevelTable(probe, factoryTable));

    // Gen 10 firmware takes RPM targets and has a fan table: a level on its own is a minimum in the table,
    // the curve and Manual set targets, and one ends before the next starts.
    IdeaVPC both;
    both.mockWMI.hasFanMethod = both.mockWMI.tablePresent = both.fanMinimumSupported = true;
    both.mockWMI.fanTargetSupported[0] = both.mockWMI.fanTargetSupported[1] = true;
    both.fanCurveBackend = IdeaVPC::FanCurveBackend::otherModeTarget;
    assert(both.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess && both.mockWMI.fanTarget[0] == 2400);
    assert(both.accessFanCurveGated(0, 4, out) == kIOReturnSuccess && out[2] == 4);
    assert(both.mockWMI.fanTarget[0] == 0 && both.mockWMI.fanTarget[1] == 0);
    assert(both.fanMinimumActive && LegionFan::sameLevelTable(both.mockWMI.fanTable, raised));
    assert(both.setControl("Fan1TargetRPM", &validRPM) == kIOReturnBusy && both.mockWMI.fanTarget[0] == 0);
    assert(both.accessFanCurveGated(0, 4, out, true) == kIOReturnSuccess && both.mockWMI.fanTarget[0] == 3400);
    assert(!both.fanMinimumActive && LegionFan::sameLevelTable(both.mockWMI.fanTable, factoryTable));
    assert(both.accessFanCurveGated(0, 2, out) == kIOReturnSuccess && both.fanMinimumActive);
    assert(both.mockWMI.fanTarget[0] == 0 && both.mockWMI.fanTarget[1] == 0);
    // A minimum that cannot be taken back keeps the curve from starting and stays pending until Auto succeeds.
    both.mockWMI.tableWriteFails = true;
    assert(both.accessFanCurveGated(0, 5, out, true) == kIOReturnBusy && both.mockWMI.fanTarget[0] == 0);
    assert(both.fanMinimumActive && both.fanCurveRestorePending);
    // Manual waits for that restore too, although no level is held any more.
    assert(both.setControl("Fan1TargetRPM", &validRPM) == kIOReturnBusy && both.mockWMI.fanTarget[0] == 0);
    both.mockWMI.tableWriteFails = false;
    both.restorePlatformFans();
    assert(both.fanCurveReturned() && !both.fanMinimumActive);
    assert(LegionFan::sameLevelTable(both.mockWMI.fanTable, factoryTable));
    // A manual target that firmware does not take back is retried by the watchdog.
    assert(both.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess && !both.fanCurveWatchdogArmed);
    both.mockWMI.fanWriteFails[0] = both.mockWMI.fanWriteFails[1] = true;
    both.restorePlatformFans();
    assert(both.fanTargetRestorePending && both.fanCurveWatchdogArmed && both.mockWMI.fanTarget[0] == 2400);
    both.expireFanCurve(nullptr, nullptr);
    assert(both.fanTargetRestorePending && both.fanCurveWatchdogArmed);
    // A refused new target or a refused return by hand must not end the retry.
    assert(both.setControl("Fan1TargetRPM", &validRPM) == kIOReturnIOError && both.fanTargetRestorePending);
    assert(both.setControl("Fan1TargetRPM", &zero) == kIOReturnIOError && both.fanTargetRestorePending);
    both.mockWMI.fanWriteFails[0] = both.mockWMI.fanWriteFails[1] = false;
    both.expireFanCurve(nullptr, nullptr);
    assert(!both.fanTargetRestorePending && !both.fanCurveWatchdogArmed && both.mockWMI.fanTarget[0] == 0);
    // In Extreme the getter returns a fixed table; Auto still puts back the table the firmware had.
    const LegionFan::LevelTable custom{{1, 1, 2, 3, 5, 6, 7, 8, 8, 8}};
    both.mockWMI.fanTable = custom;
    both.mockEC.tableFields = &both.mockWMI.fanTable;
    assert(both.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    assert(both.textProperties["FanTableLevels"] == "firmware=1,1,2,3,5,6,7,8,8,8 written=6,6,6,6,6,6,7,8,8,8");
    both.mockWMI.tablePlaceholder = true;
    both.mockWMI.thermalMode = kGameZoneThermalModeExtreme;
    assert(both.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && both.fanCurveReturned());
    assert(LegionFan::sameLevelTable(both.mockWMI.fanTable, custom));
    assert(both.textProperties["FanTableLevels"] == "firmware=1,1,2,3,5,6,7,8,8,8");

    // Fields that fail once in Extreme do not let the fixed table stand for the one the driver wrote.
    both.mockWMI.thermalMode = kGameZoneThermalModeBalanced;
    both.mockWMI.tablePlaceholder = false;
    assert(both.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    both.mockWMI.thermalMode = kGameZoneThermalModeExtreme;
    both.mockWMI.tablePlaceholder = true;
    both.mockEC.fieldReadsLeft = 0;
    assert(both.accessFanCurveGated(0, 0x80, out) == kIOReturnIOError && both.fanCurveRestorePending);
    both.mockEC.fieldReadsLeft = -1;
    both.expireFanCurve(nullptr, nullptr);
    assert(both.fanCurveReturned() && LegionFan::sameLevelTable(both.mockWMI.fanTable, custom));
    assert(both.accessFanCurveGated(0, ReYogaControl::kThinkFanQueryRPM, out) == kIOReturnSuccess && out[2] == 0x80);

    // After a failed write that cannot be read back either, the table before it may still be there: it
    // never becomes the base, and without the thermal mode a third table waits.
    IdeaVPC residue;
    residue.mockWMI.hasFanMethod = residue.mockWMI.tablePresent = residue.mockWMI.tableSetOnly = true;
    residue.mockEC.tableFields = &residue.mockWMI.fanTable;
    residue.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    residue.mockWMI.thermalMode = kGameZoneThermalModeQuiet;
    assert(residue.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    const LegionFan::LevelTable top = residue.mockWMI.fanTable;
    residue.mockWMI.tableWriteFails = true;
    residue.mockEC.fieldReadsLeft = 2 * LegionFan::kTablePoints;
    assert(residue.accessFanCurveGated(0, 3, out) == kIOReturnIOError && residue.fanCurveRestorePending);
    assert(LegionFan::sameLevelTable(residue.mockWMI.fanTable, top));
    // Neither a level nor Auto is reported while that restore is pending.
    assert(residue.accessFanCurveGated(0, ReYogaControl::kThinkFanQueryRPM, out) == kIOReturnNotReady);
    residue.mockWMI.tableWriteFails = false;
    residue.mockEC.fieldReadsLeft = -1;
    residue.mockWMI.thermalMode = kGameZoneThermalModeBalanced;
    residue.restorePlatformFans();
    assert(residue.fanCurveReturned() && LegionFan::sameLevelTable(residue.mockWMI.fanTable, factoryTable));
    assert(residue.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    residue.fanCurveRestorePending = true;
    residue.mockWMI.fanTable = custom;
    residue.mockWMI.thermalReadable = false;
    residue.restorePlatformFans();
    assert(residue.fanCurveRestorePending && LegionFan::sameLevelTable(residue.mockWMI.fanTable, custom));
    residue.mockWMI.thermalReadable = true;
    residue.mockWMI.thermalMode = kGameZoneThermalModeQuiet;
    residue.restorePlatformFans();
    assert(residue.fanCurveReturned() && LegionFan::sameLevelTable(residue.mockWMI.fanTable, custom));

    // Each fan's return to firmware is retried on its own: a new target on one does not cancel the other's.
    IdeaVPC split;
    split.mockWMI.fanTargetSupported[0] = split.mockWMI.fanTargetSupported[1] = true;
    assert(split.setControl("Fan1TargetRPM", &validRPM) == kIOReturnSuccess);
    split.mockWMI.fanWriteFails[0] = true;
    assert(split.setControl("Fan1TargetRPM", &zero) == kIOReturnIOError);
    assert(split.fanTargetRestorePending == 1 && split.fanCurveWatchdogArmed);
    assert(split.setControl("Fan2TargetRPM", &validRPM) == kIOReturnSuccess && split.fanTargetRestorePending == 1);
    split.mockWMI.fanWriteFails[0] = false;
    split.expireFanCurve(nullptr, nullptr);
    assert(split.mockWMI.fanTarget[0] == 0 && split.mockWMI.fanTarget[1] == 2400 && !split.fanTargetRestorePending);
    assert(split.wmiFanManualModified && split.wmiFanRestoreMask == 2);
    split.restorePlatformFans();
    assert(split.mockWMI.fanTarget[1] == 0 && !split.wmiFanManualModified);
    // Without the watchdog nothing would retry a refused return, so only Auto is accepted.
    split.fanCurveWatchdog = nullptr;
    assert(split.setControl("Fan1TargetRPM", &validRPM) == kIOReturnNotReady && split.mockWMI.fanTarget[0] == 0);
    assert(split.setControl("Fan1TargetRPM", &zero) == kIOReturnSuccess);
    split.fanCurveWatchdog = &split.watchdog;

    // One fan cannot be taken out of a running curve; a fan 2 without a usable range stays with firmware.
    split.fanCurveBackend = IdeaVPC::FanCurveBackend::otherModeTarget;
    split.mockWMI.fanRange[1] = {1610, 1690, true};
    assert(split.accessFanCurveGated(0, 4, out, true) == kIOReturnSuccess);
    assert(split.mockWMI.fanTarget[0] == 3400 && split.mockWMI.fanTarget[1] == 0 && !split.fanCurveLevel[1]);
    assert(split.setControl("Fan1TargetRPM", &zero) == kIOReturnBusy && split.mockWMI.fanTarget[0] == 3400);
    // A direct Auto that firmware refuses stays pending and is retried.
    split.mockWMI.fanWriteFails[0] = true;
    split.fanCurveWatchdogArmed = false;
    assert(split.accessFanCurveGated(0, 0x80, out) == kIOReturnIOError);
    assert(split.fanCurveRestorePending && split.fanCurveWatchdogArmed && !split.fanStatus.empty());
    split.mockWMI.fanWriteFails[0] = false;
    split.expireFanCurve(nullptr, nullptr);
    assert(split.fanCurveReturned() && split.mockWMI.fanTarget[0] == 0 && split.fanStatus.empty());
    // An unarmed timer asleep never sends anything; wake supervises again.
    assert(split.accessFanCurveGated(0, 4, out, true) == kIOReturnSuccess);
    split.fanCurveRestorePending = true;
    split.fanCurveWatchdogArmed = false;
    split.firmwareAwake = false;
    split.watchdog.armResult = kIOReturnNotReady;
    assert(!split.superviseFanCurve() && split.mockWMI.fanTarget[0] == 3400);
    split.stopping = true;
    split.restorePlatformFans();
    assert(split.mockWMI.fanTarget[0] == 3400);
    split.stopping = false;
    split.firmwareAwake = true;
    assert(!split.superviseFanCurve() && split.mockWMI.fanTarget[0] == 0 && split.fanCurveReturned());

    // Full speed that firmware already runs, before it is published, is not taken over by the curve.
    IdeaVPC fullSpeed;
    fullSpeed.mockWMI.hasFanMethod = fullSpeed.mockWMI.tablePresent = true;
    fullSpeed.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    fullSpeed.mockWMI.fullFan = true;
    assert(fullSpeed.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && !fullSpeed.curveFullSpeed);
    assert(fullSpeed.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && fullSpeed.mockWMI.fullFan);
    // An off that firmware accepts and ignores keeps the curve's return pending.
    fullSpeed.mockWMI.fullFan = false;
    assert(fullSpeed.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && fullSpeed.curveFullSpeed);
    fullSpeed.mockWMI.fullFanStuck = true;
    // A running curve steps down all the same and sends the off again with its next level.
    assert(fullSpeed.accessFanCurveGated(0, 5, out, true) == kIOReturnSuccess && fullSpeed.curveFullSpeed);
    assert(!fullSpeed.fanCurveRestorePending);
    assert(fullSpeed.accessFanCurveGated(0, 0x80, out) == kIOReturnIOError && fullSpeed.curveFullSpeed);
    OSNumber manualOff(0);
    fullSpeed.setControl(fullFanPrompt, &manualOff);
    assert(fullSpeed.curveFullSpeed);
    fullSpeed.mockWMI.fullFanStuck = false;
    fullSpeed.expireFanCurve(nullptr, nullptr);
    assert(fullSpeed.fanCurveReturned() && !fullSpeed.mockWMI.fullFan);
    // One failed read is no verdict on the thermal mode; repeated ones are.
    fullSpeed.mockWMI.fullFanReadFails = true;
    for (unsigned i = 0; i < IdeaVPC::kCurveFullSpeedReadAttempts; ++i) {
        assert(!fullSpeed.curveFullSpeedRejectedMode);
        assert(fullSpeed.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess);
    }
    assert(fullSpeed.curveFullSpeedRejectedMode == fullSpeed.mockWMI.thermalMode);
    fullSpeed.mockWMI.fullFanReadFails = false;
    fullSpeed.curveFullSpeedRejectedMode = 0;
    // A level whose full speed was refused goes back to firmware instead of keeping half of it.
    fullSpeed.mockWMI.fullFanWriteFails = true;
    assert(fullSpeed.accessFanCurveGated(0, 0x47, out) == kIOReturnIOError && fullSpeed.fanCurveRestorePending);
    fullSpeed.mockWMI.fullFanWriteFails = false;
    fullSpeed.superviseFanCurve();
    fullSpeed.expireFanCurve(nullptr, nullptr);
    assert(fullSpeed.fanCurveReturned() && LegionFan::sameLevelTable(fullSpeed.mockWMI.fanTable, factoryTable));

    // Gen 6 EC table: per-fan speed floors over the firmware curve, written pinned as LegionFanControl
    // does and restored byte for byte.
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
    // GPU rows of the Legion 7 16ACHg6 table; the driver reads them and never writes them.
    const UInt8 gpuUpper[9] = {60, 60, 60, 60, 60, 65, 69, 77, 79};
    const UInt8 gpuLower[9] = {0, 56, 56, 56, 56, 56, 61, 66, 72};
    memcpy(ecDevice.ecRAM + LegionFan::ECv0::kGPUUpper, gpuUpper, sizeof(gpuUpper));
    memcpy(ecDevice.ecRAM + LegionFan::ECv0::kGPULower, gpuLower, sizeof(gpuLower));
    UInt8 *const cpuUpper = ecDevice.ecRAM + LegionFan::ECv0::kCPUUpper;
    UInt8 *const cpuLower = ecDevice.ecRAM + LegionFan::ECv0::kCPULower;
    UInt8 &cpuTemp = ecDevice.ecRAM[LegionFan::ECv0::kCPUTempInput];
    UInt8 &gpuTemp = ecDevice.ecRAM[LegionFan::ECv0::kGPUTempInput];
    // A pinned table keeps the firmware's stopped point and its pass points' lower speeds, and the
    // firmware's last upper threshold, so the EC never looks past the table.
    auto pinnedAt = [&](UInt8 speed1, UInt8 speed2, unsigned points) {
        const LegionFan::ECCurve &factory = ecDevice.ecFactoryCurve;
        for (unsigned i = 0; i < points; ++i) {
            const bool pass = i < LegionFan::kPinnedPassPoints;
            const UInt8 expected1 = pass ? std::min(factory.speed[0][i], speed1) : speed1;
            const UInt8 expected2 = pass ? std::min(factory.speed[1][i], speed2) : speed2;
            const UInt8 expectedUpper = i + 1 == points ? factory.upper[i] : LegionFan::kPinnedCPUCelsius[i];
            if (ecFan1[i] != expected1 || ecFan2[i] != expected2 || cpuUpper[i] != expectedUpper ||
                cpuLower[i] != LegionFan::kPinnedCPUCelsius[i])
                return false;
        }
        return points > 0 && ecFan1[0] == factory.speed[0][0] && ecFan2[0] == factory.speed[1][0];
    };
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
    // A write changes only the speed and CPU threshold rows: the EC's point, sensor points and
    // update counters stay its own, as LegionFanControl leaves them.
    UInt8 *const ecState[] = {ecDevice.ecRAM + LegionFan::ECv0::kUpdateCounters,
                              ecDevice.ecRAM + LegionFan::ECv0::kUpdateCounters + 1,
                              ecDevice.ecRAM + LegionFan::ECv0::kCurrentPoint};
    for (UInt8 *byte : ecState)
        *byte = 5;
    // At these temperatures every sensor runs point 0, so level 7 gives every point its top speed
    // and the CPU rows hold the pinned values that keep the EC on its last point.
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess && out[2] == 7);
    assert(pinnedAt(38, 38, 9));
    for (UInt8 *byte : ecState)
        assert(*byte == 5);
    for (unsigned i = 0; i < LegionFan::ECv0::kFanLevelCount; ++i)
        assert(ecDevice.ecRAM[LegionFan::ECv0::kFanLevels + i] == 0);
    assert(!memcmp(ecDevice.ecRAM + LegionFan::ECv0::kGPUUpper, gpuUpper, sizeof(gpuUpper)));
    // Repeated commits of an unchanged table write nothing.
    ecFan1[9] = 0x55;
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess && ecFan1[9] == 0x55);
    ecFan1[9] = 0;
    for (UInt8 *byte : ecState)
        *byte = 0;
    // Level 5 is 29 on fan 1 and 30 on fan 2: the running speed of each column nearest level 5's
    // share of its range. Point 0 runs no faster, so it holds everywhere.
    assert(ecDevice.accessFanCurveGated(0, 5, out) == kIOReturnSuccess && out[2] == 5);
    assert(pinnedAt(29, 30, 9));
    // Telemetry moves the CPU point by the firmware's thresholds and writes the point's speed, or
    // the level's when it is higher, to every point.
    cpuTemp = 85;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(35, 35, 9) && ecDevice.ecSensorPoints[0] == 7);
    // Inside the hysteresis band the point holds; below the lower threshold it falls.
    cpuTemp = 80;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(35, 35, 9));
    cpuTemp = 75;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9) && ecDevice.ecSensorPoints[0] == 6);
    // The GPU point, moved by the GPU rows the EC keeps, counts when it is the highest.
    gpuTemp = 70;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(35, 35, 9) && ecDevice.ecSensorPoints[1] == 7);
    cpuTemp = 0;
    gpuTemp = 0;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9));
    // A table other than the driver's last write is left alone for one period, in case firmware is
    // still writing it; read the same in the next period, the held level is committed again, which
    // writes back a pinned table that did not finish.
    ecFan2[8] = 31;
    ecDevice.stepPinnedECTable();
    assert(ecFan2[8] == 31 && ecDevice.ecForeignSeen);
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9) && !ecDevice.ecForeignSeen);
    // A table firmware loads, as after a power profile change, gets the manual level pinned again
    // instead of leaving the fans on firmware's table while the level is still reported.
    memcpy(ecDevice.ecRAM, pristine, sizeof(pristine));
    ecDevice.stepPinnedECTable();
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)) && ecDevice.fanCurveLevel[0] == 5);
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9) && ecDevice.fanCurveLevel[0] == 5 && ecDevice.ecCurveModified);
    // A table that keeps changing is never taken; each read only replaces the one before it.
    ecFan2[8] = 31;
    ecDevice.stepPinnedECTable();
    ecFan2[8] = 32;
    ecDevice.stepPinnedECTable();
    assert(ecFan2[8] == 32 && ecDevice.ecForeignSeen);
    ecFan2[8] = 30;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9) && !ecDevice.ecForeignSeen);
    // A power mode change that keeps the driver's table, as the Legion 7 16ACHg6 EC does between
    // tables of the same rows, moves later writes to the new mode instead of failing on it.
    const UInt8 runningMode = ecDevice.ecRAM[LegionFan::ECv0::kPowerMode];
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = runningMode == 0x31 ? 0x30 : 0x31;
    ecDevice.stepPinnedECTable();
    ecDevice.stepPinnedECTable();
    assert(ecDevice.ecWrittenCurve.powerMode == ecDevice.ecFactoryCurve.powerMode && ecDevice.ecCurveModified);
    cpuTemp = 85;
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(35, 35, 9) && ecDevice.fanCurveLevel[0] == 5);
    cpuTemp = 0;
    ecDevice.stepPinnedECTable();
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = runningMode;
    ecDevice.stepPinnedECTable();
    ecDevice.stepPinnedECTable();
    assert(pinnedAt(29, 30, 9) && ecDevice.ecWrittenCurve.powerMode == (runningMode & LegionFan::ECv0::kPowerModeMask));
    // Points past the active size are never written.
    assert(ecFan1[9] == 0 && ecFan2[9] == 0);
    // A running fan whose readings repeat for a minute is logged once; any change starts over.
    ecDevice.ecRAM[LegionFan::ECv0::kFan1RPM] = 0x10;
    unsigned logsBefore = alwaysLogs;
    for (unsigned tick = 0; tick < 2 * IdeaVPC::kECUnchangedLogTicks; ++tick)
        ecDevice.stepPinnedECTable();
    assert(alwaysLogs == logsBefore + 1 && pinnedAt(29, 30, 9));
    ecDevice.ecRAM[LegionFan::ECv0::kFan1RPM] = 0x11;
    ecDevice.stepPinnedECTable();
    assert(ecDevice.ecUnchangedTicks == 0);
    ecDevice.ecRAM[LegionFan::ECv0::kFan1RPM] = 0;
    logsBefore = alwaysLogs;
    for (unsigned tick = 0; tick < 2 * IdeaVPC::kECUnchangedLogTicks; ++tick)
        ecDevice.stepPinnedECTable();
    assert(alwaysLogs == logsBefore && ecDevice.ecUnchangedTicks == 0);
    // The watchdog steps the pinned table on its own, so a manual level never waits for telemetry.
    cpuTemp = 85;
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(pinnedAt(35, 35, 9) && ecDevice.fanCurveWatchdogArmed);
    // While firmware sleeps nothing is touched and the timer stays armed for after wake.
    ecDevice.firmwareAwake = false;
    cpuTemp = 0;
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(pinnedAt(35, 35, 9) && ecDevice.fanCurveWatchdogArmed);
    ecDevice.firmwareAwake = true;
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(pinnedAt(29, 30, 9));
    // A restore that finds the EC locked stays pending, and the watchdog retries it until it lands.
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 1;
    assert(!ecDevice.restoreFanCurve() && ecDevice.fanCurveRestorePending && ecDevice.fanCurveWatchdogArmed);
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(ecDevice.fanCurveRestorePending && ecDevice.fanCurveWatchdogArmed && pinnedAt(29, 30, 9));
    assert(ecDevice.accessFanCurveGated(0, 5, out) == kIOReturnIOError);
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 0;
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(!ecDevice.fanCurveRestorePending && !ecDevice.ecCurveModified && !ecDevice.fanCurveWatchdogArmed);
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)) && ecDevice.fanCurveReturned());
    // A pinned table the watchdog cannot read goes back to firmware once the EC answers.
    assert(ecDevice.accessFanCurveGated(0, 5, out) == kIOReturnSuccess && pinnedAt(29, 30, 9));
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 1;
    for (unsigned tick = 1; tick < IdeaVPC::kECUnreadableTicks; ++tick)
        ecDevice.stepPinnedECTable();
    assert(!ecDevice.fanCurveRestorePending);
    ecDevice.stepPinnedECTable();
    assert(ecDevice.fanCurveRestorePending && pinnedAt(29, 30, 9));
    ecDevice.ecRAM[LegionFan::ECv0::kLockFan] = 0;
    ecDevice.expireFanCurve(nullptr, nullptr);
    assert(ecDevice.fanCurveReturned() && !memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    // Without a watchdog nothing would step the table, so firmware gets it back at once.
    assert(ecDevice.accessFanCurveGated(0, 5, out) == kIOReturnSuccess && pinnedAt(29, 30, 9));
    ecDevice.watchdog.armResult = kIOReturnNotReady;
    assert(!ecDevice.superviseFanCurve() && !ecDevice.ecCurveModified);
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    ecDevice.watchdog.armResult = kIOReturnSuccess;
    assert(ecDevice.accessFanCurveGated(0, 5, out) == kIOReturnSuccess && pinnedAt(29, 30, 9));
    assert(ecDevice.accessFanCurveGated(0, 0x80, out) == kIOReturnSuccess && !ecDevice.ecCurveModified);
    assert(!memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    // The full-speed level raises the table to its top speed and engages firmware full speed;
    // a lower level and Auto turn it off again. A failed turn-off keeps restoration pending.
    ecDevice.mockWMI.hasFanMethod = true;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && out[2] == 0x47);
    assert(ecDevice.mockWMI.fullFan && ecDevice.curveFullSpeed && ecFan1[LegionFan::kPinnedPassPoints] == 38 && ecFan2[LegionFan::kPinnedPassPoints] == 38);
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
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnSuccess && ecFan1[LegionFan::kPinnedPassPoints] == 38);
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
    // Full speed that reads back nothing after it was turned on, and refuses the off, may still run:
    // the curve keeps owning it, and Auto succeeds only once the off is accepted.
    const UInt32 rejectedMode = ecDevice.curveFullSpeedRejectedMode;
    ecDevice.mockWMI.thermalMode = 0xFF;
    ecDevice.mockWMI.fullFanReadFails = true;
    ecDevice.mockWMI.fullFanOffFails = true;
    assert(ecDevice.accessFanCurveGated(0, 0x47, out) == kIOReturnIOError);
    assert(ecDevice.mockWMI.fullFan && ecDevice.curveFullSpeed);
    assert(!ecDevice.restoreFanCurve() && ecDevice.mockWMI.fullFan && ecDevice.curveFullSpeed);
    ecDevice.mockWMI.fullFanOffFails = false;
    assert(ecDevice.restoreFanCurve() && !ecDevice.mockWMI.fullFan && !ecDevice.curveFullSpeed);
    assert(!ecDevice.fanCurveRestorePending && !memcmp(ecDevice.ecRAM, pristine, sizeof(pristine)));
    ecDevice.mockWMI.fullFanReadFails = false;
    ecDevice.curveFullSpeedRejectedMode = rejectedMode;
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
    // The firmware reloads both speed columns and its thresholds together.
    const UInt8 reloadedFan1[9] = {0, 16, 18, 20, 22, 24, 26, 30, 34};
    memcpy(ecFan1, reloadedFan1, sizeof(reloadedFan1));
    memcpy(ecFan2, fan2, sizeof(fan2));
    memcpy(cpuUpper, upper, sizeof(upper));
    memcpy(cpuLower, lower, sizeof(lower));
    ecDevice.restorePlatformFans();
    assert(!memcmp(ecFan1, reloadedFan1, sizeof(reloadedFan1)) && !memcmp(ecFan2, fan2, sizeof(fan2)));
    assert(!ecDevice.ecCurveModified && ecDevice.fanCurveLevel[0] == 0);
    // A power-mode change while raised loads the firmware's own table, which is never
    // overwritten with speeds derived from the previous mode.
    memcpy(ecFan1, fan1, sizeof(fan1));
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    const UInt8 quietFan1[8] = {0, 15, 17, 19, 21, 23, 25, 28};
    const UInt8 quietFan2[8] = {0, 16, 18, 20, 22, 24, 26, 29};
    const UInt8 quietUpper[8] = {48, 54, 58, 62, 71, 76, 81, 127};
    const UInt8 quietLower[8] = {0, 45, 51, 55, 59, 68, 72, 78};
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x31;
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 8;
    memcpy(ecFan1, quietFan1, sizeof(quietFan1));
    memcpy(ecFan2, quietFan2, sizeof(quietFan2));
    memcpy(cpuUpper, quietUpper, sizeof(quietUpper));
    memcpy(cpuLower, quietLower, sizeof(quietLower));
    UInt8 quietMode[LegionFan::kECWindowBytes];
    memcpy(quietMode, ecDevice.ecRAM, sizeof(quietMode));
    LegionFan::ECCurve stale = ecDevice.ecWrittenCurve;
    assert(stale.powerMode == 0 && !ecDevice.writeECTable(stale, &cause));
    assert(!strcmp(cause, "EC loaded a different fan table") && !memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)));
    ecDevice.restorePlatformFans();
    assert(!memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)) && !ecDevice.ecCurveModified);
    assert(ecDevice.ecFactoryCurve.powerMode == 1 && ecDevice.ecFactoryCurve.points == 8);
    assert(ecDevice.textProperties["FanCurveFirmwareTable"].rfind("mode=1 points=8 fan1=0,15,17,19,21,23,25,28 fan2=0,16,", 0) == 0);
    // Each mode keeps the last table firmware loaded in it, never a table the driver wrote.
    assert(ecDevice.textProperties["FanCurveFirmwareTableMode1"] == ecDevice.textProperties["FanCurveFirmwareTable"]);
    assert(ecDevice.textProperties["FanCurveFirmwareTableMode0"].rfind("mode=0 points=9 fan1=0,17,19,22,23,26,29,35,38 ", 0) == 0);
    // Curves started in the new mode derive their levels from its table.
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    assert(pinnedAt(28, 29, 8));
    // A pending restore on a table of the base's size may hold a partial write, so after a mode
    // change the firmware table is written back rather than taken as the base.
    ecDevice.fanCurveRestorePending = true;
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x32;
    memcpy(ecFan1, quietFan1, sizeof(quietFan1));
    ecDevice.restorePlatformFans();
    assert(!ecDevice.fanCurveRestorePending && !ecDevice.ecCurveModified && ecDevice.fanCurveLevel[0] == 0);
    assert(!memcmp(ecFan1, quietFan1, sizeof(quietFan1)) && !memcmp(ecFan2, quietFan2, sizeof(quietFan2)));
    assert(!memcmp(cpuUpper, quietUpper, sizeof(quietUpper)) && !memcmp(cpuLower, quietLower, sizeof(quietLower)));
    assert(ecDevice.ecFactoryCurve.powerMode == 2);
    // The Legion 7 16ACHg6 EC changes SPMO and keeps the table the driver wrote. That table never
    // becomes the base: a lower level still lowers the fans and Auto restores the firmware table.
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess && ecFan1[LegionFan::kPinnedPassPoints] == 28);
    ecDevice.ecRAM[LegionFan::ECv0::kPowerMode] = 0x30;
    assert(ecDevice.accessFanCurveGated(0, 4, out) == kIOReturnSuccess);
    // The Quiet table runs one speed per level, so level 4 takes its fourth running speed.
    assert(pinnedAt(21, 22, 8));
    assert(ecDevice.ecFactoryCurve.powerMode == 0 && !memcmp(ecDevice.ecFactoryCurve.speed[0], quietFan1, 8));
    assert(ecDevice.restoreFanCurve() && !ecDevice.ecCurveModified);
    assert(!memcmp(ecFan1, quietFan1, sizeof(quietFan1)) && !memcmp(ecFan2, quietFan2, sizeof(quietFan2)));
    // A pending restore on a table of another size can only follow a firmware load; that table
    // becomes the base without a write.
    assert(ecDevice.accessFanCurveGated(0, 7, out) == kIOReturnSuccess);
    ecDevice.fanCurveRestorePending = true;
    ecDevice.ecRAM[LegionFan::ECv0::kCurveSize] = 9;
    memcpy(ecFan1, fan1, sizeof(fan1));
    memcpy(ecFan2, fan2, sizeof(fan2));
    memcpy(cpuUpper, upper, sizeof(upper));
    memcpy(cpuLower, lower, sizeof(lower));
    memcpy(quietMode, ecDevice.ecRAM, sizeof(quietMode));
    ecDevice.restorePlatformFans();
    assert(!ecDevice.fanCurveRestorePending && !ecDevice.ecCurveModified && ecDevice.ecFactoryCurve.points == 9);
    assert(!memcmp(ecDevice.ecRAM, quietMode, sizeof(quietMode)));

    // EC RAM keeps a written table across restarts. A table raised above the profile's firmware
    // table, or pinned, is restored with the profile's thresholds when the backend is selected; any
    // other table is left alone.
    ReYogaNativeProfile tableProfile{};
    tableProfile.ecFirmwareSpeedCount = 9;
    tableProfile.ecFirmwarePointCounts = 1U << 9;
    memcpy(tableProfile.ecFirmwareSpeeds[0], fan1, sizeof(fan1));
    memcpy(tableProfile.ecFirmwareSpeeds[1], fan2, sizeof(fan2));
    memcpy(tableProfile.ecFirmwareCPUCelsius[0], upper, sizeof(upper));
    memcpy(tableProfile.ecFirmwareCPUCelsius[1], lower, sizeof(lower));
    IdeaVPC leftover;
    leftover.nativeProfile = &tableProfile;
    memcpy(leftover.ecRAM, pristine, sizeof(pristine));
    leftover.ecFanWindow = leftover.ecRAM;
    leftover.fanCurveBackend = IdeaVPC::FanCurveBackend::ecTable;
    LegionFan::ECCurve found{};
    const char *reason = nullptr;
    assert(leftover.readECCurve(found, &cause));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecCurveModified);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 38, 9);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 38, 9);
    assert(leftover.readECCurve(found, &cause));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecCurveModified);
    assert(!leftover.fanCurveRestorePending && !memcmp(leftover.ecFactoryCurve.speed[0], fan1, sizeof(fan1)));
    // A pinned table, even one slower than the firmware table, was written by the driver.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 17, 9);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 19, 9);
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPUUpper, LegionFan::kPinnedCPUCelsius, 9);
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPULower, LegionFan::kPinnedCPUCelsius, 9);
    assert(leftover.readECCurve(found, &cause) && LegionFan::pinnedCurve(found));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecCurveModified);
    assert(!memcmp(leftover.ecFactoryCurve.upper, upper, sizeof(upper)));
    // A pinned write stopped after its speeds leaves flat level 1 speeds (17 and 19) under the
    // firmware thresholds. No firmware loads that table, so it is restored and never becomes the base.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 17, 9);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 19, 9);
    assert(leftover.readECCurve(found, &cause) && !LegionFan::pinnedCurve(found));
    assert(!LegionFan::raisedAbove(found, tableProfile.ecFirmwareSpeeds, 9));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecCurveModified);
    assert(!memcmp(leftover.ecFactoryCurve.speed[0], fan1, sizeof(fan1)));
    // Stopped partway through the thresholds, which fall from the first point up with each lower
    // threshold before its upper one: the first points pinned, the rest the firmware's.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 17, 9);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 19, 9);
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPUUpper, LegionFan::kPinnedCPUCelsius, 3);
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPULower, LegionFan::kPinnedCPUCelsius, 4);
    assert(leftover.readECCurve(found, &cause) && !LegionFan::pinnedCurve(found));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecCurveModified);
    // A table with a speed the firmware row never uses was set by something else and is kept.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 17, 9);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 18, 9);
    UInt8 foreign[LegionFan::kECWindowBytes];
    memcpy(foreign, leftover.ecRAM, sizeof(foreign));
    assert(leftover.readECCurve(found, &cause) && leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, foreign, sizeof(foreign)));
    memcpy(leftover.ecRAM, pristine, sizeof(pristine));
    // A pinned table of a size with no recorded firmware table keeps its thresholds, which hold the
    // EC on its last point, and gets the firmware table's top speeds there.
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPUUpper, LegionFan::kPinnedCPUCelsius, 9);
    memcpy(leftover.ecRAM + LegionFan::ECv0::kCPULower, LegionFan::kPinnedCPUCelsius, 9);
    leftover.ecRAM[LegionFan::ECv0::kCurveSize] = 8;
    UInt8 pinnedSmall[LegionFan::kECWindowBytes];
    memcpy(pinnedSmall, leftover.ecRAM, sizeof(pinnedSmall));
    assert(leftover.readECCurve(found, &cause) && !leftover.restoreLeftoverECTable(found, &reason));
    assert(!strcmp(reason, IdeaVPC::kPinnedLeftoverTopSpeedReason));
    UInt8 pinnedLeft[LegionFan::kECWindowBytes];
    memcpy(pinnedLeft, pinnedSmall, sizeof(pinnedLeft));
    memset(pinnedLeft + LegionFan::ECv0::kFan1Speed, fan1[8], 8);
    memset(pinnedLeft + LegionFan::ECv0::kFan2Speed, fan2[8], 8);
    // The pass points keep the firmware's lower speeds, point 0 stopped, and the last point the
    // firmware's last upper threshold.
    memcpy(pinnedLeft + LegionFan::ECv0::kFan1Speed, fan1, LegionFan::kPinnedPassPoints);
    memcpy(pinnedLeft + LegionFan::ECv0::kFan2Speed, fan2, LegionFan::kPinnedPassPoints);
    pinnedLeft[LegionFan::ECv0::kCPUUpper + 7] = upper[8];
    assert(pinnedLeft[LegionFan::ECv0::kFan1Speed] == 0 && pinnedLeft[LegionFan::ECv0::kFan2Speed] == 0);
    assert(!memcmp(leftover.ecRAM, pinnedLeft, sizeof(pinnedLeft)));
    // The last point always runs the top speed, also when every point is one the EC passes on its way up.
    memcpy(leftover.ecRAM, pinnedSmall, sizeof(pinnedSmall));
    leftover.ecRAM[LegionFan::ECv0::kCurveSize] = 2;
    assert(leftover.readECCurve(found, &cause) && LegionFan::pinnedCurve(found));
    assert(!leftover.restoreLeftoverECTable(found, &reason));
    assert(leftover.ecRAM[LegionFan::ECv0::kFan1Speed] == 0 && leftover.ecRAM[LegionFan::ECv0::kFan1Speed + 1] == fan1[8]);
    // A one-point table cannot be told from a firmware one, so it is left alone.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 30, 1);
    memset(leftover.ecRAM + LegionFan::ECv0::kFan2Speed, 30, 1);
    leftover.ecRAM[LegionFan::ECv0::kCurveSize] = 1;
    leftover.ecRAM[LegionFan::ECv0::kCPUUpper] = 127;
    UInt8 single[LegionFan::kECWindowBytes];
    memcpy(single, leftover.ecRAM, sizeof(single));
    assert(leftover.readECCurve(found, &cause) && leftover.restoreLeftoverECTable(found, &reason));
    assert(leftover.accessFanCurveGated(0, 4, out) == kIOReturnIOError);
    assert(!memcmp(leftover.ecRAM, single, sizeof(single)));
    // A recorded size gets its own firmware table: the first points, the last upper threshold the
    // full table's last.
    tableProfile.ecFirmwarePointCounts |= 1U << 8;
    memcpy(leftover.ecRAM, pinnedSmall, sizeof(pinnedSmall));
    assert(leftover.readECCurve(found, &cause) && leftover.restoreLeftoverECTable(found, &reason));
    assert(leftover.readECCurve(found, &cause) && found.points == 8 && found.upper[7] == upper[8]);
    assert(!memcmp(found.speed[0], fan1, 8) && !memcmp(found.speed[1], fan2, 8) && !memcmp(found.upper, upper, 7));
    assert(!memcmp(found.lower, lower, 8) && !leftover.ecCurveModified);
    tableProfile.ecFirmwarePointCounts = 1U << 9;
    memcpy(leftover.ecRAM, pinnedLeft, sizeof(pinnedLeft));
    // A commit never takes a pinned table it did not write as the base.
    leftover.ecCurveModified = false;
    assert(leftover.accessFanCurveGated(0, 4, out) == kIOReturnIOError);
    assert(!memcmp(leftover.ecRAM, pinnedLeft, sizeof(pinnedLeft)));
    memcpy(leftover.ecRAM, pristine, sizeof(pristine));
    // A table below the recorded one at any point was not raised by a curve.
    memset(leftover.ecRAM + LegionFan::ECv0::kFan1Speed, 38, 9);
    leftover.ecRAM[LegionFan::ECv0::kFan2Speed + 8] = 37;
    UInt8 lowered[LegionFan::kECWindowBytes];
    memcpy(lowered, leftover.ecRAM, sizeof(lowered));
    assert(leftover.readECCurve(found, &cause));
    assert(leftover.restoreLeftoverECTable(found, &reason));
    assert(!memcmp(leftover.ecRAM, lowered, sizeof(lowered)));

    // The firmware curve of the Legion 7 16ACHg6 Balanced and Performance table, as levels on the
    // EC's own points: a curve of these levels leaves every running point at its firmware speed.
    LegionFan::ECCurve legion7{};
    legion7.points = 10;
    const UInt8 legion7Fan1[10] = {0, 17, 19, 22, 23, 26, 29, 35, 38, 45};
    const UInt8 legion7Fan2[10] = {0, 19, 20, 21, 24, 27, 30, 35, 38, 45};
    const UInt8 legion7Upper[10] = {48, 54, 58, 62, 71, 76, 81, 90, 95, 127};
    const UInt8 legion7Lower[10] = {0, 45, 51, 55, 59, 68, 72, 78, 87, 91};
    memcpy(legion7.speed[0], legion7Fan1, 10);
    memcpy(legion7.speed[1], legion7Fan2, 10);
    memcpy(legion7.upper, legion7Upper, 10);
    memcpy(legion7.lower, legion7Lower, 10);
    LegionFan::FirmwarePoint firmwarePoints[LegionFan::kECPoints];
    assert(LegionFan::firmwarePoints(legion7, firmwarePoints) == 10);
    const UInt8 expectedEntries[10] = {0, 49, 55, 59, 63, 72, 77, 82, 91, 96};
    const UInt8 expectedLevels[10] = {1, 1, 1, 1, 2, 3, 4, 5, 6, 7};
    uint8_t rows[LegionFan::kECPoints];
    for (unsigned i = 0; i < 10; ++i) {
        assert(firmwarePoints[i].entryCelsius == expectedEntries[i] && firmwarePoints[i].level == expectedLevels[i]);
        rows[i] = firmwarePoints[i].level;
    }
    LegionFan::ECCurve rowCurve{};
    assert(LegionFan::raiseCurveRows(legion7, rows, rowCurve));
    assert(rowCurve.speed[0][0] == 17 && rowCurve.speed[1][0] == 19);
    assert(!memcmp(rowCurve.speed[0] + 1, legion7Fan1 + 1, 9) && !memcmp(rowCurve.speed[1] + 1, legion7Fan2 + 1, 9));
    // Each point is raised only to its own level, so higher points keep their firmware speeds.
    const uint8_t quietStart[LegionFan::kECPoints] = {5, 5, 5, 5, 5, 5, 5, 5, 6, 7};
    assert(LegionFan::raiseCurveRows(legion7, quietStart, rowCurve));
    for (unsigned i = 0; i < 8; ++i)
        assert(rowCurve.speed[0][i] == 35 && rowCurve.speed[1][i] == 35);
    assert(rowCurve.speed[0][8] == 38 && rowCurve.speed[0][9] == 45);
    const uint8_t falling[LegionFan::kECPoints] = {2, 1, 1, 1, 1, 1, 1, 1, 1, 1};
    const uint8_t levelZero[LegionFan::kECPoints] = {0, 1, 1, 1, 1, 1, 1, 1, 1, 1};
    assert(!LegionFan::raiseCurveRows(legion7, falling, rowCurve) && !LegionFan::raiseCurveRows(legion7, levelZero, rowCurve));

    // Row-table requests: ten 3-bit levels 1-7, non-decreasing, and only the flag above them.
    auto packRows = [](const uint8_t (&levels)[LegionFan::kECPoints]) {
        unsigned value = ReYogaControl::kThinkFanCurveRowTableFlag;
        for (unsigned i = 0; i < LegionFan::kECPoints; ++i)
            value |= static_cast<unsigned>(levels[i]) << (i * ReYogaControl::kThinkFanCurveRowBits);
        return value;
    };
    const unsigned firmwareRequest = packRows(quietStart);
    assert(ReYogaControl::validThinkFanCurveRowTable(firmwareRequest));
    assert(!ReYogaControl::validThinkFanCurveLevel(firmwareRequest));
    assert(!ReYogaControl::validThinkFanCurveRowTable(packRows(falling)));
    assert(!ReYogaControl::validThinkFanCurveRowTable(packRows(levelZero)));
    assert(!ReYogaControl::validThinkFanCurveRowTable(firmwareRequest | 0x80000000U));
    assert(!ReYogaControl::validThinkFanCurveRowTable(firmwareRequest & ~ReYogaControl::kThinkFanCurveRowTableFlag));
    for (unsigned level = 0; level <= ReYogaControl::kThinkFanLevelFullSpeed; ++level)
        assert(!ReYogaControl::validThinkFanCurveRowTable(level));

    // A row-table curve runs the level of the point the firmware's thresholds select, on every point,
    // and Auto writes the firmware table back.
    memcpy(leftover.ecRAM, pristine, sizeof(pristine));
    assert(leftover.readECCurve(found, &cause));
    leftover.captureFirmwareTable(found);
    assert(leftover.textProperties.count("FanCurveFirmwareTable"));
    assert(leftover.boolProperties["FanCurveRowTable"]);
    const uint8_t stepped[LegionFan::kECPoints] = {1, 1, 2, 2, 3, 4, 4, 5, 6, 7};
    // The ramp control takes 0 or 2 to 5 as a number and only stores it; nothing reaches the EC
    // until the driver's table runs.
    leftover.add(fanRampPrompt, true, "", "EC table");
    for (const UInt32 rejected : {1U, 6U, 0x100U}) {
        OSNumber bad(rejected);
        assert(leftover.setControl(fanRampPrompt, &bad) == kIOReturnBadArgument);
    }
    OSBoolean rampFlag(true);
    assert(leftover.setControl(fanRampPrompt, &rampFlag) == kIOReturnBadArgument);
    UInt8 beforeRamp[LegionFan::kECWindowBytes];
    memcpy(beforeRamp, leftover.ecRAM, sizeof(beforeRamp));
    OSNumber rampRequest(LegionFan::kRampSlowest - 1);
    assert(leftover.setControl(fanRampPrompt, &rampRequest) == kIOReturnSuccess);
    assert(leftover.ecRampTarget == LegionFan::kRampSlowest - 1 && !leftover.ecRampCaptured);
    assert(leftover.numberProperties[fanRampPrompt] == leftover.ecRampTarget);
    assert(!memcmp(leftover.ecRAM, beforeRamp, sizeof(beforeRamp)));
    leftover.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    assert(leftover.setControl(fanRampPrompt, &rampRequest) == kIOReturnUnsupported);
    leftover.fanCurveBackend = IdeaVPC::FanCurveBackend::ecTable;
    assert(leftover.accessFanCurveGated(0, packRows(stepped), out) == kIOReturnSuccess && out[2] == 7);
    assert(leftover.ecRowTable && leftover.ecCurveModified);
    for (const unsigned point : {0U, 7U}) {
        leftover.ecRAM[LegionFan::ECv0::kCPUTempInput] = point ? 85 : 0;
        leftover.stepPinnedECTable();
        const UInt8 expected = std::max(fan1[point], LegionFan::levelSpeed(leftover.ecFactoryCurve, 0, stepped[point]));
        for (unsigned i = 0; i < 9; ++i) {
            const UInt8 own = leftover.ecFactoryCurve.speed[0][i];
            const bool pass = i < LegionFan::kPinnedPassPoints && own < expected;
            assert(leftover.ecRAM[LegionFan::ECv0::kFan1Speed + i] == (pass ? own : expected));
        }
        // The level shown is the one the pinned point runs; the reply keeps the table's top level.
        assert(leftover.numberProperties["FanCurveRunningLevel"] == stepped[point]);
        for (const UInt32 base : {LegionFan::ECv0::kFanAccel, LegionFan::ECv0::kFanDecel}) {
            for (unsigned i = 0; i < LegionFan::kECPoints; ++i)
                assert(leftover.ecRAM[base + i] == (i < found.points ? leftover.ecRampTarget : pristine[base + i]));
        }
    }
    leftover.ecRAM[LegionFan::ECv0::kCPUTempInput] = 0;
    // A ramp restore the EC refuses keeps the captured rows for the next return to firmware control.
    leftover.ecRAM[LegionFan::ECv0::kLockFan] = 1;
    leftover.restoreECRamp();
    assert(leftover.ecRampCaptured && leftover.ecRAM[LegionFan::ECv0::kFanAccel] == leftover.ecRampTarget);
    leftover.ecRAM[LegionFan::ECv0::kLockFan] = 0;
    // Auto is confirmed only with the ramp back; the refused restore is retried.
    leftover.fanCurveWatchdogArmed = false;
    leftover.ecRAM[LegionFan::ECv0::kLockFan] = 1;
    assert(leftover.accessFanCurveGated(0, ReYogaControl::kThinkFanLevelAuto, out) == kIOReturnIOError);
    assert(leftover.fanCurveRestorePending && leftover.fanCurveWatchdogArmed && !leftover.fanCurveReturned());
    leftover.ecRAM[LegionFan::ECv0::kLockFan] = 0;
    // Firmware control restores the firmware's ramp with its table, so the EC RAM matches the start.
    assert(leftover.accessFanCurveGated(0, ReYogaControl::kThinkFanLevelAuto, out) == kIOReturnSuccess);
    assert(!leftover.ecRampCaptured);
    // The ramp is captured per point as the table grows, and a restore writes back only the points the
    // driver's ramp covered: a point outside the table keeps what firmware holds there now.
    {
        namespace E = LegionFan::ECv0;
        const unsigned last = LegionFan::kECPoints - 1;
        leftover.keepECRamp(found.points);
        assert(leftover.ecRampCaptured == (1U << found.points) - 1);
        leftover.ecRAM[E::kFanAccel + last] = 3;
        leftover.ecRAM[E::kFanDecel + last] = 3;
        leftover.restoreECRamp();
        assert(!leftover.ecRampCaptured && leftover.ecRAM[E::kFanAccel + last] == 3);
        leftover.keepECRamp(found.points);
        leftover.keepECRamp(LegionFan::kECPoints);
        assert(leftover.ecRampCaptured == (1U << LegionFan::kECPoints) - 1);
        assert(leftover.ecFirmwareRamp[0][last] == 3 && leftover.ecFirmwareRamp[1][last] == 3);
        assert(leftover.ecRAM[E::kFanAccel + last] == leftover.ecRampTarget);
        leftover.restoreECRamp();
        assert(!leftover.ecRampCaptured && leftover.ecRAM[E::kFanAccel + last] == 3);
        // A point firmware already holds at the target is not captured, so its next change stays.
        leftover.ecRAM[E::kFanAccel + last] = leftover.ecRAM[E::kFanDecel + last] = leftover.ecRampTarget;
        leftover.keepECRamp(LegionFan::kECPoints);
        assert(!(leftover.ecRampCaptured & 1U << last));
        leftover.ecRAM[E::kFanAccel + last] = 2;
        leftover.restoreECRamp();
        assert(leftover.ecRAM[E::kFanAccel + last] == 2);
        leftover.ecRAM[E::kFanAccel + last] = pristine[E::kFanAccel + last];
        leftover.ecRAM[E::kFanDecel + last] = pristine[E::kFanDecel + last];
        assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)));
    }
    OSNumber firmwareRamp(0);
    assert(leftover.setControl(fanRampPrompt, &firmwareRamp) == kIOReturnSuccess && leftover.ecRampTarget == 0);
    assert(!leftover.numberProperties.count("FanCurveRunningLevel"));
    assert(!memcmp(leftover.ecRAM, pristine, sizeof(pristine)) && !leftover.ecRowTable && !leftover.ecCurveModified);
    // Backends without EC points refuse row tables.
    leftover.fanCurveBackend = IdeaVPC::FanCurveBackend::firmwareTable;
    assert(leftover.accessFanCurveGated(0, packRows(stepped), out) == kIOReturnUnsupported);
    leftover.fanCurveBackend = IdeaVPC::FanCurveBackend::ecTable;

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
    // A write without a readback leaves the state unknown, so the next refresh reads it again.
    dev.touchpadReadFails = true;
    assert(dev.setControl("TouchpadLock", &one) == kIOReturnIOError && !dev.touchpadStateKnown);
    dev.touchpadReadFails = false;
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

    // Read-only CPUPowerLimitDiagnostics populates parsed values + raw buffer, caches per mode/wake,
    // and retries cleanly after transient errors.
    dev.wmig = &dev.mockWMI;
    dev.mockWMI.thermalMode = 0xFF;
    dev.mockWMI.thermalReadable = true;
    dev.mockWMI.diagQueries = 0;
    dev.cpuLimitDiagValid = false;
    dev.cpuLimitDiagHasTransientError = false;
    dev.mockWMI.diagTransientError = true;
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 4);
    assert(dev.cpuLimitDiagHasTransientError);
    auto *diagMap = OSDynamicCast(OSDictionary, dev.properties["CPUPowerLimitDiagnostics"]);
    assert(diagMap != nullptr);
    auto *tempErr = OSDynamicCast(OSDictionary, diagMap->getObject("CPUTempLimit"));
    assert(tempErr != nullptr);
    auto *errStatus = OSDynamicCast(OSString, tempErr->getObject("Status"));
    assert(errStatus != nullptr && errStatus->value == "temporarily_unavailable");

    dev.mockWMI.diagTransientError = false;
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 8);
    assert(!dev.cpuLimitDiagHasTransientError);
    diagMap = OSDynamicCast(OSDictionary, dev.properties["CPUPowerLimitDiagnostics"]);
    auto *tempOk = OSDynamicCast(OSDictionary, diagMap->getObject("CPUTempLimit"));
    assert(tempOk != nullptr);
    auto *okStatus = OSDynamicCast(OSString, tempOk->getObject("Status"));
    assert(okStatus != nullptr && okStatus->value == "ok");
    auto *rawBuf = OSDynamicCast(OSData, tempOk->getObject("Raw"));
    assert(rawBuf != nullptr && rawBuf->getLength() == 5);
    assert(OSDynamicCast(OSNumber, tempOk->getObject("Current"))->value == 92);
    assert(OSDynamicCast(OSNumber, tempOk->getObject("Default"))->value == 90);
    assert(OSDynamicCast(OSNumber, tempOk->getObject("Min"))->value == 85);
    assert(OSDynamicCast(OSNumber, tempOk->getObject("Max"))->value == 100);
    assert(OSDynamicCast(OSNumber, tempOk->getObject("Step"))->value == 1);

    // Same thermal mode reuses cached diagnostics (zero additional WMI calls).
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 8);

    // Thermal mode change (e.g. external Fn+Q) refreshes diagnostics.
    dev.mockWMI.thermalMode = 2;
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 12);

    // Wake invalidation refreshes diagnostics.
    dev.cpuLimitDiagValid = false;
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 16);

    // Firmware without the extended methods fails every read: retries stop instead of repeating on each poll,
    // and a mode change or wake starts them again.
    dev.mockWMI.diagTransientError = true;
    dev.mockWMI.diagQueries = 0;
    dev.cpuLimitDiagValid = false;
    for (int poll = 0; poll < 50; ++poll)
        dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 4 * (1 + IdeaVPC::kCPULimitDiagRetries));
    dev.mockWMI.thermalMode = 0xFF;
    dev.mockWMI.diagTransientError = false;
    dev.updatePowerStatus();
    assert(dev.mockWMI.diagQueries == 4 * (2 + IdeaVPC::kCPULimitDiagRetries));
    assert(!dev.cpuLimitDiagHasTransientError);
    dev.mockWMI.thermalMode = 2;
    dev.updatePowerStatus();

    // Real compiled tests for unified extended CPU limits journal, PowerLimitRanges,
    // transient errors, failed readback, mode changes (app & external Fn+Q), and mixed native edits.
    {
        IdeaVPC cpu;
        cpu.gzSmartFanCap = cpu.gzCustomThermalCap = true;
        cpu.mockWMI.thermalMode = 0xFF;
        cpu.mockWMI.thermalReadable = true;
        cpu.mockWMI.cpuLimitFullSupport = true;
        cpu.mockWMI.powerPresent[0] = true; // native CPUBoostPower alongside WMB3 limits

        // 1. PowerLimitRanges includes Peak, TempLimit, CrossLoad alongside boost without overwrite.
        cpu.updatePowerStatus();
        auto *pubRanges = OSDynamicCast(OSDictionary, cpu.properties["PowerLimitRanges"]);
        assert(pubRanges != nullptr);
        assert(pubRanges->getObject("CPUBoostPower") != nullptr);
        assert(pubRanges->getObject("CPUPeakPower") != nullptr);
        assert(pubRanges->getObject("CPUTempLimit") != nullptr);
        assert(pubRanges->getObject("CPUCrossLoadPower") != nullptr);
        auto *peakRangeDict = OSDynamicCast(OSDictionary, pubRanges->getObject("CPUPeakPower"));
        assert(OSDynamicCast(OSNumber, peakRangeDict->getObject("Min"))->value == 35);
        assert(OSDynamicCast(OSNumber, peakRangeDict->getObject("Max"))->value == 95);
        assert(OSDynamicCast(OSNumber, peakRangeDict->getObject("Step"))->value == 1);
        assert(OSDynamicCast(OSNumber, peakRangeDict->getObject("Default"))->value == 65);

        // 2. A model without a hardware profile gets every limit its firmware reports, and only those.
        OSNumber temp95(95), temp80(80), temp90(90), peak80(80), cross40(40), watts75(75);
        assert(cpu.nativeProfile == nullptr && cpu.available("CPUTempLimit") && !cpu.available("APUsPPTPower"));
        assert(cpu.setControl("APUsPPTPower", &cross40) == kIOReturnUnsupported && cpu.mockWMI.cpuLimitWrites == 0);
        cpu.mockWMI.apuLimitSupport = true;
        cpu.cpuLimitDiagValid = false;
        cpu.updatePowerStatus();
        assert(cpu.available("APUsPPTPower"));
        assert(cpu.setControl("APUsPPTPower", &cross40) == kIOReturnSuccess && cpu.mockWMI.cpuLimitValues[2] == 40);
        assert(cpu.restorePowerLimits() && cpu.mockWMI.cpuLimitValues[2] == 45);
        cpu.mockWMI.apuLimitSupport = false;
        cpu.cpuLimitDiagValid = false;

        // 3. Outside Custom (0xFF) limits are marked unavailable and writes are rejected.
        cpu.mockWMI.thermalMode = 2;
        cpu.updatePowerStatus();
        assert(!cpu.available("CPUTempLimit"));
        assert(cpu.setControl("CPUTempLimit", &temp95) != kIOReturnSuccess);

        // Runtime guard also rejects if external Fn+Q leaves Custom before setControl runs.
        cpu.mockWMI.thermalMode = 0xFF;
        cpu.updatePowerStatus();
        assert(cpu.available("CPUTempLimit") && cpu.available("CPUPeakPower") && cpu.available("CPUCrossLoadPower"));
        assert(!cpu.available("APUsPPTPower"));
        cpu.mockWMI.thermalMode = 2;
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnNotReady);
        cpu.mockWMI.thermalMode = 0xFF;

        // 4. Changing ONLY one new limit enables CPUPowerReset, sets CPUPowerModified & pending profile.
        cpu.updatePowerStatus();
        // Out-of-range rejected
        assert(cpu.setControl("CPUTempLimit", &temp80) == kIOReturnBadArgument);
        assert(!cpu.powerLimitsSaved);
        // Valid write on ONLY CPUTempLimit (baseline 92 -> 95)
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnSuccess);
        assert(cpu.mockWMI.cpuLimitValues[1] == 95);
        assert(cpu.powerLimitsSaved);
        cpu.updatePowerStatus();
        assert(cpu.boolProperties["CPUPowerModified"]);
        assert(cpu.numberProperties["CPUPowerPendingProfile"] == 0xFF);
        assert(cpu.available("CPUPowerReset"));
        assert(cpu.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);
        assert(cpu.mockWMI.cpuLimitValues[1] == 92 && !cpu.powerLimitsSaved);
        cpu.updatePowerStatus();
        assert(!cpu.boolProperties["CPUPowerModified"]);
        assert(cpu.numberProperties.count("CPUPowerPendingProfile") == 0);

        // 5. Failed readback preserves baseline so restorePowerLimits() recovers it.
        cpu.mockWMI.cpuLimitWriteFails = true;
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnIOError);
        assert(cpu.powerLimitsSaved && cpu.mockWMI.cpuLimitValues[1] == 95);
        cpu.mockWMI.cpuLimitWriteFails = false;
        assert(cpu.restorePowerLimits() && !cpu.powerLimitsSaved && cpu.mockWMI.cpuLimitValues[1] == 92);

        // 6. Mode change via app (0xFF -> Balanced 2) restores before switching.
        assert(cpu.setControl("CPUPeakPower", &peak80) == kIOReturnSuccess);
        assert(cpu.mockWMI.cpuLimitValues[0] == 80 && cpu.powerLimitsSaved);
        OSNumber balMode(2), perfMode(3), customMode(0xFF);
        assert(cpu.setControl("SmartFanMode", &balMode) == kIOReturnSuccess);
        assert(cpu.mockWMI.thermalMode == 2 && cpu.mockWMI.cpuLimitValues[0] == 90 && !cpu.powerLimitsSaved);

        // 7. External Fn+Q leaves Custom while a new limit is modified: switching to Performance is blocked,
        //    reset is unavailable in Balanced, and returning to Custom restores the original value.
        cpu.mockWMI.thermalMode = 0xFF;
        cpu.updatePowerStatus();
        assert(cpu.setControl("CPUCrossLoadPower", &cross40) == kIOReturnSuccess);
        assert(cpu.mockWMI.cpuLimitValues[3] == 40 && cpu.powerLimitsSaved);
        cpu.mockWMI.thermalMode = 2; // Simulated external Fn+Q
        cpu.updatePowerStatus();
        assert(!cpu.available("CPUPowerReset"));
        assert(cpu.setControl("SmartFanMode", &perfMode) == kIOReturnNotReady);
        assert(cpu.setControl("SmartFanMode", &customMode) == kIOReturnSuccess);
        assert(cpu.mockWMI.thermalMode == 0xFF && cpu.mockWMI.cpuLimitValues[3] == 55 && !cpu.powerLimitsSaved);

        // 8. Mixed native CPUBoostPower + WMB3 CPUTempLimit in Custom share one journal cleanly.
        cpu.updatePowerStatus();
        assert(cpu.setControl("CPUTempLimit", &temp90) == kIOReturnSuccess);
        assert(!cpu.powerLimitsUseNative && cpu.powerLimitsSaved);
        cpu.updatePowerStatus();
        assert(cpu.available("CPUBoostPower"));
        assert(cpu.setControl("CPUBoostPower", &watts75) == kIOReturnSuccess);
        assert(cpu.powerLimitsUseNative && cpu.powerLimitsSaved);
        cpu.updatePowerStatus();
        assert(cpu.available("CPUPowerReset"));
        assert(cpu.setControl("CPUPowerReset", &zero) == kIOReturnSuccess);
        assert(!cpu.powerLimitsSaved && cpu.mockWMI.cpuLimitValues[1] == 92 && cpu.mockWMI.powerValue[0] == 60);

        // 9. Transient read error removes stale value property instead of reporting unsupported.
        cpu.numberProperties["CPUTempLimit"] = 99;
        cpu.mockWMI.diagTransientError = true;
        cpu.cpuLimitDiagValid = false;
        cpu.updatePowerStatus();
        assert(cpu.numberProperties.count("CPUTempLimit") == 0);
        assert(!cpu.available("CPUTempLimit"));

        // 10. Reset stays available after the retries for a failing reading have run out.
        cpu.mockWMI.diagTransientError = false;
        cpu.cpuLimitDiagValid = false;
        cpu.updatePowerStatus();
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnSuccess);
        cpu.mockWMI.diagTransientError = true;
        for (int poll = 0; poll < 10; ++poll)
            cpu.updatePowerStatus();
        assert(!cpu.available("CPUTempLimit") && cpu.available("CPUPowerReset"));
        assert(cpu.setControl("CPUPowerReset", &zero) == kIOReturnSuccess && cpu.mockWMI.cpuLimitValues[1] == 92);
        cpu.mockWMI.diagTransientError = false;

        // 11. Fn+Q between two restores keeps the limits that belong to the mode it left.
        cpu.updatePowerStatus();
        assert(cpu.setControl("CPUPeakPower", &peak80) == kIOReturnSuccess);
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnSuccess);
        const unsigned writes = cpu.mockWMI.cpuLimitWrites;
        cpu.mockWMI.fnQAfterReads = 3;
        assert(!cpu.restorePowerLimits() && cpu.mockWMI.cpuLimitWrites == writes + 1);
        assert(!cpu.powerLimitModified[2] && cpu.powerLimitModified[3] && cpu.originalPowerLimits[3] == 92);
        cpu.mockWMI.thermalMode = 0xFF;
        // A switch during the write itself leaves that limit pending too.
        cpu.mockWMI.fnQAfterReads = 2;
        assert(!cpu.restorePowerLimits() && cpu.powerLimitModified[3]);
        // A mode mismatch is reported only while it lasts.
        assert(!cpu.restorePowerLimits() && cpu.textProperties.count("CPUPowerRestoreReason"));
        cpu.mockWMI.thermalMode = 0xFF;
        cpu.mockWMI.cpuLimitWriteFails = true;
        assert(!cpu.restorePowerLimits() && !cpu.textProperties.count("CPUPowerRestoreReason"));
        cpu.mockWMI.cpuLimitWriteFails = false;
        assert(cpu.restorePowerLimits() && cpu.mockWMI.cpuLimitValues[1] == 92);

        // 12. A current value that could not be written back makes the control unavailable, not the write fail.
        cpu.mockWMI.cpuLimitValues[1] = 0;
        cpu.mockWMI.powerValue[0] = 61;
        cpu.cpuLimitDiagValid = false;
        cpu.updatePowerStatus();
        assert(!cpu.available("CPUTempLimit") && !cpu.available("CPUBoostPower") && cpu.available("CPUPeakPower"));
        cpu.mockWMI.cpuLimitValues[1] = 92;
        cpu.mockWMI.powerValue[0] = 60;
        cpu.cpuLimitDiagValid = false;
        cpu.updatePowerStatus();
        assert(cpu.available("CPUTempLimit") && cpu.available("CPUBoostPower"));

        // 13. A refused edit still drops the cached reading it replaced.
        assert(cpu.cpuLimitDiagValid && cpu.setControl("CPUTempLimit", &temp80) == kIOReturnBadArgument);
        assert(!cpu.cpuLimitDiagValid);

        // 14. A switch through DYTC also restores the limits first.
        assert(cpu.setControl("CPUTempLimit", &temp95) == kIOReturnSuccess);
        cpu.gzSmartFanCap = false;
        cpu.dytcSupported = true;
        cpu.mockWMI.cpuLimitWriteFails = true;
        assert(cpu.setControl("SmartFanMode", &balMode) == kIOReturnIOError && cpu.lastThermalProfile == 0);
        cpu.mockWMI.cpuLimitWriteFails = false;
        assert(cpu.setControl("SmartFanMode", &balMode) == kIOReturnSuccess && cpu.lastThermalProfile == 2);
        assert(cpu.mockWMI.cpuLimitValues[1] == 92 && !cpu.powerLimitsSaved);
    }

    // The older CPU interface follows the same mode as the app, also when one mode getter always answers 0.
    {
        IdeaVPC older;
        older.mockWMI.legacyPresent[0] = true;
        older.mockWMI.legacyModeStuck = true;
        older.mockWMI.thermalMode = 2;
        OSNumber watts75(75);
        assert(older.setControl("CPUBoostPower", &watts75) == kIOReturnSuccess && older.powerLimitsProfile == 2);
        older.mockWMI.thermalMode = 3;
        assert(!older.restorePowerLimits() && older.mockWMI.powerValue[0] == 75);
        older.mockWMI.thermalMode = 2;
        assert(older.restorePowerLimits() && older.mockWMI.powerValue[0] == 60);
        // Firmware that reports none of the known modes keeps its limits, tied to the value it does report.
        IdeaVPC unknown;
        unknown.mockWMI.legacyPresent[0] = true;
        unknown.mockWMI.noKnownMode = true;
        unknown.updatePowerStatus();
        assert(unknown.available("CPUBoostPower"));
        assert(unknown.setControl("CPUBoostPower", &watts75) == kIOReturnSuccess && unknown.powerLimitsProfile == 0);
        unknown.updatePowerStatus();
        assert(unknown.available("CPUPowerReset"));
        assert(unknown.setControl("CPUPowerReset", &zero) == kIOReturnSuccess && unknown.mockWMI.powerValue[0] == 60);
    }

    // A refusal of SetFanCooling outlives a failed capability read.
    {
        IdeaVPC cooling;
        cooling.mockWMI.coolingCapability = 0;
        cooling.mockWMI.coolingReadable = true;
        assert(!cooling.gameZoneCoolingAllowed());
        cooling.mockWMI.coolingReadable = false;
        assert(!cooling.gameZoneCoolingAllowed());
        cooling.mockWMI.coolingReadable = true;
        cooling.mockWMI.coolingCapability = 1;
        assert(cooling.gameZoneCoolingAllowed());
        cooling.mockWMI.coolingReadable = false;
        assert(cooling.gameZoneCoolingAllowed());
    }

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
