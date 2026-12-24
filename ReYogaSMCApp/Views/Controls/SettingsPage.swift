import SwiftUI
import AppKit
import ServiceManagement
import ApplicationServices

struct SettingsPage: View {
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @ObservedObject var manager: HardwareManager
    @ObservedObject private var preferences = ReYogaPreferences.shared
    let actions: HardwareControlsActions
    @State private var accessibility = AXIsProcessTrusted()
    @State private var inputMonitoring = CGPreflightListenEventAccess()

    init(manager: HardwareManager, actions: HardwareControlsActions) {
        self.manager = manager
        self.actions = actions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ControlSection(
                localizedMessage("Appearance and language"),
                help: "Adds gentle color to sensors and charts. Warning colors remain active in both styles."
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker(localizedMessage("Language"), selection: Binding(
                        get: { preferences.language }, set: { preferences.setLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases, id: \.self) { language in
                            Text(verbatim: language.title).tag(language)
                        }
                    }

                    if preferences.languageChangePending {
                        Text(
                            localizedMessage(
                                "The language changes the next time you open ReYogaSMC. Active controls are not interrupted."
                            )
                        )
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()
                    HStack(spacing: 5) {
                        Text(localizedMessage("Color style")).font(.system(size: 12, weight: .medium))
                    }

                    Picker(localizedMessage("Color style"), selection: $colorStyle) {
                        Text(localizedMessage("Subtle")).tag(AppTheme.ColorStyle.subtle)
                        Text(localizedMessage("Colorful")).tag(AppTheme.ColorStyle.colorful)
                    }.pickerStyle(SegmentedPickerStyle()).labelsHidden()
                        .accessibilityLabel(localizedMessage("Color style"))
                }.padding(.vertical, 4)
            }

            ControlSection(loc(.settingsStartupHeader), help: loc(.settingsStartupDescription)) {
                VStack(alignment: .leading, spacing: 6) {
                    settingsToggle(loc(.settingsStartAtLogin), value: Binding(
                        get: { preferences.startAtLogin }, set: { preferences.setStartAtLogin($0) }
                    ))
                    Divider()
                    settingsToggle(localizedMessage("Hide window when logging in"), value: Binding(
                        get: { preferences.hideOnLogin }, set: { preferences.setHideOnLogin($0) }
                    ))
                    .disabled(!preferences.startAtLogin)
                    Text(
                        localizedMessage(
                            "Keeps ReYogaSMC in the menu bar at login. Opening the app yourself still shows its window."
                        )
                    )
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)

                    if !preferences.loginStatus.isEmpty {
                        Text(localizedMessage(preferences.loginStatus)).font(.caption).fixedSize(
                            horizontal: false,
                            vertical: true
                        )

                        if #available(macOS 13.0, *) {
                            Button(localizedMessage("Open Login Items...")) {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                        }
                    }
                }.padding(.vertical, 4)
            }

            ControlSection(
                loc(.settingsUpdatesHeader),
                help: loc(.settingsAutoUpdatesDesc) + "\n\n" +
                    localizedMessage(
                        "Verifies the release signature, backs up the app and EFI driver, then replaces both after administrator approval. OpenCore Vault targets require manual maintenance. A restart loads the new driver."
                    )
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    ReportValueRow(localizedMessage("Installed app"), manager.appBuild)
                    ReportValueRow(
                        localizedMessage("Loaded driver"),
                        manager.driverVersion == "Unavailable" ? loc(.commonUnavailable) : manager.driverVersion
                    )
                    Divider().padding(.vertical, 2)
                    settingsToggle(loc(.settingsAutoUpdates), value: Binding(
                        get: { preferences.automaticUpdates }, set: { preferences.setAutomaticUpdates($0) }
                    ))
                    HStack(spacing: 10) {
                        Button(loc(.settingsCheckNow)) { preferences.checkForUpdates(manual: true) }
                            .disabled(preferences.checking)

                        if preferences.checking {
                            ProgressView().controlSize(.small)
                        }

                        if let url = preferences
                            .releaseURL {
                            Button(loc(.settingsViewRelease)) { NSWorkspace.shared.open(url) }
                        }
                    }

                    if !preferences.updateStatus.isEmpty {
                        Text(localizedMessage(preferences.updateStatus)).font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let date = preferences.lastUpdateCheck {
                        HStack(spacing: 4) {
                            Text(localizedMessage("Last checked:"))
                            Text(date, style: .date)
                            Text(date, style: .time)
                        }.font(.caption).foregroundColor(.secondary).accessibilityElement(children: .combine)
                    }

                    Divider().padding(.vertical, 2)
                    UpdateControlsView(loadedDriver: manager.driverVersion)
                }.padding(.vertical, 4)
            }

            permissionsSection
            ControlSection(loc(.settingsLoggingHeader), help: loc(.settingsDetailedLoggingDesc)) {
                settingsToggle(loc(.settingsDetailedLogging), value: Binding(
                    get: { manager.detailedLogging }, set: { manager.setDetailedLogging($0) }
                ))
            }

            if manager.hasSpeakerMuteLED {
                ControlSection(localizedMessage("Compatibility")) {
                    VStack(alignment: .leading, spacing: 6) {
                        settingsToggle(loc(.lightingSpeakerMuteLed), value: Binding(
                            get: { manager.syncSpeakerMuteLED }, set: { manager.setSyncSpeakerMuteLED($0) }
                        ))
                        Text(
                            localizedMessage(
                                "Enabled by default. Disable only if another driver manages the speaker mute LED."
                            )
                        )
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 4)
                }
            }

            ControlSection(loc(.settingsShortcutsHeader)) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(loc(.settingsResetShortcutsTitle)).font(.system(size: 12, weight: .medium))
                        Text(loc(.settingsResetShortcutsDesc)).font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                    Button(loc(.settingsResetShortcutsButton)) { confirmShortcutReset() }
                }.padding(.vertical, 6)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !ReYogaConstants.isRendering else {
                return
            }

