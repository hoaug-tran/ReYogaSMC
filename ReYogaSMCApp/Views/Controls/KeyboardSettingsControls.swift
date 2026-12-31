// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit
import Carbon

struct KeyboardSettingsControls: View {
    /// Idle timeout presets in seconds; Off (0) is listed separately and any other driver value is
    /// shown as an extra choice so the current setting stays visible.
    private static let idleTimeoutChoices = [15, 30, 60, 120, 300, 600, 3600]
    @ObservedObject var manager: HardwareManager
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let hasBacklight = manager.featureStatus["BacklightLevel"]?.available == true && manager
                .keyboardBacklight >= 0
            let hasFnLock = manager.featureStatus["FnlockMode"]?.available == true

            if hasBacklight || hasFnLock {
                ControlSection(loc(.deviceSectionKeyboard)) {
                    if hasFnLock {
                        ControlFeatureRow(
                            manager,
                            .overviewShortcutFnLock,
                            "FnlockMode",
                            "fn",
                            manager.isFnLocked,
                            true
                        ) { manager.toggleFnLock() }
                    }

                    if hasBacklight {
                        if hasFnLock {
                            Divider().padding(.vertical, 8)
                        }

                        Picker(
                            loc(.lightingBrightness),
                            selection: Binding(
                                get: {
                                    min(
                                        manager.displayedTarget("BacklightLevel", manager.keyboardBacklight),
                                        manager.keyboardBacklightMaxLevel
                                    )
                                },
                                set: { manager.setKeyboardBacklight($0) }
                            )
                        ) {
                            Text(loc(.commonOff)).tag(0)

                            if manager.keyboardBacklightMaxLevel == 1 {
                                Text(loc(.commonOn)).tag(1)
                            } else {
                                Text(loc(.backlightLow)).tag(1)
                                Text(loc(.backlightHigh)).tag(2)
                            }
                        }.pickerStyle(SegmentedPickerStyle())

                        if manager.keyboardBacklightTimeout >= 0 {
                            Divider().padding(.vertical, 4)
                            Picker(localizedMessage("Keyboard idle timeout"), selection: Binding(
                                get: { manager.displayedTarget("BacklightTimeout", manager.keyboardBacklightTimeout) },
                                set: { manager.setKeyboardBacklightTimeout($0) }
                            )) {
                                Text(loc(.commonOff)).tag(0)
                                ForEach(Self.idleTimeoutChoices, id: \.self) { seconds in
                                    Text(localizedMessage("%@ seconds", String(seconds))).tag(seconds)
                                }

                                if manager.keyboardBacklightTimeout != 0,
                                   !Self.idleTimeoutChoices.contains(manager.keyboardBacklightTimeout) {
                                    Text(localizedMessage("%@ seconds", String(manager.keyboardBacklightTimeout)))
                                        .tag(manager.keyboardBacklightTimeout)
                                }
                            }
                            .disabled(manager.featureStatus["BacklightTimeout"]?.available != true)

                            if manager.featureStatus["BacklightTimeout"]?.available != true {
                                Text(
                                    localizedMessage(
                                        "Keyboard idle timeout requires a compatible keyboard wake notification"
                                    )
                                )
                                .font(.caption).foregroundColor(.secondary).fixedSize(
                                    horizontal: false,
                                    vertical: true
                                )
                            }
                        }
                    }
                }
            }

            if manager.hasTouchpadLock {
                ControlSection(loc(.deviceTouchpadLock)) {
                    ControlFeatureRow(
                        manager,
                        .deviceTouchpadLock,
                        "TouchpadLock",
                        "hand.point.up",
                        manager.isTouchpadLocked,
                        true
                    ) { manager.toggleTouchpad() }
                }
            }
        }
    }
}

struct FunctionKeyMappingControls: View {
    @ObservedObject var store: FunctionKeyMappingStore
    @ObservedObject var firmware: SpecialKeyStore
    let provider: String
    /// Mapping can stop for reasons other than permission; the Accessibility button appears only when it is missing.
    let accessibilityGranted: Bool
    @State private var editing: KeyMappingRule?
    @State private var recordingNewInput = false
    private var standard: [KeyMappingTrigger] {
        KeyMappingLabels.functionCodes.map { KeyMappingTrigger(
            kind: .key,
            code: $0
        ) }
    }

