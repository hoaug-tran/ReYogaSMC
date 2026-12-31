// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import CoreFoundation
import Dispatch
#if canImport(Combine)
    import Combine
#else
    protocol ObservableObject {}
    @propertyWrapper struct Published<Value> { var wrappedValue: Value }
#endif
#if !canImport(CryptoKit)
    // Linux has no CryptoKit module. Use installed OpenSSL for the same SHA-256 operation.
    enum SHA256 {
        static func hash(data: Data) -> [UInt8] {
            var output = [UInt8](repeating: 0, count: 32)
            data.withUnsafeBytes { input in
                output.withUnsafeMutableBufferPointer { bytes in
                    _ = systemSHA256(
                        input.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        numericCast(data.count),
                        bytes.baseAddress
                    )
                }
            }

            return output
        }
    }

    // The boot session and drive flush are Darwin calls; Linux replays inject the session and use fsync.
    let F_FULLFSYNC = Int32(-1)
    func sysctlbyname(
        _ name: String,
        _ value: UnsafeMutableRawPointer?,
        _ size: UnsafeMutablePointer<Int>?,
        _ newValue: UnsafeMutableRawPointer?,
        _ newSize: Int
    ) -> Int32 {
        -1
    }
#endif

// Replay transport stand-ins use the shared selector numbers and IOKit error bit patterns.
// No service is opened; replies and lifecycle completions are controlled by Fixture.
typealias io_service_t = UInt32
typealias io_connect_t = UInt32
let kIOReturnSuccess: Int32 = 0
let kIOReturnIOError = Int32(bitPattern: 0xe00002ca)
let kRYSMCUCThinkFan = 5, kRYSMCUCThinkFanCurve = 6
let kRYSMCFanQueryRPM: UInt32 = 0x100, kRYSMCFanCurveFullSpeed: UInt32 = 0x47, kRYSMCFanCurveRowTable: UInt32 = 0x4000_0000
func localizedMessage(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: key, arguments: arguments)
}

enum ReYogaConstants {
    static let hardwareDefaults = Fixture.defaults
    static let userDefaults = Fixture.defaults
    static let isRendering = false
    // Release defaults: detailed logging starts off until the user enables it.
    static let isDebugBuild = false
}

final class ReYogaDiagnostics {
    static let shared = ReYogaDiagnostics()
    var events: [(String, [String: Any])] = []
    func record(_ name: String, _ detail: [String: Any]) {
        events.append((name, detail))
    }
}

// A fresh suite per process isolates persisted drafts/settings; both test preference aliases use it.
enum Fixture {
    static let suite = "ReYogaDeviceFlows-" + UUID().uuidString
    static let defaults = UserDefaults(suiteName: suite)!
    enum Reply {
        case matched
        case legacyMatched
        case rejected
        case wrongProperty
        case oversizedStatus
        case malformedStatus
        case malformedPending
        case oversizedPending
        case rejectedAfterPending
        case terminalAfterPending
        case malformedAfterPending
        case confirmedAfterPending
        case refreshFailed
        case failed
        case transportError
        case wrongID
        case pending
        case superseded
        case pendingNeverCompletes
    }

    static var reply: Reply = .matched
    /// Release reported by both sides unless a flow overrides the driver's `ReleaseVersion`.
    static let appRelease = "2.2.2"
    static var snapshot: [String: Any] = [:]
    static var requests: [NSDictionary] = []
    static var references = 0, polls = 0
    static var fanRequests: [UInt64] = []
    static var booleanRequests: [(key: String, value: Bool)] = []
    static var fanStatus: Int32 = 0
    static let limitMarker = FileManager.default.temporaryDirectory.appendingPathComponent(suite + "/ActiveCPULimits")
    /// Boot session of the running Mac; a flow changes it to stand for a restart.
    static var bootSession = "boot-1"
    static var limitGuard: CPULimitGuard {
        CPULimitGuard(file: limitMarker, bootSession: bootSession)
    }

    static func reset(_ properties: [String: Any]) {
        limitGuard.disarm()
        precondition(references == 0)
        snapshot = properties
        requests = []
        booleanRequests = []
        reply = .matched
        polls = 0
        defaults.removePersistentDomain(forName: suite)
    }
}

@discardableResult func IOObjectRetain(_ service: UInt32) -> Int32 {
    precondition(service == 1)
    Fixture.references += 1

    return 0
}

func fixtureReleaseService(_ service: UInt32) {
    precondition(service == 1 && Fixture.references > 0)
    Fixture.references -= 1
}

func getProperties(_ service: UInt32) -> NSDictionary? {
    precondition(service == 1)

    return Fixture.snapshot as NSDictionary
}

func IORegistryEntrySetCFProperty(_ service: UInt32, _ name: String, _ value: NSDictionary) -> Int32 {
    precondition(service == 1 && name == "ControlRequest")
    Fixture.requests.append(value)

    if Fixture.reply == .transportError {
        return -1
    }

    let key = value["Property"] as! String
    let pending = [
        .pending,
        .superseded,
        .pendingNeverCompletes,
        .oversizedPending,
        .rejectedAfterPending,
        .terminalAfterPending,
        .malformedAfterPending,
        .confirmedAfterPending
    ].contains(Fixture.reply)

    if Fixture.reply == .matched || Fixture.reply == .legacyMatched || Fixture.reply == .refreshFailed {
        Fixture.snapshot[key] = value["Value"]
        let maskKey = ["ConservationMode": "ConservationStateMask", "RapidChargeMode": "RapidChargeStateMask"][key]

        if let maskKey = maskKey, let mask = Fixture.snapshot[maskKey] as? Int,
           let raw = Fixture.snapshot["BatteryModeRaw"] as? Int {
            let enabled = (value["Value"] as? NSNumber)?.intValue != 0
            Fixture.snapshot["BatteryModeRaw"] = enabled ? raw | mask : raw & ~mask
        }
    }

    Fixture.snapshot["LastControlResult"] = [
        "RequestID": Fixture.reply == .wrongID ? "other-request" : value["RequestID"]!,
        "Property": key,
        "Status": Fixture.reply == .matched || Fixture.reply == .pendingNeverCompletes ? 0 : 1,
        "Reason": "Fixture firmware result",
        "ReadbackPending": pending || Fixture.reply == .refreshFailed
    ]

    if Fixture.reply == .oversizedPending {
        var reply = Fixture.snapshot["LastControlResult"] as! [String: Any]
        reply["Status"] = 4_294_967_296
        Fixture.snapshot["LastControlResult"] = reply
    }

    if [.malformedStatus, .malformedPending, .legacyMatched].contains(Fixture.reply) {
        Fixture.snapshot[key] = value["Value"]
        var reply: [String: Any] = ["RequestID": value["RequestID"]!, "Status": 0]

        if Fixture.reply == .malformedStatus {
            reply["Status"] = true
        }

        if Fixture.reply == .malformedPending {
            reply["ReadbackPending"] = 1
        }

        Fixture.snapshot["LastControlResult"] = reply
    }

    if [.wrongProperty, .oversizedStatus, .rejected].contains(Fixture.reply) {
        Fixture.snapshot[key] = value["Value"]
        Fixture.snapshot["LastControlResult"] = [
            "RequestID": value["RequestID"]!,
            "Property": Fixture.reply == .wrongProperty ? "Other" : key,
            "Status": Fixture.reply == .oversizedStatus ? 4_294_967_296 : 0,
            "CommandStatus": Fixture.reply == .rejected ? 1 : 0
        ]
    }

    return 0
}

func sendBoolean(_ key: String, _ value: Bool, _ service: UInt32) -> Bool {
    precondition(service == 1)

    if Fixture.reply == .refreshFailed {
        return false
    }

    Fixture.booleanRequests.append((key, value))

    if key == "Update", let request = Fixture.requests.last {
        Fixture.polls += 1

        if Fixture.reply == .superseded {
            Fixture.snapshot["LastControlResult"] = ["RequestID": "new-request", "Status": 1]
        } else if Fixture.reply == .pending && Fixture.polls == 2 {
            Fixture.snapshot[request["Property"] as! String] = request["Value"]
        } else if [.terminalAfterPending, .malformedAfterPending, .confirmedAfterPending].contains(Fixture.reply) {
            Fixture.snapshot[request["Property"] as! String] = request["Value"]
            Fixture.snapshot["LastControlResult"] = [
                "RequestID": request["RequestID"]!,
                "Property": request["Property"]!,
                "Status": Fixture.reply == .confirmedAfterPending ? 0 : 1,
                "ReadbackPending": Fixture.reply == .malformedAfterPending ? "false" as Any : false,
                "Reason": "Terminal fixture failure"
            ]
        } else if Fixture.reply == .oversizedPending || Fixture.reply == .rejectedAfterPending {
            Fixture.snapshot[request["Property"] as! String] = request["Value"]

            if Fixture.reply == .rejectedAfterPending {
                Fixture.snapshot["LastControlResult"] = [
                    "RequestID": request["RequestID"]!,
                    "Property": request["Property"]!,
                    "Status": 1,
                    "CommandStatus": 1
                ]
            }
        }
    }

    return true
}

