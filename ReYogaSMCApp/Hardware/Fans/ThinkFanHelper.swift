// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 11/5/20.
//  Copyright © 2020 Zhen. All rights reserved.
import Foundation
import Combine
import CoreFoundation
#if canImport(IOKit)
    import IOKit
#endif

/// HFSP fan control byte (EC 0x2f) as documented by thinkpad-acpi; mirrors ReYogaControl in
/// ControlValidation.hpp. Bit 7 selects firmware Auto, bit 6 selects disengaged full speed and
/// bits 2-0 hold the manual level.
enum ThinkFanLevel {
    static let autoBit: UInt8 = 0x80
    static let fullSpeedBit: UInt8 = 0x40
    static let manual = 1 ... 7
    /// Full speed is requested as the full-speed bit plus manual level 7 (0x47).
    static let fullSpeed = Int(kRYSMCFanCurveFullSpeed)
    static let auto = 0x80
    /// Auto value read back in captured X1 Tablet Gen 3 and T480 diagnostics; used to restore Auto.
    static let autoRestore = 0x84
    /// Out-of-byte-range request that samples RPM and the control byte without writing.
    static let queryRPM = UInt64(kRYSMCFanQueryRPM)
    /// Tachometer value firmware reports when the fan speed is unavailable.
    static let rpmUnavailable = 0xffff

    static func isAuto(_ level: Int) -> Bool {
        level == auto || level == autoRestore
    }
}

struct ThinkFanReading {
    let rpm: Int?
    let control: UInt8?

    init(_ properties: [String: Any]?) {
        func number(_ key: String) -> Int? {
            guard let value = properties?[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite, value.doubleValue == Double(value.intValue) else {
                return nil
            }

            return value.intValue
        }

        rpm = number("RPM").flatMap { (0 ..< ThinkFanLevel.rpmUnavailable).contains($0) ? $0 : nil }
        control = number("Control").flatMap { Self.validControl($0) ? UInt8($0) : nil }
    }

    /// Accept a manual level, or one mode bit with a level; bits 5-3 must be clear.
    static func validControl(_ raw: Int) -> Bool {
        let level = raw & 0x07

        return raw == level || raw == Int(ThinkFanLevel.fullSpeedBit) | level || raw == Int(ThinkFanLevel.autoBit) |
            level
    }
}

struct ThinkFanSnapshot {
    /// Maximum age in seconds of a driver-published fan sample used by app-side control decisions.
    static let maximumAge: TimeInterval = 3
    let sampledAt: TimeInterval
    let main: ThinkFanReading
    let secondary: ThinkFanReading

    init?(_ properties: [String: Any]?) {
        guard let time = properties?["SensorSampleTimeMS"] as? NSNumber,
              CFGetTypeID(time) != CFBooleanGetTypeID(), time.doubleValue.isFinite,
              time.doubleValue >= 0 else {
            return nil
        }

        sampledAt = time.doubleValue / 1000
        main = ThinkFanReading(properties?["Fan1"] as? [String: Any])
        secondary = ThinkFanReading(properties?["Fan2"] as? [String: Any])
    }

    func isCurrent(at uptime: TimeInterval, after previous: TimeInterval) -> Bool {
        sampledAt >= previous && sampledAt <= uptime && uptime - sampledAt <= Self.maximumAge
    }
}

struct ThinkFanCurvePoint: Codable, Equatable {
    var temperature: Int
    var level: Int
}

struct ThinkFanCurvePolicy {
    /// IdeaVPC::fanCurveBackendName for the WMI Other Mode fan targets.
    static let otherModeTargetBackend = "WMI Other Mode"
    /// IdeaVPC::fanCurveBackendName for the firmware fan table.
    static let firmwareTableBackend = "WMI Fan Table"

    static func supported(_ properties: NSDictionary) -> Bool {
        unavailableReason(properties) == nil
    }

    static func hasCustomFanCurveCapability(_ properties: NSDictionary) -> Bool {
        if properties["CustomFanCurve"] as? Bool == true {
            return true
        }

        guard let features = properties["FeatureStatus"] as? NSDictionary,
              let curve = features["CustomFanCurve"] as? NSDictionary else {
            return false
        }

        return curve["Available"] as? Bool == true
    }

    static func customFanCurveBackend(_ properties: NSDictionary) -> String? {
        ((properties["FeatureStatus"] as? NSDictionary)?["CustomFanCurve"] as? NSDictionary)?["Backend"] as? String
    }

    /// Saved with a fan mode, so these names never change.
    private enum LevelKind: String {
        case level, minimum, target
    }

    /// What a fan level controls with this firmware and driver: a ThinkPad level, a minimum in the firmware fan
    /// table or an RPM target, and whether it drives both fans.
    static func levelKind(_ properties: NSDictionary) -> String {
        guard properties["IOClass"] as? String == "IdeaVPC" else {
            return LevelKind.level.rawValue
        }

        guard customFanCurveBackend(properties) == otherModeTargetBackend else {
            return LevelKind.minimum.rawValue
        }

        let features = properties["FeatureStatus"] as? NSDictionary
        let minimum = (features?["FanMinimumLevel"] as? NSDictionary)?["Available"] as? Bool == true

        return (minimum ? LevelKind.minimum : .target).rawValue + (coversBothTargets(properties) ? bothFansSuffix : "")
    }

    private static let bothFansSuffix = "+both"

    /// Drivers up to 2.2.3 report "Dual fan" where fan 2 takes a target and set only the fan they are asked for.
    private static func coversBothTargets(_ properties: NSDictionary) -> Bool {
        customFanCurveBackend(properties) == otherModeTargetBackend && properties["Fan2TargetRPM"] != nil &&
            properties["Dual fan"] as? Bool != true
    }

