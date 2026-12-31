// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import IOKit

/// Translates hardware feedback into localized HUD and status presentation.
enum HardwareFeedbackPresenter {
    /// One symbol per outcome so a failed change never looks like a confirmed one.
    private static let failureSymbol = "xmark.octagon"
    private static let warningSymbol = "exclamationmark.triangle"

    static func show(_ feedback: HardwareFeedback) {
        switch feedback {
        case let .fanTargetNotReached(label, target, actual):
            let message = actual.map {
                localizedMessage(
                    "%@: requested %@ RPM, measured %@. The fan has not reached that speed.",
                    localizedMessage(label),
                    String(target),
                    String($0)
                )
            } ?? localizedMessage(
                "%@: requested %@ RPM, but there is no speed reading to check it.",
                localizedMessage(label),
                String(target)
            )
            showOSDRaw(message, duration: 4000, symbol: warningSymbol)
        case .powerProfile(let mode):
            showOSDRaw(
                localizedMessage(
                    "Power Profile: %@",
                    localizedMessage(controlValueLabel("SmartFanMode", target: mode))
                ),
                symbol: ReYogaBrand.controlSymbol("SmartFanMode", value: mode)
            )
        case .curveRejected(let reason):
            showOSDRaw(reason, symbol: warningSymbol)
        case let .control(key, target, title, failure):
            let value = failure ?? controlValueLabel(key, target: target)
            showOSDRaw(
                localizedMessage("%@: %@", localizedMessage(title), localizedMessage(value)),
                duration: failure == nil ? 1500 : 3000,
                symbol: failure == nil ? ReYogaBrand.controlSymbol(key, value: target) : failureSymbol
            )
        case .logoUnavailable(let reason):
            showOSDRaw(reason, symbol: warningSymbol)
        case .detailedLogging(let enabled):
            showOSDRaw(localizedMessage("Detailed Logging: %@", localizedMessage(enabled ? "On" : "Off")))
        case let .message(message, duration):
            showOSDRaw(message, duration: duration)
        case let .rgbDiscovery(available, reason):
            showOSDRaw(
                available ? "RGB controller ready" : reason,
                duration: 3000,
                symbol: available ? "checkmark.circle" : warningSymbol
            )
        case .rgbStopped(let reason):
            showOSDRaw(
                localizedMessage("RGB effect stopped: %@", reason),
                duration: 3000,
                symbol: warningSymbol
            )
        case .rgbUnavailable(let reason):
            showOSDRaw(localizedMessage("RGB: %@", localizedMessage(reason)), symbol: warningSymbol)
        case let .rgbResult(title, failure):
            let message = failure.map { localizedMessage("%@: %@", localizedMessage(title), $0) } ??
                localizedMessage("%@: sent to controller", localizedMessage(title))
            showOSDRaw(
                message,
                duration: failure == nil ? 1500 : 3000,
                symbol: failure == nil ? "lightbulb" : failureSymbol
            )
        case .fanAccessFailed(let failure):
            if failure == kIOReturnNotPermitted {
                showOSDRaw(
                    localizedMessage(
                        "Fan control permission was denied. Update both app and kext, then reconnect and authorize fan control."
                    ),
                    duration: 3000,
                    symbol: failureSymbol
                )
            } else {
                showOSDRaw(String(
                    format: localizedMessage("ThinkPad fan access failed (0x%08x). Retry the driver connection."),
                    failure
                ), duration: 3000, symbol: failureSymbol)
            }

        case .driverRelease(let compatibility):
            if let message = driverReleaseMessage(compatibility) {
                showOSDRaw(message, duration: 6000, symbol: warningSymbol)
            }
        case .invalidFanLevel:
            showOSDRaw("Fan level is invalid; use Auto or a supported level", symbol: warningSymbol)
        }
    }
}
