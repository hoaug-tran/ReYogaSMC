// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

/// Shared window dimensions, semantic colors and appearance-aware presentation rules.
public enum AppTheme {
    enum ColorStyle: String {
        case subtle
        case colorful
    }

    /// Minimum and initial window dimensions in points. The controls view and window owner use the same bounds.
    public static let width: CGFloat = 680
    public static let height: CGFloat = 360
    public static let windowWidth: CGFloat = 680
    public static let windowHeight: CGFloat = 560
    /// Settings key for the translucent window background. It defaults to on.
    static let translucentWindowKey = "TranslucentWindow"

    public static var accent: Color {
        Colors.accent
    }

    public static var surface: Color {
        Colors.surface
    }

    public static var cpu: Color {
        Colors.cpu
    }

    public static var gpu: Color {
        Colors.gpu
    }

    public static var connected: Color {
        Colors.connected
    }

    static var memory: Color {
        Colors.memory
    }

    static var storage: Color {
        Colors.storage
    }

    static var warning: Color {
        Colors.warning
    }

    /// Low battery and temperatures at or above `hotCelsius`.
    static var critical: Color {
        Colors.critical
    }

    static let hotCelsius = 80.0

    /// SF Symbols 4 adds a filled-level thermometer; macOS 11 and 12 fall back to the plain one.
    static let hotSymbol = NSImage(systemSymbolName: "thermometer.high", accessibilityDescription: nil) != nil ?
        "thermometer.high" : "thermometer"

    /// SF Symbols 3 adds fan blades; macOS 11 falls back to wind.
    static let fanSymbol = NSImage(systemSymbolName: "fanblades", accessibilityDescription: nil) != nil ?
        "fanblades" : "wind"

    static func sensorColor(id: String, unit: String) -> Color {
        if unit == "RPM" || id == "cpu" {
            return cpu
        }

        if id == "gpu" {
            return gpu
        }

        if id == "smc:TM0P" || id == "smc:TM0D" {
            return memory
        }

        if id.hasPrefix("storage:") || id == "smc:TH0a" || id == "smc:TH0b" {
            return storage
        }

        return .secondary
    }

    public static func profile(_ mode: Int) -> Color {
        Colors.profile(mode)
    }

    public static func feature(_ icon: String) -> Color {
        Colors.feature(icon)
    }

    public static func batteryProgressColor(_ percent: Int?) -> Color {
        Colors.batteryProgressColor(percent)
    }

    public enum Colors {
        public static let accent = adaptive(light: (0.78, 0.29, 0.16), dark: (0.96, 0.56, 0.36))
        /// Card fill. Partly see-through so cards pick up the window tint and blur instead of reading as solid
        /// blocks on a translucent window.
        public static let surface = Color(NSColor.controlBackgroundColor).opacity(0.6)
        public static let windowBackground = Color(NSColor.windowBackgroundColor)

        public static let cpu = adaptive(light: (0.06, 0.44, 0.54), dark: (0.30, 0.76, 0.86))
        public static let gpu = adaptive(light: (0.74, 0.28, 0.10), dark: (0.97, 0.63, 0.40))
        public static let connected = adaptive(light: (0.08, 0.46, 0.28), dark: (0.30, 0.78, 0.52))
        static let memory = adaptive(light: (0.47, 0.32, 0.69), dark: (0.73, 0.61, 0.94))
        static let storage = adaptive(light: (0.18, 0.42, 0.70), dark: (0.43, 0.67, 0.96))
        static let warning = adaptive(light: (0.60, 0.38, 0.04), dark: (0.98, 0.77, 0.30))
        static let critical = adaptive(light: (0.78, 0.20, 0.18), dark: (0.98, 0.49, 0.43))

        public static func profile(_ mode: Int) -> Color {
            switch mode {
            case PowerProfileID.quiet:
                return Color(red: 0.06, green: 0.46, blue: 0.42)
            case PowerProfileID.balanced:
                return Color(red: 0.24, green: 0.38, blue: 0.72)
            case PowerProfileID.custom:
                return Color(red: 0.48, green: 0.32, blue: 0.70)
            default:
                return Color(red: 0.79, green: 0.20, blue: 0.18)
            }
        }

        public static func feature(_ icon: String) -> Color {
            if icon == "battery.75" || icon == AppTheme.fanSymbol {
                return cpu
            }

            if icon == "lightbulb" || icon == "powerplug" {
                return gpu
            }

            return accent
        }

        public static func batteryProgressColor(_ percent: Int?) -> Color {
            guard let percent = percent, (0 ... 100).contains(percent) else {
                return .secondary
            }

            if percent >= 80 {
                return connected
            }

            if percent >= 40 {
                return cpu
            }

            if percent >= 20 {
                return warning
            }

            return critical
        }

        public static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
            Color(NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [
                    .accessibilityHighContrastDarkAqua,
                    .accessibilityHighContrastAqua,
                    .darkAqua,
                    .aqua
                ])
                let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
                let rgb = isDark ? dark : light
                let increasedContrast = match == .accessibilityHighContrastAqua || match ==
                    .accessibilityHighContrastDarkAqua
                func component(_ value: CGFloat) -> CGFloat {
                    guard increasedContrast else {
                        return value
                    }

                    return isDark ? value + (1 - value) * 0.12 : value * 0.85
                }

                return NSColor(srgbRed: component(rgb.0), green: component(rgb.1), blue: component(rgb.2), alpha: 1)
            })
        }
    }
}
