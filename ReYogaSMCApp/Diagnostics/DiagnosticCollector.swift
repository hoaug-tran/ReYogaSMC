import Foundation
import Darwin

/// Converts diagnostic values into bounded property-list and JSON representations.
/// Sensitive keys and text are redacted; unsupported values are described, not serialized.
enum DiagnosticSnapshot {
    static func value(_ value: Any) -> Any {
        if let data = value as? Data {
            guard data.count <= 1024 * 1024 else {
                return [
                    "bytes": data.count,
                    "omitted": "Binary exceeds diagnostic field limit"
                ]
            }

            return ["encoding": "base64", "bytes": data.count, "data": data.base64EncodedString()]
        }

        if let dictionary = value as? NSDictionary {
            var result: [String: Any] = [:]

            for (key, item) in dictionary {
                guard let name = key as? String else {
                    continue
                }

                if ["ExportedDSDT", "ExportedDriverLog"].contains(name) {
                    continue
                }

                if DiagnosticRedaction.isSensitiveKey(name) {
                    result[name] = "redacted"
                } else {
                    result[name] = Self.value(item)
                }
            }

            return result
        }

        if let array = value as? [Any] {
            return array.map(Self.value)
        }

        if let text = value as? String {
            return DiagnosticRedaction.text(text)
        }

        if value is NSNumber {
            return value
        }

        return ["unsupportedType": String(describing: type(of: value))]
    }

    /// Entries of `current` that are new or differ from `previous`, plus the names of removed entries.
    static func changes(from previous: NSDictionary?, to current: NSDictionary) -> [String: Any] {
        guard let previous = previous else {
            return (current as? [String: Any]) ?? [:]
        }

        var result: [String: Any] = [:]

        for (key, item) in current {
            if let name = key as? String, (previous[name] as? NSObject)?.isEqual(item) != true {
                result[name] = item
            }
        }

        let removed = previous.allKeys.compactMap { $0 as? String }.filter { current[$0] == nil }

        if !removed.isEmpty {
            result["removedKeys"] = removed.sorted()
        }

        return result
    }
}

/// Runs local diagnostic commands with bounded duration and output files.
/// Collection is synchronous; callers supply a worker queue and an existing staging directory.
enum DiagnosticCollector {
    /// Unified log records of a kext injected by a bootloader can lack a resolvable message string, so match its image
    /// as well. This query supplements the log exported by the driver and may legitimately return nothing.
    private static let driverLogPredicate =
        "process == \"kernel\" AND (eventMessage CONTAINS[c] \"RYSMC\" OR senderImagePath CONTAINS[c] \"ReYogaSMC\")"
    private static let driverLogArguments = [
        "show", "--last", "boot", "--style", "compact", "--info", "--debug", "--predicate"
    ]
    /// A large log archive can take minutes to scan; root commands after it must still run before the overall timeout.
    private static let driverLogSeconds = 60

    static func run(
        _ executable: String,
        _ arguments: [String],
        name: String,
        folder: URL,
        timeout: TimeInterval = 15,
        maximumBytes: Int = 4 * 1024 * 1024,
        onStandardError: ((Data) -> Void)? = nil
    ) throws -> [String: Any] {
        let output = folder.appendingPathComponent(name + ".txt")
        let errors = folder.appendingPathComponent(name + ".stderr.txt")

        guard FileManager.default.createFile(atPath: output.path, contents: nil),
              FileManager.default.createFile(atPath: errors.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let stdout = try FileHandle(forWritingTo: output)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stderr.close() }
        let errorReader = try FileHandle(forReadingFrom: errors)
        defer { try? errorReader.close() }
        var streamedBytes = 0
        func streamProgress() {
            guard let onStandardError = onStandardError, streamedBytes < maximumBytes else {
                return
            }

            let available = (try? errorReader.read(upToCount: min(4096, maximumBytes - streamedBytes))) ?? Data()

            guard !available.isEmpty else {
                return
            }

            streamedBytes += available.count
            onStandardError(available)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let start = ProcessInfo.processInfo.systemUptime
        var result: [String: Any] = [
            "executable": executable,
            "arguments": arguments,
            "startedAt": ISO8601DateFormatter().string(from: Date()),
            "timeoutSeconds": timeout,
            "maximumBytesPerStream": maximumBytes,
            "privileged": false
        ]

        do {
            try process.run()
        } catch {
            result["state"] = "launch_failed"
            result["error"] = error.localizedDescription

            return result
        }

        var stopped: String?

        while process.isRunning {
            streamProgress()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let outputSize = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?
                .intValue ?? 0
            let errorSize = (try? FileManager.default.attributesOfItem(atPath: errors.path)[.size] as? NSNumber)?
                .intValue ?? 0

            if elapsed >= timeout || max(outputSize, errorSize) > maximumBytes {
                stopped = elapsed >= timeout ? "timeout" : "output_limit"
                process.terminate()
                let deadline = ProcessInfo.processInfo.systemUptime + 1

                while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }

                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }

                break
            }

            Thread.sleep(forTimeInterval: 0.05)
        }

        process.waitUntilExit()
        streamProgress()
        var truncatedStreams: [String] = []

        for file in [output, errors] {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }

