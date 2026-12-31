// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Decodes registry values and compatibility rules without issuing firmware commands.
/// Missing, Boolean-as-number and out-of-range measurements stay unavailable.
struct HardwareSnapshot {
    static func preferenceIdentity(_ properties: NSDictionary) -> String {
        // IdeaVPC publishes ThinkFanProtocolVersion only once a fan backend attaches, which can follow the first
        // settings restore, so its identity always names version 1 and keeps one key for the whole session.
        let ideaVPC = properties["IOClass"] as? String == "IdeaVPC"
        return preferenceIdentity(
            properties,
            fanProtocol: ideaVPC ? 1 : integer(properties["ThinkFanProtocolVersion"]) ?? 0
        )
    }

    /// Profiles without any PCI subsystem ID up to 2.2.3, so a Mac SMBIOS kept them from matching.
    private static let profilesMatchedByPCISince224: Set<String> = ["legion5-gen7-arh"]

    /// Identities IdeaVPC settings may have been saved under, newest first: with a fan backend not attached yet,
    /// before 2.2.3, and without a profile where only a PCI ID added later names one.
    static func earlierPreferenceIdentities(_ properties: NSDictionary) -> [String] {
        guard properties["IOClass"] as? String == "IdeaVPC" else {
            return []
        }

        var identities = [preferenceIdentity(properties, fanProtocol: 0)]

        if (properties["FirmwareMachineType"] as? String ?? "").isEmpty,
           properties["ProfileMatchState"] as? String == "pci_matched",
           let profile = properties["HardwareProfile"] as? String, profilesMatchedByPCISince224.contains(profile),
           let unmatched = properties.mutableCopy() as? NSMutableDictionary {
            unmatched.removeObject(forKey: "HardwareProfile")
            identities += [1, 0].map { preferenceIdentity(unmatched, fanProtocol: $0) }
        }

        return identities.filter { !$0.isEmpty }
    }

    private static func preferenceIdentity(_ properties: NSDictionary, fanProtocol: Int) -> String {
        guard properties["FirmwareIdentityConflict"] as? Bool != true,
              let provider = properties["IOClass"] as? String, !provider.isEmpty else {
            return ""
        }

        let machine = properties["FirmwareMachineType"] as? String ?? ""
        let oem = properties["FirmwareDSDTOEMTableID"] as? String ?? ""
        let bios = properties["FirmwareBIOSFamily"] as? String ?? ""
        let profile = properties["HardwareProfile"] as? String ?? ""

        // A Mac SMBIOS hides the machine type, so the OEM table ID alone must be enough; it survives BIOS updates.
        guard !profile.isEmpty || !oem.isEmpty else {
            return ""
        }

        let components = [provider, machine, oem, bios, profile]

        guard components
            .allSatisfy({
                $0.utf8.count <= 128 && !$0.contains("|") && !$0.unicodeScalars
                    .contains(where: { CharacterSet.controlCharacters.contains($0) }) }) else {
            return ""
        }

        return (["v2"] + components + [
            String(integer(properties["ControlProtocolVersion"]) ?? 0),
            String(fanProtocol)
        ])
        .joined(separator: "|")
    }

    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }

        return number as? Int
    }

    static func fanRPM(_ value: Any?) -> Int {
        guard let value = integer(value), (0 ..< 0xffff).contains(value) else {
            return -1
        }

        return value
    }

    static func temperature(_ value: Any?) -> Double {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return -1
        }

        let celsius = number.doubleValue

        return celsius.isFinite && celsius > 0 && celsius < 125 ? celsius : -1
    }

    static func providerPriority(_ name: String) -> Int {
        switch name {
        case "ThinkVPC":
            return 4
        case "IdeaVPC":
            return 3
        case "ReYogaVPC":
            return 2
        case "DYVPC":
            return 1
        default:
            return 0
        }
    }

    static func powerRange(_ value: Any?, current: Any?) -> [String: Int]? {
        guard let range = value as? [String: Any], let current = integer(current),
              let low = integer(range["Min"]), let high = integer(range["Max"]), let step = integer(range["Step"]),
              low >= 0, high >= low, high <= Int(UInt32.max), step > 0,
              current >= low, current <= high else {
            return nil
        }

        var limits = ["Min": low, "Max": high, "Step": step]

        // Only firmware that reports a default publishes one.
        if let value = integer(range["Default"]), value >= low, value <= high {
            limits["Default"] = value
        }

        return limits
    }

    static func stale(_ props: NSDictionary, observedAge: TimeInterval, uptime: TimeInterval) -> Bool {
        let interval = (props["TelemetryIntervalMS"] as? Int) ?? 0
        let threshold = max(2, Double(max(0, interval)) / 1000 * 3)

        if props["SensorSampleTimeMS"] != nil {
            guard let sampleMS = props["SensorSampleTimeMS"] as? Double, sampleMS.isFinite,
                  sampleMS >= 0 else {
                return true
            }

            let age = uptime - sampleMS / 1000

            return age < -1 || age > threshold
        }

        return observedAge > threshold
    }

    static func manualFanFeature(_ feature: HardwareFeatureStatus?, protocolVersion: Int) -> HardwareFeatureStatus {
        guard let feature = feature else {
            return HardwareFeatureStatus(
                available: false,
                reason: "No verified manual fan interface",
                backend: "Unavailable"
            )
        }
        // Descriptor and versioned firmware control contract must agree.
        guard protocolVersion == 1 else {
            return HardwareFeatureStatus(
                available: false,
                reason: "Manual fan control requires a supported firmware protocol.",
                backend: "Unavailable"
            )
        }

        return feature
    }

    static func thinkSpeakerMuteLEDSupported(providerClass: String, properties: NSDictionary) -> Bool {
        providerClass == "ThinkVPC" && ((properties["MuteLEDSupport"] as? Bool) ?? true)
    }

    static func speakerMuteLEDSupported(providerClass: String, properties: NSDictionary) -> Bool {
        if providerClass == "ThinkVPC" {
            return thinkSpeakerMuteLEDSupported(providerClass: providerClass, properties: properties)
        }

        return providerClass == "IdeaVPC" && (properties["MuteLEDSupport"] as? Bool == true)
    }

    static func micMuteLEDSupported(providerClass: String, properties: NSDictionary) -> Bool {
        ["ThinkVPC", "IdeaVPC"].contains(providerClass) && (properties["MicMuteLEDSupport"] as? Bool == true)
    }

    /// Readback validation: drivers older than the capability key may still report state 2 set by firmware.
    static func alwaysOnUSBBatteryCap(_ properties: NSDictionary) -> Bool {
        (properties["AlwaysOnUSBBatteryCap"] as? Bool) ?? true
    }

    /// Offering AC + Battery needs the driver to report the capability, or firmware already in that state.
    /// Older drivers without the key reject the write, so an absent key does not offer it.
    static func offersAlwaysOnUSBBattery(_ properties: NSDictionary) -> Bool {
        properties["AlwaysOnUSBBatteryCap"] as? Bool == true || integer(properties["AlwaysOnUSBState"]) == 2
    }

    static func isThinkMuteLEDFixupEnabled(_ defaults: UserDefaults = ReYogaConstants.userDefaults) -> Bool {
        guard defaults.object(forKey: "ThinkMuteLEDFixup") != nil else {
            return true
        }

        return defaults.bool(forKey: "ThinkMuteLEDFixup")
    }
}
