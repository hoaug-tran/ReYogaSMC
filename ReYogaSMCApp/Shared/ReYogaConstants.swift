import Foundation

public enum ReYogaConstants {
    public static let suiteName = "org.reyoga.ReYogaSMC"
    public static var repositoryURL: String {
        Bundle.main.object(forInfoDictionaryKey: "ReYogaRepositoryURL") as? String
            ?? "https://github.com/hoaug-tran/ReYogaSMC"
    }
    public static var hardwareDefaults: UserDefaults {
        if Bundle.main.bundleIdentifier == suiteName { return .standard }
        return UserDefaults(suiteName: suiteName) ?? .standard
    }

    #if DEBUG
    static let isRendering = CommandLine.arguments.contains("--render-ui")
    static let reviewExpanded = isRendering && ProcessInfo.processInfo.environment["REYOGA_UI_EXPANDED"] == "1"
    static let isCheckingDriver = CommandLine.arguments.contains("--check-missing-driver")
    #else
    static let isRendering = false
    static let reviewExpanded = false
    static let isCheckingDriver = false
    #endif
    public static var userDefaults: UserDefaults {
        .standard
    }
}
