# SPDX-License-Identifier: GPL-2.0-only
"""Replay the production ThinkPad PrivacyGuard reader against scripted GSSS replies."""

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


@unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
class PrivacyGuardTests(unittest.TestCase):
    def test_gsss_support_and_state_are_read_without_writes(self):
        body = function(kernel_sources('ThinkVPC'), 'void ThinkVPC::updatePrivacyGuard(')
        fixture = r'''
#include "ReYogaSMC/ControlValidation.hpp"
#include <cassert>
#include <cstring>
using UInt32 = unsigned; using IOReturn = int;
constexpr IOReturn kIOReturnSuccess = 0, kIOReturnNotFound = 1, kIOReturnError = 2;
#define privacyGuardPrompt "PrivacyGuardActive"
#define DebugLog(...) ((void)0)
struct ACPI {
    bool present = true;
    IOReturn validateObject(const char *name) { return present && !strcmp(name, "GSSS") ? kIOReturnSuccess : kIOReturnNotFound; }
};
struct ThinkVPC {
    static constexpr const char *getPrivacyGuardState = "GSSS";
    ACPI acpi; ACPI *vpc = &acpi;
    IOReturn status = kIOReturnSuccess; UInt32 reply = 0; unsigned reads = 0;
    bool privacyGuardSupported = true; bool published = false; bool value = false;
    IOReturn evaluateIntegerParam(const char *name, UInt32 *result, UInt32 argument) {
        assert(!strcmp(name, "GSSS") && argument == 0);
        ++reads;
        if (status == kIOReturnSuccess) *result = reply;
        return status;
    }
    void setProperty(const char *key, bool state) { assert(!strcmp(key, privacyGuardPrompt)); published = true; value = state; }
    void removeProperty(const char *key) { assert(!strcmp(key, privacyGuardPrompt)); published = false; }
    void updatePrivacyGuard(bool logChanges = false);
};
''' + body + r'''
int main() {
    ThinkVPC device;
    device.acpi.present = false; device.published = true;
    device.updatePrivacyGuard();
    assert(!device.privacyGuardSupported && !device.published && device.reads == 0);

    device.acpi.present = true; device.status = kIOReturnError; device.published = true;
    device.updatePrivacyGuard();
    assert(!device.privacyGuardSupported && !device.published);

    device.status = kIOReturnSuccess; device.reply = 0x1;  // State bit without the support bit.
    device.updatePrivacyGuard();
    assert(!device.privacyGuardSupported && !device.published);

    device.reply = 0x10001;
    device.updatePrivacyGuard(true);
    assert(device.privacyGuardSupported && device.published && device.value);

    device.reply = 0x10000;
    device.updatePrivacyGuard();
    assert(device.privacyGuardSupported && device.published && !device.value);

    device.reply = 0xfffffffe;  // Other bits set around a clear state bit do not change the result.
    device.updatePrivacyGuard();
    assert(device.privacyGuardSupported && device.published && !device.value);
}
'''
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'privacy_guard.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'privacy_guard.exe'
            compiler = shutil.which('g++') or shutil.which('clang++')
            result = subprocess.run(
                [compiler, '-std=c++14', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT), str(source), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