            if try handle.seekToEnd() > UInt64(maximumBytes) {
                try handle.truncate(atOffset: UInt64(maximumBytes))
                truncatedStreams.append(file.lastPathComponent)
            }
        }

        result["state"] = stopped ?? (!truncatedStreams.isEmpty ? "output_limit" :
            process.terminationStatus == 0 ? "completed" : "command_failed")
        result["truncatedStreams"] = truncatedStreams
        result["exitStatus"] = Int(process.terminationStatus)
        result["terminationReason"] = process.terminationReason.rawValue
        result["elapsedSeconds"] = ProcessInfo.processInfo.systemUptime - start
        result["stdout"] = output.lastPathComponent
        result["stderr"] = errors.lastPathComponent

        return result
    }

    static func collectPrivileged(to folder: URL, progress: @escaping (String) -> Void = { _ in
    }) throws -> [String: Any] {
        let commands: [(String, String)] = [
            ("dmesg", "/sbin/dmesg"),
            (
                "kernel-reyoga",
                "/usr/bin/log " + driverLogArguments.joined(separator: " ") + " '" + driverLogPredicate +
                    "' 2>&1 & collector=$!; (sleep \(driverLogSeconds); kill $collector) >/dev/null 2>&1 & watchdog=$!; " +
                    "wait $collector; result=$?; kill $watchdog 2>/dev/null; (exit $result)"
            ),
            ("message-buffer", "/usr/sbin/sysctl kern.msgbuf"),
            ("loaded-kexts", "/usr/bin/kmutil showloaded"),
            ("thermal", "/usr/bin/pmset -g therm"),
            ("cpu-power", "/usr/bin/powermetrics --samplers cpu_power -i 1000 -n 5")
        ]
        let command = commands.map { name, executable in
            "printf '\\n=== " + name + " ===\\n'; " + executable + " 2>&1; result=$?; printf '\\nexitStatus=%s\\n' \"$result\""
        }.joined(separator: "; ")
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        // do shell script buffers its output; the script reports authorization before collecting it.
        let script = "do shell script \"/usr/bin/true\" with administrator privileges\n" +
            "log \"REYOGA_DIAGNOSTICS_AUTHORIZED\"\n" +
            "do shell script \"" + escaped + "\" with administrator privileges without altering line endings"
        var progressBuffer = Data()
        var authorizationReported = false
        defer { returnFocusAfterAdministratorPrompt() }
        var result = try run(
            "/usr/bin/osascript",
            ["-e", script],
            name: "administrator-collection",
            folder: folder,
            timeout: 180,
            maximumBytes: 8 * 1024 * 1024,
            onStandardError: { data in
                guard !authorizationReported else {
                    return
                }

                progressBuffer.append(data)

                if String(data: progressBuffer, encoding: .utf8)?
                    .contains("REYOGA_DIAGNOSTICS_AUTHORIZED") == true {
                    authorizationReported = true
                    progress("Collecting privileged diagnostics...")
                }

                if progressBuffer.count > 4096 {
                    progressBuffer = Data(progressBuffer.suffix(128))
                }
            }
        )
        result["privileged"] = true
        result["authorization"] = "macOS administrator dialog; password never read or stored by app"
        result["scope"] = commands.map { $0.0 }
        result["limitations"] = "dmesg is a fixed-size ring shared by all drivers and can start after boot; driver-log.txt holds the lines kept by this driver. powermetrics is a five-second export-time sample, not a benchmark trace. Individual command failures are retained in output. Cancellation or authorization failure leaves unprivileged diagnostics available."

        return result
    }

    static func collect(to folder: URL, progress: @escaping (String) -> Void = { _ in }) throws {
        let commands: [(String, String, [String])] = [
            (
                "kernel-reyoga",
                "/usr/bin/log",
                driverLogArguments + [driverLogPredicate]
            ),
            ("dmesg", "/sbin/dmesg", []),
            ("boot-args", "/usr/sbin/sysctl", ["kern.bootargs", "kern.boottime"]),
            (
                "system",
                "/usr/sbin/sysctl",
                ["kern.osrelease", "kern.osversion", "hw.model", "hw.memsize", "hw.ncpu", "machdep.cpu.brand_string"]
            ),
            ("loaded-kexts", "/usr/bin/kmutil", ["showloaded"]),
            ("power-settings", "/usr/bin/pmset", ["-g", "custom"]),
            ("power-assertions", "/usr/bin/pmset", ["-g", "assertions"]),
            ("sip", "/usr/bin/csrutil", ["status"])
        ]
        var manifest: [[String: Any]] = []
        progress("Waiting for administrator approval...")
        let privileged = try collectPrivileged(to: folder, progress: progress)
        manifest.append(privileged)
        let collectedWithPrivileges = privileged["state"] as? String == "completed"
        progress("Collecting system diagnostics…")

        for (name, executable, arguments) in commands {
            if collectedWithPrivileges && ["kernel-reyoga", "dmesg", "loaded-kexts"].contains(name) {
                continue
            }

            manifest.append(try run(executable, arguments, name: name, folder: folder))
        }

        for provider in ["ThinkVPC", "IdeaVPC", "ReYogaVPC", "ReYogaWMI", "DYVPC", "ReYogaHIDD", "ReYogaSMC"] {
            progress("Collecting driver registry snapshots…")
            manifest.append(try run(
                "/usr/sbin/ioreg",
                ["-a", "-r", "-c", provider],
                name: "registry-" + provider,
                folder: folder
            ))
        }

        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "schemaVersion": 2,
                "policy": "Fixed read-only commands. Administrator collection requires macOS authorization. No user-provided executable or output path is passed to root. Review output for identifiers before sharing. Empty registry output can mean provider absent.",
                "commands": manifest
            ],
            format: .xml,
            options: 0
        )
        try data.write(to: folder.appendingPathComponent("collection-manifest.plist"))
    }
}
