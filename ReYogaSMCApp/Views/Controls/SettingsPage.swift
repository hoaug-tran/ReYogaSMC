// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit
import ServiceManagement

struct SettingsPage: View {
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @AppStorage(AppTheme.translucentWindowKey) private var translucentWindow = true
    @ObservedObject var manager: HardwareManager
    @ObservedObject private var preferences = ReYogaPreferences.shared
    let actions: HardwareControlsActions
    @ObservedObject var updater: UpdateCoordinator
    // Fixture override; the live page reads permission state from the hotkey manager.
    private var previewGranted: Bool?

    init(manager: HardwareManager, actions: HardwareControlsActions, updater: UpdateCoordinator) {
        self.manager = manager
        self.actions = actions
        self.updater = updater
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ControlSection(
                localizedMessage("Appearance and language"),
                help: "Appearance sets light or dark mode for this app. Colorful adds color to sensors, charts and sidebar icons; warning colors stay on in both styles."
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    // Before macOS 26 a picker in a VStack fills the row; fixedSize keeps it at its content width.
                    HStack {
                        Text(localizedMessage("Language")).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(localizedMessage("Language"), selection: Binding(
                            get: { preferences.language }, set: { preferences.setLanguage($0) }
                        )) {
                            ForEach(AppLanguage.allCases, id: \.self) { language in
                                Text(verbatim: language.title).tag(language)
                            }
                        }
                        .labelsHidden().fixedSize()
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
                    HStack {
                        Text(localizedMessage("Appearance")).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(localizedMessage("Appearance"), selection: Binding(
                            get: { preferences.appearance },
                            set: { appearance in
                                preferences.setAppearance(appearance)
                                appearance.apply()
                            }
                        )) {
                            ForEach(AppAppearance.allCases, id: \.self) { appearance in
                                Text(appearance.title).tag(appearance)
                            }
                        }.pickerStyle(SegmentedPickerStyle()).labelsHidden().fixedSize()
                            .accessibilityLabel(localizedMessage("Appearance"))
                    }
                    Divider()
                    HStack {
                        Text(localizedMessage("Color style")).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(localizedMessage("Color style"), selection: $colorStyle) {
                            Text(localizedMessage("Subtle")).tag(AppTheme.ColorStyle.subtle)
                            Text(localizedMessage("Colorful")).tag(AppTheme.ColorStyle.colorful)
                        }.pickerStyle(SegmentedPickerStyle()).labelsHidden().fixedSize()
                            .accessibilityLabel(localizedMessage("Color style"))
                    }
                    Divider()
                    settingsToggle(localizedMessage("Translucent window"), value: $translucentWindow)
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
                    HStack {
                        Text(localizedMessage("Update channel")).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 12)
                        Picker(localizedMessage("Update channel"), selection: Binding(
                            get: { preferences.updateChannel }, set: { preferences.setUpdateChannel($0) }
                        )) {
                            Text(localizedMessage("Releases")).tag(UpdateChannel.stable)
                            Text(localizedMessage("Pre-releases")).tag(UpdateChannel.prerelease)
                        }.pickerStyle(SegmentedPickerStyle()).labelsHidden().fixedSize()
                            .accessibilityLabel(localizedMessage("Update channel"))
                    }

                    if preferences.updateChannel == .prerelease {
                        Text(
                            localizedMessage(
                                "Pre-releases get less testing. Download them from the release page; Prepare update installs releases only."
                            )
                        )
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }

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
                    UpdateControlsView(loadedDriver: manager.driverReleaseVersion, updater: updater)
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
    }

    private var accessibility: Bool { previewGranted ?? manager.hasAccessibilityPermission }
    private var inputMonitoring: Bool { previewGranted ?? manager.hasInputMonitoringPermission }

    var permissionsSection: some View {
        ControlSection(
            localizedMessage("Permissions"),
            help: localizedMessage(
                "Accessibility is required for key remapping. Input Monitoring enables optional HID keys and USB RGB access. These permissions do not control system monitoring."
            )
        ) {
            permissionRow(
                title: "Key remapping",
                permission: "Accessibility",
                granted: accessibility,
                missing: "Required"
            ) { HotkeyPermissionActions.requestAccessibility() }
            Divider()
            permissionRow(
                title: "Extra keys and USB RGB",
                permission: "Input Monitoring",
                granted: inputMonitoring,
                missing: "Optional"
            ) { HotkeyPermissionActions.requestInputMonitoring() }

            if !accessibility || !inputMonitoring {
                Text(localizedMessage(
                    "Already on in System Settings? Each update changes the app signature, so remove ReYogaSMC with the minus button and add it again."
                ))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            }
        }
    }

    /// A granted permission shows a check mark and needs no button; a missing one links to its privacy pane.
    private func permissionRow(
        title: String,
        permission: String,
        granted: Bool,
        missing: String,
        open: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(localizedMessage(title)).font(.system(size: 12, weight: .medium))
                Text(localizedMessage(permission)).font(.caption).foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            if granted {
                Label(localizedMessage("Granted"), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundColor(AppTheme.connected)
            } else {
                Text(localizedMessage(missing)).font(.caption).foregroundColor(.secondary)
                PrivacySettingsButton(title: "Open Settings", action: open)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    #if DEBUG
        static func preview(manager: HardwareManager, actions: HardwareControlsActions, granted: Bool) -> SettingsPage {
            var page = SettingsPage(manager: manager, actions: actions, updater: UpdateCoordinator())
            page.previewGranted = granted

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
