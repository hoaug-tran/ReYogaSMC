// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Darwin
import Combine
import IOKit

/// Main-thread coordinator for one device session and its published state.
/// Its hardware queue serializes reads and control transactions; connection generations reject stale results.
public final class HardwareManager: ObservableObject {
    let specialKeys = SpecialKeyStore()
    let keyMapping = FunctionKeyMappingStore()
    private var feedback: (HardwareFeedback) -> Void = { _ in }

    public static let shared = HardwareManager()

    // MARK: - Hardware identity and build metadata

    @Published public private(set) var modelName: String = ""
    @Published public private(set) var smbiosModel: String = ""
    @Published public private(set) var modelSource: String = "SMBIOS"
    @Published public private(set) var modelWarning: String = ""
    /// The driver finished matching but reported nothing that identifies this machine, so settings cannot be saved.
    @Published public private(set) var settingsIdentityUnavailable = false
    /// The exact model is unknown and OpenCore does not publish the firmware product names yet.
    @Published public private(set) var modelNeedsOEMNames = false
    @Published public private(set) var cpuBrand: String = ""
    @Published public private(set) var driverVersion = "Unavailable"
    /// `ReleaseVersion` of the loaded driver, such as `2.2.4-beta.1`; empty when no driver reports one.
    @Published private(set) var driverReleaseVersion = ""
    /// Whether the loaded driver and this app come from the same release; incompatible pairs keep controls off.
    @Published private(set) var driverRelease: DriverRelease.Compatibility = .matched
    @Published public private(set) var profileMatchState = "Unavailable"
    @Published public private(set) var firmwareProfileID = ""
    public var localizedModelName: String {
        ["Lenovo Laptop", "Unknown Laptop"].contains(modelName) ? localizedMessage(modelName) : modelName
    }

    public var appBuild: String {
        let version = ReleaseService.installedVersion() ?? localizedMessage("Unknown")

        // Review renders document the app as released, so they omit the Debug label.
        guard ReYogaConstants.isDebugBuild, !ReYogaConstants.isRendering else {
            return version
        }

        return String(format: localizedMessage("%@ (Debug build)"), version)
    }

    public var appRevision: String {
        (Bundle.main.object(forInfoDictionaryKey: "ReYogaGitRevision") as? String) ??
            localizedMessage("Unknown revision")
    }

    // MARK: - Telemetry freshness

    private var featurePollingSupported = false
    private var thinkFanTelemetrySupported = false
    private var lastThinkFanSampleTime: TimeInterval = 0
    private var lastThinkFanCommandTime: TimeInterval = 0
    private var lastFirmwareRefresh = Date.distantPast
    private var lastLegacyFanRefresh = Date.distantPast

    // MARK: - Published device capabilities

    @Published public private(set) var hasDualFan: Bool = false
    /// The IdeaVPC curve backend drives every fan from one level (firmware fan table backends).
    @Published public private(set) var fanCurveCoversAllFans: Bool = false
    /// Full Speed can be used in the current power profile.
    @Published public private(set) var hasFanFullSpeed: Bool = false
    /// SmartFanMode values in which firmware runs Full Speed; nil when the driver sets no limit.
    @Published public private(set) var fanFullSpeedProfiles: [Int]?
    @Published public private(set) var hasPowerProfiles: Bool = false
    @Published public private(set) var supportsCustomThermalMode: Bool = false
    @Published public private(set) var powerProfilesReady: Bool = false
    @Published public private(set) var powerProfileError = ""
    @Published public private(set) var thinkFanCurveSupported = false
    @Published public private(set) var thinkFanCurveReason = ""
    @Published public private(set) var thinkFanECNeedsHelpers = false
    @Published public private(set) var thinkFanProtocolVersion: Int = 0
    private var cpuSampleTime: TimeInterval = 0
    private var lastMonitoringReadTime: TimeInterval = 0
    @Published public private(set) var hasConservation: Bool = false
    @Published public private(set) var hasRapidCharge: Bool = false
    @Published public private(set) var hasInhibitCharge: Bool = false
    @Published public private(set) var hasForceDischarge: Bool = false
    @Published public private(set) var hasOverDrive: Bool = false
    @Published public private(set) var hasTouchpadLock: Bool = false
    /// The EC table curve's fan ramp: 0 keeps the firmware's, 3 to 5 change fan speed more gradually.
    @Published public private(set) var hasFanCurveRamp = false
    @Published public private(set) var fanCurveRamp = 0
    @Published public private(set) var hasYLogo: Bool = false
    @Published public private(set) var hasPortLighting: Bool = false
    @Published public private(set) var hasSpeakerMuteLED: Bool = false
    @Published public private(set) var syncSpeakerMuteLED: Bool = HardwareSnapshot.isThinkMuteLEDFixupEnabled()
    @Published public private(set) var hasAlwaysOnUSB: Bool = false
    @Published public private(set) var alwaysOnUSBBatteryCap: Bool = false

    // MARK: - Published readings and control state

    @Published public private(set) var fan1RPM: Int = -1
    @Published public private(set) var fan2RPM: Int = -1
    @Published public private(set) var cpuTemp: Double = -1
    @Published public private(set) var gpuTemp: Double = -1
    @Published public private(set) var powerProfile: Int = 0
    @Published public private(set) var alwaysOnUSBState: Int = 0
    @Published public private(set) var isConservationOn: Bool = false
    @Published public private(set) var isRapidChargeOn: Bool = false
    @Published public private(set) var isInhibitChargeOn: Bool = false
    @Published public private(set) var isForceDischargeOn: Bool = false
    @Published public private(set) var isOverDriveOn: Bool = false
    /// Firmware offers the AI Engine sub-mode of Balanced; it can be changed only while Balanced is active.
    @Published public private(set) var hasAIEngine = false
    @Published public private(set) var isAIEngineOn = false
    @Published public private(set) var isTouchpadLocked: Bool = false
    @Published public private(set) var isYLogoOn: Bool = false
    @Published public private(set) var isPortLightingOn: Bool = false
    @Published public private(set) var isFanFullSpeedOn: Bool = false
    @Published public private(set) var providerClass = ""
    @Published public private(set) var acpiECPath = ""
    @Published public private(set) var acpiHKEYPath = ""
    @Published public private(set) var acpiAnalysisBusy = false
    @Published public private(set) var acpiAnalysisStatus = ""
    @Published public private(set) var acpiAnalysisStartedAt: Date?
    @Published public private(set) var acpiAnalysisSupported = false
    @Published public private(set) var isFnLocked = false
    @Published public private(set) var keyboardBacklight = -1
    /// 1 when firmware only turns the keyboard light on and off; its level then stays above 0 while lit.
    @Published public private(set) var keyboardBacklightMaxLevel = 2
    @Published public private(set) var keyboardBacklightTimeout = -1
    @Published public private(set) var chargeStartThreshold = -1
    @Published public private(set) var chargeStopThreshold = -1
    @Published public private(set) var batteryIndex = 1
    @Published public private(set) var batteryIndividualAddressing = false
    @Published public private(set) var isConnected: Bool = false
    public enum DriverState: Equatable {
        case checking
        case ready
        case missing
        case unavailable
    }

    @Published public private(set) var driverState: DriverState = .checking
    @Published public private(set) var driverMessage = "Checking the hardware driver…"
    private var cpuUsesSMC = false
    private var gpuUsesSMC = false
    @Published public private(set) var cpuTemperatureSource = "Firmware CPU sensor"
    @Published private(set) var additionalTemperatures: [SMCTemperatureReader.AdditionalReading] = []
    @Published public private(set) var cpuTemperatureReason = "Waiting for sensors"
    @Published public private(set) var gpuTemperatureSource = "No GPU temperature source"
    @Published public private(set) var gpuTemperatureReason = "Waiting for sensors"
    @Published public private(set) var cpuPowerModified = false
    @Published public private(set) var fanLabels = ["Fan 1", "Fan 2"]

    // MARK: - Owned hardware services

    private let smcTemperatures = SMCTemperatureReader()
    private let acpiAnalysis = HardwareACPIAnalysis()
    let exportActivity = ExportActivity()
    var sensorSampleAge: TimeInterval? {
        lastMonitoringReadTime > 0 ? max(0, ProcessInfo.processInfo.systemUptime - lastMonitoringReadTime) : nil
    }

    @Published private(set) var fanHelper: ThinkFanHelper?
    @Published private(set) var fanHelper2: ThinkFanHelper?
    @Published private(set) var thinkFanAuthorizationBusy = false
    @Published private(set) var thinkFanAuthorizationError = ""
    @Published private(set) var firmwareEventsUnavailable = false

    private var requestThinkFanAuthorization: () -> Void = {}
    private var refreshThinkMuteLEDFixup: () -> Void = {}

    private var isControlsWindowVisible: () -> Bool = { false }
    private var closeDriverConnection: () -> Void = {}

    // MARK: - Connection lifetime and pending operations

    private var connectionGeneration: UInt64 = 0
    var connectionIdentity: UInt64 {
        connectionGeneration
    }

    private(set) var isShuttingDown = false
    private var restoreOrigin = "startup"
    /// Set once the saved AI Engine choice was checked for the current stay in Balanced; cleared
    /// when another profile runs, so the next entry into Balanced checks it again.
    private var aiEngineCheckedInBalanced = false
    private let cpuLimitGuard = CPULimitGuard.current()
    /// Firmware loads its own limits shortly after a power profile starts, so kept limits wait this long, in seconds.
    private static let cpuLimitSettleTime: TimeInterval = 2
    /// A failed read can recover, so a kept limit without a range is given up only after this long, in seconds.
    private static let cpuLimitMissingTime: TimeInterval = 30
    /// Uptime at which the running power profile started or this connection first saw it.
    private var powerProfileStarted: TimeInterval = 0
    /// Set once the kept CPU limits were checked for the current stay in a power profile.
    private var cpuLimitsChecked = false
    private var lastControlSnapshot: NSDictionary = [:]
    public internal(set) var service: io_service_t = 0 {
        didSet {
            controlCancellation.cancel()
            controlCancellation = OperationCancellation()

            if isShuttingDown {
                connectionGeneration &+= 1
                isConnected = false

                return
            }

            restoreOrigin = "startup"
            lastControlSnapshot = [:]
            loggedSnapshot = nil
            fanHelper?.stopCurve(reason: .driverConnectionChanged)
            fanHelper2?.stopCurve(reason: .driverConnectionChanged)
            thinkFanCurveSupported = false
            cpuSampleTime = 0
            lastMonitoringReadTime = 0
            thinkFanCurveReason = ""
            thinkFanECNeedsHelpers = false
            powerProfileError = ""
            acpiAnalysisSupported = false
            acpiAnalysis.connectionChanged()
            connectionGeneration &+= 1
            queuedControls.removeAll()
            restoringControls.removeAll()
            deferredRestoreControls.removeAll()
            thinkFanTelemetrySupported = false
            lastThinkFanSampleTime = 0
            lastThinkFanCommandTime = 0
            lastLegacyFanRefresh = .distantPast
            refreshInFlight = false
            isApplying = false
            applyingControl = nil
            pendingControlTargets.removeAll()
            isConnected = service != 0

            if isConnected {
                detectHardwareInfo()
                refreshAll()
                startMonitoring()
            } else {
                stopMonitoring()
                queuedControls.removeAll()
                pendingFanChecks.removeAll()
                lastSampleSequence = -1
                lastSampleDate = .distantPast
                powerProfile = 0
                adapterFullPower = nil
                powerRanges = [:]
                cpuPowerModified = false
                isConservationOn = false
                isRapidChargeOn = false
                isInhibitChargeOn = false
                isForceDischargeOn = false
                isOverDriveOn = false
                isAIEngineOn = false
                isTouchpadLocked = false
                fanCurveRamp = 0
                isFnLocked = false
                keyboardBacklight = -1
                keyboardBacklightMaxLevel = 2
                keyboardBacklightTimeout = -1
                chargeStartThreshold = -1
                chargeStopThreshold = -1
                batteryIndex = 1
                batteryIndividualAddressing = false
                manualFanMode = false
                fan1TargetRPM = -1
                fan2TargetRPM = -1
                fan1MinRPM = 0
                fan2MinRPM = 0
                fan1MaxRPM = 0
                fan2MaxRPM = 0
                fanStepsRPM = [0, 0]
                cpuLimitValues = [:]
                keepsCPULimits = false
                cpuLimitsStopped = false
                cpuLimitsChecked = false
                alwaysOnUSBState = 0
                hotkeyProfileID = ""
                fan1RPM = -1
                fan2RPM = -1
                cpuTemp = -1
                gpuTemp = -1
                hotkeyManager.disconnect()
                batteryDetails = []
                liveBattery = nil
                featureStatus = [:]
                providerClass = ""
                acpiECPath = ""
                acpiHKEYPath = ""
                driverVersion = "Unavailable"
                driverReleaseVersion = ""
                driverRelease = .matched
                profileMatchState = "Unavailable"
                firmwareProfileID = ""
                featurePollingSupported = false
                lastFirmwareRefresh = .distantPast
                lastLegacyFanRefresh = .distantPast
                thinkFanProtocolVersion = 0
                fanLabels = ["Fan 1", "Fan 2"]
                hasDualFan = false
                fanCurveCoversAllFans = false
                hasPowerProfiles = false
                supportsCustomThermalMode = false
                powerProfilesReady = false
                hasConservation = false
                hasRapidCharge = false
                hasInhibitCharge = false
                hasForceDischarge = false
                hasOverDrive = false
                hasAIEngine = false
                hasTouchpadLock = false
                hasFanCurveRamp = false
                hasYLogo = false
                hasPortLighting = false
                hasSpeakerMuteLED = false
                hasAlwaysOnUSB = false
                alwaysOnUSBBatteryCap = false
                hasFanFullSpeed = false
                fanFullSpeedProfiles = nil
                isFanFullSpeedOn = false
                preferenceIdentity = ""
                settingsIdentityUnavailable = false
                profileMatchPending = false
                choicesBeforeIdentity.removeAll()
                modelName = detectedIdentity.name
                modelSource = detectedIdentity.source
                modelWarning = ""
                telemetryStatus = "Driver unavailable"
                startMonitoring()
                initialized = false
                controlsRestoreAttempted = false
                aiEngineCheckedInBalanced = false
                restoredPreferenceIdentity = nil
                restoringControls.removeAll()
            }
        }
    }

