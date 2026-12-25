import AppKit
import ApplicationServices
import SwiftUI

/// Asks macOS for a permission, which also adds ReYogaSMC to the privacy list, then opens that list.
enum HotkeyPermissionActions {
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary

        if !AXIsProcessTrustedWithOptions(options) {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    static func requestInputMonitoring() {
        if !CGRequestListenEventAccess() {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        }
    }

    private static func open(_ address: String) {
        if let url = URL(string: address) {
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
