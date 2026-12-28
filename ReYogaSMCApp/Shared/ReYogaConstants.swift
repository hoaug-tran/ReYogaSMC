// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Application identity, preference-domain selection and DEBUG-only fixture entry points.
public enum ReYogaConstants {
    /// Stable preference-domain and application bundle identity. Existing hardware settings depend on this value.
    public static let suiteName = "org.reyoga.ReYogaSMC"
    public static var repositoryURL: String {
        Bundle.main.object(forInfoDictionaryKey: "ReYogaRepositoryURL") as? String
            ?? "https://github.com/hoaug-tran/ReYogaSMC"
    }

    public static var hardwareDefaults: UserDefaults {
        if Bundle.main.bundleIdentifier == suiteName {
            return .standard
        }

        return UserDefaults(suiteName: suiteName) ?? .standard
    }

    #if DEBUG
        /// Debug builds turn on detailed logging by default and label their version as a debug build.
        public static let isDebugBuild = true
    #else
        public static let isDebugBuild = false
    #endif

    #if DEBUG
        /// DEBUG-only fixture flags. Release builds hard-code them off so command-line arguments cannot select fake
        /// hardware state.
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
