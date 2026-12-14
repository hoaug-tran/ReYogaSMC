import Foundation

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
            guard value >= old || (old > 0xf0000000 && value < 0x10000000) else { return nil }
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

    static func make(physical: UInt64, pageSize: UInt64, active: UInt64, inactive: UInt64,
                     speculative: UInt64, wired: UInt64, compressed: UInt64,
                     purgeable: UInt64, external: UInt64, swap: UInt64?) -> MemoryMetrics? {
        guard physical > 0, pageSize > 0 else { return nil }
        func bytes(_ pages: UInt64) -> UInt64? {
            let result = pages.multipliedReportingOverflow(by: pageSize)
            return result.overflow ? nil : result.partialValue
        }
        guard let activeBytes = bytes(active), let inactiveBytes = bytes(inactive),
              let speculativeBytes = bytes(speculative), let wiredBytes = bytes(wired),
              let compressedBytes = bytes(compressed), let purgeableBytes = bytes(purgeable),
              let externalBytes = bytes(external) else { return nil }
        var resident: UInt64 = 0
        for value in [activeBytes, inactiveBytes, speculativeBytes, wiredBytes, compressedBytes] {
            let result = resident.addingReportingOverflow(value)
            guard !result.overflow else { return nil }
            resident = result.partialValue
        }
        let cache = purgeableBytes.addingReportingOverflow(externalBytes)
        guard !cache.overflow, resident >= cache.partialValue,
              resident - cache.partialValue <= physical else { return nil }
        return MemoryMetrics(physicalBytes: physical, usedBytes: resident - cache.partialValue,
                             wiredBytes: wiredBytes, compressedBytes: compressedBytes,
                             cachedBytes: cache.partialValue, swapBytes: swap)
    }
}

struct DeviceCounters: Equatable, Identifiable {
    let id: String
    let name: String
    let received: UInt64
    let sent: UInt64
}

struct DeviceRate: Equatable, Identifiable {
    let id: String
    let name: String
    let receivedBytesPerSecond: Double?
    let sentBytesPerSecond: Double?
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
}

struct SystemMetricsHistory {
    static let duration: TimeInterval = 60
    static let maximumSamples = 61
    private(set) var samples: [SystemSample] = []
    private var previous: SystemCounters?
    private var continuity: UInt64 = 0

    mutating func resetBaseline() { previous = nil; continuity &+= 1 }

    mutating func append(_ counters: SystemCounters, thermal: [ThermalReading], profile: Int?) {
        guard counters.uptime.isFinite, samples.last.map({ counters.uptime > $0.id }) ?? true else { return }
        let elapsed = previous.map { counters.uptime - $0.uptime } ?? 0
        let continuous = elapsed > 0 && elapsed <= 3
        var logical: [Double?] = []
        var totalBusy: UInt64 = 0, totalTicks: UInt64 = 0
        if let cpu = counters.cpu {
            logical = [Double?](repeating: nil, count: cpu.count)
            if continuous, let before = previous?.cpu, before.count == cpu.count, !cpu.isEmpty {
                var allValid = true
                for index in cpu.indices {
                    guard let delta = cpu[index].difference(from: before[index]) else { allValid = false; continue }
                    logical[index] = Double(delta.busy) * 100 / Double(delta.total)
                    totalBusy += delta.busy; totalTicks += delta.total
                }
                if !allValid { totalTicks = 0 }
            }
        }
        func rates(_ devices: [DeviceCounters], before: [DeviceCounters]) -> [DeviceRate] {
            devices.map { device in
                let old = continuous ? before.first { $0.id == device.id } : nil
                guard let old = old, device.received >= old.received, device.sent >= old.sent else {
                    return DeviceRate(id: device.id, name: device.name, receivedBytesPerSecond: nil, sentBytesPerSecond: nil)
                }
                return DeviceRate(id: device.id, name: device.name,
                    receivedBytesPerSecond: Double(device.received - old.received) / elapsed,
                    sentBytesPerSecond: Double(device.sent - old.sent) / elapsed)
            }
        }
        let sample = SystemSample(id: counters.uptime,
            cpuPercent: totalTicks > 0 ? Double(totalBusy) * 100 / Double(totalTicks) : nil,
            logicalCPUPercent: logical, memory: counters.memory,
            networks: rates(counters.networks, before: previous?.networks ?? []),
            disks: rates(counters.disks, before: previous?.disks ?? []), volumes: counters.volumes,
            thermal: thermal.filter { reading in
                let maximumAge: TimeInterval = reading.id.hasPrefix("storage:") ? 31 : reading.id.hasPrefix("smc:") ? 6 : 3
                return reading.value.isFinite && reading.value >= 0 && (reading.sampledAt.map { time in counters.uptime >= time && counters.uptime - time <= maximumAge } ?? true)
            }, profile: profile, errors: counters.errors,
            physicalCores: counters.physicalCores, continuity: continuity)
        samples.append(sample)
        samples.removeAll { counters.uptime - $0.id > Self.duration }
        if samples.count > Self.maximumSamples { samples.removeFirst(samples.count - Self.maximumSamples) }
        previous = counters
    }
}
