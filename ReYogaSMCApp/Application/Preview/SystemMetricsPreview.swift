// SPDX-License-Identifier: GPL-2.0-only
#if DEBUG
    import Foundation

    enum SystemMetricsPreview {
        static func samples() -> [SystemSample] {
            var history = SystemMetricsHistory()
            var ticks = [UInt32](repeating: 0, count: 16)

            for second in 0 ... 60 {
                let cpu = ticks.indices.map { index -> CPUTicks in
                    let busy = UInt32(15 + (second * (index + 3)) % 70)
                    ticks[index] += busy

                    return CPUTicks(
                        user: ticks[index],
                        system: 0,
                        nice: 0,
                        idle: UInt32(second + 1) * 100 - ticks[index]
                    )
                }

                let memory = MemoryMetrics(
                    physicalBytes: 16 * 1024 * 1024 * 1024,
                    usedBytes: UInt64(7 * 1024 + second * 8) * 1024 * 1024,
                    wiredBytes: 2 * 1024 * 1024 * 1024,
                    compressedBytes: 512 * 1024 * 1024,
                    cachedBytes: 3 * 1024 * 1024 * 1024,
                    swapBytes: 0
                )
                var counters = SystemCounters(
                    uptime: Double(second),
                    cpu: cpu,
                    memory: memory,
                    networks: [DeviceCounters(
                        id: "preview-network",
                        name: "en0",
                        received: UInt64(second * second) * 10000,
                        sent: UInt64(second) * 30000
                    )],
                    disks: [DeviceCounters(
                        id: "preview-disk",
                        name: "disk0",
                        received: UInt64(second) * 2000000,
                        sent: UInt64(second) * 600000
                    )],
                    volumes: [VolumeCapacity(
                        id: "preview-volume",
                        name: "Macintosh HD",
                        totalBytes: 512 * 1024 * 1024 * 1024,
                        availableBytes: 190 * 1024 * 1024 * 1024
                    )],
                    errors: []
                )
                counters.physicalCores = 8
                counters.processCount = 236
                counters.processorDetails = ProcessorDetails(
                    nominalFrequencyHz: 3_200_000_000,
                    packages: 1,
                    l1DataCacheBytes: 32 * 1024,
                    l1InstructionCacheBytes: 32 * 1024,
                    l2CacheBytes: 512 * 1024,
                    l3CacheBytes: 16 * 1024 * 1024
                )
                var network = counters.networks[0]
                network.details = DeviceDetails(
                    bsdName: "en0",
                    connectionType: "IEEE80211",
                    addresses: ["192.0.2.10", "2001:db8::10"],
                    receivedBytes: UInt64(second * second) * 10000,
                    sentBytes: UInt64(second) * 30000
                )
                var disk = counters.disks[0]
                disk.details = DeviceDetails(
                    bsdName: "disk0",
                    capacityBytes: 512 * 1024 * 1024 * 1024,
                    receivedBytes: UInt64(second) * 2000000,
                    sentBytes: UInt64(second) * 600000
                )
                counters = SystemCounters(
                    uptime: counters.uptime,
                    cpu: counters.cpu,
                    memory: counters.memory,
                    networks: [network],
                    disks: [disk],
                    volumes: counters.volumes,
                    errors: counters.errors,
                    physicalCores: counters.physicalCores,
                    processorDetails: counters.processorDetails,
                    processCount: counters.processCount
                )
                counters.graphics = [GraphicsMetrics(
                    id: "preview-gpu",
                    driver: "Fixture graphics driver",
                    utilizationPercent: Double(20 + second % 40),
                    systemMemoryBytes: 512 * 1024 * 1024
                )]
                counters.overallCPU = CPUTicks(
                    user: cpu.reduce(0) { $0 &+ $1.user },
                    system: 0,
                    nice: 0,
                    idle: cpu.reduce(0) { $0 &+ $1.idle }
                )
                history.append(counters, thermal: [
                    ThermalReading(
                        id: "cpu",
                        name: "CPU",
                        source: "SMC / TC0P",
                        value: 50 + Double(second % 16),
                        unit: "°C"
                    ),
                    ThermalReading(
                        id: "fan:0",
                        name: "Fan 1",
                        source: "ThinkVPC",
                        value: 2400 + Double(second * 10),
                        unit: "RPM"
                    ),
                    ThermalReading(
                        id: "smc:TM0P",
                        name: "Memory proximity",
                        source: "SMC / TM0P",
                        value: 42 + Double(second % 5),
                        unit: "°C"
                    ),
                    ThermalReading(
                        id: "smc:TH0a",
                        name: "Storage sensor A",
                        source: "SMC / TH0a",
                        value: 39 + Double(second % 4),
                        unit: "°C"
                    )
                ], profile: second < 30 ? 2 : 3)
            }

            return history.samples
        }
    }
#endif
