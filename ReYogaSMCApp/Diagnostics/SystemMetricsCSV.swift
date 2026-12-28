// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Encodes recorded samples as UTF-8 CSV with CRLF rows and spreadsheet-formula escaping.
enum SystemMetricsCSV {
    /// Recording policy: at most 300 samples and 16 MiB of encoded CSV; neither limit changes live telemetry.
    static let maximumSamples = 300
    static let maximumBytes = 16 * 1024 * 1024

    static func data(_ samples: [SystemSample]) throws -> Data {
        guard samples.count <= maximumSamples else {
            throw SupportError.message("The recording exceeds its limit.")
        }

        var result = Data("uptime_seconds,continuity,metric,id,source,value,unit,profile\r\n".utf8)
        func field(_ value: String) -> String {
            let safe = value.first.map { "=+-@\t\r\n".contains($0) } == true ? "'" + value : value

            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }

        func row(
            _ sample: SystemSample,
            _ metric: String,
            _ id: String,
            _ source: String,
            _ value: String,
            _ unit: String
        ) throws {
            let line = [
                String(sample.id),
                String(sample.continuity),
                metric,
                id,
                source,
                value,
                unit,
                sample.profile.map(String.init) ?? ""
            ].map(field).joined(separator: ",") + "\r\n"

            guard line.utf8.count <= maximumBytes - result.count
            else {
                throw SupportError.message("The recording exceeds its limit.")
            }

            result.append(contentsOf: line.utf8)
        }

        for sample in samples {
            if let value = sample.cpuPercent, value.isFinite {
                try row(
                    sample,
                    "cpu",
                    "total",
                    "macOS",
                    String(value),
                    "%"
                )
            }

            for (index, value) in sample.logicalCPUPercent.enumerated() {
                if let value = value,
                   value.isFinite {
                    try row(sample, "cpu", String(index), "macOS", String(value), "%")
                }
            }

            if let memory = sample
                .memory {
                try row(sample, "memory", "used", "macOS", String(memory.usedBytes), "bytes")
            }

            for gpu in sample.graphics {
                if let value = gpu.utilizationPercent, value.isFinite {
                    try row(
                        sample,
                        "gpu",
                        gpu.id,
                        gpu.driver,
                        String(value),
                        "%"
                    )
                }

                if let bytes = gpu.systemMemoryBytes {
                    try row(
                        sample,
                        "gpu_system_memory",
                        gpu.id,
                        gpu.driver,
                        String(bytes),
                        "bytes"
                    )
                }
            }

            for reading in sample.thermal where reading.value.isFinite {
                try row(sample, "sensor", reading.id, reading.source, String(reading.value), reading.unit)
            }

            for (metric, devices) in [("network", sample.networks), ("storage", sample.disks)] {
                for device in devices {
                    if let value = device.receivedBytesPerSecond, value.isFinite {
                        try row(
                            sample,
                            metric,
                            device.id + ":read",
                            "macOS",
                            String(value),
                            "bytes/s"
                        )
                    }

                    if let value = device.sentBytesPerSecond, value.isFinite {
                        try row(
                            sample,
                            metric,
                            device.id + ":write",
                            "macOS",
                            String(value),
                            "bytes/s"
                        )
                    }
                }
            }
        }

        return result
    }
}
