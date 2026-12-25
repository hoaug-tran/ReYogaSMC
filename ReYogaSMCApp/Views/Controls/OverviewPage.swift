import SwiftUI
import AppKit

struct OverviewPage: View {
    @ObservedObject var manager: HardwareManager
    let openBatteryReport: () -> Void
    let openPerformance: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(verbatim: manager.localizedModelName).font(.system(size: 18, weight: .semibold))

                    if manager.modelNeedsOEMNames {
                        ContextHelp(
                            title: manager.modelName,
                            message: "The exact laptop model could not be detected because OpenCore is hiding the firmware product name.\n\nFollow these steps so the app can show the correct model:\n\n1. Open EFI/OC/config.plist and find Misc > Security > ExposeSensitiveData.\n2. Add 0x08 to the current value. For example, 0x06 becomes 0x0E. ProperTree shows plain numbers, so 6 becomes 14.\n3. Save the file and restart the computer.",
                            isWarning: true
                        )
                    }
                }

                Text(localizedMessage(manager.cpuBrand)).font(.system(size: 11)).foregroundColor(.secondary)

                if !manager.modelWarning.isEmpty {
                    SymbolLabel(manager.modelWarning, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 10)).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }

                DriverReleaseNotice(compatibility: manager.driverRelease).font(.system(size: 10))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(AppTheme.surface).cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(NSColor.separatorColor), lineWidth: 0.5))
            ControlSection(
                loc(.overviewSectionTelemetry),
                help: "Only available sensor readings are shown. Memory and storage temperatures require supported SMC sensors."
            ) {
                TelemetrySummary(manager: manager)
            }

            Button(localizedMessage("View sensor details"), action: openPerformance).font(.caption)

            if let live = manager.liveBattery {
                ControlSection(loc(.overviewSectionBattery)) {
                    HStack(spacing: 12) {
                        BatteryChargeBadge(live: live)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(localizedMessage(live.state)).font(.system(size: 12, weight: .medium))
                            Text(BatteryValueFormat.powerSource(live)).font(.caption).foregroundColor(.secondary)
                        }

                        Spacer(minLength: 0)
                        Button(action: { openBatteryReport() }) { AnimatedSymbol("chevron.right") }
                            .buttonStyle(FeedbackButtonStyle()).help(loc(.overviewBatteryReportHelp))
                            .accessibilityLabel(loc(.overviewBatteryOpenReport))
                    }
                    .help(
                        BatteryValueFormat.capacityText(live.currentCapacity) + " / " + BatteryValueFormat
                            .capacityText(live.maximumCapacity) + "\n" +
                            (live.healthPercent
                                .map { String(format: loc(.retainedFormat), $0) } ?? loc(.commonUnavailable))
                    )
                }
            }

            if manager.hasOverDrive {
                ControlSection(loc(.deviceDisplayOverdrive)) {
                    ControlFeatureRow(
                        manager,
                        .deviceDisplayOverdrive,
                        "DisplayOverDrive",
                        "display",
                        manager.isOverDriveOn,
                        true
                    ) { manager.toggleOverDrive() }
                }
            }

            if manager.hasPowerProfiles {
                profile

                if !manager.powerProfileError.isEmpty {
                    Text(localizedMessage(manager.powerProfileError)).font(.caption).foregroundColor(.orange)
                }

                if !manager.powerProfilesReady || manager.powerProfile == 0 || !manager.powerProfileError.isEmpty {
                    Text(localizedMessage("Power profile readback unavailable. Refresh to retry."))
                        .font(.caption).foregroundColor(.secondary)
                    Button(localizedMessage("Retry")) { manager.refreshAll() }
                }
            }
        }
    }

    private var profile: some View {
        ControlSection(loc(.overviewSectionProfiles)) {
            ProfileSelector(manager: manager)
        }
    }
}

struct ProfileSelector: View {
    @ObservedObject var manager: HardwareManager
    @Environment(\.colorSchemeContrast) private var contrast
    private var modes: [(Int, String, String)] {
        var items: [(Int, String, String)] = [
            (PowerProfileID.quiet, loc(.profileQuiet), "leaf.fill"),
            (PowerProfileID.balanced, loc(.profileBalanced), "speedometer"),
            (PowerProfileID.performance, loc(.profilePerformance), "flame.fill")
        ]

        if manager.supportsCustomThermalMode {
            items.append((PowerProfileID.custom, localizedMessage("Custom"), "slider.horizontal.3"))
        }

        return items
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(modes, id: \.0) { mode in
                Button(action: { manager.setPowerProfile(mode.0) }) {
                    HStack(spacing: 6) {
                        AnimatedSymbol(mode.2).font(.system(size: 14, weight: .semibold))
                        Text(mode.1).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    }.padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 38)
                        .foregroundColor(manager.powerProfile == mode.0 ? .white : .primary)
                        .background(background(mode.0))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(FeedbackButtonStyle())
                    .accessibilityLabel(mode.1)
                    .accessibilityAddTraits(manager.powerProfile == mode.0 ? .isSelected : [])
                    .accessibilityValue(localizedMessage(manager.powerProfile == mode.0 ? "Selected" : "Not selected"))
            }
        }
        .disabled(!manager.powerProfilesReady || manager.applyingControl == "SmartFanMode")
    }

    private func background(_ mode: Int) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(manager.powerProfile == mode ? AppTheme.profile(mode) : Color.primary.opacity(0.035))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        manager.powerProfile == mode ? AppTheme.profile(mode) : Color.primary
                            .opacity(contrast == .increased ? 0.5 : 0.12),
                        lineWidth: 1
                    )
            )
            .modifier(StateAnimation(value: manager.powerProfile == mode))
    }
}