    /// Whether a saved mode still controls what it did when it was saved. Releases up to 2.2.3 saved no `savedKind`;
    /// their mode comes back wherever it can only mean one thing.
    static func restores(curve: Bool, savedKind: String?, _ properties: NSDictionary) -> Bool {
        let both = coversBothTargets(properties)

        guard let savedKind = savedKind else {
            return !both && (curve || customFanCurveBackend(properties) != otherModeTargetBackend ||
                levelKind(properties) != LevelKind.minimum.rawValue)
        }

        return curve ? savedKind.hasSuffix(bothFansSuffix) == both : savedKind == levelKind(properties)
    }

    static func unavailableReason(_ properties: NSDictionary) -> String? {
        guard let ioClass = properties["IOClass"] as? String else {
            return "Custom Curve is not supported by this driver interface."
        }

        guard ioClass == "ThinkVPC" || (ioClass == "IdeaVPC" && Self.hasCustomFanCurveCapability(properties)) else {
            return "Custom Curve is not supported by this driver interface."
        }

        guard properties["SafeMode"] as? Bool != true
        else {
            return "Safe Mode blocks fan control. Disable -reysafe and restart macOS."
        }

        guard properties["ThinkFanProtocolVersion"] as? Int == 1
        else {
            return "Update the app and kext, then reconnect to enable ThinkPad fan control."
        }

        guard ioClass == "IdeaVPC" || properties["EC Capability"] as? String == "RW" else {
            return "Manual fan control needs EC read/write helpers. Open Diagnostics > Generate ThinkPad SSDT… to check and add missing helpers."
        }

        guard properties["ThinkFanAccessFailed"] as? Bool != true
        else {
            return "Fan access is paused pending selector recovery. Try Auto, then export diagnostics if recovery fails."
        }

        guard properties["ThinkFanCurveVersion"] as? Int == 1
        else {
            return "Custom Curve needs a driver watchdog. Update both the app and kext, then restart macOS."
        }

        return nil
    }

    /// Curve temperatures are whole degrees Celsius; at or above fullSpeedCelsius the curve forces full speed.
    static let temperatureRange = 30 ... 95
    static let fullSpeedCelsius = 95
    static let pointCount = 2 ... 10
    /// A lower level is applied only after the temperature stays this far below the current
    /// point for downshiftDelay seconds, which keeps the fan from oscillating at a threshold.
    static let downshiftHysteresisCelsius = 3
    static let downshiftDelay: TimeInterval = 10
    /// The curve stops when CPU temperature is older than this. It stays below the driver's
    /// 6 s lease (kThinkFanLeaseDurationMS) so a stalled app never outlives the driver watchdog,
    /// while a short main-thread stall does not end the curve.
    static let temperatureTimeout: TimeInterval = 5
    /// Readings outside this range are treated as sensor faults, not curve input.
    static let plausibleCelsius = 0.0 ..< 125.0

    /// Default editable ThinkPad draft: Celsius thresholds and encoded levels; the last point requests full speed.
    /// This is an app policy, not a calibration or a claim of support for another model.
    static let defaults = [
        ThinkFanCurvePoint(temperature: 50, level: 4),
        ThinkFanCurvePoint(temperature: 70, level: 5),
        ThinkFanCurvePoint(temperature: 80, level: 7),
        ThinkFanCurvePoint(temperature: 88, level: ThinkFanLevel.fullSpeed)
    ]
    /// Alternative editable draft for an explicitly advertised IdeaVPC curve backend.
    /// The presence of these points alone never enables firmware writes.
    static let legionDefaults = [
        ThinkFanCurvePoint(temperature: 45, level: 1),
        ThinkFanCurvePoint(temperature: 52, level: 1),
        ThinkFanCurvePoint(temperature: 58, level: 2),
        ThinkFanCurvePoint(temperature: 64, level: 3),
        ThinkFanCurvePoint(temperature: 70, level: 4),
        ThinkFanCurvePoint(temperature: 76, level: 5),
        ThinkFanCurvePoint(temperature: 82, level: 6),
        ThinkFanCurvePoint(temperature: 88, level: 7),
        ThinkFanCurvePoint(temperature: 92, level: 7),
        ThinkFanCurvePoint(temperature: 95, level: ThinkFanLevel.fullSpeed)
    ]
    static func valid(_ points: [ThinkFanCurvePoint]) -> Bool {
        guard pointCount.contains(points.count), points.last?.level == ThinkFanLevel.fullSpeed else {
            return false
        }

        for (index, point) in points.enumerated() {
            guard temperatureRange.contains(point.temperature),
                  ThinkFanLevel.manual.contains(point.level) || point.level == ThinkFanLevel.fullSpeed else {
                return false
            }

            if index > 0,
               points[index - 1].temperature >= point.temperature || points[index - 1].level > point
                   .level {
                return false
            }
        }

        return true
    }

    /// EC table points a row-table request carries (kThinkFanCurveRows); each takes a 3-bit level.
    static let tableRows = 10
    static let tableRowBits = 3

    /// The level a valid curve asks for at a temperature: the line between the neighbouring points,
    /// rounded to the nearest level. The first point's level applies below it and the last point's
    /// above it. Full speed counts as the level above 7, so the curve reaches it halfway along the
    /// line to its point.
    static func level(at temperature: Double, points: [ThinkFanCurvePoint]) -> Int {
        guard let index = points.lastIndex(where: { Double($0.temperature) <= temperature }) else {
            return points.first?.level ?? ThinkFanLevel.manual.lowerBound
        }

        let point = points[index]

        guard index + 1 < points.count else {
            return point.level
        }

        let fullSpeedRank = ThinkFanLevel.manual.upperBound + 1
        let rank = { (level: Int) in level == ThinkFanLevel.fullSpeed ? fullSpeedRank : level }
        let next = points[index + 1]
        let fraction = (temperature - Double(point.temperature)) / Double(next.temperature - point.temperature)
        let level = rank(point.level) + Int((fraction * Double(rank(next.level) - rank(point.level))).rounded())

        return level == fullSpeedRank ? ThinkFanLevel.fullSpeed : level
    }

