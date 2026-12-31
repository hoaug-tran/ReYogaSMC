// SPDX-License-Identifier: GPL-2.0-only
import AppKit
import Combine
import Foundation
import IOKit
import os.log

// Main-thread owner; callback contexts borrow this owner and its stable DriverEventContext.
/// Owns the user-client connection, notification ports and fan-helper sessions.
/// Main-thread lifecycle calls invalidate generations before old callbacks can publish state.
final class DriverConnection: NSObject {
    private let context = DriverEventContext()
    private let manager: HardwareManager
    private let defaults = ReYogaConstants.userDefaults
    private let prepareControls: () -> Void
    private var provider = "ReYogaSMC"
    var hide: Bool {
        defaults.bool(forKey: "HideIcon")
    }

    var hideCapslock: Bool {
        defaults.bool(forKey: "HideCapsLock")
    }

    private var driverPort: IONotificationPortRef?
    private var driverInterest: io_object_t = 0
    private var connectionGeneration: UInt64 = 0
    private var authorizationGeneration: UInt64 = 0
    private var thinkWakeObserver: NSObjectProtocol?
    private let outputMuteObserver = CoreAudioMuteObserver()
    private let inputMuteObserver = CoreAudioMuteObserver(input: true)
    private var supportsMuteLED = false
    private var supportsMicMuteLED = false
    private var fanHelper: ThinkFanHelper?
    private var fanHelper2: ThinkFanHelper?
    private var subscriptions = Set<AnyCancellable>()
    private var thinkFanAutoInitAttempted = false

    var hasConnection: Bool {
        context.service != 0 || context.connect != 0
    }

    var modifierFlags: NSEvent.ModifierFlags {
        context.modifier
    }

    // LED sync writes firmware, so a driver release that keeps controls off gets none.
    private var canSyncThinkMuteLED: Bool {
        supportsMuteLED && context.service != 0 &&
            HardwareSnapshot.isThinkMuteLEDFixupEnabled(defaults) && !driverBlocksControls
    }

    private var canSyncMicMuteLED: Bool {
        supportsMicMuteLED && context.service != 0 && !driverBlocksControls
    }

    // MARK: - Initialization

    init(manager: HardwareManager, prepareControls: @escaping () -> Void) {
        self.manager = manager
        self.prepareControls = prepareControls
        super.init()
        context.mapSoftwareEvent = { [weak self] event, data in
            guard let self = self, self.context.connect != 0,
                  SpecialKeyPolicy.defaults(provider: self.provider)[event]?[data] != nil else {
                return false
            }

            return self.manager.keyMapping.handleFirmware(KeyMappingTrigger(
                kind: .firmware,
                code: event,
                data: data,
                provider: self.provider
            ))
        }

        manager.configureThinkFanAuthorization { [weak self] in self?.initializeThinkFans() }
        manager.configureThinkMuteLEDFixup { [weak self] in self?.refreshThinkMuteLEDFixup() }
        manager.$thinkFanProtocolVersion
            .removeDuplicates()
            .sink { [weak self] version in
                guard version == 1 else {
                    return
                }

                let generation = self?.connectionGeneration
                DispatchQueue.main.async {
                    guard let self = self, generation == self.connectionGeneration else {
                        return
                    }

                    self.handleDeferredThinkFanProtocol()
                }
            }
            .store(in: &subscriptions)
    }

    // MARK: - Connection lifecycle