    var body: some View {
        ControlSection(
            localizedMessage("Function Key Mapping"),
            help: localizedMessage(
                "Remap function keys, media keys and recorded shortcuts across all keyboards. F1-F20 refer to events macOS receives; use Record input if your keyboard sends media instead. Fn combinations require an observable Fn key. Keys swallowed by firmware cannot be recorded. macOS pauses interception during Secure Keyboard Entry. Firmware keys depend on your Lenovo model. Observe-only HID cannot block the original action. No key history is saved. Click a function key to edit it; Record another key detects media, macro and modified inputs. Accessibility is required for interception. Optional HID Input Monitoring access is managed in Settings - Permissions."
            )
        ) {
            HStack {
                Toggle(
                    localizedMessage("Enable mapping"),
                    isOn: Binding(get: { store.enabled }, set: { store.setEnabled($0) })
                )
                .toggleStyle(SwitchToggleStyle()).font(.system(size: 12, weight: .medium))
                Spacer()

                if store.enabled {
                    Button(localizedMessage("Record another key…")) {
                        recordingNewInput = true
                        edit(KeyMappingTrigger(kind: .key, code: 122), recording: true)
                    }.disabled(!store.running)
                }
            }.padding(.vertical, 4)

            if !store.settingsWarning.isEmpty {
                Text(localizedMessage(store.settingsWarning)).font(.caption).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }

            if store.enabled {
                if !store.running {
                    HStack(spacing: 8) {
                        Text(localizedMessage(store.status)).font(.caption).fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 4)

                        if !accessibilityGranted {
                            PrivacySettingsButton(title: "Accessibility") {
                                HotkeyPermissionActions.requestAccessibility()
                            }
                        }

                        Button(action: { store.restart() }) { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel(localizedMessage("Retry"))
                    }.padding(.vertical, 8)
                }

                keyGrid(Array(standard.prefix(12)))
                    .padding(.top, 10)
                DisclosureGroup(localizedMessage("More function keys (F13-F20)")) {
                    keyGrid(Array(standard.dropFirst(12))).padding(.vertical, 8)
                }.font(.system(size: 11)).padding(.top, 10)

                if !store.rules.isEmpty {
                    Divider().padding(.vertical, 10)
                    ForEach(store.rules) { rule in mappingRow(rule) }
                }

                if !deviceInputs.isEmpty {
                    DisclosureGroup(localizedMessage("Device shortcuts (%@)", String(deviceInputs.count))) {
                        ForEach(deviceInputs, id: \.trigger.id) { input in
                            HStack(spacing: 8) {
                                Text(KeyMappingLabels.trigger(input.trigger)).font(.system(size: 11, weight: .medium))
                                    .help(KeyMappingLabels.triggerDetail(input.trigger))
                                Text(input.label).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                Spacer(minLength: 4)
                                Button(localizedMessage("Change")) { edit(input.trigger, label: input.label) }
                            }.padding(.vertical, 5)
                        }
                    }.font(.system(size: 11)).padding(.top, 8)
                }
            }
        }
        .sheet(item: $editing) { rule in KeyMappingEditor(
            store: store,
            original: rule,
            recordInputOnAppear: recordingNewInput
        ) { editing = nil } }
        .onDisappear { store.cancelRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            store.cancelRecording()
        }
    }

    private var deviceInputs: [(trigger: KeyMappingTrigger, label: String)] {
        let profiles = store.profileRules.filter { !standard.contains($0.trigger) }.map {
            (trigger: $0.trigger, label: KeyMappingLabels.output($0.output))
        }

        let firmwareInputs = firmware.bindings.map { binding in
            (
                trigger: KeyMappingTrigger(
                    kind: .firmware,
                    code: binding.event,
                    data: binding.data,
                    provider: provider
                ),
                label: localizedMessage(binding.name)
            )
        }

        return (profiles + firmwareInputs).filter { input in !store.rules.contains { $0.trigger == input.trigger } }
    }

