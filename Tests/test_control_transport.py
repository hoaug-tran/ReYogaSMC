# SPDX-License-Identifier: GPL-2.0-only
"""Execute control reply interpretation without a driver or firmware writes."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc') and sys.platform in ('darwin', 'linux'), 'Swift on macOS or Linux required')
class ControlTransportTests(unittest.TestCase):
    def test_pending_terminal_and_legacy_responses(self):
        source = (ROOT / 'ReYogaSMCApp/Hardware/Driver/DriverControlTransport.swift').read_text(encoding='utf-8')
        source = source.replace('import IOKit', 'import CoreFoundation').replace(' as CFString', '')
        source += (ROOT / 'ReYogaSMCApp/Hardware/Controls/PowerLimitInput.swift').read_text(encoding='utf-8')
        fixture = r'''
typealias io_service_t = UInt32
let kIOReturnSuccess: Int32 = 0
var replies: [[String: Any]] = []
var index = 0
var refresh = true
var transport: Int32 = 0
var writes = 0
var recoveryMode = false
var failRecovery = false
var currentRequest: NSDictionary = [:]
func localizedMessage(_ key: String, _ arguments: CVarArg...) -> String { String(format: key, arguments: arguments) }
final class ReYogaDiagnostics {
    static let shared = ReYogaDiagnostics()
    func record(_ key: String, _ values: [String: Any]) {}
}
func IORegistryEntrySetCFProperty(_ service: UInt32, _ key: String, _ request: NSDictionary) -> Int32 {
    writes += 1; currentRequest = request; return transport
}
func getProperties(_ service: UInt32) -> NSDictionary? {
    if recoveryMode {
        let property = currentRequest["Property"] as! String
        let reset = property == "CPUPowerReset"
        return ["CPUPowerModified": !reset || failRecovery, "CPUPowerReset": 0,
            "LastControlResult": ["RequestID": currentRequest["RequestID"]!, "Property": property,
                "Status": reset && !failRecovery ? 0 : 1, "CommandStatus": reset && !failRecovery ? 0 : 1,
                "ReadbackPending": false, "Reason": "Original command failed"]] as NSDictionary
    }
    return replies[min(index, replies.count - 1)] as NSDictionary
}
func sendBoolean(_ key: String, _ value: Bool, _ service: UInt32) -> Bool {
    if refresh { index += 1 }
    return refresh
}
func reply(_ status: Any, pending: Any? = nil, command: Any? = nil,
           id: String = "test", property: String? = "Setting", value: Int = 2) -> [String: Any] {
    var result: [String: Any] = ["RequestID": id, "Status": status, "Reason": "Rejected by firmware"]
    result["ReadbackPending"] = pending
    result["CommandStatus"] = command
    result["Property"] = property
    return ["LastControlResult": result, "Setting": value]
}
func run(_ responses: [[String: Any]], success: Bool, polls: Int? = nil, reason: String? = nil) {
    replies = responses; index = 0
    let result = DriverControlTransport.perform(key: "Setting", targetValue: 2, requestID: "test", service: 1)
    precondition(result.confirmed == success, "Unexpected confirmation: \(responses)")
    if let polls = polls { precondition(index == polls) }
    if let reason = reason { precondition(result.reason == reason) }
}
let pending = reply(1, pending: true, value: 0)
run([pending, reply(1, pending: false)], success: false, polls: 1, reason: "Rejected by firmware")
run([pending, reply(1)], success: false, polls: 1)
run([pending, reply(0, pending: false)], success: true, polls: 1)
run([pending, reply(1, pending: true)], success: true, polls: 1)
run([pending, reply(0, command: 1)], success: false, polls: 1, reason: "Rejected by firmware")
run([reply(0, property: nil)], success: true, polls: 0)
run([reply(1)], success: false, polls: 0)
// IOKit delivers a 32-bit IOReturn such as kIOReturnIOError (0xE00002CA) as a negative CFNumber.
run([reply(-536870198, command: -536870198)], success: false, polls: 0, reason: "Rejected by firmware")
var accepted = reply(0)
var acceptance = accepted["LastControlResult"] as! [String: Any]
acceptance["Code"] = "command_accepted"
acceptance["Reason"] = "Firmware accepted the fan target; measured RPM is reported separately"
accepted["LastControlResult"] = acceptance
run([accepted], success: true, polls: 0, reason: "Firmware accepted the fan target; measured RPM is reported separately")

run([pending, reply(0, id: "other")], success: false, polls: 1)
run([pending, reply(0, property: "Other")], success: false, polls: 1)
for invalid: Any in [true, -2_147_483_649, 0.5, 4_294_967_296, "0", NSNull()] {
    run([reply(invalid)], success: false, polls: 0)
    run([pending, reply(invalid)], success: false, polls: 1)
    run([pending, reply(0, command: invalid)], success: false, polls: 1)
}
for invalid: Any in [0, 1, "false", NSNull()] {
    run([reply(0, pending: invalid)], success: false, polls: 0)
    run([pending, reply(0, pending: invalid)], success: false, polls: 1)
}
run([pending], success: false, polls: 10)
refresh = false
run([pending], success: false, polls: 0)
refresh = true; transport = -1
run([reply(0)], success: false, polls: 0)
transport = 0; refresh = true; replies = [pending]; index = 0
let before = writes
let cancelled = DriverControlTransport.perform(key: "Setting", targetValue: 2, requestID: "test", service: 1, isCurrent: { false })
precondition(!cancelled.confirmed && cancelled.snapshot == nil && writes == before)
var checks = 0
let interrupted = DriverControlTransport.perform(key: "Setting", targetValue: 2, requestID: "test", service: 1, isCurrent: {
    checks += 1; return checks == 1
})
precondition(!interrupted.confirmed && interrupted.snapshot == nil && index == 0 && writes == before + 1)
precondition(currentRequest["PowerProfile"] == nil, "A profile was sent for a control that names none")
transport = 0; replies = [reply(0)]; index = 0
_ = DriverControlTransport.perform(key: "Setting", targetValue: 2, requestID: "test", powerProfile: 0xff, service: 1)
precondition(currentRequest["PowerProfile"] as? Int == 0xff, "The confirmed power profile was not sent")
// Firmware that only turns the keyboard light on and off keeps its own level while the light is on.
for (requested, level, reached) in [(2, 1, true), (1, 2, true), (0, 1, false), (1, 0, false)] {
    for maximum in [1, 2] {
        let result: [String: Any] = ["RequestID": "light", "Property": "BacklightLevel", "Status": 0]
        replies = [["LastControlResult": result, "BacklightLevel": level, "KeyboardBacklightMaxLevel": maximum]]
        index = 0
        let light = DriverControlTransport.perform(
            key: "BacklightLevel", targetValue: requested, requestID: "light", service: 1)
        precondition(light.confirmed == (reached && maximum == 1), "Keyboard light \(requested), \(level), \(maximum)")
    }
}
recoveryMode = true
let beforeRecovery = writes
let recovered = DriverControlTransport.perform(key: "CPUBoostPower", targetValue: 30, requestID: "power", service: 1)
precondition(!recovered.confirmed && recovered.reason.contains("Saved CPU power limits restored"))
precondition(writes == beforeRecovery + 2 && recovered.snapshot?["CPUPowerModified"] as? Bool == false)
failRecovery = true
let failedRecovery = DriverControlTransport.perform(key: "CPUSustainedPower", targetValue: 20, requestID: "sustained", service: 1)
precondition(!failedRecovery.confirmed && failedRecovery.reason.contains("CPU power recovery failed"))
precondition(failedRecovery.reason.contains("Original command failed"))
precondition(writes == beforeRecovery + 4, "Recovery recursed beyond one reset")
failRecovery = false
for key in ["CPUPeakPower", "CPUCrossLoadPower", "CPUTempLimit"] {
    let before = writes
    let result = DriverControlTransport.perform(key: key, targetValue: 90, requestID: key, service: 1)
    precondition(!result.confirmed && writes == before + 2, "\(key) failure left the limit modified")
    precondition(result.snapshot?["CPUPowerModified"] as? Bool == false)
}
print("PASS terminal failure, pending confirmation, legacy, malformed replies, correlation, timeout and bounded CPU recovery")
'''
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            swift = folder / 'main.swift'
            swift.write_text(source + '\n' + fixture, encoding='utf-8')
            executable = folder / 'transport'
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(swift), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
