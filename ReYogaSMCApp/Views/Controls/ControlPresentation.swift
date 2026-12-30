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
            return "slider.horizontal.3"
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

extension CPULimit {
    var titleKey: LocalizedKey {
        switch self {
        case .boost:
            return .powerBoost
        case .sustained:
            return .powerSustained
        case .peak:
            return .powerPeak
        case .crossLoad:
            return .powerCrossLoad
        case .apu:
            return .powerAPU
        case .temperature:
            return .powerTemperatureLimit
        }
    }

    var unit: String {
        self == .temperature ? "°C" : "W"
    }

    /// One-line explanation shown in the section help.
    var summary: String {
        switch self {
        case .boost:
            return "Power for short bursts."
        case .sustained:
            return "Power held under long loads."
        case .peak:
            return "Ceiling for brief power spikes."
        case .crossLoad:
            return "Sustained CPU power while the GPU is also under load."
        case .apu:
            return "Power held by the CPU and its integrated graphics together."
        case .temperature:
            return "Temperature at which the CPU starts to slow down."
        }
    }

    /// Limits with a row in Tuning. Limits firmware locks in the running profile stay visible;
    /// firmware that does not report a limit publishes no range, so it gets no row.
    static func displayed(
        features: [String: HardwareFeatureStatus],
        ranges: [String: [String: Int]]
    ) -> [CPULimit] {
        allCases.filter { limit in
            guard ranges[limit.rawValue] != nil, let feature = features[limit.rawValue] else {
                return false
            }

            return feature.available || feature.state == .temporarilyUnavailable
        }
    }

    /// Current value and range, with the step when it is more than one unit.
    func rangeDescription(current: Int, range: [String: Int]) -> String {
        let low = range["Min"] ?? 0
        let high = range["Max"] ?? 0
        let step = range["Step"] ?? 0

        guard step > 1 else {
            return localizedMessage("Current %@ - Range %@", "\(current) \(unit)", "\(low)-\(high) \(unit)")
        }

        return localizedMessage(
            "Current %@ - Range %@ - Step %@",
            "\(current) \(unit)",
            "\(low)-\(high) \(unit)",
            "\(step) \(unit)"
        )
    }
}

/// Sections of Tuning for the running firmware. A control firmware has but does not accept yet is locked
/// with its reason; one firmware does not have is left out and listed in Diagnostics only.
struct CoolingSections: Equatable {
    let showsFullSpeed: Bool
    let showsFanCurve: Bool
    let showsFanTarget: Bool
    let cpuLimits: [CPULimit]
    let lockedCurveReason: String?
    let lockedCPUReason: String?

    /// `curvePanelReady` means the fan panel can drive the fans, now or once authorized.
    init(
        features: [String: HardwareFeatureStatus],
        ranges: [String: [String: Int]],
        hasCurvePanel: Bool,
        curvePanelReady: Bool
    ) {
        func exists(_ key: String) -> Bool {
            features[key].map { $0.available || ($0.state != .unsupported && $0.state != .unknown) } ?? false
        }

        func lockedReason(_ key: String) -> String? {
            exists(key) ? features[key]?.reason : nil
        }

        showsFullSpeed = exists("FanFullSpeed")
        // The fan panel sets the RPM target as its Manual mode. The target needs no fan authorization, so it
        // gets its own section only while the panel cannot drive the fans.
        showsFanTarget = (exists("Fan1TargetRPM") || exists("Fan2TargetRPM")) && !curvePanelReady
        showsFanCurve = hasCurvePanel
        cpuLimits = CPULimit.displayed(features: features, ranges: ranges)
        lockedCurveReason = hasCurvePanel ? nil : lockedReason("CustomFanCurve")
        lockedCPUReason = cpuLimits.isEmpty
            ? lockedReason(CPULimit.boost.rawValue) ?? lockedReason(CPULimit.sustained.rawValue) : nil
    }

    var isEmpty: Bool {
        !showsFullSpeed && !showsFanCurve && !showsFanTarget && cpuLimits.isEmpty && lockedCurveReason == nil &&
            lockedCPUReason == nil
    }
}

/// Fan modes of the picker. Manual holds the speed; Minimum only raises the firmware's fan table.
enum FanMode: Hashable {
    case automatic, manual, minimum, curve, fullSpeed

    /// ThinkPad levels hold the fan and include Full Speed. On IdeaVPC, Manual needs an RPM target and Minimum
    /// a fan table, and firmware with both offers both.
    static func offered(thinkPad: Bool, takesTarget: Bool, levelsAreMinimum: Bool) -> [FanMode] {
        guard !thinkPad else {
            return [.automatic, .manual, .curve, .fullSpeed]
        }

        return [.automatic] + (takesTarget ? [.manual] : []) + (levelsAreMinimum ? [.minimum] : []) + [.curve]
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
    if let limit = CPULimit(rawValue: key) {
        return "\(target) \(limit.unit)"
    }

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
        return localizedMessage("%@ RPM", String(target))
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
