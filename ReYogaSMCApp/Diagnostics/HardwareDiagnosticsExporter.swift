// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import ApplicationServices
import IOKit

/// Main-thread metadata plus a borrowed registry service for an export.
/// The exporter retains the service before dispatch and releases it after collection.
struct HardwareDiagnosticSnapshot {
    let service: io_service_t
    let metadata: [String: Any]
}

enum HardwareDiagnosticsExporter {
    /// Capture observable metadata on main before asynchronous collection starts.
    /// - Parameters:
    ///   - manager: Current hardware state owner; no discovery or connection ownership is transferred.
    ///   - cpuSampleTime: Monotonic uptime of the last CPU temperature sample, in seconds.
    /// - Returns: Metadata and a borrowed service handle; export must retain it before leaving main.
    static func snapshot(for manager: HardwareManager, cpuSampleTime: TimeInterval) -> HardwareDiagnosticSnapshot {
        let metadata: [String: Any] = [
            "schemaVersion": 1,
            "model": manager.modelName,
            "smbiosModel": manager.smbiosModel,
            "modelSource": manager.modelSource,
            "modelWarning": manager.modelWarning,
            "settingsIdentityUnavailable": manager.settingsIdentityUnavailable,
            "keepsCPULimits": manager.keepsCPULimits,
            "cpuLimitsStopped": manager.cpuLimitsStopped,
            "cpu": manager.cpuBrand,
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "appVersion": ReleaseService.installedVersion() ?? "unknown",
            "driverRelease": String(describing: manager.driverRelease),
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            "appConfiguration": ReYogaConstants.isDebugBuild ? "Debug" : "Release",
            "appRevision": Bundle.main.object(forInfoDictionaryKey: "ReYogaGitRevision") as? String ?? "unknown",
            "bundleID": Bundle.main.bundleIdentifier ?? "unknown",
            "installationPath": Bundle.main.bundlePath,
            "accessibility": AXIsProcessTrusted(),
            "inputMonitoring": CGPreflightListenEventAccess(),
            "rgbReason": manager.rgbStatus.reason,
            "hotkeyProfile": manager.hotkeyProfileID,
            "telemetry": manager.telemetryStatus,
            "battery": manager.batterySummary,
            "batteryProviderFields": manager.liveBattery?.rawFields ?? [:],
            "cpuTemperature": manager.cpuTemp,
            "cpuTemperatureSource": manager.cpuTemperatureSource,
            "additionalTemperatures": manager.additionalTemperatures.map { ["key": $0.key, "celsius": $0.celsius] },
            "cpuSampleUptime": cpuSampleTime,
            "thinkFanCurveSupported": manager.thinkFanCurveSupported,
            "fanAuthorization": [
                "busy": manager.thinkFanAuthorizationBusy,
                "error": manager.thinkFanAuthorizationError
            ],
            "thinkFanCurves": [manager.fanHelper, manager.fanHelper2]
                .compactMap { fan -> [String: Any]? in
                    guard let fan = fan else {
                        return nil
                    }

                    return [
                        "fan": fan.main ? 0 : 1,
                        "enabled": fan.curveEnabled,
                        "status": fan.curveStatus,
                        "stopReason": fan.curveStopReason,
                        "accessReady": fan.enable,
                        "requestedControl": fan.savedLevel,
                        "startupControl": fan.persistedLevel,
                        "rpm": fan.rpm ?? -1,
                        "points": fan.curvePoints.map { [
                            "temperature": $0.temperature,
                            "level": $0.level
                        ] }
                    ]
                }
        ]

        return HardwareDiagnosticSnapshot(service: manager.service, metadata: metadata)
    }

