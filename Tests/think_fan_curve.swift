func testFanCurvePolicy() {
    // The production policy, helper and IOKit stub are compiled before this file.
    var policy = ThinkFanCurvePolicy()
    let curve = ThinkFanCurvePolicy.defaults
    let capability: [String: Any] = [
        "IOClass": "ThinkVPC",
        "ThinkFanCurveVersion": 1,
        "ThinkFanProtocolVersion": 1,
        "EC Capability": "RW"
    ]
    precondition(ThinkFanCurvePolicy.supported(capability as NSDictionary))
    var missingHelpers = capability
    missingHelpers["EC Capability"] = "RO"
    precondition(
        ThinkFanCurvePolicy.unavailableReason(missingHelpers as NSDictionary)?
            .contains("Generate ThinkPad SSDT") == true
    )
    var oldDriver = capability
    oldDriver["ThinkFanCurveVersion"] = 0
    precondition(ThinkFanCurvePolicy.unavailableReason(oldDriver as NSDictionary)?.contains("watchdog") == true)
    var safeDriver = missingHelpers
    safeDriver["SafeMode"] = true
    precondition(
        ThinkFanCurvePolicy.unavailableReason(safeDriver as NSDictionary)?.hasPrefix("Safe Mode") == true,
        "Safe Mode must not send the user to install an unnecessary SSDT"
    )

    for (key, value) in [
        ("IOClass", "IdeaVPC" as Any),
        ("IOClass", "UnknownVPC" as Any),
        ("ThinkFanCurveVersion", 0 as Any),
        ("ThinkFanProtocolVersion", 0 as Any),
        ("EC Capability", "RO" as Any),
        ("EC Capability", "Basic" as Any),
        ("SafeMode", true as Any),
        ("ThinkFanAccessFailed", true as Any)
    ] {
        var unsupported = capability
        unsupported[key] = value
        precondition(!ThinkFanCurvePolicy.supported(unsupported as NSDictionary))
    }

    precondition(ThinkFanCurvePolicy.valid(curve))
    precondition(!ThinkFanCurvePolicy.valid([]))
    precondition(!ThinkFanCurvePolicy.valid([.init(temperature: 70, level: 7), .init(temperature: 60, level: 0x47)]))
    precondition(!ThinkFanCurvePolicy.valid([.init(temperature: 50, level: 5), .init(temperature: 80, level: 4)]))
    precondition(policy.sample(60, now: 1, points: curve) == 4)
    precondition(policy.sample(89, now: 2, points: curve) == 0x47)
    precondition(policy.sample(87, now: 3, points: curve) == 0x47)
    precondition(policy.sample(82, now: 4, points: curve) == 0x47)
    precondition(policy.sample(82, now: 13, points: curve) == 0x47)
    precondition(policy.sample(82, now: 14, points: curve) == 7)
    precondition(policy.sample(96, now: 15, points: curve) == 0x47)
    precondition(policy.sample(.nan, now: 16, points: curve) == nil)
    precondition(policy.sample(-1, now: 17, points: curve) == nil)

    policy.reset()
    precondition(policy.sample(90, now: 100, points: curve) == 0x47)
    precondition(policy.sample(50, now: 101, points: curve) == 0x47)
    precondition(policy.sample(50, now: 110, points: curve) == 0x47)
    precondition(
        policy.sample(50, now: 111, points: curve) == 7,
        "Must step down incrementally to 7 rather than dropping to 4"
    )
    precondition(policy.sample(50, now: 112, points: curve) == 7)
    precondition(policy.sample(50, now: 121, points: curve) == 7)
    precondition(policy.sample(50, now: 122, points: curve) == 5, "Must step down incrementally to 5")
    precondition(policy.sample(50, now: 123, points: curve) == 5)
    precondition(policy.sample(50, now: 132, points: curve) == 5)
    precondition(policy.sample(50, now: 133, points: curve) == 4, "Must step down incrementally to 4")

    precondition(CurveStopReason.allCases.map { $0.rawValue } == [
        "user_or_lifecycle", "hardware_identity_changed", "temperature_timeout",
        "fan_or_temperature_unavailable", "write_or_readback_failed", "capability_or_temperature_lost",
        "wake_requires_restart", "connection_closed", "system_sleep", "driver_connection_changed",
        "monitoring_stopped", "app_shutdown"
    ], "Curve stop diagnostics changed raw values")
}

