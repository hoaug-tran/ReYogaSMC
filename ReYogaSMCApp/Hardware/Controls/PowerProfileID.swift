// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Power-profile IDs published by the driver as SmartFanMode. The values match Lenovo Game Zone
/// thermal-mode codes (Linux lenovo wmi-helpers.h); DYTC backends translate 1-3 to firmware modes.
/// Extreme is reported by Game Zone version 6 and newer and is readback only.
enum PowerProfileID {
    static let quiet = 1
    static let balanced = 2
    static let performance = 3
    static let extreme = 0xE0
    static let custom = 0xFF
    static let standard = quiet ... performance

    /// Values accepted as driver readback.
    static func isReadable(_ mode: Int, customSupported: Bool) -> Bool {
        standard.contains(mode) || mode == extreme || (customSupported && mode == custom)
    }

    /// Values the user may select and the app may persist.
    static func isSelectable(_ mode: Int, customSupported: Bool) -> Bool {
        standard.contains(mode) || (customSupported && mode == custom)
    }

    /// Profiles that keep their own fan curve. Custom is only read back where firmware supports it.
    static func hasOwnFanCurve(_ mode: Int) -> Bool {
        standard.contains(mode) || mode == custom
    }

    /// Profiles Lenovo Game Zone firmware runs as Balanced without a full-power adapter: GKCN
    /// SetSmartFanMode loads the battery Balanced table for them, while GetSmartFanMode keeps
    /// reporting the requested mode. Lenovo Legion Toolkit refuses both on battery.
    static func needsAdapter(_ mode: Int) -> Bool {
        mode == performance || mode == custom
    }

    /// Whether firmware runs `mode` as selected. Only firmware that reports adapter power
    /// (`adapterReported`) holds profiles on battery; `onBattery` is nil while the source is unknown.
    static func isAvailable(_ mode: Int, onBattery: Bool?, adapterReported: Bool) -> Bool {
        !(adapterReported && onBattery == true && needsAdapter(mode))
    }

    /// The profile firmware runs for the selected `mode`: Balanced while it keeps `mode` off battery
    /// power (GKCN _Q38 and SetSmartFanMode), `mode` otherwise. The adapter brings `mode` back.
    static func running(_ mode: Int, onBattery: Bool?, adapterReported: Bool) -> Int {
        isAvailable(mode, onBattery: onBattery, adapterReported: adapterReported) ? mode : balanced
    }

    /// The saved profile to select once the power source changed, or nil to leave the profile alone.
    /// Only a change is acted on, so a profile picked by hand holds until the next change.
    static func profile(
        afterSourceChangeFrom previous: Bool?,
        to onBattery: Bool?,
        onAdapter: Int?,
        onBatteryProfile: Int?
    ) -> Int? {
        guard let previous = previous, let onBattery = onBattery, previous != onBattery else {
            return nil
        }

        return onBattery ? onBatteryProfile : onAdapter
    }
}
