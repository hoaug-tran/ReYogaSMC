# SPDX-License-Identifier: GPL-2.0-only
"""Production export state, bounded log reads and optional sensor replay."""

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


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class ExperienceSupportTests(unittest.TestCase):
    def test_diagnostic_archive_filename(self):
        production = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticLog.swift').read_text(encoding='utf-8')
        method = (
            function(production, 'private enum Limits') + '\n' + function(production, 'static func archiveFilename(')
        )
        self.run_swift('import Foundation\nenum Diagnostics {\n' + method + '\n}\n' + r'''
precondition(Diagnostics.archiveFilename(version: "2.2.2-beta.4", model: "ThinkPad X1 Tablet Gen 3") ==
    "ReYoga-2.2.2-beta.4-diagnostics-ThinkPad-X1-Tablet-Gen-3.zip")
precondition(Diagnostics.archiveFilename(version: "2.2.2", model: "ThinkPad T14 Gen 1 (Intel)") ==
    "ReYoga-2.2.2-diagnostics-ThinkPad-T14-Gen-1-Intel.zip")
precondition(Diagnostics.archiveFilename(version: nil, model: " /\\:\n.. ") ==
    "ReYoga-unknown-version-diagnostics-unknown-model.zip")
let bounded = Diagnostics.archiveFilename(version: String(repeating: "v", count: 1000),
    model: String(repeating: "m", count: 1000))
precondition(bounded.utf8.count < 200)
precondition(!Diagnostics.archiveFilename(version: "../beta/3", model: "../T14:Intel").contains("/"))
''')

    def run_swift(self, source):
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            main = directory / 'main.swift'
            main.write_text(source, encoding='utf-8')
            executable = directory / 'checks'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(main), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_export_progress_identity_and_terminal_result(self):
        source = (ROOT / 'ReYogaSMCApp/Diagnostics/ExportActivity.swift').read_text(encoding='utf-8')
        if sys.platform != 'darwin':
            source = source.replace(
                'import Combine',
                'protocol ObservableObject {}\n@propertyWrapper struct Published<Value> { var wrappedValue: Value }',
            )
        self.run_swift(source + r'''
func drain() {
    var done = false
    DispatchQueue.main.async { done = true }
    let deadline = Date().addingTimeInterval(2)
    while !done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(done)
}
let activity = ExportActivity()
let first = activity.begin("collecting")!
precondition(activity.running && activity.startedAt != nil && activity.output == nil)
precondition(activity.begin("duplicate") == nil && activity.status == "collecting")
let progress = activity.progress(for: first)
DispatchQueue.global().sync { progress("packaging") }
drain()
precondition(activity.status == "packaging")
let output = URL(fileURLWithPath: "/fixture.zip")
activity.finish(.success(output), identifier: first)
progress("obsolete")
drain()
precondition(!activity.running && activity.output == output && activity.status == "Export saved")
let second = activity.begin("next")!
activity.finish(.success(output), identifier: first)
progress("stale")
drain()
precondition(activity.running && activity.output == nil && activity.status == "next")
activity.finish(.failure(NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "disk full"])), identifier: second)
precondition(!activity.running && activity.output == nil && activity.status == "disk full")
''')

    def test_recent_log_limits_utf8_rotation_and_partial_record(self):
        source = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticLog.swift').read_text(encoding='utf-8')
        method = function(source, 'private enum Limits') + '\n' + function(source, 'static func readRecentLog(')
        self.run_swift('import Foundation\nenum Log {\n' + method + '\n}\n' + r'''
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let file = folder.appendingPathComponent("events.jsonl")
try Data().write(to: file)
let empty = try Log.readRecentLog(file)
precondition(empty.isEmpty)
let lines = (0..<2000).map { "\($0) tiếng Việt " + String(repeating: "x", count: 70) }
try Data((lines.joined(separator: "\n") + "\npartial").utf8).write(to: file)
let text = try Log.readRecentLog(file)
precondition(text.utf8.count <= 65536 && text.split(separator: "\n").count == 100)
precondition(text.hasPrefix(lines[1900]) && text.hasSuffix(lines[1999]))
precondition(!text.contains("partial") && !text.contains("�"))
try Data("new session\n".utf8).write(to: file)
let rotated = try Log.readRecentLog(file)
precondition(rotated == "new session")
try Data(String(repeating: "x", count: 100_000).utf8).write(to: file)
let partial = try Log.readRecentLog(file)
precondition(partial.isEmpty)
try Data([0xff, 0xfe, 0x0a]).write(to: file)
do { _ = try Log.readRecentLog(file); fatalError("invalid UTF-8 hidden") } catch {}
try FileManager.default.removeItem(at: file)
do { _ = try Log.readRecentLog(file); fatalError("missing file error hidden") } catch {}
''')

    def test_additional_sensors_encoding_cache_and_invalidation(self):
        source = (ROOT / 'ReYogaSMCApp/Hardware/Sensors/SMCTemperatureReader.swift').read_text(encoding='utf-8')
        methods = '\n'.join(
            function(source, name)
            for name in (
                'struct AdditionalReading',
                'static func decodeTemperature(',
                'func additionalTemperatures(',
                'func invalidateAdditionalTemperatures(',
            )
        )
        self.run_swift('import Foundation\nfinal class Reader {\n' + methods + r'''
    var connection = 1
    var additionalKeys = AdditionalReading.labels.keys.sorted()
    var additionalReadings: [AdditionalReading] = []
    var storageReadings: [AdditionalReading] = []
    var storageSampleTime: TimeInterval = -.infinity
    var additionalSampleTime: TimeInterval = -.infinity
    var reads = 0
    var values: [String: (String, [UInt8])] = ["TM0P": ("sp78", [45, 128]), "TM0D": ("fpe2", [42, 0]),
                                              "TH0a": ("sp78", [0, 0]), "TH0b": ("sp78", [255, 255])]
    func read(_ key: String) throws -> (String, [UInt8]) {
        reads += 1
        guard let value = values[key] else { throw CocoaError(.fileReadUnknown) }
        return value
    }
}
precondition(Reader.decodeTemperature(type: "flt ", bytes: [0, 0, 42, 66]) == 42.5)
precondition(Reader.decodeTemperature(type: "flt ", bytes: [0, 0, 128, 127]) == nil)
precondition(Reader.decodeTemperature(type: "flt ", bytes: [0, 0, 192, 127]) == nil)
precondition(Reader.decodeTemperature(type: "flt ", bytes: [0, 0]) == nil)
let reader = Reader()
let first = reader.additionalTemperatures(now: 0)
precondition(first.count == 1 && first[0].key == "TM0P" && first[0].celsius == 45.5 && reader.reads == 6)
precondition(reader.additionalTemperatures(now: 4.99) == first && reader.reads == 6)
reader.values["TM0P"] = ("sp78", [48, 0])
precondition(reader.additionalTemperatures(now: 5).first!.celsius == 48 && reader.reads == 12)
reader.values = [:]
precondition(reader.additionalTemperatures(now: 10).isEmpty && reader.reads == 18)
reader.values["TH0a"] = ("sp78", [52, 0])
reader.invalidateAdditionalTemperatures()
precondition(reader.additionalTemperatures(now: 10.1).first!.key == "TH0a" && reader.reads == 24)
reader.values["TA0P"] = ("sp78", [35, 128])
reader.values["TPCD"] = ("sp78", [48, 0])
reader.invalidateAdditionalTemperatures()
let expanded = reader.additionalTemperatures(now: 10.2)
precondition(expanded.first { $0.key == "TA0P" }?.celsius == 35.5 && expanded.first { $0.key == "TPCD" }?.celsius == 48)
precondition(reader.reads == 30)
reader.connection = 0
precondition(reader.additionalTemperatures(now: 20).isEmpty && reader.reads == 30)
precondition(Set(Reader.AdditionalReading.labels.keys) == Set(["TM0P", "TM0D", "TH0a", "TH0b", "TA0P", "TPCD"]))
''')

    def test_logging_continues_while_export_collection_is_blocked(self):
        source = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticLog.swift').read_text(encoding='utf-8')
        if sys.platform != 'darwin':
            source = source.replace(
                'import os.log',
                '''
struct OSLog {
    enum LogType { case info, error }
    init(subsystem: String, category: String) {}
}
func os_log(_ message: String, log: OSLog, type: OSLog.LogType, _ args: CVarArg...) {}
''',
            )
        redaction = function(
            (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticRedaction.swift').read_text(encoding='utf-8'),
            'struct DiagnosticRedaction',
        )
        self.run_swift(source + '\n' + redaction + r'''
func localizedMessage(_ value: String) -> String { value }
enum SupportError: Error { case message(String) }
enum DiagnosticSnapshot {
    static let transientExports: Set<String> = []
    static func value(_ value: Any) -> Any { value }
}
enum DiagnosticCollector {
    static let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    static func collect(to folder: URL, progress: (String) -> Void) throws {
        progress("collecting fixture")
        entered.signal()
        precondition(resume.wait(timeout: .now() + 5) == .success)
    }
    static func run(_ executable: String, _ arguments: [String], name: String, folder: URL,
                    timeout: TimeInterval, maximumBytes: Int = 1024) throws -> [String: Any] {
        if name == "package" { try Data("fixture archive".utf8).write(to: URL(fileURLWithPath: arguments.last!)) }
        return ["state": "completed", "exitStatus": 0]
    }
}
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: folder) }
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let logger = ReYogaDiagnostics(directory: folder.appendingPathComponent("logs"))
let output = folder.appendingPathComponent("report.zip")
var exported = false
logger.export(["fixture": true], to: output) { result in
    precondition((try? result.get()) == output)
    exported = true
}
precondition(DiagnosticCollector.entered.wait(timeout: .now() + 2) == .success)
logger.record("during_export", ["value": 42])
var recent: String?
logger.recentLog { recent = try? $0.get() }
let deadline = Date().addingTimeInterval(2)
while recent == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
precondition(recent?.contains("during_export") == true && !exported, "Export blocked the live log writer")
DiagnosticCollector.resume.signal()
let finish = Date().addingTimeInterval(2)
while !exported && Date() < finish { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
precondition(exported)
''')
