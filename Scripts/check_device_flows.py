# SPDX-License-Identifier: GPL-2.0-only
"""Run source-linked device replays and report coverage without claiming hardware validation."""

import argparse
import concurrent.futures
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .release import source_snapshot
except ImportError:
    from release import source_snapshot

ROOT = pathlib.Path(__file__).resolve().parents[1]
# Stable report-area IDs map to owning unittest modules; labels do not imply hardware verification.
AREAS = {
    'identity_and_profiles': ['test_firmware_identity', 'test_firmware_profiles', 'test_profile_schemas'],
    'controls_readback_restore': ['test_device_flows', 'test_control_request', 'test_recovery_inputs', 'test_privacy_guard'],
    'lenovo_wmi_capabilities_and_recovery': ['test_lenovo_contracts', 'test_legion_fan_curve'],
    'dytc_profiles': ['test_dytc_replay'],
    'thinkpad_fan_curve_watchdog': ['test_think_fan', 'test_curve_watchdog', 'test_fan_authorization'],
    'acpi_capture_generation_verification': [
        'test_acpi_capture',
        'test_acpi_lifecycle',
        'test_thinkpad_analysis',
        'test_thinkpad_acpi_runtime',
        'test_acpi_samples',
    ],
    'backlight': ['test_backlight_policy', 'test_device_flows'],
    'lighting_and_hotkeys_lifecycle': ['test_lighting_lifecycle', 'test_hotkey_lifecycle', 'test_key_mapping'],
    'login_items_policy': ['test_login_item', 'test_application_options'],
    'shutdown': ['test_manager_shutdown', 'test_device_flows'],
    'hp_sensors_and_kernel_resources': ['test_hp_sensor_schema', 'test_kernel_allocations'],
    'update_and_release': ['test_release_service', 'test_release', 'test_build_safety'],
    'localization_and_source_wiring': ['test_localization', 'test_project_structure', 'test_format'],
    'report_collectors': ['test_hardware_support', 'test_windows_support', 'test_ec_reader'],
}


# Records per-test states for area coverage while retaining normal unittest failure reporting.
class FlowResult(unittest.TextTestResult):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.outcomes = []

    def record(self, test, state, reason=None):
        self.outcomes.append(
            {
                'test': test.id(),
                'module': test.__class__.__module__.removeprefix('Tests.'),
                'state': state,
                'reason': reason,
            }
        )

    def addSuccess(self, test):
        self.record(test, 'passed')
        super().addSuccess(test)

    def addFailure(self, test, error):
        self.record(test, 'failed')
        super().addFailure(test, error)

    def addError(self, test, error):
        self.record(test, 'error')
        super().addError(test, error)

    def addSkip(self, test, reason):
        self.record(test, 'skipped', reason)
        super().addSkip(test, reason)

    def addSubTest(self, test, subtest, error):
        if error is not None:
            self.record(test, 'failed' if issubclass(error[0], test.failureException) else 'error', str(subtest))
        super().addSubTest(test, subtest, error)


# Aggregate recorded unittest outcomes by functional area.
# A skip yields partial coverage; only executed passing tests yield passed_software_tests.
def area_coverage(outcomes):
    result = {}
    for area, modules in AREAS.items():
        rows = [row for row in outcomes if row['module'] in modules]
        states = {row['state'] for row in rows}
        if states & {'failed', 'error'}:
            status = 'failed'
        elif 'skipped' in states:
            status = 'partial'
        else:
            status = 'passed_software_tests' if rows else 'not_run'
        result[area] = {'state': status, 'tests': [row['test'] for row in rows]}
    return result


# Run a check from repository root with merged stdout/stderr in a persistent log.
# Timeout is seconds; launch/timeout/nonzero exit returns a failed state rather than false success.
def command(arguments, output, name, environment, timeout=900):
    log = output / (name + '.log')
    try:
        with log.open('w', encoding='utf-8') as stream:
            result = subprocess.run(
                arguments,
                cwd=ROOT,
                env=environment,
                stdout=stream,
                stderr=subprocess.STDOUT,
                timeout=timeout,
                check=False,
            )
        return {'state': 'passed' if result.returncode == 0 else 'failed', 'exit': result.returncode, 'log': str(log)}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {'state': 'failed', 'error': str(error), 'log': str(log)}


