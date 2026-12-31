// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

/// Signed update controls. The coordinator belongs to the window, so a download keeps running while another
/// page is open.
struct UpdateControlsView: View {
    /// Release the loaded driver reports, such as `2.2.4-beta.1`; empty without a driver.
    let loadedDriver: String
    @ObservedObject var updater: UpdateCoordinator
    @State private var selected = ""
    @State private var showTarget = ReYogaConstants.reviewExpanded

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Text(localizedMessage("App and driver update")).font(.system(size: 12, weight: .medium))
            }

            if !updater.configured {
                Text(
                    localizedMessage(
                        "This build has no release verification key. Signed automatic updates are unavailable."
                    )
                )
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if updater.configured && !updater.installedInApplications {
                Text(localizedMessage("Move ReYogaSMC to Applications before updating the app and driver."))
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(localizedMessage("Prepare update")) { updater.prepare() }
                    .disabled(!updater.configured || !updater.installedInApplications || updater.busy)

                if updater.canResume && !updater.busy {
                    Button(localizedMessage("Resume download")) { updater.resumeDownload() }
                }

                if updater.busy && updater.canCancel {
                    Button(localizedMessage("Cancel")) { updater.cancel() }
                }
            }

            // GitHub requests, signature checks, disk scans and mounts have no measurable fraction, so they show
            // an indeterminate bar. The package download reports bytes, speed and time left.
            if updater.busy {
                if let transfer = updater.transfer {
                    VStack(alignment: .leading, spacing: 3) {
                        ProgressView(value: transfer.fraction).accessibilityLabel(localizedMessage("Update progress"))
                        Text(Self.describe(transfer)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    }.accessibilityElement(children: .combine)
                } else {
                    ProgressView().progressViewStyle(LinearProgressViewStyle())
                        .accessibilityLabel(localizedMessage("Update progress"))
                }
            }

            if !updater.preparedVersion.isEmpty {
                Text(localizedMessage(
                    "Verified package: %@. Choose an EFI target below to continue.",
                    updater.preparedVersion
                ))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup(localizedMessage("EFI and OpenCore"), isExpanded: $showTarget) {
                VStack(alignment: .leading, spacing: 10) {
                    // One row: target, mount and a rescan button. The picker shows the device name and its
                    // tooltip shows the partition UUID.
                    HStack(spacing: 8) {
                        if updater.partitions.isEmpty {
                            Button { updater.discoverPartitions() } label: {
                                SymbolLabel(localizedMessage("Find EFI partitions"), systemImage: "externaldrive")
                            }.disabled(updater.busy)
                        } else {
                            Text(localizedMessage("EFI target")).foregroundColor(.secondary)
                            Picker(localizedMessage("EFI target"), selection: $selected) {
                                Text(localizedMessage("Select a partition")).tag("")
                                ForEach(updater.partitions) { partition in
                                    Text(partition.booted ?
                                        localizedMessage("%@ (OpenCore started from it)", partition.device) :
                                        partition.device).tag(partition.id)
                                }
                            }
                            .labelsHidden().fixedSize()
                            .help(updater.partitions.first(where: { $0.id == selected })?.uuid ?? "")

                            Button(localizedMessage("Mount...")) { mount() }
                                .disabled(selected.isEmpty || updater.busy)
                            Spacer(minLength: 0)
                            Button { updater.discoverPartitions() } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                            }.buttonStyle(BorderlessButtonStyle()).foregroundColor(.secondary)
                                .disabled(updater.busy)
                                .help(localizedMessage("Find EFI partitions"))
                                .accessibilityLabel(localizedMessage("Find EFI partitions"))
                        }
                    }

                    if !updater.preparedVersion.isEmpty {
                        Button(localizedMessage("Install app and driver...")) { confirm(restoring: false) }
                            .disabled(selected.isEmpty || updater.busy)
                    }

                    if UpdateCoordinator.recoveryAvailable {
                        Button(localizedMessage("Restore previous version...")) { confirm(restoring: true) }
                            .disabled(selected.isEmpty || updater.busy)
                    }

                    Divider().padding(.vertical, 2)
                    DriverInstallationView()
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
            }.font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)

            if !updater.status.isEmpty {
                Text(updater.status).font(.caption).foregroundColor(.secondary).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }

            if let pending = UpdateCoordinator.pendingRestart(
                installed: UpdateCoordinator.pendingVersion,
                app: ReleaseService.installedVersion() ?? "",
                driver: loadedDriver
            ) {
                SymbolLabel(
                    localizedMessage(
                        "Driver update staged: %@. Restart to load it, then verify the loaded version in Diagnostics.",
                        pending
                    ),
                    systemImage: "arrow.clockwise"
                )
                .font(.caption)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).onChange(of: updater.preparedVersion) { version in
            if !version.isEmpty {
                showTarget = true
            }
        }.onChange(of: updater.partitions.map(\.id)) { _ in
            selectBootedPartition()
        }.onAppear {
            // A package verified while another page was open still needs its target.
            if !updater.preparedVersion.isEmpty {
                showTarget = true
            }

            selectBootedPartition()
        }
    }

    /// Received and total size, then speed and time left once measured.
    private static func describe(_ transfer: UpdateCoordinator.Transfer) -> String {
        let received = ByteCountFormatter.string(fromByteCount: transfer.receivedBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: transfer.totalBytes, countStyle: .file)

        guard let speed = transfer.bytesPerSecond, let remaining = transfer.secondsRemaining else {
            return localizedMessage("%@ of %@", received, total)
        }

        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.maximumUnitCount = 2

        return localizedMessage(
            "%@ of %@ at %@/s, about %@ left",
            received,
            total,
            ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file),
            formatter.string(from: max(1, remaining.rounded())) ?? ""
        )
    }

    /// Preselect the partition OpenCore started from, unless the user already chose one that still exists.
    private func selectBootedPartition() {
        guard !updater.partitions.contains(where: { $0.id == selected }) else {
            return
        }

        selected = updater.partitions.first(where: \.booted)?.id ?? ""
    }

    private func mount() {
        guard let partition = updater.partitions.first(where: { $0.id == selected }) else {
            return
        }

        let alert = NSAlert()
        alert.messageText = localizedMessage("Mount selected EFI?")
        alert.informativeText = localizedMessage(
            "Mount %@ for update inspection? This does not replace any files.",
            partition.device
        )
        alert.addButton(withTitle: localizedMessage("Mount"))
        alert.addButton(withTitle: localizedMessage("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        updater.mount(partition)
    }

    private func confirm(restoring: Bool) {
        guard let partition = updater.partitions.first(where: { $0.id == selected }) else {
            return
        }

        let alert = NSAlert()

        alert.alertStyle = .warning
        alert.messageText = localizedMessage(restoring ? "Restore previous app and driver?" : "Install app and driver?")
        alert.informativeText = localizedMessage(
            "Target: %@. macOS will request administrator approval. ReYogaSMC will quit so cooling returns to automatic control. Keep a bootable recovery copy before continuing.",
            partition.device
        )
        alert.addButton(withTitle: localizedMessage("Continue"))
        alert.addButton(withTitle: localizedMessage("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        if restoring {
            updater.restore(partition)
        } else {
            updater.launchInstaller(partition: partition)
        }
    }
}