    static let appRelease = ReleaseService.installedVersion() ?? ""
    private var timer: Timer?
    private var curveActivity: NSObjectProtocol?

    /// Last registry written to the detailed log; nil makes the next entry complete.
    private var loggedSnapshot: NSDictionary?
    private var detectedIdentity = LaptopIdentity(name: "Unknown Laptop", source: "Hardware identity")

    // MARK: - Hardware queue and restore state

    private let hardwareQueue = DispatchQueue(label: "org.reyogasmc.hardware", qos: .utility)
    private var controlCancellation = OperationCancellation()
    private var refreshInFlight = false
    private var monitoringSuspended = false
    private var sleepGeneration: UInt64 = 0
    private var lastBackgroundRefresh = Date.distantPast
    private var lastSampleSequence: Int = -1
    private var lastSampleDate = Date.distantPast
    private var initialized = false
    private var preferenceIdentity = ""
    private var controlsRestoreAttempted = false
    private var restoredPreferenceIdentity: String? = nil
    private var restoringControls: [(String, SavedControlValue)] = []
    private var deferredRestoreControls: [String: SavedControlValue] = [:]
    /// Choices made while the driver still matches a profile, saved in order once the identity is known.
    private var choicesBeforeIdentity: [(String, SavedControlValue)] = []
    private var profileMatchPending = false
    private var pendingFanChecks: [Int: (target: Int, deadline: Date)] = [:]
    @Published public private(set) var isApplying = false
    @Published public private(set) var applyingControl: String?
    /// Targets the user requested that the driver has not answered yet, by control key. Controls
    /// show them at once, so a choice does not jump back while it applies, and requests made
    /// meanwhile wait in `queuedControls` instead of disabling other controls.
    @Published public private(set) var pendingControlTargets: [String: Int] = [:]
    private struct QueuedControl {
        let key: String
        let target: Int
        let boolean: Bool
        let title: String
        let restoring: Bool
        let profile: Int?
    }

    private var queuedControls: [QueuedControl] = []
    @Published public private(set) var telemetryStatus = "Waiting for driver"
    @Published public private(set) var batterySummary = ""
    @Published public private(set) var liveBattery: LiveBatterySnapshot?
    /// Whether firmware reports a full-power adapter; nil where firmware does not report adapter power.
    @Published public private(set) var adapterFullPower: Bool?
    /// Profiles applied when the adapter is connected or removed, saved per device; nil leaves the profile.
    @Published public private(set) var profileOnAdapter: Int?
    @Published public private(set) var profileOnBattery: Int?
    /// Last known power source, compared on each battery sample to act only on a change.
    private var lastOnBattery: Bool?
    @Published public private(set) var batteryDetails: [BatteryDetail] = []
    @Published public private(set) var featureStatus: [String: HardwareFeatureStatus] = [:]
    /// Current CPU limits by driver property, in watts, or degrees Celsius for the temperature limit.
    @Published public private(set) var cpuLimitValues: [String: Int] = [:]
    @Published public private(set) var powerRanges: [String: [String: Int]] = [:]
    /// Whether edited CPU limits are applied again when their power profile runs, saved per device.
    @Published public private(set) var keepsCPULimits = false
    /// Whether an unexpected end of the last session turned `keepsCPULimits` off.
    @Published public private(set) var cpuLimitsStopped = false
    @Published public private(set) var manualFanMode = false
    @Published public private(set) var fan1TargetRPM = -1
    @Published public private(set) var fan2TargetRPM = -1
    @Published public private(set) var fanStepsRPM = [0, 0]
    @Published public private(set) var fan1MinRPM = 0
    @Published public private(set) var fan2MinRPM = 0
    @Published public private(set) var fan1MaxRPM = 0
    @Published public private(set) var fan2MaxRPM = 0

    // MARK: - Lighting and input services

    private lazy var lighting = HardwareLightingManager(
        queue: hardwareQueue,
        feedback: { [weak self] in self?.feedback($0) }
    )
    private var subscriptions = Set<AnyCancellable>()
    private lazy var hotkeyManager = HardwareHotkeyManager(mapping: keyMapping)
    @Published public private(set) var rgbStatus = HardwareFeatureStatus(
        available: false,
        reason: "RGB discovery pending",
        backend: "USB HID"
    )
    @Published public private(set) var hasRGBHardware = false
    @Published public private(set) var rgbApplying = false
    @Published public private(set) var rgbMode = "Factory"
    @Published public private(set) var hasAccessibilityPermission = false
    @Published public private(set) var hasInputMonitoringPermission = false
    @Published public private(set) var hotkeyProfileID = ""
    @Published public private(set) var detailedLogging = UserDefaults.standard
        .object(forKey: "DetailedLogging") as? Bool ?? ReYogaConstants.isDebugBuild

    // MARK: - Initialization

    public init() {
        acpiAnalysis.$busy.sink { [weak self] in self?.acpiAnalysisBusy = $0 }.store(in: &subscriptions)
        acpiAnalysis.$status.sink { [weak self] in self?.acpiAnalysisStatus = $0 }.store(in: &subscriptions)
        acpiAnalysis.$startedAt.sink { [weak self] in self?.acpiAnalysisStartedAt = $0 }.store(in: &subscriptions)
        detectHardwareInfo()

        if !ReYogaConstants.isRendering && !ReYogaConstants.isCheckingDriver {
            startMonitoring()
        }

        hotkeyManager.$hasAccessibilityPermission.removeDuplicates()
            .sink { [weak self] in self?.hasAccessibilityPermission = $0 }.store(in: &subscriptions)
        hotkeyManager.$hasInputMonitoringPermission.removeDuplicates().sink { [weak self] granted in
            guard let self = self else {
                return
            }

            let gained = granted && !self.hasInputMonitoringPermission
            self.hasInputMonitoringPermission = granted

            // USB RGB discovery needs Input Monitoring; retry once it is granted instead of waiting for a relaunch.
            if gained, self.providerClass != "ThinkVPC", !ReYogaConstants.isRendering,
               !ReYogaConstants.isCheckingDriver {
                self.retryRGBDiscovery()
            }
        }
        .store(in: &subscriptions)

        guard !ReYogaConstants.isRendering, !ReYogaConstants.isCheckingDriver else {
            return
        }

        lighting.$rgbStatus.sink { [weak self] in self?.rgbStatus = $0 }.store(in: &subscriptions)
        lighting.$rgbApplying.sink { [weak self] in self?.rgbApplying = $0 }.store(in: &subscriptions)
        lighting.$rgbMode.sink { [weak self] in self?.rgbMode = $0 }.store(in: &subscriptions)
        lighting.$logoState.compactMap { $0 }.sink { [weak self] in self?.isYLogoOn = $0 }.store(in: &subscriptions)
        lighting.detect { [weak self] profile in self?.acceptRGBDiscovery(profile) }
    }

    // MARK: - Composition

    func configureFeedback(_ handler: @escaping (HardwareFeedback) -> Void) {
        feedback = handler
    }

    func configureThinkFanAuthorization(_ action: @escaping () -> Void) {
        requestThinkFanAuthorization = action
    }

    func configureThinkMuteLEDFixup(_ action: @escaping () -> Void) {
        refreshThinkMuteLEDFixup = action
    }

    func installFanHelpers(_ main: ThinkFanHelper?, secondary: ThinkFanHelper?) {
        fanHelper = main
        fanHelper2 = secondary
    }

    func configureApplicationActions(
        isControlsWindowVisible: @escaping () -> Bool,
        closeDriverConnection: @escaping () -> Void
    ) {
        self.isControlsWindowVisible = isControlsWindowVisible
        self.closeDriverConnection = closeDriverConnection
    }

    // MARK: - Connection and authorization

    public func setDriverState(_ state: DriverState, message: String) {
        driverState = state
        driverMessage = message
        ReYogaDiagnostics.shared.record("driver_state", ["state": String(describing: state), "message": message])
    }

    func setFirmwareEventsUnavailable(_ unavailable: Bool) {
        firmwareEventsUnavailable = unavailable
    }

    public func setSyncSpeakerMuteLED(_ enabled: Bool) {
        syncSpeakerMuteLED = enabled
        ReYogaConstants.userDefaults.set(enabled, forKey: "ThinkMuteLEDFixup")
        refreshThinkMuteLEDFixup()
    }

    func authorizeThinkFanControls() {
        requestThinkFanAuthorization()
    }

    func setThinkFanAuthorization(busy: Bool, error: String = "") {
        thinkFanAuthorizationBusy = busy
        thinkFanAuthorizationError = error
    }

    // MARK: - Hardware identity

    private func systemString(_ key: String) -> String {
        var size: size_t = 0

        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0, size <= 4096 else {
            return ""
        }

        var data = [CChar](repeating: 0, count: size + 1)

        guard sysctlbyname(key, &data, &size, nil, 0) == 0 else {
            return ""
        }

        return String(cString: data).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func detectHardwareInfo() {
        cpuBrand = systemString("machdep.cpu.brand_string")
        smbiosModel = ""
        let platform = IOServiceGetMatchingService(kIOMasterPortDefault, IOServiceMatching("IOPlatformExpertDevice"))

        if platform != 0 {
            defer { IOObjectRelease(platform) }

            for key in ["product-name", "model"] {
                let value = IORegistryEntryCreateCFProperty(platform, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()

                if let name = LaptopIdentity.text(value)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    smbiosModel = name
                    break
                }
            }
        }

        if smbiosModel.isEmpty {
            smbiosModel = systemString("hw.model")
        }

        detectedIdentity = LaptopIdentity.read()
        modelName = detectedIdentity.name
        modelSource = detectedIdentity.source
        modelWarning = ""
        modelNeedsOEMNames = detectedIdentity.isApproximate && !detectedIdentity.oemNamesPublished &&
            detectedIdentity.name != "Unknown Laptop"
    }
}

// MARK: - Telemetry

extension HardwareManager {
    public func startMonitoring() {
        guard !isShuttingDown else {
            return
        }

        stopMonitoring()
        let poll = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else {
                return
            }

            if self.thinkFanTelemetrySupported, self.lastThinkFanSampleTime > 0,
               ProcessInfo.processInfo.systemUptime - self.lastThinkFanSampleTime > ThinkFanSnapshot.maximumAge {
                self.publishThinkFans(ThinkFanReading(nil), ThinkFanReading(nil))
            }

            self.fanHelper?.checkCurveFreshness()
            self.fanHelper2?.checkCurveFreshness()
            // A curve waiting to resume needs a fresh sample before its timeout, even from a login launch.
            let curveActive = [self.fanHelper, self.fanHelper2]
                .contains { $0?.curveEnabled == true || $0?.pendingCurveResume == true }
            self.holdCurveActivity(curveActive)
            let visible = self.isControlsWindowVisible()

            if curveActive || visible || !self.pendingFanChecks.isEmpty || Date()
                .timeIntervalSince(self.lastBackgroundRefresh) >= 2 {
                self.lastBackgroundRefresh = Date()
                self.refreshSnapshot(full: false)
            }
        }

        poll.tolerance = 0.05
        RunLoop.main.add(poll, forMode: .common)
        timer = poll
    }

    public func stopMonitoring() {
        fanHelper?.stopCurve(reason: .monitoringStopped)
        fanHelper2?.stopCurve(reason: .monitoringStopped)
        holdCurveActivity(false)
        timer?.invalidate()
        timer = nil
    }

