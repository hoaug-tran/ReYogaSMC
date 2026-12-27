# SPDX-License-Identifier: GPL-2.0-only
"""Execute production diagnostic process limits on macOS and Linux."""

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


@unittest.skipUnless(
    shutil.which('swiftc') and sys.platform in ('darwin', 'linux'), 'Swift compiler on macOS or Linux required'
)
class DiagnosticCollectorTests(unittest.TestCase):
    def test_privileged_success_and_unprivileged_fallback(self):
        production = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift').read_text(encoding='utf-8')
        collect = function(production, 'static func collect(')
        source = r'''import Foundation
enum FixtureCollector {
    static var state = "completed"
    static var calls: [String] = []
    static let driverLogArguments = ["show"]
    static let driverLogPredicate = "fixture"
    static func collectPrivileged(to folder: URL, progress: @escaping (String) -> Void) throws -> [String: Any] {
        ["state": state, "stdout": "administrator-collection.txt"]
    }
    static func collectCrashReports(to folder: URL) throws -> [String: Any] {
        calls.append("crash-reports")
        return ["name": "crash-reports", "state": "completed"]
    }
    static func run(_ executable: String, _ arguments: [String], name: String, folder: URL) throws -> [String: Any] {
        calls.append(name)
        return ["state": "completed", "stdout": name + ".txt"]
    }
    METHOD
}
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
for state in ["completed", "command_failed", "timeout", "launch_failed"] {
    FixtureCollector.state = state; FixtureCollector.calls = []
    try FixtureCollector.collect(to: folder)
    for command in ["kernel-reyoga", "dmesg", "loaded-kexts"] {
        precondition(FixtureCollector.calls.contains(command) == (state != "completed"), "Privileged collection fallback contract changed")
    }
    precondition(FixtureCollector.calls.contains("system") && FixtureCollector.calls.contains("registry-IdeaVPC"))
    precondition(FixtureCollector.calls.contains("crash-reports"), "Crash reports must be collected with or without administrator access")
    let manifest = try PropertyListSerialization.propertyList(from: Data(contentsOf: folder.appendingPathComponent("collection-manifest.plist")), format: nil) as! [String: Any]
    let first = (manifest["commands"] as! [[String: Any]]).first!
    precondition(first["stdout"] as? String == "administrator-collection.txt")
}
'''.replace('METHOD', collect)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            (path / 'main.swift').write_text(source, encoding='utf-8')
            build = subprocess.run(
                ['swiftc', str(path / 'main.swift'), '-o', str(path / 'check')],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(path / 'check')], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_production_process_limits(self):
        source = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift').read_text(encoding='utf-8')
        source = (
            (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticRedaction.swift').read_text(encoding='utf-8') + '\n' + source
        )
        if sys.platform == 'linux':
            source = source.replace('import Darwin', 'import Glibc')
        checks = (ROOT / 'Tests/main.swift').read_text(encoding='utf-8')
        source += '\n' + function(checks, 'func require(') + '\n' + function(checks, 'func testDiagnostics()')
        # AppKit focus handling lives in AppleScriptActions.swift, outside this command-line fixture.
        source += '\nfunc returnFocusAfterAdministratorPrompt() {}\ntry testDiagnostics()\n'
        with tempfile.TemporaryDirectory() as directory:
            main = pathlib.Path(directory) / 'main.swift'
            main.write_text(source, encoding='utf-8')
            executable = pathlib.Path(directory) / 'diagnostics'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(main), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
