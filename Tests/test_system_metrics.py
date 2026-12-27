# SPDX-License-Identifier: GPL-2.0-only
"""Exercise the production counter model and native system adapters."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
try:
    from .source_tools import function
except ImportError:
    from source_tools import function


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class SystemMetricsTests(unittest.TestCase):
    def build_and_run(self, files, main):
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            source = directory / 'main.swift'
            source.write_text(main, encoding='utf-8')
            executable = directory / 'checks'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', *[str(ROOT / f) for f in files], str(source), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_counter_boundaries_and_history(self):
        self.build_and_run(
            ['ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift'],
            (ROOT / 'Tests/system_metrics.swift').read_text(encoding='utf-8'),
        )

    def test_overall_cpu_uses_host_counters(self):
        self.build_and_run(
            ['ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift'],
            r'''
import Foundation
func sample(_ time: Double, user: UInt32, idle: UInt32) -> SystemCounters {
    var value = SystemCounters(uptime: time, cpu: [CPUTicks(user: 0, system: 0, nice: 0, idle: idle)],
        memory: nil, networks: [], disks: [], volumes: [], errors: [])
    value.overallCPU = CPUTicks(user: user, system: 0, nice: 0, idle: idle)
    return value
}
var history = SystemMetricsHistory()
history.append(sample(1, user: 0, idle: 0), thermal: [], profile: nil)
history.append(sample(2, user: 40, idle: 60), thermal: [], profile: nil)
precondition(history.samples.last?.cpuPercent == 40, "Overall load ignored host CPU counters")
precondition(history.samples.last?.logicalCPUPercent == [0], "Overall counters changed a logical processor reading")
''',
        )

    def test_numeric_metric_formatting(self):
        source = (ROOT / 'ReYogaSMCApp/Views/Components/MetricHistoryChart.swift').read_text(encoding='utf-8')
        formatting = function(source, 'enum MetricFormat')
        self.build_and_run(
            ['ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift'],
            '''import Foundation
enum Message { case commonUnavailable }
func loc(_ key: Message) -> String { "Unavailable" }
func localizedMessage(_ source: String, _ value: String) -> String { String(format: source, value) }
'''
            + formatting
            + r'''
precondition(MetricFormat.bytes(0).first == "0", "Byte count spelled out zero")
precondition(MetricFormat.rate(0).first == "0", "Transfer rate spelled out zero")
precondition(MetricFormat.rate(0.1).first == "0", "Sub-byte rate spelled out zero")
precondition(MetricFormat.rate(nil) == "Unavailable", "Missing reading became zero")
''',
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS file inspection required')
    def test_opencore_inspection_is_bounded_and_read_only(self):
        self.build_and_run(
            ['ReYogaSMCApp/Preferences/Services/EFIInstallation.swift'],
            r'''
import Foundation
enum SupportError: Error { case message(String) }
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let config = folder.appendingPathComponent("config.plist")
let metadata = folder.appendingPathComponent("Kexts/Custom.kext/Contents/Custom.plist")
try FileManager.default.createDirectory(at: metadata.deletingLastPathComponent(), withIntermediateDirectories: true)
let bundleID = "org.example.driver"
let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID, "CFBundleVersion": "2.2.2"], format: .xml, options: 0)
try plist.write(to: metadata)
let entry: [String: Any] = ["BundlePath": "Custom.kext", "PlistPath": "Contents/Custom.plist", "Enabled": true,
                           "Arch": "x86_64", "MinKernel": "20.0.0", "MaxKernel": ""]
func save(_ entries: [[String: Any]]) throws {
    let object: [String: Any] = ["Kernel": ["Add": entries], "Misc": ["Security": ["Vault": "Optional"]]]
    try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0).write(to: config)
}
try save([entry])
let before = try Data(contentsOf: config)
let result = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID)
precondition(result.drivers.count == 1 && result.drivers[0].version == "2.2.2" && result.drivers[0].enabled)
precondition(result.drivers[0].architecture == "x86_64" && result.vaultMode == "Optional" && !result.vaultFilesPresent)
let after = try Data(contentsOf: config)
precondition(after == before)
try Data("vault fixture".utf8).write(to: folder.appendingPathComponent("vault.plist"))
let vaulted = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID)
precondition(vaulted.vaultFilesPresent)
for path in ["../Custom.kext", "/Custom.kext", "Custom.kext/../Other.kext", "Custom.kext//Other", "C:Custom.kext"] {
    var bad = entry; bad["BundlePath"] = path
    try save([bad])
    do { _ = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID); fatalError("Traversal accepted") } catch {}
}
try save([entry, entry])
do { _ = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID); fatalError("Duplicate entry accepted") } catch {}
var numeric = entry; numeric["Enabled"] = 1
try save([numeric])
do { _ = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID); fatalError("Numeric Boolean accepted") } catch {}
try save([entry])
try FileManager.default.removeItem(at: metadata)
try FileManager.default.createSymbolicLink(at: metadata, withDestinationURL: config)
do { _ = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID); fatalError("Symlink metadata accepted") } catch {}
try Data(repeating: 0x20, count: 1024 * 1024 + 1).write(to: config)
do { _ = try EFIInstallation.inspect(configuration: config, bundleIdentifier: bundleID); fatalError("Oversized config accepted") } catch {}
print("PASS custom plist path, Optional Vault detection, traversal, duplicates, types, symlinks and input bounds")
''',
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS system counters required')
    def test_native_readers_and_monitor_lifecycle(self):
        self.build_and_run(
            [
                'ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift',
                'ReYogaSMCApp/Hardware/Sensors/SystemMetricsReader.swift',
                'ReYogaSMCApp/Diagnostics/SystemMetricsCSV.swift',
                'ReYogaSMCApp/Shared/SupportError.swift',
                'ReYogaSMCApp/Shared/LocalizedKey.swift',
                'ReYogaSMCApp/Application/SystemMonitor.swift',
            ],
            r'''
import Foundation
import AppKit
import IOKit
func getProperties(_ service: io_service_t) -> NSDictionary? {
    var value: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &value, kCFAllocatorDefault, 0) == kIOReturnSuccess else { return nil }
    return value?.takeRetainedValue()
}
let reader = SystemMetricsReader()
let first = reader.read()
precondition(first.cpu?.isEmpty == false && first.memory != nil)
precondition(first.processCount.map { $0 > 0 } ?? true)
precondition(first.networks.allSatisfy { $0.details.addresses.count <= 2 && !$0.details.bsdName.isEmpty })
precondition(first.disks.allSatisfy { $0.details.capacityBytes.map { $0 > 0 } ?? true })
var interfaces: UnsafeMutablePointer<ifaddrs>?
if getifaddrs(&interfaces) == 0 {
    defer { freeifaddrs(interfaces) }
    var entry = interfaces
    var active = false
    while let current = entry {
        let flags = Int32(bitPattern: current.pointee.ifa_flags)
        if flags & IFF_UP != 0 && flags & IFF_LOOPBACK == 0 { active = true }
        entry = current.pointee.ifa_next
    }
    precondition(!active || !first.networks.isEmpty, "Live route buffer rejected an active interface")
}
precondition(SystemMetricsReader.networkCounters(Data([0, 0, 0])) == nil)
let addressMessage = Data([4, 0, UInt8(RTM_VERSION), UInt8(RTM_NEWADDR)])
precondition(SystemMetricsReader.networkCounters(addressMessage)?.isEmpty == true, "Non-interface messages need only the shared header")
var invalid = if_msghdr()
invalid.ifm_msglen = 0
let malformed = withUnsafeBytes(of: &invalid) { Data($0) }
precondition(SystemMetricsReader.networkCounters(malformed) == nil)
invalid.ifm_msglen = UInt16(MemoryLayout<if_msghdr>.size + 20)
precondition(SystemMetricsReader.networkCounters(withUnsafeBytes(of: &invalid) { Data($0) }) == nil)
var link = if_msghdr2()
link.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size)
link.ifm_version = UInt8(RTM_VERSION); link.ifm_type = UInt8(RTM_IFINFO2)
link.ifm_flags = IFF_UP; link.ifm_index = UInt16(if_nametoindex("lo0"))
link.ifm_data.ifi_ibytes = 100; link.ifm_data.ifi_lastchange.tv_sec = 1
let linkBefore = SystemMetricsReader.networkCounters(withUnsafeBytes(of: &link) { Data($0) })!.first!
link.ifm_data.ifi_ibytes = 200; link.ifm_data.ifi_lastchange.tv_sec = 2
let linkAfter = SystemMetricsReader.networkCounters(withUnsafeBytes(of: &link) { Data($0) })!.first!
precondition(linkBefore.id == linkAfter.id, "Link change made a selected interface disappear")
link.ifm_data.ifi_ibytes = 50; link.ifm_data.ifi_lastchange.tv_sec = 3
let linkReset = SystemMetricsReader.networkCounters(withUnsafeBytes(of: &link) { Data($0) })!.first!
var linkHistory = SystemMetricsHistory()
linkHistory.append(SystemCounters(uptime: 1, cpu: nil, memory: nil, networks: [linkBefore], disks: [], volumes: [], errors: []), thermal: [], profile: nil)
linkHistory.append(SystemCounters(uptime: 2, cpu: nil, memory: nil, networks: [linkAfter], disks: [], volumes: [], errors: []), thermal: [], profile: nil)
precondition(linkHistory.samples.last?.networks.first?.receivedBytesPerSecond == 100, "Traffic that touches ifi_lastchange lost its rate")
linkHistory.append(SystemCounters(uptime: 3, cpu: nil, memory: nil, networks: [linkReset], disks: [], volumes: [], errors: []), thermal: [], profile: nil)
precondition(linkHistory.samples.last?.networks.first?.receivedBytesPerSecond == nil, "Link reset inherited the old counter baseline")
let suite = "org.reyoga.MonitorTest." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let monitor = SystemMonitor(defaults: defaults)
func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
monitor.start { ([], nil) }
wait(2.3)
precondition(monitor.samples.last?.cpuPercent != nil)
monitor.start { ([], nil) }
wait(0.3)
precondition(monitor.samples.last?.cpuPercent != nil, "Repeated start reset a live monitor baseline")
monitor.beginRecording()
wait(1.1)
precondition(monitor.recording && monitor.recordedSamples > 0)
monitor.endRecording()
let recordedCount = monitor.recordedSamples
wait(1.1)
precondition(monitor.recordedSamples == recordedCount)
let recordingFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
var exported = false
monitor.exportRecording(to: recordingFile) { result in
    guard case .success = result else { fatalError("Recording export failed") }
    exported = true
}
wait(0.5)
precondition(exported && (try! Data(contentsOf: recordingFile)).starts(with: Data("uptime_seconds".utf8)))
try! FileManager.default.removeItem(at: recordingFile)
monitor.stop()
wait(0.1)
let count = monitor.samples.count
wait(1.2)
precondition(!monitor.running && monitor.samples.count == count, "Hidden monitor still sampled")
let beforeResumeContinuity = monitor.samples.last?.continuity
monitor.start { ([], nil) }
let resumeDeadline = Date().addingTimeInterval(3)
while Date() < resumeDeadline && (!monitor.running || monitor.warmingUp ||
                                  monitor.samples.last?.continuity == beforeResumeContinuity ||
                                  monitor.samples.last?.cpuPercent == nil) {
    wait(0.05)
}
precondition(monitor.running && !monitor.warmingUp && monitor.samples.last?.continuity != beforeResumeContinuity &&
             monitor.samples.last?.cpuPercent != nil, "Resume did not collect a fresh baseline pair")
let beforeSleepContinuity = monitor.samples.last?.continuity
NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
wait(0.1)
precondition(!monitor.running)
NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
let wakeDeadline = Date().addingTimeInterval(3)
while Date() < wakeDeadline && (!monitor.running || monitor.warmingUp ||
                                monitor.samples.last?.continuity == beforeSleepContinuity ||
                                monitor.samples.last?.cpuPercent == nil) {
    wait(0.05)
}
precondition(monitor.running && !monitor.warmingUp && monitor.samples.last?.continuity != beforeSleepContinuity &&
             monitor.samples.last?.cpuPercent != nil,
             "Wake did not collect a fresh CPU baseline")
monitor.beginRecording()
wait(1.1)
monitor.setEnabled(false)
let retained = monitor.recordedSamples
let disabledCount = monitor.samples.count
precondition(!monitor.enabled && !monitor.running && !monitor.recording && retained > 0)
monitor.start { ([], nil) }
monitor.beginRecording()
NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
wait(1.2)
precondition(!monitor.running && !monitor.recording && monitor.samples.count == disabledCount)
precondition(monitor.recordedSamples == retained, "Disabling Monitoring lost the export buffer")
precondition(!SystemMonitor(defaults: defaults).enabled, "Disabled state was not persisted")
monitor.setEnabled(true)
monitor.start { ([], nil) }
wait(1.3)
precondition(monitor.running && !monitor.warmingUp)
monitor.stop()
print("PASS live host counters, malformed network buffers and monitor stop/resume/sleep/wake")
''',
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS window lifecycle required')
    def test_window_visibility_tracks_order_and_minimize(self):
        source = (ROOT / 'ReYogaSMCApp/Views/Controls/PerformancePage.swift').read_text(encoding='utf-8')
        view = function(source, 'private final class SamplingWindowView')
        self.build_and_run(
            [],
            'import AppKit\n' + view + r'''
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 40, y: 80, width: 400, height: 300),
    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
var changes: [Bool] = []
private let view = SamplingWindowView { changes.append($0) }
window.contentView = view
func wait(_ expected: Bool) {
    let deadline = Date().addingTimeInterval(3)
    while changes.last != expected && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
}
window.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); wait(true)
precondition(changes.last == true, "Visible window not observed")
window.orderOut(nil); wait(false)
precondition(changes.last == false, "Hidden window not observed")
window.makeKeyAndOrderFront(nil); wait(true)
precondition(changes.last == true, "Reopened window not observed")
window.miniaturize(nil); wait(false)
precondition(changes.last == false, "Minimized window not observed")
window.deminiaturize(nil); wait(true)
precondition(changes.last == true, "Restored window not observed")
window.close(); wait(false)
precondition(changes.last == false, "Closed window not observed")
print("PASS native visibility across show, hide, reopen, minimize, restore and close")
''',
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS code signing required')
    def test_signing_preserves_entitlements(self):
        import plistlib

        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / 'main.c'
            source.write_text('int main(void) { return 0; }\n')
            executable = root / 'program'
            subprocess.run(['clang', str(source), '-o', str(executable)], check=True, capture_output=True, timeout=30)
            app = root / 'ReYogaSMC.app'
            helper = app / 'Contents/Library/LoginItems/ReYogaSMCHelper.app'
            for bundle, name in [(app, 'ReYogaSMC'), (helper, 'ReYogaSMCHelper')]:
                (bundle / 'Contents/MacOS').mkdir(parents=True)
                shutil.copy2(executable, bundle / 'Contents/MacOS' / name)
                (bundle / 'Contents/Info.plist').write_bytes(
                    plistlib.dumps(
                        {
                            'CFBundleIdentifier': 'org.reyoga.test.' + name,
                            'CFBundleExecutable': name,
                            'CFBundlePackageType': 'APPL',
                            'CFBundleVersion': '1',
                        }
                    )
                )
            broker = app / 'Contents/Library/LaunchServices/org.reyoga.ReYogaSMC.FanAuthorization'
            broker.parent.mkdir(parents=True)
            shutil.copy2(executable, broker)
            updater = broker.parent / 'org.reyoga.ReYogaSMC.UpdateInstaller'
            shutil.copy2(executable, updater)
            signed = subprocess.run(
                ['bash', 'Scripts/sign-app.sh', '-', str(root)], cwd=ROOT, capture_output=True, text=True, timeout=30
            )
            self.assertEqual(signed.returncode, 0, signed.stdout + signed.stderr)
            verified = subprocess.run(
                ['codesign', '--verify', '--strict', str(updater)], capture_output=True, timeout=15
            )
            self.assertEqual(verified.returncode, 0, verified.stderr)
            result = subprocess.run(
                ['codesign', '-d', '--entitlements', ':-', str(app)], capture_output=True, timeout=15
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(
                plistlib.loads(result.stdout),
                plistlib.loads((ROOT / 'ReYogaSMCApp/ReYogaSMCApp.entitlements').read_bytes()),
            )
