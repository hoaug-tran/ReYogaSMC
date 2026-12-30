// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct TelemetrySummary: View {
    @ObservedObject var manager: HardwareManager
    @AppStorage("PinnedSensorKeys") private var pinned = "*"
    @State private var smoothing = TemperatureSmoothing()

    private var readings: [ThermalReading] {
        let values = manager.sensorReadings
        let defaults = TelemetryLayout.defaultOptionalSensors(values.map { $0.id })
        let selected = Set(pinned.split(separator: ",").map(String.init))

        return smoothing.applied(to: values).filter {
            if $0.id == "cpu" || $0.id == "gpu" || $0.unit == "RPM" {
                return true
            }

            return pinned == "*" ? defaults.contains($0.id) : selected.contains($0.id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if readings.isEmpty {
                Text(localizedMessage("No sensor readings available."))
                    .font(.callout).foregroundColor(.secondary).padding(.vertical, 8)
            } else {
                let values = readings
                let temperatures = values.filter { $0.unit == "°C" }
                let fans = values.filter { $0.unit == "RPM" }

                if !temperatures.isEmpty {
                    rows(temperatures)
                }

                if !fans.isEmpty {
                    if !temperatures.isEmpty {
                        Divider().padding(.vertical, 3)
                    }

                    rows(fans)
                }
            }

            if manager.telemetryStatus == "Telemetry stale - check driver log" {
                SymbolLabel(manager.telemetryStatus, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.primary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).background(GeometryReader { geometry in
            Color.clear.onAppear { width = geometry.size.width }
                .onChange(of: geometry.size.width) { width = $0 }
        })
        .transaction { $0.animation = nil }
        .onAppear { smoothing.update(manager.sensorReadings) }
        .onChange(of: manager.sensorReadings) { smoothing.update($0) }
    }

    @State private var width: CGFloat = 0

    private func rows(_ values: [ThermalReading]) -> some View {
        VStack(spacing: 8) {
            ForEach(
                TelemetryLayout.rows(
                    count: values.count,
                    width: max(TelemetryLayout.minimumTileWidth, Double(width)),
                    minimumTileWidth: values.first?.unit == "°C" ? 108 : TelemetryLayout
                        .minimumTileWidth
                ),
                id: \.lowerBound
            ) { range in
                HStack(spacing: 8) {
                    ForEach(Array(values[range])) { reading in TelemetryTile(reading: reading) }
                }
            }
        }
    }
}

private struct TelemetryTile: View {
    let reading: ThermalReading
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @Environment(\.colorSchemeContrast) private var contrast
    private var color: Color {
        AppTheme.sensorColor(id: reading.id, unit: reading.unit)
    }

    private var title: String {
        switch reading.id {
        case "smc:TM0P":
            return "RAM proximity"
        case "smc:TM0D":
            return "RAM DIMM 0"
        case "smc:TH0a":
            return "Storage A"
        case "smc:TH0b":
            return "Storage B"
        default:
            return reading.name
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: reading.unit == "RPM" ? AppTheme.fanSymbol : "thermometer")
                    .foregroundColor(colorStyle == .colorful ? color : .secondary)
                Text(localizedMessage(title)).lineLimit(1).minimumScaleFactor(0.85)
            }.font(.system(size: 12, weight: .medium))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(MetricFormat.sensorValue(reading))
                    .font(Font(NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .semibold)))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(verbatim: reading.unit).font(.system(size: 10)).foregroundColor(.secondary)

                if reading.unit == "°C" && reading.value >= AppTheme.hotCelsius {
                    Image(systemName: AppTheme.hotSymbol).font(.caption).foregroundColor(AppTheme.critical)
                        .accessibilityHidden(true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(
                colorStyle == .colorful ? color.opacity(contrast == .increased ? 0.06 : 0.09) : Color.primary
                    .opacity(0.025)
            ).cornerRadius(8)
            .help(localizedMessage(reading.name) + "\n" + localizedMessage(reading.source))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(localizedMessage(reading.name))
            .accessibilityValue(
                reading.unit == "RPM" ?
                    localizedMessage("%@ revolutions per minute", String(format: "%.0f", reading.value)) :
                    localizedMessage(
                        "%@ degrees Celsius",
                        String(format: "%.1f", locale: Locale.current, reading.value)
                    )
            )
            .accessibilityHint(reading.unit == "°C" && reading.value >= AppTheme.hotCelsius ? localizedMessage("High temperature") : "")
    }
}
