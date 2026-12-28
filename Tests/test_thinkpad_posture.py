# SPDX-License-Identifier: GPL-2.0-only
"""Replay ThinkPad GMMS posture handling and the MMTG discovery policy."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import function, kernel_sources
except ImportError:
    from source_tools import function, kernel_sources

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ThinkPadPostureTests(unittest.TestCase):
    def test_mic_mute_led_requires_a_readable_mmtg(self):
        think = kernel_sources('ThinkVPC')
        discovery = function(think, 'bool ThinkVPC::initVPC(')
        check = discovery.split('micMuteLEDSupport = (vpc->validateObject(setMicMuteLED)', 1)[1]
        check = check.split('setProperty("MicMuteLEDSupport"', 1)[0]
        self.assertIn('evaluateInteger(getMicMuteLED, &micMuteLEDcap) != kIOReturnSuccess ||', check)
        status = function(think, 'bool ThinkVPC::updateMicMuteLEDStatus(')
        hdmc = status.split('TPACPI_AML_MIC_MUTE_HDMC) {', 1)[1].split('} else', 1)[0]
        self.assertIn('micMuteLEDSupport = false;', hdmc)

    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_tablet_postures_need_a_declared_mode(self):
        body = function(kernel_sources('ThinkVPC'), 'UInt32 ThinkVPC::updateYogaMode(')
        header = (ROOT / 'ReYogaSMC/Platform/ThinkVPC.hpp').read_text(encoding='utf-8')
        enums = header[header.index('enum {\n    TP_ACPI_MULTI_MODE_INVALID') :]
        enums = enums[: enums.index('};', enums.index('TP_ACPI_MULTI_MODE_TABLET_LIKE')) + 2]
        fixture = r'''
#include <cassert>
#include <cstring>
#include <string>
using UInt16 = unsigned short; using UInt32 = unsigned; using IOReturn = int;
constexpr int kIOReturnSuccess = 0;
#define AlwaysLog(...) ++logs
#define DebugLog(...) ((void)0)
ENUMS
struct ThinkVPC {
    static constexpr const char *getMultiModeState = "GMMS";
    bool yogaModeSupport = true, clamshellMode = false, topCase = true;
    UInt32 validModes = 0, gmms = 0, logs = 0, topCaseWrites = 0;
    std::string yogaMode;
    IOReturn evaluateIntegerParam(const char *, UInt32 *value, UInt32) { *value = gmms; return kIOReturnSuccess; }
    void setTopCase(bool enabled) { topCase = enabled; ++topCaseWrites; }
    void setProperty(const char *key, const char *value) { if (!strcmp(key, "YogaMode")) yogaMode = value; }
    void setProperty(const char *, UInt32, int) {}
    UInt32 updateYogaMode();
};
BODY
int main() {
    // Type 3 declares laptop and flat only; a tablet posture code must not turn the keyboard off.
    ThinkVPC flatOnly; flatOnly.gmms = 0x30003;
    flatOnly.updateYogaMode();
    assert(flatOnly.topCase && flatOnly.logs == 1 && flatOnly.yogaMode == "Tablet");
    ThinkVPC unknown; unknown.gmms = 0x90005;
    unknown.updateYogaMode();
    assert(unknown.topCase && unknown.yogaMode == "Tent");
    // Declared tablet-like postures still follow the clamshell policy.
    ThinkVPC yoga; yoga.gmms = 0x20003;
    yoga.updateYogaMode();
    assert(!yoga.topCase && yoga.logs == 0);
    yoga.gmms = 0x20001; yoga.updateYogaMode();
    assert(yoga.topCase && yoga.yogaMode == "Laptop");
    ThinkVPC standTent; standTent.gmms = 0x10004;
    standTent.updateYogaMode();
    assert(!standTent.topCase && standTent.yogaMode == "Stand/Tent");
    standTent.gmms = 0x10005; standTent.updateYogaMode();
    assert(!standTent.topCase && standTent.logs == 0);
    ThinkVPC clamshell; clamshell.clamshellMode = true; clamshell.gmms = 0x40004;
    clamshell.updateYogaMode();
    assert(clamshell.topCase && clamshell.logs == 0);
}
'''.replace('ENUMS', enums).replace('BODY', body)
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'posture.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'posture.exe'
            compiler = shutil.which('g++') or shutil.which('clang++')
            build = subprocess.run(
                [compiler, '-std=c++14', '-Wall', '-Wextra', '-Werror', str(source), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
