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
        methods = '\n'.join(function(source, signature) for signature in
                            ('private func beginOperation(', 'func cancel(', 'private func finish(', 'func restore(', 'func mount('))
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
func localizedMessage(_ source: String) -> String { source }
final class Coordinator {
    struct Partition { let device: String, uuid: String }
    var busy = false, handedToInstaller = false, canCancel = true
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
            build = subprocess.run(['swiftc', '-swift-version', '5', str(ROOT / 'ReYogaSMCApp/Shared/OperationCancellation.swift'),
                                    str(path / 'main.swift'), '-o', str(executable)], capture_output=True, text=True, timeout=90)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
