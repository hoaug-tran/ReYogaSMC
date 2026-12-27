# SPDX-License-Identifier: GPL-2.0-only
"""Compile every shipped ACPI sample without requiring a machine DSDT."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import normalized_code
except ImportError:
    from source_tools import normalized_code

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ACPISampleTests(unittest.TestCase):
    def test_thinkpad_sample_matches_export_template(self):
        template = (ROOT / 'HardwareProfiles/SSDT-ThinkPad.template.dsl').read_text(encoding='utf-8')
        valid_sources = [
            template.replace('{{ EC_PATH }}', r'\_SB.PCI0.LPCB.EC').replace(
                '{{ HKEY_PATH }}', r'\_SB.PCI0.LPCB.EC.HKEY'
            ),
            template.replace('{{ EC_PATH }}', r'\_SB.PCI0.LPC0.EC0').replace(
                '{{ HKEY_PATH }}', r'\_SB.PCI0.LPC0.EC0.HKEY'
            ),
        ]
        sample = (ROOT / 'ReYogaSMC/ACPIExamples/SSDT-ThinkPad.dsl').read_text(encoding='utf-8')
        sample_body = sample.split('\n', 1)[1] if sample.startswith('// Update') else sample
        self.assertIn(normalized_code(sample_body), [normalized_code(valid) for valid in valid_sources])
        for valid in valid_sources:
            self.assertNotIn(
                'EST0', normalized_code(valid), 'Unreviewed sensor offsets must not be added by the generator'
            )
        self.assertNotIn(
            'EST0', normalized_code(sample), 'Unreviewed sensor offsets must not be added by the generator'
        )

    @unittest.skipUnless(shutil.which('iasl'), 'ACPI compiler is not installed')
    def test_samples_compile(self):
        with tempfile.TemporaryDirectory() as directory:
            for source in sorted((ROOT / 'ReYogaSMC/ACPIExamples').glob('*.dsl')):
                with self.subTest(sample=source.name):
                    result = subprocess.run(
                        ['iasl', '-p', str(pathlib.Path(directory) / source.stem), str(source)],
                        capture_output=True,
                        text=True,
                        timeout=30,
                    )
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertTrue((pathlib.Path(directory) / (source.stem + '.aml')).is_file())
