# SPDX-License-Identifier: GPL-2.0-only
"""Execute the package's validation, replacement and recovery against temporary directories."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'macOS CryptoKit required')
class UpdateTransactionTests(unittest.TestCase):
    def test_signing_key_creation_and_overwrite_refusal(self):
        with tempfile.TemporaryDirectory() as name:
            folder = pathlib.Path(name)
            key = folder / 'update.key'
            command = ['swift', str(ROOT / 'Scripts/sign-update.swift'), '--generate-key', str(key)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=120, umask=0)
            self.assertEqual(result.returncode, 0, result.stderr)
            original = key.read_bytes()
            self.assertEqual(len(original), 32)
            self.assertEqual(key.stat().st_mode & 0o777, 0o600)
            repeated = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertNotEqual(repeated.returncode, 0)
            self.assertEqual(key.read_bytes(), original)
            link = folder / 'linked.key'
            link.symlink_to(key)
            linked = subprocess.run([*command[:-1], str(link)], capture_output=True, text=True, timeout=120)
            self.assertNotEqual(linked.returncode, 0)
            self.assertEqual(key.read_bytes(), original)

    def test_signatures_payload_faults_restoration_and_csv(self):
        with tempfile.TemporaryDirectory() as name:
            folder = pathlib.Path(name)
            source = folder / 'main.swift'
            source.write_text(
                r'''
import Foundation
import CryptoKit
func check(_ value: Bool, _ message: String = "") { precondition(value, message) }
let manager = FileManager.default
let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? manager.removeItem(at: root) }
let entries = ["ReYogaSMC-Update/payload.json", "ReYogaSMC-Update/ReYogaSMC.app/Contents/Info.plist", "ReYogaSMC-Update/ReYogaSMC.kext/Contents/Info.plist"]
let listing = entries.map { "-rw-r--r--  2.0 unx  1 b- 1 defN 14-Dec-26 12:00 " + $0 }.joined(separator: "\n") + "\n3 files, 3 bytes uncompressed, 3 bytes compressed: 0%"
try UpdateArchive.validate(listing)
for bad in [listing.replacingOccurrences(of: "payload.json", with: "../escape"), listing.replacingOccurrences(of: "-rw-r--r--", with: "lrwxrwxrwx"), listing.replacingOccurrences(of: "3 files", with: "4 files")] {
 do { try UpdateArchive.validate(bad); fatalError("Unsafe archive accepted") } catch {}
}
let key = Curve25519.Signing.PrivateKey()
let manifest = UpdateManifest(version: "2.3.0", package: "ReYogaSMC-Update-2.3.0.zip", bytes: 50, sha256: String(repeating: "a", count: 64))
let encoded = try JSONEncoder().encode(manifest)
let signature = try key.signature(for: encoded)
check(try UpdateManifest.verified(encoded, signature: signature, publicKey: key.publicKey.rawRepresentation).version == "2.3.0")
for (data, sign, publicKey) in [(encoded + Data([0]), signature, key.publicKey.rawRepresentation),
                              (encoded, Data(repeating: 0, count: 64), key.publicKey.rawRepresentation),
                              (encoded, signature, Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)] {
    do { _ = try UpdateManifest.verified(data, signature: sign, publicKey: publicKey); fatalError("Invalid signature accepted") } catch {}
}
let bad = UpdateManifest(version: "2.3.0", package: "../bad.zip", bytes: 10, sha256: String(repeating: "a", count: 64))
let badData = try JSONEncoder().encode(bad)
do { _ = try UpdateManifest.verified(badData, signature: key.signature(for: badData), publicKey: key.publicKey.rawRepresentation); fatalError("Traversal accepted") } catch {}
enum Fault: Error { case injected }
if geteuid() != 0 {
    let restricted = root.appendingPathComponent("Restricted.app")
    let unreadable = restricted.appendingPathComponent("Contents/Private")
    try manager.createDirectory(at: unreadable, withIntermediateDirectories: true)
    try Data("public".utf8).write(to: restricted.appendingPathComponent("data"))
    try Data("private".utf8).write(to: unreadable.appendingPathComponent("data"))
    try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
    do { _ = try UpdateTransaction.digest(restricted); fatalError("Incomplete directory enumeration accepted") } catch {}
}
// A swap leaves the old item at the staged path, so the destination is never missing.
let swapWork = root.appendingPathComponent(UUID().uuidString)
let swapLive = swapWork.appendingPathComponent("Live.app"), swapStaged = swapWork.appendingPathComponent(".stage")
for (path, value) in [(swapLive, "old"), (swapStaged, "new")] {
    try manager.createDirectory(at: path, withIntermediateDirectories: true)
    try Data(value.utf8).write(to: path.appendingPathComponent("data"))
}
try UpdateTransaction.replace(swapLive, with: swapStaged, manager: manager)
check(try Data(contentsOf: swapLive.appendingPathComponent("data")) == Data("new".utf8))
if manager.fileExists(atPath: swapStaged.path) {
    check(try Data(contentsOf: swapStaged.appendingPathComponent("data")) == Data("old".utf8))
}
let swapMissing = swapWork.appendingPathComponent("Missing.app")
try UpdateTransaction.replace(swapMissing, with: swapLive, manager: manager)
check(manager.fileExists(atPath: swapMissing.path) && !manager.fileExists(atPath: swapLive.path))
for failure in ["", "staging-driver", "replacing-driver", "verified-driver", "staging-app", "replacing-app", "verified-app"] {
    let work = root.appendingPathComponent(UUID().uuidString)
    let app = work.appendingPathComponent("Incoming.app"), driver = work.appendingPathComponent("Incoming.kext")
    let installed = work.appendingPathComponent("Installed.app"), installedDriver = work.appendingPathComponent("Installed.kext")
    let state = work.appendingPathComponent("Backup")
    for (path, value) in [(app,"new-app"),(driver,"new-driver"),(installed,"old-app"),(installedDriver,"old-driver")] {
        try manager.createDirectory(at: path, withIntermediateDirectories: true)
        try Data(value.utf8).write(to: path.appendingPathComponent("data"))
    }
    var journalFixture = UpdateTransaction.State(phase: "installed", version: "2.3.0", partition: "partition", oldAppHash: "a", oldDriverHash: "b", appHash: "c", driverHash: "d", driverName: installedDriver.lastPathComponent)
    for phase in ["prepared", "staging-driver", "replacing-driver", "staging-app", "replacing-app", "restoring", "recovery-required", "installed", "restored"] {
        journalFixture.phase = phase; check(journalFixture.canRestore)
    }
    for phase in ["backing-up", "unknown", ""] { journalFixture.phase = phase; check(!journalFixture.canRestore) }
    let input = work.appendingPathComponent("state-input.json")
    try JSONEncoder().encode(journalFixture).write(to: input)
    check(try UpdateTransaction.readState(input, requireRoot: false).phase == journalFixture.phase)
    let link = work.appendingPathComponent("state-link.json")
    try manager.createSymbolicLink(at: link, withDestinationURL: input)
    do { _ = try UpdateTransaction.readState(link, requireRoot: false); fatalError("Symlink journal accepted") } catch {}
    try Data(repeating: 0x20, count: 65537).write(to: input)
    do { _ = try UpdateTransaction.readState(input, requireRoot: false); fatalError("Oversized journal accepted") } catch {}
    let oldApp = try UpdateTransaction.digest(installed), oldDriver = try UpdateTransaction.digest(installedDriver)
    let payload = UpdateTransaction.Payload(version: "2.3.0", appHash: try UpdateTransaction.digest(app), driverHash: try UpdateTransaction.digest(driver))
    do {
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "partition") { phase in
            if phase == failure { throw Fault.injected }
        }
        precondition(failure.isEmpty)
    } catch { precondition(!failure.isEmpty, "Unexpected installation failure: \(error)") }
    if failure.isEmpty {
        check(try UpdateTransaction.digest(installed) == payload.appHash)
        check(try UpdateTransaction.digest(installedDriver) == payload.driverHash)
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "partition", rollback: true)
    }
    check(try UpdateTransaction.digest(installed) == oldApp)
    check(try UpdateTransaction.digest(installedDriver) == oldDriver)
    if failure.isEmpty {
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "partition")
        do {
            try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "other", rollback: true)
            fatalError("Wrong recovery partition accepted")
        } catch {}
        let otherDriver = work.appendingPathComponent("Other.kext")
        try manager.copyItem(at: installedDriver, to: otherDriver)
        do {
            try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: otherDriver, stateFolder: state, partition: "partition", rollback: true)
            fatalError("Recovery accepted a different driver entry on the same partition")
        } catch {}
        check(try UpdateTransaction.digest(otherDriver) == payload.driverHash)
        var journal = try JSONDecoder().decode(UpdateTransaction.State.self, from: Data(contentsOf: state.appendingPathComponent("state.json")))
        journal.phase = "replacing-driver"
        try JSONEncoder().encode(journal).write(to: state.appendingPathComponent("state.json"))
        try manager.removeItem(at: installedDriver)
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "partition", rollback: true)
        check(try UpdateTransaction.digest(installed) == oldApp)
        check(try UpdateTransaction.digest(installedDriver) == oldDriver)
        try Data("corrupt".utf8).write(to: state.appendingPathComponent("Previous.kext/data"))
        do {
            try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "partition", rollback: true)
            fatalError("Corrupted backup accepted")
        } catch {}
        check(try UpdateTransaction.digest(installed) == oldApp)
        check(try UpdateTransaction.digest(installedDriver) == oldDriver)
        // The app reads the journal as the user, so it stays readable whatever the installer umask is.
        let mode = try manager.attributesOfItem(atPath: state.appendingPathComponent("state.json").path)[.posixPermissions]
        check((mode as? NSNumber)?.intValue == 0o644)
        // A settled journal does not block a later update after a manual change or on another partition.
        try Data("manual-app".utf8).write(to: installed.appendingPathComponent("data"))
        let manualApp = try UpdateTransaction.digest(installed)
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "other")
        check(try UpdateTransaction.digest(installed) == payload.appHash)
        try UpdateTransaction.apply(payload: payload, app: app, driver: driver, installedApp: installed, installedDriver: installedDriver, stateFolder: state, partition: "other", rollback: true)
        check(try UpdateTransaction.digest(installed) == manualApp)
    }
    try manager.createSymbolicLink(at: app.appendingPathComponent("escape"), withDestinationURL: root)
    do { _ = try UpdateTransaction.digest(app); fatalError("Symlink accepted") } catch {}
}
// A refused or failed update keeps the previous backup, and a restore checks both bundles before it changes either.
do {
    let work = root.appendingPathComponent(UUID().uuidString)
    func bundle(_ name: String, _ value: String) throws -> URL {
        let path = work.appendingPathComponent(name)
        try manager.createDirectory(at: path, withIntermediateDirectories: true)
        try Data(value.utf8).write(to: path.appendingPathComponent("data"))
        return path
    }
    let live = try bundle("Installed.app", "a-app"), liveDriver = try bundle("Installed.kext", "a-driver")
    let newB = try bundle("B.app", "b-app"), driverB = try bundle("B.kext", "b-driver")
    let newC = try bundle("C.app", "c-app"), driverC = try bundle("C.kext", "c-driver")
    let state = work.appendingPathComponent("Backup"), journal = state.appendingPathComponent("state.json")
    func install(_ app: URL, _ driver: URL, free: Int64 = .max, fault: String = "", rollback: Bool = false) throws {
        try UpdateTransaction.apply(
            payload: .init(version: "2.3.0", appHash: try UpdateTransaction.digest(app), driverHash: try UpdateTransaction.digest(driver)),
            app: app, driver: driver, installedApp: live, installedDriver: liveDriver, stateFolder: state,
            partition: "partition", rollback: rollback,
            checkpoint: { phase in if phase == fault { throw Fault.injected } }, available: { _ in free }
        )
    }
    func same(_ first: URL, _ second: URL) throws -> Bool {
        try UpdateTransaction.digest(first) == UpdateTransaction.digest(second)
    }
    let original = try bundle("A.app", "a-app"), originalDriver = try bundle("A.kext", "a-driver")
    try install(newB, driverB)
    let entries = try manager.contentsOfDirectory(atPath: work.path).sorted()
    let faults: [(Int64, String)] = [
        (0, ""), (.max, "staging-driver"), (.max, "staging-app"), (.max, "replacing-driver"),
        (.max, "verified-driver"), (.max, "replacing-app"), (.max, "verified-app")
    ]
    for (free, fault) in faults {
        var failed = false
        do { try install(newC, driverC, free: free, fault: fault) } catch { failed = true }
        check(failed, "Update accepted: \(fault)")
        check(try same(live, newB) && same(liveDriver, driverB), "Installed pair changed: \(fault)")
        check(try UpdateTransaction.readState(journal, requireRoot: false).phase == "installed")
        check(try same(state.appendingPathComponent("Previous.app"), original), "Previous backup lost: \(fault)")
        check(try same(state.appendingPathComponent("Previous.kext"), originalDriver))
        check(try manager.contentsOfDirectory(atPath: work.path).sorted() == entries, "Files left behind: \(fault)")
    }
    try install(newC, driverC)
    check(try same(live, newC) && same(liveDriver, driverC) && same(state.appendingPathComponent("Previous.app"), newB))
    let history = work.appendingPathComponent("History")
    check(try manager.contentsOfDirectory(atPath: history.path).count == 1)
    try Data("manual".utf8).write(to: live.appendingPathComponent("data"))
    do { try install(newC, driverC, rollback: true); fatalError("Restore replaced an unknown app") } catch {}
    check(try same(liveDriver, driverC))
    check(try UpdateTransaction.readState(journal, requireRoot: false).phase == "installed")
    try Data("c-app".utf8).write(to: live.appendingPathComponent("data"))
    try install(newC, driverC, rollback: true)
    check(try same(live, newB) && same(liveDriver, driverB))
    // Older installers left this phase with an incomplete backup when they stopped while copying.
    let partial = UpdateTransaction.State(phase: "backing-up", version: "2.3.0", partition: "partition",
        oldAppHash: try UpdateTransaction.digest(live), oldDriverHash: try UpdateTransaction.digest(liveDriver),
        appHash: "c", driverHash: "d", driverName: liveDriver.lastPathComponent)
    try JSONEncoder().encode(partial).write(to: journal)
    try manager.removeItem(at: state.appendingPathComponent("Previous.kext"))
    do { try install(newC, driverC, rollback: true); fatalError("Incomplete backup restored") } catch {}
    check(try same(live, newB) && same(liveDriver, driverB))
    try install(newC, driverC)
    check(try same(live, newC) && same(state.appendingPathComponent("Previous.kext"), driverB))
    check(try manager.contentsOfDirectory(atPath: history.path).count == 1)
}
// Free space: needs on one volume add up, the margin applies, and a short volume fails before any change.
let spaceFolder = root.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: spaceFolder, withIntermediateDirectories: true)
try Data(repeating: 1, count: 5000).write(to: spaceFolder.appendingPathComponent("data"))
check(try UpdateTransaction.allocatedBytes(spaceFolder) >= 5000)
check(try UpdateTransaction.availableBytes(root) > 0)
let margin = UpdateTransaction.freeSpaceMarginBytes
try UpdateTransaction.requireFreeSpace([(root, 10), (spaceFolder, 20)]) { _ in margin + 30 }
for available in [margin + 29, 0] {
    do {
        try UpdateTransaction.requireFreeSpace([(root, 10), (spaceFolder, 20)]) { _ in available }
        fatalError("Short volume accepted")
    } catch {
        check(error.localizedDescription.contains("No files were changed"))
    }
}
let listingBytes = try UpdateArchive.validate(listing)
check(listingBytes == 3)
let sample = SystemSample(id: 1, cpuPercent: nil, logicalCPUPercent: [], memory: nil, networks: [], disks: [], volumes: [],
    thermal: [ThermalReading(id: "=SUM(A1)", name: "x", source: "quoted,\"source", value: 42, unit: "°C")], profile: 2, errors: [], physicalCores: nil, continuity: 1)
let csv = String(decoding: try SystemMetricsCSV.data([sample]), as: UTF8.self)
precondition(csv.contains("'=SUM(A1)") && csv.contains("quoted,\"\"source"))
do { _ = try SystemMetricsCSV.data(Array(repeating: sample, count: 301)); fatalError("Unbounded recording") } catch {}
print("PASS signed manifests, traversal, every replacement boundary, Auto rollback, explicit rollback, symlinks and bounded CSV")
''',
                encoding='utf-8',
            )
            files = [
                'Preferences/Services/UpdateArchive.swift',
                'Preferences/Services/UpdateTransaction.swift',
                'Preferences/Services/UpdateManifest.swift',
                'Diagnostics/SystemMetricsCSV.swift',
                'Hardware/Sensors/SystemMetrics.swift',
                'Shared/LocalizedKey.swift',
                'Shared/SupportError.swift',
            ]
            executable = folder / 'test'
            built = subprocess.run(
                [
                    'swiftc',
                    '-swift-version',
                    '5',
                    *[str(ROOT / 'ReYogaSMCApp' / file) for file in files],
                    str(source),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
