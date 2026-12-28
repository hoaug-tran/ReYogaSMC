// SPDX-License-Identifier: GPL-2.0-only
import Foundation

// Raw values are persisted in ControlsPage and used by existing installations.
/// Persisted navigation IDs and current destinations. The retired Device ID still redirects existing preferences.
enum ControlsPage: Int {
    case settings = -1
    case overview = 0
    case device = 1
    case cooling = 2
    case battery = 3
    case lighting = 4
    case diagnostics = 5
    case performance = 6

    /// Visible navigation order. Persisted enum values remain unchanged when the sidebar order changes.
    static let sidebar: [ControlsPage] = [.overview, .performance, .cooling, .battery, .lighting, .diagnostics]

    var destination: ControlsPage {
        self == .device ? .lighting : self
    }

    var sidebarTitle: LocalizedKey {
        self == .lighting ? .deviceSectionKeyboard : title
    }

    var title: LocalizedKey {
        switch self {
        case .settings:
            return .sidebarSettingsTooltip
        case .overview:
            return .sidebarTabOverview
        case .device:
            return .sidebarTabDevice
        case .cooling:
            return .sidebarTabCooling
        case .battery:
            return .sidebarTabBattery
        case .lighting:
            return .sidebarTabLighting
        case .diagnostics:
            return .sidebarTabDiagnostics
        case .performance:
            return .sidebarTabPerformance
        }
    }

    var symbol: String {
        switch self {
        case .settings:
            return "gearshape"
        case .overview:
            return "square.grid.2x2"
        case .device:
            return "laptopcomputer"
        case .cooling:
            return "wind"
        case .battery:
            return "battery.75"
        case .lighting:
            return "keyboard"
        case .diagnostics:
            return "waveform.path.ecg"
        case .performance:
            return "speedometer"
        }
    }

    var subtitle: LocalizedKey {
        switch self {
        case .settings:
            return .subtitleSettings
        case .overview:
            return .subtitleOverview
        case .device:
            return .subtitleDevice
        case .cooling:
            return .subtitleCooling
        case .battery:
            return .subtitleBattery
        case .lighting:
            return .subtitleLighting
        case .diagnostics:
            return .subtitleDiagnostics
        case .performance:
            return .subtitlePerformance
        }
    }
}

func powerDraftStorageKey(
    _ controlKey: String,
    titleKey: LocalizedKey,
    defaults: UserDefaults = .standard,
    bundle: Bundle = .main
) -> String {
    let key = "PowerDraft." + controlKey

    guard defaults.object(forKey: key) == nil else {
        return key
    }

    let currentTitle = bundle.localizedString(forKey: titleKey.rawValue, value: nil, table: nil)
    let legacyTitles = [currentTitle] + ["en", "vi"].compactMap { language -> String? in
        guard let path = bundle.path(forResource: language, ofType: "lproj"),
              let localizedBundle = Bundle(path: path) else {
            return nil
        }

        return localizedBundle.localizedString(forKey: titleKey.rawValue, value: nil, table: nil)
    }

    for title in legacyTitles {
        if let saved = defaults.string(forKey: "PowerDraft." + title) {
            defaults.set(saved, forKey: key)
            break
        }
    }

    return key
}

/// Fan ramps the app offers for the EC table curve. The driver accepts 2 to 5 (LegionFanControl and
/// LenovoLegionLinux both write them; lower changes speed faster). GKCN firmware loads 2, the fastest,
/// so the offered ramps only make changes more gradual; 0 keeps the firmware's own rows.
enum FanCurveRamp {
    static let firmware = 0
    static let choices = [3, 4, 5]
    static let labels = [firmware: "Firmware", 3: "Gradual", 4: "More gradual", 5: "Most gradual"]
}

func controlValueLabel(_ key: String, target: Int) -> String {
    switch key {
    case "FanCurveRamp":
        return FanCurveRamp.labels[target] ?? localizedMessage("Unknown (%@)", String(target))
    case "SmartFanMode":
        return [
            PowerProfileID.quiet: "Quiet",
            PowerProfileID.balanced: "Balanced",
            PowerProfileID.performance: "Performance",
            PowerProfileID.extreme: "Extreme",
            PowerProfileID.custom: "Custom"
        ][
            target
        ] ??
            localizedMessage(
                "Unknown (%@)",
                String(target)
            )
    case "AlwaysOnUSBState":
        return [0: "Off", 1: "AC power", 2: "AC + battery"][target] ?? localizedMessage(
            "Unknown (%@)",
            String(target)
        )
    case "ChargeStartThreshold", "ChargeStopThreshold":
        return "\(target)%"
    case "BatteryIndex":
        return target == 1 ? "Primary" : "Secondary"
    case "BacklightLevel":
        return String(target)
    case "BacklightTimeout":
        return target == 0 ? localizedMessage("Off") : localizedMessage(
            "%@ seconds",
            String(target)
        )
    case "CPUPowerReset":
        return "Restored"
    case "Fan1TargetRPM", "Fan2TargetRPM":
        return localizedMessage("%@ RPM minimum", String(target))
    case "CPUBoostPower", "CPUSustainedPower":
        return "\(target) W"
    default:
        return target == 0 ? "Off" : "On"
    }
}

/// User-facing explanation for a driver from another release; nil when the releases match.
func driverReleaseMessage(_ compatibility: DriverRelease.Compatibility) -> String? {
    switch compatibility {
    case .matched:
        return nil
    case let .mismatched(app, driver):
        return localizedMessage(
            "Driver %@ and app %@ come from different releases. Install both from the same release and restart.",
            driver,
            app
        )
    case let .incompatible(app, driver?):
        return localizedMessage(
            "Driver %@ is too far from app %@. Controls stay off until both come from the same release and you restart.",
            driver,
            app
        )
    case .incompatible(_, nil):
        return localizedMessage(
            "The loaded driver is older than this app. Controls stay off until you install the matching driver and restart."
        )
    }
}