    /// The firmware curve as editable points from the driver's FanCurveFirmwarePoints: the entry
    /// temperature and level of each EC table point. Points entered below the editable range start
    /// the curve at its lower bound, points between two of the same level are left out as they do
    /// not change the line, and the curve ends at full speed at fullSpeedCelsius, which the table
    /// backend runs as its top speed. Every EC point then reads its own level from the curve.
    static func firmwareCurve(_ pairs: [Int]) -> [ThinkFanCurvePoint]? {
        guard pairs.count >= 2, pairs.count % 2 == 0, pairs.count / 2 <= tableRows else {
            return nil
        }

        var points: [ThinkFanCurvePoint] = []

        for index in stride(from: 0, to: pairs.count, by: 2) {
            let point = ThinkFanCurvePoint(
                temperature: max(temperatureRange.lowerBound, pairs[index]),
                level: pairs[index + 1]
            )

            guard ThinkFanLevel.manual.contains(point.level) else {
                return nil
            }

            guard point.temperature < fullSpeedCelsius else {
                break
            }

            if points.last?.temperature == point.temperature {
                points[points.count - 1] = point
            } else {
                points.append(point)
            }
        }

        points.append(ThinkFanCurvePoint(temperature: fullSpeedCelsius, level: ThinkFanLevel.fullSpeed))
        points = points.indices.filter { index in
            index == 0 || index == points.count - 1 ||
                points[index - 1].level != points[index].level || points[index + 1].level != points[index].level
        }.map { points[$0] }

        return valid(points) ? points : nil
    }

    /// Row-table request for a valid curve on EC table points entered at the given temperatures.
    /// Each point takes the curve's level at its entry temperature, as a table written on Windows
    /// holds one level per point; points from fullSpeedCelsius up take the table's top level, where
    /// the curve itself requests full speed. Points past the table repeat its last level. Nil when
    /// the inputs cannot describe a table.
    static func rowTableRequest(_ points: [ThinkFanCurvePoint], entries: [Int]) -> UInt64? {
        guard valid(points), (1 ... tableRows).contains(entries.count),
              zip(entries, entries.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return nil
        }

        let top = ThinkFanLevel.manual.upperBound
        var levels = entries.map { entry -> Int in
            entry < fullSpeedCelsius ? min(level(at: Double(entry), points: points), top) : top
        }

        while levels.count < tableRows {
            levels.append(levels[levels.count - 1])
        }

        return levels.enumerated().reduce(UInt64(kRYSMCFanCurveRowTable)) { request, row in
            request | UInt64(row.element) << UInt64(row.offset * tableRowBits)
        }
    }

    /// Level of the last EC point in a row-table request, which the driver echoes as the control byte.
    static func rowTableTopLevel(_ request: UInt64) -> UInt64 {
        request >> UInt64((tableRows - 1) * tableRowBits) & (1 << UInt64(tableRowBits) - 1)
    }

    static func isRowTableRequest(_ request: UInt64) -> Bool {
        request & UInt64(kRYSMCFanCurveRowTable) != 0
    }

    private(set) var target: Int?
    private var lowerSince: TimeInterval?
    mutating func reset() {
        target = nil
        lowerSince = nil
    }

    mutating func sample(_ temperature: Double, now: TimeInterval, points: [ThinkFanCurvePoint]) -> Int? {
        guard Self.valid(points), temperature.isFinite, temperature > 0,
              Self.plausibleCelsius.contains(temperature) else {
            return nil
        }

        let desired = temperature >= Double(Self.fullSpeedCelsius) ? ThinkFanLevel.fullSpeed
            : Self.level(at: temperature, points: points)

        guard let current = target else {
            target = desired

            return desired
        }

        if desired >= current {
            target = desired
            lowerSince = nil

            return desired
        }

        // The lowest temperature at which the curve reaches the current level.
        let threshold = Self.temperatureRange.first { Self.level(at: Double($0), points: points) >= current } ??
            Self.fullSpeedCelsius

        guard temperature < Double(threshold - Self.downshiftHysteresisCelsius) else {
            lowerSince = nil

            return current
        }

        if lowerSince == nil {
            lowerSince = now
        }

        if now - (lowerSince ?? now) >= Self.downshiftDelay {
            let lower = current == ThinkFanLevel.fullSpeed ? ThinkFanLevel.manual.upperBound : current - 1
            target = max(desired, lower)
            lowerSince = nil
        }

        return target
    }
}

enum CurveStopReason: String, CaseIterable {
    case userOrLifecycle = "user_or_lifecycle"
    case hardwareIdentityChanged = "hardware_identity_changed"
    case temperatureTimeout = "temperature_timeout"
    case fanOrTemperatureUnavailable = "fan_or_temperature_unavailable"
    case writeOrReadbackFailed = "write_or_readback_failed"
    case capabilityOrTemperatureLost = "capability_or_temperature_lost"
    case wakeRequiresRestart = "wake_requires_restart"
    case connectionClosed = "connection_closed"
    case systemSleep = "system_sleep"
    case driverConnectionChanged = "driver_connection_changed"
    case monitoringStopped = "monitoring_stopped"
    case appShutdown = "app_shutdown"
}

/// Firmware curve published by the IdeaVPC EC table backend: FanCurveRowTable marks a driver that
/// accepts row-table requests, FanCurveFirmwarePoints holds the entry temperature and level of each
/// EC point and FanCurveFirmwareProfile is the SmartFan mode whose table the points describe.
/// FanCurveRunningLevel is the level of the point a row-table curve currently runs.
struct ThinkFanFirmwareCurve {
    let rowTable: Bool
    let pairs: [Int]
    var profile: Int
    let runningLevel: Int?

    init(_ properties: NSDictionary) {
        rowTable = properties["FanCurveRowTable"] as? Bool == true
        pairs = (properties["FanCurveFirmwarePoints"] as? [NSNumber])?.map(\.intValue) ?? []
        profile = (properties["FanCurveFirmwareProfile"] as? NSNumber)?.intValue ?? 0
        runningLevel = (properties["FanCurveRunningLevel"] as? NSNumber)?.intValue
    }

