import SwiftUI
import AppKit

struct ExportStatusView: View {
    let running: Bool
    let status: String
    let startedAt: Date?
    var output: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                if running { ProgressView().scaleEffect(0.65).frame(width: 16, height: 16) }
                else { Image(systemName: output == nil ? "doc.text" : "checkmark.circle").foregroundColor(.secondary) }
                Text(localizedMessage(status)).font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if running, let startedAt = startedAt { ExportElapsedTime(startedAt: startedAt) }
            }
            if let output = output, !running {
                Button(localizedMessage("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035)).cornerRadius(8)
            .accessibilityElement(children: .contain)
    }
}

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
