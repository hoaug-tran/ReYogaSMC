"""Balanced telemetry rows and bounded interpolation of measured samples."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class PresentationSupportTests(unittest.TestCase):
    def check(self, source, files):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            main = root / 'main.swift'
            main.write_text(source, encoding='utf-8')
            executable = root / 'checks'
            built = subprocess.run(
                ['swiftc', '-swift-version', '5', *[str(ROOT / f) for f in files], str(main), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    @unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
    def test_monitoring_tabs_fill_width_and_preserve_selection(self):
        source = (ROOT / 'ReYogaSMCApp/Views/Controls/PerformancePage.swift').read_text(encoding='utf-8')
        tabs = function(source, 'private struct MonitoringTabs:')
        container = function(source, 'private final class FullWidthSegmentsContainer:')
        control = function(source, 'private final class FullWidthSegments:')
        self.check(
            'import AppKit\nimport SwiftUI\nfunc localizedMessage(_ value: String) -> String { value }\n'
            + tabs
            + '\n'
            + container
            + '\n'
            + control
            + r'''
let app = NSApplication.shared
var selection = "cpu"
private let tabs = MonitoringTabs(items: ["cpu", "memory", "gpu"], labels: ["CPU", "Memory", "GPU"],
    selection: Binding(get: { selection }, set: { selection = $0 }))
private let coordinator = tabs.makeCoordinator()
private let input = FullWidthSegments(labels: ["CPU", "Memory", "GPU"], trackingMode: .selectOne, target: nil, action: nil)
input.selectedSegment = 2
coordinator.select(input)
precondition(selection == "gpu", "Native tab selection lost its stable ID")
input.selectedSegment = -1
coordinator.select(input)
precondition(selection == "gpu", "Invalid selection changed the current category")
private func find(_ view: NSView) -> FullWidthSegments? {
    if let control = view as? FullWidthSegments { return control }
    return view.subviews.lazy.compactMap { find($0) }.first
}
for width in [CGFloat(480), CGFloat(720)] {
    let host = NSHostingView(rootView: tabs.frame(maxWidth: .infinity).frame(height: 24))
    host.frame = NSRect(x: 0, y: 0, width: width, height: 24)
    host.layoutSubtreeIfNeeded()
    guard let control = find(host) else { preconditionFailure("Native monitoring tabs missing") }
    let rect = control.convert(control.bounds, to: host)
    precondition(abs(rect.minX) <= 1 && abs(rect.width - width) <= 1,
        "Monitoring tabs must share the chart's leading edge and full width (got \(rect) for width \(width))")
    precondition(control.segmentDistribution == .fillEqually)
}
print("PASS monitoring tabs fill chart width, retain leading edge and dispatch stable selections")
''',
            [],
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
    def test_hud_wraps_wide_localized_text(self):
        source = (ROOT / 'ReYogaSMCApp/Views/HUD/StatusHUD.swift').read_text(encoding='utf-8')
        hud = function(source, 'final class HUDContentView:')
        self.check(
            'import AppKit\nfunc localizedMessage(_ value: String) -> String { value }\n' + hud + r'''
let app = NSApplication.shared
let view = HUDContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
let icon = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
let longText = "未匹配到唯一兼容的硬件配置。请导出诊断以供固件审核。"
_ = view.configure(prompt: longText, image: icon)
precondition(!view.detail.isHidden && view.detail.stringValue == longText, "Wide localized text was truncated")
_ = view.configure(prompt: longText, image: nil)
precondition(!view.detail.isHidden && view.detail.stringValue == longText, "Wide localized text without an icon was truncated")
_ = view.configure(prompt: "Ready", image: icon)
precondition(view.detail.isHidden && view.title.stringValue == "Ready", "Short title unexpectedly wrapped")
''',
            [],
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
    def test_sensor_tiles_render_at_narrow_and_wide_widths(self):
        self.check(
            r'''
import AppKit
import SwiftUI
enum LocalizedKey { case commonUnavailable }
func loc(_ key: LocalizedKey) -> String { "Unavailable" }
func localizedMessage(_ key: String, _ arguments: CVarArg...) -> String { key }
struct SymbolLabel: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) { self.title = title; self.systemImage = systemImage }
    var body: some View { Text(title) }
}
enum MetricFormat {
    static func sensorValue(_ reading: ThermalReading) -> String { String(reading.value) }
}
final class HardwareManager: ObservableObject {
    @Published var sensorReadings: [ThermalReading] = []
    let telemetryStatus = ""
}
let app = NSApplication.shared
func drain() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
func height(count: Int, width: CGFloat) -> CGFloat {
    let manager = HardwareManager()
    let suite = "org.reyoga.LayoutTest." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set((0..<count).map(String.init).joined(separator: ","), forKey: "PinnedSensorKeys")
    defer { defaults.removePersistentDomain(forName: suite) }
    manager.sensorReadings = (0..<count).map {
        ThermalReading(id: String($0), name: "CPU", source: "fixture", value: 45, unit: "°C")
    }
    let controller = NSHostingController(rootView: TelemetrySummary(manager: manager).frame(width: width).fixedSize(horizontal: false, vertical: true).defaultAppStorage(defaults))
    controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
    controller.view.layoutSubtreeIfNeeded()
    drain()
    return controller.view.fittingSize.height
}
for count in 1...10 {
    let narrow = height(count: count, width: 464)
    let wide = height(count: count, width: 860)
    precondition(narrow >= 60 && wide >= 60, "Sensor cards disappeared during layout")
    precondition(wide <= narrow + 1, "Wider layout added rows")
}
print("PASS nonempty native sensor tiles at both supported widths")
''',
            [
                'ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift',
                'ReYogaSMCApp/Views/Components/TelemetryLayout.swift',
                'ReYogaSMCApp/Hardware/Controls/PowerProfileID.swift',
                'ReYogaSMCApp/Views/Components/AppTheme.swift',
                'ReYogaSMCApp/Views/Components/TelemetrySummary.swift',
            ],
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'SwiftUI requires macOS')
    def test_chart_fill_preserves_gaps_and_observed_path(self):
        self.check(
            r'''
import AppKit
import SwiftUI
enum LocalizedKey { case commonUnavailable }
func loc(_ key: LocalizedKey) -> String { "Unavailable" }
func localizedMessage(_ key: String, _ arguments: CVarArg...) -> String { key }
let points: [MetricHistoryChart.Point] = [
    .init(time: 54, value: 40), .init(time: 55, value: 60), .init(time: 56, value: nil),
    .init(time: 57, value: 50), .init(time: 58, value: 70),
    .init(time: 59, value: 80, segment: 1), .init(time: 60, value: 90, segment: 1)
]
let chart = MetricHistoryChart(points: points, ceiling: 100, title: "CPU", value: "90%")
let paths = chart.plotPaths(in: CGSize(width: 60, height: 100))
var lineMoves = 0, curves = 0, closedAreas = 0
paths.line.forEach { element in
    switch element {
    case .move: lineMoves += 1
    case .curve: curves += 1
    default: fatalError("Filled area altered the observation line")
    }
}
paths.area.forEach { if case .closeSubpath = $0 { closedAreas += 1 } }
precondition(lineMoves == 3 && curves == 3 && closedAreas == 3)
for x in [54.5, 57.5, 59.5] { precondition(paths.area.contains(CGPoint(x: x, y: 95))) }
for x in [53.0, 55.5, 56.5, 58.5] { precondition(!paths.area.contains(CGPoint(x: x, y: 95)), "Area bridged an unavailable sample or lifecycle boundary") }
let empty = MetricHistoryChart(points: [], ceiling: 100, title: "CPU", value: "Unavailable")
precondition(empty.plotPaths(in: CGSize(width: 60, height: 100)).area.isEmpty)
precondition(chart.plotPaths(in: CGSize(width: 0, height: 100)).line.isEmpty)
let invalid = MetricHistoryChart(points: points, ceiling: .nan, title: "CPU", value: "Unavailable")
precondition(invalid.plotPaths(in: CGSize(width: 60, height: 100)).area.isEmpty)
print("PASS line geometry, independent fill regions, invalid sizes and missing-data gaps")
''',
            [
                'ReYogaSMCApp/Hardware/Sensors/SystemMetrics.swift',
                'ReYogaSMCApp/Hardware/Controls/PowerProfileID.swift',
                'ReYogaSMCApp/Views/Components/AppTheme.swift',
                'ReYogaSMCApp/Views/Components/MetricCurve.swift',
                'ReYogaSMCApp/Views/Components/MetricHistoryChart.swift',
            ],
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
    def test_chart_and_battery_contrast_against_tinted_surfaces(self):
        self.check(
            r'''
import AppKit
import SwiftUI
func components(_ color: NSColor) -> [Double] {
    let rgb = color.usingColorSpace(.sRGB)!
    return [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
}
func luminance(_ rgb: [Double]) -> Double {
    let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return zip(linear, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
}
func ratio(_ first: [Double], _ second: [Double]) -> Double {
    let a = luminance(first), b = luminance(second)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
}
for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
        let background = components(NSColor.windowBackgroundColor)
        let surface = components(NSColor.controlBackgroundColor)
        let dark = name == .darkAqua || name == .accessibilityHighContrastDarkAqua
        let opacity = dark ? 0.30 : 0.24
        let palette = [AppTheme.cpu, AppTheme.gpu, AppTheme.memory, AppTheme.storage, AppTheme.warning, AppTheme.connected, AppTheme.Colors.lowBattery]
        for color in palette {
            let foreground = components(NSColor(color))
            let filled = zip(background, foreground).map { $0 * (1 - opacity) + $1 * opacity }
            let badge = zip(surface, foreground).map { $0 * 0.9 + $1 * 0.1 }
            precondition(ratio(foreground, filled) >= 3, "Chart trace lost contrast over its fill in \(name)")
            precondition(ratio(foreground, badge) >= 3, "Battery digits lost contrast over their tint in \(name)")
        }
    }
}
print("PASS chart and large battery digits meet 3:1 against maximum tint in all appearances")
''',
            ['ReYogaSMCApp/Hardware/Controls/PowerProfileID.swift', 'ReYogaSMCApp/Views/Components/AppTheme.swift'],
        )

    @unittest.skipUnless(sys.platform == 'darwin', 'AppKit requires macOS')
    def test_battery_color_boundaries_and_low_power_priority(self):
        self.check(
            r'''
import AppKit
import SwiftUI
struct SymbolLabel: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) { self.title = title; self.systemImage = systemImage }
    var body: some View { Label(title, systemImage: systemImage) }
}
func color(_ value: Color) -> NSColor { NSColor(value).usingColorSpace(.sRGB)! }
func equal(_ first: Color, _ second: Color) -> Bool {
    let a = color(first), b = color(second)
    return abs(a.redComponent - b.redComponent) < 0.001 && abs(a.greenComponent - b.greenComponent) < 0.001 && abs(a.blueComponent - b.blueComponent) < 0.001
}
func live(_ percent: Int, charging: Bool = false) -> LiveBatterySnapshot {
    LiveBatterySnapshot(properties: ["CurrentCapacity": percent, "MaxCapacity": 100, "IsCharging": charging, "BatteryInstalled": true])
}
for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
        for percent in [0, 19, 20, 39, 40, 79, 80, 100] {
            let actual = BatteryValueFormat.chargeColor(live(percent))
            let expected: Color = percent < 20 ? AppTheme.Colors.lowBattery : percent < 40 ? AppTheme.warning : percent < 80 ? AppTheme.cpu : AppTheme.connected
            precondition(equal(actual, expected))
        }
        precondition(equal(BatteryValueFormat.chargeColor(live(15, charging: true), lowPowerMode: true), AppTheme.Colors.lowBattery))
        precondition(equal(BatteryValueFormat.chargeColor(live(60, charging: true)), AppTheme.connected))
        precondition(equal(BatteryValueFormat.chargeColor(live(90, charging: true), lowPowerMode: true), AppTheme.warning))
        precondition(equal(BatteryValueFormat.chargeColor(LiveBatterySnapshot(properties: [:])), .secondary))
        precondition(equal(BatteryValueFormat.chargeColor(LiveBatterySnapshot(properties: ["BatteryInstalled": false, "CurrentCapacity": 90, "MaxCapacity": 100])), .secondary))
    }
}
if #available(macOS 12.0, *) {
    var delivered = false
    let subscription = BatteryValueFormat.powerStateChanges().sink { _ in
        precondition(Thread.isMainThread, "Power state changed UI off the main thread")
        delivered = true
    }
    DispatchQueue.global().sync {
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
    }
    let deadline = Date().addingTimeInterval(2)
    while !delivered && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(delivered)
    delivered = false
    NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
    subscription.cancel()
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    precondition(!delivered, "Cancelled power subscription still delivered a value")
}
print("PASS battery boundaries, charging, Low Power Mode, absent battery and all appearances")
''',
            [
                'ReYogaSMCApp/Shared/LocalizedKey.swift',
                'ReYogaSMCApp/Hardware/Sensors/BatterySnapshot.swift',
                'ReYogaSMCApp/Hardware/Controls/PowerProfileID.swift',
                'ReYogaSMCApp/Views/Components/AppTheme.swift',
                'ReYogaSMCApp/Views/Components/BatterySummary.swift',
            ],
        )

    def test_all_sensor_counts_fill_balanced_rows(self):
        self.check(
            r'''
import Foundation
precondition(TelemetryLayout.rows(count: 0, width: 480).isEmpty)
precondition(TelemetryLayout.defaultOptionalSensors(["cpu", "smc:TM0P", "smc:TM0D", "smc:TH0a", "battery"]) == ["smc:TM0P", "smc:TH0a"])
precondition(TelemetryLayout.defaultOptionalSensors(["smc:TH0a", "storage:1", "smc:TM0D"]) == ["storage:1", "smc:TM0D"])
precondition(TelemetryLayout.rows(count: 3, width: .nan).isEmpty)
precondition(TelemetryLayout.rows(count: 3, width: 464).map { $0.count } == [3])
precondition(TelemetryLayout.rows(count: 4, width: 464).map { $0.count } == [2, 2])
precondition(TelemetryLayout.rows(count: 5, width: 464).map { $0.count } == [3, 2])
precondition(TelemetryLayout.rows(count: 7, width: 464).map { $0.count } == [3, 2, 2])
for width in [120.0, 280, 320, 464, 680, 860, 1200] {
    for count in 1...24 {
        let rows = TelemetryLayout.rows(count: count, width: width)
        precondition(rows.flatMap { Array($0) } == Array(0..<count), "Sensor omitted or duplicated")
        precondition(rows.allSatisfy { !$0.isEmpty }, "Empty card row")
        let sizes = rows.map { $0.count }
        precondition(sizes.max()! - sizes.min()! <= 1, "Unbalanced final row")
        for row in rows {
            let tileWidth = (width - Double(row.count - 1) * TelemetryLayout.spacing) / Double(row.count)
            precondition(tileWidth >= TelemetryLayout.minimumTileWidth || row.count == 1)
            precondition(abs(tileWidth * Double(row.count) + Double(row.count - 1) * TelemetryLayout.spacing - width) < 0.001)
        }
    }
}
print("PASS every sensor appears once; balanced rows fill all available width")
''',
            ['ReYogaSMCApp/Views/Components/TelemetryLayout.swift'],
        )

    def test_curve_preserves_measurements_extrema_and_gaps(self):
        self.check(
            r'''
import Foundation
func sample(_ time: Double, _ value: Double?, _ continuity: UInt64 = 0) -> MetricCurve.Sample {
    MetricCurve.Sample(time: time, value: value, continuity: continuity)
}
let input = [sample(0, 0), sample(0.5, 100), sample(1.2, 20), sample(2, 20), sample(3, 80)]
let segments = MetricCurve.segments(input)
precondition(segments.count == input.count - 1)
for (index, segment) in segments.enumerated() {
    precondition(segment.start.x == input[index].time && segment.start.y == input[index].value)
    precondition(segment.end.x == input[index + 1].time && segment.end.y == input[index + 1].value)
    let low = min(segment.start.y, segment.end.y), high = max(segment.start.y, segment.end.y)
    var previous = segment.start.y
    for step in 1...100 {
        let t = Double(step) / 100, inverse = 1 - t
        let value = inverse * inverse * inverse * segment.start.y + 3 * inverse * inverse * t * segment.control1.y
            + 3 * inverse * t * t * segment.control2.y + t * t * t * segment.end.y
        precondition(value >= low - 0.0001 && value <= high + 0.0001, "Invented an extreme")
        if segment.end.y >= segment.start.y { precondition(value >= previous - 0.0001) }
        else { precondition(value <= previous + 0.0001) }
        previous = value
    }
}
let interrupted = [sample(0, 2), sample(1, 3), sample(2, nil), sample(3, 4), sample(4, 5, 1), sample(5, 6, 1), sample(10, 7, 1)]
let split = MetricCurve.segments(interrupted)
precondition(split.count == 2 && split[0].start.x == 0 && split[1].start.x == 4, "Curve crossed a missing sample, pause or sleep")
precondition(MetricCurve.segments([sample(0, 1)]).isEmpty)
precondition(MetricCurve.segments([sample(0, .infinity), sample(1, 2)]).isEmpty)
let line = MetricCurve.segments([sample(0, 0), sample(1, 90)])[0]
precondition(abs(line.control1.y - 30) < 0.0001 && abs(line.control2.y - 60) < 0.0001)
print("PASS exact samples, monotonic intervals, bounded extrema and missing-data continuity")
''',
            ['ReYogaSMCApp/Views/Components/MetricCurve.swift'],
        )