    var entries: [Int] {
        stride(from: 0, to: pairs.count - 1, by: 2).map { pairs[$0] }
    }
}

class ThinkFanHelper: ObservableObject {
    let connect: io_connect_t
    let main: Bool
    let defaults = ReYogaConstants.hardwareDefaults
    @Published private(set) var enable = false
    @Published private(set) var curveEnabled = false
    @Published private(set) var curveStatus = ""
    @Published private(set) var curveStopReason = ""
    @Published var curvePoints = ThinkFanCurvePolicy.defaults
    @Published var pendingCurveResume = false
    var resumeCurveAfterWake = false
    /// The saved mode has not been read back at startup yet; sleep can drop that first query.
    var startupRestorePending = false
    /// The curve the driver last accepted, for a resume when no hardware identity gives it a storage key.
    private var acceptedCurveWithoutStorage: [ThinkFanCurvePoint]?
    private(set) var resumeRequestedTime: TimeInterval = 0
    private var curvePolicy = ThinkFanCurvePolicy()
    private var curveSampleTime: TimeInterval = 0
    private var curveWriteTime: TimeInterval = 0
    private var lastCurveTarget: Int?
    private var lastCurveRequest: UInt64?
    /// Entry temperatures of the EC table points, set while the driver accepts row-table curves.
    /// A profile switch drops them, since each mode loads its own table (8 to 10 points); the
    /// curve sends single levels until the driver publishes the new mode's points.
    private var rowTableEntries: [Int] = []
    private(set) var curveRecoveryPending = false
    private var wakeRecoveryAttempts = 0
    private var lastWakeRecoveryTime: TimeInterval = 0
    private let accessQueue = DispatchQueue(label: "org.reyogasmc.think-fan")
    private var pollingPaused = false // accessQueue only
    private(set) var pollGeneration: UInt64 = 0
    private var curveGeneration: UInt64 = 0
    private(set) var curveRequestPending = false
    @Published private(set) var currentPowerProfile: Int = 0
    private var isProfileTransitioning = false
    var curveStorageKey: String?
    var canRecoverAutomatic: Bool {
        connect != 0
    }

    @Published private(set) var level = 4
    /// Level of the point a row-table curve runs; the confirmed level is the table's top level.
    @Published private(set) var runningLevel: Int?
    @Published private(set) var rpm: Int?
    var minimumLevel: Int {
        defaults.bool(forKey: "AllowFanStop") ? 0 : 1
    }

    /// Recovery retries at most five times, one second apart; opted-in curve resume expires after five seconds.
    private static let automaticLevel = UInt8(ThinkFanLevel.autoRestore)
    private static let maximumWakeRecoveryAttempts = 5
    private static let wakeRecoveryInterval: TimeInterval = 1
    private static let curveResumeTimeout: TimeInterval = 5
    private static let fullSpeedLevel = UInt8(ThinkFanLevel.fullSpeed)
    private static let queryRPMLevel = ThinkFanLevel.queryRPM

    @Published private(set) var savedLevel = UInt8(ThinkFanLevel.auto)
    private var startupLevel: UInt8?
    var persistedLevel: UInt8 {
        curveEnabled || curveRecoveryPending ? Self.automaticLevel : startupLevel ?? savedLevel
    }

    var isAutomatic: Bool {
        savedLevel & ThinkFanLevel.autoBit != 0
    }

    var isFullSpeed: Bool {
        savedLevel & ThinkFanLevel.fullSpeedBit != 0
    }

    private let feedback: (HardwareFeedback) -> Void
    private let saveStartupMode: (UInt8) -> Void
    private let saveCurveMode: (Bool) -> Void
    /// True while the driver comes from a release the app cannot share controls with; only Auto is sent then.
    private let blocksWrites: () -> Bool
    init(
        connection: io_connect_t,
        isMainFan: Bool,
        feedback: @escaping (HardwareFeedback) -> Void = { _ in },
        saveStartupMode: @escaping (UInt8) -> Void = { _ in },
        saveCurveMode: @escaping (Bool) -> Void = { _ in },
        blocksWrites: @escaping () -> Bool = { false }
    ) {
        self.feedback = feedback
        self.blocksWrites = blocksWrites
        self.connect = connection
        self.main = isMainFan
        self.saveStartupMode = saveStartupMode
        self.saveCurveMode = saveCurveMode
        enable = connect != 0
    }

    #if DEBUG
        func loadUIReview(rpm: Int, curve: Bool, powerProfile: Int, level: Int?, stopReason: String) {
            guard CommandLine.arguments.contains("--render-ui"), connect == 0 else {
                return
            }

            self.rpm = rpm
            currentPowerProfile = PowerProfileID.hasOwnFanCurve(powerProfile) ? powerProfile : 0
            enable = true
            curveEnabled = curve
            savedLevel = level.flatMap { UInt8(exactly: $0) } ?? (curve ? 5 : Self.automaticLevel)
            self.level = level.map { $0 & 7 } ?? self.level
            curveStopReason = stopReason
            curveStatus = curve ? String(format: localizedMessage("Level %d"), 5) : "BIOS Auto"
        }
    #endif

    func setAutomatic() {
        resumeCurveAfterWake = false
        pendingCurveResume = false
        saveCurveMode(false)
        stopCurve()
        setFanLevel(Self.automaticLevel, operation: "auto")
    }

    func setFullSpeed() {
        resumeCurveAfterWake = false
        pendingCurveResume = false
        saveCurveMode(false)
        stopCurve()
        setFanLevel(Self.fullSpeedLevel, operation: "full")
    }

    func setManualLevel(_ target: Int) {
        resumeCurveAfterWake = false
        pendingCurveResume = false
        saveCurveMode(false)

        guard !curveEnabled else {
            return
        }

        guard (minimumLevel ... 7).contains(target) else {
            return
        }

        setFanLevel(UInt8(target), operation: "manual")
    }

    private func access(
        level requested: UInt64 = queryRPMLevel,
        operation: String = "poll",
        curve: Bool = false
    ) -> [UInt8]? {
        guard connect != 0 else {
            return nil
        }

        pollGeneration &+= 1
        let result = accessQueue.sync { Self.transaction(
            connect: connect,
            main: main,
            requested: requested,
            curve: curve
        ) }

        return acceptAccess(result, requested: requested, operation: operation)
    }

