import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

func counters(_ time: Double, _ cpu: [CPUTicks]?, received: UInt64 = 0, sent: UInt64 = 0, identity: String = "link") -> SystemCounters {
    var result = SystemCounters(uptime: time, cpu: cpu, memory: nil,
        networks: [DeviceCounters(id: identity, name: "en0", received: received, sent: sent)],
        disks: [], volumes: [], errors: [])
    result.overallCPU = cpu.map { values in
        CPUTicks(user: values.reduce(0) { $0 &+ $1.user }, system: values.reduce(0) { $0 &+ $1.system },
                 nice: values.reduce(0) { $0 &+ $1.nice }, idle: values.reduce(0) { $0 &+ $1.idle })
    }
    return result
}

let zero = CPUTicks(user: 0, system: 0, nice: 0, idle: 0)
let busy = CPUTicks(user: 20, system: 20, nice: 10, idle: 50)
require(busy.difference(from: zero)?.busy == 50, "User, system and nice must all count as busy")
require(busy.difference(from: zero)?.total == 100, "CPU denominator lost idle")
require(zero.difference(from: zero) == nil, "Zero delta fabricated idle")
require(zero.difference(from: busy) == nil, "Reset accepted as wrap")
let wrap = CPUTicks(user: 3, system: 0, nice: 0, idle: 10)
require(wrap.difference(from: CPUTicks(user: UInt32.max - 2, system: 0, nice: 0, idle: 8))?.busy == 6, "32-bit wrap lost ticks")

var history = SystemMetricsHistory()
history.append(counters(1, [zero, zero]), thermal: [], profile: 2)
require(history.samples.last?.cpuPercent == nil, "First sample fabricated CPU usage")
history.append(counters(2, [busy, CPUTicks(user: 0, system: 0, nice: 0, idle: 300)], received: 5_000_000_000, sent: 200), thermal: [], profile: 3)
require(history.samples.last?.cpuPercent == 12.5, "Overall must weight deltas, not sum percentages")
require(history.samples.last?.logicalCPUPercent == [50, 0], "Logical processor usage changed")
require(history.samples.last?.networks.first?.receivedBytesPerSecond == 5_000_000_000, "64-bit rate truncated")
history.append(counters(3, [busy], received: 1, sent: 1), thermal: [], profile: nil)
require(history.samples.last?.cpuPercent == nil, "Topology changed without a fresh baseline")
require(history.samples.last?.networks.first?.receivedBytesPerSecond == nil, "Counter reset produced a spike")
history.append(counters(4, [busy], received: 2, sent: 2, identity: "replacement"), thermal: [], profile: nil)
require(history.samples.last?.networks.first?.receivedBytesPerSecond == nil, "Reused name inherited another device baseline")
history.append(counters(20, [busy], received: 500), thermal: [], profile: nil)
require(history.samples.last?.cpuPercent == nil, "Sleep gap became a continuous sample")
history.resetBaseline()
let continuity = history.samples.last?.continuity
history.append(counters(21, [busy], received: 600), thermal: [], profile: nil)
require(history.samples.last?.networks.first?.receivedBytesPerSecond == nil, "Restart retained rate baseline")
require(history.samples.last?.continuity != continuity, "A short pause did not break chart continuity")
let count = history.samples.count
history.append(counters(21, [busy]), thermal: [], profile: nil)
history.append(counters(.nan, [busy]), thermal: [], profile: nil)
require(history.samples.count == count, "Invalid or duplicate uptime entered history")
for second in 22...150 { history.append(counters(Double(second), nil), thermal: [], profile: nil) }
require(history.samples.count == 61 && history.samples.first?.id == 90, "History is unbounded or has the wrong duration")
require(history.samples.last?.logicalCPUPercent.isEmpty == true, "Failed read reused stale CPU counters")

let memory = MemoryMetrics.make(physical: 100_000, pageSize: 100, active: 100, inactive: 100,
    speculative: 10, wired: 30, compressed: 20, purgeable: 5, external: 40, swap: 3_000)
require(memory?.usedBytes == 21_500 && memory?.cachedBytes == 4_500, "Memory accounting double-counted cache")
require(memory?.compressedBytes == 2_000 && memory?.swapBytes == 3_000, "Memory units changed")
require(MemoryMetrics.make(physical: 1, pageSize: 0, active: 0, inactive: 0, speculative: 0, wired: 0, compressed: 0, purgeable: 0, external: 0, swap: nil) == nil, "Zero page size accepted")
require(MemoryMetrics.make(physical: .max, pageSize: 2, active: .max, inactive: 0, speculative: 0, wired: 0, compressed: 0, purgeable: 0, external: 0, swap: nil) == nil, "Page multiplication overflow accepted")
require(MemoryMetrics.make(physical: .max, pageSize: 1, active: .max, inactive: 1, speculative: 0, wired: 0, compressed: 0, purgeable: 0, external: 0, swap: nil) == nil, "Page addition overflow accepted")
require(MemoryMetrics.make(physical: 100, pageSize: 1, active: 1, inactive: 0, speculative: 0, wired: 0, compressed: 0, purgeable: 2, external: 0, swap: nil) == nil, "Inconsistent counters underflowed")
print("PASS CPU deltas, topology, reset, 64-bit rates, lifecycle gaps, bounded history and memory arithmetic")
