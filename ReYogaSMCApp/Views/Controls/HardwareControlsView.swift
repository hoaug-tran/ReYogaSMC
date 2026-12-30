// SPDX-License-Identifier: GPL-2.0-only
import SwiftUI
import AppKit

public struct HardwareControlsActions {
    let retryDriverConnection: () -> Void
    let resetShortcuts: () -> Void

    public init(
        retryDriverConnection: @escaping () -> Void,
        resetShortcuts: @escaping () -> Void
    ) {
        self.retryDriverConnection = retryDriverConnection
        self.resetShortcuts = resetShortcuts
    }
}

public struct HardwareControlsView: View {
    @ObservedObject var manager: HardwareManager
    @StateObject private var systemMonitor = SystemMonitor()
    /// Owned by the window so an update download continues while another page is shown.
    @StateObject private var updater = UpdateCoordinator()
    @ObservedObject private var export: ExportActivity
    @AppStorage("ControlsPage") private var savedPage = 0
    @AppStorage("PerformanceSection") private var performanceSection = "cpu"
    @AppStorage("SidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage("ColorStyle") private var colorStyle = AppTheme.ColorStyle.subtle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reviewPage = 0
    /// Set once a change has applied for longer than `applyingStatusDelay`, so changes the driver
    /// answers at once do not flash the status.
    @State private var showsApplyingStatus = false
    private static let applyingStatusDelay: TimeInterval = 0.4
    private var page: ControlsPage {
        get {
            let saved = ControlsPage(rawValue: ReYogaConstants.isRendering ? reviewPage : savedPage) ?? .overview

            return saved == .cooling && !manager.showsCoolingPage ? .overview : saved.destination
        }
        nonmutating set {
            if ReYogaConstants.isRendering {
                reviewPage = newValue.rawValue
            } else {
                savedPage = newValue.rawValue
            }
        }
    }

    private let actions: HardwareControlsActions
    public init(manager: HardwareManager, page: Int = 0, actions: HardwareControlsActions) {
        self.init(manager: manager, page: page, actions: actions, monitor: SystemMonitor())
    }

    init(manager: HardwareManager, page: Int = 0, actions: HardwareControlsActions, monitor: SystemMonitor) {
        self.manager = manager
        self._reviewPage = State(initialValue: page)
        self.actions = actions
        self._systemMonitor = StateObject(wrappedValue: monitor)
        export = manager.exportActivity
    }

    public var body: some View {
        dashboard
            .frame(minWidth: AppTheme.width, maxWidth: .infinity, minHeight: AppTheme.height, maxHeight: .infinity)
    }

    // Sidebar layout. Symbols share one square frame; the Colorful style puts them on equal tiles, as in
    // System Settings, so wide symbols such as the battery and round ones such as the gauge read as one size.
    private static let tileSize: CGFloat = 22
    private static let sidebarWidth: CGFloat = 164
    /// Wide enough for the window buttons, which sit over the sidebar.
    private static let collapsedSidebarWidth: CGFloat = 72
    private static let sidebarInset: CGFloat = 10
    private static let headerPadding: CGFloat = 16
    private static let sidebarDividerWidth: CGFloat = 1
    /// Window x of the page title while the sidebar is collapsed.
    static let collapsedPageTitleX = collapsedSidebarWidth + sidebarDividerWidth + headerPadding

    private var sidebarPages: [ControlsPage] {
        ControlsPage.sidebar.filter { $0 != .cooling || manager.showsCoolingPage }
    }

    private var sidebar: some View {
        VStack(alignment: sidebarCollapsed ? .center : .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: ReYogaBrand.menuImage(size: 22)).renderingMode(.template)
                    .frame(width: Self.tileSize).accessibilityHidden(true)

                if !sidebarCollapsed {
                    Text(localizedMessage("ReYogaSMC")).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
            }.padding(.horizontal, sidebarCollapsed ? 0 : 6).padding(.bottom, 14).padding(.top, 2)

            ForEach(sidebarPages, id: \.self) { destination in
                sidebarRow(destination)
            }

            Spacer()
            driverStatus
            Divider().padding(.vertical, 6)
            sidebarFooter
        }.buttonStyle(FeedbackButtonStyle()).padding(.horizontal, Self.sidebarInset).padding(.bottom, Self.sidebarInset)
            .frame(width: sidebarCollapsed ? Self.collapsedSidebarWidth : Self.sidebarWidth)
            .background(Color.primary.opacity(0.04).edgesIgnoringSafeArea(.top))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: sidebarCollapsed)
    }

    private func sidebarRow(_ destination: ControlsPage) -> some View {
        let selected = page == destination

        return Button(action: { page = destination }) {
            HStack(spacing: 9) {
                sidebarSymbol(destination, selected: selected)

                if !sidebarCollapsed {
                    Text(loc(destination.sidebarTitle)).font(.system(size: 13)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: sidebarCollapsed ? .center : .leading)
            .padding(.horizontal, sidebarCollapsed ? 0 : 6).padding(.vertical, 7)
            .foregroundColor(.primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.1) : Color.clear)
            )
            .contentShape(Rectangle())
        }.buttonStyle(NavigationButtonStyle())
            .modifier(StateAnimation(value: selected))
            .accessibilityLabel(loc(destination.title))
            .help(loc(destination.title))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarSymbol(_ destination: ControlsPage, selected: Bool) -> some View {
        let symbol = Image(systemName: destination.symbol).imageScale(.medium)

        switch colorStyle {
        case .colorful:
            symbol.font(.system(size: 11, weight: .semibold)).foregroundColor(.white)
                .frame(width: Self.tileSize, height: Self.tileSize)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(destination.tint))
                .accessibilityHidden(true)
        case .subtle:
            symbol.font(.system(size: 13)).foregroundColor(selected ? AppTheme.accent : .secondary)
                .frame(width: Self.tileSize, height: Self.tileSize)
                .accessibilityHidden(true)
        }
    }

    private var driverStatus: some View {
        let status = manager.isConnected ? loc(.sidebarStatusKextLoaded) : loc(.sidebarStatusKextUnloaded)
        let color = manager.isConnected ? AppTheme.connected : Color.secondary

        return HStack(spacing: 9) {
            Circle().fill(color).frame(width: 7, height: 7).frame(width: Self.tileSize, height: 16)

            if !sidebarCollapsed {
                Text(localizedMessage(status)).font(.system(size: 11, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
        }.foregroundColor(color)
            .frame(maxWidth: .infinity, alignment: sidebarCollapsed ? .center : .leading)
            .padding(.horizontal, sidebarCollapsed ? 0 : 6).padding(.vertical, 6)
            .help(localizedMessage(status)).accessibilityElement(children: .combine)
    }

    private var sidebarFooter: some View {
        let settings = Button(action: { page = (page == .settings ? .overview : .settings) }) {
            AnimatedSymbol("gearshape").frame(width: 18, height: 18)
                .padding(6)
                .foregroundColor(page == .settings ? AppTheme.accent : .secondary)
                .background(page == .settings ? Color.primary.opacity(0.1) : Color.clear)
                .cornerRadius(7).contentShape(Rectangle())
        }.keyboardShortcut(",", modifiers: .command).help(loc(.sidebarSettingsTooltip))
            .accessibilityLabel(loc(.sidebarSettingsTooltip))
            .accessibilityAddTraits(page == .settings ? .isSelected : [])

        return settings.frame(maxWidth: .infinity, alignment: sidebarCollapsed ? .center : .leading)
            .foregroundColor(.secondary)
    }

    private var dashboard: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().edgesIgnoringSafeArea(.top)
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(loc(page.title)).font(.system(size: 19, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)

                            if page == .performance {
                                ContextHelp(
                                    title: loc(page.title),
                                    message: "Charts show the last 60 seconds. Recording stores up to 300 samples. Export saves a local CSV file. Pausing, sleep and unavailable readings leave gaps. Network interfaces and storage drivers are measured separately; APFS volume capacities are not added together."
                                )
                            }
                        }

                        Text(localizedMessage(pageSubtitle)).font(.system(size: 11)).foregroundColor(.secondary)
                    }

                    Spacer()

                    if export.running {
                        Button(action: { page = .diagnostics }) {
                            SymbolLabel("Export in progress…", systemImage: "arrow.down.doc")
                                .font(.caption).foregroundColor(.secondary)
                        }.buttonStyle(FeedbackButtonStyle())
                    }

                    if showsApplyingStatus {
                        SymbolLabel("Applying change…", systemImage: "hourglass")
                            .font(.caption).foregroundColor(.secondary)
                            .transition(.opacity)
                    }

                    if page != .settings {
                        Button(action: { manager.refreshAll() }) { AnimatedSymbol("arrow.clockwise").frame(
                            width: 28,
                            height: 28
                        ) }.buttonStyle(FeedbackButtonStyle())
                            .help(loc(.commonRefresh)).accessibilityLabel(loc(.commonRefresh))
                    } else {
                        Button(action: { page = .overview }) {
                            HStack(spacing: 4) {
                                AnimatedSymbol("chevron.left").frame(width: 14, height: 14)
                                Text(loc(.commonBack))
                            }.font(.system(size: 12))
                        }.buttonStyle(FeedbackButtonStyle())
                    }
                }.modifier(StateAnimation(value: showsApplyingStatus))
                    // A change already applying when the window opens has been running for a while.
                    .onAppear { showsApplyingStatus = manager.isApplying }
                    .onChange(of: manager.isApplying) { applying in
                        guard applying else {
                            showsApplyingStatus = false

                            return
                        }

                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.applyingStatusDelay) {
                            showsApplyingStatus = manager.isApplying
                        }
                    }
                    .padding(.horizontal, Self.headerPadding).padding(.vertical, 12)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if manager.firmwareEventsUnavailable {
                            VStack(alignment: .leading, spacing: 8) {
                                SymbolLabel(
                                    localizedMessage("Firmware events are unavailable. Retry the driver connection."),
                                    systemImage: "exclamationmark.triangle"
                                )
                                .font(.system(size: 12)).foregroundColor(.orange)
                                Button(loc(.driverRetryConnection)) { actions.retryDriverConnection() }
                                    .disabled(manager.driverState == .checking)
                            }
                        }

                        if manager.driverState != .ready {
                            VStack(alignment: .leading, spacing: 8) {
                                SymbolLabel(manager.driverMessage, systemImage: "exclamationmark.triangle")
                                    .font(.system(size: 12)).foregroundColor(.orange)
                                Button(loc(.driverRetryConnection)) { actions.retryDriverConnection() }
                                    .disabled(manager.driverState == .checking)
                            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.06)).cornerRadius(8)
                        }

                        switch page {
                        case .settings:
                            SettingsPage(manager: manager, actions: actions, updater: updater)
                        case .overview:
                            OverviewPage(
                                manager: manager,
                                openBatteryReport: { page = .battery },
                                openPerformance: {
                                    performanceSection = "sensors"
                                    page = .performance
                                }
                            )
                        case .device:
                            LightingControlsPage(manager: manager)
                        case .cooling:
                            CoolingControlsPage(manager: manager)
                        case .battery:
                            BatteryReportPage(manager: manager)
                        case .lighting:
                            LightingControlsPage(manager: manager)
                        case .diagnostics:
                            DiagnosticsPage(manager: manager)
                        case .performance:
                            PerformancePage(manager: manager, monitor: systemMonitor)
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: .infinity).layoutPriority(1)
            }
        }.frame(minWidth: AppTheme.width, maxWidth: .infinity, minHeight: AppTheme.height, maxHeight: .infinity)
            // One background for the sidebar, header and page, so the window is solid or translucent as a whole.
            .background(WindowBackground().edgesIgnoringSafeArea(.top))
    }

    private var pageSubtitle: String {
        return loc(page.subtitle)
    }
}

