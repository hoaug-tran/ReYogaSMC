// SPDX-License-Identifier: GPL-2.0-only
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

func testTriggerValidation() {
    let f1 = KeyMappingTrigger(kind: .key, code: 122)
    expect(f1.isValid && f1.modifiers == 0 && f1.data == 0 && f1.provider.isEmpty, "F1 key trigger should be valid")
    expect(KeyMappingTrigger(kind: .key, code: 0).isValid, "Keycode 0 should be valid")
    expect(
        KeyMappingTrigger(kind: .key, code: 127, modifiers: KeyMappingModifiers.allowed).isValid,
        "Max valid keycode + all allowed modifiers"
    )
    expect(!KeyMappingTrigger(kind: .key, code: 128).isValid, "Keycode > 127 must be invalid")
    expect(
        !KeyMappingTrigger(kind: .key, code: 122, modifiers: 1 << 21).isValid,
        "Unknown persisted modifier bit must be rejected"
    )
    expect(!KeyMappingTrigger(kind: .key, code: 122, modifiers: 1 << 16).isValid, "CapsLock bit must be rejected")
    expect(!KeyMappingTrigger(kind: .key, code: 122, data: 1).isValid, "Key trigger must not carry firmware data")
    expect(
        !KeyMappingTrigger(kind: .key, code: 122, provider: "IdeaVPC").isValid,
        "Key trigger must not carry provider"
    )

    // Media NX 0..255
    expect(KeyMappingTrigger(kind: .media, code: 0).isValid, "Media 0 valid")
    expect(KeyMappingTrigger(kind: .media, code: 255).isValid, "Media 255 valid")
    expect(!KeyMappingTrigger(kind: .media, code: 256).isValid, "Media > 255 invalid")
    expect(
        !KeyMappingTrigger(kind: .media, code: 7, modifiers: KeyMappingModifiers.shift).isValid,
        "Media trigger must reject modifiers"
    )

    // HID consumer 1..65535
    expect(KeyMappingTrigger(kind: .hid, code: 1).isValid, "HID usage 1 valid")
    expect(KeyMappingTrigger(kind: .hid, code: 0x0192).isValid, "HID Calculator 0x192 valid")
    expect(KeyMappingTrigger(kind: .hid, code: 65535).isValid, "HID usage 65535 valid")
    expect(!KeyMappingTrigger(kind: .hid, code: 0).isValid, "HID usage 0 invalid")
    expect(!KeyMappingTrigger(kind: .hid, code: 65536).isValid, "HID usage > 65535 invalid")
    expect(
        !KeyMappingTrigger(kind: .hid, code: 0x0192, modifiers: KeyMappingModifiers.command).isValid,
        "HID trigger must reject modifiers"
    )

    // OS-translated consumer usages excluded from passive HID dispatch
    for osUsage: UInt32 in [0x006F, 0x0070, 0x00B5, 0x00B6, 0x00CD, 0x00E2, 0x00E9, 0x00EA] {
        expect(
            KeyMappingTrigger.osTranslatedConsumerUsages.contains(osUsage),
            "OS-translated usage \(osUsage) must be listed"
        )
    }

    expect(
        !KeyMappingTrigger.osTranslatedConsumerUsages.contains(0x0192),
        "Calculator usage must remain recordable via passive HID"
    )
    expect(
        !KeyMappingTrigger.osTranslatedConsumerUsages.contains(0x0065),
        "Snapshot usage must remain recordable via passive HID"
    )

    // Firmware ThinkVPC / IdeaVPC
    expect(
        KeyMappingTrigger(kind: .firmware, code: 0x1311, data: 0, provider: "ThinkVPC").isValid,
        "ThinkVPC firmware valid"
    )
    expect(
        KeyMappingTrigger(kind: .firmware, code: 0x00, data: 0x02, provider: "IdeaVPC").isValid,
        "IdeaVPC firmware valid"
    )
    expect(
        !KeyMappingTrigger(kind: .firmware, code: 0x00, data: 0, provider: "OtherVPC").isValid,
        "Unknown firmware provider rejected"
    )
    expect(
        !KeyMappingTrigger(kind: .firmware, code: 0x10000, data: 0, provider: "IdeaVPC").isValid,
        "Firmware event > 0xFFFF rejected"
    )
    expect(
        !KeyMappingTrigger(
            kind: .firmware,
            code: 0x00,
            modifiers: KeyMappingModifiers.shift,
            data: 0,
            provider: "IdeaVPC"
        ).isValid,
        "Firmware modifiers rejected"
    )
}