func testFanCurveRecovery() {
    FanFixture.reset()
    defer { FanFixture.finish() }
    let curveFan = ThinkFanHelper(connection: 1, isMainFan: true)
    let draftKey = "ThinkFanDraftTest-" + UUID().uuidString
    curveFan.loadCurve(key: draftKey)
    var draft = curveFan.curvePoints
    draft[0].temperature = 51
    let beforeDraft = FanFixture.requests.count
    curveFan.saveCurveDraft(draft)
    precondition(curveFan.savedCurveDraft == draft, "Saved draft was lost when reopening the editor")
    precondition(
        curveFan.curvePoints == ThinkFanCurvePolicy.defaults && FanFixture.requests.count == beforeDraft,
        "Editing draft mutated active policy or wrote hardware"
    )
    let reloaded = ThinkFanHelper(connection: 1, isMainFan: true)
    reloaded.loadCurve(key: draftKey)
    precondition(reloaded.curvePoints == draft && !reloaded.curveEnabled)
    curveFan.defaults.removeObject(forKey: draftKey)
    func waitForCurve(_ helper: ThinkFanHelper) {
        let deadline = Date().addingTimeInterval(2)

        while helper.curveRequestPending && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        precondition(!helper.curveRequestPending, "Curve transaction timed out")
    }

    FanFixture.responses = [(0, [0x88, 0x13, 0x84], 3)]
    curveFan.update()
    FanFixture.responses = [(0, [0x88, 0x13, 0x07], 3)]
    curveFan.startCurve(temperature: 82, supported: true)
    waitForCurve(curveFan)
    precondition(curveFan.curveEnabled && FanFixture.requests.last == 7 && FanFixture.selectors.last == 6)
    let applied = curveFan.curvePoints
    var unapplied = applied
    unapplied[0].temperature = 52
    curveFan.saveCurveDraft(unapplied)
    precondition(
        curveFan.appliedCurve == applied && curveFan.savedCurveDraft == unapplied,
        "Saving a draft must not change the confirmed curve restored later"
    )
    precondition(curveFan.persistedLevel == 0x84, "Do not persist a transient curve level as a manual startup setting")
    let previousCount = FanFixture.requests.count
    curveFan.setFanLevel(3)
    curveFan.setManualLevel(3)
    precondition(
        FanFixture.requests.count == previousCount,
        "Manual and wake restores must not overwrite an active curve"
    )
    FanFixture.responses = [(0, [0x88, 0x13, 0x84], 3)]
    curveFan.updateCurve(temperature: .nan)
    precondition(!curveFan.curveEnabled && FanFixture.requests.last == 0x84)
    precondition(!curveFan.curveStopReason.isEmpty, "Show why the curve stopped even after Auto recovers")
    curveFan.startCurve(temperature: 82, supported: false)
    precondition(!curveFan.curveEnabled)

    // Failed manual writes may have reached the EC; failed Auto must stay visibly pending.
    FanFixture.responses = [(notReady, [0, 0, 0], 3), (notReady, [0, 0, 0], 3)]
    curveFan.startCurve(temperature: 90, supported: true)
    waitForCurve(curveFan)
    precondition(!curveFan.curveEnabled && curveFan.curveStatus == "Curve stopped; automatic recovery pending")
    precondition(curveFan.persistedLevel == 0x84)
    FanFixture.responses = [(notReady, [0, 0, 0], 3)]
    let recoveryTime = ProcessInfo.processInfo.systemUptime
    curveFan.recoverAutomaticForWake(now: recoveryTime)
    precondition(curveFan.curveRecoveryPending, "Failed wake recovery must stay pending")
    FanFixture.responses = [(0, [0x88, 0x13, 0x84], 3)]
    curveFan.recoverAutomaticForWake(now: recoveryTime + 1)
    precondition(!curveFan.curveRecoveryPending, "Confirmed Auto must clear recovery")
    precondition(curveFan.curveStatus == "BIOS Auto")

    curveFan.requestCurveResume()
    curveFan.prepareForSleep(savePreference: true)
    precondition(
        curveFan.resumeCurveAfterWake && !curveFan.pendingCurveResume,
        "Sleep must retain an opted-in pending resume"
    )
    curveFan.requestCurveResume()
    curveFan.checkResumeTimeout(now: curveFan.resumeRequestedTime + 6)
    precondition(!curveFan.pendingCurveResume, "Pending resume must expire even with fresh temperature")

    let secondFan = ThinkFanHelper(connection: 1, isMainFan: false)
    FanFixture.responses = [(0, [0x88, 0x13, 0x47], 3)]
    secondFan.startCurve(temperature: 96, supported: true)
    waitForCurve(secondFan)
    precondition(secondFan.curveEnabled && FanFixture.requestedFans.last == 1 && FanFixture.requests.last == 0x47)
    FanFixture.responses = [(0, [0x88, 0x13, 0x84], 3)]
    secondFan.stopCurve(reason: .systemSleep)
    precondition(!secondFan.curveEnabled && !curveFan.curveEnabled)

    let key = "curve-test-\(UUID().uuidString)"
    curveFan.defaults.set(Data("invalid".utf8), forKey: key)
    curveFan.loadCurve(key: key)
    precondition(curveFan.curvePoints == ThinkFanCurvePolicy.defaults)
    curveFan.defaults.removeObject(forKey: key)

    FanFixture.responses = [(0, [0x88, 0x13, 7], 3), (0, [0x88, 0x13, 0x84], 3)]
    curveFan.startCurve(temperature: 82, supported: true)
    curveFan.stopCurve(reason: .userOrLifecycle)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    precondition(!curveFan.curveEnabled && curveFan.isAutomatic, "Late curve completion cannot overwrite Auto")

    FanFixture.responses = [(0, [0x88, 0x13, 7], 3)]
    curveFan.startCurve(temperature: 82, supported: true)
    waitForCurve(curveFan)
    FanFixture.responses = [(0, [0x88, 0x13, 0x84], 3)]
    curveFan.checkCurveFreshness(now: ProcessInfo.processInfo.systemUptime + 4)
    precondition(!curveFan.curveEnabled && curveFan.isAutomatic, "Missing temperature must return to Auto")
    precondition(curveFan.curveStopReason == "Curve stopped: CPU temperature updates timed out.")
    precondition(
        ReYogaDiagnostics.shared.events.last?["reason"] as? String == "temperature_timeout",
        "Curve stop diagnostics must serialize the original raw reason"
    )
    print("PASS real ThinkFan curve policy and recovery")
}