            accessibility = AXIsProcessTrusted()
            inputMonitoring = CGPreflightListenEventAccess()
        }
    }

    var permissionsSection: some View {
        ControlSection(
            localizedMessage("Permissions"),
            help: localizedMessage(
                "Accessibility is required for key remapping. Input Monitoring enables optional HID keys and USB RGB access. These permissions do not control system monitoring."
            )
        ) {
            HStack {
                Text(localizedMessage("Key remapping")).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(localizedMessage(accessibility ? "Granted" : "Required"))
                    .font(.caption).foregroundColor(.secondary)
                PrivacySettingsButton(title: "Accessibility") { HotkeyPermissionActions.openAccessibilitySettings() }
            }.padding(.vertical, 6)
            Divider()
            HStack {
                Text(localizedMessage("Extra keys and USB RGB")).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(localizedMessage(inputMonitoring ? "Granted" : "Optional"))
                    .font(.caption).foregroundColor(.secondary)
                PrivacySettingsButton(title: "Input Monitoring") {
                    HotkeyPermissionActions.openInputMonitoringSettings()
                }
            }.padding(.vertical, 6)
        }
    }

    #if DEBUG
        static func preview(manager: HardwareManager, actions: HardwareControlsActions, granted: Bool) -> SettingsPage {
            var page = SettingsPage(manager: manager, actions: actions)
            page._accessibility = State(initialValue: granted)
            page._inputMonitoring = State(initialValue: granted)

            return page
        }
    #endif

    private func settingsToggle(_ title: String, value: Binding<Bool>) -> some View {
        Toggle(title, isOn: value).font(.system(size: 12, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }

    private func confirmShortcutReset() {
        let alert = NSAlert()
        alert.messageText = localizedMessage("Reset keyboard shortcuts?")
        alert
            .informativeText =
            localizedMessage(
                "Your custom key mappings will be replaced with the defaults. Hardware settings are not changed."
            )
        alert.addButton(withTitle: loc(.settingsResetShortcutsButton))
        alert.addButton(withTitle: localizedMessage("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        actions.resetShortcuts()
        showOSDRaw(localizedMessage("Shortcuts reset to defaults"))
    }
}
