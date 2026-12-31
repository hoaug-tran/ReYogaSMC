# SPDX-License-Identifier: GPL-2.0-only
"""Source wiring regressions; macOS/hardware behavior requires native validation."""

import pathlib
import unittest

try:
    from .source_tools import normalized_code, app_sources, kernel_sources, function
except ImportError:
    from source_tools import normalized_code, app_sources, kernel_sources, function
ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(path):
    owner = pathlib.Path(path).stem
    if owner in ('IdeaVPC', 'ThinkVPC', 'ReYogaVPC', 'IdeaWMI') and path.endswith('.cpp'):
        return kernel_sources(owner)
    if path in ('ReYogaSMCApp/Hardware/HardwareManager.swift', 'ReYogaSMCApp/Application/AppDelegate.swift'):
        return app_sources()
    return (ROOT / path).read_text(encoding='utf-8')


class AppSafetyTests(unittest.TestCase):
    def test_hidden_login_starts_standalone_mapping_before_presentation(self):
        body = function(
            (ROOT / 'ReYogaSMCApp/Application/AppDelegate.swift').read_text(encoding='utf-8'),
            'func applicationDidFinishLaunching(',
        )
        start = body.index('HardwareManager.shared.refreshPermissions()')
        self.assertLess(start, body.index('attemptDriverConnection()'))
        self.assertLess(start, body.index('LaunchPresentation.showsWindow'))
        self.assertLess(body.index('keyMapping.perform ='), start)

    def test_thinkpad_refresh_is_throttled_and_bridge_diagnostics_are_scoped(self):
        body = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        refresh = body.split('let refreshFirmware =', 1)[1].split('hardwareQueue.async', 1)[0]
        self.assertIn('Date().timeIntervalSince(lastFirmwareRefresh) >= 2', refresh)
        self.assertNotIn('full || providerClass == "ThinkVPC"', refresh)
        scope = body.split('if providerClass == "IdeaVPC" {', 1)[1].split('let stateControls', 1)[0]
        self.assertIn('HardwareSnapshot.manualFanFeature', scope)

    def test_hp_bios_response_checks_header_and_requested_payload(self):
        body = read('ReYogaSMC/Platform/DYVPC.cpp').split('bool DYVPC::WMIQuery(', 1)[1]
        guard = body.index('output->getLength() < sizeof(bios_return)')
        self.assertLess(guard, body.index('biosRet->return_code'))
        self.assertIn('output->getLength() - sizeof(bios_return) < outsize', body)

    def test_every_provider_connects_dashboard(self):
        body = function(app_sources(), 'private func initNotification(')
        self.assertLess(body.index('manager.service = context.service'), body.index('switch provider'))

    def test_siri_uses_workspace_not_ui_scripting(self):
        body = read('ReYogaSMCApp/Hardware/Driver/DriverNotifications.swift') + read(
            'ReYogaSMCApp/Events/DriverEventActions.swift'
        )
        self.assertTrue('scriptHelper(siriAS' not in body, 'Siri still executes UI script')
        self.assertTrue('com.apple.Siri' in body, 'Siri Workspace launch missing')

    def test_fan_access_does_not_depend_on_menu_title(self):
        self.assertTrue('menu.items[2]' not in read('ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift'))

    def test_audio_checks_settable_result(self):
        self.assertTrue('error != noErr || !settable.boolValue' in read('ReYogaSMCApp/System/AudioHelper.swift'))

    def test_airplane_reads_power_not_discoverability(self):
        body = read('ReYogaSMCApp/System/WirelessActions.swift').split('func airplaneModeHelper', 1)[1]
        self.assertTrue('IOBluetoothPreferenceGetDiscoverableState()' not in body)

    def test_reconnect_clears_pending_controls(self):
        body = (
            read('ReYogaSMCApp/Hardware/HardwareManager.swift')
            .split('var service:', 1)[1]
            .split('private var timer', 1)[0]
        )
        for value in ('queuedControls.removeAll()', 'pendingFanChecks.removeAll()', 'lastSampleSequence = -1'):
            self.assertTrue(value in body, value)

    def test_fan_index_is_checked_before_label_access(self):
        body = (
            read('ReYogaSMCApp/Hardware/HardwareManager.swift')
            .split('public func setFanTarget(', 1)[1]
            .split('public func resetPowerLimits', 1)[0]
        )
        self.assertLess(body.index('fanLabels.indices.contains(fan)'), body.index('fanLabels[fan]'))

    def test_stale_firmware_does_not_discard_smc_cpu(self):
        self.assertIn(
            normalized_code(r'if !cpuUsesSMC { publish(\.cpuTemp, -1) }'),
            normalized_code(read('ReYogaSMCApp/Hardware/HardwareManager.swift')),
        )

    def test_microphone_fallback_preserves_unmute_volume(self):
        body = read('ReYogaSMCApp/System/AudioHelper.swift').split('func micMuteHelper(_ service:', 2)[-1]
        unmute = body.split('setMicVolumeAS, muteVolume', 1)[1]
        self.assertTrue('muteVolume = current.int32Value' not in unmute)

    def test_native_telemetry_matches_exact_firmware_before_field_reads(self):
        body = function(kernel_sources('IdeaVPC'), 'void IdeaVPC::initNativeProfile(')
        self.assertLess(body.index('ReYogaFirmware::select'), body.index('nativeProfile = candidate'))
        self.assertNotIn('SHA256_Final', body)
        self.assertIn('collectFirmwareIdentity(', body)
        collect_body = function(kernel_sources('ReYogaVPC'), 'bool ReYogaVPC::collectFirmwareIdentity(')
        self.assertIn('FirmwareIdentityConflict', collect_body)
        self.assertNotIn('checksum +=', body)
        self.assertNotIn('if (checksum)', body)
        self.assertTrue('if (!candidate)' in body)

    def test_native_telemetry_evaluates_leaf_before_full_path(self):
        sources = kernel_sources('IdeaVPC')
        helper = function(sources, 'bool IdeaVPC::evaluateProfileField(')
        self.assertIn('nativeProfile->fields[sensorIndex]', helper)
        self.assertIn("ReYogaFirmware::leafName(path)", helper)
        self.assertLess(helper.index('ec->evaluateInteger(leaf'), helper.index('ec->evaluateInteger(path'))
        self.assertIn('vpc->evaluateInteger(path', helper)
        self.assertIn('PC00', helper)
        self.assertIn('PCI0', helper)
        self.assertIn('ReYogaFirmware::validSample', helper)
        self.assertIn('evaluateProfileField(', function(sources, 'void IdeaVPC::updateTelemetry('))
        self.assertIn('evaluateProfileField(', function(sources, 'IOReturn IdeaVPC::readPlatformFanRPM('))

    def test_backlight_timeout_deferred_restore_and_driver_wake_identity(self):
        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        restore_if_needed = function(manager, 'private func restoreSavedControlsIfNeeded(')
        self.assertIn('deferredRestoreControls', restore_if_needed)
        restore_next = function(manager, 'private func restoreNextControl(')
        self.assertIn('deferredRestoreControls[key] = saved', restore_next)
        self.assertIn('preference_restore_deferred', restore_next)
        self.assertNotIn('CPUBoostPower', restore_next)
        apply_fn = function(manager, 'private func apply(')
        self.assertIn('deferredRestoreControls.removeValue(forKey: key)', apply_fn)
        sleep_fn = function(manager, 'public func prepareForSystemSleep(')
        self.assertIn('deferredRestoreControls.removeAll()', sleep_fn)
        shutdown_fn = function(manager, 'public func shutdown(')
        self.assertIn('deferredRestoreControls.removeAll()', shutdown_fn)

        vpc = kernel_sources('ReYogaVPC')
        start_fn = function(vpc, 'bool ReYogaVPC::start(')
        self.assertIn('collectFirmwareIdentity(', start_fn)
        collect_fn = function(vpc, 'bool ReYogaVPC::collectFirmwareIdentity(')
        self.assertIn('/efi/platform', collect_fn)
        self.assertIn('IOPlatformExpertDevice', collect_fn)
        msg_fn = function(vpc, 'IOReturn ReYogaVPC::message(')
        self.assertIn('!controller->backlightWakeObserved', msg_fn)
        self.assertIn('onBacklightWakeObserved()', msg_fn)
        self.assertIn('controller->stopping || !controller->firmwareAwake', msg_fn)

    def test_idea_protocol_does_not_require_gamezone(self):
        body = function(kernel_sources('IdeaVPC'), 'bool IdeaVPC::initVPC(')
        self.assertTrue('setProperty("ControlProtocolVersion", 1, 32)' in body)

    def test_polling_starts_after_provider_startup(self):
        body = function(kernel_sources('IdeaVPC'), 'bool IdeaVPC::start(')
        self.assertLess(body.index('super::start(provider)'), body.index('IOTimerEventSource::timerEventSource'))

    def test_async_results_are_bound_to_connection_generation(self):
        body = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        for signature in ('private func refreshSnapshot(', 'private func apply('):
            completion = function(body, signature).split('DispatchQueue.main.async {', 1)[1]
            guard = completion.split('else { return }', 1)[0]
            for condition in (
                '!self.isShuttingDown',
                'generation == self.connectionGeneration',
                'handle == self.service',
            ):
                self.assertIn(condition, guard)

    def test_export_bridge_bounds_size_and_offloads_to_utility_queue(self):
        body = app_sources()
        export = function(body, 'static func exportBridge(')
        self.assertIn('DispatchQueue.global(qos: .utility).async', export)
        self.assertLess(
            export.index('DispatchQueue.global(qos: .utility).async'), export.index('readDSDTSource(input)')
        )
        self.assertLess(export.index('DispatchQueue.global(qos: .utility).async'), export.index('matchingDSDT('))

    def test_restore_next_control_uses_rgb_lighting_ownership_predicate(self):
        body = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        restore = function(body, 'private func restoreNextControl(')
        self.assertIn('lighting.ownsLighting', restore)
        self.assertIn('HardwareProfiles.lightingOwnedByRGB', function(body, 'func ownsLighting('))
        self.assertNotIn('key == "YLogoStatus" || key == "PortLighting"', restore)

    def test_overview_telemetry_uses_valid_readings_and_balanced_rows(self):
        body = read('ReYogaSMCApp/Views/Components/TelemetrySummary.swift')
        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        self.assertIn('manager.sensorReadings', body)
        self.assertIn('TelemetryLayout.rows(', body)
        self.assertIn('if readings.isEmpty', body)
        readings = function(manager, 'var sensorReadings:')
        self.assertIn('gpuTemp.isFinite, gpuTemp > 0', readings)
        self.assertIn('rpm >= 0', readings)
        self.assertNotIn('isGPU', body)
        self.assertNotIn('iGPU', body)

    def test_sleep_and_wake_lifecycle_wiring(self):
        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        prepare_sleep = function(manager, 'public func prepareForSystemSleep(')
        self.assertIn(normalized_code('guard !isShuttingDown else { return }'), normalized_code(prepare_sleep))
        self.assertIn('ReYogaDiagnostics.shared.record("system_sleep"', prepare_sleep)
        self.assertIn('stopMonitoring()', prepare_sleep)

        restore_wake = function(manager, 'public func restoreAfterWake(')
        self.assertIn(normalized_code('guard !isShuttingDown else { return }'), normalized_code(restore_wake))
        self.assertIn('startMonitoring()', restore_wake)

        driver = read('ReYogaSMCApp/Application/DriverConnection.swift')
        driver_sleep = function(driver, 'func prepareForSleep(')
        self.assertIn('fanHelper?.prepareForSleep(savePreference: save)', driver_sleep)
        self.assertIn('fanHelper2?.prepareForSleep(savePreference: save)', driver_sleep)
        self.assertIn('manager.prepareForSystemSleep()', driver_sleep)

        app_delegate = read('ReYogaSMCApp/Application/AppDelegate.swift')
        status_item = function(app_delegate, 'func setupStatusItem(')
        self.assertIn('NSWorkspace.willSleepNotification', status_item)
        self.assertIn('systemWillSleep', status_item)

        will_sleep = function(app_delegate, 'func systemWillSleep(')
        self.assertIn('driver.prepareForSleep()', will_sleep)

    def test_speaker_mute_led_sync_and_preference_defaults(self):
        snapshot = read('ReYogaSMCApp/Hardware/Controls/HardwareSnapshot.swift')
        default_fn = function(snapshot, 'static func isThinkMuteLEDFixupEnabled(')
        self.assertIn('object(forKey: "ThinkMuteLEDFixup") != nil', default_fn)
        self.assertIn('return true', default_fn)
        support_fn = function(snapshot, 'static func thinkSpeakerMuteLEDSupported(')
        self.assertIn('providerClass == "ThinkVPC"', support_fn)
        self.assertIn('MuteLEDSupport', support_fn)

        driver = read('ReYogaSMCApp/Application/DriverConnection.swift')
        self.assertNotIn('VolumeObserver', driver)
        self.assertNotIn('com.apple.sound.settingsChangedNotification', driver)
        self.assertIn('CoreAudioMuteObserver', driver)
        # LED sync writes firmware, so it stops with every other control on an incompatible driver.
        for gate in ('private var canSyncThinkMuteLED: Bool {', 'private var canSyncMicMuteLED: Bool {'):
            body = driver[driver.index(gate) :]
            self.assertIn('!driverBlocksControls', body[: body.index('}')])
        sync_fn = function(driver, 'private func syncThinkMuteLEDObserver(')
        self.assertIn('canSyncThinkMuteLED', sync_fn)
        self.assertIn('outputMuteObserver.start', sync_fn)
        self.assertIn('outputMuteObserver.stop', sync_fn)
        wake_fn = function(driver, 'func thinkWakeup(')
        self.assertIn('outputMuteObserver.refreshDevice()', wake_fn)
        self.assertIn('muteLEDHelper(context.service)', wake_fn)
        close_fn = function(driver, 'func close(')
        self.assertIn('supportsMuteLED = false', close_fn)
        self.assertIn('outputMuteObserver.stop()', close_fn)
        self.assertIn('resetMuteLEDStatusCache()', close_fn)

        plist = read('ReYogaSMCApp/Info.plist')
        self.assertIn('<string>NSApplication</string>', plist)
        self.assertNotIn('VolumeObserver', plist)
        self.assertFalse((ROOT / 'ReYogaSMCApp/Application/VolumeObserver.swift').exists())

        prefs = read('ReYogaSMCApp/Preferences/ReYogaPreferences.swift')
        self.assertNotIn('ThinkMuteLEDFixup', prefs)

        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        self.assertIn('@Published public private(set) var hasSpeakerMuteLED: Bool = false', manager)
        self.assertIn('@Published public private(set) var syncSpeakerMuteLED: Bool =', manager)
        self.assertIn('hasSpeakerMuteLED = false', function(manager, 'func loadMissingDriverPreview('))

        lighting = read('ReYogaSMCApp/Views/Controls/LightingControlsPage.swift')
        self.assertNotIn('lightingSpeakerMuteLed', lighting)
        settings = read('ReYogaSMCApp/Views/Controls/SettingsPage.swift')
        self.assertIn('lightingSpeakerMuteLed', settings)
        self.assertIn('manager.syncSpeakerMuteLED', settings)
        self.assertNotIn('ReYogaPreferences', lighting)


    def test_granted_accessibility_restarts_mapping_and_settings_reads_live_state(self):
        hotkeys = read('ReYogaSMCApp/Hardware/Input/HardwareHotkeyManager.swift')
        self.assertIn('"com.apple.accessibility.api"', hotkeys)
        self.assertIn('accessibilityGained || !autoRestartedAfterFailure', hotkeys)
        stop = function(hotkeys, 'func stop(')
        self.assertIn('removeObserver', stop)
        self.assertIn('guard !stopped', function(hotkeys, 'func refreshPermissions('))
        settings = read('ReYogaSMCApp/Views/Controls/SettingsPage.swift')
        self.assertIn('manager.hasAccessibilityPermission', settings)
        self.assertNotIn('AXIsProcessTrusted', settings)

    def test_administrator_prompts_return_focus(self):
        for path in (
            'ReYogaSMCApp/System/FanAuthorization.swift',
            'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift',
            'ReYogaSMCApp/Preferences/Services/UpdateCoordinator.swift',
        ):
            with self.subTest(path=path):
                self.assertIn('returnFocusAfterAdministratorPrompt()', read(path))

    def test_driver_and_app_share_one_release(self):
        def compact(source):
            return ''.join(normalized_code(source).split())

        kernel = compact(function(read('ReYogaSMC/ReYogaBaseService.cpp'), 'bool ReYogaBaseService::start('))
        self.assertIn('setProperty("ReleaseVersion",release)', kernel)
        self.assertIn('xStringify(REYOGA_PRERELEASE_TAG)', kernel)
        project = read('ReYogaSMC.xcodeproj/project.pbxproj')
        for configuration in ('6F08ACEF24746B8B00681A63 /* Debug */', '6F08ACF024746B8B00681A63 /* Release */'):
            with self.subTest(configuration=configuration):
                settings = project.split(configuration + ' = {', 1)[1].split('name = ', 1)[0]
                self.assertIn('"REYOGA_PRERELEASE_TAG=$(REYOGA_PRERELEASE_TAG)"', settings)
        manager = compact(read('ReYogaSMCApp/Hardware/HardwareManager.swift'))
        self.assertIn('DriverRelease.compatibility(app:Self.appRelease,driver:props["ReleaseVersion"]as?String)', manager)
        self.assertIn('letavailability=DriverRelease.gate(capabilities.features,compatibility:driverRelease)', manager)
        self.assertIn('driverRelease.blocksControls?DriverRelease.blockedReason:', manager)

    def test_periodic_samples_cannot_rotate_control_results_away(self):
        log = ''.join(normalized_code(read('ReYogaSMCApp/Diagnostics/DiagnosticLog.swift')).split())
        self.assertIn('sampleEvents:Set<String>=["driver_snapshot","telemetry","rgb_transport"]', log)
        self.assertIn('letstream=Self.sampleEvents.contains(event)?"telemetry":"events"', log)
        self.assertIn('forstreaminSelf.streams', log)

    def test_user_text_uses_plain_punctuation(self):
        # Middle dots, dashes, arrows and curly apostrophes read as generated text; menus use ">" and "-".
        # Button ellipses follow the macOS convention, and Chinese quotation marks are standard there.
        decorative = ('\u00b7', '\u2013', '\u2014', '\u2192', '\u2019', '\u2022')
        sources = [ROOT / name / 'Localizable.strings' for name in ('en.lproj', 'vi.lproj', 'zh-Hans.lproj', 'it.lproj')]
        sources += sorted((ROOT / 'ReYogaSMCApp').rglob('*.swift'))
        for path in sources:
            for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
                if line.strip() == '124: "\u2192",':
                    continue  # Key cap label for the Right Arrow key.
                found = [character for character in decorative if character in line]
                self.assertFalse(found, f'{path.relative_to(ROOT)}:{number} uses {found}')

    def test_smc_key_callbacks_never_reach_firmware(self):
        # VirtualSMC may run key callbacks inside an IOSimpleLock, where ACPI calls must not run.
        smc = read('ReYogaSMC/SMC/IdeaSMC.cpp')
        conservation = smc[smc.index('VirtualSMCAPI::addKey(KeyBDVT') :]
        conservation = conservation[: conservation.index(';')]
        self.assertIn('SMC_KEY_ATTRIBUTE_READ', conservation)
        self.assertNotIn('SMC_KEY_ATTRIBUTE_WRITE', conservation)
        keys = read('ReYogaSMC/KeyImplementations.cpp') + read('ReYogaSMC/KeyImplementations.hpp')
        self.assertNotIn('dispatchMessage', keys)
        self.assertNotIn('evaluate', keys)

    def test_fan_access_stops_with_firmware_and_retries_the_ec_ramp(self):
        think = function(read('ReYogaSMC/Platform/ThinkVPCFan.cpp'), 'IOReturn ThinkVPC::accessPlatformFan(')
        self.assertLess(think.index('!self->isFirmwareAwake()'), think.index('accessThinkFanGated('))
        fan = read('ReYogaSMC/Platform/IdeaVPCFan.cpp')
        # Auto is confirmed only once the firmware's ramp is back too.
        self.assertIn('!ecRampCaptured', function(fan, 'bool IdeaVPC::fanCurveReturned('))
        self.assertIn('restoreECRamp();', function(fan, 'bool IdeaVPC::commitFanCurve('))

    def test_missing_settings_identity_is_shown_after_matching_ends(self):
        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        restore = function(manager, 'private func restoreSavedControlsIfNeeded(')
        warn = restore.index('publish(\\.settingsIdentityUnavailable, newIdentity.isEmpty)')
        # While the driver still matches a profile, an empty identity is not a failure yet.
        self.assertLess(restore.index('guard !profileMatchPending'), warn)
        overview = read('ReYogaSMCApp/Views/Controls/OverviewPage.swift')
        self.assertIn('if manager.settingsIdentityUnavailable {', overview)

    def test_legacy_read_ec_sends_only_vpc_read_commands(self):
        controls = read('ReYogaSMC/Platform/IdeaVPCControls.cpp')
        branch = controls[controls.index('key->isEqualTo(readECPrompt)') : controls.index('key->isEqualTo(writeECPrompt)')]
        allowed = branch[: branch.index('default:')]
        self.assertNotIn('VPCCMD_W_', allowed)
        self.assertLess(branch.index('default:'), branch.index('read_ec_data('))

    def test_yoga_wake_disables_top_case_again_in_tablet_postures(self):
        source = read('ReYogaSMC/WMI/IdeaWMIYoga.cpp')
        power = function(source, 'IOReturn IdeaWMIYoga::setPowerState(')
        # Posture events run on commandGate, so the sleep and wake decision runs there too.
        self.assertLess(power.index('commandGate->runAction('), power.index('->setPowerStateGated('))
        gated = function(source, 'void IdeaWMIYoga::setPowerStateGated(')
        sleep, wake = gated.split('} else {', 1)
        self.assertLess(sleep.index('setTopCase(true);'), sleep.index('topCaseEnabledForSleep = true;'))
        self.assertIn('topCaseEnabledForSleep && YogaMode != kYogaMode_laptop', wake)
        self.assertLess(wake.index('updateYogaMode()'), wake.index('setTopCase(false);'))
        update = function(source, 'bool IdeaWMIYoga::updateYogaMode(')
        self.assertNotIn('return;', update)
        self.assertIn('return false;', update)
        self.assertIn('topCaseEnabledForSleep = false;', wake)

    def test_power_source_change_waits_for_selectable_profiles(self):
        manager = read('ReYogaSMCApp/Hardware/HardwareManager.swift')
        follow = function(manager, 'private func followPowerSource(')
        wait = follow.index('target != nil && !(hasPowerProfiles && powerProfilesReady)')
        self.assertLess(wait, follow.index('lastOnBattery = onBattery'))
        self.assertLess(follow.index('lastOnBattery = onBattery'), follow.index('setPowerProfile(target)'))

    def test_hud_failures_use_a_distinct_symbol(self):
        presenter = read('ReYogaSMCApp/Views/HUD/HardwareFeedbackPresenter.swift')
        self.assertIn('failure == nil ? ReYogaBrand.controlSymbol(key, value: target) : failureSymbol', presenter)
        self.assertIn('symbol: failure == nil ? "lightbulb" : failureSymbol', presenter)


    def test_curve_profile_switch_and_resume_order(self):
        manager = (ROOT / 'ReYogaSMCApp/Hardware/HardwareManager.swift').read_text(encoding='utf-8')
        loop = manager[manager.index('let thermalFresh = self.curveTemperatureFresh') :]
        loop = loop[: loop.index('fan.stopCurve(reason: .capabilityOrTemperatureLost)')]
        # Points before the switch, a fresh sample before any curve write, expiry before a resume.
        self.assertLess(loop.index('fan.acceptFirmwareCurve('), loop.index('fan.switchPowerProfile('))
        self.assertIn('thermalFresh &&', loop[: loop.index('fan.switchPowerProfile(')])
        self.assertLess(loop.index('fan.checkResumeTimeout()'), loop.index('fan.pendingCurveResume'))
        fresh = manager[manager.index('private var curveTemperatureFresh: Bool {') :]
        self.assertIn('ThinkFanCurvePolicy.temperatureTimeout', fresh[: fresh.index('}')])
        # A profile read back from a control result restarts a curve only from a fresh temperature.
        readback = function(manager, 'private func acceptControlReadback(')
        self.assertIn('curveTemperatureFresh {', readback[: readback.index('switchPowerProfile(')])
        helper = (ROOT / 'ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift').read_text(encoding='utf-8')
        switch = function(helper, 'func switchPowerProfile(')
        self.assertIn('rowTableEntries = []', switch)
        # The resumed points may be a fallback, which must not become the profile's saved draft.
        self.assertIn('saveDraft: false', switch)
        learn = function(helper, 'func acceptFirmwareCurve(')
        self.assertIn('firmware.profile == currentPowerProfile', learn.split('rowTableEntries = firmware.entries', 1)[0])
        page = (ROOT / 'ReYogaSMCApp/Views/Controls/CoolingControlsPage.swift').read_text(encoding='utf-8')
        resume = page[page.index('Button(localizedMessage("Resume Curve"))') :]
        resume = resume[: resume.index('}.font(')]
        # Resume runs what was applied, never a draft the user has not applied.
        self.assertIn('fan.appliedCurve, resuming: true', resume)
        self.assertNotIn('curveDraft', resume)

    def test_wake_observer_covers_fan_helpers_without_leds(self):
        driver = (ROOT / 'ReYogaSMCApp/Application/DriverConnection.swift').read_text(encoding='utf-8')
        observer = function(driver, 'private func ensureThinkWakeObserver(')
        self.assertIn('getNumber("ThinkFanProtocolVersion", context.service) == 1', observer)
        self.assertIn('provider == "ThinkVPC" || fanProtocol ||', observer)
        deferred = function(driver, 'private func handleDeferredThinkFanProtocol(')
        self.assertLess(deferred.index('== 1 else'), deferred.index('ensureThinkWakeObserver()'))

if __name__ == '__main__':
    unittest.main()
