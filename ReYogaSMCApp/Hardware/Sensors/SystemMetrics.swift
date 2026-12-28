// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import CoreFoundation

struct CPUTicks: Equatable {
    let user: UInt32
    let system: UInt32
    let nice: UInt32
    let idle: UInt32

    func difference(from previous: CPUTicks) -> (busy: UInt64, total: UInt64)? {
        let current = [user, system, nice, idle]
        let before = [previous.user, previous.system, previous.nice, previous.idle]
        var values: [UInt64] = []

        for (value, old) in zip(current, before) {
            // A counter may wrap; an ordinary reset requires a new baseline.
            guard value >= old || (old > 0xf0000000 && value < 0x10000000) else {
                return nil
            }

            values.append(UInt64(value &- old))
        }

        let busy = values[0] + values[1] + values[2]
        let total = busy + values[3]

        return total > 0 ? (busy, total) : nil
    }
}

struct MemoryMetrics: Equatable {
    let physicalBytes: UInt64
    let usedBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let swapBytes: UInt64?

    static func make(
        physical: UInt64,
        pageSize: UInt64,
        active: UInt64,
        inactive: UInt64,
        speculative: UInt64,
        wired: UInt64,
        compressed: UInt64,
        purgeable: UInt64,
        external: UInt64,
        swap: UInt64?
    ) -> MemoryMetrics? {
        guard physical > 0, pageSize > 0 else {
            return nil
        }

        func bytes(_ pages: UInt64) -> UInt64? {
            let result = pages.multipliedReportingOverflow(by: pageSize)

            return result.overflow ? nil : result.partialValue
        }

        guard let activeBytes = bytes(active), let inactiveBytes = bytes(inactive),
              let speculativeBytes = bytes(speculative), let wiredBytes = bytes(wired),
              let compressedBytes = bytes(compressed), let purgeableBytes = bytes(purgeable),
              let externalBytes = bytes(external) else {
            return nil
        }

        var resident: UInt64 = 0

        for value in [activeBytes, inactiveBytes, speculativeBytes, wiredBytes, compressedBytes] {
            let result = resident.addingReportingOverflow(value)

            guard !result.overflow else {
                return nil
            }

            resident = result.partialValue
        }

        let cache = purgeableBytes.addingReportingOverflow(externalBytes)

        guard !cache.overflow, resident >= cache.partialValue,
              resident - cache.partialValue <= physical else {
            return nil
        }

        return MemoryMetrics(
            physicalBytes: physical,
            usedBytes: resident - cache.partialValue,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cache.partialValue,
            swapBytes: swap
        )
    }
}

struct GraphicsMetrics: Equatable, Identifiable {
    let id: String
    let driver: String
    let utilizationPercent: Double?
    let systemMemoryBytes: UInt64?

    static func make(id: String, driver: String, statistics: [String: Any]) -> GraphicsMetrics? {
        func number(_ key: String) -> NSNumber? {
            guard let number = statistics[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue >= 0 else {
                return nil
            }

            return number
        }

        let raw = number("Device Utilization %") ?? number("GPU Activity(%)")
        let utilization = raw.flatMap { $0.doubleValue <= 100 ? $0.doubleValue : nil }
        let memory = number("In use system memory").flatMap { UInt64($0.stringValue) }

        guard utilization != nil || memory != nil else {
            return nil
        }

        return GraphicsMetrics(id: id, driver: driver, utilizationPercent: utilization, systemMemoryBytes: memory)
    }
}

struct ProcessorDetails: Equatable {
    var nominalFrequencyHz: UInt64? = nil
    var packages: Int? = nil
    var l1DataCacheBytes: UInt64? = nil
    var l1InstructionCacheBytes: UInt64? = nil
    var l2CacheBytes: UInt64? = nil
    var l3CacheBytes: UInt64? = nil
}

struct DeviceDetails: Equatable {
    var bsdName: String = ""
    var connectionType: String? = nil
    var addresses: [String] = []
    var capacityBytes: UInt64? = nil
    var receivedBytes: UInt64? = nil
    var sentBytes: UInt64? = nil
}

struct DeviceCounters: Equatable, Identifiable {
    let id: String
    let name: String
    let received: UInt64
    let sent: UInt64
    var isVirtual = false
    var details: DeviceDetails = DeviceDetails()
}

struct DeviceRate: Equatable, Identifiable {
    let id: String
    let name: String
    let receivedBytesPerSecond: Double?
    let sentBytesPerSecond: Double?
    var isVirtual = false
    var details: DeviceDetails = DeviceDetails()
}

struct VolumeCapacity: Equatable, Identifiable {
    let id: String
    let name: String
    let totalBytes: UInt64
    let availableBytes: UInt64
}

struct SystemCounters {
    let uptime: TimeInterval
    let cpu: [CPUTicks]?
    let memory: MemoryMetrics?
    let networks: [DeviceCounters]
    let disks: [DeviceCounters]
    let volumes: [VolumeCapacity]
    let errors: [String]
    var physicalCores: Int? = nil
    var overallCPU: CPUTicks? = nil
    var processorDetails: ProcessorDetails = ProcessorDetails()
    var processCount: Int? = nil
    var graphics: [GraphicsMetrics] = []
}

struct ThermalReading: Equatable, Identifiable {
    let id: String
    let name: String
    let source: String
    let value: Double
    let unit: String
    var generation: UInt64 = 0
    var sampledAt: TimeInterval? = nil
}

/// Temperatures as pages show them. Hot-spot sensors such as AMD Tctl move by fractions of a degree
/// several times a second, which reads as an unstable number. A fall or a small rise moves the shown
/// value by `sampleWeight` of the way to each sample, so at the 500 ms refresh it settles within about
/// 2 s; a rise of `immediateRiseCelsius` or more is shown at once. Display only: fan control, curves,
/// history and diagnostics use the raw readings.
struct TemperatureSmoothing {
    static let sampleWeight = 0.5
    static let immediateRiseCelsius = 2.0
    static let unit = "°C"
    private(set) var shownCelsius: [String: Double] = [:]