# Expected DEBUG fixture basenames in both themes. Missing and extra renders both fail coverage.
UI_LANGUAGES = ('en', 'vi', 'zh-Hans', 'it')
NATIVE_BUILDS = (
    ('support', ['bash', 'Scripts/test-support.sh']),
    ('debug', ['bash', 'Scripts/build.sh', 'Debug']),
    ('release', ['bash', 'Scripts/build.sh', 'Release']),
)
UI_IMAGES = {
    f'{name}-{theme}.png'
    for name in (
        'overview',
        'overview-full',
        'performance',
        'performance-logical',
        'performance-memory',
        'performance-gpu',
        'performance-gpu-full',
        'performance-gpu-unavailable',
        'performance-empty',
        'performance-network',
        'performance-storage',
        'performance-sensors',
        'performance-wide',
        'performance-off',
        'keyboard',
        'keyboard-full',
        'keyboard-mapping',
        'keyboard-mapping-full',
        'keyboard-configured',
        'keyboard-configured-full',
        'keyboard-editor',
        'keyboard-sequence',
        'keyboard-active',
        'keyboard-rule-paused',
        'keyboard-capture',
        'keyboard-conflict',
        'keyboard-application',
        'keyboard-hid',
        'keyboard-error',
        'permissions-granted',
        'permissions-required',
        'performance-recording',
        'performance-paused',
        'performance-buffered-off',
        'device',
        'cooling',
        'battery',
        'battery-wide',
        'lighting',
        'diagnostics',
        'rgb',
        'settings',
        'missing-driver',
        'device-full',
        'cooling-full',
        'battery-full',
        'lighting-full',
        'diagnostics-full',
        'settings-full',
        'confirm-fan-minimum',
        'confirm-cpu-power',
        'hud-profile-success',
        'hud-fan-success',
        'hud-fan-error',
        'hud-cpu-success',
        'hud-cpu-error',
        'hud-transport-error',
        'hud-battery-error',
        'hud-rgb-success',
        'hud-rgb-error',
        'hud-export-success',
        'hud-export-error',
        'overview-cpu-two-fans',
        'overview-model-unknown',
        'overview-driver-mismatch',
        'overview-driver-incompatible',
        'overview-sidebar-collapsed',
        'efi-inspection',
        'update-download',
        'update-retry',
        'update-resume',
        'update-target',
        'performance-full',
        'performance-logical-full',
        'performance-memory-full',
        'performance-storage-full',
        'performance-network-full',
        'performance-sensors-full',
    )
    + tuple(f'overview-sensors-{count}' for count in range(11))
    + tuple(f'overview-sensors-{count}-wide' for count in (3, 5, 7))
    for theme in ('light', 'dark')
}


# Render DEBUG fixtures for every UI_LANGUAGES entry and require the exact expected nonempty PNG set.
# Each language runs in its own process with a private output directory and defaults suite,
# so the renders run concurrently. Fixture images verify rendered states, not
# interactive controls or physical device behavior.
def render_ui(output, environment):
    def render(language):
        directory = pathlib.Path(tempfile.mkdtemp(prefix='ui-' + language + '-', dir=output))
        render_environment = dict(
            environment, REYOGA_UI_FIXTURE=str(ROOT / 'Tests/ui-fixture.json'), REYOGA_UI_REVIEW_DIR=str(directory)
        )
        rendered = command(
            [
                str(ROOT / 'build/Debug/ReYogaSMC.app/Contents/MacOS/ReYogaSMC'),
                '--render-ui',
                '-AppleLanguages',
                '(' + language + ')',
            ],
            output,
            'ui-' + language,
            render_environment,
            timeout=300,
        )
        images = {path.name for path in (directory / 'ReYogaUIReview').glob('*.png') if path.stat().st_size}
        rendered['images'] = len(images)
        rendered['missing'] = sorted(UI_IMAGES - images)
        rendered['unexpected'] = sorted(images - UI_IMAGES)
        rendered['directory'] = str(directory)
        if images != UI_IMAGES:
            rendered['state'] = 'failed'
        return rendered

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(UI_LANGUAGES)) as pool:
        results = list(pool.map(render, UI_LANGUAGES))
    return {'ui-' + language: rendered for language, rendered in zip(UI_LANGUAGES, results)}


# Native validation passes only when every build and every language render ran and passed.
def native_passed(checks):
    expected = {name for name, _ in NATIVE_BUILDS} | {'ui-' + language for language in UI_LANGUAGES}
    return set(checks) == expected and all(item['state'] == 'passed' for item in checks.values())


