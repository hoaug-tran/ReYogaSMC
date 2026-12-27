// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import os.log

/// Serializes application event writes and packages local diagnostic exports.
/// Log writes and export collection use separate queues so collection cannot block the live log.
final class ReYogaDiagnostics {
    /// Export and log policy: ASCII filename components are capped at 80 characters; recent reads at 64 KiB/100 events.
    /// Each stream rotates after 2 MiB, retains three older files and caps a serialized event at 1 MiB.
    private enum Limits {
        static let filenameComponentCharacters = 80
        static let recentLogBytes = 64 * 1024
        static let recentLogEvents = 100
        static let rotatedLogBytes = 2 * 1024 * 1024
        static let retainedLogArchives = 3
        static let eventBytes = 1024 * 1024
    }

    /// Periodic samples go to their own files so they cannot rotate control results and lifecycle events away.
    private static let sampleEvents: Set<String> = ["driver_snapshot", "telemetry", "rgb_transport"]
    private static let streams = ["events", "telemetry"]

    static let shared = ReYogaDiagnostics()
    let directory: URL
    private let queue = DispatchQueue(label: "org.reyogasmc.diagnostics", qos: .utility)
    private let exportQueue = DispatchQueue(label: "org.reyogasmc.diagnostics.export", qos: .utility)
    private let sessionID = UUID().uuidString
    private let log = OSLog(subsystem: "org.reyogasmc", category: "hardware")
    // Access only on queue; reuse formatter for every event in this session.
    private lazy var eventDateFormatter = ISO8601DateFormatter()

    /// Build a bounded ZIP basename; callers may still let the user choose another name.
    /// - Parameters:
    ///   - version: Canonical installed version, including its prerelease suffix when present.
    ///   - model: Detected firmware model, independent of the spoofable SMBIOS model label.
    /// - Returns: ASCII basename with sanitized components and explicit unknown-identity fallbacks.
    static func archiveFilename(version: String?, model: String) -> String {
        func component(_ value: String, fallback: String) -> String {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
            let result = value.unicodeScalars.split { !allowed.contains($0) }
                .map(String.init).joined(separator: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))

            return result.isEmpty ? fallback : String(result.prefix(Limits.filenameComponentCharacters))
        }