    /// A fan curve is a software control loop. With the window hidden, App Nap may stretch the poll timer past
    /// the temperature-freshness limit (`ThinkFanCurvePolicy.temperatureTimeout`) and stop the curve. The activity still allows idle system sleep, and
    /// `prepareForSystemSleep` stops curves and releases it through `stopMonitoring`.
    private func holdCurveActivity(_ active: Bool) {
        if active, curveActivity == nil {
            curveActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Fan curve control"
            )
        } else if !active, let activity = curveActivity {
            ProcessInfo.processInfo.endActivity(activity)
            curveActivity = nil
        }
    }

    public func refreshAll() {
        refreshSnapshot(full: true)
    }

    public func refreshMetrics() {
        refreshSnapshot(full: false)
    }

    private func refreshSnapshot(full: Bool) {
        guard !isShuttingDown, !monitoringSuspended else {
            return
        }

        guard !refreshInFlight else {
            return
        }

        if service == 0 {
            refreshIndependentSensors()

            return
        }

        refreshInFlight = true
        let handle = service
        let generation = connectionGeneration
        let sleep = sleepGeneration
        IOObjectRetain(handle)
        let refreshFirmware = full ||
            ((providerClass == "ThinkVPC" || !featurePollingSupported) &&
                Date().timeIntervalSince(lastFirmwareRefresh) >= 2)

        if refreshFirmware {
            lastFirmwareRefresh = Date()
        }

        let refreshThinkFans = ["ThinkVPC", "IdeaVPC"].contains(providerClass) && thinkFanTelemetrySupported
        let curveActive = fanHelper?.curveEnabled == true || fanHelper2?.curveEnabled == true
        let refreshLegacyThinkFans = ["ThinkVPC", "IdeaVPC"].contains(providerClass) &&
            !thinkFanTelemetrySupported &&
            (full || curveActive || Date().timeIntervalSince(lastLegacyFanRefresh) >= 2)

        if refreshLegacyThinkFans {
            lastLegacyFanRefresh = Date()
        }

        let legacyFans = refreshLegacyThinkFans ? [fanHelper, fanHelper2].compactMap { $0 }
            .map { ($0, $0.pollGeneration) } : []
        let readStorage = isControlsWindowVisible()
        hardwareQueue.async {
            if refreshFirmware {
                _ = sendBoolean("Update", true, handle)
            } else if refreshThinkFans {
                _ = sendBoolean("UpdateFans", true, handle)
            }

            let snapshot = getProperties(handle)
            let battery = LiveBatterySnapshot.read()
            let smcCPU = self.smcTemperatures.cpuTemperature()
            let smcGPU = self.smcTemperatures.gpuTemperature()
            let additional = self.smcTemperatures
                .additionalTemperatures() + (readStorage ? self.smcTemperatures.storageTemperatures() : [])
            let cpuReason = self.smcTemperatures.cpuReason
            let smcReason = self.smcTemperatures.reason
            let sampledAt = ProcessInfo.processInfo.systemUptime
            let firmwareSampleTime = (snapshot?["SensorSampleTimeMS"] as? NSNumber)?.doubleValue ?? 0
            let firmwareSampleSeconds = firmwareSampleTime / 1000
            let cpuSampleTime = smcCPU != nil ? sampledAt :
                (firmwareSampleSeconds
                    .isFinite && firmwareSampleSeconds > 0 && firmwareSampleSeconds <= sampledAt ?
                    firmwareSampleSeconds :
                    0)
            IOObjectRelease(handle)
            let polls = legacyFans.map { fan, _ -> (Int32, Int, [UInt8])? in
                guard let snapshot = snapshot else {
                    return nil
                }

                if refreshLegacyThinkFans,
                   snapshot["ThinkFanTelemetry"] == nil || snapshot["ThinkFanTelemetryVersion"] as? Int != 1 {
                    return fan.readPoll()
                }

                return nil
            }

            DispatchQueue.main.async {
                guard !self.isShuttingDown, sleep == self.sleepGeneration, generation == self.connectionGeneration,
                      handle == self.service else {
                    return
                }

                self.refreshInFlight = false
                self.lastMonitoringReadTime = sampledAt
                self.publish(\.additionalTemperatures, additional)

                if let snapshot = snapshot {
                    // Observe a firmware fallback to Auto before the next curve decision.
                    for ((fan, epoch), result) in zip(legacyFans, polls) {
                        if let result = result, fan === (fan.main ? self.fanHelper : self.fanHelper2) {
                            fan.acceptPoll(result, generation: epoch)
                        }
                    }

                    self.acceptBatterySnapshot(snapshot, live: battery)
                    self.cpuUsesSMC = smcCPU != nil
                    self.gpuUsesSMC = smcGPU != nil
                    self.publish(
                        \.cpuTemp,
                        smcCPU.map { $0.celsius } ?? HardwareSnapshot.temperature(snapshot["CPUTemp"])
                    )
                    self.publish(
                        \.cpuTemperatureSource,
                        smcCPU?.source ?? ((snapshot["SensorSources"] as? [
                            String: String
                        ])?["CPUTemp"]) ?? "Firmware CPU sensor"
                    )
                    self.publish(\.cpuTemperatureReason, cpuReason)

                    if let reading = smcGPU {
                        self.publish(\.gpuTemp, reading.celsius)
                        self.publish(\.gpuTemperatureSource, reading.source)
                    }

                    if smcGPU == nil {
                        self.publish(\.gpuTemp, HardwareSnapshot.temperature(snapshot["GPUTemp"]))
                        self.publish(
                            \.gpuTemperatureSource,
                            self
                                .gpuTemp > 0 ? ((snapshot["SensorSources"] as? [String: String])?["GPUTemp"]) ??
                                "Firmware GPU sensor" : "No GPU temperature source"
                        )
                    }

                    self.publish(\.gpuTemperatureReason, smcReason)

                    if self.detailedLogging {
                        // Repeating the full registry every poll would rotate older events out within minutes.
                        ReYogaDiagnostics.shared.record("driver_snapshot", [
                            "complete": self.loggedSnapshot == nil,
                            "registry": DiagnosticSnapshot.changes(from: self.loggedSnapshot, to: snapshot),
                            "cpuSensorReason": cpuReason,
                            "gpuSensorReason": smcReason,
                            "cpuC": self.cpuTemp,
                            "gpuC": self.gpuTemp,
                            "cpuSource": self.cpuTemperatureSource
                        ])
                        self.loggedSnapshot = snapshot
                    }

                    self.cpuSampleTime = cpuSampleTime
                    self.accept(snapshot)

                    let thermalFresh = self.curveTemperatureFresh

                    for (index, fan) in [self.fanHelper, self.fanHelper2].enumerated() {
                        guard let fan = fan else {
                            continue
                        }

                        if !self.preferenceIdentity.isEmpty {
                            fan
                                .loadCurve(
                                    key: SavedHardwareSettings
                                        .storageKey(self.preferenceIdentity) + ".ThinkFanCurve.\(index)"
                                )
                        }

                        // The driver's points come first, so a profile switch places levels on the new table.
                        // It names the selected profile, whose table is that of Balanced while firmware runs it so.
                        let runningProfile = self.runningPowerProfile
                        var firmwareCurve = ThinkFanFirmwareCurve(snapshot)

                        if firmwareCurve.profile == self.powerProfile {
                            firmwareCurve.profile = runningProfile
                        }

                        fan.acceptFirmwareCurve(firmwareCurve)

                        // A switch restarts a running curve, so it waits for a temperature the curve may use.
                        if !self.preferenceIdentity.isEmpty && thermalFresh &&
                            PowerProfileID.hasOwnFanCurve(runningProfile) {
                            fan.switchPowerProfile(
                                runningProfile,
                                temperature: self.cpuTemp,
                                supported: self.thinkFanCurveSupported
                            )
                        }

                        if fan.curveRecoveryPending {
                            fan.recoverAutomaticForWake()
                        }

                        // A resume request that has expired must not start when a sample arrives late.
                        fan.checkResumeTimeout()

                        if thermalFresh {
                            if fan.pendingCurveResume {
                                if fan.enable && !fan.curveRecoveryPending {
                                    self.startThinkFanCurve(fan, points: fan.appliedCurve, resuming: true)
                                }
                            } else {
                                fan.updateCurve(temperature: self.cpuTemp)
                            }
                        } else {
                            fan.stopCurve(reason: .capabilityOrTemperatureLost)
                        }
                    }
                } else {
                    self.service = 0
                    self.setDriverState(
                        .unavailable,
                        message: "The hardware driver stopped responding. Retry the connection or check the driver log."
                    )
                    self.closeDriverConnection()
                    self.telemetryStatus = "Driver unavailable"
                    self.featureStatus = [:]
                    ReYogaDiagnostics.shared.record("snapshot_failed", ["reason": "IORegistry read failed"])
                }
            }
        }
    }

    private func refreshIndependentSensors() {
        guard !isShuttingDown, !monitoringSuspended else {
            return
        }

        refreshInFlight = true
        let generation = connectionGeneration
        let sleep = sleepGeneration
        let readStorage = isControlsWindowVisible()
        hardwareQueue.async {
            let battery = LiveBatterySnapshot.read()
            let cpu = self.smcTemperatures.cpuTemperature()
            let gpu = self.smcTemperatures.gpuTemperature()
            let additional = self.smcTemperatures
                .additionalTemperatures() + (readStorage ? self.smcTemperatures.storageTemperatures() : [])
            let cpuReason = self.smcTemperatures.cpuReason
            let gpuReason = self.smcTemperatures.reason
            let sampledAt = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                guard !self.isShuttingDown, sleep == self.sleepGeneration, generation == self.connectionGeneration,
                      self.service == 0 else {
                    return
                }

                self.refreshInFlight = false
                self.lastMonitoringReadTime = sampledAt
                self.publish(\.additionalTemperatures, additional)
                self.publish(\.liveBattery, battery)
                self.publish(\.batterySummary, battery?.summary ?? "")
                self.publish(\.cpuTemp, cpu.map { $0.celsius } ?? -1)
                self.publish(\.gpuTemp, gpu.map { $0.celsius } ?? -1)
                self.publish(\.cpuTemperatureSource, cpu?.source ?? "No CPU temperature source")
                self.publish(\.gpuTemperatureSource, gpu?.source ?? "No GPU temperature source")
                self.publish(\.cpuTemperatureReason, cpuReason)
                self.publish(\.gpuTemperatureReason, gpuReason)
            }
        }
    }

    private func acceptBatterySnapshot(_ snapshot: NSDictionary, live: LiveBatterySnapshot?) {
        let batteryStatus = live?.summary ?? ""

        if self.batterySummary != batteryStatus {
            self.publish(\.batterySummary, batteryStatus)
            ReYogaDiagnostics.shared.record("battery_status", ["state": batteryStatus])
        }

        var details: [BatteryDetail] = []

        if let first = snapshot["Battery 0"] as? [String: Any] {
            let detail = BatteryDetail(index: 0, properties: first)

            if detail.present {
                details.append(detail)
            }
        }

        if let second = snapshot["Battery 1"] as? [String: Any] {
            let detail = BatteryDetail(index: 1, properties: second)

            if detail.present {
                details.append(detail)
            }
        }

        self.publish(\.batteryDetails, details)
        self.publish(\.liveBattery, live)
        followPowerSource(onBattery: live?.externalPower.map { !$0 })
    }

    /// Selects the profile saved for the new power source once the adapter is connected or removed.
    private func followPowerSource(onBattery: Bool?) {
        // Until the saved settings are loaded for this connection, a change is left for a later
        // sample, so the restore that follows cannot undo it.
        guard restoredPreferenceIdentity != nil else {
            return
        }

        let target = PowerProfileID.profile(
            afterSourceChangeFrom: lastOnBattery,
            to: onBattery,
            onAdapter: profileOnAdapter,
            onBatteryProfile: profileOnBattery
        )

        // A change that arrives while profiles cannot be selected, as while telemetry recovers, stays
        // pending for a later sample instead of being consumed.
        if target != nil && !(hasPowerProfiles && powerProfilesReady) {
            return
        }

        if onBattery != nil {
            lastOnBattery = onBattery
        }

        guard let target = target, target != powerProfile else {
            return
        }

        ReYogaDiagnostics.shared.record(
            "power_source_profile",
            ["onBattery": onBattery == true, "profile": target]
        )

        // A restore in progress keeps its queue; the profile it restores becomes the target.
        guard restoringControls.isEmpty else {
            if isProfileAvailable(target) {
                restoringControls.removeAll { $0.0 == "SmartFanMode" }
                restoringControls.insert(("SmartFanMode", SavedControlValue(value: target, boolean: false)), at: 0)
            }

            return
        }

        setPowerProfile(target)
    }

    private func publish<Value: Equatable>(_ path: ReferenceWritableKeyPath<HardwareManager, Value>, _ value: Value) {
        if self[keyPath: path] != value {
            self[keyPath: path] = value
        }
    }

    private func acceptHardwareIdentity(_ props: NSDictionary, matchState: String) {
        let firmwareIdentity = props["FirmwareIdentityConflict"] as? Bool == true ? detectedIdentity :
            LaptopIdentity.resolve(
                strings: [(props["FirmwareMachineType"] as? String) ?? ""],
                pciIDs: [],
                lenovo: ["IdeaVPC", "ThinkVPC", "ReYogaVPC"]
                    .contains((props["IOClass"] as? String) ?? ""),
                cpuBrand: cpuBrand
            )
        let displayIdentity = firmwareIdentity.name != "Lenovo Laptop" && firmwareIdentity
            .name != "Unknown Laptop" ? firmwareIdentity : detectedIdentity

        if let driverModelName = props["HardwareProfileName"] as? String, !driverModelName.isEmpty,
           ["exact", "identity_matched", "pci_matched"].contains(matchState) {
            // One reviewed profile can cover several models; the machine type or mainboard ID names the exact one.
            var exactName = driverModelName

            if firmwareIdentity.source == "Machine type" {
                exactName = firmwareIdentity.name
            } else if matchState == "pci_matched", detectedIdentity.source == "PCI subsystem ID" {
                exactName = detectedIdentity.name
            }

            publish(\.modelName, exactName)
            publish(\.modelSource, matchState == "pci_matched" ? "PCI subsystem ID" : "Lenovo firmware identity")
            publish(\.modelWarning, "")
            publish(\.modelNeedsOEMNames, false)
        } else {
            let lenovo = ["IdeaVPC", "ThinkVPC", "ReYogaVPC"].contains((props["IOClass"] as? String) ?? "")
            let isThinkPad = props["IOClass"] as? String == "ThinkVPC"
            let fallbackName = isThinkPad ? "ThinkPad" : "Lenovo Laptop"
            let name = (displayIdentity
                .name == "Unknown Laptop" || (displayIdentity.name == "Lenovo Laptop" && isThinkPad)) && lenovo ?
                fallbackName : displayIdentity.name
            publish(\.modelName, name)
            publish(\.modelSource, displayIdentity.source)
            publish(
                \.modelNeedsOEMNames,
                displayIdentity.isApproximate && !detectedIdentity.oemNamesPublished && name != "Unknown Laptop"
            )
            let reason = (props["ProfileMatchReason"] as? String) ?? "Not reported"
            publish(\.modelWarning, ["conflict", "ambiguous"].contains(matchState) ? localizedMessage(reason) : "")
        }
    }

    private func acceptFanAndThermalSnapshot(_ props: NSDictionary, stale: Bool) {
        func number(_ key: String) -> Int {
            (props[key] as? Int) ?? -1
        }

        let declaredDualFan = ["ThinkVPC", "IdeaVPC"].contains(providerClass) ? props["Dual fan"] as? Bool : nil
        let dualFan = declaredDualFan ?? (number("Fan number") >= 0 ?
            number("Fan number") >= 2 : HardwareSnapshot.fanRPM(props["Fan2RPM"]) >= 0)
        publish(\.hasDualFan, dualFan)
        // One level drives both IdeaVPC fans, unless WMI Other Mode has no target for fan 2. Drivers up to 2.2.3
        // report "Dual fan" there and set only the fan they are asked for.
        publish(
            \.fanCurveCoversAllFans,
            providerClass == "IdeaVPC" && dualFan && declaredDualFan != true &&
                ThinkFanCurvePolicy.hasCustomFanCurveCapability(props) &&
                (ThinkFanCurvePolicy.customFanCurveBackend(props) != ThinkFanCurvePolicy.otherModeTargetBackend ||
                    props["Fan2TargetRPM"] != nil)
        )

        if thinkFanTelemetrySupported {
            acceptThinkFanSnapshot(props["ThinkFanTelemetry"] as? [String: Any])
        } else {
            publish(\.fan1RPM, HardwareSnapshot.fanRPM(props["Fan1RPM"]))
            publish(\.fan2RPM, HardwareSnapshot.fanRPM(props["Fan2RPM"]))
        }

        if !cpuUsesSMC {
            publish(\.cpuTemp, HardwareSnapshot.temperature(props["CPUTemp"]))
        }

        if !gpuUsesSMC {
            publish(\.gpuTemp, HardwareSnapshot.temperature(props["GPUTemp"]))
            publish(
                \.gpuTemperatureSource,
                number("GPUTemp") > 0 ? ((props["SensorSources"] as? [String: String])?["GPUTemp"]) ??
                    "Firmware GPU sensor" : "No GPU temperature source"
            )
        }

        for (fan, check) in pendingFanChecks {
            // Auto, a level or a curve that replaced the target ends its check.
            guard HardwareSnapshot.fanRPM(props[fan == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM"]) == check.target else {
                pendingFanChecks.removeValue(forKey: fan)
                continue
            }

            let rpm = stale ? -1 : fan == 0 ? fan1RPM : fan2RPM

            if rpm >= Int(Double(check.target) * 0.9) {
                pendingFanChecks.removeValue(forKey: fan)
                ReYogaDiagnostics.shared.record(
                    "fan_minimum_measured",
                    ["fan": fan, "target": check.target, "actualRPM": rpm]
                )
            } else if Date() >= check.deadline {
                pendingFanChecks.removeValue(forKey: fan)
                let label = fanLabels.indices.contains(fan) ? fanLabels[fan] : localizedMessage(
                    "Fan %@",
                    String(describing: fan + 1)
                )
                ReYogaDiagnostics.shared.record(
                    "fan_target_not_reached",
                    ["fan": fan, "target": check.target, "actualRPM": rpm]
                )
                feedback(.fanTargetNotReached(label: label, targetRPM: check.target, actualRPM: rpm >= 0 ? rpm : nil))
            }
        }
    }

    private func acceptControlReadback(
        _ props: NSDictionary,
        conservationMask: Int?,
        rapidMask: Int?,
        powerRanges: [String: [String: Int]]
    ) {
        func number(_ key: String) -> Int {
            (props[key] as? Int) ?? -1
        }

        func boolean(_ key: String) -> Bool {
            (props[key] as? Bool) ?? false
        }

        if conservationMask == nil || rapidMask == nil {
            publish(\.isConservationOn, boolean("ConservationMode"))
            publish(\.isRapidChargeOn, boolean("RapidChargeMode"))
        }

        publish(\.isInhibitChargeOn, boolean("InhibitCharge"))
        publish(\.isForceDischargeOn, boolean("ForceDischarge"))
        publish(\.isOverDriveOn, number("DisplayOverDrive") == 1)
        publish(\.isAIEngineOn, number("AIEngine") == 1)
        publish(\.isTouchpadLocked, number("TouchpadLock") == 1)
        publish(\.adapterFullPower, (props["ACAdapterFullPower"] as? Int).map { $0 == 1 })
        publish(\.fanCurveRamp, max(0, number("FanCurveRamp")))

        if rgbMode == "Factory" {
            publish(\.isYLogoOn, boolean("YLogoStatus"))
        }

        publish(\.isPortLightingOn, boolean("PortLighting"))
        publish(\.isFanFullSpeedOn, boolean("FanFullSpeed"))
        publish(\.alwaysOnUSBState, max(number("AlwaysOnUSBState"), 0))
        publish(\.cpuLimitValues, powerRanges.keys.reduce(into: [:]) { $0[$1] = number($1) })
        publish(\.powerRanges, powerRanges)
        publish(\.manualFanMode, number("FanControlMode") > 0)
        publish(\.fan1TargetRPM, HardwareSnapshot.fanRPM(props["Fan1TargetRPM"]))
        publish(\.fan2TargetRPM, HardwareSnapshot.fanRPM(props["Fan2TargetRPM"]))
        publish(\.fan1MinRPM, max(number("Fan1MinRPM"), 0))
        publish(\.fan2MinRPM, max(number("Fan2MinRPM"), 0))
        publish(\.fan1MaxRPM, max(number("Fan1MaxRPM"), 0))
        publish(\.fan2MaxRPM, max(number("Fan2MaxRPM"), 0))
        let mode = number("SmartFanMode")
        let readable = PowerProfileID.isReadable(mode, customSupported: supportsCustomThermalMode)

        if !readable {
            publish(\.powerProfile, 0)
        }

        if readable && mode != powerProfile {
            let previous = powerProfile
            publish(\.powerProfile, mode)
            powerProfileStarted = ProcessInfo.processInfo.systemUptime
            cpuLimitsChecked = false

            if initialized && !isApplying {
                feedback(.powerProfile(mode))

                if previous != 0 && controlsRestoreAttempted && restoringControls.isEmpty &&
                    PowerProfileID.isSelectable(mode, customSupported: supportsCustomThermalMode) {
                    saveHardwareSetting("SmartFanMode", target: mode, boolean: false)
                }
            }

            // A switch restarts a running curve, so it waits for a temperature the curve may use; without
            // one, the next telemetry snapshot switches once a fresh sample arrives.
            if PowerProfileID.hasOwnFanCurve(runningPowerProfile) && curveTemperatureFresh {
                for fan in [fanHelper, fanHelper2] {
                    fan?.switchPowerProfile(runningPowerProfile, temperature: cpuTemp, supported: thinkFanCurveSupported)
                }
            }
        }

        restoreAIEngineForBalanced()
        reapplyKeptCPULimits()
    }

    /// Firmware turns the AI Engine off whenever the power profile changes, including the changes
    /// this app makes when the adapter is connected or removed, and it applies only in Balanced. The
    /// user's choice therefore belongs to Balanced: each entry into Balanced turns it on again when
    /// it was saved on. Turning it off in Balanced saves off, so it is not turned on again.
    private func restoreAIEngineForBalanced() {
        guard powerProfile == PowerProfileID.balanced else {
            aiEngineCheckedInBalanced = false

            return
        }

        // A profile still applying or a startup restore in progress decides first; availability
        // can follow the profile by one sample.
        guard initialized, !aiEngineCheckedInBalanced, controlsRestoreAttempted, restoringControls.isEmpty,
              pendingControlTargets["SmartFanMode"] == nil, featureStatus["AIEngine"]?.available == true else {
            return
        }

        aiEngineCheckedInBalanced = true

        guard !isAIEngineOn, pendingControlTargets["AIEngine"] == nil,
              loadHardwareSettings().values["AIEngine"]?.value == 1 else {
            return
        }

        ReYogaDiagnostics.shared.record("ai_engine_reapplied", ["profile": powerProfile])
        apply("AIEngine", 1, title: HardwareFeatureStatus.catalog["AIEngine"] ?? "AI Engine", restoring: true)
    }

    /// Applies the limits kept for the running power profile once per stay in it, and again after wake.
    private func reapplyKeptCPULimits() {
        guard keepsCPULimits, !cpuLimitsChecked, initialized, controlsRestoreAttempted, restoringControls.isEmpty,
              !isApplying, isProfileAvailable(powerProfile),
              // A weaker adapter also makes firmware run another profile than the one it reports.
              !(PowerProfileID.needsAdapter(powerProfile) && adapterFullPower == false) else {
            return
        }

        let elapsed = ProcessInfo.processInfo.systemUptime - powerProfileStarted

        guard elapsed >= Self.cpuLimitSettleTime else {
            return
        }

        let saved = loadHardwareSettings().cpuLimits?[powerProfile] ?? [:]
        // An older driver or a BIOS update may not have every saved limit.
        let kept = elapsed < Self.cpuLimitMissingTime
            ? saved
            : saved.filter { powerRanges[$0.key] != nil }

        // Availability can follow the profile by a few samples, and edits pending in another profile block these.
        guard kept.keys.allSatisfy({ featureStatus[$0]?.available == true }) else {
            return
        }

        let limits = CPULimit.allCases.compactMap { limit -> (String, SavedControlValue)? in
            guard let value = kept[limit.rawValue], let range = powerRanges[limit.rawValue],
                  PowerLimitInput.isValid(String(value), range: range) else {
                return nil
            }

            return (limit.rawValue, SavedControlValue(value: value, boolean: false, powerProfile: powerProfile))
        }

        cpuLimitsChecked = true

        if limits.count < saved.count {
            let applied = Set(limits.map(\.0))
            ReYogaDiagnostics.shared.record(
                "cpu_limits_reapply_skipped",
                ["profile": powerProfile, "limits": saved.filter { !applied.contains($0.key) }]
            )
        }

        guard !limits.isEmpty else {
            if !cpuPowerModified {
                cpuLimitGuard?.retire()
            }

            return
        }

        guard cpuLimitGuard?.arm() == true else {
            ReYogaDiagnostics.shared.record(
                "cpu_limits_reapply_skipped",
                ["profile": powerProfile, "reason": "Power loss marker could not be saved"]
            )

            return
        }

        ReYogaDiagnostics.shared.record("cpu_limits_reapply", ["profile": powerProfile, "limits": limits.map(\.0)])
        restoringControls = limits
        let generation = connectionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self = self, generation == self.connectionGeneration else {
                return
            }

            self.restoreNextControl()
        }
    }

    /// Turns kept limits off when the last session ended while they were active: they may have cut the power.
    /// The marker stays, so a crash before this reaches the disk, or settings saved for another identity, cannot
    /// bring them back.
    private func stopInterruptedCPULimits(_ saved: SavedHardwareSettings) -> SavedHardwareSettings {
        guard cpuLimitGuard?.wasInterrupted == true, saved.keepsCPULimits == true else {
            return saved
        }

        var stopped = saved
        stopped.keepsCPULimits = nil
        stopped.cpuLimitsStopped = true
        storeHardwareSettings(stopped)
        ReYogaDiagnostics.shared.record("cpu_limits_stopped", ["limits": String(describing: saved.cpuLimits ?? [:])])

        return stopped
    }

    private func acceptTelemetryStatus(_ props: NSDictionary, sequence: Int, stale: Bool, protocolVersion: Int) {
        if sequence != lastSampleSequence && sequence >= 0 {
            lastSampleSequence = sequence
            lastSampleDate = Date()

            if detailedLogging {
                ReYogaDiagnostics.shared.record("telemetry", [
                    "sequence": sequence,
                    "fan1RPM": fan1RPM,
                    "fan2RPM": fan2RPM,
                    "cpuC": cpuTemp,
                    "gpuC": gpuTemp,
                    "cpuSource": cpuTemperatureSource,
                    "cpuReason": cpuTemperatureReason,
                    "gpuSource": gpuTemperatureSource,
                    "gpuReason": gpuTemperatureReason,
                    "sensorStatus": props["SensorStatus"] ?? [:]
                ])
            }
        }

        let interval = props["TelemetryIntervalMS"] as? Int
        let liveStatus = interval
            .map { $0 > 0 ? localizedMessage("Live (%@ ms)", String(describing: $0)) : "Live" } ?? "Live"
        let status = sequence < 0 ? (protocolVersion == 1 ? "Firmware state refreshed" : "Driver update required") :
            stale ? "Telemetry stale - check driver log" : liveStatus

        if stale {
            publish(\.fan1RPM, -1)
            publish(\.fan2RPM, -1)

            if !cpuUsesSMC {
                publish(\.cpuTemp, -1)
            }

            if !gpuUsesSMC {
                publish(\.gpuTemp, -1)
            }
        }

        if status != telemetryStatus {
            telemetryStatus = status
            ReYogaDiagnostics.shared.record("telemetry_status", ["status": status])
        }
    }

    private func restoreSavedControlsIfNeeded(_ props: NSDictionary, sampleIsStale: Bool) {
        guard !isShuttingDown else {
            return
        }

        // Wait while the driver still retries a late PCI match (e.g. dGPU lookup). A Mac SMBIOS keeps the stage at
        // identity_unavailable after the retries end, and settings must still restore then.
        profileMatchPending = props["ProfileMatchPending"] as? Bool == true

        guard !profileMatchPending else {
            return
        }

        let newIdentity = HardwareSnapshot.preferenceIdentity(props)

        // Earlier settings move before the fan curve refresh or a restore reads the current identity.
        if newIdentity != preferenceIdentity, !newIdentity.isEmpty {
            for earlier in HardwareSnapshot.earlierPreferenceIdentities(props) {
                SavedHardwareSettings.adoptEarlierSettings(
                    from: earlier,
                    to: newIdentity,
                    defaults: UserDefaults.standard
                )
            }
        }

        preferenceIdentity = newIdentity
        publish(\.settingsIdentityUnavailable, newIdentity.isEmpty)

        guard !newIdentity.isEmpty, !sampleIsStale else {
            return
        }

        if restoredPreferenceIdentity != newIdentity {
            restoredPreferenceIdentity = newIdentity
            deferredRestoreControls.removeAll()
            controlsRestoreAttempted = true
            refreshPermissions()
            let handle = service

            if handle != 0 {
                IOObjectRetain(handle)
                hardwareQueue.async { _ = sendBoolean("DetailedTelemetry", self.detailedLogging, handle)
                    IOObjectRelease(handle)
                }
            }

            if !choicesBeforeIdentity.isEmpty {
                var early = loadHardwareSettings()
                choicesBeforeIdentity.forEach { early.record($0.0, value: $0.1) }
                storeHardwareSettings(early)
                choicesBeforeIdentity.removeAll()
            }

            let saved = stopInterruptedCPULimits(loadHardwareSettings())
            publish(\.profileOnAdapter, saved.profileOnAdapter)
            publish(\.profileOnBattery, saved.profileOnBattery)
            publish(\.keepsCPULimits, saved.keepsCPULimits == true && cpuLimitGuard != nil)
            publish(\.cpuLimitsStopped, saved.cpuLimitsStopped == true)
            let order = [
                "SmartFanMode",
                "FanCurveRamp",
                "FanFullSpeed",
                "ConservationMode",
                "RapidChargeMode",
                "AlwaysOnUSBState",
                "FnlockMode",
                "BacklightLevel",
                "BacklightTimeout",
                "DisplayOverDrive",
                "TouchpadLock",
                "YLogoStatus",
                "PortLighting"
            ]
            restoringControls = order.compactMap { key in saved.values[key].map { (key, $0) } }

            if UserDefaults.standard.bool(forKey: "SaveFanLevel") {
                // Releases up to 2.2.3 saved targets with a power profile and never restored them.
                restoringControls += ["Fan1TargetRPM", "Fan2TargetRPM"].compactMap { key in
                    saved.values[key].flatMap { $0.powerProfile == nil ? (key, $0) : nil }
                }
            }

            // Without a saved Conservation value (first run, or removed preferences) the driver's
            // reading is kept, so an EC reset that clears it later gets it back.
            if saved.values["ConservationMode"] == nil, let conservation = props["ConservationMode"] as? Bool {
                var seeded = saved
                seeded.record("ConservationMode", value: SavedControlValue(value: conservation ? 1 : 0, boolean: true))
                storeHardwareSettings(seeded)
            }

            let generation = connectionGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self = self, generation == self.connectionGeneration else {
                    return
                }

                self.restoreNextControl()
            }
        } else if !deferredRestoreControls.isEmpty {
            let ready = deferredRestoreControls.filter { featureStatus[$0.key]?.available == true }

            if !ready.isEmpty {
                for (key, saved) in ready {
                    deferredRestoreControls.removeValue(forKey: key)
                    restoringControls.removeAll { $0.0 == key }
                    restoringControls.append((key, saved))
                }

                let generation = connectionGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, generation == self.connectionGeneration else {
                        return
                    }

                    self.restoreNextControl()
                }
            }
        }
    }

    private func accept(_ props: NSDictionary) {
        guard !isShuttingDown else {
            return
        }

        lastControlSnapshot = props
        publish(\.providerClass, (props["IOClass"] as? String) ?? "")
        publish(\.acpiECPath, (props["ACPIECPath"] as? String) ?? "")
        publish(\.acpiHKEYPath, (props["ACPIHKEYPath"] as? String) ?? "")
        publish(
            \.acpiAnalysisSupported,
            props["ThinkPadACPIAnalysisVersion"] as? Int == 1 && props["SafeMode"] as? Bool != true
        )
        publish(\.driverVersion, (props["VersionInfo"] as? String) ?? "Unavailable")
        publish(\.driverReleaseVersion, (props["ReleaseVersion"] as? String) ?? "")
        let release = DriverRelease.compatibility(app: Self.appRelease, driver: props["ReleaseVersion"] as? String)

        if release != driverRelease, release != .matched {
            ReYogaDiagnostics.shared.record(
                "driver_release_mismatch",
                [
                    "app": Self.appRelease,
                    "driver": (props["ReleaseVersion"] as? String) ?? "absent",
                    "controlsBlocked": release.blocksControls
                ]
            )

            if !ReYogaConstants.isRendering {
                feedback(.driverRelease(release))
            }
        }

        publish(\.driverRelease, release)
        publish(\.profileMatchState, (props["ProfileMatchState"] as? String) ?? "Not reported")
        publish(\.firmwareProfileID, (props["HardwareProfile"] as? String) ?? "")
        featurePollingSupported = props["FeaturePollingVersion"] as? Int == 1
        // Fan helpers start after profile matching, so their saved mode and curve use the final identity.
        publish(
            \.thinkFanProtocolVersion,
            props["ProfileMatchPending"] as? Bool == true ? 0 : (props["ThinkFanProtocolVersion"] as? Int) ?? 0
        )
        publish(
            \.thinkFanTelemetrySupported,
            providerClass == "ThinkVPC" && props["ThinkFanTelemetryVersion"] as? Int == 1 && props[
                "ThinkFanTelemetry"
            ] !=
                nil
        )
        let curveReason = driverRelease.blocksControls ? DriverRelease.blockedReason :
            ThinkFanCurvePolicy.unavailableReason(props)
        publish(\.thinkFanCurveSupported, curveReason == nil)
        publish(\.thinkFanCurveReason, curveReason ?? "")
        publish(
            \.thinkFanECNeedsHelpers,
            providerClass == "ThinkVPC" && props["ThinkFanProtocolVersion"] as? Int == 1 &&
                props["SafeMode"] as? Bool != true && props["EC Capability"] as? String != "RW"
        )
        publish(\.isFnLocked, (props["FnlockMode"] as? Bool) ?? false)
        publish(\.keyboardBacklight, HardwareSnapshot.integer(props["BacklightLevel"]) ?? -1)
        publish(
            \.keyboardBacklightMaxLevel,
            HardwareSnapshot.integer(props["KeyboardBacklightMaxLevel"]) == 1 ? 1 : 2
        )
        publish(\.keyboardBacklightTimeout, HardwareSnapshot.integer(props["BacklightTimeout"]) ?? -1)
        publish(\.chargeStartThreshold, HardwareSnapshot.integer(props["ChargeStartThreshold"]) ?? -1)
        publish(\.chargeStopThreshold, HardwareSnapshot.integer(props["ChargeStopThreshold"]) ?? -1)
        publish(\.batteryIndex, HardwareSnapshot.integer(props["BatteryIndex"]) ?? 1)
        publish(\.batteryIndividualAddressing, (props["BatteryIndividualAddressing"] as? Bool) ?? false)
        publish(\.cpuPowerModified, (props["CPUPowerModified"] as? Bool) ?? false)

        if let profileID = props["HardwareProfile"] as? String,
           let labels = HardwareProfiles.all()
               .first(where: { $0["id"] as? String == profileID })?["fan_labels"] as? [String], labels.count == 2 {
            publish(\.fanLabels, labels)
        } else {
            publish(\.fanLabels, ["Fan 1", "Fan 2"])
        }

        let descriptors = (props["FeatureStatus"] as? [String: [String: Any]]) ?? [:]
        publish(\.hotkeyProfileID, (props["HardwareProfile"] as? String) ?? lighting.matchedProfileID ?? "")
        let matchState = (props["ProfileMatchState"] as? String) ?? ""
        let sequence = (props["SensorSampleSequence"] as? Int) ?? -1
        let observationAge = sequence != lastSampleSequence ? 0 : Date().timeIntervalSince(lastSampleDate)
        let sampleIsStale = sequence >= 0 && HardwareSnapshot.stale(
            props,
            observedAge: observationAge,
            uptime: ProcessInfo.processInfo.systemUptime
        )
        acceptHardwareIdentity(props, matchState: matchState)
        let protocolVersion = (props["ControlProtocolVersion"] as? Int) ?? 0
        let capabilities = HardwareCapabilities(
            props,
            rgbStatus: rgbStatus,
            rgbMode: rgbMode,
            sampleIsStale: sampleIsStale
        )
        let availability = DriverRelease.gate(capabilities.features, compatibility: driverRelease)
        publish(\.fanStepsRPM, capabilities.fanStepsRPM)

        if let state = capabilities.conservationState {
            publish(\.isConservationOn, state)
        }

        if let state = capabilities.rapidChargeState {
            publish(\.isRapidChargeOn, state)
        }

        if availability != featureStatus {
            featureStatus = availability
            ReYogaDiagnostics.shared.record(
                "capabilities",
                availability.mapValues { [
                    "available": $0.available,
                    "state": $0.state.rawValue,
                    "reason": $0.reason,
                    "backend": $0.backend
                ] }
            )
        }

        func supported(_ key: String) -> Bool {
            availability[key]?.available == true
        }

        publish(\.hasConservation, supported("ConservationMode"))
        publish(\.hasRapidCharge, supported("RapidChargeMode"))
        publish(\.hasInhibitCharge, supported("InhibitCharge"))
        publish(\.hasForceDischarge, supported("ForceDischarge"))
        publish(\.hasAlwaysOnUSB, supported("AlwaysOnUSBState"))
        publish(\.alwaysOnUSBBatteryCap, HardwareSnapshot.offersAlwaysOnUSBBattery(props))
        publish(\.supportsCustomThermalMode, (props["CustomThermalModeSupported"] as? Bool) == true)
        publish(\.hasPowerProfiles, descriptors["SmartFanMode"]?["Available"] as? Bool == true)
        publish(\.powerProfilesReady, supported("SmartFanMode"))
        let profileResult = props["LastControlResult"] as? [String: Any]
        // A result still waiting for its readback has succeeded once the profile reads back as requested.
        let profileReadBack = profileResult?["ReadbackPending"] as? Bool == true &&
            profileResult?["Requested"] as? NSNumber == props["SmartFanMode"] as? NSNumber
        let profileFailed = profileResult?["Property"] as? String == "SmartFanMode" &&
            ((profileResult?["Status"] as? Int) ?? 0) != 0 && !profileReadBack
        publish(
            \.powerProfileError,
            profileFailed ? (profileResult?["Reason"] as? String) ?? "Firmware call failed" : ""
        )
        publish(\.hasOverDrive, supported("DisplayOverDrive"))
        publish(\.hasAIEngine, props["AIEngine"] != nil)
        publish(\.hasTouchpadLock, supported("TouchpadLock"))
        publish(\.hasFanCurveRamp, supported("FanCurveRamp"))
        publish(\.hasYLogo, supported("YLogoStatus"))
        publish(\.hasPortLighting, supported("PortLighting"))
        publish(
            \.hasSpeakerMuteLED,
            HardwareSnapshot.speakerMuteLEDSupported(providerClass: providerClass, properties: props)
        )
        publish(\.hasFanFullSpeed, supported("FanFullSpeed"))
        publish(\.fanFullSpeedProfiles, (props["FanFullSpeedThermalModes"] as? [NSNumber])?.map(\.intValue))
        publish(
            \.hasRGBHardware,
            providerClass != "ThinkVPC" &&
                (lighting.matchedProfileID != nil || HardwareProfiles.hasRGBHardware(profileID: firmwareProfileID))
        )
        acceptFanAndThermalSnapshot(props, stale: sampleIsStale)
        acceptControlReadback(
            props,
            conservationMask: capabilities.conservationMask,
            rapidMask: capabilities.rapidChargeMask,
            powerRanges: capabilities.powerRanges
        )
        acceptTelemetryStatus(props, sequence: sequence, stale: sampleIsStale, protocolVersion: protocolVersion)
        initialized = true
        restoreSavedControlsIfNeeded(props, sampleIsStale: sampleIsStale)
    }
}

