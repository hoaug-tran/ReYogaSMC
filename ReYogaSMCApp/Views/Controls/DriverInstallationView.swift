import SwiftUI
import AppKit

struct DriverInstallationView: View {
    @State private var inspecting = false
    @State private var inspection: EFIInstallation?
    @State private var error = ""
    @State private var generation = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Button { chooseConfiguration() } label: {
                    SymbolLabel(
                        localizedMessage(
                            inspecting ? "Inspecting configuration..." :
                                "Inspect OpenCore configuration..."
                        ),
                        systemImage: "doc.text.magnifyingglass"
                    )
                }.buttonStyle(BorderlessButtonStyle()).foregroundColor(.accentColor).disabled(inspecting)
                    .help(
                        localizedMessage(
                            "Read-only inspection of a config.plist you select. No partition is mounted and no files are changed."
                        )
                    )
            }

            if !error.isEmpty {
                Text(localizedMessage(error)).font(.caption).foregroundColor(.primary).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }

            if let inspection = inspection {
                Text(verbatim: inspection.configuration.path).font(.caption).textSelectionIfAvailable()

                if inspection.drivers.isEmpty {
                    Text(localizedMessage("No matching ReYogaSMC driver entry was found."))
                        .font(.caption).foregroundColor(.secondary)
                }

                ForEach(inspection.drivers) { driver in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: driver.path).font(.system(size: 11, weight: .medium))
                        ReportValueRow(localizedMessage("Version on disk"), driver.version)
                        ReportValueRow(localizedMessage("Entry enabled"), loc(driver.enabled ? .commonYes : .commonNo))
                        ReportValueRow(localizedMessage("Architecture"), driver.architecture)

                        if !driver.minimumKernel.isEmpty {
                            ReportValueRow(
                                localizedMessage("Minimum Darwin version"),
                                driver.minimumKernel
                            )
                        }

                        if !driver.maximumKernel.isEmpty {
                            ReportValueRow(
                                localizedMessage("Maximum Darwin version"),
                                driver.maximumKernel
                            )
                        }
                    }.padding(.vertical, 4)
                }

                ReportValueRow(localizedMessage("Vault setting"), inspection.vaultMode)

                if inspection.vaultFilesPresent || inspection.vaultMode != "Optional" {
                    Text(
                        localizedMessage(
                            "Vault integrity may cover this driver. Replacing files can prevent booting. This app does not modify Vault."
                        )
                    )
                    .font(.caption).foregroundColor(.primary).fixedSize(horizontal: false, vertical: true)
                }

                Text(
                    localizedMessage(
                        "This folder is not confirmed as the current boot source. A version difference alone does not prove that a restart will load this driver."
                    )
                )
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .onDisappear { generation = UUID()
                inspecting = false
            }
    }

    private func chooseConfiguration() {
        let chooser = NSOpenPanel()
        chooser.allowedFileTypes = ["plist"]
        chooser.message = localizedMessage("Select config.plist from an OpenCore folder that is already accessible.")

        guard chooser.runModal() == .OK, let file = chooser.url else {
            return
        }

        let identifier = UUID()
        generation = identifier
        inspecting = true
        inspection = nil
        error = ""
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try EFIInstallation.inspect(
                configuration: file,
                bundleIdentifier: ReYogaConstants.suiteName
            ) }
            DispatchQueue.main.async {
                guard generation == identifier else {
                    return
                }

                inspecting = false

                switch result {
                case .success(let value):
                    inspection = value
                case .failure(let failure):
                    error = failure.localizedDescription
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder func textSelectionIfAvailable() -> some View {
        if #available(macOS 12.0, *) {
            textSelection(.enabled)
        } else {
            self
        }
    }
}