func testOutputAndDocumentValidation() {
    let validShortcut = KeyMappingShortcut(keyCode: 8, modifiers: KeyMappingModifiers.command)
    expect(validShortcut.isValid, "Cmd+C shortcut valid")
    expect(!KeyMappingShortcut(keyCode: 128, modifiers: 0).isValid, "Shortcut keyCode > 127 invalid")
    expect(!KeyMappingShortcut(keyCode: 8, modifiers: 1 << 22).isValid, "Shortcut unknown modifier invalid")

    // System outputs & repeat contract
    for systemValue in KeyMappingOutput.allowedSystemValues {
        let out = KeyMappingOutput(kind: .system, value: systemValue)
        expect(out.isValid, "Allowed system output \(systemValue) must be valid")
        let shouldRepeat = ["volumeDown", "volumeUp", "brightnessDown", "brightnessUp"].contains(systemValue)
        expect(out.repeats == shouldRepeat, "Repeat contract mismatch for \(systemValue)")
    }

    expect(!KeyMappingOutput(kind: .system, value: "unknownAction").isValid, "Unknown system output rejected")
    expect(
        !KeyMappingOutput(kind: .system, value: "mute", shortcuts: [validShortcut]).isValid,
        "System output with shortcuts rejected"
    )

    let appOut = KeyMappingOutput(kind: .application, value: "com.apple.calculator")
    expect(appOut.isValid && !appOut.repeats, "Valid bundle ID accepted and non-repeatable")
    expect(!KeyMappingOutput(kind: .application, value: "").isValid, "Empty bundle ID rejected")
    expect(!KeyMappingOutput(kind: .application, value: "com.bad/app").isValid, "Slash in bundle ID rejected")
    expect(!KeyMappingOutput(kind: .application, value: "com.bad app").isValid, "Space in bundle ID rejected")
    expect(
        !KeyMappingOutput(kind: .application, value: String(repeating: "a", count: 256)).isValid,
        "256-byte bundle ID rejected"
    )
    expect(
        KeyMappingOutput(kind: .application, value: String(repeating: "a", count: 255)).isValid,
        "255-byte bundle ID accepted"
    )

    // Shortcut & sequence bounds (complete tagged shortcut pairs)
    let shortcutOut = KeyMappingOutput(kind: .shortcut, shortcuts: [validShortcut])
    expect(shortcutOut.isValid && !shortcutOut.repeats, "Single shortcut valid")
    expect(!KeyMappingOutput(kind: .shortcut, shortcuts: []).isValid, "Shortcut requires 1 entry")
    expect(
        !KeyMappingOutput(kind: .shortcut, shortcuts: [validShortcut, validShortcut]).isValid,
        "Shortcut rejects > 1 entry"
    )

    let seq16 = KeyMappingOutput(kind: .sequence, shortcuts: Array(repeating: validShortcut, count: 16))
    expect(seq16.isValid && !seq16.repeats, "16-step sequence valid")
    expect(!KeyMappingOutput(kind: .sequence, shortcuts: []).isValid, "Empty sequence rejected")
    expect(
        !KeyMappingOutput(kind: .sequence, shortcuts: Array(repeating: validShortcut, count: 17)).isValid,
        "17-step sequence rejected"
    )

    // Passthrough & disabled
    expect(
        KeyMappingOutput(kind: .passthrough).isValid && !KeyMappingOutput(kind: .passthrough).repeats,
        "Passthrough valid"
    )
    expect(KeyMappingOutput(kind: .disabled).isValid && !KeyMappingOutput(kind: .disabled).repeats, "Disabled valid")
    expect(!KeyMappingOutput(kind: .passthrough, value: "x").isValid, "Passthrough with value rejected")

    let trigger = KeyMappingTrigger(kind: .key, code: 122)
    expect(
        KeyMappingRule(trigger: trigger, output: appOut, label: String(repeating: "x", count: 80)).isValid,
        "80-byte label valid"
    )
    expect(
        !KeyMappingRule(trigger: trigger, output: appOut, label: String(repeating: "x", count: 81)).isValid,
        "81-byte label rejected"
    )
    expect(
        !KeyMappingRule(trigger: trigger, output: appOut, label: "bad\nlabel").isValid,
        "Control char in label rejected"
    )

    // Document schema, max 128 rules, duplicate triggers, corrupt JSON
    let r1 = KeyMappingRule(trigger: trigger, output: appOut, label: "F1")
    let r2 = KeyMappingRule(trigger: trigger, output: shortcutOut, label: "Dup F1")
    expect(KeyMappingDocument(version: 1, rules: [r1]).isValid, "Valid v1 document")
    expect(!KeyMappingDocument(version: 2, rules: [r1]).isValid, "Unknown version rejected")
    expect(!KeyMappingDocument(version: 1, rules: [r1, r2]).isValid, "Duplicate trigger rejected")

    let rules128 = (0 ..< 128).map { idx in
        KeyMappingRule(
            trigger: KeyMappingTrigger(kind: .key, code: UInt32(idx)),
            output: KeyMappingOutput(kind: .disabled)
        )
    }

    expect(KeyMappingDocument(version: 1, rules: rules128).isValid, "128 unique rules valid")
    var rules129 = rules128
    rules129.append(KeyMappingRule(
        trigger: KeyMappingTrigger(kind: .media, code: 1),
        output: KeyMappingOutput(kind: .disabled)
    ))
    expect(!KeyMappingDocument(version: 1, rules: rules129).isValid, "129 rules rejected")

    let encoded = try! JSONEncoder().encode(KeyMappingDocument(version: 1, rules: [r1]))
    expect(
        KeyMappingDocument.decode(from: encoded) == KeyMappingDocument(version: 1, rules: [r1]),
        "Codable round-trip failed"
    )
    expect(KeyMappingDocument.decode(from: Data("not-json".utf8)) == nil, "Corrupt JSON rejected")
    let invalidDocData = try! JSONEncoder().encode(KeyMappingDocument(version: 99, rules: [r1]))
    expect(KeyMappingDocument.decode(from: invalidDocData) == nil, "Invalid version JSON rejected")
}

