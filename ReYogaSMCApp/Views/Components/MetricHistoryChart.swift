// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI

struct MetricHistoryChart: View {
    struct Point {
        let time: TimeInterval
        let value: Double?
        var segment: UInt64 = 0
    }

    let points: [Point]
    let ceiling: Double
    let title: String
    let value: String
    var color: Color = AppTheme.cpu
    var events: [(time: TimeInterval, label: String)] = []
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let paths = plotPaths(in: geometry.size)
            ZStack {
                paths.area.fill(LinearGradient(
                    gradient: Gradient(colors: [color.opacity(fillOpacity), color.opacity(0.025)]),
                    startPoint: .top, endPoint: .bottom
                ))
                Path { path in
                    for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                        let y = geometry.size.height * fraction
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }

                    for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                        let x = geometry.size.width * fraction
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                    }
                }.stroke(Color.primary.opacity(contrast == .increased ? 0.3 : 0.08), lineWidth: 0.5)
                paths.line.stroke(
                    color,
                    style: StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.25, lineCap: .round, lineJoin: .round)
                )

                if let last = points.last {
                    ForEach(events.indices, id: \.self) { index in
                        let event = events[index]

                        if event.time >= last.time - SystemMetricsHistory.duration && event.time <= last.time {
                            Path { path in
                                let x = geometry.size
                                    .width * (1 - (last.time - event.time) / SystemMetricsHistory.duration)
                                path.move(to: CGPoint(x: x, y: 0))
                                path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                            }.stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                                .help(event.label)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localizedMessage(title))
        .accessibilityValue(value)
        .transaction { $0.animation = nil }
    }

    private var fillOpacity: Double {
        if contrast == .increased {
            return 0.12
        }

        if colorStyle == .colorful {
            return colorScheme == .dark ? 0.30 : 0.24
        }

        return colorScheme == .dark ? 0.21 : 0.16
    }

    func plotPaths(in size: CGSize) -> (line: Path, area: Path) {
        var line = Path(), area = Path()

        guard let last = points.last, last.time.isFinite, ceiling.isFinite, ceiling > 0,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return (line, area)
        }

        func position(_ point: MetricCurve.Point) -> CGPoint {
            CGPoint(
                x: size.width * max(0, min(1, 1 - (last.time - point.x) / SystemMetricsHistory.duration)),
                y: size.height * (1 - max(0, min(1, point.y / ceiling)))
            )
        }

        var first: CGPoint?, end: CGPoint?, previous: MetricCurve.Point?
        func closeArea() {
            guard let first = first, let end = end else {
                return
            }

            area.addLine(to: CGPoint(x: end.x, y: size.height))
            area.addLine(to: CGPoint(x: first.x, y: size.height))
            area.closeSubpath()
        }

        let samples = points.map { MetricCurve.Sample(time: $0.time, value: $0.value, continuity: $0.segment) }

        for segment in MetricCurve.segments(samples) {
            let start = position(segment.start)

            if previous != segment.start {
                closeArea()
                line.move(to: start)
                area.move(to: start)
                first = start
            }

            let target = position(segment.end), control1 = position(segment.control1),
                control2 = position(segment.control2)
            line.addCurve(to: target, control1: control1, control2: control2)
            area.addCurve(to: target, control1: control1, control2: control2)
            end = target
            previous = segment.end
        }

        closeArea()

        return (line, area)
    }
}

enum MetricFormat {
    static func percent(_ value: Double?) -> String {
        guard let value = value, value.isFinite else {
            return loc(.commonUnavailable)
        }

        return String(format: "%.1f%%", locale: Locale.current, value)
    }

    static func bytes(_ value: UInt64?) -> String {
        guard let value = value else {
            return loc(.commonUnavailable)
        }

        return byteCount(Int64(clamping: value), style: .binary)
    }

    static func rate(_ value: Double?) -> String {
        guard let value = value, value.isFinite, value >= 0,
              value < Double(Int64.max) else {
            return loc(.commonUnavailable)
        }

        return localizedMessage("%@/s", byteCount(Int64(value), style: .decimal))
    }

    private static func byteCount(_ value: Int64, style: ByteCountFormatter.CountStyle) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = style
        formatter.allowsNonnumericFormatting = false

        return formatter.string(fromByteCount: value)
    }

    static func sensor(_ reading: ThermalReading) -> String {
        sensorValue(reading) + " " + reading.unit
    }

    static func sensorValue(_ reading: ThermalReading) -> String {
        reading.unit == "RPM" ? String(format: "%.0f", reading.value) : String(
            format: "%.1f",
            locale: Locale.current,
            reading.value
        )
    }
}