// MARK: - ThinkPad fans

extension HardwareManager {
    func startThinkFanCurve(_ fan: ThinkFanHelper, points: [ThinkFanCurvePoint]? = nil, resuming: Bool = false) {
        guard !isShuttingDown, points.map(ThinkFanCurvePolicy.valid) ?? true else {
            return
        }

        guard service != 0, driverState == .ready else {
            ReYogaDiagnostics.shared.record("think_fan_curve_rejected", [
                "reason": "driver_not_ready",
                "driverState": String(describing: driverState),
                "servicePresent": service != 0
            ])
            fan.explainCurveUnavailable("The driver connection is unavailable. Reconnect before starting Custom Curve.")
            feedback(.curveRejected(fan.curveStatus))

            return
        }

        guard cpuSampleTime > 0,
              ProcessInfo.processInfo.systemUptime - cpuSampleTime <= ThinkFanCurvePolicy.temperatureTimeout else {
            ReYogaDiagnostics.shared.record("think_fan_curve_rejected", [
                "reason": "temperature_not_fresh",
                "source": cpuTemperatureSource,
                "sampleAgeSeconds": ProcessInfo.processInfo
                    .systemUptime - cpuSampleTime
            ])
            fan
                .explainCurveUnavailable(
                    "CPU temperature is unavailable or stale. Wait for a fresh reading before starting Custom Curve."
                )
            feedback(.curveRejected(fan.curveStatus))

            return
        }

        performThinkFanCommand(fan) {
            if let points = points {
                fan.stopCurve()
                fan.curvePoints = points
            }

            fan.startCurve(temperature: self.cpuTemp, supported: self.thinkFanCurveSupported, saveDraft: !resuming)
        }
    }