    static func export(
        queue: DispatchQueue,
        to output: URL,
        capture: () -> HardwareDiagnosticSnapshot,
        progress: @escaping (String) -> Void = { _ in },
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let snapshot = capture()
        let metadata = snapshot.metadata
        let handle = snapshot.service

        if handle != 0, IOObjectRetain(handle) != kIOReturnSuccess {
            completion(.failure(SupportError.message("Driver unavailable")))

            return
        }

        queue.async {
            progress("Capturing driver and ACPI metadata…")
            defer {
                if handle != 0 {
                    IOObjectRelease(handle)
                }
            }

            let keys = [
                "DYTC",
                "LastDYTCGet",
                "LastDYTCCommand",
                "LastDYTCMutation",
                "LastDYTCReadback",
                "LastThermalWakeRecovery",
                "Battery 0",
                "Battery 1",
                "IOClass",
                "SafeMode",
                "NativeTelemetryProfile",
                "NativeTelemetryReason",
                "SensorSources",
                "BatteryIndex",
                "ChargeStartThreshold",
                "ChargeStopThreshold",
                "InhibitCharge",
                "ForceDischarge",
                "BatteryModeRaw",
                "ConservationMode",
                "RapidChargeMode",
                "BatteryStateSchemaVersion",
                "ConservationStateMask",
                "RapidChargeStateMask",
                "VersionInfo",
                "ReleaseVersion",
                "FeatureStatus",
                "SensorStatus",
                "LastControlResult",
                "ControlProtocolVersion",
                "ACPIBridgeVersion",
                "ACPIBridgeProfile",
                "ACPIBridgeProfileName",
                "ProfileMatchState",
                "ProfileMatchStage",
                "ProfileMatchPending",
                "ProfileMatchReason",
                "ProfileMatchProfilesChecked",
                "ProfileMatchOEMMatches",
                "FirmwareDSDTOEMTableID",
                "FirmwareDSDTLength",
                "FirmwareMachineType",
                "FirmwareBIOSFamily",
                "FirmwareIdentityConflict",
                "ACPIBridgeReason",
                "ThinkFanProtocolVersion",
                "ThinkFanAuthorizationVersion",
                "ThinkFanStatus",
                "ThinkFanAccessFailed",
                "FanTableLevels",
                "FanCurveFirmwareTable",
                "FanCurveECTable",
                "FanCurveECState",
                "FanCurveFirmwareTableMode0",
                "FanCurveFirmwareTableMode1",
                "FanCurveFirmwareTableMode2",
                "FanCurveFirmwareTableMode3",
                "FanCurveFirmwarePoints",
                "FanCurveFirmwareProfile",
                "FanCurveRowTable",
                "ManualFanProtocolVersion",
                "CPUBoostPower",
                "CPUSustainedPower",
                "CPUPeakPower",
                "CPUCrossLoadPower",
                "CPUTempLimit",
                "APUsPPTPower",
                "CPUPowerModified",
                "CPUPowerPendingProfile",
                "CPUPowerRestoreReason",
                "FanRestoreReason",
                "HardwareProfile",
                "HardwareProfileName",
                "PowerLimitRanges",
                "CPUPowerLimitDiagnostics",
                "SmartFanVersion",
                "SmartFanStatus",
                "ACAdapterChargeMode",
                "ACAdapterFullPower",
                "CustomThermalModeSupported",
                "YLogoRawState",
                "YLogoRawBrightness",
                "PortLightingRawState",
                "PortLightingRawBrightness",
                "FanFullSpeedRaw",
                "FanFullSpeedECResult",
                "FanFullSpeedCommandBackend",
                "LightingControlOwner",
                "LogoLightingCapability",
                "PortLightingCapability",
                "LightingCommandStage",
                "CameraEnabled",
                "CameraShutterActive",
                "PrivacyGuardActive",
                "YogaMode",
                "YogaModeWMI",
                "MuteLEDSupport",
                "MicMuteLEDSupport",
                "AlwaysOnUSBBatteryCap",
                "HKEY Property",
                "Capability",
                "VPCConfigAvailable",
                "ACPIECPath",
                "ACPIHKEYPath",
                "SensorSampleSequence",
                "SensorSampleTimeMS",
                "Fan1RPM",
                "Fan2RPM",
                "Fan1MinRPM",
                "Fan1MaxRPM",
                "Fan2MinRPM",
                "Fan2MaxRPM",
                "Fan1TargetRPM",
                "Fan2TargetRPM",
                "Fan1TargetRPMStep",
                "Fan2TargetRPMStep",
                "FanControlMode",
                "CPUTemp",
                "GPUTemp"
            ]
            let snapshot: NSDictionary = handle != 0 ? getProperties(handle) ?? [:] : [:]
            var driver: [String: Any] = [:]

            for key in keys {
                if let value = snapshot[key] {
                    driver[key] = value
                }
            }

            var knownIdentifiers: [String] = []
            let platform = IOServiceGetMatchingService(
                kIOMasterPortDefault,
                IOServiceMatching("IOPlatformExpertDevice")
            )

            if platform != 0 {
                defer { IOObjectRelease(platform) }

                for key in ["IOPlatformSerialNumber", "IOPlatformUUID"] {
                    if let value = IORegistryEntryCreateCFProperty(platform, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String {
                        knownIdentifiers.append(value)
                    }
                }
            }

            var report = metadata
            let identity = LaptopIdentity.readEvidence()
            let candidates = LaptopIdentity.resolve(
                strings: identity.strings,
                pciIDs: identity.pciIDs,
                lenovo: false,
                cpuBrand: metadata["cpu"] as? String
            ).candidates
            report["identityEvidence"] = [
                "firmwareStrings": Array(Set(identity.strings)).sorted(),
                "possibleModels": candidates,
                "openCoreOEMNamesPublished": identity.oemNamesPublished,
                "lenovoPCISubsystemIDs": identity.pciIDs.filter { $0.hasPrefix("17aa:") }.sorted()
            ]
            report["driver"] = driver
            report["diagnosticSchemaVersion"] = 2
            report["captureTime"] = ISO8601DateFormatter().string(from: Date())
            report["captureUptimeSeconds"] = ProcessInfo.processInfo.systemUptime
            report["driverConnectionPresent"] = handle != 0
            report["driverRegistry"] = snapshot
            report["expectedDriverFieldsMissing"] = keys.filter { snapshot[$0] == nil }
            report["collectionPolicy"] = "Passive registry snapshot; no EC sweep, MSR writes, or thermal-policy changes. Missing fields are not measured zero."
            report["collectionLimitations"] = [
                "CPU package power, PL1/PL2 and hardware throttle reasons require a separate supported measurement tool",
                "Sensitive ACPI string payloads may be masked in the exported copy; the original table remains unchanged",
                "No unrelated user preferences collected"
            ]

            if handle != 0, snapshot["ACPIExportVersion"] as? Int == 1 {
                let status = IORegistryEntrySetCFProperty(handle, "ExportDSDT" as CFString, kCFBooleanTrue)
                let table = IORegistryEntryCreateCFProperty(handle, "ExportedDSDT" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Data
                // The driver reports a missing table here while the property call itself succeeds.
                let exportStatus = getNumber("ACPIExportStatus", handle)
                _ = IORegistryEntrySetCFProperty(handle, "ExportDSDT" as CFString, kCFBooleanFalse)

                if status == kIOReturnSuccess, let table = table, table.count >= 36, table.count <= 1024 * 1024,
                   table.prefix(4) == Data("DSDT".utf8) {
                    report["DSDT"] = table
                } else {
                    report["ACPIExportError"] = ACPIExport.dsdtFailure(transport: status, driver: exportStatus)
                }
            }

            if handle != 0, snapshot["DriverLogVersion"] as? Int == 1 {
                let status = IORegistryEntrySetCFProperty(handle, "ExportDriverLog" as CFString, kCFBooleanTrue)
                let log = IORegistryEntryCreateCFProperty(
                    handle, "ExportedDriverLog" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? Data
                _ = IORegistryEntrySetCFProperty(handle, "ExportDriverLog" as CFString, kCFBooleanFalse)

                if status == kIOReturnSuccess, let log = log {
                    // A line cut inside a multibyte character must not discard the rest of the log.
                    report["DriverLog"] = String(decoding: log, as: UTF8.self)
                } else {
                    report["DriverLogError"] = String(format: "0x%08x", status)
                }
            }

            ReYogaDiagnostics.shared.export(
                report,
                to: output,
                sensitiveValues: knownIdentifiers,
                progress: progress,
                completion: completion
            )
        }
    }
}
