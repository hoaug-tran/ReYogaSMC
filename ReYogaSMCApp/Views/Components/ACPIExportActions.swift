// SPDX-License-Identifier: GPL-2.0-only
import AppKit

/// Presents ACPI file dialogs and hands approved paths to the export service.
/// Modal dialogs require a fresh connection-identity check before using the saved service.
enum ACPIExportActions {
    static func generateBridge(manager: HardwareManager) {
        guard manager.canGenerateACPIBridge, !manager.exportActivity.running, !manager.acpiAnalysisBusy else {
            return
        }

        let service = manager.service
        let identity = manager.connectionIdentity
        let live = service != 0 && getNumber("ACPIExportVersion", service) == 1
        var input: URL?

        if !live {
            let chooser = NSOpenPanel()
            chooser.allowedFileTypes = ["dsl"]
            chooser
                .message =
                localizedMessage(
                    "Select a disassembled DSDT. A bridge is generated only when a reviewed profile matches."
                )

            guard chooser.runModal() == .OK, let selected = chooser.url else {
                return
            }

            input = selected
        }

        let profile = HardwareProfiles.all().first { $0["id"] as? String == manager.firmwareProfileID }
        let save = NSSavePanel()
        save.allowedFileTypes = ["dsl"]
        save.nameFieldStringValue = HardwareProfiles.bridgeFilename(profile ?? [:])
        save
            .message =
            localizedMessage(
                "The driver exports DSDT locally. Only a reviewed profile can generate an SSDT; it is never installed automatically."
            )

        guard save.runModal() == .OK, let output = save.url,
              confirmReplacing(ACPIExport.existingSiblings(of: output, extensions: ["aml", "compile.log"])) else {
            return
        }
        // Modal panels run a nested event loop; recheck the connection before retaining its service.
        guard manager.connectionIdentity == identity, manager.service == service,
              !manager.isShuttingDown else {
            return
        }

        guard let identifier = manager.exportActivity.begin("Preparing ACPI export…") else {
            return
        }

        let progress = manager.exportActivity.progress(for: identifier)
        let completion: (Result<URL, Error>) -> Void = { [weak manager] result in
            manager?.exportActivity.finish(result, identifier: identifier)
            showResult(result)
        }

        if let input = input {
            ACPIExport.exportBridge(
                input: input,
                output: output,
                progress: progress,
                completion: completion
            )
        } else {
            ACPIExport.exportLiveBridge(service: service, output: output, progress: progress, completion: completion)
        }
    }

    static func generateThinkPadSSDT(manager: HardwareManager) {
        guard manager.canGenerateThinkPadSSDT, !manager.exportActivity.running else {
            return
        }

        let identity = manager.connectionIdentity
        let save = NSSavePanel()
        save.allowedFileTypes = ["dsl"]
        save.nameFieldStringValue = "SSDT-ThinkPad.dsl"
        save
            .message =
            localizedMessage(
                "Analyze running ACPI tables and save only missing ThinkPad helpers. Requires iasl. Keep existing EC and battery patches."
            )

        guard save.runModal() == .OK, let output = save.url,
              confirmReplacing(ACPIExport.existingSiblings(of: output, extensions: ["aml", "analysis.json"])) else {
            return
        }

        guard manager.connectionIdentity == identity, !manager.isShuttingDown else {
            return
        }

        manager.generateThinkPadSSDT(to: output, completion: showResult)
    }

    private static func confirmReplacing(_ names: [String]) -> Bool {
        names.isEmpty || ControlRiskConfirmation.confirm(
            "Replace existing files?",
            message: localizedMessage(
                "The export also writes these files in the same folder: %@. Continue replaces them.",
                names.joined(separator: ", ")
            )
        )
    }

    private static func showResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let output):
            NSWorkspace.shared.activateFileViewerSelecting([output])
            showOSDRaw("SSDT compiled - review it and add it to OpenCore before rebooting", duration: 4000)
        case .failure(let error):
            showOSDRaw(error.localizedDescription, duration: 4000)
        }
    }
}