    private static func transaction(
        connect: io_connect_t,
        main: Bool,
        requested: UInt64,
        curve: Bool
    ) -> (Int32, Int, [UInt8]) {
        let input: [UInt64] = [main ? 0 : 1, requested]
        var output = [UInt8](repeating: 0, count: 3)
        var size = output.count
        let status = input.withUnsafeBufferPointer { values in
            output.withUnsafeMutableBytes { bytes in
                IOConnectCallMethod(
                    connect,
                    UInt32(curve ? kRYSMCUCThinkFanCurve : kRYSMCUCThinkFan),
                    values.baseAddress,
                    2,
                    nil,
                    0,
                    nil,
                    nil,
                    bytes.baseAddress,
                    &size
                )
            }
        }

        return (status, size, output)
    }

    private func acceptAccess(_ result: (Int32, Int, [UInt8]), requested: UInt64, operation: String) -> [UInt8]? {
        let (status, size, output) = result
        let raw = output[2]
        let validMode = ThinkFanReading.validControl(Int(raw))
        let automatic = requested <= UInt64(UInt8.max) && ThinkFanLevel.isAuto(Int(requested))
        let matched: Bool

        if requested == Self.queryRPMLevel {
            matched = true
        } else if automatic {
            matched = raw & ThinkFanLevel.autoBit != 0
        } else if requested == UInt64(Self.fullSpeedLevel) {
            matched = raw & ThinkFanLevel.fullSpeedBit != 0
        } else if ThinkFanCurvePolicy.isRowTableRequest(requested) {
            matched = UInt64(raw) == ThinkFanCurvePolicy.rowTableTopLevel(requested)
        } else {
            matched = UInt64(raw) == requested
        }

        let confirmed = status == kIOReturnSuccess && size == 3 && validMode && matched

        if requested != Self.queryRPMLevel || enable != confirmed {
            ReYogaDiagnostics.shared.record("think_fan_access", [
                "operation": operation, "fan": main ? 0 : 1, "requested": requested,
                "transportStatus": status, "outputBytes": size, "raw": output,
                "manualEnabledBefore": enable, "autoRequested": automatic, "confirmed": confirmed
            ])
        }

        guard confirmed else {
            rpm = nil
            enable = false

            if requested != Self.queryRPMLevel && operation != "wake_auto_recovery" {
                let failure = status == kIOReturnSuccess ? kIOReturnIOError : status
                feedback(.fanAccessFailed(failure))
            }

            return nil
        }

        enable = true
        let measuredRPM = Int(output[0]) | Int(output[1]) << 8
        rpm = measuredRPM == ThinkFanLevel.rpmUnavailable ? nil : measuredRPM

        return output
    }

    /// `remember` is false for a level the app sets again on its own, which must not replace the saved mode.
    func setFanLevel(_ requested: UInt8? = nil, operation: String = "restore", remember: Bool = true) {
        guard !curveEnabled else {
            return
        }

        let target = requested ?? savedLevel

        guard enable || ThinkFanLevel.isAuto(Int(target)) else {
            return
        }

        // Auto returns fan control to firmware, so it stays available with an incompatible driver.
        guard ThinkFanLevel.isAuto(Int(target)) || !blocksWrites() else {
            ReYogaDiagnostics.shared.record("think_fan_write_blocked", [
                "fan": main ? 0 : 1, "operation": operation, "reason": "driver_release_incompatible"
            ])

            return
        }

        guard ThinkFanLevel.manual.contains(Int(target)) || target == Self.fullSpeedLevel ||
            ThinkFanLevel.isAuto(Int(target)) || (target == 0 && defaults.bool(forKey: "AllowFanStop")) else {
            feedback(.invalidFanLevel)

            return
        }

        guard let sample = access(level: UInt64(target), operation: operation) else {
            return
        }

        resumeCurveAfterWake = false
        pendingCurveResume = false
        startupRestorePending = false
        curveRecoveryPending = false
        curveStopReason = ""

        if !curveStatus.isEmpty {
            curveStatus = target & ThinkFanLevel.autoBit != 0 ? "BIOS Auto" : ""
        }

        savedLevel = target
        acceptLevel(sample[2])
        startupLevel = target

        if remember {
            saveCurveMode(false)
            saveStartupMode(target)
        }
    }

    func loadCurve(key: String) {
        guard curveStorageKey != key else {
            return
        }

        stopCurve(reason: .hardwareIdentityChanged)
        curveStorageKey = key
        acceptedCurveWithoutStorage = nil
        curvePoints = ThinkFanCurvePolicy.defaults
        curvePoints = savedCurveDraft
    }

    func startCurve(temperature: Double, supported: Bool, saveDraft: Bool = true) {
        guard (!curveEnabled || isProfileTransitioning), !curveRecoveryPending, !curveRequestPending else {
            return
        }

        guard supported, enable, ThinkFanCurvePolicy.valid(curvePoints), temperature.isFinite,
              temperature > 0, temperature < 125 else {
            ReYogaDiagnostics.shared.record("think_fan_curve_rejected", [
                "fan": main ? 0 : 1,
                "supported": supported,
                "fanReady": enable,
                "validCurve": ThinkFanCurvePolicy
                    .valid(curvePoints),
                "temperature": temperature
                    .isFinite ? temperature : -1
            ])

            if !supported {
                explainCurveUnavailable("Custom Curve is not supported by this driver interface.")
            } else if !enable {
                explainCurveUnavailable("Fan status is unavailable. Try Auto or reconnect the driver.")
            } else if !ThinkFanCurvePolicy.valid(curvePoints) {
                explainCurveUnavailable("Use increasing temperatures and fan levels, ending in Full Speed by 95°C.")
            } else {
                explainCurveUnavailable(
                    "CPU temperature is unavailable or stale. Wait for a fresh reading before starting Custom Curve."
                )
            }

            return
        }

        if saveDraft, let key = currentPowerProfile > 0 ? profileKey(currentPowerProfile) : curveStorageKey,
           let data = try? JSONEncoder().encode(curvePoints) {
            defaults.set(data, forKey: key)
        }

        curvePolicy.reset()
        curveWriteTime = 0
        lastCurveTarget = nil
        lastCurveRequest = nil
        curveSampleTime = ProcessInfo.processInfo.systemUptime
        curveEnabled = true
        pendingCurveResume = false
        resumeCurveAfterWake = false
        startupRestorePending = false
        startupLevel = Self.automaticLevel
        saveStartupMode(Self.automaticLevel)
        curveStopReason = ""
        curveRecoveryPending = false
        ReYogaDiagnostics.shared.record("think_fan_curve_started", [
            "fan": main ? 0 : 1,
            "points": curvePoints.map { [
                "temperature": $0.temperature,
                "level": $0.level
            ] },
            "temperature": temperature,
            "decreaseDelaySeconds": 10,
            "hysteresisC": 3
        ])
        updateCurve(temperature: temperature)
    }