        return "ReYoga-\(component(version ?? "", fallback: "unknown-version"))-diagnostics-\(component(model, fallback: "unknown-model")).zip"
    }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Logs/ReYogaSMC",
        isDirectory: true
    )) {
        self.directory = directory
    }

    /// Collect, sanitize and atomically save one diagnostic archive on the export queue.
    /// - Parameters:
    ///   - report: Captured metadata; DSDT data and the driver log are exported as separate files.
    ///   - output: User-selected ZIP URL; an existing file is replaced only after successful packaging.
    ///   - sensitiveValues: Additional serial identifiers whose echoed forms must be masked.
    ///   - progress: Status callback on the export queue; UI owners must marshal updates to main.
    ///   - completion: Result delivered on main after save or failure; original local logs stay unchanged.
    func export(
        _ report: [String: Any],
        to output: URL,
        sensitiveValues: [String] = [],
        progress: @escaping (String) -> Void = { _ in },
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        exportQueue.async {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReYoga-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }

            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var redaction = DiagnosticRedaction()
                redaction.collectSensitiveValues(report)

                for value in sensitiveValues {
                    redaction.collectSensitiveValues(["SerialNumber": value])
                }

                var metadata = report
                metadata["redactionPolicy"] = [
                    "version": 2,
                    "scope": "Serial identifiers, credentials, network hardware addresses and Wi-Fi names; paths, boot arguments and hardware diagnostics are retained.",
                    "acpi": "Only recognized sensitive string payloads are masked in the exported copy; length is preserved and checksum updated."
                ]

                if let table = metadata.removeValue(forKey: "DSDT") as? Data {
                    try table.write(to: folder.appendingPathComponent("DSDT.aml"))
                }

                if let driverLog = metadata.removeValue(forKey: "DriverLog") as? String {
                    try Data(driverLog.utf8).write(to: folder.appendingPathComponent("driver-log.txt"))
                }

                let data = try PropertyListSerialization.data(
                    fromPropertyList: DiagnosticSnapshot.value(try redaction.redactSnapshot(metadata)),
                    format: .xml,
                    options: 0
                )
                try data.write(to: folder.appendingPathComponent("report.plist"))
                progress("Copying recent application logs…")
                try self.queue.sync {
                    for stream in Self.streams {
                        for index in 0 ... Limits.retainedLogArchives {
                            let name = index == 0 ? "\(stream).jsonl" : "\(stream).\(index).jsonl"
                            let source = self.directory.appendingPathComponent(name)

                            if FileManager.default.fileExists(atPath: source.path) {
                                try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
                            }
                        }
                    }
                }

                try DiagnosticCollector.collect(to: folder, progress: progress)
                progress("Checking application signature…")
                let signing = try DiagnosticCollector.run(
                    "/usr/bin/codesign",
                    ["-d", "-r-", "--verbose=4", Bundle.main.bundlePath],
                    name: "signing",
                    folder: folder,
                    timeout: 15,
                    maximumBytes: 1024 * 1024
                )
                try String(describing: signing["exitStatus"] ?? signing["state"] ?? "unknown")
                    .write(to: folder.appendingPathComponent("signing-status.txt"), atomically: true, encoding: .utf8)
                try redaction.sanitizeArchiveContents(in: folder)
                let temporaryArchive = folder.appendingPathExtension("zip")
                defer { try? FileManager.default.removeItem(at: temporaryArchive) }
                let packageLogs = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ReYogaPackage-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: packageLogs, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: packageLogs) }
                progress("Packaging diagnostic archive…")
                let zip = try DiagnosticCollector.run(
                    "/usr/bin/ditto",
                    [
                        "-c",
                        "-k",
                        "--keepParent",
                        "--norsrc",
                        "--noextattr",
                        "--noqtn",
                        folder.path,
                        temporaryArchive.path
                    ],
                    name: "package",
                    folder: packageLogs,
                    timeout: 30
                )

                guard zip["state"] as? String == "completed", zip["exitStatus"] as? Int == 0 else {
                    self.record("diagnostic_package_failed", zip)
                    throw SupportError.message("Could not package diagnostics. Open Logs to inspect the local files.")
                }

                let archive = try Data(contentsOf: temporaryArchive)
                progress("Saving export…")
                try archive.write(to: output, options: .atomic)
                DispatchQueue.main.async { completion(.success(output)) }
            } catch {
                self.record("diagnostic_export_failed", ["error": error.localizedDescription])
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func recentLog(completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            let result = Result { () throws -> String in
                let file = self.directory.appendingPathComponent("events.jsonl")

                guard FileManager.default.fileExists(atPath: file.path) else {
                    return ""
                }

                return try Self.readRecentLog(file)
            }

            DispatchQueue.main.async { completion(result) }
        }
    }

    static func readRecentLog(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        let start = end > UInt64(Limits.recentLogBytes) ? end - UInt64(Limits.recentLogBytes) : 0
        try handle.seek(toOffset: start)
        var data = try handle.read(upToCount: Limits.recentLogBytes) ?? Data()

        if start > 0 {
            guard let newline = data.firstIndex(of: 0x0a) else {
                return ""
            }

            data = Data(data.dropFirst(newline + 1))
        }

        if data.last != 0x0a {
            guard let newline = data.lastIndex(of: 0x0a) else {
                return ""
            }

            data = Data(data.prefix(newline + 1))
        }

        guard let text = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }

        return text.split(separator: "\n").suffix(Limits.recentLogEvents).joined(separator: "\n")
    }

    func record(_ event: String, _ details: [String: Any]) {
        let captured = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        os_log("%{public}@", log: log, type: .info, event)
        queue.async {
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                let stream = Self.sampleEvents.contains(event) ? "telemetry" : "events"
                let file = self.directory.appendingPathComponent("\(stream).jsonl")
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?
                    .intValue ?? 0

                if size > Limits.rotatedLogBytes {
                    for index in stride(from: Limits.retainedLogArchives, through: 1, by: -1) {
                        let source = self.directory
                            .appendingPathComponent(index == 1 ? "\(stream).jsonl" : "\(stream).\(index - 1).jsonl")
                        let target = self.directory.appendingPathComponent("\(stream).\(index).jsonl")
                        try? FileManager.default.removeItem(at: target)

                        if FileManager.default.fileExists(atPath: source.path) {
                            try FileManager.default.moveItem(
                                at: source,
                                to: target
                            )
                        }
                    }
                }

                let record: [String: Any] = [
                    "schemaVersion": 2,
                    "sessionID": self.sessionID,
                    "time": self.eventDateFormatter.string(from: captured),
                    "uptimeSeconds": uptime,
                    "event": event,
                    "details": DiagnosticSnapshot.value(details)
                ]
                var data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])

                if data.count > Limits.eventBytes {
                    data = try JSONSerialization.data(withJSONObject: [
                        "event": event,
                        "sessionID": self.sessionID,
                        "time": self.eventDateFormatter.string(from: captured),
                        "uptimeSeconds": uptime,
                        "omitted": "Event exceeds 1 MiB; export registry snapshot",
                        "originalBytes": data.count
                    ])
                }

                data.append(0x0a)

                if !FileManager.default.fileExists(atPath: file.path) {
                    FileManager.default.createFile(
                        atPath: file.path,
                        contents: nil
                    )
                }

                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                // A firmware power-off drops whatever is still cached, and those last seconds are the
                // ones that explain it. F_FULLFSYNC also flushes the drive's own cache.
                if fcntl(handle.fileDescriptor, F_FULLFSYNC) == -1 {
                    try handle.synchronize()
                }
            } catch {
                os_log("Diagnostic write failed: %{public}@", log: self.log, type: .error, error.localizedDescription)
            }
        }
    }
}