    func connect() {
        guard !manager.isShuttingDown else {
            return
        }

        guard context.connect == 0 else {
            return
        }

        manager.setDriverState(.checking, message: "Checking the hardware driver…")
        var iterator: io_iterator_t = 0

        guard let matching = IOServiceMatching("IOService") as NSMutableDictionary? else {
            manager.setDriverState(.unavailable, message: "Cannot allocate driver discovery request")

            return
        }

        matching[kIOPropertyMatchKey] = ["ForkName": "ReYogaSMC"]
        let result = IOServiceGetMatchingServices(kIOMasterPortDefault, matching as CFDictionary, &iterator)
        defer {
            if iterator != 0 {
                IOObjectRelease(iterator)
            }
        }

        var found = false
        var error = "ReYogaSMC.kext is required. Install the driver and its required dependencies in your bootloader, then restart macOS."

        if result == kIOReturnSuccess {
            var candidates: [io_service_t] = []

            while let service = IOIteratorNextOptional(iterator) {
                candidates.append(service)
            }

            defer { candidates.forEach { IOObjectRelease($0) } }
            candidates.sort {
                HardwareSnapshot.providerPriority(getProperties($0)?["IOClass"] as? String ?? "") >
                    HardwareSnapshot.providerPriority(getProperties($1)?["IOClass"] as? String ?? "")
            }

            for service in candidates {
                found = true

                guard let props = getProperties(service), let provider = props["IOClass"] as? String,
                      ["IdeaVPC", "ThinkVPC", "ReYogaVPC", "DYVPC", "ReYogaHIDD"].contains(provider) else {
                    if error.hasPrefix("ReYogaSMC.kext is required") {
                        error = "The kext is loaded, but no supported Lenovo firmware control interface is available. Independent SMC sensors and USB RGB remain available."
                    }

                    continue
                }

                if props["SafeMode"] as? Bool == true {
                    error = (props[
                        "SafeModeReason"
                    ] as? String) ?? "Driver safe mode is active; firmware controls are disabled"
                    continue
                }

                let protocolVersion = (props["ControlProtocolVersion"] as? Int) ?? 0

                if ["IdeaVPC", "ThinkVPC", "ReYogaVPC"].contains(provider) && protocolVersion != 1 {
                    error = "The loaded driver does not provide a compatible control protocol. Boot the matching ReYogaSMC driver and retry."
                    continue
                }

                var connection: io_connect_t = 0
                let openStatus = IOServiceOpen(service, mach_task_self_, 0, &connection)

                guard openStatus == kIOReturnSuccess else {
                    error = String(
                        format: localizedMessage(
                            "Cannot open the hardware driver (0x%08x). Check permissions and the driver log."
                        ),
                        openStatus
                    )
                    continue
                }

                let claim = IOConnectCallScalarMethod(connection, UInt32(kRYSMCUCOpen), nil, 0, nil, nil)

                guard claim == kIOReturnSuccess else {
                    error = String(
                        format: localizedMessage(
                            "The driver rejected the connection (0x%08x). Another copy of this app may already be running."
                        ),
                        claim
                    )
                    IOServiceClose(connection)
                    continue
                }

                IOObjectRetain(service)
                context.service = service
                context.connect = connection
                self.provider = provider
                supportsMuteLED = HardwareSnapshot.speakerMuteLEDSupported(providerClass: provider, properties: props)
                supportsMicMuteLED = HardwareSnapshot.micMuteLEDSupported(providerClass: provider, properties: props)
                manager.setDriverState(.ready, message: "Hardware driver ready")
                watchDriverTermination(service)
                loadConfig()
                initNotification(props["EC Capability"] as? String)

                return
            }
        } else {
            error = String(format: localizedMessage("IOKit driver discovery failed (0x%08x)."), result)
        }

        manager.setDriverState(found ? .unavailable : .missing, message: error)
        prepareControls()
    }

    private func watchDriverTermination(_ service: io_service_t) {
        guard let port = IONotificationPortCreate(kIOMasterPortDefault) else {
            ReYogaDiagnostics.shared.record("termination_watch_failed", ["reason": "Cannot create notification port"])

            return
        }

        driverPort = port

        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        let status = IOServiceAddInterestNotification(
            port,
            service,
            kIOGeneralInterest,
            { context, service, message, _ in
                guard message == ReYogaServiceTerminatedMessage(), let context = context else {
                    return
                }

                let owner = Unmanaged<DriverConnection>.fromOpaque(context).takeUnretainedValue()
                let generation = owner.connectionGeneration
                DispatchQueue.main.async {
                    guard generation == owner.connectionGeneration, owner.context.service == service else {
                        return
                    }

                    owner.manager.service = 0
                    owner.close()
                    owner.manager.setDriverState(
                        .unavailable,
                        message: "The hardware driver disconnected. Retry the connection or restart with the matching kext."
                    )
                }
            },
            Unmanaged.passUnretained(self).toOpaque(),
            &driverInterest
        )

        if status != kIOReturnSuccess {
            ReYogaDiagnostics.shared.record("termination_watch_failed", ["status": status])
            IONotificationPortDestroy(port)
            driverPort = nil
        }
    }

