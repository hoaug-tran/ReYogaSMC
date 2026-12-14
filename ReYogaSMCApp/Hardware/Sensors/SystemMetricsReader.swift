import Foundation
import Darwin
import IOKit
import IOKit.storage

final class SystemMetricsReader {
    private var volumes: [VolumeCapacity] = []
    private var nextVolumeRead: TimeInterval = 0
    private let maximumCounterBytes = 1024 * 1024

    func read() -> SystemCounters {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var errors: [String] = []
        let cpu = readCPU(host)
        if cpu == nil { errors.append("CPU counters unavailable") }
        let memory = readMemory(host)
        if memory == nil { errors.append("Memory counters unavailable") }
        let networks = readNetworks()
        if networks == nil { errors.append("Network counters unavailable") }
        let disks = readDisks()
        if disks == nil { errors.append("Storage counters unavailable") }
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime >= nextVolumeRead {
            nextVolumeRead = uptime + 10
            volumes = readVolumes()
        }
        var result = SystemCounters(uptime: uptime, cpu: cpu, memory: memory,
            networks: networks ?? [], disks: disks ?? [], volumes: volumes, errors: errors)
        result.physicalCores = integer("hw.physicalcpu").flatMap { $0 > 0 ? Int(exactly: $0) : nil }
        return result
    }

    func reset() { nextVolumeRead = 0 }

    private func integer(_ name: String) -> UInt64? {
        var value: UInt64 = 0, size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == 4 || size == 8 else { return nil }
        return value
    }

    private func readCPU(_ host: host_t) -> [CPUTicks]? {
        var processorCount: natural_t = 0
        var information: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processorCount, &information, &count) == KERN_SUCCESS,
              let information = information else { return nil }
        let bytes = UInt64(count) * UInt64(MemoryLayout<integer_t>.stride)
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: information)), vm_size_t(bytes)) }
        guard processorCount > 0, bytes <= UInt64(maximumCounterBytes),
              UInt64(processorCount) * UInt64(CPU_STATE_MAX) == UInt64(count) else { return nil }
        return (0..<Int(processorCount)).map { index in
            let offset = index * Int(CPU_STATE_MAX)
            return CPUTicks(user: UInt32(bitPattern: information[offset + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: information[offset + Int(CPU_STATE_SYSTEM)]),
                nice: UInt32(bitPattern: information[offset + Int(CPU_STATE_NICE)]),
                idle: UInt32(bitPattern: information[offset + Int(CPU_STATE_IDLE)]))
        }
    }

    private func readMemory(_ host: host_t) -> MemoryMetrics? {
        var stats = vm_statistics64()
        guard let finalField = MemoryLayout<vm_statistics64>.offset(of: \.total_uncompressed_pages_in_compressor) else { return nil }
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
              let physical = integer("hw.memsize") else { return nil }
        var swap = xsw_usage(), swapSize = MemoryLayout<xsw_usage>.size
        let swapResult = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        return MemoryMetrics.make(physical: physical, pageSize: UInt64(pageSize),
            active: UInt64(stats.active_count), inactive: UInt64(stats.inactive_count),
            speculative: UInt64(stats.speculative_count), wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count), purgeable: UInt64(stats.purgeable_count),
            external: UInt64(stats.external_page_count),
            swap: swapResult == 0 && swapSize == MemoryLayout<xsw_usage>.size ? swap.xsu_used : nil)
    }

    private func readNetworks() -> [DeviceCounters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > 0, size <= maximumCounterBytes else { return nil }
        var data = Data(count: size)
        let capacity = size
        let result = data.withUnsafeMutableBytes { sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }
        guard result == 0, size <= capacity else { return nil }
        return Self.networkCounters(data.prefix(size))
    }

    static func networkCounters(_ data: Data) -> [DeviceCounters]? {
        var offset = 0
        var devices: [DeviceCounters] = []
        while offset < data.count {
            // Route messages share the length/version/type prefix, not the full interface header.
            let prefixBytes = MemoryLayout<UInt16>.size + 2 * MemoryLayout<UInt8>.size
            guard data.count - offset >= prefixBytes else { return nil }
            var header = if_msghdr()
            _ = withUnsafeMutableBytes(of: &header) { target in
                data.copyBytes(to: target, from: offset..<(offset + prefixBytes))
            }
            let length = Int(header.ifm_msglen)
            guard Int32(header.ifm_version) == RTM_VERSION, length >= prefixBytes, length <= data.count - offset else { return nil }
            if Int32(header.ifm_type) == RTM_IFINFO2 {
                guard length >= MemoryLayout<if_msghdr2>.size else { return nil }
                var details = if_msghdr2()
                _ = withUnsafeMutableBytes(of: &details) { target in
                    data.copyBytes(to: target, from: offset..<(offset + target.count))
                }
                if details.ifm_flags & IFF_LOOPBACK == 0, details.ifm_flags & IFF_UP != 0 {
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(details.ifm_index), &name) != nil {
                        let label = String(cString: name)
                        // Link identity keeps a replacement interface from inheriting old rates.
                        let identity = "\(details.ifm_index):\(details.ifm_data.ifi_type):\(details.ifm_data.ifi_lastchange.tv_sec):\(details.ifm_data.ifi_lastchange.tv_usec):\(label)"
                        devices.append(DeviceCounters(id: identity, name: label,
                            received: details.ifm_data.ifi_ibytes, sent: details.ifm_data.ifi_obytes))
                    }
                }
            }
            offset += length
        }
        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func readDisks() -> [DeviceCounters]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMasterPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        var devices: [DeviceCounters] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, kIOBlockStorageDriverStatisticsKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let received = Self.counter(stats[kIOBlockStorageDriverStatisticsBytesReadKey]),
                  let sent = Self.counter(stats[kIOBlockStorageDriverStatisticsBytesWrittenKey]) else { continue }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &registryID) == kIOReturnSuccess else { continue }
            var media: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &media) == kIOReturnSuccess else { continue }
            defer { IOObjectRelease(media) }
            while case let child = IOIteratorNext(media), child != 0 {
                defer { IOObjectRelease(child) }
                guard let fields = getProperties(child), fields["Whole"] as? Bool == true,
                      let name = fields["BSD Name"] as? String else { continue }
                devices.append(DeviceCounters(id: String(registryID), name: name, received: received, sent: sent))
                break
            }
        }
        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func counter(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.compare(0) != .orderedAscending else { return nil }
        return UInt64(number.stringValue)
    }

    private func readVolumes() -> [VolumeCapacity] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey,
                                       .volumeAvailableCapacityKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys), values.volumeIsBrowsable == true,
                  let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity,
                  total > 0, available >= 0, available <= total else { return nil }
            return VolumeCapacity(id: values.volumeUUIDString ?? url.path,
                name: values.volumeName ?? url.lastPathComponent,
                totalBytes: UInt64(total), availableBytes: UInt64(available))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