    /// Runs one level: a ThinkPad fan level, or the minimum in the firmware fan table.
    func setFanLevel(_ fan: ThinkFanHelper, level: Int) {
        guard !ReYogaConstants.isRendering else {
            return
        }

        performThinkFanCommand(fan) {
            fan.stopCurve()
            fan.setManualLevel(level)
        }

        if Int(fan.savedLevel) == level {
            forgetFanTargets()
        }
    }

    /// Returns the fans to firmware from any mode. Levels and the curve go through the fan helper, an RPM target
    /// through the driver control.
    func setFansAutomatic(_ fan: ThinkFanHelper) {
        performThinkFanCommand(fan) { fan.setAutomatic() }
        let targetPending = applyingControl?.contains("TargetRPM") == true ||
            pendingControlTargets.keys.contains { $0.contains("TargetRPM") }
        forgetFanTargets()

        if manualFanMode || targetPending {
            restoreAutomaticFans()
        }
    }

    /// The driver drops an RPM target when a level or curve starts, so it must not come back at the next start either.
    func forgetFanTargets() {
        pendingFanChecks.removeAll()
        restoringControls.removeAll { $0.0.contains("TargetRPM") }
        queuedControls.removeAll { $0.key.contains("TargetRPM") }
        pendingControlTargets.keys.filter { $0.contains("TargetRPM") }.forEach {
            pendingControlTargets.removeValue(forKey: $0)
        }
        var saved = loadHardwareSettings()

        guard saved.values.keys.contains(where: { $0.contains("TargetRPM") }) else {
            return
        }

        saved.record("FanControlMode", value: SavedControlValue(value: 0, boolean: false))
        storeHardwareSettings(saved)
    }