func testPriorityPassthroughAndNativeFallback() {
    let f1 = KeyMappingTrigger(kind: .key, code: 122)
    let fnF1 = KeyMappingTrigger(kind: .key, code: 122, modifiers: KeyMappingModifiers.physicalFn)
    let f2 = KeyMappingTrigger(kind: .key, code: 120)
    let profileMute = KeyMappingRule(trigger: fnF1, output: KeyMappingOutput(kind: .system, value: "mute"))
    let userCalc = KeyMappingRule(trigger: fnF1, output: KeyMappingOutput(kind: .system, value: "calculator"))
    let userPass = KeyMappingRule(trigger: fnF1, output: KeyMappingOutput(kind: .passthrough))

    // No matching rule -> native passthrough
    var state = KeyMappingState(configuration: KeyMappingConfiguration(rules: [], profileRules: [profileMute]))
    let bareF1 = state.process(trigger: f1, down: true)
    expect(!bareF1.consume && bareF1.output == nil, "Bare F1 must not match physical-Fn rule")
    let unmapped = state.process(trigger: f2, down: true)
    expect(!unmapped.consume && unmapped.output == nil, "Unmapped key must pass through natively")

    // Profile rule fires when no user rule matches
    let profDown = state.process(trigger: fnF1, down: true)
    expect(profDown.consume && profDown.output == profileMute.output, "Profile rule must fire")
    let profUp = state.process(trigger: fnF1, down: false)
    expect(profUp.consume && profUp.output == nil, "Matched keyUp must be consumed")

    // User rule overrides profile rule
    state.apply(KeyMappingConfiguration(rules: [userCalc], profileRules: [profileMute]))
    let userDown = state.process(trigger: fnF1, down: true)
    expect(userDown.consume && userDown.output == userCalc.output, "User rule must override profile rule")
    _ = state.process(trigger: fnF1, down: false)

    // User passthrough overrides profile rule and leaves native key intact
    state.apply(KeyMappingConfiguration(rules: [userPass], profileRules: [profileMute]))
    let passDown = state.process(trigger: fnF1, down: true)
    expect(!passDown.consume && passDown.output == nil, "User passthrough must override profile rule")
    let passUp = state.process(trigger: fnF1, down: false)
    expect(!passUp.consume && passUp.output == nil, "Unconsumed passthrough keyUp must not be consumed")
}

