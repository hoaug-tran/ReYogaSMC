// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Pure sensor-tile grouping shared by the dashboard and layout checks.
enum TelemetryLayout {
    /// Tile width and gap in points; row grouping preserves order and distributes items without an undersized final
    /// row.
    static let minimumTileWidth: Double = 144
    static let spacing: Double = 8

    /// Prefer memory proximity (TM0P), then DIMM 0 (TM0D), plus native storage IDs.
    /// The smc:TH prefix is a drive-temperature fallback when no storage: source is present.
    static func defaultOptionalSensors(_ ids: [String]) -> Set<String> {
        let memory = ["smc:TM0P", "smc:TM0D"].first { ids.contains($0) }
        let drives = ids.filter { $0.hasPrefix("storage:") }
        let storage = drives.isEmpty ? ids.filter { $0.hasPrefix("smc:TH") } : drives

        return Set(storage + (memory.map { [$0] } ?? []))
    }

    /// Partition count items into balanced index ranges using widths in points.
    /// Invalid counts or non-finite/nonpositive dimensions return no rows.
    static func rows(count: Int, width: Double, minimumTileWidth: Double = minimumTileWidth) -> [Range<Int>] {
        guard count > 0, width.isFinite, width > 0, minimumTileWidth.isFinite, minimumTileWidth > 0 else {
            return []
        }

        let columns = max(1, min(count, Int(min(Double(count), (width + spacing) / (minimumTileWidth + spacing)))))
        let rowCount = (count - 1) / columns + 1
        let base = count / rowCount
        let extra = count % rowCount
        var index = 0

        return (0 ..< rowCount).map { row in
            let size = base + (row < extra ? 1 : 0)
            defer { index += size }

            return index ..< (index + size)
        }
    }
}
