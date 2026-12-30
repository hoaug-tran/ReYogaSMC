// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct DiagnosticsPage: View {
    @ObservedObject var manager: HardwareManager
    @ObservedObject private var export: ExportActivity
    @State private var reviewExpanded = ReYogaConstants.reviewExpanded
    init(manager: HardwareManager) {
        self.manager = manager
        export = manager.exportActivity
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ControlSection(loc(.diagnosticsIdentityHeader)) {
                ReportValueRow(loc(.diagnosticsFirmwareDevice), manager.localizedModelName)
                ReportValueRow(loc(.diagnosticsIdentitySource), localizedMessage(manager.modelSource))
                ReportValueRow(loc(.diagnosticsSmbiosModel), manager.smbiosModel)
                ReportValueRow(loc(.diagnosticsAppBuild), manager.appBuild)
                ReportValueRow(loc(.diagnosticsGitRevision), manager.appRevision)
                ReportValueRow(
                    loc(.diagnosticsDriverBuild),
                    manager.driverVersion == "Unavailable" ? loc(.commonUnavailable) : manager.driverVersion
                )
                ReportValueRow(loc(.diagnosticsProfileState), localizedMessage(manager.profileMatchState))

                if !manager.firmwareProfileID.isEmpty {
                    ReportValueRow(localizedMessage("Hardware profile"), manager.firmwareProfileID)
                }

                if !manager.modelWarning.isEmpty {
                    SymbolLabel(manager.modelWarning, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundColor(.orange).padding(.top, 10)
                }

                DriverReleaseNotice(compatibility: manager.driverRelease).font(.caption)
            }

            ControlSection(loc(.diagnosticsSectionTelemetrySources)) {
                ReportValueRow(loc(.diagnosticsStatus), localizedMessage(manager.telemetryStatus))
                ReportValueRow("CPU", localizedMessage(manager.cpuTemperatureSource))
                ReportValueRow("GPU", localizedMessage(manager.gpuTemperatureSource))
                Text(localizedMessage(manager.gpuTemperatureReason)).font(.caption).foregroundColor(.secondary)

                if let age = manager.sensorSampleAge {
                    ReportValueRow(
                        localizedMessage("Last sample"),
                        localizedMessage("%@ seconds ago", String(Int(age)))
                    )
                }
            }

            ControlSection(loc(.diagnosticsSectionCapabilities)) {
                DisclosureGroup(loc(.diagnosticsSectionCapabilities), isExpanded: $reviewExpanded) {
                    ForEach(displayedCapabilityKeys, id: \.self) { key in
                        if let feature = manager.featureStatus[key] {
                            HStack(alignment: .top, spacing: 10) {
                                AnimatedSymbol(symbolName(for: feature.state))
                                    .foregroundColor(symbolColor(for: feature.state))
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(localizedMessage(HardwareFeatureStatus.catalog[key] ?? key)).font(.system(
                                            size: 12,
                                            weight: .medium
                                        ))
                                        Text(localizedMessage(feature.state.label))
                                            .font(.caption2)
                                            .foregroundColor(symbolColor(for: feature.state))
                                    }

                                    Text(localizedMessage(feature.available ? feature.backend : feature.reason))
                                        .font(.caption).foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer()
                            }.padding(.vertical, 8)
                        }
                    }
                }.font(.system(size: 12))
            }

            supportToolsSection

            LiveLogView()
        }
    }

    private var supportToolsSection: some View {
        ControlSection(loc(.diagnosticsSectionSupportTools), help: supportToolsHelp) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(loc(.sidebarTabDiagnostics))
                        .font(.system(size: 12, weight: .medium))
                        .accessibilityAddTraits(.isHeader)

                    LazyVGrid(columns: supportActionColumns, alignment: .leading, spacing: 8) {
                        Button(action: exportDiagnostics) {
                            Text(loc(.diagnosticsExportDiagnostics))
                                .frame(maxWidth: .infinity, minHeight: 24)
                        }
                        .disabled(export.running || manager.acpiAnalysisBusy)

                        Button(action: { NSWorkspace.shared.open(ReYogaDiagnostics.shared.directory) }) {
                            Text(loc(.diagnosticsOpenLogs))
                                .frame(maxWidth: .infinity, minHeight: 24)
                        }
                    }
                }

                if manager.canGenerateACPIBridge || manager.isThinkPadDevice {
                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text(localizedMessage("ACPI tools"))
                            .font(.system(size: 12, weight: .medium))
                            .accessibilityAddTraits(.isHeader)

                        LazyVGrid(columns: supportActionColumns, alignment: .leading, spacing: 8) {
                            if manager.canGenerateACPIBridge {
                                Button(action: { ACPIExportActions.generateBridge(manager: manager) }) {
                                    Text(loc(.diagnosticsGenerateBridge))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }
                                .disabled(export.running || manager.acpiAnalysisBusy)
                            }

                            if manager.isThinkPadDevice {
                                Button(action: { ACPIExportActions.generateThinkPadSSDT(manager: manager) }) {
                                    Text(loc(.diagnosticsGenerateThinkPadSSDT))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }
                                .disabled(!manager.canGenerateThinkPadSSDT || export.running)

                                Button(action: { manager.verifyThinkPadSSDT() }) {
                                    Text(localizedMessage("Verify ThinkPad SSDT"))
                                        .frame(maxWidth: .infinity, minHeight: 24)
                                }
                                .disabled(!manager.canGenerateThinkPadSSDT || export.running)
                            }
                        }
                    }
                }

                if !export.status.isEmpty || (manager.isThinkPadDevice && !manager.acpiAnalysisStatus.isEmpty) {
                    Divider()

                    VStack(alignment: .leading, spacing: 12) {
                        if manager.isThinkPadDevice && !manager.acpiAnalysisStatus.isEmpty {
                            ExportStatusView(
                                running: manager.acpiAnalysisBusy,
                                status: manager.acpiAnalysisStatus,
                                startedAt: manager.acpiAnalysisStartedAt
                            )
                        }

                        if !export.status.isEmpty {
                            ExportStatusView(
                                running: export.running,
                                status: export.status,
                                startedAt: export.startedAt,
                                output: export.output
                            )
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var supportActionColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 200), spacing: 8, alignment: .leading)]
    }

    private var supportToolsHelp: String {
        var paragraphs = [loc(.diagnosticsToolsDesc)]

        if manager.canGenerateACPIBridge {
            paragraphs.append(loc(.diagnosticsBridgeDesc))
        }

        if manager.isThinkPadDevice {
            paragraphs.append(loc(.diagnosticsThinkPadSSDTDesc))

            if !manager.canGenerateThinkPadSSDT && !manager.acpiAnalysisBusy {
                paragraphs.append(localizedMessage(
                    "Connect a matching driver with ACPI analysis support and valid EC/HKEY paths. Safe Mode must be off."
                ))
            }
        }

        return paragraphs.joined(separator: "\n\n")
    }

    private var displayedCapabilityKeys: [String] {
        manager.featureStatus.keys.sorted().filter { key in
            guard let feature = manager.featureStatus[key] else {
                return false
            }

            if manager.isConnected && !feature.available && feature.reason == "No backend for this device" {
                return false
            }

            // Most firmware has no extended CPU limits; listing them there would only add noise.
            if let limit = CPULimit(rawValue: key), limit.isExtended, manager.powerRanges[key] == nil {
                return false
            }

            return true
        }
    }

    private func symbolName(for state: HardwareFeatureStatus.State) -> String {
        switch state {
        case .readWrite:
            return "checkmark.circle.fill"
        case .readOnly:
            return "eye.circle"
        case .firmwareBlocked:
            return "lock.circle"
        case .temporarilyUnavailable:
            return "clock.badge.exclamationmark"
        case .unsupported, .unknown:
            return "minus.circle"
        }
    }

    private func symbolColor(for state: HardwareFeatureStatus.State) -> Color {
        switch state {
        case .readWrite:
            return AppTheme.connected
        case .readOnly:
            return .accentColor
        case .firmwareBlocked, .temporarilyUnavailable:
            return .orange
        case .unsupported, .unknown:
            return .secondary
        }
    }

    private func exportDiagnostics() {
        let save = NSSavePanel()
        save.allowedFileTypes = ["zip"]
        save.nameFieldStringValue = ReYogaDiagnostics.archiveFilename(
            version: ReleaseService.installedVersion(),
            model: manager.modelName
        )
        save
            .message =
            localizedMessage(
                "Export hardware status and recent app logs locally. Review the archive before attaching it to an issue."
            )

        guard save.runModal() == .OK, let output = save.url else {
            return
        }

        manager.exportDiagnostics(to: output) { result in
            switch result {
            case .success(let archive):
                NSWorkspace.shared.activateFileViewerSelecting([archive])
                showOSDRaw("Diagnostic report saved locally", duration: 2500)
            case .failure(let error):
                showOSDRaw(localizedMessage("Report export: %@", error.localizedDescription), duration: 3500)
            }
        }
    }
}
