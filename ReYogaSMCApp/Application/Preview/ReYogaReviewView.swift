import SwiftUI
import AppKit

#if DEBUG
    struct ReYogaReviewView: View {
        let mode: String
        private var actions: HardwareControlsActions {
            HardwareControlsActions(
                showAbout: {},
                retryDriverConnection: {},
                resetShortcuts: {}
            )
        }

        @ObservedObject var manager: HardwareManager
        let monitor: SystemMonitor
        private var pageMode: String {
            mode.replacingOccurrences(of: "-full", with: "")
        }

        var body: some View {
            if pageMode ==
                "missing-driver" {
                HardwareControlsView(manager: manager, actions: actions, monitor: monitor)
            } else if [
                "keyboard-editor",
                "keyboard-sequence",
                "keyboard-capture",
                "keyboard-conflict",
                "keyboard-application",
                "keyboard-hid"
            ].contains(pageMode) {
                KeyMappingEditor(
                    store: manager.keyMapping,
                    original: editorRule,
                    recordInputOnAppear: pageMode == "keyboard-capture",
                    close: {}
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(NSColor.windowBackgroundColor))
            } else if pageMode.hasPrefix("permissions-") {
                SettingsPage.preview(manager: manager, actions: actions, granted: pageMode == "permissions-granted")
                    .permissionsSection.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color(NSColor.windowBackgroundColor))
            } else if pageMode == "rgb" {
                RGBControls(manager: manager).padding(16).frame(
                    width: 420,
                    height: 480,
                    alignment: .top
                ).background(Color(NSColor.windowBackgroundColor))
            } else if pageMode == "settings" {
                HardwareControlsView(
                    manager: manager,
                    page: -1,
                    actions: actions,
                    monitor: monitor
                )
            } else {
                HardwareControlsView(
                    manager: manager,
                    page: pageMode == "device" || pageMode
                        .hasPrefix("keyboard") ? 4 : pageMode == "cooling" ? 2 : pageMode
                        .hasPrefix("battery") ? 3 : pageMode == "lighting" ? 4 : pageMode == "diagnostics" ? 5 :
                        pageMode
                        .hasPrefix("performance") ? 6 : 0,
                    actions: actions,
                    monitor: monitor
                )
            }
        }

        private var editorRule: KeyMappingRule {
            let trigger = pageMode == "keyboard-hid" ? KeyMappingTrigger(kind: .hid, code: 0x192) :
                KeyMappingTrigger(kind: .key, code: pageMode == "keyboard-conflict" ? 122 : 111)
            let output: KeyMappingOutput

            if pageMode == "keyboard-sequence" {
                output = KeyMappingOutput(kind: .sequence, shortcuts: [
                    KeyMappingShortcut(keyCode: 0, modifiers: KeyMappingModifiers.command),
                    KeyMappingShortcut(keyCode: 8, modifiers: KeyMappingModifiers.command)
                ])
            } else if pageMode == "keyboard-application" {
                output = KeyMappingOutput(
                    kind: .application,
                    value: "com.apple.calculator"
                )
            } else {
                output = KeyMappingOutput(kind: .system, value: "calculator")
            }

            return KeyMappingRule(trigger: trigger, output: output)
        }
    }

#endif