    /// The request for a curve level. Where the driver accepts row tables, levels below full speed
    /// go out as one table for the EC's own temperature points, so firmware moves between them with
    /// its own thresholds as it does with Lenovo's Windows software, and each request also renews the
    /// driver lease. Full speed keeps its own request, which engages firmware full speed.
    private func curveRequest(target: Int) -> UInt64 {
        guard !rowTableEntries.isEmpty, target != ThinkFanLevel.fullSpeed,
              let request = ThinkFanCurvePolicy.rowTableRequest(curvePoints, entries: rowTableEntries) else {
            return UInt64(target)
        }

        return request
    }

    /// Takes the firmware curve the driver published: its EC points place row-table levels, and the
    /// curve is kept per SmartFan mode as that profile's firmware curve. Learning a profile's curve
    /// for the first time drops a saved curve equal to an app default, because earlier versions
    /// saved the default as the profile's curve on its first start without the user choosing it.
    func acceptFirmwareCurve(_ firmware: ThinkFanFirmwareCurve) {
        let running = firmware.rowTable ? firmware.runningLevel : nil

        if runningLevel != running {
            runningLevel = running
        }

        guard firmware.rowTable else {
            rowTableEntries = []

            return
        }

        guard let curve = ThinkFanCurvePolicy.firmwareCurve(firmware.pairs) else {
            return
        }

        // Points the driver still publishes for the previous profile do not describe the table
        // the new one loads.
        if currentPowerProfile == 0 || !PowerProfileID.hasOwnFanCurve(firmware.profile) ||
            firmware.profile == currentPowerProfile {
            rowTableEntries = firmware.entries
        }

        guard PowerProfileID.hasOwnFanCurve(firmware.profile), let key = profileKey(firmware.profile),
              let data = try? JSONEncoder().encode(curve) else {
            return
        }

        let firmwareKey = key + ".Firmware"
        let stored = defaults.data(forKey: firmwareKey)

        guard stored != data else {
            return
        }

        defaults.set(data, forKey: firmwareKey)

        if stored == nil {
            let appDefaults = [ThinkFanCurvePolicy.defaults, ThinkFanCurvePolicy.legionDefaults]

            // Only an untouched default draft gives way to the firmware curve; a curve the user
            // applied stays theirs, even when it equals a default.
            if let saved = defaults.data(forKey: key),
               let points = try? JSONDecoder().decode([ThinkFanCurvePoint].self, from: saved),
               appDefaults.contains(points) {
                defaults.removeObject(forKey: key)
            }
        }

        if firmware.profile == currentPowerProfile && !curveEnabled {
            curvePoints = savedCurveDraft
        }
    }

    /// The firmware curve last learned for a profile, or nil before the driver has published it.
    func firmwareCurve(forProfile profile: Int? = nil) -> [ThinkFanCurvePoint]? {
        let targetProfile = profile ?? currentPowerProfile

        guard targetProfile > 0, let key = profileKey(targetProfile),
              let data = defaults.data(forKey: key + ".Firmware"), data.count <= 4096,
              let points = try? JSONDecoder().decode([ThinkFanCurvePoint].self, from: data),
              ThinkFanCurvePolicy.valid(points) else {
            return nil
        }

        return points
    }

    private func profileKey(_ profile: Int) -> String? {
        guard let key = curveStorageKey else {
            return nil
        }

        return "\(key).Profile\(profile)"
    }

    func switchPowerProfile(_ newProfile: Int, temperature: Double, supported: Bool) {
        guard PowerProfileID.hasOwnFanCurve(newProfile) else {
            return
        }

        let previous = currentPowerProfile

        guard newProfile != previous else {
            return
        }

        currentPowerProfile = newProfile
        rowTableEntries = []
        let profilePoints = savedCurveDraft(forProfile: newProfile)
        curvePoints = profilePoints

        if curveEnabled {
            isProfileTransitioning = true
            curveGeneration &+= 1
            curveRequestPending = false
            curvePolicy.reset()
            lastCurveTarget = nil
            lastCurveRequest = nil
            curveWriteTime = 0
            // The points are the profile's saved draft or its fallback; saving a fallback would hide later
            // firmware curve updates for this profile.
            startCurve(temperature: temperature, supported: supported, saveDraft: false)
            isProfileTransitioning = false
        }
    }

    func saveCurveDraft(_ points: [ThinkFanCurvePoint], forProfile profile: Int? = nil) {
        guard ThinkFanCurvePolicy.valid(points) else {
            return
        }

        let targetProfile = profile ?? currentPowerProfile
        let key = (targetProfile > 0 ? profileKey(targetProfile) : nil) ?? curveStorageKey

        guard let storageKey = key, let data = try? JSONEncoder().encode(points) else {
            return
        }

        defaults.set(data, forKey: storageKey)
    }

