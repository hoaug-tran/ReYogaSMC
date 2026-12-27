// SPDX-License-Identifier: GPL-2.0-only
import Foundation

enum KeyMappingModifiers {
    /// CGEvent modifier-bit positions. Stored triggers retain these masks; physical Fn is distinct from translated
    /// secondaryFn.
    static let shift: UInt64 = 1 << 17
    static let control: UInt64 = 1 << 18
    static let option: UInt64 = 1 << 19
    static let command: UInt64 = 1 << 20
    static let physicalFn: UInt64 = 1 << 23
    static let standard: UInt64 = shift | control | option | command
    static let allowed: UInt64 = standard | physicalFn
}

struct KeyMappingTrigger: Codable, Hashable {
    enum Kind: String, Codable {
        case key
        case media
        case hid
        case firmware
    }

    var kind: Kind
    var code: UInt32
    var modifiers: UInt64 = 0
    var data: UInt32 = 0
    var provider: String = ""

    /// Only these driver provider classes participate in persisted firmware-event mappings.
    static let allowedFirmwareProviders: Set<String> = ["ThinkVPC", "IdeaVPC"]

    // Standard HID Consumer usages already translated by macOS into NX_SYSDEFINED media events.
    // Passive IOHIDManager must not dispatch these to avoid duplicate native + remapped actions.
    static let osTranslatedConsumerUsages: Set<UInt32> = [
        0x006F, // Display Brightness Increment
        0x0070, // Display Brightness Decrement
        0x0079, // Keyboard Illumination Increment
        0x007A, // Keyboard Illumination Decrement
        0x00B3, // Fast Forward
        0x00B4, // Rewind
        0x00B5, // Scan Next Track
        0x00B6, // Scan Previous Track
        0x00B7, // Stop
        0x00B8, // Eject
        0x00CD, // Play/Pause
        0x00E2, // Mute
        0x00E9, // Volume Increment
        0x00EA // Volume Decrement
    ]

    var id: String {
        "\(kind.rawValue):\(provider):\(code):\(modifiers):\(data)"
    }

    var isValid: Bool {
        switch kind {
        case .key:
            return code <= 127 &&
                (modifiers & ~KeyMappingModifiers.allowed) == 0 &&
                data == 0 &&
                provider.isEmpty
        case .media:
            return code <= 255 &&
                modifiers == 0 &&
                data == 0 &&
                provider.isEmpty
        case .hid:
            return code >= 1 && code <= 65535 &&
                modifiers == 0 &&
                data == 0 &&
                provider.isEmpty
        case .firmware:
            return Self.allowedFirmwareProviders.contains(provider) &&
                code <= 0xFFFF &&
                modifiers == 0
        }
    }
}

struct KeyMappingShortcut: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt64 = 0

    var isValid: Bool {
        keyCode <= 127 && (modifiers & ~KeyMappingModifiers.allowed) == 0
    }
}

// User mappings emit complete tagged shortcut pairs (keyDown + keyUp),
// never arbitrary delayed macros or held gaming-key emulation.
struct KeyMappingOutput: Codable, Equatable {
    enum Kind: String, Codable {
        case passthrough
        case disabled
        case system
        case application
        case shortcut
        case sequence
    }

    /// A sequence contains at most 16 complete shortcut pairs; application bundle identifiers are capped at 255 UTF-8
    /// bytes.
    static let maximumSequenceLength = 16
    static let maximumBundleIdentifierBytes = 255

    /// Stable action IDs accepted in saved documents. Display labels are maintained separately in the editor.
    static let allowedSystemValues: Set<String> = [
        "mute", "volumeDown", "volumeUp", "brightnessDown", "brightnessUp",
        "playPause", "nextTrack", "previousTrack", "fastForward", "rewind",
        "micMute", "controlCenter", "displays", "mission", "launchpad",
        "desktop", "calculator", "screenshot", "systemSettings", "siri", "browser", "touchpad", "airplane"
    ]

    /// Only continuous volume and brightness actions repeat while an input key remains held.
    static let repeatableSystemValues: Set<String> = [
        "volumeDown", "volumeUp", "brightnessDown", "brightnessUp"
    ]

    var kind: Kind
    var value: String = ""
    var shortcuts: [KeyMappingShortcut] = []

