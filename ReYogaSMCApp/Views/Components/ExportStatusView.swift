// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

/// Presents an export snapshot without owning or restarting the export operation.
/// Finder access appears only for a completed operation with an output URL.
struct ExportStatusView: View {
    let running: Bool
    let status: String
    let startedAt: Date?
    var output: URL? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if running {
                ProgressView().scaleEffect(0.65).frame(width: 16, height: 16)
            } else {
                Image(systemName: output == nil ? "doc.text" : "checkmark.circle")
                    .foregroundColor(.secondary)
            }

            Text(localizedMessage(status))
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            if running, let startedAt = startedAt {
                ExportElapsedTime(startedAt: startedAt)
            }

            if let output = output, !running {
                Button(localizedMessage("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                }
                .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Updates elapsed whole seconds once per second while this progress view is mounted.
/// Negative wall-clock differences are displayed as zero.
private struct ExportElapsedTime: View {
    let startedAt: Date
    @State private var now = Date()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        Text(String(format: localizedMessage("%d s elapsed"), max(0, Int(now.timeIntervalSince(startedAt)))))
            .font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary)
            .fixedSize().onReceive(timer) { now = $0 }
    }
}