/// Hosts the title bar controls and keeps the sidebar symbol at the page title's x while the sidebar is
/// collapsed, in both sidebar states. AppKit places a leading title bar accessory after the window buttons, and
/// that x is not the same in every window, so the offset is measured after layout instead of fixed.
final class TitlebarControlsView: NSView {
    /// Room for the offset; the window buttons end well within this distance of the page title.
    private static let maximumOffset: CGFloat = 40
    private let content: NSHostingView<TitlebarControls>

    init(showAbout: @escaping () -> Void) {
        content = NSHostingView(rootView: TitlebarControls(showAbout: showAbout))
        super.init(frame: NSRect(
            x: 0,
            y: 0,
            width: TitlebarControls.width + Self.maximumOffset,
            height: TitlebarControls.height
        ))
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let windowX = convert(NSPoint.zero, to: nil).x
        let target = HardwareControlsView.collapsedPageTitleX - TitlebarControls.sidebarSymbolInset
        let offset = min(max(0, target - windowX), Self.maximumOffset)
        content.frame = NSRect(x: offset, y: 0, width: TitlebarControls.width, height: bounds.height)
    }
}

/// Sidebar and About buttons in the title bar next to the window buttons.
struct TitlebarControls: View {
    private static let buttonWidth: CGFloat = 28
    private static let buttonSpacing: CGFloat = 2
    /// Exactly the two buttons, so the hosting view does not center them inside spare width.
    static let width = buttonWidth * 2 + buttonSpacing
    static let height: CGFloat = 28
    private static let symbolPointSize: CGFloat = 14
    private static let sidebarSymbol = "sidebar.left"
    /// Space between the sidebar button's left edge and the first drawn column of its symbol. The symbol is
    /// centered in the button, and its image has blank margins, so the drawn edge is found in a bitmap.
    static let sidebarSymbolInset: CGFloat = {
        let configuration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: sidebarSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else {
            return 0
        }

        let scale = 2
        let width = Int(symbol.size.width.rounded(.up)) * scale
        let height = Int(symbol.size.height.rounded(.up)) * scale
        var drawnColumn = 0
        if let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            symbol.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            drawnColumn = (0 ..< width).first { x in
                (0 ..< height).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
            } ?? 0
        }

