import AppKit
import SwiftUI

enum HotkeyPermissionActions {
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct PrivacySettingsButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(localizedMessage(title), systemImage: "lock.shield")
        }
    }
}
