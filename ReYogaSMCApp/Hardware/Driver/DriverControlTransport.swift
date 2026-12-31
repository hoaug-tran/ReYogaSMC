// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import IOKit

/// Transaction snapshot and confirmation result. Transport success alone is not confirmation.
struct DriverControlResult {
    let snapshot: NSDictionary?
    let confirmed: Bool
    let reason: String
}

enum DriverControlTransport {
    /// Pending readback polls at most ten times, 100 ms apart, on the caller's serialized hardware queue.
    private static let maximumReadbackAttempts = 10
    private static let readbackInterval: TimeInterval = 0.1

    /// Submit a correlated control request and confirm supported firmware readback.
    /// The caller retains the service and serializes the entire transaction on its hardware queue.
    /// - Parameters:
    ///   - key: Stable driver property key; never a translated control label.
    ///   - targetValue: Validated property value encoded for the selected driver control.
    ///   - requestID: Unique request identifier used to reject another operation's result.
    ///   - powerProfile: Power profile the value was chosen in; the driver refuses the write in another one.
    ///   - handle: Borrowed service retained by the caller for the complete call.
    ///   - isCurrent: Lifecycle/session check before dispatch, during polling and before returning confirmation.
    /// - Returns: Latest available snapshot and confirmed result, or a failure/cancellation reason.
    ///   A failed firmware command cannot become successful merely because telemetry matches.
    static func perform(
        key: String,
        targetValue: Any,
        requestID: String,
        powerProfile: Int? = nil,
        service handle: io_service_t,
        isCurrent: () -> Bool = { true }
    ) -> DriverControlResult {
        func cancelled() -> DriverControlResult {
            DriverControlResult(snapshot: nil, confirmed: false, reason: "The hardware operation was cancelled.")
        }

        guard isCurrent() else {
            return cancelled()
        }

        var request: [String: Any] = ["Property": key, "Value": targetValue, "RequestID": requestID]

        if let powerProfile = powerProfile, powerProfile > 0 {
            request["PowerProfile"] = powerProfile
        }

        let transport = IORegistryEntrySetCFProperty(handle, "ControlRequest" as CFString, request as NSDictionary)
        var snapshot = getProperties(handle)
        let result = (snapshot?["LastControlResult"] as? [String: Any]) ?? [:]
        func matchesRequest(_ reply: [String: Any]) -> Bool {
            reply["RequestID"] as? String == requestID &&
                (reply["Property"] == nil || reply["Property"] as? String == key)
        }

        var correlated = matchesRequest(result)
        // IOReturn is a 32-bit value. IOKit hands a 32-bit OSNumber over as a signed CFNumber, so an error such as
        // 0xE00002CA arrives as -536870198 and must be read back by bit pattern.
        func statusCode(_ value: Any?) -> UInt32? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }

            if let signed = Int32(exactly: number) {
                return UInt32(bitPattern: signed)
            }