    var repeats: Bool {
        kind == .system && Self.repeatableSystemValues.contains(value)
    }

    var isValid: Bool {
        switch kind {
        case .passthrough, .disabled:
            return value.isEmpty && shortcuts.isEmpty
        case .system:
            return Self.allowedSystemValues.contains(value) && shortcuts.isEmpty
        case .application:
            return Self.isValidBundleIdentifier(value) && shortcuts.isEmpty
        case .shortcut:
            return value.isEmpty && shortcuts.count == 1 && shortcuts[0].isValid
        case .sequence:
            return value.isEmpty &&
                (1 ... Self.maximumSequenceLength).contains(shortcuts.count) &&
                shortcuts.allSatisfy(\.isValid)
        }
    }

    static func isValidBundleIdentifier(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.utf8.count <= maximumBundleIdentifierBytes else {
            return false
        }

        return identifier.utf8.allSatisfy {
            (48 ... 57).contains($0) || (65 ... 90).contains($0) ||
                (97 ... 122).contains($0) || $0 == 45 || $0 == 46
        }
    }
}

struct KeyMappingRule: Codable, Identifiable, Equatable {
    /// User labels are capped at 80 UTF-8 bytes and must not contain control characters.
    static let maximumLabelBytes = 80

    var id: UUID = UUID()
    var trigger: KeyMappingTrigger
    var output: KeyMappingOutput
    var enabled: Bool = true
    var label: String = ""