testFanCurvePolicy()
testFanCurveRecovery()

func testCurveModeRequiresConfirmedWrite() {
    FanFixture.reset()
    defer { FanFixture.finish() }
    var savedModes: [Bool] = []
    let fan = ThinkFanHelper(connection: 1, isMainFan: true, saveCurveMode: { savedModes.append($0) })
    fan.acceptSnapshot(ThinkFanReading(["RPM": 2400, "Control": 0x84]))
    FanFixture.responses = [(notReady, [0, 0, 0], 3), (0, [0x60, 0x09, 0x84], 3)]
    fan.startCurve(temperature: 82, supported: true)
    let deadline = Date().addingTimeInterval(2)

    while fan.curveRequestPending && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }

    precondition(
        !fan.curveRequestPending && !savedModes.contains(true),
        "A failed curve write must not persist active mode"
    )
    FanFixture.responses = [(0, [0x60, 0x09, 7], 3)]
    fan.startCurve(temperature: 82, supported: true)
    let successDeadline = Date().addingTimeInterval(2)

    while fan.curveRequestPending && Date() < successDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }

    precondition(!fan.curveRequestPending && savedModes == [true], "Confirmed curve write must persist active mode")
    FanFixture.responses = [(0, [0x60, 0x09, 0x84], 3)]
    fan.stopCurve()
}

testCurveModeRequiresConfirmedWrite()

func testWakeRecoveryLimitAndReset() {
    FanFixture.reset()
    defer { FanFixture.finish() }
    let fan = ThinkFanHelper(connection: 1, isMainFan: true)
    fan.acceptSnapshot(ThinkFanReading(["RPM": 2400, "Control": 0x84]))
    FanFixture.responses = [(notReady, [0, 0, 0], 3), (notReady, [0, 0, 0], 3)]
    fan.startCurve(temperature: 82, supported: true)
    let deadline = Date().addingTimeInterval(2)

    while fan.curveRequestPending && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }

    precondition(fan.curveRecoveryPending)
    FanFixture.responses = Array(repeating: (notReady, [UInt8](repeating: 0, count: 3), 3), count: 5)

    for second in 0 ..< 5 {
        fan.recoverAutomaticForWake(now: Double(second + 1))
    }

    let count = FanFixture.requests.count
    fan.recoverAutomaticForWake(now: 6)
    precondition(FanFixture.requests.count == count && fan.curveRecoveryPending)
    fan.prepareForSleep(savePreference: false)
    FanFixture.responses = [(0, [0x60, 0x09, 0x84], 3)]
    fan.recoverAutomaticForWake(now: 7)
    precondition(!fan.curveRecoveryPending && fan.isAutomatic)
}

