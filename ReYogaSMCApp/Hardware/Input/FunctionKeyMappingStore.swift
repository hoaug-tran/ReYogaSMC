// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Combine

/// Main-thread owner of validated mappings, recording state and preference persistence.
/// Corrupt saved data remains intact until an explicit reset.
final class FunctionKeyMappingStore: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var rules: [KeyMappingRule] = []
    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var settingsWarning = ""
    @Published private(set) var recording = false
    @Published private(set) var captured: [KeyMappingTrigger] = []
    var perform: ((KeyMappingOutput) -> Void)?
    private let defaults: UserDefaults
    private let engine = KeyMappingEngine()
    private let secureInputEnabled: () -> Bool
    @Published private(set) var profileRules: [KeyMappingRule] = []
    private var suspended = false
    private var captureToken: UInt64 = 0
    private var captureLimit = 1
    private var firmwareState = KeyMappingState()

    init(
        defaults: UserDefaults = .standard,
        secureInputEnabled: @escaping () -> Bool = KeyMappingEngine.isSecureInputEnabled
    ) {
        self.defaults = defaults
        self.secureInputEnabled = secureInputEnabled
        enabled = defaults.bool(forKey: "FunctionKeyMappingEnabled")

        if let data = defaults.data(forKey: "FunctionKeyMappings") {
            if let document = KeyMappingDocument.decode(from: data) {
                rules = document.rules
            } else {
                settingsWarning = "Saved mappings are invalid; original data was preserved."
            }
        }

        engine.onOutput = { [weak self] in self?.performOutput($0) }
        engine.onCapture = { [weak self] trigger in self?.receiveCapture(trigger) }
        engine.onCaptureCancellation = { [weak self] in self?.cancelRecording() }
        engine.onState = { [weak self] running, message in
            self?.running = running
            self?.status = message

            if !running {
                self?.cancelRecording()
            }
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "FunctionKeyMappingEnabled")
        restart()
    }

    func restart() {
        cancelRecording()
        running = false
        engine.stop()

        guard enabled, !suspended, !ReYogaConstants.isRendering else {
            return
        }

        status = "Starting Function Key Mapping…"
        engine.start(configuration: configuration)
    }

    func setProfile(_ profile: [String: Any]?) {
        profileRules = []

        if let keys = profile?["keycodes"] as? [String: String] {
            profileRules = keys.compactMap { key, action in
                guard let code = UInt32(key), KeyMappingOutput.allowedSystemValues.contains(action) else {
                    return nil
                }

                return KeyMappingRule(
                    trigger: KeyMappingTrigger(
                        kind: .key,
                        code: code,
                        modifiers: KeyMappingModifiers.physicalFn
                    ),
                    output: KeyMappingOutput(
                        kind: .system,
                        value: action
                    )
                )
            }
        }

        if let usages = profile?["consumerUsages"] as? [String: String] {
            profileRules += usages.compactMap { usage, action in
                guard let code = UInt32(usage), !KeyMappingTrigger.osTranslatedConsumerUsages.contains(code),
                      KeyMappingOutput.allowedSystemValues.contains(action) else {
                    return nil
                }

                return KeyMappingRule(
                    trigger: KeyMappingTrigger(kind: .hid, code: code),
                    output: KeyMappingOutput(kind: .system, value: action)
                )
            }
        }

        if let keys = profile?["printScreenKeycodes"] as? [Int] {
            profileRules += keys.filter { (0 ... 127).contains($0) }.map {
                KeyMappingRule(
                    trigger: KeyMappingTrigger(kind: .key, code: UInt32($0)),
                    output: KeyMappingOutput(kind: .system, value: "screenshot")
                )
            }
        }

        updateEngine()
    }

    @discardableResult
    func save(
        trigger: KeyMappingTrigger,
        output: KeyMappingOutput,
        label: String = "",
        enabled: Bool = true,
        replacingID: UUID? = nil
    ) -> Bool {
        var updated = rules.filter { $0.id != replacingID || $0.trigger == trigger }

        if let index = updated.firstIndex(where: { $0.trigger == trigger }) {
            updated[index].output = output
            updated[index].enabled = enabled
            updated[index].label = label
        } else {
            updated.append(KeyMappingRule(trigger: trigger, output: output, enabled: enabled, label: label))
        }

        return persist(updated)
    }

    func reset() {
        cancelRecording()
        persist([], allowReplaceCorrupt: true)
    }

    func remove(_ trigger: KeyMappingTrigger) {
        persist(rules.filter { $0.trigger != trigger })
    }

    func setRuleEnabled(_ rule: KeyMappingRule, _ enabled: Bool) {
        var updated = rules

        guard let index = updated.firstIndex(where: { $0.id == rule.id }) else {
            return
        }

        updated[index].enabled = enabled
        persist(updated)
    }

    @discardableResult
    private func persist(_ updated: [KeyMappingRule], allowReplaceCorrupt: Bool = false) -> Bool {
        guard allowReplaceCorrupt || settingsWarning.isEmpty else {
            status = settingsWarning

            return false
        }

        let document = KeyMappingDocument(rules: updated)

        guard document.isValid, let data = try? JSONEncoder().encode(document),
              data.count <= KeyMappingDocument.maximumEncodedBytes else {
            status = "Mapping is invalid or the 128-rule limit was reached."

            return false
        }

        defaults.set(data, forKey: "FunctionKeyMappings")
        rules = updated
        settingsWarning = ""
        updateEngine()

        return true
    }

    func beginRecording(limit: Int = 1) {
        guard enabled, running, !secureInputEnabled() else {
            return
        }

        captureToken &+= 1
        captureLimit = min(max(limit, 1), KeyMappingOutput.maximumSequenceLength)
        captured = []
        recording = true
        updateEngine()
    }

    func cancelRecording() {
        recording = false
        updateEngine()
    }

    private func receiveCapture(_ trigger: KeyMappingTrigger) {
        guard !secureInputEnabled() else {
            cancelRecording()

            return
        }

        guard recording, captured.count < captureLimit else {
            return
        }

        captured.append(trigger)

        if captured.count == captureLimit {
            cancelRecording()
        }
    }

    // Firmware callbacks already run on main; only reviewed software events reach this entry.
    func handleFirmware(_ trigger: KeyMappingTrigger) -> Bool {
        guard enabled, !suspended else {
            return false
        }

        guard !secureInputEnabled() else {
            cancelRecording()

            return false
        }

        let decision = firmwareState.process(trigger: trigger, down: true)
        _ = firmwareState.process(trigger: trigger, down: false)

        if let captured = decision.captured {
            receiveCapture(captured)
        }

        if let output = decision.output {
            performOutput(output)
        }

        return decision.consume
    }

    private func performOutput(_ output: KeyMappingOutput) {
        guard enabled, !suspended, !secureInputEnabled() else {
            return
        }

        perform?(output)
    }

    func prepareForSleep() {
        suspended = true
        stop()
    }

    func restoreAfterWake() {
        suspended = false
        restart()
    }

    func stop() {
        cancelRecording()
        engine.stop()
        running = false
        firmwareState.reset()
    }

    #if DEBUG
        func loadPreview(enabled: Bool, profile: [String: Any]?, configured: Bool = false, state: String = "") {
            // A previous fixture window may still own a capture; each fixture starts without one.
            recording = false
            captured = []
            self.enabled = enabled
            rules = configured ? [
                KeyMappingRule(
                    trigger: KeyMappingTrigger(kind: .key, code: 122),
                    output: KeyMappingOutput(kind: .system, value: "mute")
                ),
                KeyMappingRule(
                    trigger: KeyMappingTrigger(kind: .key, code: 111),
                    output: KeyMappingOutput(kind: .application, value: "com.apple.calculator")
                )
            ] : []
            setProfile(profile)
            running = enabled && ["active", "paused-rule", "recording"].contains(state)
            status = running ? "Active (Keyboard and Media; grant Input Monitoring for observe-only HID keys)." :
                enabled ? "Enable Accessibility for ReYogaSMC to use Function Key Mapping." : ""

            if state == "paused-rule", !rules.isEmpty {
                rules[0].enabled = false
            }

            settingsWarning = state == "error" ? "Saved mappings are invalid; original data was preserved." : ""
        }
    #endif

    private var configuration: KeyMappingConfiguration {
        KeyMappingConfiguration(
            rules: rules,
            profileRules: profileRules,
            captureToken: recording ? captureToken : nil,
            captureLimit: captureLimit
        )
    }

    private func updateEngine() {
        firmwareState.apply(configuration)
        engine.update(configuration: configuration)
    }
}