func testSymmetryModifiersHeldEditRepeatsAndSynthetic() {
    let shiftF1 = KeyMappingTrigger(kind: .key, code: 122, modifiers: KeyMappingModifiers.shift)
    let bareF1 = KeyMappingTrigger(kind: .key, code: 122, modifiers: 0)
    let volUpRule = KeyMappingRule(trigger: shiftF1, output: KeyMappingOutput(kind: .system, value: "volumeUp"))
    let appRule = KeyMappingRule(
        trigger: KeyMappingTrigger(kind: .key, code: 120),
        output: KeyMappingOutput(kind: .application, value: "com.apple.calculator")
    )

    var state = KeyMappingState(configuration: KeyMappingConfiguration(rules: [volUpRule, appRule]))

    // Unmatched keyUp MUST NOT be swallowed even when rule matches
    let orphanUp = state.process(trigger: shiftF1, down: false)
    expect(!orphanUp.consume && orphanUp.output == nil, "Unmatched keyUp must never be swallowed")

    // Modifiers released before keyUp: physical kind+code still consumes keyUp cleanly
    let d1 = state.process(trigger: shiftF1, down: true)
    expect(d1.consume && d1.output == volUpRule.output, "Shift+F1 keyDown consumed")
    let u1 = state.process(trigger: bareF1, down: false)
    expect(u1.consume && u1.output == nil, "keyUp after releasing Shift must still be consumed via physical kind+code")
    let u2 = state.process(trigger: bareF1, down: false)
    expect(!u2.consume, "Second keyUp must not be consumed")

    // Editing/disabling rule while key is held still consumes matching keyUp
    let heldDown = state.process(trigger: shiftF1, down: true)
    expect(heldDown.consume, "Held keyDown consumed")
    state.apply(KeyMappingConfiguration(rules: []))
    let heldUp = state.process(trigger: bareF1, down: false)
    expect(heldUp.consume && heldUp.output == nil, "Editing held rule must not leak orphan keyUp")

    // Repeats: volumeUp repeats, application does not repeat
    state.apply(KeyMappingConfiguration(rules: [volUpRule, appRule]))
    _ = state.process(trigger: shiftF1, down: true)
    let volRep = state.process(trigger: shiftF1, down: true, repeat: true)
    expect(volRep.consume && volRep.output == volUpRule.output, "Volume repeat must fire")
    _ = state.process(trigger: bareF1, down: false)

    let appTrigger = KeyMappingTrigger(kind: .key, code: 120)
    let appDown = state.process(trigger: appTrigger, down: true, repeat: false)
    expect(appDown.consume && appDown.output == appRule.output, "App keyDown fires")
    let appRep = state.process(trigger: appTrigger, down: true, repeat: true)
    expect(appRep.consume && appRep.output == nil, "App repeat must be consumed without re-firing")
    _ = state.process(trigger: appTrigger, down: false)

    // A rule added while a key is held cannot steal its release via autorepeat.
    state.apply(KeyMappingConfiguration())
    _ = state.process(trigger: bareF1, down: true)
    state.apply(KeyMappingConfiguration(rules: [KeyMappingRule(trigger: bareF1, output: volUpRule.output)]))
    expect(
        !state.process(trigger: bareF1, down: true, repeat: true).consume,
        "Held native key cannot become mapped mid-press"
    )
    expect(!state.process(trigger: bareF1, down: false).consume, "Original native key release must reach application")
    _ = state.process(trigger: bareF1, down: true)
    state.apply(KeyMappingConfiguration())
    expect(
        state.process(trigger: bareF1, down: true, repeat: true).consume,
        "Held mapped repeat cannot leak after rule removal"
    )
    expect(state.process(trigger: bareF1, down: false).consume, "Held mapped release must remain paired")

    // Synthetic events always bypass without recursion
    let synth = state.process(trigger: shiftF1, down: true, repeat: false, synthetic: true)
    expect(!synth.consume && synth.output == nil && synth.captured == nil, "Synthetic event must bypass")

    // Passive HID observe-only never consumes
    let hidCalc = KeyMappingTrigger(kind: .hid, code: 0x0192)
    let hidRule = KeyMappingRule(trigger: hidCalc, output: KeyMappingOutput(kind: .system, value: "calculator"))
    state.apply(KeyMappingConfiguration(rules: [hidRule]))
    let hidDecision = state.process(trigger: hidCalc, down: true)
    expect(!hidDecision.consume && hidDecision.output == hidRule.output, "Passive HID must never claim consume=true")
}