    private func edit(_ trigger: KeyMappingTrigger, label: String = "", recording: Bool = false) {
        recordingNewInput = recording

        if recording {
            editing = KeyMappingRule(trigger: trigger, output: KeyMappingOutput(kind: .passthrough))
        } else {
            editing = store.rules.first { $0.trigger == trigger } ??
                KeyMappingRule(trigger: trigger, output: KeyMappingOutput(kind: .passthrough), label: label)
        }
    }

    private func keyGrid(_ triggers: [KeyMappingTrigger]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(triggers, id: \.id) { trigger in
                let rule = store.rules.first { $0.trigger == trigger }
                let profile = store.profileRules.first { $0.trigger == trigger }
                let output = rule.flatMap { $0.enabled ? $0.output : nil } ?? profile?.output
                let assignment = output.map { KeyMappingLabels.output($0) } ?? localizedMessage("Default action")
                let hint = rule.map { $0.enabled ? assignment : localizedMessage(
                    "Paused: %@",
                    KeyMappingLabels.output($0.output)
                ) } ?? assignment
                Button(action: { edit(trigger) }) {
                    HStack(spacing: 4) {
                        Text(KeyMappingLabels.trigger(trigger)).font(.system(size: 12, weight: .medium))

                        if let rule = rule {
                            Image(systemName: rule.enabled ? "circle.fill" : "circle")
                                .font(.system(size: 5)).foregroundColor(.accentColor)
                        } else if profile != nil {
                            Image(systemName: "keyboard").font(.system(size: 8)).foregroundColor(.secondary)
                        }
                    }.frame(maxWidth: .infinity).frame(height: 34)
                        .background(Color.primary.opacity(0.05)).cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                }.buttonStyle(PlainButtonStyle())
                    .help(hint)
                    .accessibilityLabel(localizedMessage("Edit mapping for %@", KeyMappingLabels.trigger(trigger)))
                    .accessibilityValue(hint)
            }
        }
    }

    private func mappingRow(_ rule: KeyMappingRule) -> some View {
        HStack(spacing: 8) {
            Toggle(localizedMessage("Enable %@", KeyMappingLabels.trigger(rule.trigger)), isOn: Binding(
                get: { rule.enabled }, set: { store.setRuleEnabled(rule, $0) }
            ))
            .labelsHidden().toggleStyle(CheckboxToggleStyle())
            Text(KeyMappingLabels.trigger(rule.trigger)).font(.system(size: 12, weight: .medium)).frame(
                minWidth: 36,
                alignment: .leading
            )
            .help(KeyMappingLabels.triggerDetail(rule.trigger))
            Image(systemName: "arrow.right").font(.system(size: 10)).foregroundColor(.secondary)
            Text(KeyMappingLabels.output(rule.output)).font(.system(size: 12)).lineLimit(1)
                .help(KeyMappingLabels.output(rule.output))

            if rule.trigger.kind == .hid {
                Text(localizedMessage("Observe only")).font(.caption).foregroundColor(.secondary)
            }

            Spacer(minLength: 4)
            Button(action: { edit(rule.trigger) }) { Image(systemName: "pencil") }
                .accessibilityLabel(localizedMessage("Edit mapping for %@", KeyMappingLabels.trigger(rule.trigger)))
            Button(action: { store.remove(rule.trigger) }) { Image(systemName: "arrow.counterclockwise") }
                .accessibilityLabel(localizedMessage("Reset %@", KeyMappingLabels.trigger(rule.trigger)))
                .help(localizedMessage("Reset"))
        }.padding(.vertical, 5)
    }
}

