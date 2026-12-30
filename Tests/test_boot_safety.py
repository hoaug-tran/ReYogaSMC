# SPDX-License-Identifier: GPL-2.0-only
"""Source-level safety regressions; these do not simulate firmware or prove bootability."""

import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import normalized_code, app_sources, kernel_sources, function, read_sources
except ImportError:
    from source_tools import normalized_code, app_sources, kernel_sources, function, read_sources

ROOT = pathlib.Path(__file__).resolve().parents[1]


def source(path):
    owner = pathlib.Path(path).stem
    if owner in ('IdeaVPC', 'ThinkVPC', 'ReYogaVPC', 'IdeaWMI') and path.endswith('.cpp'):
        return kernel_sources(owner)
    if path == 'ReYogaSMCApp/Hardware/HardwareManager.swift':
        return app_sources()
    return (ROOT / path).read_text(encoding='utf-8')


class BootSafetyTests(unittest.TestCase):
    def test_driver_boot_arguments_share_the_rey_prefix(self):
        # liludelay and -liludbgall are Lilu's own switches, honored by every Lilu plugin.
        shared = {'liludelay', '-liludbgall'}
        names = set()
        for path in (ROOT / 'ReYogaSMC').rglob('*.[ch]*'):
            text = path.read_text(encoding='utf-8', errors='ignore')
            names.update(re.findall(r'(?:PE_parse_boot_argn|checkKernelArgument|hasBootArgument)\(\s*"([^"]+)"', text))
            for group in re.findall(r'Arguments\[\]\s*=\s*\{([^}]*)\}', text):
                names.update(re.findall(r'"([^"]+)"', group))
        self.assertTrue(names)
        self.assertEqual({name for name in names if not name.startswith('-rey')}, shared)
        documented = set(re.findall(r'^\| `(-[a-z]+)` ', (ROOT / 'Docs/compatibility.md').read_text(encoding='utf-8'), re.M))
        self.assertEqual(documented, names - shared)

    def test_lilu_gates_every_service_before_it_starts(self):
        start = function(source('ReYogaSMC/ReYogaSMC.cpp'), 'kern_return_t ADDPR(kern_start)(')
        self.assertIn('lilu.shouldLoad(', start)
        self.assertIn('{"-reyoff"}', start)
        self.assertIn('{"-reybeta"}', start)
        self.assertIn('ADDPR(startSuccess) = error == LiluAPI::Error::NoError', start)
        base = source('ReYogaSMC/ReYogaBaseService.cpp')
        self.assertIn('if (!ADDPR(startSuccess))', function(base, 'IOService *ReYogaBaseService::probe('))
        self.assertIn('!ADDPR(startSuccess) ||', function(base, 'bool ReYogaBaseService::start('))
        smc = function(source('ReYogaSMC/ReYogaSMC.cpp'), 'IOService *ReYogaSMC::probe(')
        self.assertIn('if (!ADDPR(startSuccess))', smc)

    def test_periodic_pollers_allow_leeway_and_fan_watchdog_stays_exact(self):
        helper = function(source('ReYogaSMC/common.h'), 'inline IOReturn armPollingTimer(')
        self.assertIn('periodMS / 10', helper)
        self.assertIn('kIOTimeOptionsWithLeeway', helper)
        for path, timers in (
            ('ReYogaSMC/ReYogaSMC.cpp', ('poller',)),
            ('ReYogaSMC/Platform/IdeaVPC.cpp', ('telemetryPoller', 'brightnessPoller')),
        ):
            text = source(path)
            for timer in timers:
                with self.subTest(path=path, timer=timer):
                    self.assertIn(f'armPollingTimer({timer},', text)
                    self.assertNotIn(f'{timer}->setTimeoutMS(', text)
        fan = source('ReYogaSMC/Platform/ThinkVPCFan.cpp')
        self.assertIn('thinkFanWatchdog->setTimeoutMS(ReYogaControl::kThinkFanWatchdogPeriodMS)', fan)
        self.assertNotIn('armPollingTimer', fan)

    def test_settings_restore_waits_only_while_profile_matching_retries(self):
        manager = source('ReYogaSMCApp/Hardware/HardwareManager.swift')
        restore = function(manager, 'private func restoreSavedControlsIfNeeded(')
        self.assertIn('profileMatchPending = props["ProfileMatchPending"] as? Bool == true', restore)
        self.assertNotIn('== "identity_unavailable"', restore)
        # Choices made while matching is pending are saved before the restore reads the settings.
        self.assertLess(restore.index('choicesBeforeIdentity.forEach'), restore.index('stopInterruptedCPULimits(loadHardwareSettings())'))
        save = function(manager, 'private func saveHardwareSetting(')
        self.assertIn('choicesBeforeIdentity.append((key, value))', save)
        # Fan helpers wait for the final identity, so their saved mode and curve keys match the settings.
        self.assertIn('props["ProfileMatchPending"] as? Bool == true ? 0', manager)
        connection = source('ReYogaSMCApp/Application/DriverConnection.swift')
        for name in ('private func handleDeferredThinkFanProtocol(', 'private func initializeThinkFans('):
            with self.subTest(function=name):
                self.assertIn('getBoolean("ProfileMatchPending", context.service)', function(connection, name))
        identity = source('ReYogaSMC/Platform/IdeaVPCIdentity.cpp')
        profile = identity[identity.index('void IdeaVPC::initNativeProfile('):]
        # A retry keeps pending set until it finishes, so the app never reads a half-published identity.
        self.assertNotIn('setProperty("ProfileMatchPending", false)', profile)
        self.assertIn('setProperty("ProfileMatchPending", profileRetriesLeft > 0)', profile)
        poller = source('ReYogaSMC/Platform/IdeaVPC.cpp')
        retry = poller[poller.index('if (!self->nativeProfile && self->profileRetriesLeft)'):]
        self.assertLess(retry.index('if (!self->profileRetriesLeft || self->nativeProfile)'),
                        retry.index('self->updateTelemetry()'))
        self.assertIn('setProperty("ProfileMatchPending", false)', retry)
        self.assertIn('profileRetriesLeft = 0;\n            setProperty("ProfileMatchPending", false);', poller)

    def test_firmware_identity_never_depends_on_dsdt_checksum_or_hash(self):
        # BIOS updates and patched tables change the checksum and any hash; identity and matching must not.
        identity = source('ReYogaSMC/Platform/IdeaVPCIdentity.cpp')
        profile = function(identity, 'void IdeaVPC::initNativeProfile(')
        vpc = source('ReYogaSMC/ReYogaVPC.cpp')
        collect = function(vpc, 'bool ReYogaVPC::collectFirmwareIdentity(')
        for name, body in (('initNativeProfile', profile), ('collectFirmwareIdentity', collect)):
            with self.subTest(function=name):
                self.assertIn('setProperty("FirmwareDSDTOEMTableID", oemTableID)', body)
                for banned in ('checksum +=', 'checksum == 0', 'if (checksum)', 'SHA256', 'FirmwareDSDTChecksum'):
                    self.assertNotIn(banned, body)
        for path in ('ReYogaSMCApp/Hardware/ACPI/ThinkPadACPI.swift', 'ReYogaSMCApp/Hardware/Profiles/HardwareProfiles.swift'):
            with self.subTest(path=path):
                self.assertNotIn('reduce(UInt8(0), { $0 &+ $1 }) == 0', source(path))

    def test_fan_curve_activity_is_released_when_monitoring_stops(self):
        manager = source('ReYogaSMCApp/Hardware/HardwareManager.swift')
        hold = function(manager, 'private func holdCurveActivity(')
        self.assertIn('.userInitiatedAllowingIdleSystemSleep', hold)
        self.assertIn('endActivity(activity)', hold)
        start = function(manager, 'public func startMonitoring(')
        self.assertIn('self.holdCurveActivity(curveActive)', start)
        self.assertIn('pendingCurveResume == true', start)
        stop = function(manager, 'public func stopMonitoring(')
        self.assertLess(stop.index('stopCurve(reason: .monitoringStopped)'), stop.index('holdCurveActivity(false)'))

    def test_cpu_power_accepts_only_validated_records_and_reads_back(self):
        header = source('ReYogaSMC/WMI/IdeaWMI.hpp')
        impl = source('ReYogaSMC/WMI/IdeaWMI.cpp')
        self.assertNotIn('cpuPowerAccessEnabled', header + impl)
        self.assertNotIn('-reycpupower', impl)
        getter = function(impl, 'bool IdeaWMIGameZone::getPowerLimit(')
        self.assertIn('(query != kCPUMethodGetBoost && query != kCPUMethodGetSustained)', getter)
        self.assertIn('data->getLength() == 16', getter)
        self.assertIn('range[1] > 0 && range[2] <= range[0] && range[0] <= range[3] && range[2] < range[3]', getter)
        setter = function(impl, 'bool IdeaWMIGameZone::setPowerLimit(')
        self.assertIn('(query != kCPUMethodSetBoost && query != kCPUMethodSetSustained)', setter)
        writer = function(impl, 'bool IdeaWMIGameZone::setCPUMethodData(')
        self.assertIn('evaluateMethod(LENOVO_CPU_METHOD,', writer)
        self.assertLess(setter.index('setCPUMethodData('), setter.index('getPowerLimit(query - 1, readback)'))
        self.assertIn('readback[0] == watts', setter)

    def test_feature_refresh_prefers_capdata_and_probes_legacy_once(self):
        body = function(source('ReYogaSMC/Platform/IdeaVPC.cpp'), 'void IdeaVPC::updateFeatureStatus(')
        self.assertEqual(body.count('getPowerLimit('), 1)  # loop executes at most twice
        self.assertLess(body.index('getOtherModePowerLimit('), body.index('wmig->getPowerLimit('))
        self.assertRegex(body, r'!\(hasNative\s*&&\s*nativeWritable\)\s*&&\s*!nativeBound\s*&&\s*wmig\s*&&\s*wmig->getPowerLimit')
        self.assertIn('(!powerLimitModified[0] || powerSupported[0])', body)
        self.assertIn('(!powerLimitModified[1] || powerSupported[1])', body)

    def test_wmi_isolation_covers_alternative_personalities(self):
        for path in ('ReYogaSMC/ReYogaWMI.cpp', 'ReYogaSMC/Platform/DYVPC.cpp'):
            text = source(path)
            self.assertIn('"-reynowmi"', text)
            self.assertTrue('PE_parse_boot_argn("-reynowmi"' in text or 'hasBootArgument("-reynowmi")' in text)
            self.assertLess(text.index('"-reynowmi"'), text.index('YWMI'))
        idea = source('ReYogaSMC/Platform/IdeaVPC.hpp')
        self.assertIn('vendorWMISupport = !safeMode && !PE_parse_boot_argn("-reynowmi"', idea)

    def test_bridge_isolation_precedes_firmware_identity_read(self):
        self.assertIn(
            normalized_code('legionBridge = !bridgeDisabled && ec->evaluateInteger("RYID"'),
            normalized_code(source('ReYogaSMC/Platform/IdeaVPC.cpp')),
        )

    def test_trace_surrounds_wmi_calls_including_success(self):
        text = source('ReYogaSMC/WMI.cpp')
        for method in ('evaluateMethod', 'queryBlock', 'executeMethod'):
            body = text.split(f'WMI::{method}(', 1)[1].split('\n}', 1)[0]
            before, after = body.split('mDevice->evaluateObject(', 1)
            self.assertIn('Firmware begin:', before)
            self.assertIn('Firmware end:', after)

    def test_successful_firmware_trace_is_bounded(self):
        wmi = source('ReYogaSMC/WMI.cpp')
        self.assertIn('static constexpr UInt32 kFirmwareTraceCallLimit = 128;', source('ReYogaSMC/WMI.h'))
        self.assertIn('while (calls < kFirmwareTraceCallLimit)', wmi)
        self.assertIn('OSCompareAndSwap(calls, calls + 1', wmi)
        self.assertNotIn('GUID %s matched, verifying flag', wmi)
        idea = source('ReYogaSMC/Platform/IdeaVPC.cpp')
        self.assertIn('static constexpr UInt32 kTracedFirmwareRefreshes = 4;', source('ReYogaSMC/Platform/IdeaVPC.hpp'))
        self.assertIn('firmwareTrace && sampleSequence < kTracedFirmwareRefreshes', idea)
        self.assertIn('firmwareRefreshTraces < kTracedFirmwareRefreshes', idea)
        self.assertIn('sampleSequence % (detailedTelemetry ? 4 : 20)', idea)
        self.assertNotIn('0x113f sync found', source('ReYogaSMC/bmfdec.c'))

    def test_wmi_methods_always_receive_an_input_argument(self):
        body = source('ReYogaSMC/WMI.cpp').split('IOReturn WMI::evaluateMethod(', 1)[1].split('\n}', 1)[0]
        self.assertIn('OSData::withCapacity(0)', body)
        self.assertIn('evaluateObject(methodName, result, params, 3)', body)
        self.assertNotIn('input ? 3 : 2', body)

    def test_optional_bmf_metadata_does_not_emit_per_item_boot_errors(self):
        parser = source('ReYogaSMC/bmfparser.cpp')
        self.assertNotIn('ReYogaBMF::%s', parser)
        wmi = source('ReYogaSMC/WMI.cpp')
        self.assertIn('WMI BMF metadata incomplete; continuing with _WDG descriptors', wmi)

    def test_native_profile_uses_shared_identity_selector(self):
        text = source('ReYogaSMC/Platform/IdeaVPC.cpp')
        self.assertIn('ProfileMatchState', text)
        self.assertIn('ReYogaFirmware::select', text)
        self.assertIn('candidate->id', text)

    def test_bridge_identity_does_not_override_native_profile(self):
        text = source('ReYogaSMC/Platform/IdeaVPC.cpp')
        self.assertIn('ACPIBridgeProfile', text)
        self.assertNotIn('setProperty("HardwareProfile", identity)', text)

    def test_live_bios_review_is_limited_to_named_reads(self):
        header = source('ReYogaSMC/ReYogaFirmwareProfiles.hpp')
        import json

        profile = json.loads(source('HardwareProfiles/legion7-16achg6.json'))
        for retired in ('verified_writes', 'ec_base', 'ec_size', 'offsets', 'bridge_kind'):
            self.assertNotIn(retired, profile)
        self.assertIn('17aa:3a58', header)
        identity_src = source('ReYogaSMC/Platform/IdeaVPCIdentity.cpp')
        self.assertIn('bridgeID == 0x52590101', identity_src)
        for retired_symbol in ('0x52590102', 'RYVW', 'FirmwareDSDTSHA256', 'hasSystemMemoryRegion'):
            self.assertNotIn(retired_symbol, identity_src)
        template = normalized_code(source('HardwareProfiles/SSDT-ReYoga-readonly.template.dsl'))
        for unsafe in ('OperationRegion', 'RYFS', 'RYFA', 'RYFF', 'RYVW', 'RYER'):
            self.assertNotIn(unsafe, template)

        text = source('ReYogaSMC/Platform/IdeaVPC.cpp')
        for property_name in (
            'ProfileMatchStage',
            'ProfileMatchReason',
            'ProfileMatchProfilesChecked',
            'ProfileMatchOEMMatches',
            'FirmwareDSDTOEMTableID',
            'FirmwareDSDTLength',
        ):
            self.assertIn(property_name, text)
        self.assertNotIn('FirmwareDSDTSHA256', text)
        self.assertNotIn('FirmwareDSDTChecksum', text)
        self.assertIn('unsupported firmware is likely', text)

        telemetry = source('ReYogaSMC/Platform/IdeaVPCTelemetry.cpp')
        controls = source('ReYogaSMC/Platform/IdeaVPCControls.cpp')
        self.assertIn('backlightTimeoutPrompt', telemetry)
        self.assertIn('backlightPoller', telemetry)
        self.assertIn('backlightWakeObserved', telemetry)
        self.assertIn('backlightTimeoutPrompt', controls)
        self.assertIn('maximumBacklightTimeoutSeconds', controls)
        self.assertIn('setBacklightTimeout(target)', controls)

        manager = source('ReYogaSMCApp/Hardware/HardwareManager.swift')
        accept = function(manager, 'private func acceptHardwareIdentity(')
        identity = accept.split('if let driverModelName =', 1)[1].split('let protocolVersion', 1)[0]
        self.assertIn('["exact", "identity_matched", "pci_matched"].contains(matchState)', identity)
        self.assertNotIn('"Lenovo firmware device"', identity)
        self.assertNotIn('Legion 7', identity)

    def test_parse_dytc_is_read_only_and_supports_psc_profiles(self):
        vpc = source('ReYogaSMC/ReYogaVPC.cpp')
        parse_body = function(vpc, 'bool ReYogaVPC::parseDYTC(')
        self.assertNotIn('dytc_set_cmd', parse_body)
        self.assertNotIn('dytc_reset_cmd', parse_body)
        self.assertIn('case DYTC_FUNCTION_PSC:', parse_body)
        self.assertIn('ReYogaProperty::setString(DYTCStatus, "PerfMode", "Quiet")', parse_body)
        self.assertIn('ReYogaProperty::setString(DYTCStatus, "PerfMode", "Balance")', parse_body)
        cql = (
            parse_body.split('switch (readbackFunction)', 1)[1]
            .split('case DYTC_FUNCTION_CQL:', 1)[1]
            .split('case DYTC_FUNCTION_MMC:', 1)[0]
        )
        self.assertIn('Unavailable while lap mode masks the thermal profile', cql)
        self.assertNotIn('"PerfMode", "Performance', cql)
        fan_body = function(source('ReYogaSMC/Platform/ThinkVPC.cpp'), 'IOReturn ThinkVPC::readPlatformFanRPM(')
        self.assertIn('ReYogaControl::thinkFanRPM(sample[0], sample[1])', fan_body)
        self.assertNotIn('6000', fan_body)
        header = source('ReYogaSMC/ReYogaVPC.hpp')
        self.assertIn('BIT(DYTC_FUNCTION_MMC) | BIT(DYTC_FUNCTION_PSC)', header)
        think = source('ReYogaSMC/Platform/ThinkVPC.cpp')
        self.assertIn('status = setThermalProfile(target)', think)
        self.assertIn('const bool useMMC = supportsMMCThermal();', vpc)
        self.assertIn(
            normalized_code(
                'add("CPUBoostPower", false, "Direct CPU power-limit control is not implemented or validated for this ThinkPad. Firmware-managed performance profiles may be available through DYTC.");'
            ),
            normalized_code(think),
        )

    def test_psc_mapping_tracks_revision_and_does_not_reset(self):
        header = ' '.join(source('ReYogaSMC/ReYogaVPC.hpp').split())
        self.assertIn('DYTCRevision >= 9', header)
        self.assertIn('profile == 1 ? 1 : profile == 2 ? 3 : 4', header)
        self.assertIn('profile == 1 ? 3 : profile == 2 ? 5 : 7', header)
        setter = function(source('ReYogaSMC/ReYogaVPC.cpp'), 'bool ReYogaVPC::setDYTC(')
        self.assertNotIn('dytc_reset_cmd', setter)
        self.assertIn('funcmode == DYTC_FUNCTION_MMC && perfmode == DYTC_MODE_BALANCE', setter)
        self.assertIn('return updateDYTC()', setter)

    def test_app_info_plist_declares_bluetooth_usage_description(self):
        plist = source('ReYogaSMCApp/Info.plist')
        self.assertIn('<key>NSBluetoothAlwaysUsageDescription</key>', plist)

    def test_wake_stp_recovery_and_thinkpad_power_state_wiring(self):
        think = source('ReYogaSMC/Platform/ThinkVPC.cpp')
        power_body = function(think, 'IOReturn ThinkVPC::setPowerState(')
        self.assertIn('commandGate->runAction', power_body)
        self.assertIn('self->stopping', power_body)
        self.assertIn('self->setPowerStateGated(', power_body)
        wake_branch = function(think, 'IOReturn ThinkVPC::setPowerStateGated(').split('} else {', 1)[1]
        self.assertIn('restoreThermalOnWake()', wake_branch)
        self.assertIn('enableNotificationMasks();', wake_branch)
        self.assertIn('if (thinkFans.modifiedMask || thinkFans.selectorRestorePending)', wake_branch)
        self.assertIn('restoreThinkFans();', wake_branch.split('thinkFans.selectorRestorePending)', 1)[1])
        masks = function(think, 'void ThinkVPC::enableNotificationMasks(')
        for bank in ('hotkey_all_mask', 'DHKN_MASK_offset', 'hotkey_alter_all_mask', 'DHKF_MASK_offset'):
            self.assertIn(bank, masks)

        vpc = source('ReYogaSMC/ReYogaVPC.cpp')
        clear_body = function(vpc, 'bool ReYogaVPC::clearSTP(')
        self.assertIn('DYTCCap & BIT(DYTC_FUNCTION_STP)', clear_body)
        self.assertIn('DYTCCommand(dytc_set_cmd, &result, DYTC_FUNCTION_STP, 0xF, false)', clear_body)

        clear_cql_body = function(vpc, 'bool ReYogaVPC::clearCQL(')
        self.assertIn('DYTCCap & BIT(DYTC_FUNCTION_CQL)', clear_cql_body)
        self.assertIn('DYTCCommand(dytc_set_cmd, &result, DYTC_FUNCTION_CQL, 0xF, false)', clear_cql_body)

        restore_body = function(vpc, 'bool ReYogaVPC::restoreThermalOnWake(')
        self.assertIn('if (!DYTCCap)', restore_body)
        self.assertIn('requestSTP = disableSTPMode && (DYTCCap & BIT(DYTC_FUNCTION_STP))', restore_body)
        self.assertIn('clearedSTP = requestSTP && clearSTP()', restore_body)
        self.assertIn('requestCQL = disableLapMode && (DYTCCap & BIT(DYTC_FUNCTION_CQL))', restore_body)
        self.assertIn('clearedCQL = requestCQL && clearCQL()', restore_body)
        self.assertIn('supportsThermalProfiles()', restore_body)
        self.assertIn('setThermalProfile(', restore_body)
        self.assertIn('setProperty("LastThermalWakeRecovery", diagnostic)', restore_body)

        init_body = function(vpc, 'void ReYogaVPC::initDYTC(')
        self.assertIn('disableLapMode = PE_parse_boot_argn("-reynolap"', init_body)
        self.assertIn('disableSTPMode = PE_parse_boot_argn("-reynostp"', init_body)
        self.assertIn('if (disableSTPMode && (DYTCCap & BIT(DYTC_FUNCTION_STP)) && !clearSTP())', init_body)
        self.assertIn('clearSTP()', init_body)
        self.assertIn('if (disableLapMode && (DYTCCap & BIT(DYTC_FUNCTION_CQL)) && !clearCQL())', init_body)
        self.assertIn('clearCQL()', init_body)

    def test_standalone_ssdtless_and_hotkey_migration(self):
        kext_plist = source('ReYogaSMC/Info.plist')
        self.assertIn('<string>VPC2004</string>', kext_plist)
        vpc = source('ReYogaSMC/ReYogaVPC.cpp')
        self.assertIn('ec->evaluateInteger("HSPD", &raw)', source('ReYogaSMC/Platform/ThinkVPC.cpp'))
        control = source('ReYogaSMC/ControlValidation.hpp')
        self.assertIn('if (hasSelector && !read(kThinkFanSelectorOffset, original))', control)
        config = app_sources()
        self.assertIn('eid == TP_HKEY_EV_SETTING.rawValue && resolvedAction == .settings', config)
        self.assertIn('resolvedAction = .systemsettings', config)
        self.assertIn('resetDefaultEvents', config)
        notify = source('ReYogaSMCApp/Hardware/Driver/DriverNotifications.swift') + source(
            'ReYogaSMCApp/Events/DriverEventActions.swift'
        )
        self.assertIn('com.apple.systempreferences', notify)
        defaults = source('ReYogaSMCApp/Events/DefaultEvents.swift')
        self.assertIn('TP_HKEY_EV_NOTIFICATION_CENTER.rawValue', defaults)
        self.assertIn('TP_HKEY_EV_ANSWER_CALL.rawValue', defaults)
        self.assertIn('TP_HKEY_EV_HANGUP_CALL.rawValue', defaults)
        self.assertIn('TP_HKEY_EV_CLIPPING_TOOL.rawValue', defaults)
        self.assertIn('TP_HKEY_EV_CALCULATOR.rawValue', defaults)
        self.assertIn('TP_HKEY_EV_KEY_FN.rawValue', defaults)

        events_h = source('ReYogaSMC/Platform/ThinkEvents.h')
        self.assertIn('TP_HKEY_EV_CLIPPING_TOOL = 0x1312', events_h)
        self.assertIn('TP_HKEY_EV_CALCULATOR = 0x1313', events_h)

    def test_thinkpad_speaker_mute_led_gating_and_readback_masks(self):
        header = source('ReYogaSMC/Platform/ThinkVPC.hpp')
        self.assertRegex(header, r'bool\s+muteLEDSupport\s*\{\s*false\s*\}')

        controls = kernel_sources('ThinkVPC')
        init_vpc = function(controls, 'bool ThinkVPC::initVPC(')
        self.assertIn('muteLEDSupport = (vpc->validateObject(setAudioMuteLED) == kIOReturnSuccess)', init_vpc)
        self.assertIn('setProperty("MuteLEDSupport", muteLEDSupport)', init_vpc)

        update_fn = function(controls, 'bool ThinkVPC::updateMuteLEDStatus(')
        self.assertIn('vpc->validateObject(getAudioMuteLED)', update_fn)
        self.assertIn('TPACPI_AML_MUTE_ERROR_STATE_MASK', update_fn)
        self.assertIn('muteLEDstate = (raw & TPACPI_AML_MUTE_READ_MASK) ? 1 : 0', update_fn)
        self.assertIn('setProperty(muteLEDPrompt, muteLEDstate != 0)', update_fn)

        set_fn = function(controls, 'bool ThinkVPC::setMuteLEDStatus(')
        self.assertIn('if (!muteLEDSupport || !vpc)', set_fn)
        self.assertIn('TPACPI_AML_MUTE_ERROR_STATE_MASK', set_fn)
        self.assertIn('muteLEDstate = status ? 1 : 0', set_fn)
        self.assertIn('setProperty(muteLEDPrompt, status)', set_fn)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_thinkpad_speaker_mute_led_host_behavior(self):
        controls = kernel_sources('ThinkVPC')
        update_fn = function(controls, 'bool ThinkVPC::updateMuteLEDStatus(')
        set_fn = function(controls, 'bool ThinkVPC::setMuteLEDStatus(')
        harness = f'''
#include <cassert>
#include <cstdint>

using UInt32 = uint32_t;
using IOReturn = int;
constexpr IOReturn kIOReturnSuccess = 0;
constexpr UInt32 TPACPI_AML_MUTE_READ_MASK = 0x01;
constexpr UInt32 TPACPI_AML_MUTE_ERROR_STATE_MASK = 0x80000000u;

#define AlwaysLog(...) ((void)0)
#define DebugLog(...) ((void)0)

struct VPCStub {{
    IOReturn validateGet = kIOReturnSuccess;
    IOReturn validateObject(const char *) const {{ return validateGet; }}
}};

struct ThinkVPC {{
    VPCStub stub;
    VPCStub *vpc = &stub;
    bool muteLEDSupport = false;
    int muteLEDstate = 0;
    IOReturn evalRet = kIOReturnSuccess;
    UInt32 evalResult = 0;
    UInt32 lastParam = 99;
    bool propSet = false;
    bool propBool = false;

    static constexpr const char *getAudioMuteLED = "GSMS";
    static constexpr const char *setAudioMuteLED = "SSMS";
    static constexpr const char *muteLEDPrompt = "MuteLED";
    static constexpr const char *updateFailure = "";
    static constexpr const char *updateSuccess = "";
    static constexpr const char *toggleError = "";
    static constexpr const char *toggleSuccess = "";

    IOReturn evaluateIntegerParam(const char *, UInt32 *out, UInt32 param) {{
        lastParam = param;
        if (out) *out = evalResult;
        return evalRet;
    }}
    void setProperty(const char *, bool value) {{
        propSet = true;
        propBool = value;
    }}

    bool updateMuteLEDStatus(bool logChanges);
    bool setMuteLEDStatus(bool status);
}};

{update_fn}
{set_fn}

int main() {{
    ThinkVPC dev;
    dev.muteLEDSupport = false;
    assert(!dev.setMuteLEDStatus(true));
    assert(dev.lastParam == 99);

    // Firmware returns hardware state bit 8 (0x100) for OFF, 0x101 for ON.
    dev.evalResult = 0x100;
    assert(dev.updateMuteLEDStatus(false));
    assert(dev.muteLEDstate == 0);
    assert(dev.propSet && !dev.propBool);

    dev.evalResult = 0x101;
    assert(dev.updateMuteLEDStatus(true));
    assert(dev.muteLEDstate == 1);
    assert(dev.propSet && dev.propBool);

    // Firmware error bit must be rejected without corrupting muteLEDstate.
    dev.evalResult = 0x80000001u;
    assert(!dev.updateMuteLEDStatus(false));
    assert(dev.muteLEDstate == 1);

    dev.muteLEDSupport = true;
    dev.evalResult = 0x100;
    assert(dev.setMuteLEDStatus(false));
    assert(dev.lastParam == 0 && dev.muteLEDstate == 0 && !dev.propBool);

    assert(dev.setMuteLEDStatus(true));
    assert(dev.lastParam == 1 && dev.muteLEDstate == 1 && dev.propBool);

    dev.evalResult = 0x80000000u;
    assert(!dev.setMuteLEDStatus(false));
    assert(dev.muteLEDstate == 1);
    return 0;
}}
'''
        compiler = shutil.which('g++') or shutil.which('clang++')
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            src = folder / 'mute_led_test.cpp'
            exe = folder / 'mute_led_test.exe'
            src.write_text(harness, encoding='utf-8')
            abi = ['-mno-ms-bitfields'] if sys.platform == 'win32' else []
            build = subprocess.run(
                [compiler, *abi, '-std=c++14', '-Wall', '-Wextra', '-Werror', str(src), '-o', str(exe)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
