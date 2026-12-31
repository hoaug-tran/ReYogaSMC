# SPDX-License-Identifier: GPL-2.0-only
"""Run production DYTC methods against the supplied machines' firmware rules."""

import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import kernel_sources, function
except ImportError:
    from source_tools import kernel_sources, function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class DYTCReplayTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_profile_selection_readback_and_recovery(self):
        production = kernel_sources('ReYogaVPC')
        bodies = []
        for name in (
            'DYTCCommand',
            'initDYTC',
            'parseDYTC',
            'updateDYTC',
            'setThermalProfile',
            'setDYTC',
            'evaluateNamedThermalMode',
            'clearSTP',
            'clearCQL',
            'restoreThermalOnWake',
        ):
            signature = ('void ReYogaVPC::' if name == 'initDYTC' else 'bool ReYogaVPC::') + name + '('
            bodies.append(function(production, signature))
        fixture = (ROOT / 'Tests/dytc_replay.cpp').read_text(encoding='utf-8')
        fixture = fixture.replace(
            '// Production method bodies are inserted here by test_dytc_replay.py.', '\n'.join(bodies)
        )
        header = (ROOT / 'ReYogaSMC/ReYogaVPC.hpp').read_text(encoding='utf-8')
        helpers = '\n'.join(
            function(header, signature)
            for signature in (
                'UInt32 mmcThermalMode(',
                'bool supportsThermalProfiles(',
                'int pscThermalMode(',
                'bool supportsMMCThermal(',
            )
        )
        dependency_path = re.search(r'static\s+constexpr\s+const\s+char\s*\*\s*dytcDPTFStatusPath\s*=\s*[^;]+;', header)
        self.assertIsNotNone(dependency_path, 'Production DPTF dependency path declaration missing')
        helpers += '\n' + dependency_path.group()
        helpers += '\nstatic UInt64 uptimeMilliseconds() { UInt64 u = 0, ns = 0; clock_get_uptime(&u); absolutetime_to_nanoseconds(u, &ns); return ns / 1000000; }\n'
        fixture = fixture.replace('// Production thermal helpers are inserted here by test_dytc_replay.py.', helpers)
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            (folder / 'libkern').mkdir()
            (folder / 'libkern/OSTypes.h').write_text(
                'using UInt = unsigned; using UInt8 = unsigned char; using UInt16 = unsigned short; using UInt32 = unsigned; using UInt64 = unsigned long long;\n',
                encoding='utf-8',
            )
            source = folder / 'replay.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = folder / 'dytc-replay.exe'
            abi = ['-mno-ms-bitfields'] if sys.platform == 'win32' else []
            sanitizers = ['-fsanitize=address,undefined', '-fno-omit-frame-pointer'] if sys.platform != 'win32' else []
            build = subprocess.run(
                [
                    shutil.which('g++') or shutil.which('clang++'),
                    *abi,
                    '-std=c++14',
                    '-Wall',
                    '-Wextra',
                    '-Werror',
                    '-Wno-missing-field-initializers',
                    *sanitizers,
                    '-I',
                    str(folder),
                    '-I',
                    str(ROOT),
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            for case in (
                'thermal-failures',
                'protected-wake',
                'stp-wake-recovery',
                'stp-precedes-lap',
                'get-diagnostics',
                'captured-readbacks',
                'profile-transition-matrix',
                'psc-mode-validation',
                'mutation-diagnostics',
                'x1-profiles',
                'capability-recovery',
                'balanced-no-reset',
                'masked-readback',
                't490-profiles',
                'transport-recovery',
                'invalid-input',
                'x1-csc-with-lap',
                'x1-csc-cold-boot-without-fields',
                'csc-balance',
                'csc-captured-quiet',
                'masked-request-not-readback',
                'x1-cold-boot-and-switch-without-fields',
                'mmc-get-lapmode',
                'rev4-readonly',
                'rev4-dptf-blocked',
                'rev4-ideapad-writable',
                'rev4-runtime-demotion',
                'x1-tablet-fcap-dptf-rejection',
                'fcap-dependency-recovery-matrix',
                'rev4-mmc-quiet-mode1',
                't480-rev42-quiet',
                'rev4-quiet-readback-rejected',
                'amt-psc-toggle',
                'amt-readback',
                't14g1-profiles',
                'rev4-cql-recovery',
            ):
                with self.subTest(case=case):
                    result = subprocess.run([str(executable), case], capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