struct KeyMappingEditor: View {
    @ObservedObject var store: FunctionKeyMappingStore
    let original: KeyMappingRule
    let close: () -> Void
    let recordInputOnAppear: Bool
    @State private var needsInput: Bool
    @State private var draft: KeyMappingRule
    @State private var captureOutput = false
    @State private var captureStarted = false
    @State private var error = ""
    init(
        store: FunctionKeyMappingStore,
        original: KeyMappingRule,
        recordInputOnAppear: Bool = false,
        close: @escaping () -> Void
    ) {
        self.recordInputOnAppear = recordInputOnAppear
        self.store = store
        self.original = original
        self.close = close
        _draft = State(initialValue: original)
        _needsInput = State(initialValue: recordInputOnAppear)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localizedMessage("Edit key mapping")).font(.headline)
            HStack {
                Text(localizedMessage("Input key"))
                Spacer()
                Text(needsInput ? localizedMessage("Waiting for input…") : KeyMappingLabels.trigger(draft.trigger))
                    .font(.system(
                        .body,
                        design: .monospaced
                    ))
                Button(localizedMessage("Record input")) { captureOutput = false
                    captureStarted = true
                    store.beginRecording()
                }.disabled(!store.running || store.recording)
            }

            Picker(
                localizedMessage("Assigned action"),
                selection: Binding(
                    get: { draft.output.kind == .system ? draft.output.value : draft.output.kind.rawValue },
                    set: selectAction
                )
            ) {
                Text(localizedMessage("Default action")).tag("passthrough")
                Text(localizedMessage("Do nothing")).tag("disabled")
                ForEach(KeyMappingLabels.actions, id: \.0) { Text(localizedMessage($0.1)).tag($0.0) }
                Text(localizedMessage("Open application…")).tag("application")
                Text(localizedMessage("Keyboard shortcut")).tag("shortcut")
                Text(localizedMessage("Shortcut sequence")).tag("sequence")
            }.disabled(store.recording)

            if draft.output.kind == .application {
                HStack {
                    Text(KeyMappingLabels.output(draft.output)).font(.caption).lineLimit(1).help(draft.output.value)
                    Spacer()
                    Button(localizedMessage("Choose application…")) { chooseApplication() }
                }
            }

            if draft.output.kind == .shortcut || draft.output.kind == .sequence {
                Text(KeyMappingLabels.output(draft.output)).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button(localizedMessage("Record shortcut")) {
                    captureOutput = true
                    captureStarted = true
                    store.beginRecording(limit: draft.output.kind == .sequence ? 16 : 1)
                }.disabled(!store.running || store.recording)
                Text(
                    localizedMessage(
                        "Sequences send up to 16 complete shortcuts in order, without delays or held keys."
                    )
                )
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if draft.trigger.kind == .hid {
                Text(localizedMessage("Observe-only: the original HID action cannot be blocked.")).font(.caption)
                    .foregroundColor(.orange)
            }

            if store.recording {
                HStack {
                    Text(
                        localizedMessage(
                            "Recording… Press keys, then click Done. Use the mouse to cancel. Keys handled entirely by firmware cannot be recorded."
                        )
                    )
                    .font(.caption).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                    Button(localizedMessage("Done")) { store.cancelRecording() }
                }
            }

            if !error.isEmpty {
                Text(localizedMessage(error)).font(.caption).foregroundColor(.orange)
            }

            if let conflict = conflictingRule {
                Text(
                    localizedMessage(
                        "This input is mapped to %@. Saving replaces that mapping.",
                        KeyMappingLabels.output(conflict.output)
                    )
                )
                .font(.caption).foregroundColor(.orange)
            }

            HStack {
                Spacer()
                Button(localizedMessage("Cancel")) { store.cancelRecording()
                    close()
                }

                Button(localizedMessage(conflictingRule != nil ? "Replace mapping" : "Save")) {
                    store.cancelRecording()

                    if store.save(
                        trigger: draft.trigger,
                        output: draft.output,
                        label: draft.label,
                        enabled: draft.enabled,
                        replacingID: original.id
                    ) {
                        close()
                    } else {
                        error = store.status
                    }
                }.disabled(!draft.isValid || store.recording || needsInput)
            }
        }.padding(20).frame(width: 500).background(WindowBackground())
            .onAppear {
                if recordInputOnAppear {
                    captureOutput = false
                    captureStarted = true
                    store.beginRecording()
                }
            }
            .onReceive(store.$captured) { captured in
                guard captureStarted, !captured.isEmpty else {
                    return
                }

                if captureOutput {
                    guard captured.allSatisfy({ $0.kind == .key }) else {
                        error = "Shortcut outputs require keyboard keys; select media outputs from Assigned action."
                        store.cancelRecording()

                        return
                    }

                    draft.output.shortcuts = captured.map { KeyMappingShortcut(
                        keyCode: UInt16($0.code),
                        modifiers: $0.modifiers
                    ) }
                } else if let trigger = captured.first {
                    draft.trigger = trigger
                    draft.label = ""
                    needsInput = false
                }
            }
            .onDisappear { store.cancelRecording() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                store.cancelRecording()
            }
    }

    private var conflictingRule: KeyMappingRule? {
        guard !needsInput else {
            return nil
        }

        return store.rules.first { $0.trigger == draft.trigger && $0.id != original.id }
    }

    private func selectAction(_ id: String) {
        error = ""

        if KeyMappingOutput.allowedSystemValues
            .contains(id) {
            draft.output = KeyMappingOutput(kind: .system, value: id)
        } else if let kind = KeyMappingOutput.Kind(rawValue: id) {
            draft.output = KeyMappingOutput(kind: kind)

            if kind == .application {
                chooseApplication()
            }
        }
    }

    private func chooseApplication() {
        store.cancelRecording()
        let panel = NSOpenPanel()
        panel.allowedFileTypes = ["app"]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                return
            }

            guard let identifier = Bundle(url: url)?.bundleIdentifier,
                  KeyMappingOutput.isValidBundleIdentifier(identifier) else {
                error = "Selected application has no valid bundle identifier."

                return
            }

            error = ""
            draft.output = KeyMappingOutput(kind: .application, value: identifier)
        }
    }
}