testWakeRecoveryLimitAndReset()

func testProfileDraftOwnership() {
    FanFixture.reset()
    defer { FanFixture.finish() }
    let fan = ThinkFanHelper(connection: 1, isMainFan: true)
    fan.loadCurve(key: "ProfileDraftTest")
    fan.switchPowerProfile(1, temperature: 60, supported: true)
    var edited = ThinkFanCurvePolicy.defaults
    edited[0].temperature = 45
    fan.saveCurveDraft(edited)
    let before = FanFixture.requests.count
    fan.switchPowerProfile(2, temperature: 60, supported: true)
    precondition(fan.savedCurveDraft(forProfile: 1) == edited, "Profile switch overwrote a newer edited draft")
    var second = ThinkFanCurvePolicy.defaults
    second[0].temperature = 48
    fan.saveCurveDraft(second)

    for _ in 0 ..< 3 {
        fan.switchPowerProfile(1, temperature: 60, supported: true)
        precondition(fan.savedCurveDraft == edited && fan.curvePoints == edited)
        fan.switchPowerProfile(2, temperature: 60, supported: true)
        precondition(fan.savedCurveDraft == second)
    }

    precondition(FanFixture.requests.count == before, "Draft changes activated firmware control")
    fan.switchPowerProfile(0, temperature: 60, supported: true)
    precondition(fan.currentPowerProfile == 2 && fan.savedCurveDraft == second)
    let reconnected = ThinkFanHelper(connection: 1, isMainFan: true)
    reconnected.loadCurve(key: "ProfileDraftTest")
    reconnected.switchPowerProfile(1, temperature: 60, supported: true)
    precondition(reconnected.savedCurveDraft == edited && !reconnected.curveEnabled)
    fan.defaults.set(Data("invalid".utf8), forKey: "ProfileDraftTest.Profile3")
    fan.switchPowerProfile(3, temperature: 60, supported: true)
    precondition(
        fan.savedCurveDraft == ThinkFanCurvePolicy.defaults,
        "Missing profile inherited another profile's applied curve"
    )
    fan.saveCurveDraft(ThinkFanCurvePolicy.defaults)
    fan.prepareForSleep(savePreference: false)
    precondition(fan.savedCurveDraft(forProfile: 1) == edited && fan.savedCurveDraft(forProfile: 2) == second)
    func waitForCurve() {
        let deadline = Date().addingTimeInterval(2)

        while fan.curveRequestPending && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        precondition(!fan.curveRequestPending)
    }

    fan.switchPowerProfile(1, temperature: 45, supported: true)
    fan.acceptSnapshot(ThinkFanReading(["RPM": 2400, "Control": 0x84]))
    FanFixture.responses = [(0, [0x60, 0x09, 4], 3)]
    fan.startCurve(temperature: 45, supported: true)
    waitForCurve()
    precondition(fan.curveEnabled)
    var newer = edited
    newer[0].temperature = 43
    fan.saveCurveDraft(newer)
    FanFixture.responses = [(0, [0x60, 0x09, 4], 3)]
    fan.switchPowerProfile(2, temperature: 45, supported: true)
    waitForCurve()
    precondition(fan.savedCurveDraft(forProfile: 1) == newer, "Active curve replaced the edited draft")
    FanFixture.responses = [(0, [0x60, 0x09, 4], 3)]
    fan.switchPowerProfile(1, temperature: 45, supported: true)
    waitForCurve()
    precondition(fan.curvePoints == newer && fan.savedCurveDraft == newer)
    FanFixture.responses = [(0, [0x60, 0x09, 0x84], 3)]
    fan.prepareForSleep(savePreference: false)
    precondition(!fan.curveEnabled && fan.savedCurveDraft == newer)
    FanFixture.responses = [(notReady, [0, 0, 0], 3), (0, [0x60, 0x09, 0x84], 3)]
    fan.startCurve(temperature: 45, supported: true)
    waitForCurve()
    precondition(!fan.curveEnabled && fan.savedCurveDraft == newer, "Rejected Apply lost the edited draft")
    print("PASS profile-specific draft ownership without firmware writes")
}

testProfileDraftOwnership()
