// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Combine
import AppKit

// Main owns window and power lifecycle; the queue owns readers and counter history.
/// Publishes bounded monitoring history and optional CSV recording.
/// Call lifecycle methods on main; its serial queue owns readers and counter baselines.
final class SystemMonitor: ObservableObject {
    /// Sampling times are seconds: 1 Hz updates, 100 ms timer tolerance and a 200 ms initial baseline pair.
    /// These govern monitoring history, not the independent fan-safety poller.
    private enum Sampling {
        static let interval: TimeInterval = 1
        static let timerTolerance: TimeInterval = 0.1
        static let baselineInterval: TimeInterval = 0.2
    }

    @Published private(set) var samples: [SystemSample] = []
    @Published private(set) var running = false
    @Published private(set) var recording = false
    @Published private(set) var recordedSamples = 0
    @Published private(set) var warmingUp = false
    @Published private(set) var enabled: Bool
    private let defaults: UserDefaults
    private var recorded: [SystemSample] = []
    private let queue = DispatchQueue(label: "org.reyogasmc.system-metrics", qos: .utility)
    private let reader = SystemMetricsReader()
    private var history = SystemMetricsHistory()
    private var timer: Timer?
    private var generation: UInt64 = 0
    private var inFlight = false
    private var capture: (() -> (thermal: [ThermalReading], profile: Int?))?
    private var observers: [NSObjectProtocol] = []
    private var suspended = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "SystemMonitoringEnabled") as? Bool ?? true
        let center = NSWorkspace.shared.notificationCenter
        observers
            .append(
                center
                    .addObserver(
                        forName: NSWorkspace.willSleepNotification,
                        object: nil,
                        queue: .main
                    ) { [weak self] _ in
                        self?.suspended = true
                        self?.endRecording()
                        self?.invalidate()
                    }
            )
        observers
            .append(
                center
                    .addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                        guard let self = self else {
                            return
                        }

                        self.suspended = false

                        if let capture = self.capture {
                            self.start(capture: capture)
                        }
                    }
            )
    }

    #if DEBUG
        private(set) var previewPaused = false
        private var previewConfigured = false
        func loadPreview(state: String) {
            guard ReYogaConstants.isRendering else {
                return
            }

            previewConfigured = true
            samples = state == "empty" ? [] : SystemMetricsPreview.samples()

            if state == "gpu-unavailable" {
                for index in samples.indices {
                    samples[index].graphics = []
                }
            }

            previewPaused = state == "paused"
            running = state != "off" && state != "paused"
            recording = state == "recording"
            recorded = Array(samples.suffix(12))
            recordedSamples = recorded.count
            enabled = state != "off"
        }
    #endif

    func start(capture: @escaping () -> (thermal: [ThermalReading], profile: Int?)) {
        guard enabled else {
            return
        }

        if running {
            self.capture = capture

            return
        }

        stop()
        self.capture = capture

        guard !suspended else {
            return
        }
        #if DEBUG
            if ReYogaConstants.isRendering {
                if !previewConfigured {
                    samples = SystemMetricsPreview.samples()
                }

                return
            }
        #endif
        running = true
        warmingUp = true
        let timer = Timer(timeInterval: Sampling.interval, repeats: true) { [weak self] _ in self?.sample() }
        timer.tolerance = Sampling.timerTolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }

    func stop() {
        capture = nil
        invalidate()
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else {
            return
        }

        self.enabled = enabled
        defaults.set(enabled, forKey: "SystemMonitoringEnabled")

        if !enabled {
            endRecording()
            stop()
        }
    }

    func beginRecording() {
        guard enabled, running, !recording else {
            return
        }

        recorded.removeAll(keepingCapacity: true)
        recordedSamples = 0
        recording = true
    }

    func endRecording() {
        recording = false
    }

    func exportRecording(to file: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        recording = false
        let samples = recorded
        queue.async {
            let result = Result<URL, Error> {
                try SystemMetricsCSV.data(samples).write(to: file, options: .atomic)

                return file
            }

            DispatchQueue.main.async { completion(result) }
        }
    }

    private func invalidate() {
        timer?.invalidate()
        timer = nil
        generation &+= 1
        inFlight = false
        running = false
        warmingUp = false
        queue.async { [self] in reader.reset()
            history.resetBaseline()
        }
    }

    private func sample() {
        guard running, !inFlight, let context = capture?() else {
            return
        }

        inFlight = true
        let generation = generation
        let warmup = warmingUp
        queue.async { [self] in
            history.append(reader.read(), thermal: context.thermal, profile: context.profile)

            if warmup {
                Thread.sleep(forTimeInterval: Sampling.baselineInterval)
                history.append(reader.read(), thermal: context.thermal, profile: context.profile)
            }

            let samples = history.samples
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.running, generation == self.generation else {
                    return
                }

                self.inFlight = false
                self.warmingUp = false
                self.samples = samples

                if self.recording, let latest = samples.last {
                    self.recorded.append(latest)
                    self.recordedSamples = self.recorded.count

                    if self.recordedSamples >= SystemMetricsCSV.maximumSamples {
                        self.recording = false
                    }
                }
            }
        }
    }

    deinit {
        timer?.invalidate()

        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
