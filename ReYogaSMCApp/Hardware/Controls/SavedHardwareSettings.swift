// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import CryptoKit

struct SavedControlValue: Codable, Equatable {
    var value: Int
    var boolean: Bool
    var powerProfile: Int?
}

/// Versioned settings for one structured hardware identity.
/// Record confirmed changes only; reset operations remove the corresponding saved edits.
struct SavedHardwareSettings: Codable, Equatable {
    var version = 1
    var identity: String
    var values: [String: SavedControlValue] = [:]
    /// Profiles selected when the adapter is connected or removed; nil leaves the profile unchanged.
    /// Optional so settings saved before these fields still decode.
    var profileOnAdapter: Int?
    var profileOnBattery: Int?
    /// Confirmed CPU limits by power profile and driver property, applied again only while `keepsCPULimits` is set.
    /// Optional, like the next two fields, so settings saved before them still decode.
    var cpuLimits: [Int: [String: Int]]?
    var keepsCPULimits: Bool?
    /// Set when a session that ended unexpectedly turned `keepsCPULimits` off, until the user changes it.
    var cpuLimitsStopped: Bool?
    static func storageKey(_ identity: String) -> String {
        "AppliedHardwareSettings." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Preference key of a fan mode the fan panel saved for `identity`.
    static func fanModeKey(_ identity: String, _ name: String) -> String {
        "ThinkFanSettings.\(identity).\(name)"
    }

    /// Copies settings, fan curves and fan modes saved under an earlier identity to the current one. Anything already
    /// saved under the current identity wins, and the earlier keys stay, so running this again changes nothing.
    static func adoptEarlierSettings(from earlier: String, to identity: String, defaults: UserDefaults) {
        let earlierKey = storageKey(earlier)
        let currentKey = storageKey(identity)

        guard earlier != identity else {
            return
        }

        let savedKeys = defaults.dictionaryRepresentation().keys
        let earlierMode = fanModeKey(earlier, "")

        // The level, curve choice and kind describe one mode, so they move together or not at all.
        if !savedKeys.contains(where: { $0.hasPrefix(fanModeKey(identity, "")) }) {
            for key in savedKeys where key.hasPrefix(earlierMode) {
                defaults.set(
                    defaults.object(forKey: key),
                    forKey: fanModeKey(identity, String(key.dropFirst(earlierMode.count)))
                )
            }
        }

        for key in savedKeys where key == earlierKey || key.hasPrefix(earlierKey + ".") {
            let target = currentKey + key.dropFirst(earlierKey.count)

            guard defaults.object(forKey: target) == nil, let data = defaults.data(forKey: key) else {
                continue
            }

            guard key == earlierKey else {
                defaults.set(data, forKey: target)
                continue
            }

            // The settings record names its identity, and loading rejects a record saved for another one.
            guard var settings = try? JSONDecoder().decode(SavedHardwareSettings.self, from: data),
                  settings.version == 1, settings.identity == earlier else {
                continue
            }

            settings.identity = identity

            if let renamed = try? JSONEncoder().encode(settings) {
                defaults.set(renamed, forKey: target)
            }
        }
    }

    mutating func record(_ key: String, value: SavedControlValue) {
        if key == "CPUPowerReset" {
            value.powerProfile.map { cpuLimits?[$0] = nil }

            return
        }

        if CPULimit(rawValue: key) != nil {
            value.powerProfile.map { cpuLimits = (cpuLimits ?? [:]).merging([$0: [key: value.value]]) {
                $0.merging($1) { _, new in new }
            } }

            return
        }

        if key == "FanControlMode", value.value == 0 {
            values.removeValue(forKey: "Fan1TargetRPM")
            values.removeValue(forKey: "Fan2TargetRPM")

            return
        }

        values[key] = value

        if value.value == 1 && (key == "ConservationMode" || key == "RapidChargeMode") {
            values[key == "ConservationMode" ? "RapidChargeMode" : "ConservationMode"] = SavedControlValue(
                value: 0,
                boolean: true
            )
        }
    }
}
