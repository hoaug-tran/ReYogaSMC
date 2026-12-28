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
    static func storageKey(_ identity: String) -> String {
        "AppliedHardwareSettings." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Copies settings and fan curves saved under an earlier identity to the current one. Anything already saved
    /// under the current identity wins, and the earlier keys stay, so running this again changes nothing.
    static func adoptEarlierSettings(from earlier: String, to identity: String, defaults: UserDefaults) {
        let earlierKey = storageKey(earlier)
        let currentKey = storageKey(identity)

        guard earlier != identity else {
            return
        }

        for key in defaults.dictionaryRepresentation().keys
            where key == earlierKey || key.hasPrefix(earlierKey + ".") {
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
            values.removeValue(forKey: "CPUBoostPower")
            values.removeValue(forKey: "CPUSustainedPower")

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
