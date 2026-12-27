// SPDX-License-Identifier: GPL-2.0-only
import Foundation
#if canImport(AppKit)
    import AppKit
#endif
#if canImport(ApplicationServices)
    import ApplicationServices
#endif
#if canImport(IOKit)
    import IOKit
    import IOKit.hid
#endif
#if canImport(Carbon)
    import Carbon
#endif

// Main-thread public API; a dedicated worker CFRunLoop owns the CGEventTap, optional passive
// IOHIDManager, health timer, and KeyMappingState. Zero preferences I/O, diagnostics, or UI in callbacks.
final class KeyMappingEngine {
    /// App-generated CGEvent source tag ("RYK") used to bypass remapping and prevent feedback loops.
    static let syntheticEventTag: Int64 = 0x52594b

    var onOutput: ((KeyMappingOutput) -> Void)?
    var onCapture: ((KeyMappingTrigger) -> Void)?
    var onCaptureCancellation: (() -> Void)?
    var onState: ((Bool, String) -> Void)?

    private var generation: UInt64 = 0
    private var runningState = false
    private var currentCaptureToken: UInt64?
    private var activeSession: WorkerSession?

    var isRunning: Bool {
        runningState
    }

    func start(configuration: KeyMappingConfiguration) {
        stop()
        generation &+= 1
        currentCaptureToken = configuration.captureToken
        let session = WorkerSession(engine: self, generation: generation, initialConfiguration: configuration)
        activeSession = session
        session.launch()
    }

    func update(configuration: KeyMappingConfiguration) {
        currentCaptureToken = configuration.captureToken
        activeSession?.enqueueConfiguration(configuration)
    }

    func stop() {
        generation &+= 1
        currentCaptureToken = nil
        runningState = false

        guard let session = activeSession else {
            return
        }

        activeSession = nil
        session.stopAndDrain(timeoutSeconds: 1.0)
    }

    deinit {
        stop()
    }

    fileprivate func deliverState(_ running: Bool, message: String, generation: UInt64, cancelCapture: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.generation == generation else {
                return
            }

            self.runningState = running

            if !running {
                self.activeSession = nil
            }

            if cancelCapture {
                self.currentCaptureToken = nil
                self.onCaptureCancellation?()
            }

            self.onState?(running, message)
        }
    }

    fileprivate func deliverOutput(_ output: KeyMappingOutput, generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.generation == generation, self.runningState else {
                return
            }

            self.onOutput?(output)
        }
    }

    fileprivate func deliverCapture(_ trigger: KeyMappingTrigger, token: UInt64?, generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.generation == generation, self.runningState else {
                return
            }

            guard token != nil, self.currentCaptureToken == token else {
                return
            }

            self.onCapture?(trigger)
        }
    }

    static func isSecureInputEnabled() -> Bool {
        #if canImport(Carbon)
            return IsSecureEventInputEnabled()
        #else
            return false
        #endif
    }

    static func effectiveModifiers(eventFlagsRaw: UInt64, physicalFnDown: Bool) -> UInt64 {
        var modifiers = eventFlagsRaw & KeyMappingModifiers.standard

        if physicalFnDown {
            modifiers |= KeyMappingModifiers.physicalFn
        }

        return modifiers
    }
}

private final class WorkerSession {
    /// Carbon keycode 63 is physical Fn; NSEvent type 14/subtype 8 identify NX auxiliary media-button events.
    private static let physicalFnKeyCode: Int64 = 63
    private static let nxSystemDefinedTypeRaw: UInt32 = 14
    private static let nxAuxControlButtonsSubtype: Int16 = 8

    private weak var engine: KeyMappingEngine?
    private let generation: UInt64

    private let stateLock = NSLock()
    private var pendingConfiguration: KeyMappingConfiguration?
    private var stopRequested = false
    private var workerRunLoop: CFRunLoop?
    private var wakeupSource: CFRunLoopSource?

    private let exitSemaphore = DispatchSemaphore(value: 0)
    private var thread: Thread?

