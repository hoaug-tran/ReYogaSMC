// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// CPU limits the app can change, listed in display order. Raw values are the driver property names.
enum CPULimit: String, CaseIterable {
    case boost = "CPUBoostPower"
    case sustained = "CPUSustainedPower"
    case peak = "CPUPeakPower"
    case crossLoad = "CPUCrossLoadPower"
    case apu = "APUsPPTPower"
    case temperature = "CPUTempLimit"

    /// Limits beyond boost and sustained, which most firmware does not have.
    var isExtended: Bool {
        self != .boost && self != .sustained
    }
}

/// Validates decimal CPU limit drafts against the firmware's inclusive range and step.
/// A valid draft still requires validation at transaction execution.
struct PowerLimitInput {
    static func digits(_ input: String) -> String {
        String(input.filter { $0 >= "0" && $0 <= "9" }.prefix(5))
    }

    static func isValid(_ input: String, range: [String: Int]) -> Bool {
        guard !input.isEmpty, input == digits(input), let value = Int(input),
              let low = range["Min"], let high = range["Max"], let step = range["Step"],
              low >= 0, high >= low, step > 0 else {
            return false
        }

        return value >= low && value <= high && (value - low) % step == 0
    }
}

// Persisted fan drafts can contain Auto (0), old ranges, or non-finite values.
enum ManualFanInput {
    private static let highestLevel = 7

    static func rpm(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value < Double(Int.max) else {
            return nil
        }

        return Int(value)
    }

    static func sliderRange(minimum: Int, maximum: Int, step: Int) -> ClosedRange<Double>? {
        guard minimum >= 0, maximum > minimum, step > 0 else {
            return nil
        }

        let offset = (step - minimum % step) % step

        guard offset <= maximum - minimum else {
            return nil
        }

        let lower = minimum + offset
        let upper = maximum - maximum % step

        guard lower < upper else {
            return nil
        }

        return Double(lower) ... Double(upper)
    }

    /// Target the driver sets for a manual level; same formula as LegionFan::targetRPM.
    static func rpm(level: Int, minimum: Int, maximum: Int, step: Int) -> Int? {
        guard (1 ... highestLevel).contains(level),
              let range = sliderRange(minimum: minimum, maximum: maximum, step: step) else {
            return nil
        }

        let raw = minimum + (maximum - minimum) * (level - 1) / (highestLevel - 1)
        let aligned = (raw + step - 1) / step * step

        return min(Int(range.upperBound), max(Int(range.lowerBound), aligned))
    }
}
