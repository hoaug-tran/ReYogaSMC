// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Validates decimal power-limit drafts against the firmware's inclusive range and step.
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
}