func IOConnectCallMethod(
    _ connection: UInt32,
    _ selector: UInt32,
    _ input: UnsafePointer<UInt64>?,
    _ count: UInt32,
    _ structure: UnsafeRawPointer?,
    _ structureSize: Int,
    _ scalarOutput: UnsafeMutablePointer<UInt64>?,
    _ scalarCount: UnsafeMutablePointer<UInt32>?,
    _ output: UnsafeMutableRawPointer?,
    _ size: UnsafeMutablePointer<Int>?
) -> Int32 {
    precondition(connection == 1 && count == 2 && (selector == 5 || selector == 6))
    let requested = input![1]
    Fixture.fanRequests.append(requested)
    let raw = UInt8(requested == 0x100 ? 0x84 : requested)
    let bytes: [UInt8] = [0xc4, 0x09, raw]

    for (index, byte) in bytes.enumerated() {
        output!.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }

    size!.pointee = 3

    return Fixture.fanStatus
}

struct LightingBoundary {
    var matchedProfileID: String?
    func ownsLighting(_ key: String, settings: SavedRGBSettings?) -> Bool {
        HardwareProfiles.lightingOwnedByRGB(key: key, settings: settings, activeProfileID: matchedProfileID)
    }
}

final class HardwareManager {
    // These state declarations and every method below come from the shipping manager.
    // PRODUCTION_DECLARATIONS
    enum DriverState {
        case ready
    }

    var driverState = DriverState.ready
    // The battery reader is an IOKit boundary; only its adapter state reaches the profile rules.
    struct LiveBattery {
        var externalPower: Bool?
    }

    var liveBattery: LiveBattery?
    var service: UInt32 = 1
    var isShuttingDown = false, connectionGeneration: UInt64 = 0
    var monitoringSuspended = false, sleepGeneration: UInt64 = 0
    var controlsRestoreAttempted = true, initialized = false
    var restoredPreferenceIdentity: String? = nil
    var preferenceIdentity = "", restoreOrigin = "startup"
    var aiEngineCheckedInBalanced = false
    var cpuLimitGuard: CPULimitGuard? = Fixture.limitGuard
    static let cpuLimitSettleTime: TimeInterval = 0.2
    static let cpuLimitMissingTime: TimeInterval = 30
    var powerProfileStarted: TimeInterval = 0
    var cpuLimitsChecked = false
    var lastControlSnapshot: NSDictionary = [:]
    var restoringControls: [(String, SavedControlValue)] = []
    var deferredRestoreControls: [String: SavedControlValue] = [:]
    var choicesBeforeIdentity: [(String, SavedControlValue)] = []
    var profileMatchPending = false
    private var queuedControls: [QueuedControl] = []
    var pendingFanChecks: [Int: (target: Int, deadline: Date)] = [:]
    var lastSampleSequence = -1, lastSampleDate = Date.distantPast
    var lastThinkFanSampleTime: TimeInterval = 0, lastThinkFanCommandTime: TimeInterval = 0
    var cpuSampleTime: TimeInterval = 0
    var featurePollingSupported = false, thinkFanTelemetrySupported = false
    var cpuUsesSMC = false, gpuUsesSMC = false
    var detectedIdentity = LaptopIdentity(name: "Unknown Laptop", source: "Fixture")
    var loggedSnapshot: NSDictionary?
    let hardwareQueue = DispatchQueue(label: "device-flow-hardware")
    var controlCancellation = OperationCancellation()
    var lighting = LightingBoundary()
    var feedbackEvents: [HardwareFeedback] = []
    func feedback(_ event: HardwareFeedback) {
        feedbackEvents.append(event)
    }

    func refreshMetrics() {}
    func refreshPermissions() {} // OS permission discovery is a separate native check.
    func receive(_ properties: [String: Any]) {
        accept(properties as NSDictionary)
    }

    func request(_ key: String, _ value: Int, boolean: Bool = false) {
        apply(key, value, boolean: boolean, title: key)
    }

    func saved() -> SavedHardwareSettings {
        loadHardwareSettings()
    }

    func forgetTargets() {
        forgetFanTargets()
    }

    func store(_ settings: SavedHardwareSettings) {
        storeHardwareSettings(settings)
    }

    func savedLimits() -> [String: Int] {
        loadHardwareSettings().cpuLimits?[powerProfile] ?? [:]
    }

    func save(_ key: String, _ value: Int) {
        saveHardwareSetting(key, target: value, boolean: false)
    }

    func drain() {
        let deadline = Date().addingTimeInterval(5)
        var idleRounds = 0

        for _ in 0 ..< 100 {
            hardwareQueue.sync {}
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            // dequeueControl removes the item before its main-queue closure starts.
            idleRounds = !isApplying && queuedControls.isEmpty && restoringControls.isEmpty ? idleRounds + 1 : 0

            if idleRounds == 2 {
                hardwareQueue.sync {}

                return
            }

            precondition(Date() < deadline, "Device flow did not drain")
        }

        preconditionFailure("Device flow did not drain")
    }