private enum KeyMappingLabels {
    // Carbon Events.h: kVK_F1 ... kVK_F20.
    /// Carbon Events.h virtual keycodes in F1...F20 display order; these codes are not a numeric sequence.
    static let functionCodes: [UInt32] = [
        122,
        120,
        99,
        118,
        96,
        97,
        98,
        100,
        101,
        109,
        103,
        111,
        105,
        107,
        113,
        106,
        64,
        79,
        80,
        90
    ]
    /// Stable mapping action IDs paired with localizable editor labels. IDs must match KeyMappingOutput validation.
    static let actions: [(String, String)] = [
        ("mute", "Mute"), ("volumeDown", "Volume down"), ("volumeUp", "Volume up"),
        ("brightnessDown", "Brightness down"), ("brightnessUp", "Brightness up"),
        ("playPause", "Play / Pause"), ("nextTrack", "Next track"), ("previousTrack", "Previous track"),
        ("fastForward", "Fast forward"), ("rewind", "Rewind"), ("micMute", "Microphone mute"),
        ("touchpad", "Toggle touchpad"), ("airplane", "Toggle Airplane Mode"), ("controlCenter", "Open ReYogaSMC"), (
            "displays",
            "Display Settings"
        ), ("mission", "Mission Control"),
        ("launchpad", "Launchpad"), ("desktop", "Show Desktop"), ("calculator", "Calculator"),
        ("screenshot", "Screenshot"), ("systemSettings", "System Settings"), ("siri", "Siri"), (
            "browser",
            "Default browser"
        )
    ]
    static func key(_ code: UInt32) -> String {
        if let index = functionCodes.firstIndex(of: code) {
            return "F\(index + 1)"
        }

        let names: [UInt32: String] = [
            36: "Return",
            48: "Tab",
            49: "Space",
            51: "Delete",
            53: "Escape",
            76: "Enter",
            114: "Help",
            115: "Home",
            116: "Page Up",
            117: "Forward Delete",
            119: "End",
            121: "Page Down",
            123: "←",
            124: "→",
            125: "↓",
            126: "↑"
        ]

        if let name = names[code] {
            return localizedMessage(name)
        }

        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()

        if let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()

            if let bytes = CFDataGetBytePtr(data) {
                let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
                var deadState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 8)

                if UCKeyTranslate(
                    layout,
                    UInt16(code),
                    UInt16(kUCKeyActionDisplay),
                    0,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadState,
                    characters.count,
                    &length,
                    &characters
                ) == noErr, length > 0 {
                    return String(utf16CodeUnits: characters, count: length).uppercased()
                }
            }
        }

        return localizedMessage("Key code %@", String(code))
    }

    static func triggerDetail(_ trigger: KeyMappingTrigger) -> String {
        guard trigger.kind == .firmware else {
            return self.trigger(trigger)
        }

        return localizedMessage(
            "Firmware event %@. Key position follows the model layout; Fn Lock can change the required combination.",
            String(format: "%04X:%u", trigger.code, trigger.data)
        )
    }

    static func modifiers(_ bits: UInt64) -> String {
        [
            (KeyMappingModifiers.control, "⌃"),
            (KeyMappingModifiers.option, "⌥"),
            (KeyMappingModifiers.shift, "⇧"),
            (KeyMappingModifiers.command, "⌘"),
            (KeyMappingModifiers.physicalFn, "Fn+")
        ]
        .filter { bits & $0.0 != 0 }.map { $0.1 }.joined()
    }

    static func trigger(_ trigger: KeyMappingTrigger) -> String {
        switch trigger.kind {
        case .key:
            return modifiers(trigger.modifiers) + key(trigger.code)
        case .media:
            let names: [UInt32: String] = [
                0: "Volume up",
                1: "Volume down",
                2: "Brightness up",
                3: "Brightness down",
                7: "Mute",
                16: "Play / Pause",
                17: "Next track",
                18: "Previous track",
                19: "Fast forward",
                20: "Rewind"
            ]

            return names[trigger.code].map { localizedMessage($0) } ?? localizedMessage(
                "Media key %@",
                String(trigger.code)
            )
        case .hid:
            return localizedMessage("HID consumer %@", String(format: "0x%04X", trigger.code))
        case .firmware:
            // Canonical ThinkPad key positions from Platform/ThinkEvents.h; Fn Lock affects the chord.
            let positions: [UInt32: String] = [
                TP_HKEY_EV_SETTING.rawValue: "F9",
                TP_HKEY_EV_SEARCH.rawValue: "F10",
                TP_HKEY_EV_MISSION.rawValue: "F11",
                TP_HKEY_EV_APPS.rawValue: "F12",
                TP_HKEY_EV_STAR.rawValue: "F12",
                TP_HKEY_EV_CLIPPING_TOOL.rawValue: "Fn+F11",
                TP_HKEY_EV_CALCULATOR.rawValue: "Fn+F12",
                TP_HKEY_EV_NOTIFICATION_CENTER.rawValue: "Fn+F9",
                TP_HKEY_EV_ANSWER_CALL.rawValue: "Fn+F10",
                TP_HKEY_EV_HANGUP_CALL.rawValue: "Fn+F11"
            ]

            if trigger.provider == "ThinkVPC", let position = positions[trigger.code] {
                return localizedMessage("%@ - firmware", position)
            }

            return localizedMessage("Firmware key %@", String(format: "%04X:%u", trigger.code, trigger.data))
        }
    }

    static func output(_ output: KeyMappingOutput) -> String {
        switch output.kind {
        case .passthrough:
            return localizedMessage("Default action")
        case .disabled:
            return localizedMessage("Do nothing")
        case .system:
            return localizedMessage(actions.first { $0.0 == output.value }?.1 ?? output.value)
        case .application:
            guard !output.value.isEmpty else {
                return localizedMessage("Choose application…")
            }

            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: output.value) {
                let name = FileManager.default.displayName(atPath: url.path)

                return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            }

            return output.value
        case .shortcut, .sequence:
            return output.shortcuts.isEmpty ? localizedMessage("Record shortcut") : output.shortcuts.map {
                modifiers($0.modifiers) + key(UInt32($0.keyCode))
            }.joined(separator: " - ")
        }
    }
}