    /// Whether the last CPU temperature is recent enough for a fan curve to start or restart from it.
    private var curveTemperatureFresh: Bool {
        thinkFanCurveSupported && cpuSampleTime > 0 &&
            ProcessInfo.processInfo.systemUptime - cpuSampleTime <= ThinkFanCurvePolicy.temperatureTimeout
    }

    private func publishThinkFans(_ main: ThinkFanReading, _ secondary: ThinkFanReading) {
        publish(\.fan1RPM, main.rpm ?? -1)
        publish(\.fan2RPM, secondary.rpm ?? -1)
        fanHelper?.acceptSnapshot(main)
        fanHelper2?.acceptSnapshot(secondary)
    }

    private func acceptThinkFanSnapshot(_ properties: [String: Any]?) {
        let uptime = ProcessInfo.processInfo.systemUptime

        guard let sample = ThinkFanSnapshot(properties) else {
            publishThinkFans(ThinkFanReading(nil), ThinkFanReading(nil))

            return
        }

        let previous = max(lastThinkFanSampleTime, lastThinkFanCommandTime)

        guard sample.sampledAt >= previous else {
            return
        }

        guard sample.isCurrent(at: uptime, after: previous) else {
            publishThinkFans(ThinkFanReading(nil), ThinkFanReading(nil))

            return
        }

        lastThinkFanSampleTime = sample.sampledAt
        publishThinkFans(sample.main, sample.secondary)
    }

    func performThinkFanCommand(_ fan: ThinkFanHelper, action: () -> Void) {
        guard !isShuttingDown else {
            return
        }

        guard !ReYogaConstants.isRendering, service != 0, driverState == .ready,
              fan === (fan.main ? fanHelper : fanHelper2) else {
            return
        }

        action()
        lastThinkFanCommandTime = ProcessInfo.processInfo.systemUptime
        lastThinkFanSampleTime = lastThinkFanCommandTime
        publish(fan.main ? \.fan1RPM : \.fan2RPM, fan.rpm ?? -1)
        refreshMetrics()
    }
}

// MARK: - Control requests and restore

extension HardwareManager {
    private func loadHardwareSettings() -> SavedHardwareSettings {
        let key = SavedHardwareSettings.storageKey(preferenceIdentity)

        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(SavedHardwareSettings.self, from: data),
           saved.version == 1, saved.identity == preferenceIdentity {
            return saved
        }

        return SavedHardwareSettings(identity: preferenceIdentity)
    }

    /// A standalone RPM target or Auto replaces the level or curve saved while fan control was authorized.
    private func forgetFanMode() {
        guard fanHelper == nil, !preferenceIdentity.isEmpty else {
            return
        }

        for name in ["FanLevel", "Fan2Level", "FanCurve", "Fan2Curve"] {
            UserDefaults.standard.removeObject(
                forKey: SavedHardwareSettings.fanModeKey(preferenceIdentity, name)
            )
        }
    }

    private func saveHardwareSetting(_ key: String, target: Int, boolean: Bool, profile: Int? = nil) {
        guard !["BatteryIndex", "InhibitCharge", "ForceDischarge"].contains(key), !key.hasPrefix("Charge") else {
            return
        }

        let value = SavedControlValue(
            value: target,
            boolean: boolean,
            powerProfile: CPULimit(rawValue: key) != nil || key == "CPUPowerReset" ? profile ?? powerProfile : nil
        )

        guard !preferenceIdentity.isEmpty else {
            // Kept so the restore that follows profile matching does not undo this choice.
            if profileMatchPending {
                choicesBeforeIdentity.append((key, value))
            } else {
                ReYogaDiagnostics.shared.record(
                    "preference_save_skipped",
                    ["property": key, "reason": "Hardware identity unavailable"]
                )
            }

            return
        }

        var saved = loadHardwareSettings()
        saved.record(key, value: value)
        storeHardwareSettings(saved)
    }