    func close() {
        manager.specialKeys.disconnect()
        connectionGeneration &+= 1
        thinkFanAutoInitAttempted = false
        manager.setFirmwareEventsUnavailable(false)
        manager.setThinkFanAuthorization(busy: false)

        if manager.service != 0 {
            manager.service = 0
        }

        fanHelper?.setPollingPaused(true)
        fanHelper2?.setPollingPaused(true)
        fanHelper?.stopCurve(reason: .connectionClosed)
        fanHelper2?.stopCurve(reason: .connectionClosed)

        if driverInterest != 0 {
            IOObjectRelease(driverInterest)
            driverInterest = 0
        }

        if let port = driverPort {
            IONotificationPortDestroy(port)
            driverPort = nil
        }

        if let source = context.notificationSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }

        if let port = context.notificationPort {
            CFMachPortInvalidate(port)
        }

        context.notificationSource = nil
        context.notificationPort = nil
        manager.installFanHelpers(nil, secondary: nil)
        fanHelper = nil
        fanHelper2 = nil

        if let observer = thinkWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }

        thinkWakeObserver = nil
        supportsMuteLED = false
        supportsMicMuteLED = false
        outputMuteObserver.stop()
        inputMuteObserver.stop()
        resetMuteLEDStatusCache()
        resetMicMuteLEDStatusCache()

        if context.connect != 0 {
            _ = IOConnectCallScalarMethod(context.connect, UInt32(kRYSMCUCClose), nil, 0, nil, nil)
            IOServiceClose(context.connect)
            context.connect = 0
        }

        if context.service != 0 {
            IOObjectRelease(context.service)
            context.service = 0
        }
    }

    // MARK: - Event delivery

    func updateModifierFlags(_ flags: NSEvent.ModifierFlags) {
        context.modifier = flags
    }

    func configureEventActions(
        showSettings: @escaping () -> Void,
        toggleControls: @escaping () -> Void,
        refreshHardware: @escaping () -> Void
    ) {
        context.showSettings = showSettings
        context.toggleControls = toggleControls
        context.refreshHardware = refreshHardware
    }

    private func initNotification(_ ECCap: String?) {
        manager.service = context.service
        var isOpen = false

        switch provider {
        case "IdeaVPC":
            context.events = ideaEvents
            isOpen = registerNotification(context)
            prepareControls()
            ensureThinkWakeObserver()
            syncThinkMuteLEDObserver()

            if canSyncMicMuteLED {
                micMuteLEDHelper(context.service)
            }

            if canSyncThinkMuteLED {
                muteLEDHelper(context.service)
            }

        case "ThinkVPC":
            context.events = thinkEvents
            isOpen = registerNotification(context)
            thinkWakeup()

            if !defaults.bool(forKey: "DisableFan") {
                if ECCap == "RW", getNumber("ThinkFanProtocolVersion", context.service) == 1 {
                    if isOpen {
                        thinkFanAutoInitAttempted = true
                        initializeThinkFans()
                    }
                } else {
                    showOSD("ECAccessUnavailable")
                }
            }

            ensureThinkWakeObserver()
            syncThinkMuteLEDObserver()
        case "ReYogaVPC":
            isOpen = registerNotification(context)
            prepareControls()
        case "ReYogaHIDD":
            context.events = HIDDEvents
            isOpen = registerNotification(context)
            os_log("Skip loadEvents", type: .info)
        case "DYVPC":
            if getNumber("ControlProtocolVersion", context.service) == 1 {
                prepareControls()
            } else {
                manager.setDriverState(
                    .unavailable,
                    message: "This driver provider has no compatible control protocol."
                )
                prepareControls()
            }

        default:
            os_log("Unknown class", type: .error)
        }

        manager.installFanHelpers(fanHelper, secondary: fanHelper2)
        manager.setFirmwareEventsUnavailable(!isOpen && provider != "DYVPC")

        if isOpen && !["ReYogaHIDD", "ReYogaVPC"].contains(provider) {
            loadEvents(&context.events)
        } else if !isOpen && provider != "DYVPC" {
            ReYogaDiagnostics.shared.record(
                "firmware_notifications_unavailable",
                ["provider": provider, "reason": "Notification registration failed"]
            )
        }

        synchronizeSpecialKeys()
    }

    private func synchronizeSpecialKeys() {
        guard context.connect != 0, context.notificationPort != nil else {
            manager.specialKeys.disconnect()

            return
        }

        manager.specialKeys.synchronize(provider: provider, events: context.events)
    }

    private func ensureThinkWakeObserver() {
        guard thinkWakeObserver == nil else {
            return
        }

        // Fan helpers need wake handling to consume curve resume and recovery, LEDs or not.
        let fanProtocol = getNumber("ThinkFanProtocolVersion", context.service) == 1

        if provider == "ThinkVPC" || fanProtocol || supportsMuteLED || supportsMicMuteLED {
            thinkWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil,
                queue: .main
            ) { [weak self] _ in self?.thinkWakeup() }
        }
    }

    // MARK: - ThinkPad fan authorization

    private func handleDeferredThinkFanProtocol() {
        guard !manager.isShuttingDown, context.connect != 0, context.service != 0 else {
            return
        }

        guard getNumber("ThinkFanProtocolVersion", context.service) == 1 else {
            return
        }

        ensureThinkWakeObserver()

        // The fan keys use the settings identity, which is final only after profile matching.
        guard !getBoolean("ProfileMatchPending", context.service) else {
            return
        }

        guard !thinkFanAutoInitAttempted, fanHelper == nil, !manager.thinkFanAuthorizationBusy,
              context.notificationPort != nil else {
            return
        }

        thinkFanAutoInitAttempted = true
        initializeThinkFans()
    }

    /// ThinkPads drive the HFSP byte through EC helpers; IdeaVPC advertises a curve backend instead.
    private var thinkFanBackendAvailable: Bool {
        switch provider {
        case "ThinkVPC":
            return getString("EC Capability", context.service) == "RW"
        case "IdeaVPC":
            return getBoolean("CustomFanCurve", context.service)
        default:
            return false
        }
    }

    private func initializeThinkFans() {
        guard !manager.isShuttingDown, !manager.thinkFanAuthorizationBusy, fanHelper == nil,
              context.connect != 0, context.service != 0,
              !defaults.bool(forKey: "DisableFan"),
              !getBoolean("ProfileMatchPending", context.service),
              thinkFanBackendAvailable,
              getNumber("ThinkFanProtocolVersion", context.service) == 1 else {
            return
        }

        let generation = connectionGeneration
        let authorization = authorizationGeneration
        let finish: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self = self, generation == self.connectionGeneration,
                  authorization == self.authorizationGeneration, self.context.connect != 0,
                  !self.manager.isShuttingDown else {
                return
            }

            switch result {
            case .failure(let error):
                self.manager.setThinkFanAuthorization(busy: false, error: error.localizedDescription)
                ReYogaDiagnostics.shared.record(
                    "think_fan_authorization",
                    ["authorized": false, "error": error.localizedDescription]
                )
            case .success:
                self.manager.setThinkFanAuthorization(busy: false)
                ReYogaDiagnostics.shared.record("think_fan_authorization", ["authorized": true])
                self.fanHelper = self.makeThinkFan(main: true)

                if getBoolean("Dual fan", self.context.service), self.defaults.bool(forKey: "SecondThinkFan") {
                    self.fanHelper2 = self.makeThinkFan(main: false)
                }

                self.manager.installFanHelpers(self.fanHelper, secondary: self.fanHelper2)
            }
        }

        let version = getNumber("ThinkFanAuthorizationVersion", context.service)

        if version == -1 {
            finish(.success(()))

            return
        } // Older kexts retain their existing access policy.

        guard version == Int(kRYSMCFanAuthorizationVersion) else {
            finish(.failure(SupportError.message("Update the app and kext to use compatible fan authorization.")))

            return
        }

        manager.setThinkFanAuthorization(busy: true)
        FanAuthorization.authorize(service: context.service, isCurrent: { [weak self] in
            guard let self = self else {
                return false
            }

            return generation == self.connectionGeneration && authorization == self.authorizationGeneration &&
                self.context.connect != 0 && !self.manager.isShuttingDown
        }, completion: finish)
    }

    private func makeThinkFan(main: Bool) -> ThinkFanHelper {
        let key = fanPreferenceKey(main ? "FanLevel" : "Fan2Level")
        let curveKey = fanPreferenceKey(main ? "FanCurve" : "Fan2Curve")
        let kindKey = fanPreferenceKey(main ? "FanLevelKind" : "Fan2LevelKind")
        let saveKind: () -> Void = { [defaults, service = context.service] in
            if let kindKey = kindKey, let properties = getProperties(service) {
                defaults.set(ThinkFanCurvePolicy.levelKind(properties), forKey: kindKey)
            }
        }

        if curveKey == nil {
            ReYogaDiagnostics.shared.record(
                "preference_save_skipped",
                ["property": main ? "FanCurve" : "Fan2Curve", "reason": "Hardware identity unavailable"]
            )
        }
        let fan = ThinkFanHelper(
            connection: context.connect,
            isMainFan: main,
            feedback: HardwareFeedbackPresenter.show,
            saveStartupMode: { [defaults] mode in
                if let key = key {
                    defaults.set(Int(mode), forKey: key)
                    saveKind()
                }
            },
            saveCurveMode: { [defaults, weak manager] enabled in
                // The first confirmed curve write replaces a saved fan RPM.
                if enabled {
                    manager?.forgetFanTargets()
                }

                if let curveKey = curveKey {
                    defaults.set(enabled, forKey: curveKey)
                }

                if enabled {
                    saveKind()
                }
            },
            blocksWrites: { [weak self] in
                self?.driverBlocksControls ?? true
            }
        )
        restoreFanMode(fan)

        return fan
    }

    private func restoreFanMode(_ fan: ThinkFanHelper) {
        let generation = connectionGeneration
        fan.startupRestorePending = true
        fan.update { [weak self, weak fan] in
            guard let self = self, let fan = fan, generation == self.connectionGeneration,
                  !self.manager.isShuttingDown,
                  fan === (fan.main ? self.fanHelper : self.fanHelper2) else {
                return
            }

            fan.startupRestorePending = false

            guard self.defaults.bool(forKey: "SaveFanLevel"),
                  let properties = getProperties(self.context.service) else {
                return
            }

            let kind = self.fanPreferenceKey(fan.main ? "FanLevelKind" : "Fan2LevelKind")
                .flatMap { self.defaults.string(forKey: $0) }
            let curve = self.fanPreferenceKey(fan.main ? "FanCurve" : "Fan2Curve")
                .map { self.defaults.bool(forKey: $0) } == true
            let number = self.fanPreferenceKey(fan.main ? "FanLevel" : "Fan2Level")
                .flatMap { self.defaults.object(forKey: $0) as? NSNumber }
            let level: UInt8? = number.flatMap {
                CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite &&
                    $0.doubleValue == Double($0.intValue) ? UInt8(exactly: $0.intValue) : nil
            }

            guard curve || level != nil else {
                return
            }

            let automatic = !curve && level.map { ThinkFanLevel.isAuto(Int($0)) } == true

            guard automatic || ThinkFanCurvePolicy.restores(curve: curve, savedKind: kind, properties) else {
                ReYogaDiagnostics.shared.record(
                    "preference_restore_skipped",
                    [
                        "property": curve ? "FanCurve" : "FanLevel",
                        "reason": "Saved for another fan control",
                        "saved": kind ?? "none",
                        "current": ThinkFanCurvePolicy.levelKind(properties)
                    ]
                )

                return
            }

            if curve {
                fan.requestCurveResume()
            } else if let level = level {
                fan.setFanLevel(level, remember: false)
            }
        }
    }

    // MARK: - Saved settings

    /// Driver AutoBacklight policy bitmask (bits 0-4, see ReYogaVPC.hpp), saved and restored as-is.
    private static let autoBacklightKey = "AutoBacklight"
    private static let autoBacklightRange = 0 ... 0x1f

    /// Read from the driver at each use, so a write never depends on when the manager last refreshed.
    private var driverBlocksControls: Bool {
        let driver = getProperties(context.service)?["ReleaseVersion"] as? String

        return DriverRelease.compatibility(app: HardwareManager.appRelease, driver: driver).blocksControls
    }

    private func loadConfig() {
        if defaults.object(forKey: "StartAtLogin") == nil {
            os_log("First launch", type: .info)
            defaults.setValue(false, forKey: "StartAtLogin")
        }

        if !Bundle.main.bundlePath.hasPrefix("/Applications") {
            showOSD("MoveApp")
        }

        let key = Self.autoBacklightKey

        if defaults.object(forKey: key) != nil, !driverBlocksControls {
            if let value = defaults.object(forKey: key) as? Int, Self.autoBacklightRange.contains(value) {
                _ = sendNumber(key, value, context.service)
            } else {
                defaults.removeObject(forKey: key)
                ReYogaDiagnostics.shared.record(
                    "preference_restore_skipped",
                    ["property": key, "reason": "Invalid saved value"]
                )
            }
        }
    }

    private func fanPreferenceKey(_ name: String) -> String? {
        guard let properties = getProperties(context.service) else {
            return nil
        }

        let identity = HardwareSnapshot.preferenceIdentity(properties)

        guard !identity.isEmpty else {
            return nil
        }

        return SavedHardwareSettings.fanModeKey(identity, name)
    }

    func saveConfig() {
        guard context.service != 0 else {
            return
        }

        if !context.events.isEmpty,
           Bundle.main.bundlePath.hasPrefix("/Applications"),
           !["ReYogaHIDD", "ReYogaVPC"].contains(provider) {
            saveEvents(context.events)
        }

        let value = getNumber(Self.autoBacklightKey, context.service)

        if Self.autoBacklightRange.contains(value) {
            defaults.set(value, forKey: Self.autoBacklightKey)
        }
    }

    func resetShortcutsToDefaults() {
        manager.keyMapping.reset()
        resetDefaultEvents(&context.events, ioClass: provider)
        saveEvents(context.events)
        synchronizeSpecialKeys()
    }

    // MARK: - Power transitions

    func prepareForSleep() {
        authorizationGeneration &+= 1

        if manager.thinkFanAuthorizationBusy {
            manager.setThinkFanAuthorization(
                busy: false,
                error: "Fan authorization was interrupted by sleep. Retry authorization."
            )
        }

        let save = defaults.bool(forKey: "SaveFanLevel")
        fanHelper?.prepareForSleep(savePreference: save)
        fanHelper2?.prepareForSleep(savePreference: save)
        manager.prepareForSystemSleep()
    }

    @objc private func thinkWakeup() {
        if canSyncMicMuteLED {
            inputMuteObserver.refreshDevice()
            micMuteLEDHelper(context.service)
        }

        if canSyncThinkMuteLED {
            outputMuteObserver.refreshDevice()
            muteLEDHelper(context.service)
        }

        for fan in [fanHelper, fanHelper2].compactMap({ $0 }) {
            let recovering = fan.curveRecoveryPending

            if recovering {
                fan.recoverAutomaticForWake()
            }

            if fan.startupRestorePending {
                fan.resumeCurveAfterWake = false
                fan.setPollingPaused(false)
                restoreFanMode(fan)
            } else if fan.resumeCurveAfterWake {
                fan.resumeCurveAfterWake = false
                fan.requestCurveResume()
            } else if recovering {
                continue
            } else if defaults.bool(forKey: "SaveFanLevel") {
                fan.setFanLevel(fan.persistedLevel, remember: false)
            } else {
                fan.setFanLevel(remember: false)
            }
        }
    }

    // MARK: - Mute LED synchronization

    func refreshThinkMuteLEDFixup() {
        guard supportsMuteLED, context.service != 0 else {
            return
        }

        syncThinkMuteLEDObserver()

        if canSyncThinkMuteLED {
            muteLEDHelper(context.service)
        } else {
            resetMuteLEDStatusCache()
        }
    }

    private func syncThinkMuteLEDObserver() {
        if canSyncThinkMuteLED {
            outputMuteObserver.start { [weak self] in
                guard let self = self, self.canSyncThinkMuteLED else {
                    return
                }

                muteLEDHelper(self.context.service, false)
            }
        } else {
            outputMuteObserver.stop()
        }

        if canSyncMicMuteLED {
            inputMuteObserver.start { [weak self] in
                guard let self = self, self.canSyncMicMuteLED else {
                    return
                }

                micMuteLEDHelper(self.context.service, false)
            }
        } else {
            inputMuteObserver.stop()
        }
    }
}
