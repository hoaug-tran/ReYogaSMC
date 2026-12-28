# SPDX-License-Identifier: GPL-2.0-only
"""Native, read-only NVMe health-page decoding. No device commands are executed."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('clang'), 'macOS IOKit required')
class StorageTemperatureTests(unittest.TestCase):
    def test_kelvin_page_bounds_and_interface_layout(self):
        with tempfile.TemporaryDirectory() as name:
            root = pathlib.Path(name)
            source = root / 'main.m'
            source.write_text(
                r'''
#import "StorageTemperatureReader.h"
#include <assert.h>
#include <math.h>
int main(void) {
    uint8_t page[512] = {0};
    assert(ReYogaNVMeTemperature(NULL, 512) == -1);
    assert(ReYogaNVMeTemperature(page, 511) == -1);
    assert(ReYogaNVMeTemperature(page, 512) == -1);
    page[1] = 0x3d; page[2] = 1;
    assert(fabs(ReYogaNVMeTemperature(page, 512) - 43.85) < 0.0001);
    page[1] = 1; page[2] = 0;
    assert(ReYogaNVMeTemperature(page, 512) == -1);
    page[1] = 0xff; page[2] = 0xff;
    assert(ReYogaNVMeTemperature(page, 512) == -1);
    return 0;
}
''',
                encoding='utf-8',
            )
            sensor = ROOT / 'ReYogaSMCApp/Hardware/Sensors'
            build = subprocess.run(
                [
                    'clang',
                    '-fobjc-arc',
                    '-Wall',
                    '-Wextra',
                    '-Werror',
                    '-Wno-deprecated-declarations',
                    '-I',
                    str(sensor),
                    str(sensor / 'StorageTemperatureReader.m'),
                    str(source),
                    '-framework',
                    'Foundation',
                    '-framework',
                    'IOKit',
                    '-o',
                    str(root / 'test'),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(root / 'test')], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
