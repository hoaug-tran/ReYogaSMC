// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct DriverInstallationView: View {
    @State private var inspecting = false
    @State private var inspection: EFIInstallation?
    @State private var error = ""
    @State private var generation = UUID()

    /// Version of this app without the prerelease label, the same form the kext's Info.plist stores.
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { chooseConfiguration() } label: {
                    SymbolLabel(
                        localizedMessage(
                            inspection == nil ? "Inspect OpenCore configuration..." : "Inspect again..."
                        ),
                        systemImage: "doc.text.magnifyingglass"
                    )
                }.buttonStyle(BorderlessButtonStyle()).foregroundColor(.accentColor).disabled(inspecting)
                    .help(
                        localizedMessage(
                            "Read-only inspection of a config.plist you select. No partition is mounted and no files are changed."
                        )
                    )

                if inspecting {
                    ProgressView().controlSize(.small)
                }

                Spacer(minLength: 0)

                if inspection != nil || !error.isEmpty {
                    Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                        .buttonStyle(BorderlessButtonStyle()).help(localizedMessage("Clear result"))
                        .accessibilityLabel(localizedMessage("Clear result"))
                }
            }

            if !error.isEmpty {
                SymbolLabel(error, systemImage: "xmark.octagon")
                    .font(.caption).foregroundColor(AppTheme.critical).fixedSize(horizontal: false, vertical: true)
            }

            if let inspection = inspection {
                result(inspection)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .onDisappear { generation = UUID()
                inspecting = false
            }
    }

    private func result(_ inspection: EFIInstallation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").foregroundColor(.secondary)
                Text(verbatim: inspection.configuration.deletingLastPathComponent().lastPathComponent + "/" +
                    inspection.configuration.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(localizedMessage("Vault: %@", localizedMessage(inspection.vaultMode)))
                    .font(.caption).foregroundColor(.secondary)
            }.padding(.bottom, 8).help(inspection.configuration.path)

            if inspection.drivers.isEmpty {
                SymbolLabel("No matching ReYogaSMC driver entry was found.", systemImage: "questionmark.circle")
                    .font(.caption).foregroundColor(.secondary).padding(.vertical, 4)
            }

            ForEach(inspection.drivers) { driver in
                Divider()
                driverRow(driver).padding(.vertical, 7)
            }

            if inspection.vaultFilesPresent || inspection.vaultMode != "Optional" {
                SymbolLabel(
                    "Vault integrity may cover this driver. Replacing files can prevent booting. This app does not modify Vault.",
                    systemImage: "lock.shield"
                ).font(.caption).foregroundColor(AppTheme.warning).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            Text(
                localizedMessage(
                    "This folder is not confirmed as the current boot source. A version difference alone does not prove that a restart will load this driver."
                )
            )
            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
        }
        .padding(10).background(AppTheme.surface).cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(NSColor.separatorColor), lineWidth: 0.5))
    }

    /// One kext entry: a status symbol, its bundle path and one line of OpenCore metadata.
    private func driverRow(_ driver: EFIInstallation.Driver) -> some View {
        let status = Self.status(of: driver)
        let details = [
            localizedMessage("Version %@", driver.version),
            driver.architecture,
            Self.kernelRange(minimum: driver.minimumKernel, maximum: driver.maximumKernel)
        ].compactMap { $0 }.joined(separator: ", ")

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: status.symbol).foregroundColor(status.color).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: driver.path).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .truncationMode(.middle).help(driver.path).textSelectionIfAvailable()
                Text(verbatim: details).font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
            }

            Spacer(minLength: 8)
            Text(status.label).font(.caption).foregroundColor(status.color).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }

    private static func status(of driver: EFIInstallation.Driver) -> (symbol: String, color: Color, label: String) {
        guard driver.enabled else {
            return ("minus.circle", .secondary, localizedMessage("Entry disabled"))
        }

        guard driver.version == appVersion else {
            return ("exclamationmark.triangle", AppTheme.warning, localizedMessage("This app is %@", appVersion))
        }

        return ("checkmark.circle.fill", AppTheme.connected, localizedMessage("Same base version as this app"))
    }

    /// OpenCore `MinKernel`/`MaxKernel`; an empty bound means no limit on that side.
    private static func kernelRange(minimum: String, maximum: String) -> String? {
        switch (minimum.isEmpty, maximum.isEmpty) {
        case (true, true):
            return nil
        case (false, true):
            return localizedMessage("Darwin %@ or later", minimum)
        case (true, false):
            return localizedMessage("Darwin %@ or earlier", maximum)
        case (false, false):
            return localizedMessage("Darwin %@ to %@", minimum, maximum)
        }
    }

    #if DEBUG
        /// Review fixture: one entry that matches the app, one older entry and one disabled entry.
        static func preview() -> DriverInstallationView {
            var view = DriverInstallationView()
            let drivers = [
                ("Kexts/ReYogaSMC.kext", appVersion, true),
                ("Kexts/Backup/ReYogaSMC.kext", "2.1.0", true),
                ("Kexts/Old/ReYogaSMC.kext", "2.0.4", false)
            ].map { path, version, enabled in
                EFIInstallation.Driver(
                    path: path,
                    version: version,
                    enabled: enabled,
                    architecture: "x86_64",
                    minimumKernel: "20.0.0",
                    maximumKernel: ""
                )
            }
            view._inspection = State(initialValue: EFIInstallation(
                configuration: URL(fileURLWithPath: "/Volumes/EFI/EFI/OC/config.plist"),
                drivers: drivers,
                vaultMode: "Secure",
                vaultFilesPresent: true
            ))

            return view
        }
    #endif

    private func clear() {
        generation = UUID()
        inspecting = false
        inspection = nil
        error = ""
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
