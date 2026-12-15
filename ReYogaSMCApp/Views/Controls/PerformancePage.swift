import SwiftUI
import AppKit

struct PerformancePage: View {
    @ObservedObject var manager: HardwareManager
    @ObservedObject var monitor: SystemMonitor
    @AppStorage("PerformanceSection") private var section = "cpu"
    @AppStorage("LogicalCPUCharts") private var logical = false
    @State private var networkDevice = ""
    @State private var storageDevice = ""
    @State private var showAllInterfaces = false
    private var device: String {
        get { activeSection == "network" ? networkDevice : storageDevice }
        nonmutating set { if activeSection == "network" { networkDevice = newValue } else { storageDevice = newValue } }
    }
    @State private var sensor = ""
    @State private var paused = false
    @State private var exporting = false
    @State private var exportStatus = ""
    @AppStorage("PinnedSensorKeys") private var pinned = "*"

    private let sections = ["cpu", "memory", "storage", "network", "sensors"]
    private let labels = ["cpu": "CPU", "memory": "Memory", "storage": "Storage", "network": "Network", "sensors": "Sensors"]
    private var latest: SystemSample? { monitor.samples.last }
    private var activeSection: String { sections.contains(section) ? section : "cpu" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker(localizedMessage("Performance category"), selection: $section) {
                ForEach(sections, id: \.self) { key in Text(localizedMessage(labels[key] ?? key)).tag(key) }
            }.pickerStyle(SegmentedPickerStyle()).labelsHidden().accessibilityLabel(localizedMessage("Performance category"))
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 5) {
                    Text(localizedMessage(paused ? "Sampling paused" : monitor.warmingUp ? "Collecting data..." : "Last 60 seconds"))
                        .font(.caption).foregroundColor(.secondary)
                    ContextHelp(title: "Performance", message: "History is collected while this page is open. Pausing, sleep and missing readings leave gaps.")
                }
                Spacer()
                Button(localizedMessage(paused ? "Resume" : "Pause")) {
                    paused.toggle()
                    if paused { monitor.stop() } else { start() }
                }
            }
            HStack(spacing: 8) {
                Button(localizedMessage(monitor.recording ? "Stop recording" : "Record CSV")) {
                    if monitor.recording { monitor.endRecording() } else { monitor.beginRecording() }
                }.disabled(exporting)
                if monitor.recordedSamples > 0 {
                    Text(localizedMessage("%@ samples", String(monitor.recordedSamples))).font(.caption).foregroundColor(.secondary)
                    Button(localizedMessage("Save CSV...")) { saveRecording() }.disabled(exporting)
                }
                ContextHelp(title: "Record CSV", message: "Records up to five minutes of CPU, memory, storage, network and sensor readings for comparison or troubleshooting. Save CSV exports the recording to a file. Nothing is uploaded.")
            }
            if !exportStatus.isEmpty { Text(localizedMessage(exportStatus)).font(.caption).foregroundColor(.secondary) }
            if monitor.samples.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(localizedMessage("Collecting data...")).font(.callout).foregroundColor(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
            }
            else if activeSection == "cpu" { cpu }
            else if activeSection == "memory" { memory }
            else if activeSection == "sensors" { sensors }
            else { transfers }
            if let errors = latest?.errors, !errors.isEmpty {
                ForEach(errors, id: \.self) { error in
                    Text(localizedMessage(error)).font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .onAppear { if !paused { start() } }
        .onDisappear { monitor.endRecording(); monitor.stop() }
        .background(SamplingWindowVisibility { visible in
            guard !ReYogaConstants.isRendering else { return }
            if visible && !paused { start() } else { monitor.stop() }
        }.frame(width: 0, height: 0))
    }

    private func saveRecording() {
        let panel = NSSavePanel()
        panel.allowedFileTypes = ["csv"]; panel.nameFieldStringValue = "ReYogaSMC.csv"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        exporting = true; exportStatus = "Saving recording..."
        monitor.exportRecording(to: file) { result in
            exporting = false
            switch result {
            case .success: exportStatus = "Recording saved"
            case .failure(let error): exportStatus = error.localizedDescription
            }
        }
    }

    private func start() {
        monitor.start { [weak manager] in
            guard let manager = manager, !manager.isShuttingDown else { return ([], nil) }
            return (manager.monitoringReadings, manager.powerProfilesReady && (1...3).contains(manager.powerProfile) ? manager.powerProfile : nil)
        }
    }

    private var cpu: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: manager.cpuBrand).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MetricFormat.percent(latest?.cpuPercent)).font(.system(size: 24, weight: .semibold, design: .monospaced))
                    HStack(spacing: 5) {
                        Text(localizedMessage("Total CPU usage")).font(.caption).foregroundColor(.secondary)
                        ContextHelp(title: "CPU", message: "Processor counts describe what macOS reports. Logical processors are not application threads.")
                    }
                }
                Spacer()
                Picker(localizedMessage("CPU graph"), selection: $logical) {
                    Text(localizedMessage("Overall")).tag(false)
                    Text(localizedMessage("Logical processors")).tag(true)
                }.labelsHidden().frame(width: 210).accessibilityLabel(localizedMessage("CPU graph"))
            }
            if logical {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    ForEach(0..<(latest?.logicalCPUPercent.count ?? 0), id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(localizedMessage("CPU %@", String(index)))
                                Spacer(minLength: 0)
                                Text(MetricFormat.percent(latest?.logicalCPUPercent[index]))
                            }.font(.system(size: 11, design: .monospaced))
                            chart(title: localizedMessage("CPU %@", String(index)), ceiling: 100, value: MetricFormat.percent(latest?.logicalCPUPercent[index])) { sample in
                                sample.logicalCPUPercent.indices.contains(index) ? sample.logicalCPUPercent[index] : nil
                            }.frame(height: 75)
                        }.padding(8).background(Color.primary.opacity(0.025)).cornerRadius(6)
                    }
                }
            } else {
                chart(title: "Total CPU usage", ceiling: 100, value: MetricFormat.percent(latest?.cpuPercent)) { $0.cpuPercent }.frame(height: 160)
            }
            chartFooter()
            HStack {
                if let cores = latest?.physicalCores { Text(localizedMessage("Physical cores: %@", String(cores))) }
                Spacer()
                if let count = latest?.logicalCPUPercent.count, count > 0 { Text(localizedMessage("Logical processors: %@", String(count))) }
            }.font(.caption).foregroundColor(.secondary)
        }
    }

    private var memory: some View {
        VStack(alignment: .leading, spacing: 12) {
            metricHeader("Memory used", value: MetricFormat.bytes(latest?.memory?.usedBytes))
            chart(title: "Memory used", ceiling: Double(latest?.memory?.physicalBytes ?? 1), value: MetricFormat.bytes(latest?.memory?.usedBytes), color: AppTheme.memory) {
                $0.memory.map { Double($0.usedBytes) }
            }.frame(height: 160)
            chartFooter()
            ControlSection(localizedMessage("Memory details"), help: "Used memory is not memory pressure. macOS can reuse cached files when applications need memory.") {
                ReportValueRow(localizedMessage("Physical memory"), MetricFormat.bytes(latest?.memory?.physicalBytes))
                ReportValueRow(localizedMessage("Wired memory"), MetricFormat.bytes(latest?.memory?.wiredBytes))
                ReportValueRow(localizedMessage("Compressed memory"), MetricFormat.bytes(latest?.memory?.compressedBytes))
                ReportValueRow(localizedMessage("Cached files"), MetricFormat.bytes(latest?.memory?.cachedBytes))
                ReportValueRow(localizedMessage("Swap used"), MetricFormat.bytes(latest?.memory?.swapBytes))
            }
        }
    }

    private var availableDevices: [DeviceRate] {
        guard activeSection == "network" else { return latest?.disks ?? [] }
        let devices = latest?.networks ?? []
        guard !showAllInterfaces else { return devices }
        return devices.filter { !$0.isVirtual || $0.id == device }
    }
    private var selectedDevice: DeviceRate? {
        if device.isEmpty { return availableDevices.first }
        if let live = availableDevices.first(where: { $0.id == device }) { return live }
        let historical = monitor.samples.reversed().lazy.compactMap { sample in
            (activeSection == "network" ? sample.networks : sample.disks).first { $0.id == device }
        }.first
        return historical.map { DeviceRate(id: $0.id, name: $0.name, receivedBytesPerSecond: nil,
            sentBytesPerSecond: nil, isVirtual: $0.isVirtual) }
    }

    private var transfers: some View {
        VStack(alignment: .leading, spacing: 12) {
            if activeSection == "network" {
                Toggle(localizedMessage("Show virtual interfaces"), isOn: $showAllInterfaces).font(.caption)
            }
            if !availableDevices.isEmpty || !device.isEmpty {
                HStack(spacing: 5) {
                    Picker(localizedMessage("Device"), selection: Binding(get: { device.isEmpty ? availableDevices.first?.id ?? "" : device }, set: { device = $0 })) {
                        if !device.isEmpty && !availableDevices.contains(where: { $0.id == device }) {
                            Text(localizedMessage("Selected device unavailable")).tag(device)
                        }
                        ForEach(availableDevices) { item in Text(verbatim: item.name).tag(item.id) }
                    }
                    ContextHelp(title: activeSection == "network" ? "Network" : "Storage", message: activeSection == "network" ?
                        "Each interface is shown separately. VPN and physical-interface traffic are not added together." :
                        "Activity is reported per storage driver, not per APFS volume. Missing counters are not zero activity.")
                }
            }
            if let selected = selectedDevice {
                transfer(title: activeSection == "network" ? "Download" : "Read", device: selected, received: true)
                transfer(title: activeSection == "network" ? "Upload" : "Write", device: selected, received: false)
            } else {
                Text(localizedMessage(activeSection == "network" ? "No active network counters available." : "No storage activity counters published by the driver."))
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if activeSection == "storage", let volumes = latest?.volumes, !volumes.isEmpty {
                ControlSection(localizedMessage("Volume capacity"), help: "APFS volumes can share space. Capacities are not added together.") {
                    ForEach(volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: volume.name).font(.system(size: 12, weight: .medium))
                            Text(localizedMessage("%@ available of %@", MetricFormat.bytes(volume.availableBytes), MetricFormat.bytes(volume.totalBytes)))
                                .font(.caption).foregroundColor(.secondary)
                        }.padding(.vertical, 5)
                    }
                }
            }
        }
    }

    private func transfer(title: String, device: DeviceRate, received: Bool) -> some View {
        let value = received ? device.receivedBytesPerSecond : device.sentBytesPerSecond
        let values = monitor.samples.map { rate($0, id: device.id, received: received) }
        // A scale based on the full visible window avoids jumps on each new sample.
        let maximum = values.compactMap { $0 }.max() ?? 0
        let ceiling = max(1024, pow(2, ceil(log2(max(1, maximum)))))
        let incomingColor = activeSection == "storage" ? AppTheme.storage : AppTheme.cpu
        return VStack(alignment: .leading, spacing: 6) {
            metricHeader(title, value: MetricFormat.rate(value))
            chart(title: title, ceiling: ceiling, value: MetricFormat.rate(value), color: received ? incomingColor : AppTheme.gpu) {
                rate($0, id: device.id, received: received)
            }.frame(height: 95)
            chartFooter()
        }
    }

    private func rate(_ sample: SystemSample, id: String, received: Bool) -> Double? {
        let value = (activeSection == "network" ? sample.networks : sample.disks).first { $0.id == id }
        return received ? value?.receivedBytesPerSecond : value?.sentBytesPerSecond
    }

    private var sensors: some View {
        VStack(alignment: .leading, spacing: 12) {
            let readings = latest?.thermal ?? []
            let selected = sensor.isEmpty ? readings.first : readings.first { $0.id == sensor }
            if !readings.isEmpty {
                ControlSection(localizedMessage("Available sensors")) {
                    ForEach(readings) { reading in
                        Button(action: { sensor = reading.id }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(localizedMessage(reading.name)).font(.system(size: 12, weight: .medium))
                                    Text(verbatim: reading.source).font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(MetricFormat.sensor(reading)).font(.system(size: 12, design: .monospaced))
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(PlainButtonStyle())
                    }
                }
            }
            if !readings.isEmpty || !sensor.isEmpty {
                HStack(spacing: 5) {
                    Picker(localizedMessage("Sensor"), selection: Binding(get: { sensor.isEmpty ? readings.first?.id ?? "" : sensor }, set: { sensor = $0 })) {
                        if !sensor.isEmpty && selected == nil { Text(localizedMessage("Selected sensor unavailable")).tag(sensor) }
                        ForEach(readings) { reading in Text(localizedMessage(reading.name)).tag(reading.id) }
                    }
                    ContextHelp(title: "Sensors", message: "Sensor history uses the available hardware readings. Additional SMC temperatures refresh every 5 seconds. Hover over a reading to see its source.")
                }
            }
            if let selected = selected {
                metricHeader(selected.name, value: MetricFormat.sensor(selected))
                let values = monitor.samples.compactMap { $0.thermal.first { $0.id == selected.id && $0.source == selected.source && $0.generation == selected.generation }?.value }
                let ceiling = selected.unit == "RPM" ? max(1000, ceil((values.max() ?? 0) / 1000) * 1000) : max(100, ceil((values.max() ?? 0) / 10) * 10)
                chart(title: selected.name, ceiling: ceiling, value: MetricFormat.sensor(selected), color: AppTheme.sensorColor(id: selected.id, unit: selected.unit)) { sample in
                    sample.thermal.first { $0.id == selected.id && $0.source == selected.source && $0.generation == selected.generation }?.value
                }.frame(height: 140)
                Text(localizedMessage(selected.source)).font(.caption).foregroundColor(.secondary)
                if let low = values.min(), let high = values.max() {
                    HStack {
                        Text(localizedMessage("Minimum: %@", MetricFormat.sensor(ThermalReading(id: selected.id, name: selected.name, source: selected.source, value: low, unit: selected.unit))))
                        Spacer()
                        Text(localizedMessage("Maximum: %@", MetricFormat.sensor(ThermalReading(id: selected.id, name: selected.name, source: selected.source, value: high, unit: selected.unit))))
                    }.font(.caption).foregroundColor(.secondary)
                }
                if selected.id != "cpu", selected.id != "gpu", selected.unit != "RPM" {
                    Toggle(localizedMessage("Show on Overview"), isOn: Binding(get: { isPinned(selected.id) }, set: { pin(selected.id, enabled: $0) }))
                        .font(.system(size: 12))
                }
                if let profile = latest?.profile {
                    Text(localizedMessage("Observed power profile: %@", localizedMessage(controlValueLabel("SmartFanMode", target: profile))))
                        .font(.caption).foregroundColor(.secondary)
                }
                if let cpu = latest?.cpuPercent {
                    Divider()
                    metricHeader("Total CPU usage", value: MetricFormat.percent(cpu))
                    chart(title: "Total CPU usage", ceiling: 100, value: MetricFormat.percent(cpu)) { $0.cpuPercent }
                        .frame(height: 70)
                }
                if !profileChanges.isEmpty {
                    ControlSection(localizedMessage("Observed profile changes")) {
                        ForEach(Array(profileChanges.suffix(3)), id: \.id) { sample in
                            Text(localizedMessage("%@ seconds ago: %@", String(Int(max(0, (latest?.id ?? sample.id) - sample.id))),
                                localizedMessage(controlValueLabel("SmartFanMode", target: sample.profile ?? 0))))
                                .font(.caption).padding(.vertical, 3)
                        }
                    }
                }
            } else {
                Text(localizedMessage("No valid sensor readings available."))
                    .foregroundColor(.secondary).font(.callout)
            }
        }
    }

    private var profileChanges: [SystemSample] {
        zip(monitor.samples, monitor.samples.dropFirst()).compactMap { previous, current in
            guard let before = previous.profile, let after = current.profile,
                  before != after, previous.continuity == current.continuity,
                  current.id - previous.id <= 3 else { return nil }
            return current
        }
    }

    private func isPinned(_ id: String) -> Bool {
        pinned == "*" ? TelemetryLayout.defaultOptionalSensors((latest?.thermal ?? []).map { $0.id }).contains(id) : pinned.split(separator: ",").contains(Substring(id))
    }
    private func pin(_ id: String, enabled: Bool) {
        var keys = pinned == "*" ? TelemetryLayout.defaultOptionalSensors((latest?.thermal ?? []).map { $0.id }) : Set(pinned.split(separator: ",").map(String.init))
        if enabled { keys.insert(id) } else { keys.remove(id) }
        pinned = keys.sorted().joined(separator: ",")
    }

    private func metricHeader(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(localizedMessage(title)).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            Text(value).font(.system(size: 18, weight: .semibold, design: .monospaced))
        }
    }

    private func chart(title: String, ceiling: Double, value: String, color: Color = AppTheme.cpu,
                       reading: (SystemSample) -> Double?) -> some View {
        MetricHistoryChart(points: monitor.samples.map { .init(time: $0.id, value: reading($0), segment: $0.continuity) },
                           ceiling: ceiling, title: title, value: value, color: color,
                           events: profileChanges.map { (time: $0.id, label: localizedMessage("Observed power profile: %@", localizedMessage(controlValueLabel("SmartFanMode", target: $0.profile ?? 0)))) })
    }

    private func chartFooter() -> some View {
        HStack {
            Text(localizedMessage("60 seconds ago"))
            Spacer()
            Text(localizedMessage("Now"))
        }.font(.system(size: 10)).foregroundColor(.secondary)
    }
}

private struct SamplingWindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> SamplingWindowView { SamplingWindowView(changed: changed) }
    func updateNSView(_ view: SamplingWindowView, context: Context) { view.changed = changed }
}

private final class SamplingWindowView: NSView {
    var changed: (Bool) -> Void
    private var observers: [NSObjectProtocol] = []
    private var visibility: NSKeyValueObservation?
    private var visible: Bool?
    init(changed: @escaping (Bool) -> Void) { self.changed = changed; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        visibility = nil
        if let window = window {
            visibility = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateVisibility() }
            }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    DispatchQueue.main.async { self?.updateVisibility(closing: note.name == NSWindow.willCloseNotification) }
                })
            }
        }
        updateVisibility()
    }
    private func updateVisibility(closing: Bool = false) {
        let next = !closing && window?.isVisible == true && window?.isMiniaturized == false
        guard next != visible else { return }
        visible = next
        // Moving a hosting view can occur during a SwiftUI update pass.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.visible == next else { return }
            self.changed(next)
        }
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
}
