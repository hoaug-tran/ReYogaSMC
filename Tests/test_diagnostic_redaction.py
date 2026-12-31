# SPDX-License-Identifier: GPL-2.0-only
"""Verify the real diagnostic ZIP boundary with synthetic serials and credentials."""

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


@unittest.skipUnless(shutil.which('swiftc') and sys.platform == 'darwin', 'macOS Swift and ditto required')
class DiagnosticRedactionTests(unittest.TestCase):
    def run_swift(self, source):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            main = root / 'main.swift'
            main.write_text(source, encoding='utf-8')
            executable = root / 'check'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(main), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=40)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_export_redacts_secrets_and_preserves_diagnostic_data(self):
        collector = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift').read_text(encoding='utf-8')
        redaction = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticRedaction.swift').read_text(encoding='utf-8')
        logger = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticLog.swift').read_text(encoding='utf-8')
        source = 'import Foundation\nimport Darwin\n' + function(redaction, 'struct DiagnosticRedaction')
        source += '\n' + function(collector, 'enum DiagnosticSnapshot') + '\n' + logger
        source += '\nenum SupportError: Error { case message(String) }\n'
        source += '\nenum DiagnosticCollector {\n' + function(collector, 'static func run(') + r'''
    static var corrupt = false
    static func collect(to folder: URL, progress: (String) -> Void) throws {
        let raw = "kern.bootargs: -v keepsyms=1 api_key=fixture-api-key-0123456789\n" +
            "Serial Number: C02FIXTURE9XYZ\n" +
            "Authorization: Bearer fixture-bearer-0123456789\n" +
            "path=/Users/tester/Projects/Trace ACPI=\\_SB.PCI0.LPCB.EC\n" +
            "DYTC FCAP=30739 keyCode=42 hotkey=FnLock\n" +
            "[  178.093333]: Scan Updated: BSSID=d6:92:5e:00:00:6d rssi=-50 ssid[13]='Bob's network' channel=<60:3>\n" +
            "[  179.000001]: <Non-SDB: Bob's network:(D6:92:5E:00:00:6D)  60> joined Bob's network at 12:34:56\n" +
            "-----BEGIN PRIVATE KEY-----\nFAKEPRIVATEPAYLOAD\n-----END PRIVATE KEY-----\n"
        try Data(raw.utf8).write(to: folder.appendingPathComponent("boot-args.txt"))
        let registry: [String: Any] = ["serial-number": Data("C02FIXTURE9XYZ".utf8),
            "ROM": Data([0xff, 0xee, 0xdd, 0xcc, 0xbb, 0xaa]), "binaryAlias": Data([0xff, 0xee, 0xdd, 0xcc, 0xbb, 0xaa]),
            "AWS_SESSION_TOKEN": "fixture-aws-session-0123456789",
            "APIKey": "fixture-api-key-0123456789", "opaque": Data("C02FIXTURE9XYZ".utf8),
            "DYTC": ["Revision": 6, "FCAP": 30739], "ACPIECPath": "\\_SB.PCI0.LPCB.EC"]
        try PropertyListSerialization.data(fromPropertyList: registry, format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("registry-ThinkVPC.txt"))
        // Redaction refuses links, so the export must fail and keep the previous archive.
        if corrupt { try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("invalid.txt"), withDestinationURL: folder.appendingPathComponent("registry-ThinkVPC.txt")) }
    }
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let logs = root.appendingPathComponent("logs")
try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
let historical: [String: Any] = ["event": "fixture", "details": ["password": "fixture-password-0123456789",
    "serial": "C02FIXTURE9XYZ", "keyCode": 42, "key": "TC0P", "hotkey": "FnLock",
    "path": "/Users/tester/Projects/Trace", "alias": "C02FIXTURE9XYZ",
    "encoded": ["encoding": "base64", "bytes": 17,
        "data": Data("prefix-C02FIXTURE9XYZ-suffix".utf8).base64EncodedString()]]]

var historicalData = try JSONSerialization.data(withJSONObject: historical, options: [])
historicalData.append(10)
try historicalData.write(to: logs.appendingPathComponent("events.1.jsonl"))
let arraySecret = "fixture-array-token-0123456789"
let arrayLines = [
    try JSONSerialization.data(withJSONObject: ["api_key": [arraySecret]], options: []),
    try JSONSerialization.data(withJSONObject: ["message": arraySecret], options: [])
]
var arrayLog = Data()
for line in arrayLines { arrayLog.append(line); arrayLog.append(10) }
try arrayLog.write(to: logs.appendingPathComponent("events.2.jsonl"))

let logger = ReYogaDiagnostics(directory: logs)
let output = root.appendingPathComponent("diagnostics.zip")
var aml = Data(repeating: 0, count: 36)
aml.replaceSubrange(0 ..< 4, with: Data("DSDT".utf8))
aml.append(0x0d); aml.append(Data("C02FIXTURE9XYZ".utf8)); aml.append(0)
let originalAMLLength = aml.count
var finished = false
var exportError: Error?
logger.export(["appVersion": "2.2.2-beta.4", "DSDT": aml, "machine": ["SerialNumber": "C02FIXTURE9XYZ", "buffer": Data("prefix-C02FIXTURE9XYZ-suffix".utf8)]], to: output) {
    if case .failure(let error) = $0 { exportError = error }
    finished = true
}
func wait() {
    let deadline = Date().addingTimeInterval(20)
    while !finished && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(finished && exportError == nil)
}
wait()
let unpacked = root.appendingPathComponent("unpacked")
let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
process.arguments = ["-x", "-k", output.path, unpacked.path]
try process.run(); process.waitUntilExit(); precondition(process.terminationStatus == 0)
let files = FileManager.default.enumerator(at: unpacked, includingPropertiesForKeys: [.isRegularFileKey])!
var found: [String: URL] = [:]
let forbidden = ["C02FIXTURE9XYZ", "fixture-api-key-0123456789", "fixture-bearer-0123456789",
    "fixture-password-0123456789", "fixture-array-token-0123456789", "fixture-aws-session-0123456789", "FAKEPRIVATEPAYLOAD", "Bob's network", "d6:92:5e", "D6:92:5E", Data("C02FIXTURE9XYZ".utf8).base64EncodedString()]
for case let file as URL in files {
    guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
    precondition(!file.lastPathComponent.hasPrefix("._"))
    found[file.lastPathComponent] = file
    let data = try Data(contentsOf: file)
    for value in forbidden { precondition(data.range(of: Data(value.utf8)) == nil, "Secret survived ZIP export") }
}
let raw = try String(contentsOf: found["boot-args.txt"]!, encoding: .utf8)
precondition(raw.contains("-v keepsyms=1") && raw.contains("FCAP=30739") && raw.contains("keyCode=42"))
precondition(raw.contains("rssi=-50") && raw.contains("channel=<60:3>") && raw.contains("12:34:56"))
// The path stays for debugging; only the account name in it is masked.
precondition(raw.contains("/Users/redacted/Projects/Trace") && !raw.contains("tester") && raw.contains("\\_SB.PCI0.LPCB.EC"))
let registry = try PropertyListSerialization.propertyList(from: Data(contentsOf: found["registry-ThinkVPC.txt"]!), format: nil) as! [String: Any]
precondition((registry["DYTC"] as! [String: Any])["FCAP"] as? Int == 30739)
precondition(registry["serial-number"] as? String == "redacted")
precondition(registry["binaryAlias"] as? Data != Data([0xff, 0xee, 0xdd, 0xcc, 0xbb, 0xaa]))
let exportedAML = try Data(contentsOf: found["DSDT.aml"]!)
precondition(exportedAML.count == originalAMLLength && exportedAML.prefix(4) == Data("DSDT".utf8))
precondition(exportedAML.reduce(UInt8(0), &+) == 0)
let originalLog = try Data(contentsOf: logs.appendingPathComponent("events.1.jsonl"))
precondition(originalLog == historicalData)
let events = try String(contentsOf: found["events.1.jsonl"]!, encoding: .utf8)
precondition(events.contains("TC0P") && events.contains("FnLock") && events.contains("keyCode"))
let eventObject = try JSONSerialization.jsonObject(with: Data(events.utf8)) as! [String: Any]
let eventDetails = eventObject["details"] as! [String: Any]
let envelope = eventDetails["encoded"] as! [String: Any]
let decodedEnvelope = Data(base64Encoded: envelope["data"] as! String)!
precondition(decodedEnvelope.range(of: Data("C02FIXTURE9XYZ".utf8)) == nil)
let reportObject = try PropertyListSerialization.propertyList(from: Data(contentsOf: found["report.plist"]!), format: nil) as! [String: Any]
let machine = reportObject["machine"] as! [String: Any]
let buffer = machine["buffer"] as! [String: Any]
precondition(Data(base64Encoded: buffer["data"] as! String)!.range(of: Data("C02FIXTURE9XYZ".utf8)) == nil)
let previousArchive = try Data(contentsOf: output)
DiagnosticCollector.corrupt = true; finished = false; exportError = nil
logger.export([:], to: output) { if case .failure(let error) = $0 { exportError = error }; finished = true }
let deadline = Date().addingTimeInterval(20)
while !finished && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
precondition(finished && exportError != nil)
let preservedArchive = try Data(contentsOf: output)
precondition(preservedArchive == previousArchive, "Failed redaction replaced existing archive")
print("PASS ZIP secret redaction, diagnostic preservation and failure atomicity")
'''
        self.run_swift(source)

    def test_classifier_does_not_confuse_hardware_keys_with_credentials(self):
        collector = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift').read_text(encoding='utf-8')
        redaction = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticRedaction.swift').read_text(encoding='utf-8')
        definitions = function(redaction, 'struct DiagnosticRedaction') + '\n' + function(collector, 'enum DiagnosticSnapshot')
        self.run_swift('import Foundation\n' + definitions + r'''
for name in ["IOPlatformSerialNumber", "serial-number", "API_Key", "password", "AccessToken", "PrivateKey", "AWS_SESSION_TOKEN", "X-Auth-Token", "oauth_token", "access_key",
    "BoardSerial", "SerialKey", "PrivateKeyPEM", "PrivateKeyData", "ClientSecret", "LicenseKey", "UserPassword"] {
    precondition(DiagnosticRedaction.isSensitiveKey(name))
}
for name in ["key", "keyCode", "hotkey", "FirmwareMachineType", "ACPIECPath", "FCAP", "RequestID", "KeyboardBacklight", "NativeAPIKeyCount", "PublicKey", "PrivateKeyPath"] {
    precondition(!DiagnosticRedaction.isSensitiveKey(name))
}
precondition(DiagnosticRedaction.text("password=0 status=0 keyCode=42") == "password=redacted status=0 keyCode=42")
precondition(DiagnosticRedaction.text("at /Users/alice/Applications/ReYogaSMC.app") == "at /Users/redacted/Applications/ReYogaSMC.app")
precondition(DiagnosticRedaction.text("/Users/Shared/log.txt and /Users/bob") == "/Users/Shared/log.txt and /Users/redacted")
for address in ["d6:92:5e:7e:af:6d", "D6:92:5E:7E:AF:6D", "d:92:5e:7:af:6d", "d6-92-5e-7e-af-6d"] {
    precondition(DiagnosticRedaction.text("TX(\(address)) rssi=-50") == "TX(redacted) rssi=-50")
    precondition(DiagnosticRedaction.text("BSSID:\(address)") == "BSSID:redacted")
}
for text in ["4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102", "2a02:1205:34:ab:12:cd:ef:01", "fe80::12:34:56:78:9a:bc", "12:34:56", "00:1f.3 17aa:2244", "ssid_len=8 mac=..:af:6d"] {
    precondition(DiagnosticRedaction.text(text) == text, "Hardware evidence was masked as an address")
}
precondition(DiagnosticRedaction.text("ssid[ 3]='a'b' next") == "ssid[ 3]='redacted' next")
precondition(DiagnosticRedaction.text("ssid[13]='redacted' channel=<60:3>") == "ssid[13]='redacted' channel=<60:3>")
precondition(DiagnosticRedaction.text("ssid[40]='short' tail\nnext line") == "ssid[40]='redacted\nnext line")
let nested = #"bootargs="-v api_key=fixture-nested-0123456789 keepsyms=1""#
let safeNested = DiagnosticRedaction.text(nested)
precondition(!safeNested.contains("fixture-nested-0123456789") && safeNested.contains("-v") && safeNested.contains("keepsyms=1"))
precondition(!DiagnosticRedaction.text("https://user:fixture-pass-012345@host/path").contains("fixture-pass"))
precondition(DiagnosticRedaction.text("https://host?email=user@example.org") == "https://host?email=user@example.org")
precondition(DiagnosticRedaction.text("Cookie: session=fixture-cookie-012345; other=secret").contains("redacted"))
precondition(!DiagnosticRedaction.text("Cookie: session=fixture-cookie-012345; other=secret").contains("fixture-cookie"))
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let source = root.appendingPathComponent("source")
try Data("fixture".utf8).write(to: source)
let folder = root.appendingPathComponent("export")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: source)
var placeholders = DiagnosticRedaction()
placeholders.collectSensitiveValues(["ROM": Data(repeating: 0, count: 6), "password": "XXXXXXXX"])
let checked = try placeholders.redactSnapshot(["padding": Data(repeating: 0, count: 12), "message": "XXXXXXXX"]) as! [String: Any]
precondition(checked["padding"] as? Data == Data(repeating: 0, count: 12))
precondition(checked["message"] as? String == "redacted")
var sanitizer = DiagnosticRedaction()
do { try sanitizer.sanitizeArchiveContents(in: folder); fatalError("Symlink accepted") } catch {}
''')

    def test_adversarial_aml_and_nested_sensitive_values_are_bounded(self):
        collector = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticCollector.swift').read_text(encoding='utf-8')
        redaction = (ROOT / 'ReYogaSMCApp/Diagnostics/DiagnosticRedaction.swift').read_text(encoding='utf-8')
        definitions = function(redaction, 'struct DiagnosticRedaction') + '\n' + function(collector, 'enum DiagnosticSnapshot')
        self.run_swift('import Foundation\n' + definitions + r'''
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let file = folder.appendingPathComponent("DSDT.aml")
try Data(repeating: 0x0d, count: 1024 * 1024).write(to: file)
var redaction = DiagnosticRedaction()
try redaction.sanitizeArchiveContents(in: folder)
var nested: Any = "fixture-password-0123456789"
for _ in 0 ..< 64 { nested = [nested] }
var bounded = DiagnosticRedaction()
bounded.collectSensitiveValues(["password": nested])
do { try bounded.sanitizeArchiveContents(in: folder); fatalError("Excessive nesting accepted") } catch {}
// A report that is not UTF-8 is replaced by a notice instead of failing the whole export.
let binary = folder.appendingPathComponent("crash-report.ips")
try Data([0x7b, 0xff, 0xfe, 0x7d]).write(to: binary)
try FileManager.default.removeItem(at: file)
var notices = DiagnosticRedaction()
try notices.sanitizeArchiveContents(in: folder)
let notice = try String(contentsOf: binary, encoding: .utf8)
precondition(notice.hasPrefix("Omitted: crash-report.ips is not UTF-8 text"), notice)
''')