    // Worker-thread-only state (never accessed from main thread after launch).
    private var mappingState: KeyMappingState
    private var physicalFnDown = false
    private var secureInputObserved = false
    private var hidActive = false
    #if canImport(ApplicationServices)
        private var tap: CFMachPort?
        private var tapSource: CFRunLoopSource?
        private var healthTimer: CFRunLoopTimer?
    #endif
    #if canImport(IOKit)
        private var hidManager: IOHIDManager?
    #endif

    init(engine: KeyMappingEngine, generation: UInt64, initialConfiguration: KeyMappingConfiguration) {
        self.engine = engine
        self.generation = generation
        self.mappingState = KeyMappingState(configuration: initialConfiguration)
    }

    func launch() {
        let worker = Thread { [self] in
            self.runWorker()
        }

        worker.name = "org.reyogasmc.key-mapping"
        worker.qualityOfService = .userInteractive
        self.thread = worker
        worker.start()
    }

    func enqueueConfiguration(_ configuration: KeyMappingConfiguration) {
        let runLoop: CFRunLoop?
        let source: CFRunLoopSource?
        stateLock.lock()
        pendingConfiguration = configuration
        runLoop = workerRunLoop
        source = wakeupSource
        stateLock.unlock()

        if let source = source {
            CFRunLoopSourceSignal(source)
        }

        if let runLoop = runLoop {
            CFRunLoopWakeUp(runLoop)
        }
    }

    func stopAndDrain(timeoutSeconds: Double) {
        let runLoop: CFRunLoop?
        let source: CFRunLoopSource?
        stateLock.lock()
        stopRequested = true
        runLoop = workerRunLoop
        source = wakeupSource
        stateLock.unlock()

        if let source = source {
            CFRunLoopSourceSignal(source)
        }

        if let runLoop = runLoop {
            CFRunLoopWakeUp(runLoop)
            CFRunLoopStop(runLoop)
        }

        // Wait boundedly without holding any locks so serialized callbacks drain cleanly.
        _ = exitSemaphore.wait(timeout: .now() + timeoutSeconds)
    }

    private func isStopRequested() -> Bool {
        stateLock.lock()
        let flag = stopRequested
        stateLock.unlock()

        return flag
    }

    private func runWorker() {
        defer {
            cleanupWorkerResources()
            exitSemaphore.signal()
        }

        guard !isStopRequested() else {
            return
        }

        #if canImport(ApplicationServices) && canImport(IOKit)
            guard AXIsProcessTrusted() else {
                engine?.deliverState(
                    false,
                    message: "Enable Accessibility for ReYogaSMC to use Function Key Mapping.",
                    generation: generation
                )

                return
            }

            guard let currentRunLoop = CFRunLoopGetCurrent() else {
                engine?.deliverState(
                    false,
                    message: "Failed to initialize keyboard mapping run loop.",
                    generation: generation
                )

                return
            }

            let selfPointer = Unmanaged.passUnretained(self).toOpaque()

            var sourceContext = CFRunLoopSourceContext(
                version: 0,
                info: selfPointer,
                retain: nil,
                release: nil,
                copyDescription: nil,
                equal: nil,
                hash: nil,
                schedule: nil,
                cancel: nil,
                perform: { info in
                    guard let info = info else {
                        return
                    }

                    let session = Unmanaged<WorkerSession>.fromOpaque(info).takeUnretainedValue()
                    session.drainPendingConfiguration()
                }
            )

            guard let wakeup = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &sourceContext) else {
                engine?.deliverState(
                    false,
                    message: "Failed to initialize keyboard mapping run loop.",
                    generation: generation
                )

                return
            }

            CFRunLoopAddSource(currentRunLoop, wakeup, .commonModes)

            stateLock.lock()
            let alreadyStopped = stopRequested

            if !alreadyStopped {
                workerRunLoop = currentRunLoop
                wakeupSource = wakeup
            }

            stateLock.unlock()

