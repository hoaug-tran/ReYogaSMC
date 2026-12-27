// SPDX-License-Identifier: GPL-2.0-only
import AppKit

/// Presents confirmation for manual fan control before handing the action back to its owner.
enum ControlRiskConfirmation {
    static func fanMinimum() -> Bool {
        confirm(
            "Change fan minimum?",
            message: "This raises the minimum over the factory cooling curve; it does not set an unrestricted fixed speed. Higher minima increase fan noise and power use. Restore Auto returns control to the factory curve."
        )
    }

    static func cpuPower() -> Bool {
        confirm(
            "Change CPU power limits?",
            message: "Higher limits can increase heat, fan noise and battery drain, and some laptops cut power without warning when the combined CPU and GPU power is too high. If the laptop shuts down, keep the firmware defaults. Lower limits can reduce performance. Only firmware-supported values are accepted. Reset restores the values saved before your edits in this power profile."
        )
    }

    static func aiEngine() -> Bool {
        confirm(
            "Turn on AI Engine?",
            message: "AI Engine raises CPU and GPU power under load. Some laptops cut power without warning when the combined power is too high. If the laptop shuts down, turn AI Engine off and keep it off."
        )
    }

    static func manualFan() -> Bool {
        confirm(
            "Override automatic cooling?",
            message: "Manual fan levels and custom curves can reduce cooling and cause overheating or shutdown. Keep temperature monitoring active. Auto returns control to firmware; failed recovery is reported and blocks further curve writes."
        )
    }

    static func confirm(_ title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localizedMessage(title)
        alert.informativeText = localizedMessage(message)
        alert.addButton(withTitle: localizedMessage("Continue"))
        alert.addButton(withTitle: localizedMessage("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else {
            return false
        }

        return true
    }
}
