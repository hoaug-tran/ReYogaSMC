import Foundation

/// One driver feature's availability, backend and explanation.
/// Raw state strings match the driver protocol; labels are localized only for display.
public struct HardwareFeatureStatus: Equatable {
    public enum State: String, Equatable {
        case unknown
        case unsupported
        case readOnly = "read_only"
        case readWrite = "read_write"
        case firmwareBlocked = "firmware_blocked"
        case temporarilyUnavailable = "temporarily_unavailable"

        public var label: String {
            switch self {
            case .readWrite:
                return "Read/Write"
            case .readOnly:
                return "Read-Only"
            case .firmwareBlocked:
                return "Firmware Blocked"
            case .temporarilyUnavailable:
                return "Temporarily Unavailable"
            case .unsupported:
                return "Unsupported"
            case .unknown:
                return "Unknown"
            }
        }
    }

    public let available: Bool
    public let reason: String
    public let backend: String
    public let state: State

    public init(available: Bool, reason: String, backend: String, state: State? = nil) {
        self.available = available
        self.reason = reason
        self.backend = backend
        self.state = state ?? (available ? .readWrite : .unsupported)
    }

    /// Driver control-property keys mapped to presentation labels. Keep keys unchanged across app/driver versions.
    public static let catalog: [String: String] = [
        "ChargeStartThreshold": "Charge Start", "ChargeStopThreshold": "Charge Stop", "BatteryIndex": "Battery",
        "InhibitCharge": "Inhibit Charge", "ForceDischarge": "Force Discharge",
        "SmartFanMode": "Power Profile", "ConservationMode": "Conservation", "RapidChargeMode": "Rapid Charge",
        "DisplayOverDrive": "Display Overdrive", "TouchpadLock": "Touchpad Lock",
        "AlwaysOnUSBState": "Always-On USB", "FnlockMode": "Fn Lock", "BacklightLevel": "Keyboard Backlight",
        "BacklightTimeout": "Keyboard idle timeout", "PrivacyGuard": "PrivacyGuard",
        "YLogoStatus": "Logo Lighting", "PortLighting": "Port Lighting", "FanFullSpeed": "Full Speed",
        "FanControlMode": "Manual Fan Control",
        "Fan1TargetRPM": "Fan 1 Minimum", "Fan2TargetRPM": "Fan 2 Minimum",
        "CPUBoostPower": "CPU Boost Power Limit", "CPUSustainedPower": "CPU Sustained Power Limit",
        "CPUPowerReset": "Reset CPU Power Limits", "GPUPowerLimit": "GPU Power Limit", "CPUOverclock": "CPU Overclock",
        "GPUOverclock": "GPU Overclock", "HybridGraphics": "Hybrid / Discrete Graphics"
    ]
}
