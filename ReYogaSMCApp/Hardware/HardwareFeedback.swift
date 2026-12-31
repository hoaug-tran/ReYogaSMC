// SPDX-License-Identifier: GPL-2.0-only
/// Hardware-operation feedback delivered to presentation code without importing UI frameworks.
enum HardwareFeedback {
    /// `actualRPM` is nil when no current reading was available to check the target.
    case fanTargetNotReached(label: String, targetRPM: Int, actualRPM: Int?)
    case powerProfile(Int)
    case curveRejected(String)
    case control(key: String, target: Int, title: String, failure: String?)
    case logoUnavailable(String)
    case detailedLogging(Bool)
    case message(String, durationMilliseconds: UInt32)
    case rgbDiscovery(available: Bool, reason: String)
    case rgbStopped(String)
    case rgbUnavailable(String)
    case rgbResult(title: String, failure: String?)
    case fanAccessFailed(Int32)
    case invalidFanLevel
    case driverRelease(DriverRelease.Compatibility)
}