func testCaptureLifecycleAndReset() {
    let f1 = KeyMappingTrigger(kind: .key, code: 122)
    let f2 = KeyMappingTrigger(kind: .key, code: 120)
    let f3 = KeyMappingTrigger(kind: .key, code: 99)

    // Single capture + atomic token + drain extra inputs while waiting for main
    var state = KeyMappingState(configuration: KeyMappingConfiguration(captureToken: 10, captureLimit: 1))
    let c1 = state.process(trigger: f1, down: true)
    expect(c1.consume && c1.captured == f1 && c1.output == nil, "Single capture must capture first keyDown")
    let c2 = state.process(trigger: f2, down: true)
    expect(c2.consume && c2.captured == nil && c2.output == nil, "Extra keyDown while waiting for main must be drained")
    // Re-applying same token must NOT re-arm
    state.apply(KeyMappingConfiguration(captureToken: 10, captureLimit: 1))
    let c3 = state.process(trigger: f3, down: true)
    expect(c3.consume && c3.captured == nil, "Same token must not re-arm capture")
    // Releases of captured/drained keys must be drained even after captureToken clears
    state.apply(KeyMappingConfiguration(captureToken: nil))
    expect(state.process(trigger: f1, down: false).consume, "Captured F1 keyUp must be drained")
    expect(state.process(trigger: f2, down: false).consume, "Drained F2 keyUp must be drained")
    expect(state.process(trigger: f3, down: false).consume, "Drained F3 keyUp must be drained")
    expect(!state.process(trigger: f1, down: false).consume, "Subsequent unmatched keyUp must pass through")

    // Sequence capture bound (limit 2) + repeat suppression during capture
    state.apply(KeyMappingConfiguration(captureToken: 20, captureLimit: 2))
    let s1 = state.process(trigger: f1, down: true)
    expect(s1.consume && s1.captured == f1, "Sequence capture 1")
    let sRep = state.process(trigger: f1, down: true, repeat: true)
    expect(sRep.consume && sRep.captured == nil, "Repeat during capture must be drained")
    let s2 = state.process(trigger: f2, down: true)
    expect(s2.consume && s2.captured == f2, "Sequence capture 2")
    let s3 = state.process(trigger: f3, down: true)
    expect(s3.consume && s3.captured == nil, "Sequence capture 3rd key must be drained")

    // Reset clears consumed keys and capture state
    state.reset()
    expect(!state.process(trigger: f1, down: false).consume, "Reset must clear consumed keys")
    expect(!state.process(trigger: f2, down: true).consume, "Reset must exit capture")
}

testTriggerValidation()
testOutputAndDocumentValidation()
testPriorityPassthroughAndNativeFallback()
testSymmetryModifiersHeldEditRepeatsAndSynthetic()
testCaptureLifecycleAndReset()
print("PASS key mapping model, state, symmetry, repeats, synthetic bypass, and capture tests")
