import Foundation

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

enum LaunchPresentation {
    static func showsWindow(isLoginLaunch: Bool, hideOnLogin: Bool) -> Bool {
        !isLoginLaunch || !hideOnLogin
    }
}