            if alreadyStopped {
                CFRunLoopRemoveSource(currentRunLoop, wakeup, .commonModes)
                CFRunLoopSourceInvalidate(wakeup)

                return
            }

            let mask: CGEventMask =
                (CGEventMask(1) << CGEventType.keyDown.rawValue) |
                (CGEventMask(1) << CGEventType.keyUp.rawValue) |
                (CGEventMask(1) << CGEventType.flagsChanged.rawValue) |
                (CGEventMask(1) << Self.nxSystemDefinedTypeRaw)

            guard let createdTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, info in
                    guard let info = info else {
                        return Unmanaged.passUnretained(event)
                    }

                    let session = Unmanaged<WorkerSession>.fromOpaque(info).takeUnretainedValue()

                    return session.handleEventTap(type: type, event: event)
                },
                userInfo: selfPointer
            ) else {
                engine?.deliverState(
                    false,
                    message: "macOS denied the keyboard event tap. Check Accessibility permission.",
                    generation: generation
                )

                return
            }

            self.tap = createdTap

            guard let createdTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0) else {
                engine?.deliverState(
                    false,
                    message: "Failed to initialize keyboard mapping run loop.",
                    generation: generation
                )

                return
            }

            self.tapSource = createdTapSource
            CFRunLoopAddSource(currentRunLoop, createdTapSource, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: true)

            // Optional passive HID listener for non-OS-translated consumer usages (no seizure).
            if CGPreflightListenEventAccess() {
                let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
                IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: kHIDPage_Consumer] as CFDictionary)
                IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
                    guard result == kIOReturnSuccess, let context = context else {
                        return
                    }

                    let session = Unmanaged<WorkerSession>.fromOpaque(context).takeUnretainedValue()
                    session.handleHIDInput(value: value)
                }, selfPointer)
                IOHIDManagerScheduleWithRunLoop(manager, currentRunLoop, CFRunLoopMode.commonModes.rawValue)
                let opened = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

                if opened == kIOReturnSuccess {
                    self.hidManager = manager
                    self.hidActive = true
                } else {
                    IOHIDManagerUnscheduleFromRunLoop(manager, currentRunLoop, CFRunLoopMode.commonModes.rawValue)
                    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
                    self.hidActive = false
                }
            } else {
                self.hidActive = false
            }

            var timerContext = CFRunLoopTimerContext(
                version: 0,
                info: selfPointer,
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            if let timer = CFRunLoopTimerCreate(
                kCFAllocatorDefault,
                CFAbsoluteTimeGetCurrent() + 2.0,
                2.0,
                0,
                0,
                { _, info in
                    guard let info = info else {
                        return
                    }

                    let session = Unmanaged<WorkerSession>.fromOpaque(info).takeUnretainedValue()
                    session.checkHealth()
                },
                &timerContext
            ) {
                self.healthTimer = timer
                CFRunLoopAddTimer(currentRunLoop, timer, .commonModes)
            }

            drainPendingConfiguration()

            if isStopRequested() {
                return
            }

            secureInputObserved = KeyMappingEngine.isSecureInputEnabled()
            engine?.deliverState(
                true,
                message: activeStatusMessage(),
                generation: generation,
                cancelCapture: secureInputObserved
            )
            CFRunLoopRun()
        #else
            engine?.deliverState(
                false,
                message: "Keyboard event tap is only supported on macOS.",
                generation: generation
            )
        #endif
    }

    private func drainPendingConfiguration() {
        let next: KeyMappingConfiguration?
        let shouldStop: Bool
        stateLock.lock()
        next = pendingConfiguration
        pendingConfiguration = nil
        shouldStop = stopRequested
        stateLock.unlock()

        if shouldStop {
            if let rl = CFRunLoopGetCurrent() {
                CFRunLoopStop(rl)
            }

            return
        }

        if let config = next {
            mappingState.apply(config)
        }
    }

    private func activeStatusMessage() -> String {
        if secureInputObserved {
            return "Active (paused by macOS Secure Input)."
        }

        if hidActive {
            return "Active (Keyboard, Media, and observe-only HID)."
        }

        return "Active (Keyboard and Media; grant Input Monitoring for observe-only HID keys)."
    }

    #if canImport(ApplicationServices)
        private func checkHealth() {
            guard !isStopRequested() else {
                if let rl = CFRunLoopGetCurrent() {
                    CFRunLoopStop(rl)
                }

                return
            }

            guard AXIsProcessTrusted() else {
                stopForFailure("Accessibility permission was revoked. Function Key Mapping stopped.")

                return
            }

            if let tap = tap, !CGEvent.tapIsEnabled(tap: tap) {
                stopForFailure("macOS disabled the keyboard event tap. Re-enable Function Key Mapping.")

                return
            }

            let secure = KeyMappingEngine.isSecureInputEnabled()

            if secure != secureInputObserved {
                secureInputObserved = secure
                physicalFnDown = false
                mappingState.reset()
                engine?.deliverState(
                    true,
                    message: activeStatusMessage(),
                    generation: generation,
                    cancelCapture: secureInputObserved
                )
            }
        }

        private func stopForFailure(_ message: String) {
            stateLock.lock()
            stopRequested = true
            stateLock.unlock()
            engine?.deliverState(false, message: message, generation: generation)

            if let rl = CFRunLoopGetCurrent() {
                CFRunLoopStop(rl)
            }
        }

        private func handleEventTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                guard AXIsProcessTrusted() else {
                    stopForFailure("Accessibility permission was revoked. Function Key Mapping stopped.")

                    return Unmanaged.passUnretained(event)
                }

                if type == .tapDisabledByUserInput {
                    stopForFailure("Keyboard event tap was disabled by macOS. Re-enable Function Key Mapping.")

                    return Unmanaged.passUnretained(event)
                }

                if let tap = tap {
                    physicalFnDown = false
                    mappingState.reset()
                    CGEvent.tapEnable(tap: tap, enable: true)

                    if !CGEvent.tapIsEnabled(tap: tap) {
                        stopForFailure("Keyboard event tap timed out and could not be re-enabled.")
                    }
                }

                return Unmanaged.passUnretained(event)
            }

            guard !isStopRequested() else {
                return Unmanaged.passUnretained(event)
            }

            if KeyMappingEngine.isSecureInputEnabled() {
                if !secureInputObserved {
                    secureInputObserved = true
                    physicalFnDown = false
                    mappingState.reset()
                    engine?.deliverState(
                        true,
                        message: activeStatusMessage(),
                        generation: generation,
                        cancelCapture: true
                    )
                }

                return Unmanaged.passUnretained(event)
            } else if secureInputObserved {
                secureInputObserved = false
                physicalFnDown = false
                mappingState.reset()
                engine?.deliverState(true, message: activeStatusMessage(), generation: generation)
            }

            let synthetic = event.getIntegerValueField(.eventSourceUserData) == KeyMappingEngine.syntheticEventTag

            if synthetic {
                return Unmanaged.passUnretained(event)
            }

            if type == .flagsChanged {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

                if keyCode == Self.physicalFnKeyCode {
                    physicalFnDown = event.flags.contains(.maskSecondaryFn)
                }

                return Unmanaged.passUnretained(event)
            }

            if type == .keyDown || type == .keyUp {
                let rawCode = event.getIntegerValueField(.keyboardEventKeycode)

                guard rawCode >= 0 && rawCode <= 127 else {
                    return Unmanaged.passUnretained(event)
                }

                let down = (type == .keyDown)
                let isRepeat = down && (event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                let modifiers = KeyMappingEngine.effectiveModifiers(
                    eventFlagsRaw: event.flags.rawValue,
                    physicalFnDown: physicalFnDown
                )
                let trigger = KeyMappingTrigger(kind: .key, code: UInt32(rawCode), modifiers: modifiers)
                let decision = mappingState.process(trigger: trigger, down: down, repeat: isRepeat, synthetic: false)
                dispatchDecision(decision)

                return decision.consume ? nil : Unmanaged.passUnretained(event)
            }

            if type.rawValue == Self.nxSystemDefinedTypeRaw {
                #if canImport(AppKit)
                    guard let nsEvent = NSEvent(cgEvent: event),
                          nsEvent.subtype.rawValue == Self.nxAuxControlButtonsSubtype else {
                        return Unmanaged.passUnretained(event)
                    }

                    let data1 = nsEvent.data1
                    let mediaCode = UInt32((data1 & 0xFFFF_0000) >> 16)
                    let keyFlags = data1 & 0x0000_FFFF
                    let keyState = (keyFlags & 0xFF00) >> 8

                    guard keyState == 0xA || keyState == 0xB else {
                        return Unmanaged.passUnretained(event)
                    }

                    let down = (keyState == 0xA)
                    let isRepeat = down && ((keyFlags & 0x1) != 0)
                    let trigger = KeyMappingTrigger(kind: .media, code: mediaCode)
                    let decision = mappingState.process(
                        trigger: trigger,
                        down: down,
                        repeat: isRepeat,
                        synthetic: false
                    )
                    dispatchDecision(decision)

                    return decision.consume ? nil : Unmanaged.passUnretained(event)
                #else
                    return Unmanaged.passUnretained(event)
                #endif
            }

            return Unmanaged.passUnretained(event)
        }
    #endif

    #if canImport(IOKit)
        private func handleHIDInput(value: IOHIDValue) {
            guard !isStopRequested(), !KeyMappingEngine.isSecureInputEnabled(),
                  IOHIDValueGetIntegerValue(value) != 0 else {
                return
            }

            let element = IOHIDValueGetElement(value)

            guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_Consumer) else {
                return
            }

            let usage = IOHIDElementGetUsage(element)

            guard usage >= 1 && usage <= 0xFFFF else {
                return
            }
            // Do not dispatch passive HID for consumer usages already translated to NX_SYSDEFINED media.
            guard !KeyMappingTrigger.osTranslatedConsumerUsages.contains(usage) else {
                return
            }

            let trigger = KeyMappingTrigger(kind: .hid, code: usage)
            let decision = mappingState.process(trigger: trigger, down: true, repeat: false, synthetic: false)
            dispatchDecision(decision)
        }
    #endif

    private func dispatchDecision(_ decision: KeyMappingDecision) {
        if let captured = decision.captured {
            engine?.deliverCapture(captured, token: decision.captureToken, generation: generation)
        }

        if let output = decision.output {
            engine?.deliverOutput(output, generation: generation)
        }
    }

    private func cleanupWorkerResources() {
        let currentRunLoop = CFRunLoopGetCurrent()

        stateLock.lock()
        let wakeup = wakeupSource
        workerRunLoop = nil
        wakeupSource = nil
        stateLock.unlock()

        #if canImport(ApplicationServices)
            if let timer = healthTimer {
                CFRunLoopTimerInvalidate(timer)

                if let rl = currentRunLoop {
                    CFRunLoopRemoveTimer(rl, timer, .commonModes)
                }

                healthTimer = nil
            }

            if let tap = tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
                self.tap = nil
            }

            if let source = tapSource {
                if let rl = currentRunLoop {
                    CFRunLoopRemoveSource(rl, source, .commonModes)
                }

                CFRunLoopSourceInvalidate(source)
                self.tapSource = nil
            }
        #endif

        #if canImport(IOKit)
            if let manager = hidManager {
                if let rl = currentRunLoop {
                    IOHIDManagerUnscheduleFromRunLoop(manager, rl, CFRunLoopMode.commonModes.rawValue)
                }

                IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
                self.hidManager = nil
                self.hidActive = false
            }
        #endif

        if let wakeup = wakeup {
            if let rl = currentRunLoop {
                CFRunLoopRemoveSource(rl, wakeup, .commonModes)
            }

            CFRunLoopSourceInvalidate(wakeup)
        }

        physicalFnDown = false
        mappingState.reset()
        thread = nil
    }
}
