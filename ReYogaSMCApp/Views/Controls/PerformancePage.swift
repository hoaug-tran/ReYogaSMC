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
        nonmutating set {
            if activeSection == "network" {
                networkDevice = newValue
            } else {
                storageDevice = newValue
            }
        }
    }

    @State private var sensor = ""
    @State private var paused = false
    @State private var exporting = false
    @State private var exportStatus = ""
    @AppStorage("PinnedSensorKeys") private var pinned = "*"

    private let sections = ["cpu", "memory", "gpu", "storage", "network", "sensors"]
    private let labels = [
        "cpu": "CPU",
        "memory": "Memory",
        "gpu": "GPU",
        "storage": "Storage",
        "network": "Network",
        "sensors": "Sensors"
    ]
    private var latest: SystemSample? {
        monitor.samples.last
    }

    private var activeSection: String {
        sections.contains(section) ? section : "cpu"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(localizedMessage("Enable monitoring"), isOn: Binding(get: { monitor.enabled }, set: {
                monitor.setEnabled($0)
                paused = false

                if $0 {
                    start()
                }
            })).toggleStyle(SwitchToggleStyle())

            if monitor.enabled {
                MonitoringTabs(
                    items: sections,
                    labels: sections.map { localizedMessage(labels[$0] ?? $0) },
                    selection: $section
                )
                .frame(maxWidth: .infinity).frame(height: 24)
            }

            if monitor.enabled || monitor.recordedSamples > 0 {
                HStack(spacing: 8) {
                    if monitor.enabled {
                        Button(action: {
                            paused.toggle()

                            if paused {
                                monitor.endRecording()
                                monitor.stop()
                            } else {
                                start()
                            }
                        }) {
                            Label(localizedMessage(paused ? "Resume" : "Pause"), systemImage: paused ? "play" : "pause")
                        }

                        Divider().frame(height: 16)
                    }

                    Button(action: {
                        if monitor.recording {
                            monitor.endRecording()
                        } else {
                            monitor.beginRecording()
                        }
                    }) {
                        Label(
                            localizedMessage(monitor.recording ? "Stop recording" : "Start recording"),
                            systemImage: monitor.recording ? "stop.circle" : "record.circle"
                        )
                    }.disabled(exporting || !monitor.enabled || !monitor.running)

                    if monitor.recordedSamples > 0 {
                        Button(action: { saveRecording() }) {
                            Label(localizedMessage("Export CSV…"), systemImage: "square.and.arrow.up")
                        }.disabled(exporting)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            if !exportStatus.isEmpty {
                Text(localizedMessage(exportStatus)).font(.caption).foregroundColor(.secondary)
            }

            if !monitor.enabled {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "pause.circle").frame(width: 16, height: 16)
                    Text(localizedMessage("Monitoring is off"))
                }.font(.callout).foregroundColor(.secondary).padding(.vertical, 12)
            } else if monitor.samples.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(localizedMessage("Collecting data...")).font(.callout).foregroundColor(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
            } else if activeSection == "cpu" {
                cpu
            } else if activeSection == "memory" {
                memory
            } else if activeSection == "gpu" {
                graphics
            } else if activeSection == "sensors" {
                sensors
            } else {
                transfers
            }

            if monitor.enabled, let errors = latest?.errors, !errors.isEmpty {
                ForEach(errors, id: \.self) { error in
                    Text(localizedMessage(error)).font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .onAppear {
            #if DEBUG
                if ReYogaConstants.isRendering && monitor.previewPaused {
                    paused = true

                    return
                }
            #endif
            if !paused {
                start()
            }
        }
        .onDisappear { monitor.endRecording()
            monitor.stop()
        }
        .background(SamplingWindowVisibility { visible in
            guard !ReYogaConstants.isRendering else {
                return
            }

            if visible && !paused {
                start()
            } else {
                monitor.endRecording()
                monitor.stop()
            }
        }.frame(width: 0, height: 0))
    }

    private func saveRecording() {
        let panel = NSSavePanel()
        panel.allowedFileTypes = ["csv"]
        panel.nameFieldStringValue = "ReYogaSMC.csv"

        guard panel.runModal() == .OK, let file = panel.url else {
            return
        }

        exporting = true
        exportStatus = "Saving recording..."
        monitor.exportRecording(to: file) { result in
            exporting = false

            switch result {
            case .success:
                exportStatus = "Recording saved"
            case .failure(let error):
                exportStatus = error.localizedDescription
            }
        }
    }

    private func start() {
        monitor.start { [weak manager] in
            guard let manager = manager, !manager.isShuttingDown else {
                return ([], nil)
            }

            return (
                manager.monitoringReadings,
                manager.powerProfilesReady && PowerProfileID.standard.contains(manager.powerProfile) ? manager
                    .powerProfile : nil
            )
        }
    }

    private var cpu: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: manager.cpuBrand).font(.system(size: 12, weight: .medium)).fixedSize(
                horizontal: false,
                vertical: true
            )
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MetricFormat.percent(latest?.cpuPercent)).font(.system(
                        size: 24,
                        weight: .semibold,
                        design: .monospaced
                    ))
                    Text(localizedMessage("Total CPU usage")).font(.caption).foregroundColor(.secondary)
                }

                Spacer()
                Picker(localizedMessage("CPU graph"), selection: $logical) {
                    Text(localizedMessage("Overall")).tag(false)
                    Text(localizedMessage("Logical processors")).tag(true)
                }.labelsHidden().fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel(localizedMessage("CPU graph"))
            }

            if logical {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    ForEach(0 ..< (latest?.logicalCPUPercent.count ?? 0), id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(localizedMessage("CPU %@", String(index)))
                                Spacer(minLength: 0)
                                Text(MetricFormat.percent(latest?.logicalCPUPercent[index]))
                            }.font(.system(size: 11, design: .monospaced))
                            chart(
                                title: localizedMessage("CPU %@", String(index)),
                                ceiling: 100,
                                value: MetricFormat.percent(latest?.logicalCPUPercent[index])
                            ) { sample in
                                sample.logicalCPUPercent.indices.contains(index) ? sample.logicalCPUPercent[index] : nil
                            }.frame(height: 75)
                        }.padding(8).background(Color.primary.opacity(0.025)).cornerRadius(6)
                    }
                }
            } else {
                chart(title: "Total CPU usage", ceiling: 100, value: MetricFormat.percent(latest?.cpuPercent)) {
                    $0.cpuPercent
                }.frame(height: 160)
            }

            chartFooter()
            ControlSection(
                localizedMessage("Processor details"),
                help: "Nominal frequency and cache sizes are reported by macOS; nominal frequency is not the current CPU speed. Process count refreshes every five seconds."
            ) {
                detailGrid(processorFacts)
            }
        }
    }

    private var memory: some View {
        VStack(alignment: .leading, spacing: 12) {
            metricHeader("Memory used", value: MetricFormat.bytes(latest?.memory?.usedBytes))
            chart(
                title: "Memory used",
                ceiling: Double(latest?.memory?.physicalBytes ?? 1),
                value: MetricFormat.bytes(latest?.memory?.usedBytes),
                color: AppTheme.memory
            ) {
                $0.memory.map { Double($0.usedBytes) }
            }.frame(height: 160)
            chartFooter()
            ControlSection(
                localizedMessage("Memory details"),
                help: "Used memory is not memory pressure. macOS can reuse cached files when applications need memory."
            ) {
                detailGrid([
                    MonitoringFact(title: "Physical memory", value: MetricFormat.bytes(latest?.memory?.physicalBytes)),
                    MonitoringFact(
                        title: "Available memory",
                        value: MetricFormat.bytes(latest?.memory.map { $0.physicalBytes - min(
                            $0.usedBytes,
                            $0.physicalBytes
                        ) })
                    ),
                    MonitoringFact(title: "Wired memory", value: MetricFormat.bytes(latest?.memory?.wiredBytes)),
                    MonitoringFact(
                        title: "Compressed memory",
                        value: MetricFormat.bytes(latest?.memory?.compressedBytes)
                    ),
                    MonitoringFact(title: "Cached files", value: MetricFormat.bytes(latest?.memory?.cachedBytes)),
                    MonitoringFact(title: "Swap used", value: MetricFormat.bytes(latest?.memory?.swapBytes))
                ])
            }
        }
    }

    private var processorFacts: [MonitoringFact] {
        var facts = [
            MonitoringFact(
                title: "Physical cores",
                value: latest?.physicalCores.map(String.init) ?? loc(.commonUnavailable)
            ),
            MonitoringFact(
                title: "Logical processors",
                value: latest.map { String($0.logicalCPUPercent.count) } ?? loc(.commonUnavailable)
            ),
            MonitoringFact(title: "System uptime", value: uptime)
        ]

        if let count = latest?.processCount {
            facts.append(MonitoringFact(title: "Processes", value: String(count)))
        }

        if let packages = latest?.processorDetails.packages {
            facts.append(MonitoringFact(
                title: "Processor packages",
                value: String(packages)
            ))
        }

        if let hz = latest?.processorDetails.nominalFrequencyHz {
            facts.append(MonitoringFact(
                title: "Nominal frequency",
                value: String(format: "%.2f GHz", Double(hz) / 1_000_000_000)
            ))
        }

        if let bytes = latest?.processorDetails.l1DataCacheBytes {
            facts.append(MonitoringFact(
                title: "L1 data cache",
                value: MetricFormat.bytes(bytes)
            ))
        }

        if let bytes = latest?.processorDetails.l1InstructionCacheBytes {
            facts.append(MonitoringFact(
                title: "L1 instruction cache",
                value: MetricFormat.bytes(bytes)
            ))
        }

        if let bytes = latest?.processorDetails.l2CacheBytes {
            facts.append(MonitoringFact(
                title: "L2 cache",
                value: MetricFormat.bytes(bytes)
            ))
        }

        if let bytes = latest?.processorDetails.l3CacheBytes {
            facts.append(MonitoringFact(
                title: "L3 cache",
                value: MetricFormat.bytes(bytes)
            ))
        }

        return facts
    }

    private func detailGrid(_ facts: [MonitoringFact]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), alignment: .leading)], alignment: .leading, spacing: 12) {
            ForEach(facts, id: \.title) { fact in
                VStack(alignment: .leading, spacing: 4) {
                    Text(localizedMessage(fact.title)).font(.caption).foregroundColor(.secondary)
                    Text(verbatim: fact.value).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
            }
        }.padding(.vertical, 4)
    }

    private var graphics: some View {
        VStack(alignment: .leading, spacing: 12) {
            if latest?.graphics.isEmpty != false {
                Text(localizedMessage("The graphics driver does not publish GPU counters."))
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            ForEach(latest?.graphics ?? []) { gpu in
                ControlSection(
                    gpu.driver,
                    help: "GPU utilization and system memory are reported by the graphics driver. Missing values are unavailable; system memory is not dedicated video memory."
                ) {
                    metricHeader("GPU usage", value: MetricFormat.percent(gpu.utilizationPercent))
                    chart(
                        title: "GPU usage",
                        ceiling: 100,
                        value: MetricFormat.percent(gpu.utilizationPercent),
                        color: AppTheme.gpu
                    ) { sample in
                        sample.graphics.first { $0.id == gpu.id }?.utilizationPercent
                    }.frame(height: 140)
                    chartFooter()
                    ReportValueRow(localizedMessage("System memory in use"), MetricFormat.bytes(gpu.systemMemoryBytes))
                    ReportValueRow(localizedMessage("Driver"), gpu.driver)
                }
            }
        }
    }

    /// Main-thread display formatter reused for day/hour/minute/second uptime labels.
    private static let uptimeFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .abbreviated

        return formatter
    }()

    private var uptime: String {
        guard let seconds = latest?.id, seconds.isFinite, seconds >= 0 else {
            return loc(.commonUnavailable)
        }

        return Self.uptimeFormatter.string(from: seconds) ?? loc(.commonUnavailable)
    }

    private var availableDevices: [DeviceRate] {
        guard activeSection == "network" else {
            return latest?.disks ?? []
        }

        let devices = latest?.networks ?? []

        guard !showAllInterfaces else {
            return devices
        }

        return devices.filter { !$0.isVirtual || $0.id == device }
    }

    private var selectedDevice: DeviceRate? {
        if device.isEmpty {
            return availableDevices.first
        }

        if let live = availableDevices.first(where: { $0.id == device }) {
            return live
        }

        let historical = monitor.samples.reversed().lazy.compactMap { sample in
            (activeSection == "network" ? sample.networks : sample.disks).first { $0.id == device }
        }.first

        return historical.map { DeviceRate(
            id: $0.id,
            name: $0.name,
            receivedBytesPerSecond: nil,
            sentBytesPerSecond: nil,
            isVirtual: $0.isVirtual,
            details: DeviceDetails(
                bsdName: $0.details.bsdName,
                connectionType: $0
                    .details
                    .connectionType,
                capacityBytes: $0
                    .details
                    .capacityBytes
            )
        ) }
    }

    private var transfers: some View {
        VStack(alignment: .leading, spacing: 12) {
            if activeSection == "network" {
                Toggle(localizedMessage("Show virtual interfaces"), isOn: $showAllInterfaces).font(.caption)
            }

            if !availableDevices.isEmpty || !device.isEmpty {
                HStack(spacing: 5) {
                    Picker(
                        localizedMessage("Device"),
                        selection: Binding(
                            get: { device.isEmpty ? availableDevices.first?.id ?? "" : device },
                            set: { device = $0 }
                        )
                    ) {
                        if !device.isEmpty && !availableDevices.contains(where: { $0.id == device }) {
                            Text(localizedMessage("Selected device unavailable")).tag(device)
                        }

                        ForEach(availableDevices) { item in Text(verbatim: item.name).tag(item.id) }
                    }
                }
            }

            if let selected = selectedDevice {
                transfer(title: activeSection == "network" ? "Download" : "Read", device: selected, received: true)
                transfer(title: activeSection == "network" ? "Upload" : "Write", device: selected, received: false)
                ControlSection(localizedMessage(activeSection == "network" ? "Interface details" : "Storage details")) {
                    ReportValueRow(
                        localizedMessage("Device"),
                        selected.details.bsdName.isEmpty ? selected.name : selected.details.bsdName
                    )

                    if let type = selected.details.connectionType {
                        ReportValueRow(
                            localizedMessage("Connection type"),
                            localizedMessage(type)
                        )
                    }

                    if let capacity = selected.details.capacityBytes {
                        ReportValueRow(
                            localizedMessage("Device capacity"),
                            MetricFormat.bytes(capacity)
                        )
                    }

                    if let received = selected.details.receivedBytes {
                        ReportValueRow(
                            localizedMessage(activeSection == "network" ? "Total received" : "Total read"),
                            MetricFormat.bytes(received)
                        )
                    }

                    if let sent = selected.details.sentBytes {
                        ReportValueRow(
                            localizedMessage(activeSection == "network" ? "Total sent" : "Total written"),
                            MetricFormat.bytes(sent)
                        )
                    }

                    ForEach(selected.details.addresses, id: \.self) { address in
                        ReportValueRow(address.contains(":") ? "IPv6" : "IPv4", address)
                    }
                }
            } else {
                Text(localizedMessage(
                    activeSection == "network" ? "No active network counters available." :
                        "No storage activity counters published by the driver."
                ))
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if activeSection == "storage", let volumes = latest?.volumes, !volumes.isEmpty {
                ControlSection(
                    localizedMessage("Volume capacity"),
                    help: "APFS volumes can share space. Capacities are not added together."
                ) {
                    ForEach(volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: volume.name).font(.system(size: 12, weight: .medium))
                            Text(localizedMessage(
                                "%@ available of %@",
                                MetricFormat.bytes(volume.availableBytes),
                                MetricFormat.bytes(volume.totalBytes)
                            ))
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
            chart(
                title: title,
                ceiling: ceiling,
                value: MetricFormat.rate(value),
                color: received ? incomingColor : AppTheme.gpu
            ) {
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
                    Picker(
                        localizedMessage("Sensor"),
                        selection: Binding(
                            get: { sensor.isEmpty ? readings.first?.id ?? "" : sensor },
                            set: { sensor = $0 }
                        )
                    ) {
                        if !sensor
                            .isEmpty && selected ==
                            nil {
                            Text(localizedMessage("Selected sensor unavailable")).tag(sensor)
                        }

                        ForEach(readings) { reading in Text(localizedMessage(reading.name)).tag(reading.id) }
                    }
                }
            }

            if let selected = selected {
                metricHeader(selected.name, value: MetricFormat.sensor(selected))
                let values = monitor.samples
                    .compactMap {
                        $0.thermal
                            .first {
                                $0.id == selected.id && $0.source == selected.source && $0.generation == selected
                                    .generation
                            }?
                            .value
                    }

                let ceiling = selected.unit == "RPM" ? max(1000, ceil((values.max() ?? 0) / 1000) * 1000) : max(
                    100,
                    ceil((values.max() ?? 0) / 10) * 10
                )
                chart(
                    title: selected.name,
                    ceiling: ceiling,
                    value: MetricFormat.sensor(selected),
                    color: AppTheme.sensorColor(id: selected.id, unit: selected.unit)
                ) { sample in
                    sample.thermal
                        .first {
                            $0.id == selected.id && $0.source == selected.source && $0.generation == selected
                                .generation
                        }?
                        .value
                }.frame(height: 140)
                Text(localizedMessage(selected.source)).font(.caption).foregroundColor(.secondary)

                if let low = values.min(), let high = values.max() {
                    HStack {
                        Text(localizedMessage(
                            "Minimum: %@",
                            MetricFormat.sensor(ThermalReading(
                                id: selected.id,
                                name: selected.name,
                                source: selected.source,
                                value: low,
                                unit: selected.unit
                            ))
                        ))
                        Spacer()
                        Text(localizedMessage(
                            "Maximum: %@",
                            MetricFormat.sensor(ThermalReading(
                                id: selected.id,
                                name: selected.name,
                                source: selected.source,
                                value: high,
                                unit: selected.unit
                            ))
                        ))
                    }.font(.caption).foregroundColor(.secondary)
                }

                if selected.id != "cpu", selected.id != "gpu", selected.unit != "RPM" {
                    Toggle(
                        localizedMessage("Show on Overview"),
                        isOn: Binding(get: { isPinned(selected.id) }, set: { pin(selected.id, enabled: $0) })
                    )
                    .font(.system(size: 12))
                }

                if let profile = latest?.profile {
                    Text(localizedMessage(
                        "Observed power profile: %@",
                        localizedMessage(controlValueLabel("SmartFanMode", target: profile))
                    ))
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
                            Text(localizedMessage(
                                "%@ seconds ago: %@",
                                String(Int(max(0, (latest?.id ?? sample.id) - sample.id))),
                                localizedMessage(controlValueLabel("SmartFanMode", target: sample.profile ?? 0))
                            ))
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
                  current.id - previous.id <= 3 else {
                return nil
            }

            return current
        }
    }

    private func isPinned(_ id: String) -> Bool {
        pinned == "*" ? TelemetryLayout.defaultOptionalSensors((latest?.thermal ?? []).map { $0.id })
            .contains(id) : pinned.split(separator: ",").contains(Substring(id))
    }

    private func pin(_ id: String, enabled: Bool) {
        var keys = pinned == "*" ? TelemetryLayout
            .defaultOptionalSensors((latest?.thermal ?? []).map { $0.id }) :
            Set(pinned.split(separator: ",").map(String.init))

        if enabled {
            keys.insert(id)
        } else {
            keys.remove(id)
        }

        pinned = keys.sorted().joined(separator: ",")
    }

    private func metricHeader(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(localizedMessage(title)).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            Text(value).font(.system(size: 18, weight: .semibold, design: .monospaced))
        }
    }

    private func chart(
        title: String,
        ceiling: Double,
        value: String,
        color: Color = AppTheme.cpu,
        reading: (SystemSample) -> Double?
    ) -> some View {
        MetricHistoryChart(
            points: monitor.samples.map { .init(time: $0.id, value: reading($0), segment: $0.continuity) },
            ceiling: ceiling,
            title: title,
            value: value,
            color: color,
            events: profileChanges.map { (
                time: $0.id,
                label: localizedMessage(
                    "Observed power profile: %@",
                    localizedMessage(controlValueLabel("SmartFanMode", target: $0.profile ?? 0))
                )
            ) }
        )
    }

    private func chartFooter() -> some View {
        HStack {
            Text(localizedMessage("60 seconds ago"))
            Spacer()
            Text(localizedMessage("Now"))
        }.font(.system(size: 10)).foregroundColor(.secondary)
    }
}

private struct MonitoringTabs: NSViewRepresentable {
    let items: [String]
    let labels: [String]
    @Binding var selection: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FullWidthSegmentsContainer {
        let control = FullWidthSegments(
            labels: labels,
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.select(_:))
        )
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setAccessibilityLabel(localizedMessage("Performance category"))

        return FullWidthSegmentsContainer(control: control)
    }

    func updateNSView(_ container: FullWidthSegmentsContainer, context: Context) {
        context.coordinator.parent = self
        let control = container.control

        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
        }

        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
        }

        control.selectedSegment = items.firstIndex(of: selection) ?? 0
        container.needsLayout = true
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

    final class Coordinator: NSObject {
        var parent: MonitoringTabs
        init(_ parent: MonitoringTabs) {
            self.parent = parent
        }

        @objc func select(_ control: NSSegmentedControl) {
            guard parent.items.indices.contains(control.selectedSegment) else {
                return
            }

            parent.selection = parent.items[control.selectedSegment]
        }
    }
}

