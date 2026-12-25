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
}
