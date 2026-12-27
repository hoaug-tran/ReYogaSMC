# SPDX-License-Identifier: GPL-2.0-only
"""Execute the real Swift helper with deterministic IOKit responses."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import app_sources, function
except ImportError:
    from source_tools import app_sources, function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ThinkFanTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
    def test_curve_plot_coordinates_resize_and_sparse_drafts(self):
        source = (ROOT / 'ReYogaSMCApp/Views/Controls/CoolingControlsPage.swift').read_text(encoding='utf-8')
        helper = (ROOT / 'ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift').read_text(encoding='utf-8')
        # Production limits only; the rest of ThinkFanCurvePolicy needs app services.
        temperature_range = next(
            line for line in helper.splitlines() if line.strip().startswith('static let temperatureRange =')
        )
        geometry = '\n'.join(
            [
                function(helper, 'enum ThinkFanLevel'),
                'enum ThinkFanCurvePolicy {\n' + temperature_range + '\n}',
                function(source, 'private enum CurveLimits'),
                function(source, 'struct CurvePlotGeometry'),
            ]
        )
        fixture = r'''
import Foundation
let kRYSMCFanQueryRPM: UInt32 = 0x100, kRYSMCFanCurveFullSpeed: UInt32 = 0x47, kRYSMCFanCurveRowTable: UInt32 = 0x4000_0000
GEOMETRY
for width: CGFloat in [160, 280, 490, 900] {
    for temperatures in [[50, 95], [50, 55, 62, 95], Array(stride(from: 30, through: 93, by: 7))] {
        let lower = Double(temperatures.first!), upper = Double(temperatures.last!)
        let plot = CurvePlotGeometry(size: CGSize(width: width, height: 132), domain: lower...upper)
        assert(plot.x(lower) == plot.leadingInset)
        assert(abs(plot.x(upper) - (width - plot.trailingInset)) < 0.001)
        assert(plot.x(lower - 20) == plot.leadingInset)
        assert(abs(plot.x(upper + 20) - (width - plot.trailingInset)) < 0.001)
        for temperature in temperatures {
            assert(plot.temperature(at: plot.x(Double(temperature))) == temperature)
        }
        assert(abs(plot.x((lower + upper) / 2) - (plot.leadingInset + width - plot.trailingInset) / 2) < 0.001)
        assert(plot.leadingInset - plot.axisLabelWidth >= 12)
        assert((30...Int(lower)).contains(plot.temperature(at: -100)))
        assert((Int(upper)...95).contains(plot.temperature(at: width + 100)))
        for level in Array(1...7) + [0x47] {
            assert(plot.level(at: plot.y(level)) == level)
        }
        assert(plot.level(at: -100) == 0x47)
        assert(plot.level(at: 1000) == 1)
    }
}
let tableTop = CurvePlotGeometry(size: CGSize(width: 448, height: 132), domain: 50...95, fullSpeedRow: false)
assert(tableTop.y(0x47) == tableTop.y(7))
assert(tableTop.level(at: -100) == 7)
for level in 1...7 {
    assert(tableTop.level(at: tableTop.y(level)) == level)
}
let uneven = CurvePlotGeometry(size: CGSize(width: 448, height: 132), domain: 50...95)
assert(abs((uneven.x(55) - uneven.x(50)) / (uneven.x(95) - uneven.x(50)) - 5 / 45) < 0.001)
print("PASS plot domain, nonuniform spacing, inverse transforms, levels and resize")
'''.replace('GEOMETRY', geometry)
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            swift = folder / 'main.swift'
            swift.write_text(fixture, encoding='utf-8')
            executable = folder / 'plot'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(swift), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
    def test_transient_failure_and_auto_recovery(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            source = directory / 'main.swift'
            # The helper uses no AppKit APIs; stub only the hardware/app boundary.
            helper = (ROOT / 'ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift').read_text(encoding='utf-8')
            if sys.platform != 'darwin':
                helper = helper.replace(
                    'import Combine',
                    '''protocol ObservableObject {}
@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
}''',
                )
            manager = app_sources()
            methods = '\n'.join(
                function(manager, 'func ' + name + '(')
                for name in ('publishThinkFans', 'acceptThinkFanSnapshot', 'performThinkFanCommand')
            )
            synchronization = (
                (ROOT / 'Tests/think_fan_sync.swift')
                .read_text(encoding='utf-8')
                .replace('// MANAGER_IMPLEMENTATION', methods)
            )
            profile_state = manager[
                manager.index('        publish(\\.hasPowerProfiles,') : manager.index(
                    '        publish(\\.hasOverDrive,'
                )
            ]
            synchronization = synchronization.replace('// PROFILE_IMPLEMENTATION', profile_state)
            source.write_text(
                (ROOT / 'ReYogaSMCApp/Hardware/HardwareFeedback.swift').read_text(encoding='utf-8')
                + '\n'
                + (ROOT / 'ReYogaSMCApp/Hardware/Controls/HardwareFeatureStatus.swift').read_text(encoding='utf-8')
                + '\n'
                + (ROOT / 'ReYogaSMCApp/Hardware/Driver/DriverRelease.swift').read_text(encoding='utf-8')
                + '\n'
                + (ROOT / 'ReYogaSMCApp/Hardware/Controls/PowerProfileID.swift').read_text(encoding='utf-8')
                + '\n'
                + helper.replace('import AppKit', '')
                + '\n'
                + (ROOT / 'Tests/think_fan.swift').read_text(encoding='utf-8')
                + '\n'
                + synchronization
                + '\n'
                + (ROOT / 'Tests/think_fan_curve.swift').read_text(encoding='utf-8'),
                encoding='utf-8',
            )
            executable = directory / 'think-fan'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(source), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('PASS real ThinkFanHelper', result.stdout)
            self.assertIn('PASS shared fan telemetry', result.stdout)
            self.assertIn('PASS real ThinkFan curve policy and recovery', result.stdout)
            self.assertIn('PASS firmware curve and EC row-table requests', result.stdout)