    /// Takes the next sample of every temperature; a sensor missing from it is forgotten, so it
    /// starts from its raw value when it returns.
    mutating func update(_ readings: [ThermalReading]) {
        var next: [String: Double] = [:]

        for reading in readings where reading.unit == Self.unit && reading.value.isFinite {
            next[reading.id] = Self.smoothed(previous: shownCelsius[reading.id], sample: reading.value)
        }

        shownCelsius = next
    }

    static func smoothed(previous: Double?, sample: Double) -> Double {
        guard let previous = previous, sample - previous < immediateRiseCelsius else {
            return sample
        }

        return previous + (sample - previous) * sampleWeight
    }

    /// The readings with each temperature replaced by its shown value; others pass through.
    func applied(to readings: [ThermalReading]) -> [ThermalReading] {
        readings.map { reading in
            guard let shown = shownCelsius[reading.id], reading.unit == Self.unit else {
                return reading
            }

            return ThermalReading(
                id: reading.id,
                name: reading.name,
                source: reading.source,
                value: shown,
                unit: reading.unit,
                generation: reading.generation,
                sampledAt: reading.sampledAt
            )
        }
    }
}

struct SystemSample: Identifiable {
    let id: TimeInterval
    let cpuPercent: Double?
    let logicalCPUPercent: [Double?]
    let memory: MemoryMetrics?
    let networks: [DeviceRate]
    let disks: [DeviceRate]
    let volumes: [VolumeCapacity]
    let thermal: [ThermalReading]
    let profile: Int?
    let errors: [String]
    let physicalCores: Int?
    let continuity: UInt64
    var processorDetails: ProcessorDetails = ProcessorDetails()
    var processCount: Int? = nil
    var graphics: [GraphicsMetrics] = []
}

struct SystemMetricsHistory {
    /// Retain a 60-second chart window with at most 61 points, including both ends at the normal 1 Hz cadence.
    static let duration: TimeInterval = 60
    static let maximumSamples = 61
    private(set) var samples: [SystemSample] = []
    private var previous: SystemCounters?
    private var continuity: UInt64 = 0

    mutating func resetBaseline() {
        previous = nil
        continuity &+= 1
    }

    mutating func append(_ counters: SystemCounters, thermal: [ThermalReading], profile: Int?) {
        guard counters.uptime.isFinite, samples.last.map({ counters.uptime > $0.id }) ?? true else {
            return
        }

        let elapsed = previous.map { counters.uptime - $0.uptime } ?? 0
        let continuous = elapsed > 0 && elapsed <= 3
        var logical: [Double?] = []

        if let cpu = counters.cpu {
            logical = [Double?](repeating: nil, count: cpu.count)

            if continuous, let before = previous?.cpu, before.count == cpu.count, !cpu.isEmpty {
                for index in cpu.indices {
                    guard let delta = cpu[index].difference(from: before[index]) else {
                        continue
                    }

                    logical[index] = Double(delta.busy) * 100 / Double(delta.total)
                }
            }
        }

        let overall: Double?

        if continuous, let current = counters.overallCPU, let before = previous?.overallCPU,
           let delta = current.difference(from: before) {
            overall = Double(delta.busy) * 100 / Double(delta.total)
        } else {
            overall = nil
        }

        func rates(_ devices: [DeviceCounters], before: [DeviceCounters]) -> [DeviceRate] {
            devices.map { device in
                let old = continuous ? before.first { $0.id == device.id } : nil

                guard let old = old, device.received >= old.received, device.sent >= old.sent else {
                    return DeviceRate(
                        id: device.id,
                        name: device.name,
                        receivedBytesPerSecond: nil,
                        sentBytesPerSecond: nil,
                        isVirtual: device.isVirtual,
                        details: device.details
                    )
                }

                return DeviceRate(
                    id: device.id,
                    name: device.name,
                    receivedBytesPerSecond: Double(device.received - old.received) / elapsed,
                    sentBytesPerSecond: Double(device.sent - old.sent) / elapsed,
                    isVirtual: device.isVirtual,
                    details: device.details
                )
            }
        }

        let sample = SystemSample(
            id: counters.uptime,
            cpuPercent: overall,
            logicalCPUPercent: logical,
            memory: counters.memory,
            networks: rates(counters.networks, before: previous?.networks ?? []),
            disks: rates(counters.disks, before: previous?.disks ?? []),
            volumes: counters.volumes,
            thermal: thermal.filter { reading in
                let maximumAge: TimeInterval = reading.id.hasPrefix("storage:") ? 31 : reading.id
                    .hasPrefix("smc:") ? 6 : 3

                return reading.value.isFinite && reading
                    .value >= 0 &&
                    (reading.sampledAt.map { time in
                        counters.uptime >= time && counters.uptime - time <= maximumAge
                    } ?? true)
            },
            profile: profile,
            errors: counters.errors,
            physicalCores: counters.physicalCores,
            continuity: continuity,
            processorDetails: counters.processorDetails,
            processCount: counters.processCount,
            graphics: counters.graphics
        )
        samples.append(sample)
        samples.removeAll { counters.uptime - $0.id > Self.duration }

        if samples.count > Self.maximumSamples {
            samples.removeFirst(samples.count - Self.maximumSamples)
        }

        previous = counters
    }
}