    func savedCurveDraft(forProfile profile: Int? = nil) -> [ThinkFanCurvePoint] {
        let targetProfile = profile ?? currentPowerProfile

        if targetProfile > 0, let key = profileKey(targetProfile),
           let data = defaults.data(forKey: key), data.count <= 4096,
           let points = try? JSONDecoder().decode([ThinkFanCurvePoint].self, from: data),
           ThinkFanCurvePolicy.valid(points) {
            return points
        }

        if let firmware = firmwareCurve(forProfile: targetProfile) {
            return firmware
        }

        guard let key = curveStorageKey, let data = defaults.data(forKey: key), data.count <= 4096,
              let points = try? JSONDecoder().decode([ThinkFanCurvePoint].self, from: data),
              ThinkFanCurvePolicy.valid(points) else {
            return ThinkFanCurvePolicy.defaults
        }

        return points
    }

    var savedCurveDraft: [ThinkFanCurvePoint] {
        savedCurveDraft(forProfile: nil)
    }

    var appliedCurve: [ThinkFanCurvePoint] {
        let key = (currentPowerProfile > 0 ? profileKey(currentPowerProfile) : nil) ?? curveStorageKey

        guard let key = key else {
            return acceptedCurveWithoutStorage ?? savedCurveDraft
        }

        guard let data = defaults.data(forKey: key + ".Applied"), data.count <= 4096,
              let points = try? JSONDecoder().decode([ThinkFanCurvePoint].self, from: data),
              ThinkFanCurvePolicy.valid(points) else {
            return savedCurveDraft
        }

        return points
    }

    func explainCurveUnavailable(_ reason: String) {
        curveStatus = reason
    }

    func prepareForSleep(savePreference: Bool) {
        if curveRecoveryPending {
            wakeRecoveryAttempts = 0
        }

        if pendingCurveResume {
            resumeCurveAfterWake = savePreference
            pendingCurveResume = false
        }

        if curveEnabled {
            resumeCurveAfterWake = savePreference
            stopCurve(reason: .systemSleep)
        }
    }

    func requestCurveResume() {
        pendingCurveResume = true
        resumeRequestedTime = ProcessInfo.processInfo.systemUptime

        if !curveRecoveryPending {
            curveStatus = "Waiting for fresh thermal readings before resuming curve…"
        }
    }

    func recoverAutomaticForWake(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard curveRecoveryPending, wakeRecoveryAttempts < Self.maximumWakeRecoveryAttempts,
              wakeRecoveryAttempts == 0 || now - lastWakeRecoveryTime >= Self.wakeRecoveryInterval else {
            return
        }

        wakeRecoveryAttempts += 1
        lastWakeRecoveryTime = now

        if let sample = access(level: UInt64(Self.automaticLevel), operation: "wake_auto_recovery") {
            acceptLevel(sample[2])
        }
    }

    func checkResumeTimeout(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard pendingCurveResume else {
            return
        }

        if now - resumeRequestedTime > Self.curveResumeTimeout {
            pendingCurveResume = false

            if curveRecoveryPending {
                curveStatus = "Curve stopped; automatic recovery pending"
                curveStopReason = curveStatus
            } else if !enable {
                curveStatus = ""
                curveStopReason = "Curve stopped: fan status or CPU temperature is unavailable."
            } else {
                curveStatus = isAutomatic ? "BIOS Auto" : ""
                curveStopReason = "Curve paused: waiting for valid CPU temperature readings."
            }
        }
    }

    func stopCurve(reason: CurveStopReason = .userOrLifecycle) {
        guard curveEnabled else {
            return
        }

        switch reason {
        case .temperatureTimeout:
            curveStopReason = "Curve stopped: CPU temperature updates timed out."
        case .fanOrTemperatureUnavailable:
            curveStopReason = "Curve stopped: fan status or CPU temperature is unavailable."
            saveCurveMode(false)
        case .writeOrReadbackFailed:
            curveStopReason = "Curve stopped: a fan command or its readback failed."
            // A curve stopped by a fault needs an explicit restart, not a resume on the next launch.
            saveCurveMode(false)
        case .capabilityOrTemperatureLost:
            curveStopReason = "Curve stopped: fan capability or fresh temperature is unavailable."
            saveCurveMode(false)
        case .userOrLifecycle, .hardwareIdentityChanged, .wakeRequiresRestart, .connectionClosed,
             .systemSleep, .driverConnectionChanged, .monitoringStopped, .appShutdown:
            curveStopReason = ""
        }

        curveEnabled = false
        curveGeneration &+= 1
        curveRequestPending = false
        curvePolicy.reset()
        lastCurveTarget = nil
        lastCurveRequest = nil
        let restored = access(level: UInt64(Self.automaticLevel), operation: "curve_stop")
        curveRecoveryPending = restored == nil
        wakeRecoveryAttempts = 0
        ReYogaDiagnostics.shared.record("think_fan_curve_stopped", [
            "fan": main ? 0 : 1,
            "reason": reason.rawValue,
            "automaticConfirmed": restored != nil
        ])

        if let sample = restored {
            acceptLevel(sample[2])
        }

        curveStatus = restored == nil ? "Curve stopped; automatic recovery pending" : "BIOS Auto"
    }

    func checkCurveFreshness(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if curveEnabled && now - curveSampleTime > ThinkFanCurvePolicy.temperatureTimeout {
            pauseCurveForStaleTemperature()
        }
    }

    /// Stale temperature returns the fans to BIOS Auto. A main-thread stall, for example while a
    /// system file dialog loads, is temporary, so the curve resumes once readings are fresh again.
    private func pauseCurveForStaleTemperature() {
        stopCurve(reason: .temperatureTimeout)

        guard !curveRecoveryPending else {
            return
        }

        requestCurveResume()
        ReYogaDiagnostics.shared.record("think_fan_curve_resume_requested", [
            "fan": main ? 0 : 1,
            "reason": CurveStopReason.temperatureTimeout.rawValue
        ])
    }

