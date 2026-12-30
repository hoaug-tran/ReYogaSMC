# SPDX-License-Identifier: GPL-2.0-only
"""Keep user-facing message catalogs complete and their format arguments safe."""

import io
import json
import pathlib
import plistlib
import re
import unittest
import tempfile
import shutil
import subprocess
from unittest.mock import patch

try:
    from .source_tools import app_sources, function
except ImportError:
    from source_tools import app_sources, function

ROOT = pathlib.Path(__file__).resolve().parents[1]
ENTRY = re.compile(r'^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)";', re.M)
FORMAT = re.compile(r'%(?!%)(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|ll|h|l|z)?[@diufFeEgGxXosc]')


def swift_sources(directory=None):
    directories = [directory] if directory is not None else [ROOT / 'ReYogaSMCApp']
    return sorted(path for folder in directories for path in folder.rglob('*.swift'))


def catalog(language):
    text = (ROOT / f'{language}.lproj/Localizable.strings').read_text(encoding='utf-8')
    pairs = [(json.loads('"' + key + '"'), json.loads('"' + value + '"')) for key, value in ENTRY.findall(text)]
    return pairs


class LocalizationTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
    def test_fan_reason_is_translated_at_the_display_boundary(self):
        policy = (ROOT / 'ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift').read_text(encoding='utf-8')
        localization = (ROOT / 'ReYogaSMCApp/Shared/LocalizedKey.swift').read_text(encoding='utf-8')
        production = (
            function(policy, 'static func hasCustomFanCurveCapability(')
            + '\n'
            + function(policy, 'static func unavailableReason(')
        )
        renderer = function(localization, 'func renderLocalizedMessage(')
        source = '''import Foundation
enum Policy {
POLICY
}
RENDERER
let root = CommandLine.arguments[1]
let vietnamese = Bundle(path: root + "/vi.lproj")!
let english = Bundle(path: root + "/en.lproj")!
let reason = Policy.unavailableReason(["IOClass": "IdeaVPC"] as NSDictionary)!
precondition(reason == "Custom Curve is not supported by this driver interface.")
let translated = renderLocalizedMessage(reason, arguments: [], bundle: vietnamese)
precondition(translated != reason && !translated.isEmpty, "Fan reason reached the UI without translation")
precondition(
    renderLocalizedMessage(reason, arguments: [], bundle: english) == "This laptop does not support Custom Curve."
)
precondition(renderLocalizedMessage("SmartFanMode", arguments: [], bundle: vietnamese) == "SmartFanMode")
print("PASS English/Vietnamese fan reason and unchanged protocol identifier")
'''.replace('POLICY', production).replace('RENDERER', renderer)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / 'main.swift'
            path.write_text(source, encoding='utf-8')
            executable = path.with_suffix('.exe')
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(path), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable), str(ROOT)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_source_discovery_includes_subdirectories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / 'Controls').mkdir()
            nested = root / 'Controls/Power.swift'
            nested.write_text('struct Power {}', encoding='utf-8')
            self.assertEqual(swift_sources(root), [nested])

    def test_permission_prompts_are_localized_and_included_in_app_resources(self):
        info = plistlib.loads((ROOT / 'ReYogaSMCApp/Info.plist').read_bytes())
        expected = {key for key in info if key.endswith('UsageDescription')}
        project = (ROOT / 'ReYogaSMC.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
        self.assertIn('InfoPlist.strings in Resources', project)
        for language in ('en', 'vi', 'zh-Hans', 'it'):
            path = f'{language}.lproj/InfoPlist.strings'
            pairs = [
                (json.loads('"' + key + '"'), json.loads('"' + value + '"'))
                for key, value in ENTRY.findall((ROOT / path).read_text(encoding='utf-8'))
            ]
            values = dict(pairs)
            self.assertEqual(len(pairs), len(values))
            self.assertEqual(set(values), expected)
            self.assertIn(path, project)
            for key, value in values.items():
                self.assertTrue(value.strip())
                if language == 'en':
                    self.assertEqual(value, info[key])
                else:
                    self.assertNotEqual(value, info[key])

    def test_vietnamese_catalog_with_windows_default_encoding(self):
        original_open = io.open

        def legacy_open(
            file, mode='r', buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None
        ):
            if 'b' not in mode and encoding in (None, 'locale'):
                encoding = 'cp1252'
            return original_open(file, mode, buffering, encoding, errors, newline, closefd, opener)

        with patch('io.open', legacy_open):
            self.assertEqual(dict(catalog('vi'))['SIDEBAR_TAB_OVERVIEW'], 'Tổng quan')

    def test_languages_have_identical_keys_without_duplicates(self):
        english = dict(catalog('en'))
        for language in ('en', 'vi', 'zh-Hans', 'it'):
            entries = catalog(language)
            self.assertEqual(len(entries), len(dict(entries)), 'Duplicate localization key')
            self.assertEqual(set(english), set(dict(entries)), language)
            self.assertTrue(all(value.strip() for _, value in entries), language)

    def test_translations_preserve_format_arguments(self):
        for language in ('vi', 'zh-Hans', 'it'):
            translated = dict(catalog(language))
            for key, english in catalog('en'):
                with self.subTest(language=language, key=key):
                    self.assertEqual(
                        FORMAT.findall(english.replace('%%', '')), FORMAT.findall(translated[key].replace('%%', ''))
                    )

    def test_literal_app_message_templates_exist_in_both_catalogs(self):
        keys = set(dict(catalog('en')))
        for path in swift_sources():
            for raw in re.findall(r'localizedMessage\("((?:\\.|[^"\\])*)"', path.read_text(encoding='utf-8')):
                if '\\(' in raw:
                    continue  # composed numbers, identifiers, and existing localized labels
                value = json.loads('"' + raw + '"')
                if not re.search(r'[A-Za-z]{2,} ', value) and not re.search(r' [A-Za-z]{2,}', value):
                    continue
                self.assertIn(value, keys, f'{path.name}: missing message template')

    def test_osd_and_async_acpi_completion_messages_are_translated(self):
        keys = set(dict(catalog('en')))
        paths = swift_sources()
        for path in paths:
            source = path.read_text(encoding='utf-8')
            for raw in re.findall(r'(?:showOSDRaw|completion)\("((?:\\.|[^"\\])*)"', source):
                if '\\(' not in raw and raw:
                    self.assertIn(
                        json.loads('"' + raw + '"'), keys, f'{path.name}: raw display message missing from catalogs'
                    )

    def test_fan_availability_and_recovery_keys_are_translated(self):
        keys = set(dict(catalog('en')))
        source = (ROOT / 'ReYogaSMCApp/Hardware/Fans/ThinkFanHelper.swift').read_text(encoding='utf-8')
        policy = source.split('struct ThinkFanCurvePolicy', 1)[1].split('static let defaults', 1)[0]
        reasons = re.findall(r'return "([^"\n]+)"', policy)
        reasons += re.findall(r'(?:curveStatus|curveStopReason)\s*=\s*"([^"\n]+)"', source)
        reasons += re.findall(r'explainCurveUnavailable\("([^"\n]+)"', source)
        for reason in reasons:
            self.assertIn(reason, keys, f'Fan UI reason missing from catalogs: {reason}')

    def test_builtin_event_and_legacy_osd_keys_are_localized(self):
        keys = set(dict(catalog('en')))
        paths = swift_sources()
        for path in paths:
            for key in re.findall(r'(?:showOSD(?:Res)?|EventDesc)\("([^"\\]*)"', path.read_text(encoding='utf-8')):
                self.assertIn(key, keys, f'{path.name}: unlocalized event/OSD key')

    def test_support_errors_and_control_labels_have_translations(self):
        keys = set(dict(catalog('en')))
        for path in swift_sources(ROOT / 'ReYogaSMCApp'):
            for raw in re.findall(r'SupportError\.message\("((?:\\.|[^"\\])*)"', path.read_text(encoding='utf-8')):
                if '\\(' not in raw:
                    self.assertIn(json.loads('"' + raw + '"'), keys)
        source = app_sources().split('public static let catalog:', 1)[1].split('    ]', 1)[0]
        for label in re.findall(r'"[^"\n]+": "([^"\n]+)"', source):
            self.assertIn(label, keys)

    def test_localization_does_not_modify_registry_keys(self):
        source = app_sources()
        self.assertNotRegex(source, r'props\[localizedMessage\(')
        for key in ('Battery 0', 'Battery 1', 'HardwareProfile', 'FeatureStatus'):
            self.assertIn('"' + key + '"', source)