        return (buttonWidth - symbol.size.width) / 2 + CGFloat(drawnColumn) / CGFloat(scale)
    }()

    let showAbout: () -> Void
    @AppStorage("SidebarCollapsed") private var sidebarCollapsed = false

    var body: some View {
        let label = loc(sidebarCollapsed ? .sidebarShowLabels : .sidebarHideLabels)

        HStack(spacing: Self.buttonSpacing) {
            Button(action: { sidebarCollapsed.toggle() }) {
                Image(systemName: Self.sidebarSymbol).font(.system(size: Self.symbolPointSize))
                    .frame(width: Self.buttonWidth, height: 24).contentShape(Rectangle())
            }.buttonStyle(FeedbackButtonStyle())
                .keyboardShortcut("s", modifiers: [.command, .control])
                .help(label).accessibilityLabel(label)

            Button(action: showAbout) {
                Image(systemName: "info.circle").font(.system(size: Self.symbolPointSize))
                    .frame(width: Self.buttonWidth, height: 24).contentShape(Rectangle())
            }.buttonStyle(FeedbackButtonStyle())
                .help(loc(.sidebarAboutApp)).accessibilityLabel(loc(.sidebarAboutApp))
        }.foregroundColor(.secondary)
    }
}

private extension ControlsPage {
    /// Tile color behind the page symbol in the sidebar.
    var tint: Color {
        switch self {
        case .overview:
            return Color(NSColor.systemBlue)
        case .performance:
            return Color(NSColor.systemPurple)
        case .cooling:
            return Color(NSColor.systemTeal)
        case .battery:
            return Color(NSColor.systemGreen)
        case .lighting:
            return Color(NSColor.systemIndigo)
        case .diagnostics:
            return Color(NSColor.systemPink)
        case .device, .settings:
            return Color(NSColor.systemGray)
        }
    }
}
