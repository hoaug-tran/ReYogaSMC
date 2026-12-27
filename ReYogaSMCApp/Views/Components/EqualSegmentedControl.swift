// SPDX-License-Identifier: GPL-2.0-only
import AppKit
import SwiftUI

/// Native segmented control whose segments share the full available width equally. SwiftUI's
/// segmented picker sizes each segment to its label, which leaves uneven segments and a ragged
/// trailing edge in localized layouts.
struct EqualSegmentedControl<Item: Hashable>: NSViewRepresentable {
    let items: [Item]
    let labels: [String]
    let accessibilityLabel: String
    @Binding var selection: Item

    func makeCoordinator() -> SegmentSelectionTarget {
        SegmentSelectionTarget()
    }

    func makeNSView(context: Context) -> FullWidthSegmentsContainer {
        let control = FullWidthSegments(
            labels: labels,
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(SegmentSelectionTarget.select(_:))
        )
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        return FullWidthSegmentsContainer(control: control)
    }

    func updateNSView(_ container: FullWidthSegmentsContainer, context: Context) {
        let items = items
        let selection = $selection
        context.coordinator.selected = { index in
            if items.indices.contains(index) {
                selection.wrappedValue = items[index]
            }
        }
        let control = container.control
        // SwiftUI updates the view with every published sample; only real changes reach AppKit,
        // so the control does not redraw or relayout while nothing about it changed.
        var relayout = false

        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
            relayout = true
        }

        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
            relayout = true
        }

        let selected = items.firstIndex(of: self.selection) ?? -1

        if control.selectedSegment != selected {
            control.selectedSegment = selected
        }

        if control.isEnabled != context.environment.isEnabled {
            control.isEnabled = context.environment.isEnabled
        }

        if control.accessibilityLabel() != accessibilityLabel {
            control.setAccessibilityLabel(accessibilityLabel)
        }

        if relayout {
            container.needsLayout = true
        }
    }

    @available(macOS 13.0, *)
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView container: FullWidthSegmentsContainer,
        context: Context
    ) -> CGSize? {
        let fitting = container.control.fittingSize
        let width = (proposal.width.map { $0.isFinite && $0 > 0 ? $0 : nil } ?? nil) ?? fitting.width
        let height = (proposal.height.map { $0.isFinite && $0 > 0 ? $0 : nil } ?? nil) ?? fitting.height

        return CGSize(width: width, height: height)
    }
}

/// Action target for EqualSegmentedControl; ignores the -1 index AppKit reports without a selection.
final class SegmentSelectionTarget: NSObject {
    var selected: (Int) -> Void = { _ in }

    @objc func select(_ control: NSSegmentedControl) {
        guard control.selectedSegment >= 0 else {
            return
        }

        selected(control.selectedSegment)
    }
}

final class FullWidthSegmentsContainer: NSView {
    let control: FullWidthSegments
    init(control: FullWidthSegments) {
        self.control = control
        super.init(frame: .zero)
        addSubview(control)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: control.intrinsicContentSize.height)
    }

    override func layout() {
        super.layout()
        control.frame = bounds
    }
}

final class FullWidthSegments: NSSegmentedControl {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}
