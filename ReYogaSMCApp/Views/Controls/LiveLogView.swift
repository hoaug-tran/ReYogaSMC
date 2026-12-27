// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

struct LiveLogView: View {
    @AppStorage("ShowLiveDiagnosticLog") private var enabled = false
    var body: some View {
        ControlSection(
            localizedMessage("Live application log"),
            help: "Recent app events only. Detailed logging adds telemetry. Updates pause when this page is closed."
        ) {
            Toggle(localizedMessage("Show live log"), isOn: $enabled).font(.system(size: 12))

            if enabled {
                LiveLogContent().padding(.top, 8)
            }
        }
    }
}

/// Polls the bounded recent log once per second while visible, with one read in flight.
/// Disappearance advances the generation so an old completion cannot publish into a reopened view.
private struct LiveLogContent: View {
    @State private var text = ""
    @State private var error = ""
    @State private var reading = false
    @State private var visible = false
    @State private var generation = 0
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !error.isEmpty {
                Text(verbatim: error).font(.caption).foregroundColor(.secondary)
            }

            if text
                .isEmpty {
                Text(localizedMessage("No application events yet.")).font(.caption).foregroundColor(.secondary)
            } else {
                SelectableLogText(text: text).frame(height: 200)
                    .background(Color.primary.opacity(0.04)).cornerRadius(6)
                    .accessibilityLabel(localizedMessage("Recent application events"))
            }

            HStack {
                Text(localizedMessage("Last 100 events, up to 64 KiB")).font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(localizedMessage("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }.disabled(text.isEmpty)
            }
        }
        .onAppear { visible = true
            refresh()
        }
        .onDisappear { visible = false
            generation &+= 1
            reading = false
        }
        .onReceive(timer) { _ in refresh() }
    }

    private func refresh() {
        guard visible, !reading else {
            return
        }

        reading = true
        let generation = generation
        ReYogaDiagnostics.shared.recentLog { result in
            guard visible, generation == self.generation else {
                return
            }

            reading = false

            switch result {
            case .success(let value):
                if text != value {
                    text = value
                }

                error = ""
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

private struct SelectableLogText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        // The log sits on its card, so it shares the window's tint and blur instead of a solid text background.
        scroll.drawsBackground = false

        guard let view = scroll.documentView as? NSTextView else {
            return scroll
        }

        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true

        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else {
            return
        }

        let following = view.string.isEmpty || scroll.contentView.bounds.maxY >= view.bounds.height - 4
        view.string = text

        if following {
            view.scrollToEndOfDocument(nil)
        }
    }
}
