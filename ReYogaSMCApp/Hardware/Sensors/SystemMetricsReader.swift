// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Darwin
import IOKit
import IOKit.storage
import SystemConfiguration

/// Reads host counters and read-only device metadata on the monitoring queue.
/// The same queue owns metadata caches and resets their refresh deadlines.
final class SystemMetricsReader {
    private var volumes: [VolumeCapacity] = []
    /// Monotonic system-uptime deadline in seconds; capacity metadata is refreshed at most every 10 seconds.
    private var nextVolumeRead: TimeInterval = 0
    private var processCount: Int?
    /// Monotonic system-uptime deadline in seconds; process counts are refreshed at most every 5 seconds.
    private var nextProcessRead: TimeInterval = 0
    private var processorDetails: ProcessorDetails?
    /// One-MiB admission bound for Mach per-CPU counter storage before decoding processor records.
    private let maximumCounterBytes = 1024 * 1024

    func read() -> SystemCounters {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var errors: [String] = []
        let cpu = readCPU(host)
        let overallCPU = readOverallCPU(host)

        if cpu == nil || overallCPU == nil {
            errors.append("CPU counters unavailable")
        }

        let memory = readMemory(host)

        if memory == nil {
            errors.append("Memory counters unavailable")
        }

        let networks = readNetworks()

        if networks == nil {
            errors.append("Network counters unavailable")
        }

        let disks = readDisks()

        if disks == nil {
            errors.append("Storage counters unavailable")
        }

        let uptime = ProcessInfo.processInfo.systemUptime

        if uptime >= nextVolumeRead {
            nextVolumeRead = uptime + 10
            volumes = readVolumes()
        }

        var result = SystemCounters(
            uptime: uptime,
            cpu: cpu,
            memory: memory,
            networks: networks ?? [],
            disks: disks ?? [],
            volumes: volumes,
            errors: errors
        )
        result.physicalCores = integer("hw.physicalcpu").flatMap { $0 > 0 ? Int(exactly: $0) : nil }
        result.overallCPU = overallCPU

        if processorDetails == nil {
            func positive(_ key: String) -> UInt64? {
                integer(key).flatMap { $0 > 0 ? $0 : nil }
            }

            processorDetails = ProcessorDetails(
                nominalFrequencyHz: positive("hw.cpufrequency"),
                packages: positive("hw.packages").flatMap { Int(exactly: $0) },
                l1DataCacheBytes: positive("hw.l1dcachesize"),
                l1InstructionCacheBytes: positive("hw.l1icachesize"),
                l2CacheBytes: positive("hw.l2cachesize"),
                l3CacheBytes: positive("hw.l3cachesize")
            )
        }

        result.processorDetails = processorDetails ?? ProcessorDetails()

        if uptime >= nextProcessRead {
            nextProcessRead = uptime + 5
            processCount = readProcessCount()
        }

        result.processCount = processCount
        result.graphics = readGraphics()

        return result
    }

    func reset() {
        nextVolumeRead = 0
        nextProcessRead = 0
    }

    /// Reads KERN_PROC_ALL into at most 8 MiB; rejects growth beyond the allocation
    /// and partial kinfo_proc records. A failed refresh publishes nil rather than a fabricated count.
    private func readProcessCount() -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0

        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > 0, size <= 8 * 1024 * 1024 else {
            return nil
        }

