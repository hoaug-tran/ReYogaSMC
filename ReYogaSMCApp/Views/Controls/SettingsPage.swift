import SwiftUI
import AppKit

struct SettingsPage: View {
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @ObservedObject var manager: HardwareManager
    @ObservedObject private var preferences = ReYogaPreferences.shared
    let actions: HardwareControlsActions
    init(manager: HardwareManager, actions: HardwareControlsActions) {
        self.manager = manager; self.actions = actions
    }
    var body: some View {
        let prefs = preferences
        return VStack(alignment: .leading, spacing: 18) {
            ControlSection(localizedMessage("Appearance")) {
                Picker(localizedMessage("Color style"), selection: $colorStyle) {
                    Text(localizedMessage("Subtle")).tag(AppTheme.ColorStyle.subtle)
                    Text(localizedMessage("Colorful")).tag(AppTheme.ColorStyle.colorful)
                }.pickerStyle(SegmentedPickerStyle())
                    .accessibilityLabel(localizedMessage("Color style"))
                Text(localizedMessage("Adds gentle color to sensors and charts. Warning colors remain active in both styles."))
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            ControlSection(loc(.settingsStartupHeader), help: loc(.settingsStartupDescription)) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(loc(.settingsStartAtLogin), isOn: Binding(get: { prefs.startAtLogin }, set: { prefs.setStartAtLogin($0) }))
                        .font(.system(size: 12, weight: .medium))
                    VStack(alignment: .leading, spacing: 8) {
                        if !prefs.loginStatus.isEmpty { Text(localizedMessage(prefs.loginStatus)) }
                    }.font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
                }.padding(.vertical, 4)
            }
            ControlSection(loc(.settingsUpdatesHeader), help: loc(.settingsAutoUpdatesDesc)) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(loc(.settingsAutoUpdates), isOn: Binding(get: { prefs.automaticUpdates }, set: { prefs.setAutomaticUpdates($0) }))
                        .font(.system(size: 12, weight: .medium))
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Button(loc(.settingsCheckNow)) { prefs.checkForUpdates(manual: true) }.disabled(prefs.checking)
                            if let url = prefs.releaseURL { Button(loc(.settingsViewRelease)) { NSWorkspace.shared.open(url) } }
                        }
                        if !prefs.updateStatus.isEmpty {
                            Text(localizedMessage(prefs.updateStatus)).font(.caption).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        DriverInstallationView(appVersion: manager.appBuild, loadedDriver: manager.driverVersion)
                        UpdateControlsView(loadedDriver: manager.driverVersion)
                    }.padding(.leading, 20)
                }.padding(.vertical, 4)
            }
            ControlSection(loc(.settingsLoggingHeader), help: loc(.settingsDetailedLoggingDesc)) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(loc(.settingsDetailedLogging), isOn: Binding(get: { manager.detailedLogging }, set: { manager.setDetailedLogging($0) }))
                        .font(.system(size: 12, weight: .medium))
                }.padding(.vertical, 4)
            }
            if manager.hasSpeakerMuteLED {
                ControlSection(localizedMessage("Compatibility")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(loc(.lightingSpeakerMuteLed), isOn: Binding(
                            get: { manager.syncSpeakerMuteLED },
                            set: { manager.setSyncSpeakerMuteLED($0) }
                        )).font(.system(size: 12, weight: .medium))
                        Text(localizedMessage("Enabled by default. Disable only if another driver manages the ThinkPad speaker mute LED."))
                            .font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 4)
                }
            }
            ControlSection(loc(.settingsShortcutsHeader)) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc(.settingsResetShortcutsTitle)).font(.system(size: 12, weight: .medium))
                        Text(loc(.settingsResetShortcutsDesc)).font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(loc(.settingsResetShortcutsButton)) {
                        actions.resetShortcuts()
                        showOSDRaw(localizedMessage("Shortcuts reset to defaults"))
                    }
                }.padding(.vertical, 4)
            }
        }
    }
}
