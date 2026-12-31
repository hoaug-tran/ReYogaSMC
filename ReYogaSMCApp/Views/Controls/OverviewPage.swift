// SPDX-License-Identifier: GPL-2.0-only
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

                if manager.settingsIdentityUnavailable {
                    SymbolLabel(
                        localizedMessage("Settings are not kept after a restart: the driver reports no hardware identity."),
                        systemImage: "exclamationmark.triangle"
                    )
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

            // Firmware applies and keeps the AI Engine only in Balanced, so other profiles hide it.
            if manager.hasAIEngine && manager.powerProfile == PowerProfileID.balanced {
                AIEngineBranch(manager: manager)
            }

            if manager.powerProfile == PowerProfileID.custom {
                Text(localizedMessage(
                    "Custom has its own CPU limits and fan curve, set in Tuning."
                ))
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            }

            if let note = adapterNote {
                Text(localizedMessage(note))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            Divider().padding(.vertical, 8)
            PowerSourceProfiles(manager: manager)
        }
    }

    /// Firmware that reports adapter power runs Performance and Custom as Balanced without a
    /// full-power adapter while still reading back the requested profile.
    private var adapterNote: String? {
        guard let fullPower = manager.adapterFullPower, let external = manager.liveBattery?.externalPower else {
            return nil
        }

        if !external {
            switch manager.powerProfile {
            case PowerProfileID.performance:
                return "Firmware runs Balanced on battery. Performance stays selected and runs again on the adapter."
            case PowerProfileID.custom:
                return "Firmware runs Balanced on battery. Custom stays selected and runs again on the adapter."
            default:
                return "On battery, firmware runs Performance and Custom as Balanced. Connect the adapter to use them."
            }
        }

        return fullPower ? nil :
            "This adapter is below full power, so firmware may run Performance and Custom as Balanced."
    }
}

/// Profiles selected when the adapter is connected or removed, as one grouped list of two rows
/// with a pop-up menu each, so the section stays compact under the profile buttons.
private struct PowerSourceProfiles: View {
    @ObservedObject var manager: HardwareManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localizedMessage("Switch profile when the adapter is connected or removed"))
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                PowerSourceProfileRow(manager: manager, onBattery: false)
                Divider().padding(.leading, 40)
                PowerSourceProfileRow(manager: manager, onBattery: true)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
        .disabled(!manager.powerProfilesReady)
    }
}

/// One power source: its icon and name, and a pop-up menu of the profile to select; "Keep current"
/// leaves the profile alone. Firmware runs Performance and Custom as Balanced on battery, so the
/// battery menu leaves them out.
private struct PowerSourceProfileRow: View {
    @ObservedObject var manager: HardwareManager
    let onBattery: Bool
    private static let keepCurrent = 0

    private var saved: Int? {
        onBattery ? manager.profileOnBattery : manager.profileOnAdapter
    }

    private var choices: [Int] {
        var modes = Array(PowerProfileID.standard)

        if manager.supportsCustomThermalMode {
            modes.append(PowerProfileID.custom)
        }

        if onBattery && manager.adapterFullPower != nil {
            modes.removeAll(where: PowerProfileID.needsAdapter)
        }

        if let saved = saved, !modes.contains(saved) {
            modes.append(saved)
        }

        return modes
    }

    private var title: String {
        localizedMessage(onBattery ? "On battery" : "On adapter")
    }

    private var tint: Color {
        saved.map(AppTheme.profile) ?? .secondary
    }

    var body: some View {
        HStack(spacing: 10) {
            AnimatedSymbol(onBattery ? "battery.100" : "powerplug")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.14)))
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 12)
            Picker(
                title,
                selection: Binding(
                    get: { saved ?? Self.keepCurrent },
                    set: { manager.setPowerSourceProfile(onBattery: onBattery, $0 == Self.keepCurrent ? nil : $0) }
                )
            ) {
                Text(localizedMessage("Keep current")).tag(Self.keepCurrent)
                Divider()

                ForEach(choices, id: \.self) { mode in
                    Text(localizedMessage(controlValueLabel("SmartFanMode", target: mode))).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(MenuPickerStyle())
            .fixedSize()
            .accessibilityLabel(title)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}

/// The AI Engine is a sub-mode of Balanced, so a connector joins it to the Balanced button in Balanced's color.
private struct AIEngineBranch: View {
    @ObservedObject var manager: HardwareManager
    private let tint = AppTheme.profile(PowerProfileID.balanced)
    private let buttonSpacing: CGFloat = 8
    private var available: Bool {
        manager.featureStatus["AIEngine"]?.available == true
    }

    var body: some View {
        VStack(spacing: 0) {
            connector
            panel
        }
    }

    private var connector: some View {
        GeometryReader { geometry in
            let count = CGFloat(manager.supportsCustomThermalMode ? 4 : 3)
            let width = (geometry.size.width - buttonSpacing * (count - 1)) / count
            Capsule().fill(tint.opacity(0.55))
                .frame(width: 2, height: 10)
                .position(x: width * 1.5 + buttonSpacing, y: 5)
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private var panel: some View {
        HStack(spacing: 10) {
            AnimatedSymbol("sparkles").font(.system(size: 13, weight: .semibold))
                .foregroundColor(manager.isAIEngineOn ? tint : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(loc(.profileAIEngine)).font(.system(size: 12, weight: .semibold))
                Text(localizedMessage(available
                        ? "Raises CPU and GPU power when needed. Firmware turns it off when the profile changes; it is turned on again each time Balanced runs."
                        : manager.featureStatus["AIEngine"]?.reason ?? "No verified interface on this device"))
                    .font(.system(size: 11)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(loc(.profileAIEngine), isOn: Binding(get: { manager.displayedState("AIEngine", manager.isAIEngineOn) }, set: { enabled in
                guard enabled, !ReYogaConstants.isRendering else {
                    manager.toggleAIEngine()

                    return
                }

                ControlRiskConfirmation.ask(ControlRiskConfirmation.aiEngineAlert()) {
                    // The state or profile can change while the question is open.
                    if !manager.isAIEngineOn, manager.featureStatus["AIEngine"]?.available == true {
                        manager.toggleAIEngine()
                    }
                }
            }))
            .labelsHidden().toggleStyle(SwitchToggleStyle()).accentColor(tint)
            .disabled(!available)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.35), lineWidth: 1))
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
                        .foregroundColor(manager.selectedPowerProfile == mode.0 ? .white : .primary)
                        .background(background(mode.0))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(FeedbackButtonStyle())
                    .disabled(!manager.isProfileAvailable(mode.0))
                    .opacity(manager.isProfileAvailable(mode.0) ? 1 : 0.45)
                    .accessibilityLabel(mode.1)
                    .accessibilityAddTraits(manager.selectedPowerProfile == mode.0 ? .isSelected : [])
                    .accessibilityValue(localizedMessage(manager.selectedPowerProfile == mode.0 ? "Selected" : "Not selected"))
            }
        }
        .disabled(!manager.powerProfilesReady)
    }

    private func background(_ mode: Int) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(manager.selectedPowerProfile == mode ? AppTheme.profile(mode) : Color.primary.opacity(0.035))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        manager.selectedPowerProfile == mode ? AppTheme.profile(mode) : Color.primary
                            .opacity(contrast == .increased ? 0.5 : 0.12),
                        lineWidth: 1
                    )
            )
            .modifier(StateAnimation(value: manager.selectedPowerProfile == mode))
    }
}