private final class FullWidthSegmentsContainer: NSView {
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

private final class FullWidthSegments: NSSegmentedControl {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
    }
}

private struct MonitoringFact {
    let title: String
    let value: String
}

private struct SamplingWindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> SamplingWindowView {
        SamplingWindowView(changed: changed)
    }

    func updateNSView(_ view: SamplingWindowView, context: Context) {
        view.changed = changed
    }
}

private final class SamplingWindowView: NSView {
    var changed: (Bool) -> Void
    private var observers: [NSObjectProtocol] = []
    private var visibility: NSKeyValueObservation?
    private var visible: Bool?
    init(changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default

        for observer in observers {
            center.removeObserver(observer)
        }

        observers.removeAll()
        visibility = nil

        if let window = window {
            visibility = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateVisibility() }
            }

            for name in [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification
            ] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    DispatchQueue.main
                        .async { self?.updateVisibility(closing: note.name == NSWindow.willCloseNotification) }
                })
            }
        }

        updateVisibility()
    }

    private func updateVisibility(closing: Bool = false) {
        let next = !closing && window?.isVisible == true && window?.isMiniaturized == false

        guard next != visible else {
            return
        }

        visible = next
        // Moving a hosting view can occur during a SwiftUI update pass.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.visible == next else {
                return
            }

            self.changed(next)
        }
    }

    deinit { for observer in observers {
        NotificationCenter.default.removeObserver(observer)
    } }
}