    private func storeHardwareSettings(_ saved: SavedHardwareSettings) {
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(
                data,
                forKey: SavedHardwareSettings.storageKey(preferenceIdentity)
            )
        }
    }

    private func restoreNextControl() {
        guard !isShuttingDown, !monitoringSuspended, service != 0, driverState == .ready, !isApplying else {
            return
        }

        while !restoringControls.isEmpty {
            let (key, saved) = restoringControls.removeFirst()
            let profileMatches = saved.powerProfile == nil || saved.powerProfile == powerProfile
            let rgbPreference: SavedRGBSettings? = UserDefaults.standard.data(forKey: "AppliedRGBSettings")
                .flatMap { data in
                    guard data.count <= SavedRGBSettings.maximumSavedBytes else {
                        return nil
                    }

                    return try? JSONDecoder().decode(SavedRGBSettings.self, from: data)
                }

            let lightingOwnedByRGB = lighting.ownsLighting(key, settings: rgbPreference)
            // A profile firmware runs as Balanced on battery is not restored there.
            let profileRuns = key != "SmartFanMode" || isProfileAvailable(saved.value)

            guard featureStatus[key]?.available == true, profileMatches, profileRuns, !lightingOwnedByRGB else {
                if key == "BacklightTimeout",
                   featureStatus["BacklightLevel"]?.available == true,
                   featureStatus[key]?.available != true,
                   profileMatches, !lightingOwnedByRGB {
                    deferredRestoreControls[key] = saved
                    ReYogaDiagnostics.shared.record(
                        "preference_restore_deferred",
                        [
                            "property": key,
                            "reason": featureStatus[key]?.reason ?? "Waiting for keyboard wake notification"
                        ]
                    )
                } else {
                    ReYogaDiagnostics.shared.record(
                        "preference_restore_skipped",
                        [
                            "property": key,
                            "reason": lightingOwnedByRGB ? "USB RGB owns lighting" : !profileMatches ?
                                "Power profile differs" : !profileRuns ? "Profile needs the adapter" :
                                featureStatus[key]?.reason ?? "Backend unavailable"
                        ]
                    )
                }

                continue
            }

            if let actual = lastControlSnapshot[key] as? NSNumber,
               actual == (saved.boolean ? NSNumber(value: saved.value != 0) : NSNumber(value: saved.value)) {
                continue
            }

            apply(
                key,
                saved.value,
                boolean: saved.boolean,
                title: HardwareFeatureStatus.catalog[key] ?? key,
                restoring: true,
                profile: CPULimit(rawValue: key) != nil ? saved.powerProfile : nil
            )

            return
        }
    }

    private func dequeueControl() {
        guard !isShuttingDown, !monitoringSuspended, !queuedControls.isEmpty else {
            return
        }

        let next = queuedControls.removeFirst()
        let generation = connectionGeneration
        let sleep = sleepGeneration
        DispatchQueue.main.async {
            guard generation == self.connectionGeneration, sleep == self.sleepGeneration else {
                return
            }

            self.apply(
                next.key,
                next.target,
                boolean: next.boolean,
                title: next.title,
                restoring: next.restoring,
                profile: next.profile
            )
        }
    }

    /// `profile` is the power profile the value was chosen in. A CPU limit never runs or is saved in another one.
    private func apply(
        _ key: String,
        _ target: Int,
        boolean: Bool = false,
        title: String,
        restoring: Bool = false,
        profile: Int? = nil
    ) {
        guard !isShuttingDown, !monitoringSuspended else {
            return
        }

        if !restoring {
            deferredRestoreControls.removeValue(forKey: key)
            restoringControls.removeAll()
            queuedControls.removeAll { $0.restoring }
            pendingControlTargets[key] = target
        }

        if isApplying {
            queuedControls.removeAll { $0.key == key }

            guard queuedControls.count < 32 else {
                ReYogaDiagnostics.shared.record("control_queue_full", ["property": key])

                return
            }

            queuedControls.append(QueuedControl(
                key: key,
                target: target,
                boolean: boolean,
                title: title,
                restoring: restoring,
                profile: profile
            ))

            return
        }

        let profileChanged = profile != nil && profile != powerProfile

        guard service != 0, featureStatus[key]?.available == true, !profileChanged else {
            let reason = profileChanged ? "The power profile changed, so this limit was not applied." :
                featureStatus[key]?.reason ?? "Driver unavailable"

            if !restoring {
                pendingControlTargets.removeValue(forKey: key)
                feedback(.control(key: key, target: target, title: title, failure: reason))
            }

            ReYogaDiagnostics.shared.record("control_unavailable", ["property": key, "reason": reason])
            dequeueControl()

            if restoring {
                DispatchQueue.main.async { self.restoreNextControl() }
            }

            return
        }

        isApplying = true
        applyingControl = key
        let handle = service
        let generation = connectionGeneration
        let sleep = sleepGeneration
        IOObjectRetain(handle)
        let requestID = UUID().uuidString
        let targetValue: Any = boolean ? (target != 0) : target
        ReYogaDiagnostics.shared.record("control_requested", [
            "id": requestID,
            "property": key,
            "target": targetValue,
            "origin": restoring ? restoreOrigin : "user",
            "generation": generation
        ])
        let cancellation = controlCancellation
        hardwareQueue.async {
            let result = DriverControlTransport.perform(
                key: key,
                targetValue: targetValue,
                requestID: requestID,
                powerProfile: profile,
                service: handle,
                isCurrent: { !cancellation.isCancelled }
            )
            IOObjectRelease(handle)
            DispatchQueue.main.async {
                guard !self.isShuttingDown, !self.monitoringSuspended, sleep == self.sleepGeneration,
                      generation == self.connectionGeneration, handle == self.service else {
                    return
                }

                if let snapshot = result.snapshot {
                    self.accept(snapshot)
                }

                self.isApplying = false
                self.applyingControl = nil
                // Auto, a level or a curve chosen meanwhile has already replaced this fan target.
                let replaced = !restoring && key.contains("TargetRPM") && self.pendingControlTargets[key] == nil

                // A newer request for the same control keeps its target shown until it is answered.
                if !restoring && !self.queuedControls.contains(where: { $0.key == key }) {
                    self.pendingControlTargets.removeValue(forKey: key)
                }

                self.dequeueControl()

                if result.confirmed && !restoring && !replaced {
                    self.saveHardwareSetting(key, target: target, boolean: boolean, profile: profile)

                    if key.contains("TargetRPM") || key == "FanControlMode" {
                        self.forgetFanMode()
                    }
                }

                // With every limit back there is nothing left for a power loss to blame.
                if result.confirmed && key == "CPUPowerReset" && !self.cpuPowerModified &&
                    !self.pendingControlTargets.keys.contains(where: { CPULimit(rawValue: $0) != nil }) {
                    self.cpuLimitGuard?.retire()
                }

                // A failed limit already put the others back, so the rest of the kept set is not applied alone.
                if restoring && !result.confirmed && CPULimit(rawValue: key) != nil {
                    self.restoringControls.removeAll { CPULimit(rawValue: $0.0) != nil }
                }

                if restoring || !self.restoringControls
                    .isEmpty {
                    DispatchQueue.main.async { self.restoreNextControl() }
                }

                if result.confirmed && key.contains("TargetRPM") && target > 0 && !replaced {
                    let fan = key == "Fan1TargetRPM" ? 0 : 1
                    self.pendingFanChecks[fan] = (target, Date().addingTimeInterval(12))
                }

                if !restoring || !result.confirmed {
                    self.feedback(.control(
                        key: key,
                        target: target,
                        title: title,
                        failure: result.confirmed ? nil : result.reason
                    ))
                }
            }
        }
    }

    /// The value a control shows: the target still applying, otherwise the driver's value.
    public func displayedTarget(_ key: String, _ actual: Int) -> Int {
        pendingControlTargets[key] ?? actual
    }

    /// The state a switch shows: the state still applying, otherwise the driver's state.
    public func displayedState(_ key: String, _ actual: Bool) -> Bool {
        pendingControlTargets[key].map { $0 != 0 } ?? actual
    }

    /// The target that flips a switch from the state it shows, so a second click before the
    /// first one is answered turns it back rather than repeating the first request.
    private func toggledTarget(_ key: String, _ actual: Bool) -> Int {
        displayedState(key, actual) ? 0 : 1
    }

    /// The power profile the selection shows: the profile still applying, otherwise the one
    /// firmware runs.
    public var selectedPowerProfile: Int {
        displayedTarget("SmartFanMode", runningPowerProfile)
    }

    public func toggleFnLock() {
        apply("FnlockMode", toggledTarget("FnlockMode", isFnLocked), boolean: true, title: "Fn Lock")
    }

    public func setKeyboardBacklight(_ level: Int) {
        guard (0 ... 2).contains(level) else {
            return
        }

        apply("BacklightLevel", level, title: "Keyboard Backlight")
    }

    public func setKeyboardBacklightTimeout(_ seconds: Int) {
        guard (0 ... 3600).contains(seconds) else {
            return
        }

        apply("BacklightTimeout", seconds, title: "Keyboard idle timeout")
    }

    public func selectBattery(_ index: Int) {
        guard index == 1 || (index == 2 && batteryIndividualAddressing) else {
            return
        }

        apply("BatteryIndex", index, title: "Battery")
    }

    /// A failed battery change leaves the previous one selected, so nothing may be sent for the new one before it ends.
    var switchingBattery: Bool {
        pendingControlTargets["BatteryIndex"] != nil
    }

    public func setChargeThreshold(_ key: String, percent: Int) {
        guard !switchingBattery, (key == "ChargeStartThreshold" && (0 ... 99).contains(percent)) ||
            (key == "ChargeStopThreshold" && (1 ... 100).contains(percent)) else {
            return
        }

        apply(key, percent, title: key == "ChargeStartThreshold" ? "Charge Start" : "Charge Stop")
    }

    public func setPowerProfile(_ mode: Int) {
        guard PowerProfileID.isSelectable(mode, customSupported: supportsCustomThermalMode),
              isProfileAvailable(mode) else {
            return
        }

        apply("SmartFanMode", mode, title: "Power Profile")
    }

    /// Whether firmware runs `mode` on the current power source.
    public func isProfileAvailable(_ mode: Int) -> Bool {
        PowerProfileID.isAvailable(
            mode,
            onBattery: liveBattery?.externalPower.map { !$0 },
            adapterReported: adapterFullPower != nil
        )
    }

    /// The profile firmware runs now. Firmware reads back Performance and Custom on battery while it
    /// runs Balanced, so the selection shows Balanced until the adapter returns.
    public var runningPowerProfile: Int {
        PowerProfileID.running(
            powerProfile,
            onBattery: liveBattery?.externalPower.map { !$0 },
            adapterReported: adapterFullPower != nil
        )
    }

    /// Saves the profile to select when the adapter is connected (`onBattery` false) or removed.
    public func setPowerSourceProfile(onBattery: Bool, _ mode: Int?) {
        guard !preferenceIdentity.isEmpty,
              mode.map({ PowerProfileID.isSelectable($0, customSupported: supportsCustomThermalMode) }) ?? true,
              !(onBattery && mode.map(PowerProfileID.needsAdapter) == true && adapterFullPower != nil) else {
            return
        }

        var saved = loadHardwareSettings()

        if onBattery {
            saved.profileOnBattery = mode
        } else {
            saved.profileOnAdapter = mode
        }

        storeHardwareSettings(saved)
        publish(onBattery ? \.profileOnBattery : \.profileOnAdapter, mode)
    }

    public func setAlwaysOnUSBState(_ state: Int) {
        guard (0 ... 1).contains(state) || (state == 2 && alwaysOnUSBBatteryCap) else {
            return
        }

        apply("AlwaysOnUSBState", state, title: "USB Charging")
    }

    /// Runs `fans`, those of them that take a target, at one speed. The driver refuses a target while a level or
    /// curve runs, and drivers up to 2.2.3 can run one on each fan.
    func setFanTarget(rpm: Int, fans: [Int] = [0, 1]) {
        if thinkFanCurveSupported {
            for fan in [fanHelper, fanHelper2].compactMap({ $0 }) {
                performThinkFanCommand(fan) { fan.setAutomatic() }
            }
        }

        for (fan, key) in ["Fan1TargetRPM", "Fan2TargetRPM"].enumerated()
            where fans.contains(fan) && featureStatus[key]?.available == true {
            setFanTarget(fan, rpm: rpm)
        }
    }

    public func setFanTarget(_ fan: Int, rpm: Int) {
        guard fanLabels.indices.contains(fan), fanStepsRPM.indices.contains(fan), rpm >= 0 else {
            return
        }

        let minimum = fan == 0 ? fan1MinRPM : fan2MinRPM
        let maximum = fan == 0 ? fan1MaxRPM : fan2MaxRPM
        let step = fanStepsRPM[fan]

        guard maximum > 0, step > 0, rpm == 0 || (rpm >= minimum && rpm <= maximum && rpm % step == 0) else {
            return
        }

        apply(fan == 0 ? "Fan1TargetRPM" : "Fan2TargetRPM", rpm, title: fanLabels[fan])
    }

    public func resetPowerLimits() {
        apply("CPUPowerReset", 0, title: "CPU Limits")
    }

    /// Whether this Mac can keep limits: it needs a saved identity and the power loss marker.
    public var canKeepCPULimits: Bool {
        !preferenceIdentity.isEmpty && cpuLimitGuard != nil
    }

    /// Starts from the edits active now, so limits from an earlier session never come back by surprise.
    public func setKeepsCPULimits(_ keeps: Bool) {
        // A limit still being written counts as active: it is saved once firmware confirms it.
        let active = cpuPowerModified || pendingControlTargets.keys.contains { CPULimit(rawValue: $0) != nil } ||
            applyingControl.map { CPULimit(rawValue: $0) != nil } == true

        guard canKeepCPULimits, !keeps || cpuLimitGuard?.arm() == true else {
            return
        }

        var saved = loadHardwareSettings()

        if keeps {
            let limits = saved.cpuLimits?[powerProfile]?.filter { cpuLimitValues[$0.key] == $0.value } ?? [:]
            saved.cpuLimits = limits.isEmpty ? nil : [powerProfile: limits]
            cpuLimitsChecked = true
        } else {
            restoringControls.removeAll { CPULimit(rawValue: $0.0) != nil }
            queuedControls.removeAll { $0.restoring && CPULimit(rawValue: $0.key) != nil }
        }

        saved.keepsCPULimits = keeps ? true : nil
        saved.cpuLimitsStopped = nil
        storeHardwareSettings(saved)

        // Limits that stay active keep their marker until quit, as this choice may not have reached the disk yet.
        if !active {
            cpuLimitGuard?.retire()
        }

        publish(\.keepsCPULimits, keeps)
        publish(\.cpuLimitsStopped, false)
        ReYogaDiagnostics.shared.record("cpu_limits_keep_changed", ["keeps": keeps, "profile": powerProfile])
    }

    /// `profile` is the power profile the value was confirmed in, by default the current one.
    public func setPowerLimit(_ key: String, value: Int, profile: Int? = nil) {
        guard CPULimit(rawValue: key) != nil, let range = powerRanges[key],
              PowerLimitInput.isValid(String(value), range: range) else {
            return
        }

        // Marked before the write, so a cut right after it does not lead to the same limit at the next boot.
        if keepsCPULimits, cpuLimitGuard?.arm() != true {
            setKeepsCPULimits(false)
        }

        apply(key, value, title: HardwareFeatureStatus.catalog[key] ?? key, profile: profile ?? powerProfile)
    }

    public func restoreAutomaticFans() {
        pendingFanChecks.removeAll()
        apply("FanControlMode", 0, title: "Manual Fan Speed")
    }

    public func toggleConservation() {
        apply(
            "ConservationMode",
            toggledTarget("ConservationMode", isConservationOn),
            boolean: true,
            title: "Conservation"
        )
    }

    public func toggleRapidCharge() {
        apply(
            "RapidChargeMode",
            toggledTarget("RapidChargeMode", isRapidChargeOn),
            boolean: true,
            title: "Rapid Charge"
        )
    }

    public func toggleInhibitCharge() {
        guard !switchingBattery else {
            return
        }

        apply(
            "InhibitCharge",
            toggledTarget("InhibitCharge", isInhibitChargeOn),
            boolean: true,
            title: "Inhibit Charge"
        )
    }

    public func toggleForceDischarge() {
        guard !switchingBattery else {
            return
        }

        apply(
            "ForceDischarge",
            toggledTarget("ForceDischarge", isForceDischargeOn),
            boolean: true,
            title: "Force Discharge"
        )
    }

    /// Whether firmware runs Full Speed in a power profile. Where it does not, Full Speed and the
    /// curve's top point both hold the top of the firmware fan table, the same as level 7.
    public func fanFullSpeedAllowed(inProfile profile: Int) -> Bool {
        fanFullSpeedProfiles?.contains(profile) ?? true
    }

    public func toggleFanFullSpeed() {
        apply(
            "FanFullSpeed",
            toggledTarget("FanFullSpeed", isFanFullSpeedOn),
            boolean: true,
            title: "Full Speed"
        )
    }

    public func toggleAIEngine() {
        apply("AIEngine", toggledTarget("AIEngine", isAIEngineOn), title: "AI Engine")
    }

    public func toggleOverDrive() {
        apply("DisplayOverDrive", toggledTarget("DisplayOverDrive", isOverDriveOn), title: "Display Overdrive")
    }

    /// Fan ramp for the EC table curve: 0 for the firmware's, or a value the driver accepts.
    public func setFanCurveRamp(_ ramp: Int) {
        guard hasFanCurveRamp, ramp == FanCurveRamp.firmware || FanCurveRamp.choices.contains(ramp) else {
            return
        }

        apply("FanCurveRamp", ramp, title: "Fan Ramp")
    }

    public func toggleTouchpad() {
        apply("TouchpadLock", toggledTarget("TouchpadLock", isTouchpadLocked), title: "Touchpad Lock")
    }

    public func toggleYLogo() {
        guard hasYLogo
        else {
            feedback(.logoUnavailable(featureStatus["YLogoStatus"]?.reason ?? "Logo control unavailable"))

            return
        }

        if rgbMode != "Factory", rgbStatus.available {
            lighting.setLogoEnabled(!isYLogoOn)
        } else {
            if rgbStatus.available {
                lighting.releaseFactoryLighting()
            }

            apply("YLogoStatus", toggledTarget("YLogoStatus", isYLogoOn), boolean: true, title: "Logo Lighting")
        }
    }

    public func togglePortLighting() {
        apply(
            "PortLighting",
            toggledTarget("PortLighting", isPortLightingOn),
            boolean: true,
            title: "Port Lighting"
        )
    }

    public func setDetailedLogging(_ enabled: Bool) {
        guard !isShuttingDown else {
            return
        }

        detailedLogging = enabled
        loggedSnapshot = nil
        UserDefaults.standard.set(enabled, forKey: "DetailedLogging")
        let handle = service

        if handle != 0 {
            IOObjectRetain(handle)
            hardwareQueue.async { _ = sendBoolean("DetailedTelemetry", enabled, handle)
                IOObjectRelease(handle)
            }
        }

        ReYogaDiagnostics.shared.record("logging", ["detailed": enabled])
        feedback(.detailedLogging(enabled))
    }
}

// MARK: - Diagnostics

extension HardwareManager {
    public func exportDiagnostics(to output: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        guard !isShuttingDown else {
            completion(.failure(SupportError.message("App is shutting down")))

            return
        }

        guard !acpiAnalysisBusy, let identifier = exportActivity.begin("Preparing diagnostic export…") else {
            completion(.failure(SupportError.message("Another export or ACPI analysis is already running.")))

            return
        }

        HardwareDiagnosticsExporter.export(queue: hardwareQueue, to: output, capture: {
            HardwareDiagnosticsExporter.snapshot(for: self, cpuSampleTime: self.cpuSampleTime)
        }, progress: exportActivity.progress(for: identifier)) { [weak self] result in
            self?.exportActivity.finish(result, identifier: identifier)
            completion(result)
        }
    }
}

// MARK: - ACPI export

extension HardwareManager {
    public var isThinkPadDevice: Bool {
        if providerClass == "ThinkVPC" {
            return true
        }

        if providerClass == "IdeaVPC" {
            return false
        }

        let name = modelName.isEmpty ? detectedIdentity.name : modelName

        return name.contains("ThinkPad")
    }

    public var canGenerateACPIBridge: Bool {
        if providerClass == "ThinkVPC" {
            return false
        }

        if providerClass == "IdeaVPC" {
            return true
        }

        return !isThinkPadDevice
    }

    public var canGenerateThinkPadSSDT: Bool {
        service != 0 && providerClass == "ThinkVPC" && acpiAnalysisSupported && !acpiAnalysisBusy &&
            ACPIExport.acpiNamespacePath(acpiECPath) != nil &&
            ACPIExport.acpiNamespacePath(acpiHKEYPath) != nil
    }

    public func generateThinkPadSSDT(to output: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        guard canGenerateThinkPadSSDT, !exportActivity.running else {
            return
        }

        acpiAnalysis.generateThinkPadSSDT(service: service, output: output, completion: completion)
    }

    public func verifyThinkPadSSDT() {
        guard canGenerateThinkPadSSDT, !exportActivity.running else {
            return
        }

        acpiAnalysis.verifyThinkPadSSDT(service: service)
    }
}

// MARK: - UI review fixtures

