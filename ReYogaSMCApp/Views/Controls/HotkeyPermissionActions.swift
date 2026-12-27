// SPDX-License-Identifier: GPL-2.0-only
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

/// macOS asks to quit and reopen an app after a privacy permission changes, but does not reopen ReYogaSMC,
/// which runs without a Dock icon. A quit Apple event without a logout, restart or shutdown reason, received
/// while a permission was missing at launch, is taken as that request, and the app opens itself again.
enum PrivacyRelaunch {
    /// Polls of the exiting process, 0.2 seconds apart, before the relauncher gives up.
    static let exitPollLimit = 50
    /// `keyAEQuitReason` ('why?') from AERegistry.h, which Swift does not import.
    static let quitReasonKeyword: AEKeyword = 0x7768_793F

    static func permissionsMissing() -> Bool {
        !AXIsProcessTrusted() || !CGPreflightListenEventAccess()
    }

    static func isPermissionQuit(_ event: NSAppleEventDescriptor?, permissionMissingAtLaunch: Bool) -> Bool {
        guard permissionMissingAtLaunch, let event = event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication)
        else {
            return false
        }

        let reason = quitReasonKeyword

        return event.attributeDescriptor(forKeyword: reason) == nil && event.paramDescriptor(forKeyword: reason) == nil
    }

    /// Starts a shell that waits for this process to exit, then opens the bundle again.
    static func scheduleRelaunch(bundlePath: String, processID: Int32) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt \(exitPollLimit) ]; do sleep 0.2; i=$((i+1)); done; " +
                "exec /usr/bin/open \"$2\"",
            "sh",
            String(processID),
            bundlePath
        ]

        do {
            try process.run()

            return true
        } catch {
            return false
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
