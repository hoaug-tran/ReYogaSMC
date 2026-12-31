// SPDX-License-Identifier: GPL-2.0-only
import AppKit

/// Asks before a risky change and runs the action only after Continue.
/// The question is a sheet, so telemetry and a running curve go on while it is open.
enum ControlRiskConfirmation {
    static func cpuLimitAlert(_ name: String, value: String) -> NSAlert {
        makeAlert(
            localizedMessage("Set CPU limit “%@” to %@?", name, value),
            message: localizedMessage(
                "Higher limits can increase heat, fan noise and battery drain, and some laptops cut power without warning when the combined CPU and GPU power is too high. If the laptop shuts down, keep the firmware defaults. Lower limits can reduce performance. Only firmware-supported values are accepted. Reset restores the values saved before your edits in this power profile."
            )
        )
    }

    static func aiEngineAlert() -> NSAlert {
        makeAlert(
            localizedMessage("Turn on AI Engine?"),
            message: localizedMessage(
                "AI Engine raises CPU and GPU power under load. Some laptops cut power without warning when the combined power is too high. If the laptop shuts down, turn AI Engine off and keep it off."
            )
        )
    }

    static func manualFanAlert() -> NSAlert {
        makeAlert(
            localizedMessage("Override automatic cooling?"),
            message: localizedMessage(
                "Manual fan levels and custom curves can reduce cooling and cause overheating or shutdown. Keep temperature monitoring active. Auto returns control to firmware; failed recovery is reported and blocks further curve writes."
            )
        )
    }

    static func ask(_ alert: NSAlert, then action: @escaping () -> Void) {
        // The main window skips popovers and panels, and is nil while another app is active.
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            if alert.runModal() == .alertFirstButtonReturn {
                action()
            }

            return
        }

        guard window.attachedSheet == nil else {
            return
        }

        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                action()
            }
        }
    }

    /// Blocks until answered, for a file panel flow that continues with the answer.
    static func confirm(_ title: String, message: String) -> Bool {
        makeAlert(localizedMessage(title), message: localizedMessage(message)).runModal() == .alertFirstButtonReturn
    }

    private static func makeAlert(_ title: String, message: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: localizedMessage("Continue"))
        alert.addButton(withTitle: localizedMessage("Cancel"))

        return alert
    }
}
