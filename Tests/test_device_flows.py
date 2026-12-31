# SPDX-License-Identifier: GPL-2.0-only
"""Run connected production app flows against sanitized registry snapshots; no hardware access."""

import json
import ctypes.util
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function, published_variables
except ImportError:
    from source_tools import function, published_variables

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(
    shutil.which('swiftc') and sys.platform in ('darwin', 'linux'), 'Swift compiler on macOS or Linux required'
)
class DeviceFlowTests(unittest.TestCase):
    def test_registry_controls_readback_restore_and_connection_lifecycle(self):
        manager = (ROOT / 'ReYogaSMCApp/Hardware/HardwareManager.swift').read_text(encoding='utf-8')
        signatures = (
            'private func publish<',
            'private func accept(',
            'private func acceptHardwareIdentity(',
            'private func acceptFanAndThermalSnapshot(',
            'private func acceptControlReadback(',
            'private func acceptTelemetryStatus(',
            'private var curveTemperatureFresh: Bool {',
            'private func publishThinkFans(',
            'private func acceptThinkFanSnapshot(',
            'public var runningPowerProfile: Int {',
            'private func forgetFanMode(',
            'var switchingBattery: Bool {',
            'public func toggleInhibitCharge(',
            'public func toggleForceDischarge(',
            'private func loadHardwareSettings(',
            'private func saveHardwareSetting(',
            'private func storeHardwareSettings(',
            'public func isProfileAvailable(',
            'private func restoreNextControl(',
            'private func restoreSavedControlsIfNeeded(',
            'private func dequeueControl(',
            'private func apply(',
            'public func setKeyboardBacklight(',
            'public func setKeyboardBacklightTimeout(',
            'public func setPowerProfile(',
            'public func setFanCurveRamp(',
            'public func displayedTarget(',
            'public func displayedState(',
            'private func toggledTarget(',
            'public func toggleAIEngine(',
            'private func restoreAIEngineForBalanced(',
            'private func reapplyKeptCPULimits(',
            'private func stopInterruptedCPULimits(',
            'public var canKeepCPULimits: Bool {',
            'public func setKeepsCPULimits(',
            'public func resetPowerLimits(',
            'public func setChargeThreshold(',
            'public func setAlwaysOnUSBState(',
            'public func selectBattery(',
            'public func setPowerLimit(',
            'func setFanTarget(rpm: Int',
            'public func setFanTarget(',
            'func setFanLevel(',
            'func setFansAutomatic(',
            'func forgetFanTargets(',
            'func performThinkFanCommand(',
            'public func restoreAutomaticFans(',
            'public func setDetailedLogging(',
        )
        methods = '\n'.join(function(manager, signature) for signature in signatures)
        # Replace only persistence and IOKit boundaries, not the rules being exercised.
        methods = methods.replace('UserDefaults.standard', 'Fixture.defaults').replace(' as CFString', '')
        methods = methods.replace('IOObjectRelease(', 'fixtureReleaseService(')
        declarations = []
        for name, declaration in published_variables(manager):
            if name not in ('liveBattery', 'batteryDetails', 'driverState'):
                declarations.append('    ' + declaration.replace('UserDefaults.standard', 'Fixture.defaults'))
        declarations.append(function(manager, 'private struct QueuedControl'))
        declarations.append('    private static let appRelease = Fixture.appRelease')
        identity = (ROOT / 'ReYogaSMCApp/Hardware/Profiles/LaptopIdentity.swift').read_text(encoding='utf-8')
        # The resolver/catalog loader is production code; live IORegistry discovery is a separate native gate.
        identity = identity[: identity.index('    static func text(')].replace('import IOKit', '') + '\n}\n'
        modules = [
            'Shared/SupportError.swift',
            'Shared/OperationCancellation.swift',
            'Hardware/HardwareFeedback.swift',
            'Hardware/Controls/HardwareFeatureStatus.swift',
            'Hardware/Driver/DriverRelease.swift',
            'Hardware/Controls/HardwareSnapshot.swift',
            'Hardware/Controls/HardwareCapabilities.swift',
            'Hardware/Controls/PowerProfileID.swift',
            'Hardware/Controls/SavedHardwareSettings.swift',
            'Hardware/Controls/PowerLimitInput.swift',
            'Hardware/Controls/CPULimitGuard.swift',
            'Hardware/Profiles/HardwareProfiles.swift',
            'Hardware/Lighting/SavedRGBSettings.swift',
            'Hardware/Fans/ThinkFanHelper.swift',
            'Hardware/Driver/DriverControlTransport.swift',
        ]
        presentation = (ROOT / 'ReYogaSMCApp/Views/Controls/ControlPresentation.swift').read_text(encoding='utf-8')
        reader = (ROOT / 'ReYogaSMCApp/Hardware/Sensors/SMCTemperatureReader.swift').read_text(encoding='utf-8')
        sources = [
            identity,
            'enum SMCTemperatureReader {\n' + function(reader, 'struct AdditionalReading') + '\n}',
            # The ramp choices the setter accepts are the ones the Tuning page offers.
            function(presentation, 'enum FanCurveRamp'),
        ]
        for path in modules:
            source = (ROOT / 'ReYogaSMCApp' / path).read_text(encoding='utf-8')
            source = source.replace('import IOKit', '').replace(' as CFString', '')
            if sys.platform != 'darwin':
                source = source.replace('import CryptoKit', '').replace('import Combine', '')
            sources.append(source)
        fixture = (ROOT / 'Tests/device_flows.swift').read_text(encoding='utf-8')
        fixture = fixture.replace('// PRODUCTION_DECLARATIONS', '\n'.join(declarations))
        fixture = fixture.replace('// PRODUCTION_METHODS', methods)
        with tempfile.TemporaryDirectory() as directory:
            main = pathlib.Path(directory) / 'main.swift'
            main.write_text('\n'.join(sources) + '\n' + fixture, encoding='utf-8')
            executable = main.with_suffix('.exe')
            flags = []
            if sys.platform.startswith('linux'):
                crypto = ctypes.util.find_library('crypto')
                self.assertIsNotNone(crypto, 'OpenSSL is required for the Linux CryptoKit boundary')
                header = pathlib.Path(directory) / 'crypto.h'
                header.write_text(
                    '#include <stddef.h>\n'
                    'unsigned char *systemSHA256(const unsigned char *, size_t, unsigned char *) __asm__("SHA256");\n',
                    encoding='utf-8',
                )
                flags = ['-import-objc-header', str(header), '-Xlinker', '-l:' + crypto]
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', *flags, str(main), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run(
                [str(executable), str(ROOT / 'Tests/Fixtures/device_flows.json')],
                cwd=ROOT,
                capture_output=True,
                text=True,
                timeout=90,
                env=os.environ.copy(),
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('PASS connected production device flows', result.stdout)
            print(result.stdout.strip())