        let capacity = size
        var data = Data(count: capacity)
        let result = data.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }

        guard result == 0, size <= capacity, size % MemoryLayout<kinfo_proc>.stride == 0 else {
            return nil
        }

        return size / MemoryLayout<kinfo_proc>.stride
    }

    private func readGraphics() -> [GraphicsMetrics] {
        var iterator: io_iterator_t = 0

        guard IOServiceGetMatchingServices(kIOMasterPortDefault, IOServiceMatching("IOAccelerator"), &iterator) ==
            kIOReturnSuccess else {
            return []
        }

        defer { IOObjectRelease(iterator) }
        var readings: [GraphicsMetrics] = []
        var visited = 0

        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            visited += 1

            guard visited <= 32 else {
                break
            }

            guard let properties = getProperties(entry), let driver = properties["IOClass"] as? String,
                  driver.utf8.count <= 255,
                  let stats = properties["PerformanceStatistics"] as? [String: Any] else {
                continue
            }

            var identity: UInt64 = 0

            guard IORegistryEntryGetRegistryEntryID(entry, &identity) == kIOReturnSuccess,
                  let reading = GraphicsMetrics.make(id: String(identity), driver: driver, statistics: stats)
            else {
                continue
            }

            readings.append(reading)
        }

        return readings.sorted { $0.id < $1.id }
    }

    private func readOverallCPU(_ host: host_t) -> CPUTicks? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        return CPUTicks(
            user: load.cpu_ticks.0,
            system: load.cpu_ticks.1,
            nice: load.cpu_ticks.3,
            idle: load.cpu_ticks.2
        )
    }

    private func integer(_ name: String) -> UInt64? {
        var value: UInt64 = 0, size = MemoryLayout<UInt64>.size

        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == 4 || size == 8 else {
            return nil
        }

        return value
    }

    private func readCPU(_ host: host_t) -> [CPUTicks]? {
        var processorCount: natural_t = 0
        var information: processor_info_array_t?
        var count: mach_msg_type_number_t = 0

        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processorCount, &information, &count) == KERN_SUCCESS,
              let information = information else {
            return nil
        }

        let bytes = UInt64(count) * UInt64(MemoryLayout<integer_t>.stride)
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: information)), vm_size_t(bytes)) }

        guard processorCount > 0, bytes <= UInt64(maximumCounterBytes),
              UInt64(processorCount) * UInt64(CPU_STATE_MAX) == UInt64(count) else {
            return nil
        }

        return (0 ..< Int(processorCount)).map { index in
            let offset = index * Int(CPU_STATE_MAX)

            return CPUTicks(
                user: UInt32(bitPattern: information[offset + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: information[offset + Int(CPU_STATE_SYSTEM)]),
                nice: UInt32(bitPattern: information[offset + Int(CPU_STATE_NICE)]),
                idle: UInt32(bitPattern: information[offset + Int(CPU_STATE_IDLE)])
            )
        }
    }

    private func readMemory(_ host: host_t) -> MemoryMetrics? {
        var stats = vm_statistics64()

        guard let finalField = MemoryLayout<vm_statistics64>.offset(of: \.total_uncompressed_pages_in_compressor)
        else {
            return nil
        }
        // Request the original compressor-era fields, available on every supported macOS.
        var count = mach_msg_type_number_t((finalField + MemoryLayout<UInt64>.size) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        var pageSize: vm_size_t = 0
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }

        guard result == KERN_SUCCESS, Int(count) == capacity, host_page_size(host, &pageSize) == KERN_SUCCESS,
              let physical = integer("hw.memsize") else {
            return nil
        }

        var swap = xsw_usage(), swapSize = MemoryLayout<xsw_usage>.size
        let swapResult = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        return MemoryMetrics.make(
            physical: physical,
            pageSize: UInt64(pageSize),
            active: UInt64(stats.active_count),
            inactive: UInt64(stats.inactive_count),
            speculative: UInt64(stats.speculative_count),
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count),
            purgeable: UInt64(stats.purgeable_count),
            external: UInt64(stats.external_page_count),
            swap: swapResult == 0 && swapSize == MemoryLayout<xsw_usage>.size ? swap
                .xsu_used : nil
        )
    }

    private func readNetworks() -> [DeviceCounters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0

        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > 0, size <= maximumCounterBytes else {
            return nil
        }

        var data = Data(count: size)
        let capacity = size
        let result = data.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }

        guard result == 0, size <= capacity else {
            return nil
        }

        guard let counters = Self.networkCounters(data.prefix(size)) else {
            return nil
        }

        let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let ipv6 = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        let primary = global?["PrimaryInterface"] as? String ?? ipv6?["PrimaryInterface"] as? String
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let physical = Set(interfaces.compactMap { interface -> String? in
            let type = SCNetworkInterfaceGetInterfaceType(interface)

            guard type == kSCNetworkInterfaceTypeEthernet || type == kSCNetworkInterfaceTypeIEEE80211 ||
                type == kSCNetworkInterfaceTypeWWAN || type == kSCNetworkInterfaceTypeFireWire else {
                return nil
            }

            return SCNetworkInterfaceGetBSDName(interface) as String?
        })
        let names = interfaces.reduce(into: [String: String]()) { names, interface in
            if let device = SCNetworkInterfaceGetBSDName(interface) as String?,
               let label = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? {
                names[device] = label == device ? device : label + " (" + device + ")"
            }
        }

        return counters.sorted {
            if ($0.name == primary) != ($1.name == primary) {
                return $0.name == primary
            }

            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.map { counter in
            let interface = interfaces.first { (SCNetworkInterfaceGetBSDName($0) as String?) == counter.name }
            let type = interface.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            var addresses: [String] = []

            for family in ["IPv4", "IPv6"] {
                let key = "State:/Network/Interface/\(counter.name)/\(family)"

                if let values = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
                   let reported = values["Addresses"] as? [String] {
                    let valid = reported.prefix(16).filter { address in
                        guard !address.isEmpty, address.utf8.count <= 128 else {
                            return false
                        }

                        var ipv4 = in_addr()
                        var ipv6 = in6_addr()

                        return address.withCString { inet_pton(AF_INET, $0, &ipv4) == 1 || inet_pton(
                            AF_INET6,
                            $0,
                            &ipv6
                        ) == 1 }
                    }

                    if let preferred = valid.first(where: { !$0.lowercased().hasPrefix("fe80:") }) ?? valid
                        .first {
                        addresses.append(preferred)
                    }
                }
            }

            var result = DeviceCounters(
                id: counter.id,
                name: names[counter.name] ?? counter.name,
                received: counter.received,
                sent: counter.sent,
                isVirtual: !physical.contains(counter.name)
            )
            result.details = DeviceDetails(
                bsdName: counter.name,
                connectionType: type,
                addresses: addresses,
                receivedBytes: counter.received,
                sentBytes: counter.sent
            )

            return result
        }
    }

    static func networkCounters(_ data: Data) -> [DeviceCounters]? {
        var offset = 0
        var devices: [DeviceCounters] = []

        while offset < data.count {
            // Route messages share the length/version/type prefix, not the full interface header.
            let prefixBytes = MemoryLayout<UInt16>.size + 2 * MemoryLayout<UInt8>.size

            guard data.count - offset >= prefixBytes else {
                return nil
            }

            var header = if_msghdr()
            _ = withUnsafeMutableBytes(of: &header) { target in
                data.copyBytes(to: target, from: offset ..< (offset + prefixBytes))
            }

            let length = Int(header.ifm_msglen)

            guard Int32(header.ifm_version) == RTM_VERSION, length >= prefixBytes,
                  length <= data.count - offset else {
                return nil
            }

            if Int32(header.ifm_type) == RTM_IFINFO2 {
                guard length >= MemoryLayout<if_msghdr2>.size else {
                    return nil
                }

                var details = if_msghdr2()
                _ = withUnsafeMutableBytes(of: &details) { target in
                    data.copyBytes(to: target, from: offset ..< (offset + target.count))
                }

                if details.ifm_flags & IFF_LOOPBACK == 0, details.ifm_flags & IFF_UP != 0 {
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))

                    if if_indextoname(UInt32(details.ifm_index), &name) != nil {
                        let label = String(cString: name)
                        // Link state changes must not invalidate selection of the same interface. ifi_lastchange is
                        // not a reset marker: XNU's ifnet_stat_increment touches it whenever a driver reports
                        // traffic, as AirportItlwm does. A counter reset shows up as a decrease instead.
                        let identity = "\(details.ifm_index):\(details.ifm_data.ifi_type):\(label)"
                        devices.append(DeviceCounters(
                            id: identity,
                            name: label,
                            received: details.ifm_data.ifi_ibytes,
                            sent: details.ifm_data.ifi_obytes
                        ))
                    }
                }
            }

            offset += length
        }

        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func readDisks() -> [DeviceCounters]? {
        var iterator: io_iterator_t = 0

        guard IOServiceGetMatchingServices(
            kIOMasterPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iterator
        ) ==
            kIOReturnSuccess else {
            return nil
        }

        defer { IOObjectRelease(iterator) }
        var devices: [DeviceCounters] = []

        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }

            guard let stats = IORegistryEntryCreateCFProperty(
                      entry,
                      kIOBlockStorageDriverStatisticsKey as CFString,
                      kCFAllocatorDefault,
                      0
                  )?.takeRetainedValue() as? [String: Any],
                  let received = Self.counter(stats[kIOBlockStorageDriverStatisticsBytesReadKey]),
                  let sent = Self.counter(stats[kIOBlockStorageDriverStatisticsBytesWrittenKey]) else {
                continue
            }

            var registryID: UInt64 = 0

            guard IORegistryEntryGetRegistryEntryID(entry, &registryID) == kIOReturnSuccess else {
                continue
            }

            var media: io_iterator_t = 0

            guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &media) == kIOReturnSuccess else {
                continue
            }

            defer { IOObjectRelease(media) }

            while case let child = IOIteratorNext(media), child != 0 {
                defer { IOObjectRelease(child) }

                guard let fields = getProperties(child), fields["Whole"] as? Bool == true,
                      let name = fields["BSD Name"] as? String else {
                    continue
                }

                var device = DeviceCounters(id: String(registryID), name: name, received: received, sent: sent)
                device.details = DeviceDetails(
                    bsdName: name,
                    capacityBytes: Self.counter(fields["Size"]),
                    receivedBytes: received,
                    sentBytes: sent
                )
                devices.append(device)
                break
            }
        }

        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func counter(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.compare(0) != .orderedAscending else {
            return nil
        }

        return UInt64(number.stringValue)
    }

    private func readVolumes() -> [VolumeCapacity] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeUUIDStringKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsBrowsableKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.volumeIsBrowsable == true,
                  let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity,
                  total > 0, available >= 0, available <= total else {
                return nil
            }

            return VolumeCapacity(
                id: values.volumeUUIDString ?? url.path,
                name: values.volumeName ?? url.lastPathComponent,
                totalBytes: UInt64(total),
                availableBytes: UInt64(available)
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
