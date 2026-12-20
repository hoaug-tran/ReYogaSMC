"""Portable model/state tests and native engine contract checks for Function Key Mapping."""
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest
try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODEL_PATH = ROOT / 'ReYogaSMCApp/Hardware/Input/KeyMappingModel.swift'
ENGINE_PATH = ROOT / 'ReYogaSMCApp/Hardware/Input/KeyMappingEngine.swift'
TEST_PATH = ROOT / 'Tests/key_mapping.swift'


class KeyMappingContractTests(unittest.TestCase):
    def test_engine_api_and_safety_invariants(self):
        engine = ENGINE_PATH.read_text(encoding='utf-8')
        model = MODEL_PATH.read_text(encoding='utf-8')

        for required in (
            'final class KeyMappingEngine',
            'static let syntheticEventTag: Int64 = 0x52594b',
            'var onOutput: ((KeyMappingOutput) -> Void)?',
            'var onCapture: ((KeyMappingTrigger) -> Void)?',
            'var onState: ((Bool, String) -> Void)?',
            'func start(configuration: KeyMappingConfiguration)',
            'func update(configuration: KeyMappingConfiguration)',
            'func stop()',
            'var isRunning: Bool',
            'physicalFnKeyCode: Int64 = 63',
            'nxSystemDefinedTypeRaw: UInt32 = 14',
            'nxAuxControlButtonsSubtype: Int16 = 8',
            'AXIsProcessTrusted()',
            'CGPreflightListenEventAccess()',
            'CGEvent.tapIsEnabled(tap: tap)',
            'IsSecureEventInputEnabled()',
            'osTranslatedConsumerUsages.contains(usage)',
            'weak var engine: KeyMappingEngine?',
        ):
            self.assertIn(required, engine)

        editor = (ROOT / 'ReYogaSMCApp/Views/Controls/KeyboardSettingsControls.swift').read_text(encoding='utf-8')
        edit = function(editor, 'private func edit(')
        recording = edit.split('if recording {', 1)[1].split('} else {', 1)[0]
        self.assertIn('editing = KeyMappingRule(', recording)
        self.assertNotIn('store.rules.first', recording)
        self.assertIn('|| needsInput', editor)
        self.assertIn('guard !needsInput else { return nil }', function(editor, 'private var conflictingRule:'))
        self.assertNotIn('Picker(localizedMessage("Function key")', editor)
        self.assertNotIn('ContextHelp(', editor)

        for forbidden in (
            'NSWorkspace',
            'SwiftUI',
            'NSOpenPanel',
            'showOSD',
            'UserDefaults',
            'ReYogaDiagnostics',
            'CFRunLoopGetMain()',
            'kIOHIDOptionsTypeSeizeDevice',
        ):
            self.assertNotIn(forbidden, engine)
            self.assertNotIn(forbidden, model)

        # Model must stay portable (Foundation only, no macOS UI/IOKit imports).
        for forbidden_model in ('import AppKit', 'import IOKit', 'import ApplicationServices', 'import Carbon'):
            self.assertNotIn(forbidden_model, model)

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
    def test_portable_model_and_state_suite(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = pathlib.Path(directory) / 'key-mapping-tests'
            entry = pathlib.Path(directory) / 'main.swift'
            entry.write_text(TEST_PATH.read_text(encoding='utf-8'), encoding='utf-8')
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(MODEL_PATH), str(entry), '-o', str(executable)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('PASS key mapping model', run.stdout)

    @unittest.skipUnless(shutil.which('swiftc') and sys.platform == 'darwin', 'macOS Swift compiler required')
    def test_native_engine_compiles_and_modifier_helper(self):
        harness = r'''
import Foundation

// Verify Fn vs automatic secondaryFn distinction in KeyMappingEngine.effectiveModifiers.
let autoFnOnly: UInt64 = KeyMappingModifiers.physicalFn
let withoutPhysicalFn = KeyMappingEngine.effectiveModifiers(eventFlagsRaw: autoFnOnly, physicalFnDown: false)
precondition(withoutPhysicalFn == 0, "Automatic maskSecondaryFn must not set physicalFn when code 63 was not observed")

let withPhysicalFn = KeyMappingEngine.effectiveModifiers(eventFlagsRaw: KeyMappingModifiers.shift, physicalFnDown: true)
precondition(withPhysicalFn == (KeyMappingModifiers.shift | KeyMappingModifiers.physicalFn), "Observed physical Fn must combine with standard modifiers")

let engine = KeyMappingEngine()
precondition(!engine.isRunning, "Engine must start stopped")
engine.stop()
precondition(!engine.isRunning, "Stopping an idle engine must be safe")
print("PASS native engine compile, Fn helper, and idle lifecycle")
'''
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            main_swift = directory / 'main.swift'
            main_swift.write_text(harness, encoding='utf-8')
            executable = directory / 'engine-tests'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(MODEL_PATH), str(ENGINE_PATH), str(main_swift), '-o', str(executable)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('PASS native engine', run.stdout)

    @unittest.skipUnless(shutil.which('swiftc') and sys.platform == 'darwin', 'macOS Swift compiler required')
    def test_store_persistence_profile_and_firmware_recovery(self):
        harness = r'''import Foundation
import Combine

enum ReYogaConstants { static let isRendering = true }
let suite = "org.reyoga.key-mapping-test." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let corrupt = Data("not JSON".utf8)
defaults.set(corrupt, forKey: "FunctionKeyMappings")
defaults.set(true, forKey: "FunctionKeyMappingEnabled")
let invalid = FunctionKeyMappingStore(defaults: defaults)
invalid.restart()
precondition(!invalid.settingsWarning.isEmpty && defaults.data(forKey: "FunctionKeyMappings") == corrupt)
let f1 = KeyMappingTrigger(kind: .key, code: 122)
let f2 = KeyMappingTrigger(kind: .key, code: 120)
let calc = KeyMappingOutput(kind: .system, value: "calculator")
precondition(!invalid.save(trigger: f1, output: calc), "Save overwrote preserved corrupt mapping data")
precondition(!invalid.settingsWarning.isEmpty && defaults.data(forKey: "FunctionKeyMappings") == corrupt)
invalid.reset()
precondition(invalid.settingsWarning.isEmpty && KeyMappingDocument.decode(from: defaults.data(forKey: "FunctionKeyMappings")!)?.rules.isEmpty == true)
defaults.removeObject(forKey: "FunctionKeyMappings")
defaults.removeObject(forKey: "FunctionKeyMappingEnabled")
let store = FunctionKeyMappingStore(defaults: defaults)
precondition(!store.enabled && store.rules.isEmpty)
precondition(store.save(trigger: f1, output: calc))
let id = store.rules[0].id
precondition(store.save(trigger: f2, output: calc, replacingID: id))
precondition(store.rules.count == 1 && store.rules[0].trigger == f2)
precondition(!store.save(trigger: f1, output: KeyMappingOutput(kind: .application, value: "/bad.app")))
precondition(store.rules.count == 1)
let reloaded = FunctionKeyMappingStore(defaults: defaults)
precondition(reloaded.rules == store.rules)
store.setProfile(["keycodes": ["122":"mute", "100":"airplane", "109":"touchpad"],
    "consumerUsages": ["402":"calculator", "233":"volumeUp"], "printScreenKeycodes": [105]])
precondition(store.profileRules.count == 5 && store.profileRules.allSatisfy(\.isValid))
let firmware = KeyMappingTrigger(kind: .firmware, code: 0x101D, provider: "ThinkVPC")
precondition(store.save(trigger: firmware, output: calc))
var outputs: [KeyMappingOutput] = []
store.perform = { outputs.append($0) }
precondition(!store.handleFirmware(firmware))
store.setEnabled(true)
precondition(store.handleFirmware(firmware) && outputs == [calc])
store.prepareForSleep()
precondition(!store.handleFirmware(firmware))
store.restoreAfterWake()
precondition(store.handleFirmware(firmware) && outputs == [calc,calc])
store.setProfile(nil)
precondition(store.profileRules.isEmpty && store.rules.count == 2)
store.setEnabled(false)
precondition(!store.handleFirmware(firmware))
store.remove(f2)
precondition(store.rules.count == 1)
store.reset()
precondition(store.rules.isEmpty && KeyMappingDocument.decode(from: defaults.data(forKey: "FunctionKeyMappings")!)?.rules.isEmpty == true)
print("PASS store persistence, validation, move, profile conversion, firmware off/sleep/wake/disconnect")
'''
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            entry = directory / 'main.swift'
            entry.write_text(harness, encoding='utf-8')
            executable = directory / 'store-tests'
            store = ROOT / 'ReYogaSMCApp/Hardware/Input/FunctionKeyMappingStore.swift'
            build = subprocess.run(['swiftc', '-swift-version', '5', str(MODEL_PATH), str(ENGINE_PATH),
                                    str(store), str(entry), '-o', str(executable)], capture_output=True, text=True, timeout=60)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('PASS store persistence', run.stdout)


if __name__ == '__main__':
    unittest.main()
