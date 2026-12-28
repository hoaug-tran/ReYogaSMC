# SPDX-License-Identifier: GPL-2.0-only
"""Coverage reporting must fail closed when tools, tests or native gates are missing."""

import json
import pathlib
import tempfile
import unittest
from unittest.mock import patch
from Scripts import check_device_flows as runner


class DeviceFlowRunnerTests(unittest.TestCase):
    def test_render_requires_each_named_state_in_all_languages(self):
        def render(arguments, output, name, environment, timeout):
            folder = pathlib.Path(environment['REYOGA_UI_REVIEW_DIR']) / 'ReYogaUIReview'
            folder.mkdir()
            for filename in runner.UI_IMAGES:
                (folder / filename).write_bytes(b'fixture')
            if name == 'ui-vi':
                (folder / 'hud-fan-error-dark.png').rename(folder / 'extra.png')
            return {'state': 'passed'}

        with tempfile.TemporaryDirectory() as directory, patch.object(runner, 'command', side_effect=render):
            checks = runner.render_ui(pathlib.Path(directory), {})
            self.assertEqual(checks['ui-en']['state'], 'passed')
            self.assertEqual(checks['ui-zh-Hans']['state'], 'passed')
            self.assertEqual(checks['ui-it']['state'], 'passed')
            self.assertEqual(checks['ui-vi']['state'], 'failed')
            self.assertEqual(checks['ui-vi']['missing'], ['hud-fan-error-dark.png'])
            self.assertEqual(checks['ui-vi']['unexpected'], ['extra.png'])
            self.assertEqual(set(checks), {'ui-' + language for language in runner.UI_LANGUAGES})

    def test_native_passes_only_with_every_build_and_language(self):
        checks = {name: {'state': 'passed'} for name, _ in runner.NATIVE_BUILDS}
        checks.update({'ui-' + language: {'state': 'passed'} for language in runner.UI_LANGUAGES})
        self.assertTrue(runner.native_passed(checks))
        self.assertFalse(runner.native_passed({key: value for key, value in checks.items() if key != 'ui-it'}))
        self.assertFalse(runner.native_passed(dict(checks, release={'state': 'failed'})))
        self.assertFalse(runner.native_passed({}))

    def test_missing_tools_are_incomplete_without_running_commands(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(
            runner.shutil, 'which', return_value=None
        ), patch.object(runner.subprocess, 'run') as command:
            output = pathlib.Path(directory)
            self.assertEqual(runner.run(output), 2)
            report = json.loads((output / 'report.json').read_text(encoding='utf-8'))
            self.assertEqual(report['status'], 'incomplete')
            self.assertEqual(report['hardware'], 'not_run')
            self.assertIn('swiftc', report['missing'])
            command.assert_not_called()

    def test_area_without_tests_cannot_be_called_passed(self):
        self.assertEqual(runner.area_coverage([])['controls_readback_restore']['state'], 'not_run')

    def test_skipped_area_is_partial_and_failure_wins(self):
        rows = [
            {'module': 'test_device_flows', 'test': 'fixture', 'state': 'passed'},
            {'module': 'test_device_flows', 'test': 'flow', 'state': 'skipped'},
        ]
        self.assertEqual(runner.area_coverage(rows)['controls_readback_restore']['state'], 'partial')
        rows.append({'module': 'test_control_request', 'test': 'envelope', 'state': 'failed'})
        self.assertEqual(runner.area_coverage(rows)['controls_readback_restore']['state'], 'failed')