    func restartRestore() {
        controlsRestoreAttempted = false
        receive(Fixture.snapshot)
        drain()
    }
    // PRODUCTION_METHODS
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

let file = URL(fileURLWithPath: CommandLine.arguments[1])
let document = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
// Historical snapshots predate structured identity publication. Supply an explicit
// synthetic identity only at this replay boundary, never as inferred hardware evidence.
let cases = (document["cases"] as! [[String: Any]]).map { entry -> [String: Any] in
    var result = entry
    var snapshot = entry["snapshot"] as! [String: Any]
    snapshot["ReleaseVersion"] = snapshot["ReleaseVersion"] ?? Fixture.appRelease

    if snapshot["FirmwareMachineType"] == nil {
        snapshot["FirmwareMachineType"] = "TEST"
        snapshot["FirmwareDSDTOEMTableID"] = entry["id"]
    }

    result["snapshot"] = snapshot

    return result
}

defer { Fixture.defaults.removePersistentDomain(forName: Fixture.suite) }
var flowRows: [[String: Any]] = []
// Boolean request payload keys; InhibitCharge and ForceDischarge are additionally transient.
let booleans: Set<String> = [
    "FnlockMode", "ConservationMode", "RapidChargeMode", "YLogoStatus", "PortLighting", "InhibitCharge",
    "ForceDischarge"
]
// Session battery controls, hardware charge thresholds and reset commands are not startup settings.
let transient: Set<String> = [
    "ChargeStartThreshold", "ChargeStopThreshold", "BatteryIndex", "CPUPowerReset", "InhibitCharge", "ForceDischarge"
]
let noRGB = HardwareFeatureStatus(available: false, reason: "No USB controller in replay", backend: "USB HID")

for invalid: Any in [true, "1200", NSNull(), 1.5] {
    check(HardwareSnapshot.fanRPM(invalid) == -1, "Invalid RPM became a measurement")
    check(
        HardwareSnapshot.powerRange(["Min": 0, "Max": 50, "Step": 5], current: invalid) == nil,
        "Invalid power readback became a writable range"
    )
}

for (key, invalid) in [
    ("SmartFanMode", true as Any),
    ("BacklightLevel", "bad" as Any),
    ("ChargeStopThreshold", 101 as Any),
    ("BatteryIndex", 0 as Any)
] {
    let properties: NSDictionary = [
        "IOClass": "ThinkVPC",
        "ControlProtocolVersion": 1,
        key: invalid,
        "FeatureStatus": [key: ["Available": true, "Backend": "ACPI"]]
    ]
    check(
        HardwareCapabilities(properties, rgbStatus: noRGB, rgbMode: "Factory", sampleIsStale: false)
            .features[key]?.available == false,
        "Invalid current \(key) enabled writes"
    )
}

for invalid: Any in [true, "bad", -1, 4000] {
    let properties: NSDictionary = [
        "IOClass": "IdeaVPC",
        "ControlProtocolVersion": 1,
        "ManualFanProtocolVersion": 1,
        "Fan1TargetRPM": invalid,
        "Fan1MaxRPM": 3000,
        "Fan1TargetRPMStep": 100,
        "FeatureStatus": ["Fan1TargetRPM": ["Available": true, "Backend": "ACPI profile"]]
    ]
    check(
        HardwareCapabilities(properties, rgbStatus: noRGB, rgbMode: "Factory", sampleIsStale: false)
            .features["Fan1TargetRPM"]?.available == false,
        "Invalid fan minimum enabled writes"
    )
}

for entry in cases {
    let id = entry["id"] as! String
    let properties = entry["snapshot"] as! [String: Any]
    Fixture.reset(properties)
    let manager = HardwareManager()
    manager.receive(properties)
    let available = Set(manager.featureStatus.filter { $0.value.available }.map { $0.key })
    let expected = Set(entry["expectedAvailable"] as! [String])
    check(available == expected, "\(id): available \(available.sorted()), expected \(expected.sorted())")
    check(manager.thinkFanCurveSupported == (entry["expectedCurve"] as! Bool), "\(id): curve gate")

    for key in HardwareFeatureStatus.catalog.keys.sorted() {
        let before = Fixture.requests.count
        let target = key == "SmartFanMode" ? 3 : key == "ChargeStartThreshold" ? 40 : key == "ChargeStopThreshold" ?
            80 :
            1
        manager.request(key, target, boolean: booleans.contains(key))
        manager.drain()
        check(Fixture.requests.count == before + (available.contains(key) ? 1 : 0), "\(id): command gate for \(key)")

        if available.contains(key) {
            check((Fixture.snapshot[key] as? NSNumber)?.intValue == target, "\(id): readback \(key)")
            let displayed = [
                "SmartFanMode": manager.powerProfile,
                "BacklightLevel": manager.keyboardBacklight,
                "FnlockMode": manager.isFnLocked ? 1 : 0,
                "ConservationMode": manager.isConservationOn ? 1 : 0,
                "RapidChargeMode": manager.isRapidChargeOn ? 1 : 0,
                "InhibitCharge": manager.isInhibitChargeOn ? 1 : 0,
                "ForceDischarge": manager.isForceDischargeOn ? 1 : 0,
                "BatteryIndex": manager.batteryIndex,
                "ChargeStartThreshold": manager.chargeStartThreshold,
                "ChargeStopThreshold": manager.chargeStopThreshold,
                "CPUBoostPower": manager.cpuLimitValues["CPUBoostPower"] ?? -1,
                "CPUSustainedPower": manager.cpuLimitValues["CPUSustainedPower"] ?? -1,
                "AlwaysOnUSBState": manager.alwaysOnUSBState,
                "FanFullSpeed": manager.isFanFullSpeedOn ? 1 : 0,
                "Fan1TargetRPM": manager.fan1TargetRPM,
                "Fan2TargetRPM": manager.fan2TargetRPM
            ]

            if let actual = displayed[key] {
                check(actual == target, "\(id): published state \(key)")
            }

            if transient.contains(key) {
                check(manager.saved().values[key] == nil, "\(id): transient \(key) became a startup setting")
            } else {
                check(manager.saved().values[key]?.value == target, "\(id): persisted \(key)")
            }
        }
    }

    check(Fixture.references == 0, "\(id): retained service leaked")
    var profileFlow = "unavailable_in_snapshot"

    if available.contains("SmartFanMode") {
        for profile in [1, 2, 3, 2, 1, 3] {
            manager.setPowerProfile(profile)
            manager.drain()
            check(
                manager.powerProfile == profile && manager.saved().values["SmartFanMode"]?.value == profile,
                "\(id): power profile transition or persistence failed"
            )
        }

        Fixture.reply = .failed
        manager.setPowerProfile(1)
        manager.drain()
        check(
            manager.powerProfile == 3 && manager.saved().values["SmartFanMode"]?.value == 3,
            "\(id): rejected power profile changed confirmed or saved state"
        )
        Fixture.reply = .pending
        Fixture.polls = 0
        manager.setPowerProfile(1)
        manager.drain()
        check(
            manager.powerProfile == 1 && manager.saved().values["SmartFanMode"]?.value == 1 && Fixture.polls == 2,
            "\(id): delayed power profile readback failed"
        )
        Fixture.reply = .matched

        // On battery the firmware runs Performance and Custom as Balanced: neither a request nor a
        // restore of the saved profile sends them, and the saved value is kept for the adapter.
        Fixture.snapshot["ACAdapterFullPower"] = 0
        manager.receive(Fixture.snapshot)
        manager.liveBattery = .init(externalPower: false)
        let profileRequests = Fixture.requests.count
        manager.setPowerProfile(3)
        manager.drain()
        check(!manager.isProfileAvailable(3) && manager.isProfileAvailable(1), "\(id): battery profile lock")
        check(Fixture.requests.count == profileRequests, "\(id): Performance sent on battery")
        manager.save("SmartFanMode", 3)
        manager.restoredPreferenceIdentity = nil
        manager.receive(Fixture.snapshot)
        manager.drain()
        let restored = Fixture.requests.dropFirst(profileRequests).filter { $0["Property"] as? String == "SmartFanMode" }
        check(restored.isEmpty, "\(id): saved Performance restored on battery: \(restored)")
        check(
            manager.saved().values["SmartFanMode"]?.value == 3,
            "\(id): saved profile changed: \(String(describing: manager.saved().values["SmartFanMode"]))"
        )
        manager.liveBattery = nil
        Fixture.snapshot.removeValue(forKey: "ACAdapterFullPower")
        manager.receive(Fixture.snapshot)
        profileFlow = "passed"
    }

    // Freshness loss disables firmware writes but keeps feature sections present.
    var stale = Fixture.snapshot
    stale["SensorSampleSequence"] = 1
    stale["SensorSampleTimeMS"] = 0
    manager.cpuUsesSMC = true
    manager.cpuTemp = 52
    manager.receive(stale)
    check(manager.cpuTemp == 52, "\(id): stale firmware discarded an independent SMC reading")
    check(manager.featureStatus.values.allSatisfy { !$0.available }, "\(id): stale controls enabled")
    let previous = Fixture.requests.count
    manager.request("BacklightLevel", 2)
    manager.drain()
    check(Fixture.requests.count == previous, "\(id): stale write sent")
    manager.cpuUsesSMC = false
    manager.receive(Fixture.snapshot)
    var fanFlow = "unavailable_in_snapshot", curveFlow = "unavailable_in_snapshot"

    if properties["IOClass"] as? String == "ThinkVPC", properties["EC Capability"] as? String == "RW",
       properties["ThinkFanProtocolVersion"] as? Int == 1 {
        Fixture.fanStatus = 0
        let fan = ThinkFanHelper(connection: 1, isMainFan: true)
        fan.update()
        check(fan.enable && fan.rpm == 2500, "\(id): fan telemetry")
        fan.setFullSpeed()
        check(fan.isFullSpeed, "\(id): Full Speed")
        fan.setManualLevel(4)
        check(fan.savedLevel == 4 && !fan.isAutomatic, "\(id): Manual")
        Fixture.fanStatus = -1
        fan.setManualLevel(5)
        check(!fan.enable && fan.rpm == nil, "\(id): fan failure fabricated state")
        Fixture.fanStatus = 0
        fan.setAutomatic()
        check(fan.enable && fan.isAutomatic, "\(id): Auto recovery")
        fan.startCurve(temperature: 75, supported: manager.thinkFanCurveSupported)
        check(fan.curveEnabled == manager.thinkFanCurveSupported, "\(id): curve capability gate")

        if fan.curveEnabled {
            check(fan.persistedLevel == 0x84, "Active curve persisted as a manual startup level")
            fan.stopCurve(reason: .systemSleep)

            for _ in 0 ..< 3 {
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }

            check(!fan.curveEnabled && fan.isAutomatic, "\(id): sleep did not restore Auto")
            curveFlow = "passed"
        }

        fanFlow = "passed"
    }

    flowRows.append([
        "id": id,
        "available": available.sorted(),
        "unavailable": HardwareFeatureStatus.catalog.keys.filter { !available.contains($0) }.sorted(),
        "controlFlow": "passed",
        "powerProfileTransitionsAndRecovery": profileFlow,
        "fanAutoManualFullRecovery": fanFlow,
        "curveSleep": curveFlow,
        "hardware": "not_run"
    ])
}

// Transport failures and stale replies must not become saved state.
// The replayed Legion diagnostics predate the fan ramp; the driver state it adds is replayed on top.
do {
    var snapshot = cases.first { $0["id"] as? String == "legion7-gkcn" }!["snapshot"] as! [String: Any]
    var status = snapshot["FeatureStatus"] as! [String: Any]
    status["FanCurveRamp"] = ["Available": true, "Backend": "EC table", "Reason": ""]
    snapshot["FeatureStatus"] = status
    snapshot["FanCurveRamp"] = 0
    Fixture.reset(snapshot)
    let manager = HardwareManager()
    manager.receive(snapshot)
    manager.drain()

    // Only values the driver accepts and the Cooling page offers are sent; a confirmed one is saved.
    for rejected in [1, 2, 6] {
        let before = Fixture.requests.count
        manager.setFanCurveRamp(rejected)
        manager.drain()
        check(Fixture.requests.count == before, "fan ramp \(rejected) sent")
    }

    manager.setFanCurveRamp(4)
    manager.drain()
    check(
        manager.fanCurveRamp == 4 && manager.saved().values["FanCurveRamp"]?.value == 4,
        "fan ramp request, readback or persistence failed"
    )

    // A choice shows at once; one made while another applies waits in the queue and shows
    // instead of the driver's value, and no target stays shown once the driver answers.
    manager.setFanCurveRamp(5)
    check(manager.displayedTarget("FanCurveRamp", manager.fanCurveRamp) == 5, "fan ramp choice not shown while applying")
    manager.setFanCurveRamp(3)
    check(manager.displayedTarget("FanCurveRamp", manager.fanCurveRamp) == 3, "queued fan ramp choice not shown")
    manager.drain()
    check(
        manager.fanCurveRamp == 3 && manager.pendingControlTargets.isEmpty &&
            manager.saved().values["FanCurveRamp"]?.value == 3,
        "queued fan ramp did not apply last or left a pending target"
    )
}

let baseline = cases.first { $0["id"] as? String == "thinkpad-t490" }!["snapshot"] as! [String: Any]

for reply in [
    Fixture.Reply.failed,
    .wrongProperty,
    .oversizedStatus,
    .malformedStatus,
    .malformedPending,
    .oversizedPending,
    .rejectedAfterPending,
    .terminalAfterPending,
    .malformedAfterPending,
    .rejected,
    .refreshFailed,
    .transportError,
    .wrongID,
    .superseded,
    .pendingNeverCompletes
] {
    Fixture.reset(baseline)
    Fixture.reply = reply
    Fixture.snapshot["BacklightLevel"] = 0
    let manager = HardwareManager()
    manager.receive(Fixture.snapshot)
    manager.setKeyboardBacklight(2)
    manager.drain()
    check(manager.saved().values["BacklightLevel"] == nil, "Failed transaction persisted")
    check(Fixture.references == 0, "Failure leaked service")
}

Fixture.reset(baseline)
Fixture.snapshot.removeValue(forKey: "ReleaseVersion")
let legacyDriver = HardwareManager()
legacyDriver.receive(Fixture.snapshot)
// receive sends DetailedTelemetry on hardwareQueue and releases its service retain there.
legacyDriver.drain()
check(Fixture.references == 0, "Blocked driver leaked service")
check(legacyDriver.driverRelease.blocksControls, "Driver without a release was accepted")
check(legacyDriver.featureStatus.values.allSatisfy { !$0.available } &&
      legacyDriver.featureStatus["FnlockMode"]?.state == .firmwareBlocked,
      "Driver without a release kept controls")
Fixture.reset(baseline)
Fixture.reply = .pending
Fixture.snapshot["BacklightLevel"] = 0
let pending = HardwareManager()
pending.receive(Fixture.snapshot)
pending.setKeyboardBacklight(2)
pending.drain()
check(pending.saved().values["BacklightLevel"]?.value == 2 && Fixture.polls == 2, "Delayed readback did not complete")
Fixture.reset(baseline)
Fixture.reply = .rejectedAfterPending
let rejection = DriverControlTransport.perform(key: "BacklightLevel", targetValue: 2, requestID: "rejected", service: 1)
check(!rejection.confirmed && rejection.reason == "Firmware error", "Late firmware rejection reason lost")
Fixture.reset(baseline)
Fixture.reply = .terminalAfterPending
let terminal = DriverControlTransport.perform(key: "BacklightLevel", targetValue: 2, requestID: "terminal", service: 1)
check(
    !terminal.confirmed && terminal.reason == "Terminal fixture failure",
    "Terminal failure overridden by matching telemetry"
)
Fixture.reset(baseline)
Fixture.reply = .confirmedAfterPending
let confirmed = DriverControlTransport.perform(
    key: "BacklightLevel",
    targetValue: 2,
    requestID: "confirmed",
    service: 1
)
check(confirmed.confirmed && Fixture.polls == 1, "Valid final legacy confirmation rejected")
Fixture.reset(baseline)
Fixture.reply = .legacyMatched
let legacy = DriverControlTransport.perform(key: "BacklightLevel", targetValue: 2, requestID: "legacy", service: 1)
check(legacy.confirmed, "Legacy response with omitted optional fields rejected")

// An old completion with the same numeric handle must not publish in a new generation.
Fixture.reset(baseline)
let reconnected = HardwareManager()
reconnected.receive(baseline)
reconnected.setKeyboardBacklight(2)
reconnected.connectionGeneration &+= 1
reconnected.hardwareQueue.sync {}

for _ in 0 ..< 4 {
    _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
}

check(reconnected.saved().values["BacklightLevel"] == nil, "Reconnected session accepted old completion")
reconnected.isApplying = false
reconnected.isShuttingDown = true
let count = Fixture.requests.count
reconnected.setKeyboardBacklight(1)
reconnected.drain()
check(Fixture.requests.count == count && Fixture.references == 0, "Terminal session accepted a write")
let loggingCount = Fixture.booleanRequests.count
reconnected.setDetailedLogging(true)
reconnected.drain()
check(
    Fixture.booleanRequests.count == loggingCount && !reconnected.detailedLogging,
    "Detailed logging accepted new work after shutdown"
)

// While a request is in flight, only the newest queued value for the same control is sent.
Fixture.reset(baseline)
let coalesced = HardwareManager()
coalesced.receive(baseline)
let releaseQueue = DispatchSemaphore(value: 0)
coalesced.hardwareQueue.async { releaseQueue.wait() }
coalesced.setKeyboardBacklight(0)
coalesced.setKeyboardBacklight(1)
coalesced.setKeyboardBacklight(2)
releaseQueue.signal()
coalesced.drain()
check(
    Fixture.requests.count == 2 && coalesced.saved().values["BacklightLevel"]?.value == 2,
    "Queued writes did not coalesce"
)

// Execution validates range/step again, independent of a UI dialog or an outdated draft.
var power = baseline
power["CPUBoostPower"] = 20
power["PowerLimitRanges"] = ["CPUBoostPower": ["Min": 10, "Max": 50, "Step": 5]]
var features = power["FeatureStatus"] as! [String: [String: Any]]
features["CPUBoostPower"] = ["Available": true, "Backend": "WMI", "Reason": "Protocol-boundary fixture"]
power["FeatureStatus"] = features
Fixture.reset(power)
let bounded = HardwareManager()
bounded.receive(power)

for watts in [-1, 9, 11, 51, Int.max] {
    bounded.setPowerLimit("CPUBoostPower", value: watts)
}

bounded.setPowerLimit("UnsupportedProperty", value: 20)
bounded.setFanTarget(-1, rpm: 1000)
bounded.drain()
check(Fixture.requests.isEmpty, "Invalid draft reached firmware transport")
bounded.setPowerLimit("CPUBoostPower", value: 25)
bounded.drain()
check(
    Fixture.requests.count == 1 && bounded.savedLimits()["CPUBoostPower"] == 25 && bounded.cpuLimitValues["CPUBoostPower"] == 25,
    "Valid power draft did not complete"
)

// One RPM target drives both fans and follows the startup choice, whatever power profile runs.
var targets = baseline
targets["IOClass"] = "IdeaVPC"
targets["ManualFanProtocolVersion"] = 1
targets["FanControlMode"] = 0
var targetFeatures = targets["FeatureStatus"] as! [String: [String: Any]]
targetFeatures["FanControlMode"] = ["Available": true, "Backend": "WMI Other Mode"]

for fan in ["Fan1", "Fan2"] {
    targets[fan + "TargetRPM"] = 0
    targets[fan + "TargetRPMStep"] = 100
    targets[fan + "MinRPM"] = 1600
    targets[fan + "MaxRPM"] = 5200
    targetFeatures[fan + "TargetRPM"] = ["Available": true, "Backend": "WMI Other Mode"]
}

targets["FeatureStatus"] = targetFeatures
Fixture.reset(targets)
let speeds = HardwareManager()
speeds.receive(targets)
speeds.setFanTarget(rpm: 3250)
speeds.drain()
check(Fixture.requests.isEmpty, "A speed between two firmware steps was sent")
speeds.setFanTarget(rpm: 3300)
speeds.drain()
check(
    speeds.fan1TargetRPM == 3300 && speeds.fan2TargetRPM == 3300 && Fixture.requests.count == 2,
    "One speed did not drive both fans"
)

func restoredTargets() -> Int {
    Fixture.snapshot["Fan1TargetRPM"] = 0
    Fixture.snapshot["Fan2TargetRPM"] = 0
    let before = Fixture.requests.count
    speeds.restoredPreferenceIdentity = nil
    speeds.restartRestore()

    return Fixture.requests.dropFirst(before).filter { ($0["Property"] as? String)?.contains("TargetRPM") == true }.count
}

check(restoredTargets() == 0, "A fan speed came back although startup restore is off")
Fixture.defaults.set(true, forKey: "SaveFanLevel")
check(restoredTargets() == 2 && speeds.fan1TargetRPM == 3300, "The saved fan speed was not restored")
speeds.restoreAutomaticFans()
speeds.drain()
check(restoredTargets() == 0, "A fan speed came back after Auto")
speeds.setFanTarget(rpm: 3300)
speeds.drain()
speeds.forgetTargets()
check(restoredTargets() == 0, "A fan speed came back over a curve")
speeds.setFanTarget(rpm: 3300)
speeds.drain()
speeds.setFanLevel(ThinkFanHelper(connection: 0, isMainFan: true), level: 4)
check(restoredTargets() == 2, "A minimum speed that never ran dropped the saved fan speed")
let minimumFan = ThinkFanHelper(connection: 1, isMainFan: true)
speeds.fanHelper = minimumFan
Fixture.fanStatus = 0
minimumFan.update()
speeds.setFanLevel(minimumFan, level: 4)
check(minimumFan.savedLevel == 4 && restoredTargets() == 0, "A fan speed came back over a minimum speed")
speeds.fanHelper = nil
var older = speeds.saved()
older.record("Fan1TargetRPM", value: SavedControlValue(value: 4000, boolean: false, powerProfile: speeds.powerProfile))
speeds.store(older)
check(restoredTargets() == 0, "A target an older release never restored came back")

// Auto chosen while a target is still being sent wins over it, now and at the next start.
speeds.fanHelper = minimumFan
speeds.setFanTarget(rpm: 3300)
speeds.setFansAutomatic(minimumFan)
speeds.drain()
check(Fixture.requests.last?["Property"] as? String == "FanControlMode", "Auto did not follow a pending target")
check(
    !speeds.saved().values.keys.contains { $0.contains("TargetRPM") } && speeds.pendingFanChecks.isEmpty &&
        speeds.pendingControlTargets.isEmpty,
    "A target replaced by Auto was kept"
)

// The target drives both fans, so a level or curve on either of them ends first.
let secondFan = ThinkFanHelper(connection: 1, isMainFan: false)
secondFan.update()
minimumFan.setManualLevel(4)
secondFan.setManualLevel(5)
speeds.fanHelper2 = secondFan
speeds.thinkFanCurveSupported = true
speeds.setFanTarget(rpm: 3300)
speeds.drain()
check(minimumFan.isAutomatic && secondFan.isAutomatic, "A fan kept its level under a speed for both fans")

// A level saved while fan control was authorized must not come back over a target set without it.
let levelKey = SavedHardwareSettings.fanModeKey(speeds.preferenceIdentity, "FanLevel")
Fixture.defaults.set(5, forKey: levelKey)
speeds.setFanTarget(rpm: 3200)
speeds.drain()
check(Fixture.defaults.object(forKey: levelKey) != nil, "A target dropped the mode the fan panel owns")
speeds.fanHelper = nil
speeds.fanHelper2 = nil
speeds.setFanTarget(rpm: 3300)
speeds.drain()
check(Fixture.defaults.object(forKey: levelKey) == nil, "A saved level survived the target that replaced it")

// The check of a target needs a current reading, and ends when something else replaced the target.
func missedTargets(_ target: Int, _ snapshot: [String: Any]) -> [Int?] {
    speeds.feedbackEvents.removeAll()
    speeds.pendingFanChecks = [0: (target, Date.distantPast)]
    speeds.receive(snapshot)

    return speeds.feedbackEvents.compactMap { event -> Int?? in
        if case .fanTargetNotReached(_, _, let actual) = event {
            return .some(actual)
        }

        return nil
    }
}

var measured = Fixture.snapshot
measured["Fan1TargetRPM"] = 3300
measured["Fan1RPM"] = 1200
check(missedTargets(3300, measured) == [1200], "A missed target was not reported")
measured["SensorSampleSequence"] = 1
measured["SensorSampleTimeMS"] = 0
check(missedTargets(3300, measured) == [nil], "An old reading was reported as the current speed")
measured["Fan1TargetRPM"] = 0
check(missedTargets(3300, measured).isEmpty && speeds.pendingFanChecks.isEmpty, "A replaced target was still checked")
speeds.receive(Fixture.snapshot)
speeds.drain()
Fixture.defaults.removeObject(forKey: "SaveFanLevel")

// Reset clears only confirmed CPU edits; firmware rejection preserves recovery information.
var resetPower = power
resetPower["CPUSustainedPower"] = 20
resetPower["PowerLimitRanges"] = [
    "CPUBoostPower": ["Min": 10, "Max": 50, "Step": 5],
    "CPUSustainedPower": ["Min": 10, "Max": 50, "Step": 5]
]
features["CPUSustainedPower"] = ["Available": true, "Backend": "WMI", "Reason": "Protocol-boundary fixture"]
features["CPUPowerReset"] = ["Available": true, "Backend": "WMI", "Reason": "Protocol-boundary fixture"]
resetPower["FeatureStatus"] = features
resetPower["CPUPowerReset"] = 0
Fixture.reset(resetPower)
let resetLimits = HardwareManager()
resetLimits.receive(resetPower)
resetLimits.setPowerLimit("CPUBoostPower", value: 25)
resetLimits.drain()
resetLimits.setPowerLimit("CPUSustainedPower", value: 30)
resetLimits.drain()
check(
    resetLimits.savedLimits()["CPUBoostPower"] == 25 && resetLimits.savedLimits()["CPUSustainedPower"] == 30,
    "CPU edits were not saved"
)
Fixture.reply = .failed
resetLimits.request("CPUPowerReset", 0)
resetLimits.drain()
check(
    resetLimits.savedLimits()["CPUBoostPower"] == 25 && resetLimits.savedLimits()["CPUSustainedPower"] == 30,
    "Rejected reset discarded saved CPU edits"
)
Fixture.reply = .matched
resetLimits.request("CPUPowerReset", 0)
resetLimits.drain()
check(
    resetLimits.savedLimits()["CPUBoostPower"] == nil && resetLimits.savedLimits()["CPUSustainedPower"] == nil,
    "Confirmed reset retained saved CPU edits"
)
check(resetLimits.saved().values["CPUPowerReset"] == nil, "Reset was persisted as a startup operation")

// Extended limits: published but locked outside Custom, writable inside it, in degrees for the temperature limit,
// never restored at startup, and cleared together by one reset.
let extendedLimits: [(key: String, current: Int, target: Int, range: [String: Int])] = [
    ("CPUPeakPower", 90, 80, ["Min": 35, "Max": 95, "Step": 1, "Default": 65]),
    ("CPUTempLimit", 90, 95, ["Min": 85, "Max": 100, "Step": 1, "Default": 90]),
    ("CPUCrossLoadPower", 55, 40, ["Min": 15, "Max": 55, "Step": 1, "Default": 45])
]
var extended = resetPower
extended["CustomThermalModeSupported"] = true
extended["SmartFanMode"] = 2
var extendedRanges = extended["PowerLimitRanges"] as! [String: [String: Int]]

for limit in extendedLimits {
    extended[limit.key] = limit.current
    extendedRanges[limit.key] = limit.range
    features[limit.key] = [
        "Available": false, "State": "temporarily_unavailable", "Backend": "WMI CPU",
        "Reason": "Available only in Custom thermal mode (0xFF)"
    ]
}

extended["PowerLimitRanges"] = extendedRanges
extended["FeatureStatus"] = features
Fixture.reset(extended)
let lockedLimits = HardwareManager()
lockedLimits.receive(extended)

for limit in extendedLimits {
    check(lockedLimits.cpuLimitValues[limit.key] == limit.current, "Locked \(limit.key) lost its reading")
    lockedLimits.setPowerLimit(limit.key, value: limit.target)
}

lockedLimits.drain()
check(Fixture.requests.isEmpty, "Extended CPU limit was written outside Custom")

for limit in extendedLimits {
    features[limit.key] = ["Available": true, "State": "read_write", "Backend": "WMI CPU", "Reason": ""]
}

extended["SmartFanMode"] = 0xFF
extended["FeatureStatus"] = features
Fixture.reset(extended)
let customLimits = HardwareManager()
customLimits.receive(extended)
customLimits.setPowerLimit("CPUTempLimit", value: 84)
customLimits.setPowerLimit("CPUPeakPower", value: 96)
customLimits.setPowerLimit("APUsPPTPower", value: 40)
customLimits.drain()
check(Fixture.requests.isEmpty, "Out-of-range or unreported CPU limit reached firmware transport")

for limit in extendedLimits {
    customLimits.setPowerLimit(limit.key, value: limit.target)
    customLimits.drain()
    check(customLimits.cpuLimitValues[limit.key] == limit.target, "\(limit.key) readback was not shown")
    check(
        customLimits.saved().cpuLimits?[0xFF]?[limit.key] == limit.target,
        "\(limit.key) lost its power profile"
    )
    check(Fixture.requests.last?["PowerProfile"] as? Int == 0xFF, "\(limit.key) was sent without its power profile")
}

// A value confirmed in one profile is neither written nor saved in another.
let sentLimits = Fixture.requests.count
customLimits.setPowerLimit("CPUPeakPower", value: 70, profile: PowerProfileID.balanced)
customLimits.drain()
check(
    Fixture.requests.count == sentLimits && customLimits.saved().cpuLimits?[PowerProfileID.balanced] == nil &&
        customLimits.savedLimits()["CPUPeakPower"] == 80 && customLimits.pendingControlTargets.isEmpty,
    "A limit confirmed in another profile was applied"
)

let restartedLimits = HardwareManager()
Fixture.requests.removeAll()
restartedLimits.receive(extended)
restartedLimits.drain()
check(
    !Fixture.requests.contains { request in
        extendedLimits.contains { $0.key == request["Property"] as? String }
    },
    "CPU limits were reapplied at startup"
)
customLimits.request("CPUPowerReset", 0)
customLimits.drain()
check(
    extendedLimits.allSatisfy { customLimits.savedLimits()[$0.key] == nil },
    "Confirmed reset retained extended CPU limits"
)

// Kept limits. Firmware loses its limits at each restart, sleep and profile change, as the driver puts them back.
func firmwareRestart(profile: Int = 0xFF) {
    Fixture.snapshot["CPUPowerModified"] = false
    Fixture.snapshot["SmartFanMode"] = profile
    extendedLimits.forEach { Fixture.snapshot[$0.key] = $0.current }
    Fixture.requests.removeAll()
}

func limitWrites() -> [String] {
    Fixture.requests.compactMap { $0["Property"] as? String }.filter { CPULimit(rawValue: $0) != nil }
}

/// Feeds snapshots past the settle time, as the 1 Hz telemetry does.
func settle(_ manager: HardwareManager) {
    manager.receive(Fixture.snapshot)
    manager.drain()
    Thread.sleep(forTimeInterval: HardwareManager.cpuLimitSettleTime + 0.05)
    manager.receive(Fixture.snapshot)
    manager.drain()
}

func launch() -> HardwareManager {
    let manager = HardwareManager()
    manager.controlsRestoreAttempted = false
    settle(manager)

    return manager
}

Fixture.reset(extended)
firmwareRestart()
let keeper = launch()
check(!keeper.keepsCPULimits && keeper.canKeepCPULimits, "Limits were kept without being asked")
keeper.setPowerLimit("CPUPeakPower", value: 80)
keeper.drain()
firmwareRestart()
Fixture.bootSession = "boot-2"
let forgotten = launch()
check(limitWrites().isEmpty, "Limits came back with Keep limits off")
forgotten.setKeepsCPULimits(true)
check(forgotten.keepsCPULimits && forgotten.savedLimits().isEmpty, "Keep limits revived an inactive earlier edit")
check(!FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "Marker was set with no limit active")
forgotten.setPowerLimit("CPUPeakPower", value: 80)
forgotten.drain()
forgotten.setPowerLimit("CPUTempLimit", value: 95)
forgotten.drain()
check(FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "Active kept limits left no marker")

// Another profile leaves the kept set alone; coming back applies it once.
firmwareRestart(profile: 2)
settle(forgotten)
check(limitWrites().isEmpty, "Custom limits were applied in Balanced")
check(!FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "Marker outlived the limits")
firmwareRestart()
forgotten.receive(Fixture.snapshot)
forgotten.drain()
check(limitWrites().isEmpty, "Limits were applied before firmware loaded its own")
settle(forgotten)
settle(forgotten)
check(limitWrites() == ["CPUPeakPower", "CPUTempLimit"], "Kept limits were not applied once: \(limitWrites())")
check(
    forgotten.cpuLimitValues["CPUPeakPower"] == 80 && forgotten.cpuLimitValues["CPUTempLimit"] == 95,
    "Kept limits were not read back"
)

// On battery firmware runs Custom as Balanced, so the kept set waits for the adapter.
var adapterSnapshot = Fixture.snapshot
adapterSnapshot["ACAdapterFullPower"] = false
Fixture.snapshot = adapterSnapshot
firmwareRestart()
let onBattery = HardwareManager()
onBattery.controlsRestoreAttempted = false
onBattery.liveBattery = .init(externalPower: false)
settle(onBattery)
check(limitWrites().isEmpty, "Kept limits were applied on battery")

// So does a weaker adapter, which firmware reports apart from the external power macOS sees.
let onWeakAdapter = HardwareManager()
onWeakAdapter.controlsRestoreAttempted = false
onWeakAdapter.liveBattery = .init(externalPower: true)
settle(onWeakAdapter)
check(limitWrites().isEmpty, "Kept limits were applied on a weaker adapter")
Fixture.snapshot["ACAdapterFullPower"] = nil

// A normal quit removes the marker, so the next boot applies the limits.
firmwareRestart()
Fixture.limitGuard.disarm()
Fixture.bootSession = "boot-3"
let nextBoot = launch()
check(nextBoot.keepsCPULimits && limitWrites() == ["CPUPeakPower", "CPUTempLimit"], "Kept limits did not survive a boot")

// An app crash stays in the same boot and does not count as a power loss.
firmwareRestart()
let relaunched = launch()
check(relaunched.keepsCPULimits && !limitWrites().isEmpty, "An app relaunch was taken for a power loss")

// A cut leaves the marker of the earlier boot: nothing is written, and the user is told until they choose again.
firmwareRestart()
Fixture.bootSession = "boot-4"
let afterCut = launch()
check(limitWrites().isEmpty && !afterCut.keepsCPULimits && afterCut.cpuLimitsStopped, "Limits returned after a cut")

// Another cut before the stopped setting reached the disk leaves the old settings; the marker still stops them.
var unsavedStop = afterCut.saved()
unsavedStop.keepsCPULimits = true
unsavedStop.cpuLimitsStopped = nil
afterCut.store(unsavedStop)
firmwareRestart()
let secondCut = launch()
check(limitWrites().isEmpty && secondCut.cpuLimitsStopped, "Limits returned when the stopped setting was lost")
firmwareRestart()
Fixture.bootSession = "boot-5"
let laterBoot = launch()
check(limitWrites().isEmpty && laterBoot.cpuLimitsStopped, "The stop was forgotten at the next boot")
laterBoot.setKeepsCPULimits(true)
check(laterBoot.keepsCPULimits && !laterBoot.cpuLimitsStopped, "Keep limits could not be turned on again")

// A limit this driver no longer has, or a value outside its range, is left out and the others still run.
laterBoot.setPowerLimit("CPUPeakPower", value: 80)
laterBoot.drain()
var partial = laterBoot.saved()
partial.cpuLimits?[laterBoot.powerProfile]?["APUsPPTPower"] = 40
partial.cpuLimits?[laterBoot.powerProfile]?["CPUTempLimit"] = 999
partial.cpuLimits?[laterBoot.powerProfile]?["CPUCrossLoadPower"] = 40
laterBoot.store(partial)
firmwareRestart()
// The read of this one keeps failing, so the driver reports it as temporarily unavailable without a range.
let completeSnapshot = Fixture.snapshot
var failingStatus = Fixture.snapshot["FeatureStatus"] as! [String: Any]
failingStatus["CPUCrossLoadPower"] = [
    "Available": false, "State": "temporarily_unavailable", "Backend": "WMI CPU",
    "Reason": "CPU limit temporarily unavailable"
]
var failingRanges = Fixture.snapshot["PowerLimitRanges"] as! [String: Any]
failingRanges["CPUCrossLoadPower"] = nil
Fixture.snapshot["FeatureStatus"] = failingStatus
Fixture.snapshot["PowerLimitRanges"] = failingRanges
let waiting = launch()
check(limitWrites().isEmpty, "A limit that may still appear was given up at once")
waiting.powerProfileStarted -= HardwareManager.cpuLimitMissingTime
settle(waiting)
Fixture.snapshot["FeatureStatus"] = completeSnapshot["FeatureStatus"]
Fixture.snapshot["PowerLimitRanges"] = completeSnapshot["PowerLimitRanges"]
check(limitWrites() == ["CPUPeakPower"], "One lost limit blocked the others: \(limitWrites())")
Fixture.limitGuard.disarm()
partial.cpuLimits?[laterBoot.powerProfile]?["CPUPeakPower"] = 999
partial.cpuLimits?[laterBoot.powerProfile]?["CPUCrossLoadPower"] = nil
laterBoot.store(partial)
firmwareRestart()
let invalidOnly = launch()
invalidOnly.powerProfileStarted -= HardwareManager.cpuLimitMissingTime
settle(invalidOnly)
check(
    limitWrites().isEmpty && !FileManager.default.fileExists(atPath: Fixture.limitMarker.path),
    "Marker was set with no limit to apply"
)
partial.cpuLimits = nil
laterBoot.store(partial)

// Turned on while a limit is still being written, Keep limits marks it.
firmwareRestart()
let pendingWrite = launch()
pendingWrite.setKeepsCPULimits(false)
pendingWrite.setPowerLimit("CPUPeakPower", value: 80)
pendingWrite.setKeepsCPULimits(true)
check(FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "A limit being written was not marked")
pendingWrite.drain()
pendingWrite.resetPowerLimits()
pendingWrite.drain()
check(!FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "Reset left the marker of limits it removed")

// Turning Keep off drops automatic writes that have not been sent, and marks limits that stay active until quit.
pendingWrite.setPowerLimit("CPUPeakPower", value: 80)
pendingWrite.drain()
Fixture.snapshot["CPUPowerModified"] = true
pendingWrite.receive(Fixture.snapshot)
pendingWrite.drain()
pendingWrite.restoringControls = [
    ("CPUTempLimit", SavedControlValue(value: 95, boolean: false, powerProfile: 0xFF)),
    ("BacklightLevel", SavedControlValue(value: 1, boolean: false))
]
pendingWrite.setKeepsCPULimits(false)
check(pendingWrite.restoringControls.map { $0.0 } == ["BacklightLevel"], "Keep off left a limit to be written")
check(FileManager.default.fileExists(atPath: Fixture.limitMarker.path), "Active limits lost their marker")
pendingWrite.restoringControls = []
pendingWrite.setKeepsCPULimits(true)
Fixture.snapshot["CPUPowerModified"] = false
pendingWrite.receive(Fixture.snapshot)
pendingWrite.resetPowerLimits()
pendingWrite.drain()

// Reset forgets the kept set of its profile, and a rejected limit stops the rest of the set.
laterBoot.setPowerLimit("CPUPeakPower", value: 80)
laterBoot.drain()
laterBoot.setPowerLimit("CPUTempLimit", value: 95)
laterBoot.drain()
firmwareRestart()
Fixture.reply = .rejected
let rejected = launch()
check(limitWrites() == ["CPUPeakPower"], "Limits after a rejected one were still applied: \(limitWrites())")
Fixture.reply = .matched
rejected.resetPowerLimits()
rejected.drain()
check(rejected.savedLimits().isEmpty, "Reset kept the limits")

// Without a marker on disk nothing is applied: a plain file blocks the folder the marker needs.
rejected.setPowerLimit("CPUPeakPower", value: 80)
rejected.drain()
firmwareRestart()
let blocked = launch()
let blocker = Fixture.limitMarker.deletingLastPathComponent().appendingPathComponent("file")
try Data().write(to: blocker)
blocked.cpuLimitGuard = CPULimitGuard(file: blocker.appendingPathComponent("marker"), bootSession: "boot-5")
firmwareRestart()
blocked.cpuLimitsChecked = false
settle(blocked)
check(limitWrites().isEmpty, "Limits were applied without a marker")
blocked.setPowerLimit("CPUPeakPower", value: 80)
blocked.drain()
check(!blocked.keepsCPULimits && limitWrites() == ["CPUPeakPower"], "An edit without a marker was still kept")
try FileManager.default.removeItem(at: Fixture.limitMarker.deletingLastPathComponent())

// Firmware-driven Custom follows supported profile persistence; Extreme stays read-only.
var customProfile = baseline
customProfile["CustomThermalModeSupported"] = true
customProfile["SmartFanMode"] = 1
Fixture.reset(customProfile)
let custom = HardwareManager()
custom.receive(customProfile)
custom.drain()
Fixture.snapshot["SmartFanMode"] = 0xFF
custom.receive(Fixture.snapshot)
custom.drain()
check(
    custom.powerProfile == 0xFF && custom.saved().values["SmartFanMode"]?.value == 0xFF,
    "Firmware-driven Custom profile was not persisted"
)
Fixture.snapshot["SmartFanMode"] = 0xE0
custom.receive(Fixture.snapshot)
custom.drain()
check(
    custom.powerProfile == 0xE0 && custom.saved().values["SmartFanMode"]?.value == 0xFF,
    "Read-only Extreme replaced the saved writable profile"
)
Fixture.snapshot["SmartFanMode"] = 1
let customRestart = HardwareManager()
customRestart.receive(Fixture.snapshot)
customRestart.restartRestore()
check(customRestart.powerProfile == 0xFF, "Restart did not restore the supported Custom profile")

// Firmware turns the AI Engine off on every profile change and runs it only in Balanced, so the
// user's choice comes back each time Balanced runs, and an explicit off stays off.
var aiProfile = baseline
aiProfile["SmartFanMode"] = PowerProfileID.balanced
aiProfile["AIEngine"] = 0
var aiFeatures = aiProfile["FeatureStatus"] as! [String: [String: Any]]
aiFeatures["AIEngine"] = ["Available": true, "Backend": "WMI Game Zone", "Reason": "Protocol-boundary fixture"]
aiProfile["FeatureStatus"] = aiFeatures
Fixture.reset(aiProfile)
let aiEngine = HardwareManager()
aiEngine.receive(aiProfile)
aiEngine.drain()
check(Fixture.requests.isEmpty, "AI Engine turned on without a saved choice")
aiEngine.toggleAIEngine()
aiEngine.drain()
check(aiEngine.isAIEngineOn && aiEngine.saved().values["AIEngine"]?.value == 1, "AI Engine choice was not saved")

func leaveAndReturnToBalanced() {
    for profile in [PowerProfileID.performance, PowerProfileID.balanced] {
        Fixture.snapshot["SmartFanMode"] = profile
        Fixture.snapshot["AIEngine"] = 0
        aiEngine.receive(Fixture.snapshot)
        aiEngine.drain()
    }
}

let aiRequests = Fixture.requests.count
leaveAndReturnToBalanced()
check(
    aiEngine.isAIEngineOn && Fixture.requests.count == aiRequests + 1 &&
        Fixture.requests.last?["Property"] as? String == "AIEngine",
    "AI Engine did not return with Balanced"
)
aiEngine.receive(Fixture.snapshot)
aiEngine.drain()
check(Fixture.requests.count == aiRequests + 1, "AI Engine was sent again while Balanced kept running")
aiEngine.toggleAIEngine()
aiEngine.drain()
check(!aiEngine.isAIEngineOn && aiEngine.saved().values["AIEngine"]?.value == 0, "AI Engine off was not saved")
let aiOffRequests = Fixture.requests.count
leaveAndReturnToBalanced()
check(
    !aiEngine.isAIEngineOn && Fixture.requests.count == aiOffRequests,
    "AI Engine turned on after the user turned it off"
)

// Saved explicit Off survives restart and equal-value restore emits no duplicate command.
Fixture.reset(baseline)
let first = HardwareManager()
first.receive(baseline)
first.setDetailedLogging(true)
first.drain()
check(Fixture.defaults.bool(forKey: "DetailedLogging"), "Detailed logging preference was not saved")
first.setKeyboardBacklight(0)
first.drain()
check(first.saved().values["BacklightLevel"]?.value == 0, "Explicit Off was not saved")
Fixture.snapshot["BacklightLevel"] = 2
let restarted = HardwareManager()
restarted.receive(Fixture.snapshot)
restarted.restartRestore()
check(restarted.keyboardBacklight == 0, "Restart did not restore explicit Off")
check(
    restarted.detailedLogging && Fixture.booleanRequests.contains { $0.key == "DetailedTelemetry" && $0.value },
    "Restart did not restore detailed logging"
)
let restoredCount = Fixture.requests.count
restarted.restartRestore()
check(Fixture.requests.count == restoredCount, "Equal-value restore repeated a write")
let isolated = HardwareManager()
var other = Fixture.snapshot
other["HardwareProfile"] = "different-firmware"
isolated.receive(other)
isolated.controlsRestoreAttempted = false
isolated.receive(other)
isolated.drain()
check(
    isolated.saved().values.isEmpty && Fixture.requests.count == restoredCount,
    "Preferences crossed firmware identity"
)

// Firmware that only turns the keyboard light on and off says so; other drivers keep three levels.
var onOffLight = Fixture.snapshot
isolated.receive(onOffLight)
check(isolated.keyboardBacklightMaxLevel == 2, "A driver without a highest level lost Low and High")
onOffLight["KeyboardBacklightMaxLevel"] = 1
isolated.receive(onOffLight)
check(isolated.keyboardBacklightMaxLevel == 1, "An on and off light offered two levels")
isolated.drain()

// Nothing is sent for a battery that is still being selected: a refused change would send it to the other one.
let twoBatteries = cases.first { $0["id"] as? String == "thinkpad-t480-beta3-quiet" }!["snapshot"] as! [String: Any]
Fixture.reset(twoBatteries)
let packs = HardwareManager()
packs.receive(twoBatteries)
packs.drain()
packs.selectBattery(packs.batteryIndex == 1 ? 2 : 1)
packs.toggleInhibitCharge()
packs.toggleForceDischarge()
packs.setChargeThreshold("ChargeStopThreshold", percent: 80)
packs.drain()
check(
    Fixture.requests.compactMap { $0["Property"] as? String } == ["BatteryIndex"],
    "A battery setting was sent while the battery changed"
)
packs.toggleInhibitCharge()
packs.drain()
check(Fixture.requests.last?["Property"] as? String == "InhibitCharge", "Battery settings stayed locked")

// BacklightTimeout defers until keyboard wake support is observed, then restores unless overridden.
var timeoutBase = baseline
var timeoutFeatures = (timeoutBase["FeatureStatus"] as? [String: Any]) ?? [:]
timeoutFeatures["BacklightLevel"] = ["Available": true, "Reason": "", "Backend": "ACPI"]
timeoutFeatures["BacklightTimeout"] = ["Available": true, "Reason": "", "Backend": "ACPI"]
timeoutBase["FeatureStatus"] = timeoutFeatures
timeoutBase["BacklightLevel"] = 1
timeoutBase["BacklightTimeout"] = 0
Fixture.reset(timeoutBase)
let saveTimeout = HardwareManager()
saveTimeout.receive(timeoutBase)
saveTimeout.setKeyboardBacklightTimeout(120)
saveTimeout.drain()
check(saveTimeout.saved().values["BacklightTimeout"]?.value == 120, "BacklightTimeout preference was not saved")
var beforeWake = timeoutBase
var preWakeFeatures = (beforeWake["FeatureStatus"] as? [String: Any]) ?? [:]
preWakeFeatures["BacklightTimeout"] = [
    "Available": false,
    "Reason": "Keyboard idle timeout requires a compatible keyboard wake notification",
    "Backend": "ACPI"
]
beforeWake["FeatureStatus"] = preWakeFeatures
beforeWake["BacklightTimeout"] = 0
Fixture.snapshot = beforeWake
Fixture.requests = []
let deferred = HardwareManager()
deferred.receive(beforeWake)
deferred.restartRestore()
check(
    deferred.keyboardBacklightTimeout == 0 && deferred.deferredRestoreControls["BacklightTimeout"]?.value == 120,
    "Unavailable BacklightTimeout was discarded instead of deferred"
)
Fixture.snapshot = timeoutBase
deferred.receive(timeoutBase)
deferred.drain()
check(
    deferred.keyboardBacklightTimeout == 120 && deferred.deferredRestoreControls["BacklightTimeout"] == nil,
    "Deferred BacklightTimeout did not restore after keyboard wake support appeared"
)
Fixture.snapshot = beforeWake
Fixture.requests = []
let overridden = HardwareManager()
overridden.receive(beforeWake)
overridden.restartRestore()
check(
    overridden.deferredRestoreControls["BacklightTimeout"]?.value == 120,
    "Deferred BacklightTimeout missing before override"
)
overridden.setKeyboardBacklightTimeout(30)
overridden.drain()
check(
    overridden.deferredRestoreControls["BacklightTimeout"] == nil,
    "Manual BacklightTimeout change did not cancel deferred restore"
)
Fixture.snapshot = timeoutBase
Fixture.requests = []
overridden.receive(timeoutBase)
overridden.drain()
check(Fixture.requests.isEmpty, "Cancelled deferred BacklightTimeout still wrote after wake")

Fixture.reset(baseline)
let sleepingControls = HardwareManager()
sleepingControls.receive(baseline)
sleepingControls.monitoringSuspended = true
sleepingControls.setKeyboardBacklight(1)
sleepingControls.drain()
check(Fixture.requests.isEmpty && !sleepingControls.isApplying, "Suspended session accepted a firmware command")

// Every known catalog identity is a name lookup, not permission to write.
let catalogURL = HardwareProfiles.directory!.appendingPathComponent("catalogs/models.json")
let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
let machines = catalog["machine_types"] as! [String: String]
let pcis = catalog["pci_subsystems"] as! [String: [String]]

for (code, name) in machines {
    check(
        LaptopIdentity.resolve(strings: [code], pciIDs: [], lenovo: true, profiles: []).name == name,
        "Catalog machine \(code)"
    )
}

for (pci, names) in pcis {
    let identity = LaptopIdentity.resolve(strings: [], pciIDs: [pci], lenovo: true, profiles: [])
    check(
        names.count == 1 ? identity.name == names[0] : identity.candidates == names,
        "Catalog PCI \(pci)"
    )
}

var profileRows: [[String: Any]] = []

for profile in HardwareProfiles.all() {
    for machine in (profile["machine_types"] as? [String]) ?? [] {
        check(
            LaptopIdentity.resolve(strings: [machine], pciIDs: [], lenovo: true).name ==
                machines[machine] ?? (profile["name"] as? String),
            "Profile identity \(profile["id"]!) / \(machine)"
        )
    }

    let properties: NSDictionary = [
        "IOClass": "IdeaVPC",
        "ControlProtocolVersion": 1,
        "HardwareProfile": profile["id"]!
    ]
    let capabilities = HardwareCapabilities(properties, rgbStatus: noRGB, rgbMode: "Factory", sampleIsStale: false)
    check(capabilities.features.values.allSatisfy { !$0.available }, "Profile name enabled unsupported controls")
    profileRows.append([
        "id": profile["id"]!,
        "name": profile["name"]!,
        "kind": profile["kind"]!,
        "controlsRequireRuntimeCapabilities": true,
        "identityDoesNotAuthorizeWrites": "passed",
        "hardware": "not_run"
    ])
}

let result: [String: Any] = [
    "cases": flowRows,
    "catalogMachineTypes": machines.count,
    "catalogPCIIDs": pcis.count,
    "profiles": profileRows,
    "catalogSource": "HardwareProfiles/catalogs/models.json",
    "status": "software_replay_passed",
    "nativeApp": "not_run",
    "hardware": "not_run"
]

if let report = ProcessInfo.processInfo.environment["REYOGA_DEVICE_FLOW_REPORT"] {
    try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(
        to: URL(fileURLWithPath: report),
        options: .atomic
    )
}

print(
    "PASS connected production device flows: \(cases.count) snapshots, \(machines.count) machine IDs, \(pcis.count) PCI IDs, \(HardwareProfiles.all().count) profiles"
)