            return UInt32(exactly: number)
        }

        func pendingReadback(_ reply: [String: Any]) -> Bool? {
            guard let value = reply["ReadbackPending"] else {
                return false
            }

            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                return nil
            }

            return number.boolValue
        }

        let validStatus = statusCode(result["Status"])
        let status = validStatus ?? UInt32.max
        let commandAccepted = result["CommandStatus"] == nil || statusCode(result["CommandStatus"]) == 0
        var firmwareFailure = commandAccepted ? nil : (result["Reason"] as? String ?? "Firmware error")
        let validPending = pendingReadback(result)
        var malformed = validStatus == nil || validPending == nil ||
            (result["CommandStatus"] != nil && statusCode(result["CommandStatus"]) == nil)
        let readbackPending = validPending == true
        let requested = targetValue as? NSNumber
        let actual = (result["Actual"] ?? snapshot?[key]) as? NSNumber
        // A keyboard light that firmware only turns on and off may report another level than the requested one.
        let onOffOnly = key == "BacklightLevel" &&
            (snapshot?["KeyboardBacklightMaxLevel"] as? NSNumber)?.intValue == 1
        func isReached(_ actual: NSNumber?) -> Bool {
            guard let requested = requested, let actual = actual else {
                return false
            }

            return onOffOnly ? (actual.intValue > 0) == (requested.intValue > 0) : actual == requested
        }

        let matches = isReached(actual)
        var confirmed = transport == kIOReturnSuccess && correlated && commandAccepted && validPending != nil &&
            status ==
            0 && !readbackPending && matches

        if transport == kIOReturnSuccess, correlated, validStatus != nil, commandAccepted, readbackPending {
            for _ in 0 ..< maximumReadbackAttempts {
                Thread.sleep(forTimeInterval: readbackInterval)

                guard isCurrent() else {
                    return cancelled()
                }

                guard sendBoolean("Update", true, handle) else {
                    break
                }

                snapshot = getProperties(handle)
                let reply = snapshot?["LastControlResult"] as? [String: Any] ?? [:]
                correlated = matchesRequest(reply)

                guard correlated else {
                    break
                }

                guard let replyStatus = statusCode(reply["Status"]), let pending = pendingReadback(reply),
                      reply["CommandStatus"] == nil || statusCode(reply["CommandStatus"]) != nil else {
                    malformed = true
                    break
                }

                if reply["CommandStatus"] != nil && statusCode(reply["CommandStatus"]) != 0 {
                    firmwareFailure = reply["Reason"] as? String ?? "Firmware error"
                    break
                }

                if replyStatus != 0 && !pending {
                    firmwareFailure = reply["Reason"] as? String ?? "Firmware error"
                    break
                }

                if isReached(snapshot?[key] as? NSNumber) {
                    confirmed = true
                    break
                }
            }
        }

        guard isCurrent() else {
            return cancelled()
        }

        let reason: String

        if confirmed {
            reason = result["Code"] as? String == "command_accepted"
                ?
                (result["Reason"] as? String ??
                    "Firmware accepted the fan target; measured RPM is reported separately")
                : "Firmware readback matched"
        } else if transport != kIOReturnSuccess {
            reason = String(
                format: localizedMessage("IOKit transport failed (0x%08x)"),
                transport
            )
        } else if !correlated {
            reason = "Driver response missing or request ID mismatch"
        } else if malformed {
            reason = "Malformed driver response"
        } else if let failure = firmwareFailure {
            reason = failure
        } else if readbackPending ||
            (status == 0 && !matches) {
            reason = "Firmware readback did not match before the retry limit."
        } else {
            reason = (result["Reason"] as? String) ?? "Firmware error"
        }

        ReYogaDiagnostics.shared.record("control_result", [
            "id": requestID,
            "property": key,
            "transport": transport,
            "status": confirmed ? 0 : status,
            "initialStatus": status,
            "confirmed": confirmed,
            "reason": reason,
            "requested": targetValue,
            "actual": snapshot?[key] ?? NSNull(),
            "code": result["Code"] ?? "unknown",
            "stage": result["Stage"] ?? "unknown",
            "initialCommandStatus": result["CommandStatus"] ?? NSNull()
        ])

        if !confirmed, correlated, transport == kIOReturnSuccess,
           CPULimit(rawValue: key) != nil,
           snapshot?["CPUPowerModified"] as? Bool == true, isCurrent() {
            let recovery = perform(
                key: "CPUPowerReset",
                targetValue: 0,
                requestID: UUID().uuidString,
                service: handle,
                isCurrent: isCurrent
            )
            let recoveryReason = recovery.confirmed ? "Saved CPU power limits restored" : "CPU power recovery failed; use Reset or restart macOS."
            ReYogaDiagnostics.shared.record("control_recovery", [
                "property": key,
                "confirmed": recovery.confirmed,
                "reason": recovery.reason
            ])

            return DriverControlResult(
                snapshot: recovery.snapshot ?? snapshot,
                confirmed: false,
                reason: localizedMessage(
                    "%@ Recovery: %@",
                    localizedMessage(reason),
                    localizedMessage(recoveryReason)
                )
            )
        }

        return DriverControlResult(snapshot: snapshot, confirmed: confirmed, reason: reason)
    }
}