    var isValid: Bool {
        trigger.isValid &&
            output.isValid &&
            label.utf8.count <= Self.maximumLabelBytes &&
            !label.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

struct KeyMappingDocument: Codable, Equatable {
    /// Persisted document schema and admission limits: version 1, at most 128 rules and 128 KiB of encoded JSON.
    /// Unknown versions, duplicate triggers and duplicate rule IDs are rejected.
    static let currentVersion = 1
    static let maximumRules = 128
    static let maximumEncodedBytes = 131_072

    var version: Int = 1
    var rules: [KeyMappingRule] = []

    var isValid: Bool {
        guard version == Self.currentVersion, rules.count <= Self.maximumRules else {
            return false
        }

        var seenTriggers = Set<KeyMappingTrigger>()
        var seenIDs = Set<UUID>()

        for rule in rules {
            guard rule.isValid else {
                return false
            }

            guard seenTriggers.insert(rule.trigger).inserted else {
                return false
            }

            guard seenIDs.insert(rule.id).inserted else {
                return false
            }
        }

        return true
    }

    static func decode(from data: Data) -> KeyMappingDocument? {
        guard data.count <= maximumEncodedBytes else {
            return nil
        }

        guard let document = try? JSONDecoder().decode(KeyMappingDocument.self, from: data),
              document.isValid else {
            return nil
        }

        return document
    }
}

struct KeyMappingConfiguration: Equatable {
    var rules: [KeyMappingRule] = []
    var profileRules: [KeyMappingRule] = []
    var captureToken: UInt64? = nil
    var captureLimit: Int = 1
}

struct KeyMappingDecision: Equatable {
    var consume: Bool
    var output: KeyMappingOutput?
    var captured: KeyMappingTrigger?
    var captureToken: UInt64? = nil
}

struct KeyMappingState {
    private struct PhysicalKey: Hashable {
        let kind: KeyMappingTrigger.Kind
        let code: UInt32
        let data: UInt32
        let provider: String

        init(_ trigger: KeyMappingTrigger) {
            self.kind = trigger.kind
            self.code = trigger.code
            self.data = trigger.data
            self.provider = trigger.provider
        }
    }

    private var userRules: [KeyMappingTrigger: KeyMappingRule] = [:]
    private var profileRules: [KeyMappingTrigger: KeyMappingRule] = [:]
    private var consumedPhysicalKeys: Set<PhysicalKey> = []
    private var heldOutputs: [PhysicalKey: KeyMappingOutput] = [:]

    private var activeCaptureToken: UInt64? = nil
    private var completedCaptureToken: UInt64? = nil
    private var captureLimit: Int = 1
    private var capturedCount: Int = 0
    private var captureExhausted: Bool = false

    init(configuration: KeyMappingConfiguration = KeyMappingConfiguration()) {
        apply(configuration)
    }

    mutating func apply(_ configuration: KeyMappingConfiguration) {
        var nextUser: [KeyMappingTrigger: KeyMappingRule] = [:]
        var userCount = 0

        for rule in configuration.rules where rule.isValid && rule.enabled {
            guard userCount < KeyMappingDocument.maximumRules else {
                break
            }

            if nextUser[rule.trigger] == nil {
                nextUser[rule.trigger] = rule
                userCount += 1
            }
        }

        var nextProfile: [KeyMappingTrigger: KeyMappingRule] = [:]
        var profileCount = 0

        for rule in configuration.profileRules where rule.isValid && rule.enabled {
            guard profileCount < KeyMappingDocument.maximumRules else {
                break
            }

            if nextProfile[rule.trigger] == nil {
                nextProfile[rule.trigger] = rule
                profileCount += 1
            }
        }

        userRules = nextUser
        profileRules = nextProfile

        // Update capture state atomically; never re-arm an already-completed token.
        if let token = configuration.captureToken {
            if token == activeCaptureToken {
            } else if token == completedCaptureToken {
                activeCaptureToken = token
                captureExhausted = true
            } else {
                activeCaptureToken = token
                captureLimit = min(max(configuration.captureLimit, 1), KeyMappingOutput.maximumSequenceLength)
                capturedCount = 0
                captureExhausted = false
            }
        } else {
            activeCaptureToken = nil
            capturedCount = 0
            captureExhausted = false
        }
    }

    mutating func reset() {
        consumedPhysicalKeys.removeAll()
        heldOutputs.removeAll()
        activeCaptureToken = nil
        completedCaptureToken = nil
        capturedCount = 0
        captureExhausted = false
    }

    mutating func process(
        trigger: KeyMappingTrigger,
        down: Bool,
        repeat isRepeat: Bool = false,
        synthetic: Bool = false
    ) -> KeyMappingDecision {
        guard !synthetic, trigger.isValid else {
            return KeyMappingDecision(consume: false, output: nil, captured: nil)
        }

        let physical = PhysicalKey(trigger)

        // Release path: consume keyUp ONLY if the corresponding physical keyDown was consumed.
        if !down {
            heldOutputs.removeValue(forKey: physical)

            if consumedPhysicalKeys.remove(physical) != nil {
                return KeyMappingDecision(consume: true, output: nil, captured: nil)
            }

            return KeyMappingDecision(consume: false, output: nil, captured: nil)
        }

        let canSuppress = trigger.kind != .hid

        // A held input keeps its original owner across modifier/configuration changes.
        // Orphan repeats (tap enabled while already held) must never steal an application's release.
        if isRepeat && canSuppress {
            if consumedPhysicalKeys.contains(physical) {
                let output = heldOutputs[physical]

                return KeyMappingDecision(
                    consume: true,
                    output: activeCaptureToken == nil && output?.repeats == true ? output : nil,
                    captured: nil
                )
            }

            return KeyMappingDecision(consume: false, output: nil, captured: nil)
        }

        // Explicit capture mode: consume & drain inputs without leaking extra keystrokes while waiting for main.
        if let token = activeCaptureToken {
            if canSuppress {
                consumedPhysicalKeys.insert(physical)
            }

            if isRepeat || captureExhausted {
                return KeyMappingDecision(consume: canSuppress, output: nil, captured: nil)
            }

            capturedCount += 1

            if capturedCount >= captureLimit {
                captureExhausted = true
                completedCaptureToken = token
            }

            return KeyMappingDecision(consume: canSuppress, output: nil, captured: trigger, captureToken: token)
        }

        guard let rule = userRules[trigger] ?? profileRules[trigger] else {
            return KeyMappingDecision(consume: false, output: nil, captured: nil)
        }

        if rule.output.kind == .passthrough {
            return KeyMappingDecision(consume: false, output: nil, captured: nil)
        }

        if canSuppress {
            consumedPhysicalKeys.insert(physical)
            heldOutputs[physical] = rule.output
        }

        if rule.output.kind == .disabled {
            return KeyMappingDecision(consume: canSuppress, output: nil, captured: nil)
        }

        if isRepeat && !rule.output.repeats {
            return KeyMappingDecision(consume: canSuppress, output: nil, captured: nil)
        }

        return KeyMappingDecision(consume: canSuppress, output: rule.output, captured: nil)
    }
}
