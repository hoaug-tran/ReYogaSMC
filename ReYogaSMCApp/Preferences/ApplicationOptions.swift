// SPDX-License-Identifier: GPL-2.0-only
import AppKit

/// Supported AppleLanguages values. The system choice removes the app override.
enum AppLanguage: String, CaseIterable {
    case system
    case english = "en"
    case vietnamese = "vi"
    case simplifiedChinese = "zh-Hans"
    case italian = "it"

    var title: String {
        switch self {
        case .system:
            return localizedMessage("System language")
        case .english:
            return "English"
        case .vietnamese:
            return "Tiếng Việt"
        case .simplifiedChinese:
            return "简体中文"
        case .italian:
            return "Italiano"
        }
    }

    static func saved(in defaults: UserDefaults, domain: String = ReYogaConstants.suiteName) -> AppLanguage {
        guard let languages = defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String],
              let language = languages.first else {
            return .system
        }

        if language == "en" || language.hasPrefix("en-") {
            return .english
        }

        if language == "vi" || language.hasPrefix("vi-") {
            return .vietnamese
        }

        if language == "zh-Hans" || language.hasPrefix("zh-Hans-") || language == "zh-CN" || language == "zh-SG" {
            return .simplifiedChinese
        }

        if language == "it" || language.hasPrefix("it-") {
            return .italian
        }

        return .system
    }

    func save(in defaults: UserDefaults) {
        if self == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([rawValue], forKey: "AppleLanguages")
        }
    }
}

/// App appearance stored under `AppAppearance`. Auto follows the macOS Light or Dark setting.
enum AppAppearance: String, CaseIterable {
    case auto
    case light
    case dark

    var title: String {
        switch self {
        case .auto:
            return localizedMessage("Auto")
        case .light:
            return localizedMessage("Light")
        case .dark:
            return localizedMessage("Dark")
        }
    }

    static func saved(in defaults: UserDefaults) -> AppAppearance {
        defaults.string(forKey: "AppAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .auto
    }

    func save(in defaults: UserDefaults) {
        if self == .auto {
            defaults.removeObject(forKey: "AppAppearance")
        } else {
            defaults.set(rawValue, forKey: "AppAppearance")
        }
    }
}

extension AppAppearance {
    /// Applies the choice to every window; nil lets AppKit follow the system appearance.
    func apply() {
        switch self {
        case .auto:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum LaunchPresentation {
    static func showsWindow(isLoginLaunch: Bool, hideOnLogin: Bool) -> Bool {
        !isLoginLaunch || !hideOnLogin
    }
}
