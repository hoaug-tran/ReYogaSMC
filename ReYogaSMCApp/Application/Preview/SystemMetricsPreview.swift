#if DEBUG
import Foundation

enum SystemMetricsPreview {
    static func samples() -> [SystemSample] {
        var history = SystemMetricsHistory()
        var ticks = [UInt32](repeating: 0, count: 16)
        for second in 0...60 {
            let cpu = ticks.indices.map { index -> CPUTicks in
                let busy = UInt32(15 + (second * (index + 3)) % 70)
                ticks[index] += busy
                return CPUTicks(user: ticks[index], system: 0, nice: 0, idle: UInt32(second + 1) * 100 - ticks[index])
            }
            let memory = MemoryMetrics(physicalBytes: 16 * 1024 * 1024 * 1024,
                usedBytes: UInt64(7 * 1024 + second * 8) * 1024 * 1024,
                wiredBytes: 2 * 1024 * 1024 * 1024, compressedBytes: 512 * 1024 * 1024,
                cachedBytes: 3 * 1024 * 1024 * 1024, swapBytes: 0)
            var counters = SystemCounters(uptime: Double(second), cpu: cpu, memory: memory,
                networks: [DeviceCounters(id: "preview-network", name: "en0", received: UInt64(second * second) * 10000, sent: UInt64(second) * 30000)],
                disks: [DeviceCounters(id: "preview-disk", name: "disk0", received: UInt64(second) * 2000000, sent: UInt64(second) * 600000)],
                volumes: [VolumeCapacity(id: "preview-volume", name: "Macintosh HD", totalBytes: 512 * 1024 * 1024 * 1024, availableBytes: 190 * 1024 * 1024 * 1024)], errors: [])
            counters.physicalCores = 8
            counters.overallCPU = CPUTicks(user: cpu.reduce(0) { $0 &+ $1.user }, system: 0, nice: 0,
                idle: cpu.reduce(0) { $0 &+ $1.idle })
            history.append(counters, thermal: [
                ThermalReading(id: "cpu", name: "CPU", source: "SMC / TC0P", value: 50 + Double(second % 16), unit: "°C"),
                ThermalReading(id: "fan:0", name: "Fan 1", source: "ThinkVPC", value: 2400 + Double(second * 10), unit: "RPM"),
                ThermalReading(id: "smc:TM0P", name: "Memory proximity", source: "SMC / TM0P", value: 42 + Double(second % 5), unit: "°C"),
                ThermalReading(id: "smc:TH0a", name: "Storage sensor A", source: "SMC / TH0a", value: 39 + Double(second % 4), unit: "°C")
            ], profile: second < 30 ? 2 : 3)
        }
        return history.samples
    }
}
#endif