#if DEBUG
    extension HardwareManager {
        func loadSensorLayoutPreview(count: Int, includesGPU: Bool = true) {
            guard ReYogaConstants.isRendering else {
                return
            }

            liveBattery = nil
            cpuTemp = count > 0 ? 54 : -1
            fan1RPM = count > 1 ? 2400 : -1
            gpuTemp = count > 2 && includesGPU ? 49 : -1
            fan2RPM = count > 3 ? 2200 : -1
            hasDualFan = count > 3
            additionalTemperatures = ["TM0P", "TM0D", "TH0a", "TH0b", "TA0P", "TPCD"].prefix(max(0, count - 4))
                .enumerated().map {
                    SMCTemperatureReader.AdditionalReading(key: $0.element, celsius: 35 + Double($0.offset))
                }
        }

        func loadUIFixture(_ props: NSDictionary) {
            stopMonitoring()
            controlsRestoreAttempted = true
            additionalTemperatures = []
            let snapshot = props.mutableCopy() as! NSMutableDictionary
            let reviewState = props["UIReview"] as? [String: Any] ?? [:]

            // Fixtures describe a driver from this release unless they set ReleaseVersion themselves.
            if snapshot["ReleaseVersion"] == nil {
                snapshot["ReleaseVersion"] = Self.appRelease
            }
            snapshot["SensorSampleTimeMS"] = reviewState["Stale"] as? Bool == true ? 0 : ProcessInfo.processInfo
                .systemUptime * 1000

            // ThinkPad fan telemetry carries its own sample time; captured registries hold the source boot's uptime.
            if var telemetry = snapshot["ThinkFanTelemetry"] as? [String: Any] {
                telemetry["SensorSampleTimeMS"] = snapshot["SensorSampleTimeMS"]
                snapshot["ThinkFanTelemetry"] = telemetry
            }

            applyPreview(HardwarePreviewSnapshot.fixture(snapshot))
            let events = providerClass == "ThinkVPC" ? thinkEvents : providerClass == "IdeaVPC" ? ideaEvents : [:]
            specialKeys.synchronize(provider: providerClass, events: events)

            guard ReYogaConstants.isRendering, let review = props["UIReview"] as? [String: Any] else {
                return
            }

            if let values = review["AdditionalTemperatures"] as? [String: Double] {
                additionalTemperatures = values.compactMap { key, value in
                    guard SMCTemperatureReader.AdditionalReading.labels[key] != nil, value.isFinite, value > 0,
                          value < 150 else {
                        return nil
                    }

                    return SMCTemperatureReader.AdditionalReading(key: key, celsius: value)
                }.sorted { $0.key < $1.key }
            }

            if let stage = review["ExportStatus"] as? String, !exportActivity.running {
                _ = exportActivity.begin(stage)
            }

            if let rgb = review["RGBAvailable"] as? Bool {
                rgbStatus = HardwareFeatureStatus(
                    available: rgb,
                    reason: review["RGBReason"] as? String ?? "",
                    backend: "USB HID"
                )
                hasRGBHardware = rgb || (review["RGBHardware"] as? Bool ?? false)
            } else if let rgbHw = review["RGBHardware"] as? Bool {
                hasRGBHardware = rgbHw
            } else if providerClass == "ThinkVPC" {
                hasRGBHardware = false
            } else if let profile = props["HardwareProfile"] as? String {
                hasRGBHardware = HardwareProfiles.hasRGBHardware(profileID: profile)
            }

            // ThinkPad fixtures review one card per fan and IdeaVPC ones the shared card.
            // MainFanControlOnly reviews fan 1 with fan 2 read-only.
            let mainFanOnly = review["MainFanControlOnly"] as? Bool == true

            if providerClass == "ThinkVPC" || thinkFanCurveSupported {
                let main = ThinkFanHelper(connection: 0, isMainFan: true)
                let secondary = ThinkFanHelper(connection: 0, isMainFan: false)
                let curve = review["ThinkCurve"] as? Bool == true

                for (fan, rpm) in [(main, fan1RPM), (secondary, fan2RPM)] {
                    fan.loadUIReview(
                        rpm: rpm,
                        curve: curve,
                        powerProfile: powerProfile,
                        level: review["FanLevel"] as? Int,
                        stopReason: review["FanCurveStopReason"] as? String ?? ""
                    )
                }

                let perFanCards = hasDualFan && !fanCurveCoversAllFans && !mainFanOnly
                installFanHelpers(main, secondary: perFanCards ? secondary : nil)
            }

            rgbMode = review["RGBMode"] as? String ?? "Factory"
            isApplying = review["Applying"] as? Bool ?? false
            applyingControl = review["ApplyingControl"] as? String
            acpiAnalysisStatus = review["ACPIStatus"] as? String ?? ""
            cpuLimitsStopped = review["CPULimitsStopped"] as? Bool ?? false

            if review["MissingDriver"] as? Bool == true {
                loadMissingDriverPreview()
            }

            if let message = review["DriverError"] as? String {
                driverState = .unavailable
                isConnected = false
                driverMessage = message
            }
        }

        private func applyPreview(_ preview: HardwarePreviewSnapshot) {
            isConnected = true
            driverState = .ready
            accept(preview.properties)

            if let reading = preview.cpu {
                cpuUsesSMC = true
                cpuTemp = reading.celsius
                cpuTemperatureSource = reading.source
            }

            if let reading = preview.gpu {
                gpuUsesSMC = true
                gpuTemp = reading.celsius
                gpuTemperatureSource = reading.source
            }

            liveBattery = preview.liveBattery
            batteryDetails = preview.batteryDetails
        }

        func loadDriverReleasePreview(_ compatibility: DriverRelease.Compatibility) {
            driverRelease = compatibility
            featureStatus = DriverRelease.gate(featureStatus, compatibility: compatibility)
        }

        func loadUnknownModelPreview() {
            modelName = "ThinkPad"
            modelNeedsOEMNames = true
        }

        func loadMissingDriverPreview() {
            stopMonitoring()
            isConnected = false
            driverState = .missing
            driverMessage = "Firmware driver unavailable. Independent battery, SMC and USB RGB functions remain accessible."
            settingsIdentityUnavailable = false
            featureStatus = [:]
            hasDualFan = false
            fanCurveCoversAllFans = false
            hasPowerProfiles = false
            powerProfilesReady = false
            adapterFullPower = nil
            hasConservation = false
            hasRapidCharge = false
            hasOverDrive = false
            hasAIEngine = false
            isAIEngineOn = false
            hasTouchpadLock = false
            hasFanCurveRamp = false
            hasYLogo = false
            hasPortLighting = false
            hasAlwaysOnUSB = false
            hasFanFullSpeed = false
            fanFullSpeedProfiles = nil
            isFanFullSpeedOn = false
            hasSpeakerMuteLED = false
            fan1RPM = -1
            fan2RPM = -1
            powerProfile = 0
            telemetryStatus = "Independent sensors"
        }

        func loadReadOnlyPreview(_ handle: io_service_t) {
            controlsRestoreAttempted = true

            guard let preview = HardwarePreviewSnapshot.readOnly(handle, temperatures: smcTemperatures) else {
                return
            }

            applyPreview(preview)
            batterySummary = liveBattery?.summary ?? ""
        }
    }
#endif

// MARK: - Hotkey permissions

extension HardwareManager {
    public func refreshPermissions() {
        hotkeyManager.refreshPermissions(
            profileID: hotkeyProfileID,
            driverReady: driverState == .ready
        )
    }
}

// MARK: - RGB lighting

extension HardwareManager {
    public func retryRGBDiscovery() {
        lighting.detect(retry: true) { [weak self] profile in self?.acceptRGBDiscovery(profile) }
    }

    private func acceptRGBDiscovery(_ profile: String?) {
        hasRGBHardware = providerClass != "ThinkVPC" &&
            (profile != nil || HardwareProfiles.hasRGBHardware(profileID: firmwareProfileID))

        if let profile = profile {
            hotkeyProfileID = profile
        }

        refreshPermissions()
    }

    public func setRGBZone(_ zone: String, color: RGBBytes) {
        lighting.setRGBZone(zone, color: color)
    }

    public func restoreRGBHardwareMode() {
        lighting.restoreRGBHardwareMode()
    }

    public func setRGBEffect(_ mode: String, colors: [String: RGBBytes]) {
        lighting.setRGBEffect(mode, colors: colors)
    }

    public func importRGBColors(from file: URL) {
        lighting.importRGBColors(from: file)
    }
}

// MARK: - Power transitions and shutdown

extension HardwareManager {
    public func prepareForSystemSleep() {
        guard !isShuttingDown else {
            return
        }

        monitoringSuspended = true
        keyMapping.prepareForSleep()
        controlCancellation.cancel()
        lastMonitoringReadTime = 0
        lighting.prepareForSleep()
        publish(\.additionalTemperatures, [])
        hardwareQueue.async { self.smcTemperatures.invalidateAdditionalTemperatures() }
        sleepGeneration &+= 1
        refreshInFlight = false
        isApplying = false
        applyingControl = nil
        pendingControlTargets.removeAll()
        queuedControls.removeAll()
        restoringControls.removeAll()
        deferredRestoreControls.removeAll()
        pendingFanChecks.removeAll()
        fanHelper?.setPollingPaused(true)
        fanHelper2?.setPollingPaused(true)
        ReYogaDiagnostics.shared.record("system_sleep", ["generation": connectionGeneration])
        stopMonitoring()
    }

    public func restoreAfterWake() {
        guard !isShuttingDown else {
            return
        }

        monitoringSuspended = false
        controlCancellation = OperationCancellation()
        lighting.restoreAfterWake()
        keyMapping.restoreAfterWake()
        fanHelper?.setPollingPaused(false)
        fanHelper2?.setPollingPaused(false)
        restoreOrigin = "wake"
        ReYogaDiagnostics.shared.record("restore_after_wake", ["generation": connectionGeneration])
        controlsRestoreAttempted = false
        aiEngineCheckedInBalanced = false
        cpuLimitsChecked = false
        powerProfileStarted = ProcessInfo.processInfo.systemUptime
        restoredPreferenceIdentity = nil

        if rgbStatus.available {
            retryRGBDiscovery()
        }

        refreshAll()
        startMonitoring()
    }

    public func shutdown() {
        guard !isShuttingDown else {
            return
        }

        isShuttingDown = true
        controlCancellation.cancel()
        connectionGeneration &+= 1
        queuedControls.removeAll()
        restoringControls.removeAll()
        deferredRestoreControls.removeAll()
        pendingFanChecks.removeAll()
        refreshInFlight = false
        isApplying = false
        applyingControl = nil
        pendingControlTargets.removeAll()
        acpiAnalysis.connectionChanged()
        fanHelper?.stopCurve(reason: .appShutdown)
        fanHelper2?.stopCurve(reason: .appShutdown)
        hotkeyManager.stop()
        lighting.beginShutdown()
        hardwareQueue.sync {
            self.lighting.shutdownOnHardwareQueue()
            self.smcTemperatures.close()
        }

        stopMonitoring()

        // Read again: a write that finished just now has not reached the published state.
        let limitsModified = service != 0 &&
            ((getProperties(service)?["CPUPowerModified"] as? Bool) ?? cpuPowerModified)

        if limitsModified && featureStatus["CPUPowerReset"]?.available == true {
            let request: NSDictionary = ["Property": "CPUPowerReset", "Value": 0, "RequestID": UUID().uuidString]
            let status = IORegistryEntrySetCFProperty(service, "ControlRequest" as CFString, request)
            ReYogaDiagnostics.shared.record("power_reset_on_quit", ["transport": status])
        }

        // Only a driver that confirms its own limits are back ends the record of a session with edited ones.
        if service != 0, (getProperties(service)?["CPUPowerModified"] as? Bool) == false {
            cpuLimitGuard?.retire()
        }

        if manualFanMode && service != 0 {
            let request: NSDictionary = ["Property": "FanControlMode", "Value": 0, "RequestID": UUID().uuidString]
            _ = IORegistryEntrySetCFProperty(service, "ControlRequest" as CFString, request)
        }
    }
}

extension HardwareManager {
    var monitoringReadings: [ThermalReading] {
        guard lastMonitoringReadTime > 0,
              ProcessInfo.processInfo.systemUptime - lastMonitoringReadTime <= 3 else {
            return []
        }

        return sensorReadings
    }

    var sensorReadings: [ThermalReading] {
        guard !isShuttingDown else {
            return []
        }

        var result: [ThermalReading] = []

        if cpuTemp.isFinite, cpuTemp > 0 {
            result.append(ThermalReading(
                id: "cpu",
                name: "CPU",
                source: cpuTemperatureSource,
                value: cpuTemp,
                unit: "°C"
            ))
        }

        if gpuTemp.isFinite, gpuTemp > 0 {
            result.append(ThermalReading(
                id: "gpu",
                name: "GPU",
                source: gpuTemperatureSource,
                value: gpuTemp,
                unit: "°C"
            ))
        }

        for (index, rpm) in [fan1RPM, fan2RPM].enumerated() where rpm >= 0 && (index == 0 || hasDualFan) {
            result.append(ThermalReading(
                id: "fan:\(index)",
                name: fanLabels.indices.contains(index) ? fanLabels[index] : localizedMessage(
                    "Fan %@",
                    String(index + 1)
                ),
                source: providerClass,
                value: Double(rpm),
                unit: "RPM"
            ))
        }

        for reading in additionalTemperatures {
            let storage = reading.source == "NVMe SMART"
            result.append(ThermalReading(
                id: (storage ? "storage:" : "smc:") + reading.key,
                name: storage ? localizedMessage("SSD %@", reading.deviceName ?? "NVMe") :
                    reading.title,
                source: reading.source + " / " + reading.key,
                value: reading.celsius,
                unit: "°C",
                sampledAt: reading.sampledAt
            ))
        }

        if let temperature = liveBattery?.temperatureCelsius, temperature.isFinite, temperature > 0 {
            result.append(ThermalReading(
                id: "battery",
                name: "Battery",
                source: liveBattery?.source ?? "",
                value: temperature,
                unit: "°C"
            ))
        }

        return result.map { reading in
            var reading = reading
            reading.generation = connectionIdentity

            if reading.sampledAt == nil {
                reading.sampledAt = lastMonitoringReadTime
            }

            return reading
        }
    }
}
