// SPDX-License-Identifier: GPL-2.0-only
import AppKit
import IOKit

/// Dispatches validated mapping outputs to macOS actions and explicit UI callbacks.
/// Synthetic keyboard events carry the mapping-engine tag to avoid processing them again.
enum SystemHotkeyActions {
    static func perform(
        _ output: KeyMappingOutput,
        service: io_service_t,
        toggleTouchpad: () -> Void,
        openControls: () -> Void
    ) {
        guard output.isValid else {
            return
        }

        switch output.kind {
        case .passthrough, .disabled:
            return
        case .system:
            perform(
                output.value,
                service: service,
                toggleTouchpad: toggleTouchpad,
                openControls: openControls
            )
        case .application:
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: output.value) else {
                showOSDRaw(localizedMessage("%@: application unavailable", output.value))

                return
            }

            launchApplication(at: url, title: FileManager.default.displayName(atPath: url.path), display: true)
        case .shortcut, .sequence:
            guard let source = CGEventSource(stateID: .privateState) else {
                showOSDRaw(localizedMessage("Cannot create keyboard shortcut events."))

                return
            }

            for shortcut in output.shortcuts {
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: false) else {
                    showOSDRaw(localizedMessage("Cannot create keyboard shortcut events."))

                    return
                }

                for event in [down, up] {
                    event.flags = CGEventFlags(rawValue: shortcut.modifiers)
                    event.setIntegerValueField(.eventSourceUserData, value: KeyMappingEngine.syntheticEventTag)
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    static func perform(_ action: String, service: io_service_t, toggleTouchpad: () -> Void, openControls: () -> Void) {
        ReYogaDiagnostics.shared.record("hotkey_action", ["action": action])

        switch action {
        case "mute":
            postMediaKey(Int(NX_KEYTYPE_MUTE))
        case "volumeDown":
            postMediaKey(Int(NX_KEYTYPE_SOUND_DOWN))
        case "volumeUp":
            postMediaKey(Int(NX_KEYTYPE_SOUND_UP))
        case "brightnessDown":
            postMediaKey(Int(NX_KEYTYPE_BRIGHTNESS_DOWN))
        case "brightnessUp":
            postMediaKey(Int(NX_KEYTYPE_BRIGHTNESS_UP))
        case "playPause":
            postMediaKey(Int(NX_KEYTYPE_PLAY))
        case "nextTrack":
            postMediaKey(Int(NX_KEYTYPE_NEXT))
        case "previousTrack":
            postMediaKey(Int(NX_KEYTYPE_PREVIOUS))
        case "fastForward":
            postMediaKey(Int(NX_KEYTYPE_FAST))
        case "rewind":
            postMediaKey(Int(NX_KEYTYPE_REWIND))
        case "launchpad":
            performDesktopAction(.launchpad, title: "Launchpad")
        case "desktop":
            performDesktopAction(.desktop, title: "Show Desktop")
        case "systemSettings":
            if let url = URL(string: "x-apple.systempreferences:"), NSWorkspace.shared.open(url) {
                return
            }

            launchHotkeyApp("com.apple.systempreferences", title: "System Settings")
        case "siri":
            launchHotkeyApp("com.apple.Siri", title: "Siri")
        case "browser":
            guard let scheme = URL(string: "https:"),
                  let application = NSWorkspace.shared.urlForApplication(toOpen: scheme) else {
                showOSDRaw(localizedMessage("Default browser unavailable."))

                return
            }

            launchApplication(at: application, title: "Browser", display: false)
        case "micMute":
            micMuteHelper(service, "Microphone")
        case "touchpad":
            toggleTouchpad()
        case "airplane":
            airplaneModeHelper("Airplane Mode", true)
        case "controlCenter":
            openControls()
            showOSDRaw("ReYogaSMC Controls")
        case "displays":
            performDesktopAction(.displaysettings, title: "Display Settings")
        case "mission":
            performDesktopAction(.mission, title: "Mission Control")
        case "calculator":
            launchHotkeyApp("com.apple.calculator", title: "Calculator")
        case "screenshot":
            launchHotkeyApp("com.apple.Screenshot", title: "Screenshot")
        default:
            ReYogaDiagnostics.shared.record("hotkey_unimplemented", ["action": action])
            showOSDRaw(localizedMessage("Hotkey mapping needs support: %@", action))
        }
    }

    private static func launchHotkeyApp(_ bundle: String, title: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            showOSDRaw(localizedMessage("%@: application unavailable", localizedMessage(title)))

            return
        }

        launchApplication(at: url, title: title, display: true)
    }

    /// Posts macOS system-defined media key down/up events.
    /// Subtype 8 uses the key code in bits 16-31 and states 0xA/0xB in bits 8-15.
    private static func postMediaKey(_ code: Int) {
        for state in [0xA, 0xB] {
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: code << 16 | state << 8,
                data2: -1
            )?.cgEvent
            else {
                continue
            }

            event.setIntegerValueField(.eventSourceUserData, value: KeyMappingEngine.syntheticEventTag)
            event.post(tap: .cghidEventTap)
        }
    }
}
