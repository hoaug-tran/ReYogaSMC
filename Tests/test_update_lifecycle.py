# SPDX-License-Identifier: GPL-2.0-only
"""Exercise cancellation and privileged handoff without executing system commands."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class UpdateLifecycleTests(unittest.TestCase):
    def test_cancelled_work_and_privileged_handoff(self):
        source = (ROOT / 'ReYogaSMCApp/Preferences/Services/UpdateCoordinator.swift').read_text(encoding='utf-8')
        methods = '\n'.join(
            function(source, signature)
            for signature in (
                'private func beginOperation(',
                'func cancel(',
                'private func finish(',
                'func restore(',
                'func mount(',
                'static func handoffScript(',
            )
        )
        methods = methods.replace('FileManager.default.attributesOfItem(atPath:', 'Fixture.attributes(atPath:')
        methods = methods.replace('Process()', 'FixtureProcess()')
        fixture = r'''import Foundation
import Dispatch
final class FixtureProcess {
    static var launches = 0
    var executableURL: URL?, arguments: [String]?, standardOutput: Any?, standardError: Any?
    func run() throws { Self.launches += 1 }
}
enum Fixture {
    static let uuid = "61431DEE-F5AB-4CD9-85D8-9D07468152D4"
    static func attributes(atPath path: String) throws -> [FileAttributeKey: Any] {
        [.type: path.hasSuffix("RecoveryInstaller") ? FileAttributeType.typeRegular : .typeDirectory,
         .ownerAccountID: NSNumber(value: 0), .posixPermissions: NSNumber(value: 0o755)]
    }
}
enum NSApp { static var terminations = 0; static func terminate(_ value: Any?) { terminations += 1 } }
enum SupportError: Error { case message(String) }
func localizedMessage(_ source: String, _ arguments: String...) -> String { source }
func returnFocusAfterAdministratorPrompt() {}
final class Coordinator {
    struct Partition { let device: String, uuid: String }
    enum Policy { static let installedApp = "/Applications/ReYogaSMC.app" }
    var busy = false, handedToInstaller = false, canCancel = true, canResume = false
    var transfer: Int?, resumeData: Data?
    var releases = 0
    func releaseTransfer() { releases += 1; task = nil; session = nil; transfer = nil }
    static func describe(_ error: Error) -> String { String(describing: error) }
    var generation: UInt64 = 0
    var cancellation: OperationCancellation?
    var task: URLSessionTask?, session: URLSession?
    var package: URL?, preparedVersion = "", status = ""
    let queue = DispatchQueue(label: "update-lifecycle")
    func removeStage() {}
    func diskInfo(_ device: String) throws -> [String: Any] {
        ["DiskUUID": Fixture.uuid, "Content": "EFI", "MountPoint": "/fixture"]
    }
    func command(_ path: String, _ arguments: [String]) throws -> Data { Data() }
    METHODS
}
func drain() {
    var done = false
    DispatchQueue.main.async { done = true }
    let deadline = Date().addingTimeInterval(2)
    while !done && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: deadline) }
    precondition(done)
}
let partition = Coordinator.Partition(device: "disk1s1", uuid: Fixture.uuid)
let queued = Coordinator()
queued.queue.suspend()
queued.restore(partition)
queued.cancel()
queued.queue.resume(); queued.queue.sync {}; drain()
precondition(!queued.busy && queued.status == "Update cancelled" && FixtureProcess.launches == 0)
precondition(queued.releases == 1 && queued.resumeData == nil && !queued.canResume, "Cancel kept the transfer")
let script = Coordinator.handoffScript("echo 'a\"b'", success: "Done")
precondition(script.contains("with administrator privileges") && script.contains("is not -128"))
precondition(script.hasSuffix("do shell script \"/usr/bin/open /Applications/ReYogaSMC.app\""), "App not reopened")
let prepared = Coordinator()
prepared.restore(partition)
prepared.queue.sync {}
prepared.cancel(); drain()
precondition(FixtureProcess.launches == 0 && NSApp.terminations == 0, "Cancelled recovery launched a privileged process")
let active = Coordinator()
active.restore(partition)
active.queue.sync {}; drain()
precondition(FixtureProcess.launches == 1 && NSApp.terminations == 1 && active.handedToInstaller && !active.canCancel)
active.cancel()
precondition(active.handedToInstaller && FixtureProcess.launches == 1)
let mounting = Coordinator()
mounting.mount(partition)
mounting.cancel()
precondition(mounting.busy && !mounting.canCancel, "Mount authorization falsely reported cancellation")
mounting.queue.sync {}; drain()
precondition(!mounting.busy && mounting.canCancel && mounting.status.hasPrefix("Selected EFI mounted"))
let cancellation = OperationCancellation()
DispatchQueue.concurrentPerform(iterations: 1000) { _ in _ = cancellation.isCancelled }
cancellation.cancel()
DispatchQueue.concurrentPerform(iterations: 1000) { _ in precondition(cancellation.isCancelled) }
do { try cancellation.check(); fatalError("Cancellation ignored") } catch {}
print("PASS queued cancellation, stale handoff, administrator boundary and synchronized cancellation")
'''.replace('METHODS', methods)
        if sys.platform != 'darwin':
            fixture = fixture.replace('import Dispatch', 'import Dispatch\nimport FoundationNetworking')
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            (path / 'main.swift').write_text(fixture, encoding='utf-8')
            executable = path / 'lifecycle'
            build = subprocess.run(
                [
                    'swiftc',
                    '-swift-version',
                    '5',
                    str(ROOT / 'ReYogaSMCApp/Shared/OperationCancellation.swift'),
                    str(path / 'main.swift'),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=90,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_installer_target_releases_untransferred_mount_on_failure(self):
        source = (ROOT / 'ReYogaSMCUpdateInstaller/main.swift').read_text(encoding='utf-8')
        production = function(source, 'func target(')
        fixture = r'''import Foundation

enum FixtureError: Error, Equatable { case verification, cleanup, mount, directory, validation(String) }
let manager = FileManager.default
let stateRoot = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: stateRoot, withIntermediateDirectories: false)
defer { try? manager.removeItem(at: stateRoot) }
let device = "disk7s1", uuid = "61431DEE-F5AB-4CD9-85D8-9D07468152D4"
let mount = stateRoot.appendingPathComponent("EFI-" + uuid)
var scenario = ""
var queries = 0
var calls: [[String]] = []
func fail(_ message: String) throws -> Never { throw FixtureError.validation(message) }
func protectedDirectory(_ directory: URL) throws {
    if scenario == "directory" { throw FixtureError.directory }
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
}
func run(_ path: String, _ arguments: [String]) throws -> Data {
    precondition(path == "/usr/sbin/diskutil")
    calls.append(arguments)
    if arguments.first == "mount", scenario == "mount" { throw FixtureError.mount }
    if arguments.first == "unmount", scenario == "cleanup" { throw FixtureError.cleanup }
    return Data()
}
func plist(_ path: String, _ arguments: [String]) throws -> [String: Any] {
    precondition(path == "/usr/sbin/diskutil" && arguments == ["info", "-plist", device])
    queries += 1
    if queries == 1 {
        var info: [String: Any] = ["DeviceIdentifier": device, "DiskUUID": uuid, "Content": "EFI", "Writable": true]
        if scenario == "existing" { info["MountPoint"] = "/old" }
        return info
    }
    if scenario == "verification" || scenario == "cleanup" { throw FixtureError.verification }
    return ["DiskUUID": scenario == "uuid" ? UUID().uuidString : uuid,
            "MountPoint": scenario == "path" ? "/foreign" : mount.path]
}
PRODUCTION_TARGET

for item in ["success", "existing", "verification", "cleanup", "uuid", "path", "mount", "directory"] {
    scenario = item; queries = 0; calls = []
    do {
        let result = try target(device, uuid: uuid)
        precondition(item == "success" || item == "existing")
        precondition(result == mount.appendingPathComponent("EFI/OC"))
        precondition(calls.filter { $0.first == "unmount" } == (item == "existing" ? [["unmount", device]] : []))
    } catch {
        let expected: FixtureError
        switch item {
        case "mount": expected = .mount
        case "directory": expected = .directory
        case "uuid", "path": expected = .validation("The EFI partition could not be confirmed.")
        default: expected = .verification
        }
        precondition(error as? FixtureError == expected)
        let unmounts = calls.filter { $0.first == "unmount" }
        precondition(unmounts == (item == "mount" || item == "directory" ? [] : [["unmount", mount.path]]))
    }
}
scenario = "success"; queries = 0; calls = []
do { _ = try target("disk7", uuid: uuid); preconditionFailure("Whole disk accepted") }
catch { precondition(queries == 0 && calls.isEmpty) }
do { _ = try target(device, uuid: "invalid"); preconditionFailure("Invalid UUID accepted") }
catch { precondition(queries == 0 && calls.isEmpty) }
print("PASS installer mount ownership and original errors")
'''
        fixture = fixture.replace('PRODUCTION_TARGET', production)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            main = path / 'main.swift'
            executable = path / 'installer-target'
            main.write_text(fixture, encoding='utf-8')
            build = subprocess.run(
                ['swiftc', str(main), '-o', str(executable)], capture_output=True, text=True, timeout=60
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def run_swift(self, source):
        with tempfile.TemporaryDirectory() as directory:
            main = pathlib.Path(directory) / 'main.swift'
            executable = pathlib.Path(directory) / 'fixture'
            main.write_text(source, encoding='utf-8')
            build = subprocess.run(
                ['swiftc', str(main), '-o', str(executable)], capture_output=True, text=True, timeout=60
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_restart_notice_follows_the_loaded_driver_release(self):
        source = (ROOT / 'ReYogaSMCApp/Preferences/Services/UpdateCoordinator.swift').read_text(encoding='utf-8')
        self.run_swift(
            'enum Fixture {\n' + function(source, 'static func pendingRestart(') + r'''
}
precondition(Fixture.pendingRestart(installed: "2.2.4", app: "2.2.4", driver: "2.2.4") == nil)
precondition(Fixture.pendingRestart(installed: "2.2.4", app: "2.2.4", driver: "2.2.3") == "2.2.4")
precondition(Fixture.pendingRestart(installed: "2.2.4", app: "2.2.4", driver: "2.2.4-beta.1") == "2.2.4")
precondition(Fixture.pendingRestart(installed: "2.2.4", app: "2.2.4", driver: "") == "2.2.4")
precondition(Fixture.pendingRestart(installed: nil, app: "2.2.4", driver: "2.2.3") == nil)
// The app and driver were replaced by hand after the recorded update.
precondition(Fixture.pendingRestart(installed: "2.2.3", app: "2.2.4-beta.1", driver: "2.2.4-beta.1") == nil)
'''
        )

    def test_recovery_tool_survives_a_failed_replacement(self):
        source = (ROOT / 'ReYogaSMCUpdateInstaller/main.swift').read_text(encoding='utf-8')
        production = function(source, 'func installRecoveryTool(').replace(', .ownerAccountID: 0', '')
        self.run_swift(
            r'''import Foundation
struct Failure: Error {}
func fail(_ message: String) throws -> Never { throw Failure() }
let manager = FileManager.default
let stateRoot = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: stateRoot, withIntermediateDirectories: false)
defer { try? manager.removeItem(at: stateRoot) }
let recovery = stateRoot.appendingPathComponent("RecoveryInstaller"), helper = stateRoot.appendingPathComponent("helper")
func tool() throws -> String { String(decoding: try Data(contentsOf: recovery), as: UTF8.self) }
for version in ["first", "second"] {
    try Data(version.utf8).write(to: helper)
    try installRecoveryTool(helper)
    let value = try tool()
    precondition(value == version)
}
do { try installRecoveryTool(stateRoot.appendingPathComponent("missing")); preconditionFailure("Missing helper accepted") }
catch {}
let kept = try tool(), entries = try manager.contentsOfDirectory(atPath: stateRoot.path).sorted()
precondition(kept == "second" && entries == ["RecoveryInstaller", "helper"])
''' + production
        )

    def test_installer_replaces_a_pre_release_with_its_stable_release_only(self):
        source = (ROOT / 'ReYogaSMCUpdateInstaller/main.swift').read_text(encoding='utf-8')
        fixture = 'import Foundation\n' + function(source, 'func packageReplaces(') + r'''
func replaces(_ version: String, _ tag: String, over installed: String, _ installedTag: String) -> Bool {
    packageReplaces(version: version, prerelease: tag, installedVersion: installed, installedPrerelease: installedTag)
}
precondition(replaces("2.2.3", "", over: "2.2.2", ""))
precondition(replaces("2.2.10", "", over: "2.2.9", ""))
precondition(replaces("2.2.3", "", over: "2.2.3", "beta.2"))
precondition(!replaces("2.2.3", "", over: "2.2.3", ""))
precondition(!replaces("2.2.3", "beta.3", over: "2.2.3", "beta.2"))
precondition(!replaces("2.2.3", "beta.1", over: "2.2.3", ""))
precondition(!replaces("2.2.2", "", over: "2.2.3", "beta.1"))
print("PASS installer version order")
'''
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            main = path / 'main.swift'
            executable = path / 'installer-version'
            main.write_text(fixture, encoding='utf-8')
            build = subprocess.run(
                ['swiftc', str(main), '-o', str(executable)], capture_output=True, text=True, timeout=60
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
