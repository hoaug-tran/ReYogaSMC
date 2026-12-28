// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit
import Combine

enum BatteryValueFormat {
    static func chargeColor(_ live: LiveBatterySnapshot, lowPowerMode: Bool = false) -> Color {
        guard live.installed != false, let percent = live.percent else {
            return .secondary
        }

        if percent < 20 {
            return AppTheme.batteryProgressColor(percent)
        }

        if lowPowerMode {
            return AppTheme.warning
        }

        if live.charging == true {
            return AppTheme.connected
        }

        return AppTheme.batteryProgressColor(percent)
    }

    static func lowPowerModeEnabled() -> Bool {
        if #available(macOS 12.0, *) {
            return ProcessInfo.processInfo.isLowPowerModeEnabled
        }

        return false
    }

    static func powerStateChanges() -> AnyPublisher<Notification, Never> {
        if #available(macOS 12.0, *) {
            return NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: RunLoop.main).eraseToAnyPublisher()
        }

        return Empty().eraseToAnyPublisher()
    }

    static func powerSource(_ live: LiveBatterySnapshot) -> String {
        live.externalPower == true ? loc(.batteryAcAdapter) : live
            .externalPower == false ? loc(.sidebarTabBattery) : loc(.commonUnavailable)
    }

    static func capacityText(_ value: Int?) -> String {
        value.map { localizedMessage(
            "%@ mAh",
            String(describing: NumberFormatter.localizedString(from: NSNumber(value: $0), number: .decimal))
        ) } ?? loc(.commonUnavailable)
    }

    static func minutesText(_ value: Int?) -> String {
        value
            .map { localizedMessage("%@ h %@ min", String(describing: $0 / 60), String(describing: $0 % 60)) } ??
            loc(.commonUnavailable)
    }

    static func batteryStateIcon(_ live: LiveBatterySnapshot) -> String {
        if live.installed == false {
            return "battery.0"
        }

        if live.charging == true {
            return "bolt.fill"
        }

        if live.fullyCharged == true {
            return "checkmark.circle.fill"
        }

        if let current = live.milliamps, current < 0 {
            return "arrow.down.circle"
        }

        if live.externalPower == true && live.charging == false {
            return "pause.circle"
        }

        return "questionmark.circle"
    }
}

struct BatteryHero: View {
    let live: LiveBatterySnapshot
    @State private var lowPowerMode = BatteryValueFormat.lowPowerModeEnabled()
    var body: some View {
        let barColor = BatteryValueFormat.chargeColor(live, lowPowerMode: lowPowerMode)

        return HStack(spacing: 20) {
            ZStack {
                Circle().stroke(barColor.opacity(0.12), lineWidth: 5)
                Circle().trim(from: 0, to: CGFloat(live.percent ?? 0) / 100)
                    .stroke(barColor, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(localizedMessage(live.percent.map { "\($0)%" } ?? "-")).font(.system(
                    size: 18,
                    weight: .semibold,
                    design: .rounded
                ))
                .foregroundColor(barColor)
            }.frame(width: 56, height: 56).accessibilityElement(children: .ignore)
                .accessibilityLabel(loc(.batteryCharge)).accessibilityValue(localizedMessage(live.percent.map { String(
                    format: loc(.percentFormat),
                    $0
                ) } ?? loc(.commonUnavailable)))
            VStack(alignment: .leading, spacing: 6) {
                SymbolLabel(live.state, systemImage: BatteryValueFormat.batteryStateIcon(live))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(live.charging == true ? AppTheme.connected : .primary)
                Text(localizedMessage(BatteryValueFormat.powerSource(live))).font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text(localizedMessage(live.deviceName ?? "System battery")).font(.caption).foregroundColor(.secondary)

                if lowPowerMode {
                    SymbolLabel("Low Power Mode", systemImage: "leaf.fill").font(.caption)
                        .foregroundColor(AppTheme.warning)
                }
            }

            Spacer(minLength: 0)
        }.padding(.vertical, 4)
            .onReceive(BatteryValueFormat.powerStateChanges()) { _ in
                lowPowerMode = BatteryValueFormat.lowPowerModeEnabled()
            }
    }
}

struct BatteryChargeBadge: View {
    let live: LiveBatterySnapshot
    @State private var lowPowerMode = BatteryValueFormat.lowPowerModeEnabled()
    @Environment(\.colorSchemeContrast) private var contrast
    private var color: Color {
        BatteryValueFormat.chargeColor(live, lowPowerMode: lowPowerMode)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: lowPowerMode ? "leaf.fill" : BatteryValueFormat.batteryStateIcon(live))
                .font(.system(size: 15))
            Text(live.percent.map { String(format: "%d%%", $0) } ?? loc(.commonUnavailable))
                .font(.system(size: 20, weight: .semibold, design: .monospaced))
        }
        .foregroundColor(color).padding(.horizontal, 8).padding(.vertical, 6)
        .background(color.opacity(contrast == .increased ? 0.06 : 0.10)).cornerRadius(8)
        .help(localizedMessage(lowPowerMode ? "Low Power Mode" : live.state))
        .accessibilityElement(children: .ignore).accessibilityLabel(loc(.batteryCharge))
        .accessibilityValue(live.percent.map { String(format: loc(.percentFormat), $0) } ?? loc(.commonUnavailable))
        .accessibilityHint(lowPowerMode ? localizedMessage("Low Power Mode") : localizedMessage(live.state))
        .onReceive(BatteryValueFormat.powerStateChanges()) { _ in
            lowPowerMode = BatteryValueFormat.lowPowerModeEnabled()
        }
    }
}
