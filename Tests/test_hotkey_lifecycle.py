# SPDX-License-Identifier: GPL-2.0-only
"""Run production engine delivery across stop, restart and owner release."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc') and sys.platform == 'darwin', 'macOS Swift compiler required')
class HotkeyLifecycleTests(unittest.TestCase):
    def test_queued_events_belong_to_the_active_session(self):
        engine = (ROOT / 'ReYogaSMCApp/Hardware/Input/KeyMappingEngine.swift').read_text(encoding='utf-8')
        harness = r'''
var received: [String] = []
var captures: [UInt32] = []
let hotkeys = KeyMappingEngine()
hotkeys.onOutput = { received.append($0.value) }
hotkeys.onCapture = { captures.append($0.code) }
hotkeys.deliverState(true, message: "test", generation: 0)
DispatchQueue.main.async {
    hotkeys.deliverOutput(KeyMappingOutput(kind: .system, value: "calculator"), generation: 0)
    hotkeys.stop()
    // A new generation cannot accept callbacks from the prior event tap.
    hotkeys.deliverState(true, message: "new generation", generation: 1)
    hotkeys.deliverOutput(KeyMappingOutput(kind: .system, value: "mute"), generation: 1)
    hotkeys.update(configuration: KeyMappingConfiguration(captureToken: 11))
    hotkeys.deliverCapture(KeyMappingTrigger(kind: .key, code: 122), token: 11, generation: 1)
    hotkeys.update(configuration: KeyMappingConfiguration(captureToken: 12))
    hotkeys.deliverCapture(KeyMappingTrigger(kind: .key, code: 120), token: 12, generation: 1)
    var released: KeyMappingEngine? = KeyMappingEngine()
    released?.onOutput = { received.append($0.value) }
    released?.deliverState(true, message: "released", generation: 0)
    released?.deliverOutput(KeyMappingOutput(kind: .system, value: "volumeUp"), generation: 0)
    released = nil
    DispatchQueue.main.async {
        precondition(received == ["mute"], "stale output escaped stop or owner release")
        precondition(captures == [120], "stale recording escaped token change")
        hotkeys.deliverOutput(KeyMappingOutput(kind: .system, value: "calculator"), generation: 1)
        hotkeys.stop()
        DispatchQueue.main.async {
            precondition(received == ["mute"])
            print("PASS production engine stop, generation restart and owner release")
            exit(0)
        }
    }
}
dispatchMain()
'''
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            entry = directory / 'main.swift'
            entry.write_text(engine + '\n' + harness, encoding='utf-8')
            executable = directory / 'lifecycle'
            model = ROOT / 'ReYogaSMCApp/Hardware/Input/KeyMappingModel.swift'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(model), str(entry), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
