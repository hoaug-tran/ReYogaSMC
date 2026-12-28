// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Builds monotone chart segments without interpolating across missing samples or continuity changes.
enum MetricCurve {
    struct Point: Equatable {
        let x: Double
        let y: Double
    }

    struct Sample {
        let time: Double
        let value: Double?
        let continuity: UInt64
    }

    struct Segment {
        let start: Point
        let control1: Point
        let control2: Point
        let end: Point
    }

    // Monotone Hermite tangents keep every observation and avoid overshooting peaks.
    static func segments(_ samples: [Sample], maximumGap: Double = 3) -> [Segment] {
        var result: [Segment] = []
        var run: [Point] = []
        var previous: Sample?
        func flush() {
            guard run.count > 1 else {
                run.removeAll(keepingCapacity: true)

                return
            }

            let intervals = zip(run, run.dropFirst()).map { $1.x - $0.x }
            let slopes = zip(run, run.dropFirst()).enumerated().map { index, pair in
                (pair.1.y - pair.0.y) / intervals[index]
            }

            var tangents = [Double](repeating: 0, count: run.count)
            tangents[0] = slopes[0]
            tangents[run.count - 1] = slopes[slopes.count - 1]

            if run.count > 2 {
                for index in 1 ..< (run.count - 1) {
                    let before = slopes[index - 1], after = slopes[index]

                    guard before != 0, after != 0, (before > 0) == (after > 0) else {
                        continue
                    }

                    let firstWeight = 2 * intervals[index] + intervals[index - 1]
                    let secondWeight = intervals[index] + 2 * intervals[index - 1]
                    tangents[index] = (firstWeight + secondWeight) / (firstWeight / before + secondWeight / after)
                }
            }

            for index in slopes.indices {
                let start = run[index], end = run[index + 1]
                let third = intervals[index] / 3
                let low = min(start.y, end.y), high = max(start.y, end.y)
                let first = min(high, max(low, start.y + tangents[index] * third))
                let second = min(high, max(low, end.y - tangents[index + 1] * third))
                result.append(Segment(
                    start: start,
                    control1: Point(x: start.x + third, y: first),
                    control2: Point(x: end.x - third, y: second),
                    end: end
                ))
            }

            run.removeAll(keepingCapacity: true)
        }

        for sample in samples {
            guard sample.time.isFinite, let value = sample.value, value.isFinite else {
                flush()
                previous = nil
                continue
            }

            if let previous = previous,
               sample.time <= previous.time || sample.time - previous.time > maximumGap || sample.continuity != previous
                   .continuity {
                flush()
            }

            run.append(Point(x: sample.time, y: value))
            previous = sample
        }

        flush()

        return result
    }
}