# Run source-linked tests, profile/format checks and connected replay with a source snapshot.
# native additionally requires support tests, Debug/Release builds and UI renders.
# Missing tools return 2; failures, skips, incomplete replay or source drift return 1.
def run(output, native=False):
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    report = {
        'schemaVersion': 1,
        'scope': 'software_replay_and_native' if native else 'software_replay',
        'status': 'incomplete',
        'hardware': 'not_run',
        'native': {'state': 'not_run'},
        'unverified': [
            'Physical device I/O, fan RPM response, LEDs, sleep/wake and OS permission/registration behavior',
            'Interactive UI behavior; rendered fixtures do not execute every button',
        ],
    }

    def finish(exit_code):
        (output / 'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
        print(
            json.dumps(
                {'status': report['status'], 'scope': report['scope'], 'report': str(output / 'report.json')},
                ensure_ascii=False,
            )
        )
        return exit_code

    required = ['swiftc', 'iasl', 'acpiexec']
    missing = [name for name in required if not shutil.which(name)]
    if not (shutil.which('clang++') or shutil.which('g++')):
        missing.append('clang++ or g++')
    if sys.platform not in ('darwin', 'linux'):
        missing.append('macOS or Linux host for connected Swift replays')
    if native and (sys.platform != 'darwin' or not shutil.which('xcodebuild')):
        missing.append('macOS with Xcode for --native')
    if missing:
        report['missing'] = missing
        return finish(2)

    before = source_snapshot()
    (output / 'source.json').write_text(json.dumps(before, indent=2) + '\n', encoding='utf-8')
    flow_report = output / 'device-matrix.json'
    if flow_report.exists():
        flow_report.unlink()  # Never accept the previous run's matrix when the replay fails or skips.
    previous = os.environ.get('REYOGA_DEVICE_FLOW_REPORT')
    os.environ['REYOGA_DEVICE_FLOW_REPORT'] = str(flow_report)
    try:
        if str(ROOT) not in sys.path:
            sys.path.insert(0, str(ROOT))
        suite = unittest.defaultTestLoader.discover(str(ROOT / 'Tests'), pattern='test_*.py')
        with (output / 'tests.log').open('w', encoding='utf-8') as stream:
            result = unittest.TextTestRunner(stream=stream, verbosity=2, resultclass=FlowResult).run(suite)
    finally:
        if previous is None:
            os.environ.pop('REYOGA_DEVICE_FLOW_REPORT', None)
        else:
            os.environ['REYOGA_DEVICE_FLOW_REPORT'] = previous
    report['tests'] = {
        'total': result.testsRun,
        'failures': len(result.failures),
        'errors': len(result.errors),
        'skipped': [{'test': test.id(), 'reason': reason} for test, reason in result.skipped],
        'log': str(output / 'tests.log'),
    }
    report['areas'] = area_coverage(result.outcomes)
    report['outcomes'] = result.outcomes
    environment = os.environ.copy()
    report['checks'] = {
        'profiles': command(
            [sys.executable, '-B', 'Scripts/generate_firmware_profiles.py', '--check'], output, 'profiles', environment
        ),
        'format': command([sys.executable, '-B', 'Scripts/check_format.py'], output, 'format', environment),
        'diff': command(['git', 'diff', '--check'], output, 'diff', environment),
    }
    if native:
        native_checks = {}
        for name, arguments in NATIVE_BUILDS:
            native_checks[name] = command(arguments, output, 'native-' + name, environment)
            if native_checks[name]['state'] != 'passed':
                break
        if len(native_checks) == len(NATIVE_BUILDS) and all(
            item['state'] == 'passed' for item in native_checks.values()
        ):
            native_checks.update(render_ui(output, environment))
        report['native'] = {'state': 'passed' if native_passed(native_checks) else 'failed', 'checks': native_checks}
    report['sourceUnchanged'] = source_snapshot() == before
    matrix_ok = False
    if flow_report.exists():
        matrix = json.loads(flow_report.read_text(encoding='utf-8'))
        expected = json.loads((ROOT / 'Tests/Fixtures/device_flows.json').read_text(encoding='utf-8'))
        expected_ids = {case['id'] for case in expected['cases']}
        actual_ids = [case['id'] for case in matrix.get('cases', [])]
        matrix_ok = (
            matrix.get('status') == 'software_replay_passed'
            and set(actual_ids) == expected_ids
            and len(actual_ids) == len(expected_ids)
        )
        report['devices'] = matrix
    passed = (
        result.wasSuccessful()
        and not result.skipped
        and matrix_ok
        and report['sourceUnchanged']
        and all(item['state'] == 'passed' for item in report['checks'].values())
        and (not native or report['native']['state'] == 'passed')
    )
    report['status'] = (
        'software_and_native_passed' if passed and native else 'software_passed' if passed else 'failed_or_incomplete'
    )
    return finish(0 if passed else 1)


# Select full replay/native validation or UI-only validation and preserve the structured report.
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=pathlib.Path, default=ROOT / 'build/device-flows')
    parser.add_argument(
        '--native', action='store_true', help='Also require macOS support checks and Debug/Release builds'
    )
    parser.add_argument('--ui-only', action='store_true', help='Validate an existing signed Debug build')
    args = parser.parse_args()
    if args.ui_only:
        args.output.mkdir(parents=True, exist_ok=True)
        checks = render_ui(args.output.resolve(), os.environ)
        print(json.dumps(checks, indent=2))
        return 0 if all(item['state'] == 'passed' for item in checks.values()) else 1
    return run(args.output, native=args.native)


if __name__ == '__main__':
    raise SystemExit(main())