class DeviceFixtureTests(unittest.TestCase):
    def test_lenovo_contracts_have_explicit_coverage(self):
        from Scripts.check_device_flows import area_coverage

        for state in ('passed', 'failed', 'skipped'):
            with self.subTest(state=state):
                outcome = {
                    'test': 'test_lenovo_contracts.LenovoContractsTests.fixture',
                    'module': 'test_lenovo_contracts',
                    'state': state,
                    'reason': None,
                }
                area = area_coverage([outcome]).get('lenovo_wmi_capabilities_and_recovery')
                self.assertIsNotNone(area)
                self.assertEqual(area['tests'], [outcome['test']])
                self.assertEqual(
                    area['state'], {'passed': 'passed_software_tests', 'failed': 'failed', 'skipped': 'partial'}[state]
                )

    def test_fixture_provenance_and_expected_features_are_explicit(self):
        fixture = json.loads((ROOT / 'Tests/Fixtures/device_flows.json').read_text(encoding='utf-8'))
        self.assertEqual(fixture['schemaVersion'], 1)
        identities = {case['id'] for case in fixture['cases']}
        self.assertEqual(len(identities), len(fixture['cases']))
        self.assertTrue(
            {'thinkpad-t490', 'thinkpad-x1c7', 'thinkpad-t480s', 'thinkpad-t480', 'legion7-gkcn'} <= identities
        )
        for case in fixture['cases']:
            with self.subTest(device=case['id']):
                self.assertIn('expectedAvailable', case)
                self.assertIn(case['provenance']['kind'], ('public-issue-diagnostic', 'synthetic-ui-fixture'))
                for forbidden in ('SerialNumber', 'IOPlatformUUID', 'installationPath', 'batteryProviderFields'):
                    self.assertNotIn(forbidden, case['snapshot'])