    func updateCurve(temperature: Double) {
        guard curveEnabled else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime

        guard now - curveSampleTime <= ThinkFanCurvePolicy.temperatureTimeout else {
            pauseCurveForStaleTemperature()

            return
        }

        guard enable, let target = curvePolicy.sample(temperature, now: now, points: curvePoints) else {
            stopCurve(reason: .fanOrTemperatureUnavailable)

            return
        }

        curveSampleTime = now
        let request = curveRequest(target: target)

        guard !curveRequestPending, lastCurveRequest != request || now - curveWriteTime >= 1 else {
            return
        }

        curveRequestPending = true
        pollGeneration &+= 1
        let generation = curveGeneration
        let connection = connect, isMain = main
        let points = curvePoints
        let storageKey = (currentPowerProfile > 0 ? profileKey(currentPowerProfile) : nil) ?? curveStorageKey
        accessQueue.async {
            guard !self.pollingPaused else {
                DispatchQueue.main.async {
                    if self.curveGeneration == generation {
                        self.curveRequestPending = false
                    }
                }

                return
            }

            let result = Self.transaction(connect: connection, main: isMain, requested: request, curve: true)
            DispatchQueue.main.async {
                guard self.curveEnabled, self.curveGeneration == generation else {
                    return
                }

                self.curveRequestPending = false
                self.acceptCurveResult(
                    result,
                    request: request,
                    target: target,
                    temperature: temperature,
                    points: points,
                    storageKey: storageKey
                )
            }
        }
    }

    private func acceptCurveResult(
        _ result: (Int32, Int, [UInt8]),
        request: UInt64,
        target: Int,
        temperature: Double,
        points: [ThinkFanCurvePoint],
        storageKey: String?
    ) {
        guard let sample = acceptAccess(result, requested: request, operation: "curve") else {
            stopCurve(reason: .writeOrReadbackFailed)

            return
        }

        if lastCurveTarget == nil {
            if let key = storageKey, let data = try? JSONEncoder().encode(points) {
                defaults.set(data, forKey: key + ".Applied")
            } else if storageKey == nil {
                acceptedCurveWithoutStorage = points
            }
        }

        if lastCurveTarget == nil {
            saveCurveMode(true)
        }

        if lastCurveTarget != target {
            ReYogaDiagnostics.shared.record("think_fan_curve_target", [
                "fan": main ? 0 : 1,
                "temperature": temperature,
                "previousLevel": lastCurveTarget ?? -1,
                "level": target,
                "request": request,
                "actualControl": sample[2],
                "rpm": rpm ?? -1
            ])
        }

        acceptLevel(sample[2])
        lastCurveTarget = target
        lastCurveRequest = request
        curveWriteTime = ProcessInfo.processInfo.systemUptime
        curveStatus = target == ThinkFanLevel.fullSpeed ? localizedMessage("Full Speed") : String(
            format: localizedMessage("Level %d"),
            target
        )
    }

    private func acceptLevel(_ raw: UInt8) {
        if curveRecoveryPending && raw & ThinkFanLevel.autoBit != 0 {
            curveRecoveryPending = false
            curveStatus = "BIOS Auto"
            ReYogaDiagnostics.shared.record("think_fan_curve_recovered", ["fan": main ? 0 : 1, "raw": raw])
        }

        if raw & ThinkFanLevel.fullSpeedBit != 0 {
            if savedLevel != Self.fullSpeedLevel {
                savedLevel = Self.fullSpeedLevel
            }
        } else if raw & ThinkFanLevel.autoBit != 0 {
            if savedLevel != Self.automaticLevel {
                savedLevel = Self.automaticLevel
            }

            guard !isProfileTransitioning else {
                return
            }

            if curveEnabled && !curveRequestPending {
                curveEnabled = false
                curveGeneration &+= 1
                curvePolicy.reset()
                lastCurveTarget = nil
                lastCurveRequest = nil
                saveCurveMode(false)
                curveStatus = "BIOS Auto"
                curveStopReason = "Curve stopped: driver fell back to BIOS Auto."
                ReYogaDiagnostics.shared.record("think_fan_curve_stopped", [
                    "fan": main ? 0 : 1,
                    "reason": "driver_auto",
                    "automaticConfirmed": true
                ])
            }
        } else if raw <= 7 {
            if savedLevel != raw {
                savedLevel = raw
            }

            if level != Int(raw) {
                level = Int(raw)
            }
        } else {
            enable = false
            rpm = nil
        }
    }

    func setPollingPaused(_ paused: Bool) {
        // Drain an admitted legacy query before sleep or closing the userclient.
        let changed = accessQueue.sync { () -> Bool in
            defer { pollingPaused = paused }

            return pollingPaused != paused
        }

        // Two wake observers resume polling; only the first may discard a query already sent.
        if changed {
            pollGeneration &+= 1
        }
    }

    func readPoll() -> (Int32, Int, [UInt8])? {
        accessQueue.sync {
            guard !pollingPaused, connect != 0 else {
                return nil
            }

            return Self.transaction(connect: connect, main: main, requested: Self.queryRPMLevel, curve: false)
        }
    }

    func acceptPoll(_ result: (Int32, Int, [UInt8]), generation: UInt64) {
        guard generation == pollGeneration,
              let sample = acceptAccess(result, requested: Self.queryRPMLevel, operation: "poll") else {
            return
        }

        acceptLevel(sample[2])
    }

    func update() {
        if let result = readPoll() {
            acceptPoll(result, generation: pollGeneration)
        }
    }

    func update(completion: @escaping () -> Void) {
        let generation = pollGeneration
        accessQueue.async {
            guard !self.pollingPaused, self.connect != 0 else {
                return
            }

            let result = Self.transaction(
                connect: self.connect,
                main: self.main,
                requested: Self.queryRPMLevel,
                curve: false
            )
            DispatchQueue.main.async {
                guard generation == self.pollGeneration else {
                    return
                }

                self.acceptPoll(result, generation: generation)
                completion()
            }
        }
    }

    func acceptSnapshot(_ reading: ThinkFanReading) {
        if rpm != reading.rpm {
            rpm = reading.rpm
        }

        let available = connect != 0 && reading.control != nil

        if enable != available {
            enable = available
        }

        if available, let control = reading.control {
            acceptLevel(control)
        }
    }
}
