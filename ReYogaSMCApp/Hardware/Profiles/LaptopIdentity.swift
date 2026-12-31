// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import IOKit
#if canImport(Darwin)
    import Darwin
#endif

/// Resolves a display identity from firmware strings, reviewed profiles and PCI subsystem evidence.
/// Spoofed SMBIOS names are not treated as firmware-control authorization.
struct LaptopIdentity {
    let name: String
    let source: String
    /// Models that share the detected mainboard ID; empty when the name is exact or nothing matched.
    var candidates: [String] = []
    /// OpenCore already publishes the firmware product names, so asking for them would not help.
    var oemNamesPublished = false

    /// The name is a family or a generic label instead of one model.
    var isApproximate: Bool {
        ["Hardware identity", "Shared PCI subsystem ID"].contains(source)
    }

    /// Firmware strings and Lenovo subsystem IDs a name was resolved from; never contains serial numbers.
    struct Evidence {
        var strings: [String] = []
        var pciIDs = Set<String>()
        var oemNamesPublished = false
    }

    /// Reviewed machine-type names and the models observed for each PCI subsystem ID, loaded once. These tables
    /// describe identity, not writable capabilities.
    private static let catalog: (machineTypes: [String: String], pciSubsystems: [String: [String]]) = loadCatalog()

    private static func loadCatalog() -> (machineTypes: [String: String], pciSubsystems: [String: [String]]) {
        let directory = HardwareProfiles.directory ?? URL(fileURLWithPath: "HardwareProfiles")
        let url = directory.appendingPathComponent("catalogs").appendingPathComponent("models.json")

        guard let data = try? Data(contentsOf: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ([:], [:])
        }

        let machines = (json["machine_types"] as? [String: String]) ?? [:]
        let pcis = (json["pci_subsystems"] as? [String: [String]]) ?? [:]

        return (machines, pcis)
    }

    static func resolve(
        strings: [String],
        pciIDs: Set<String>,
        lenovo: Bool,
        profiles: [[String: Any]] = HardwareProfiles.all(),
        cpuBrand: String? = nil
    ) -> LaptopIdentity {
        // Board IDs such as Mac-827FB448E656EC26 can start with a valid Lenovo machine type.
        let spoofedPrefixes = ["MACBOOK", "IMAC", "MACMINI", "MACPRO", "MAC-", "APPLE"]
        let strings = strings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { value in
            !value.isEmpty && !spoofedPrefixes.contains { value.uppercased().hasPrefix($0) }
        }
        let machineTypes = Set(
            strings.flatMap { $0.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted) }
                .filter { $0.count >= 4 }.map { String($0.prefix(4)) }
        )
        let pciIDs = Set(pciIDs.map { $0.lowercased() })
        let unresolved = LaptopIdentity(name: "Lenovo Laptop", source: "Hardware identity")
        let brand = (cpuBrand ?? "").uppercased()
        let isIntelCPU = brand.contains("INTEL") || brand.contains("CORE(TM)") || brand.contains("XEON")
        let isAMDCPU = brand.contains("AMD") || brand.contains("RYZEN")

        func contradictsCPU(_ name: String) -> Bool {
            (isIntelCPU && !isAMDCPU && name.contains("(AMD)")) || (isAMDCPU && !isIntelCPU && name.contains("(Intel)"))
        }

        func types(of profile: [String: Any]) -> Set<String> {
            Set(((profile["machine_types"] as? [String]) ?? []).map { $0.uppercased() })
        }

        let models = profiles.filter { $0["kind"] as? String == "acpi" }
        let pciProfiles = models.filter { profile in
            ((profile["pci_subsystem_ids"] as? [String]) ?? []).contains { pciIDs.contains($0.lowercased()) }
        }
        var namesByType: [String: String] = [:]

        for type in machineTypes {
            // A profile can cover several models, so its name is only used for types the catalog does not list.
            namesByType[type] = catalog.machineTypes[type] ??
                (models.first(where: { types(of: $0).contains(type) })?["name"] as? String)
        }

        let candidates = pciIDs.compactMap { catalog.pciSubsystems[$0] }

        func sharedNames(_ candidates: [[String]]) -> Set<String> {
            candidates.dropFirst().reduce(Set(candidates.first ?? [])) { $0.intersection($1) }
                .filter { !contradictsCPU($0) }
        }

        let machineNames = Set(namesByType.values)

        if let name = machineNames.first {
            let knownTypes = Set(namesByType.keys)
            let conflict = pciProfiles.contains { profile in
                let expected = types(of: profile)

                return !expected.isEmpty && expected.isDisjoint(with: knownTypes)
            }

            guard machineNames.count == 1, !conflict, !contradictsCPU(name) else {
                return unresolved
            }

            // The catalog lists only sampled machines, so a missing name does not contradict the machine type.
            let confirmed = !pciProfiles.isEmpty || candidates.contains { $0.contains(name) }

            return LaptopIdentity(name: name, source: confirmed ? "Machine type + PCI subsystem ID" : "Machine type")
        }

        var pciNames = Set(pciProfiles.compactMap { $0["name"] as? String })

        if pciNames.count > 1 {
            return unresolved
        }

        if pciNames.isEmpty {
            pciNames = sharedNames(candidates)
        } else {
            // A profile can cover several models, so the catalog names the one its mainboard ID belongs to.
            let profileIDs = pciProfiles.flatMap { ($0["pci_subsystem_ids"] as? [String]) ?? [] }.map { $0.lowercased() }
            let exact = sharedNames(pciIDs.intersection(profileIDs).compactMap { catalog.pciSubsystems[$0] })

            if exact.count == 1 {
                pciNames = exact
            }
        }

        if pciNames.count == 1, let name = pciNames.first {
            return LaptopIdentity(name: name, source: "PCI subsystem ID")
        }

        let families = ["THINKPAD", "LEGION", "IDEAPAD", "YOGA", "THINKBOOK", "LOQ", "XIAOXIN"]

        if let name = strings.first(where: { value in
            families.contains { value.uppercased().contains($0) } && !contradictsCPU(value)
        }) {
            return LaptopIdentity(name: name, source: "Firmware identity")
        }

        for (pattern, family) in [("2[0-2]", "ThinkPad"), ("8[0-4]", "Lenovo")] {
            for value in strings.map({ $0.uppercased() }) {
                if let match = value.range(
                    of: "(?<![A-Z0-9])\(pattern)[A-Z0-9]{2}[A-Z0-9]*(?![A-Z0-9])",
                    options: .regularExpression
                ) {
                    return LaptopIdentity(name: "\(family) (\(value[match].prefix(4)))", source: "Machine type")
                }
            }
        }

        if !pciNames.isEmpty {
            let names = pciNames.sorted()

            return LaptopIdentity(name: sharedName(names), source: "Shared PCI subsystem ID", candidates: names)
        }

        let isLenovo = lenovo || pciIDs.contains { $0.hasPrefix("17aa:") } ||
            strings.contains { $0.uppercased().contains("LENOVO") }

        return isLenovo ? unresolved : LaptopIdentity(name: "Unknown Laptop", source: "Hardware identity")
    }

    /// Keep the leading words shared by all candidates, such as "ThinkPad X1", so the title stays short and true.
    private static func sharedName(_ names: [String]) -> String {
        let words = names.map { $0.split(separator: " ") }
        let shared = words.dropFirst().reduce(words.first ?? []) { common, next in
            zip(common, next).prefix { $0.0 == $0.1 }.map { $0.0 }
        }.joined(separator: " ")

        return ["", "Lenovo"].contains(shared) ? "Lenovo Laptop" : shared
    }

    static func text(_ value: Any?) -> String? {
        if let string = value as? String {
            return String(string.prefix(256))
        }

        guard let data = value as? Data, data.count <= 256 else {
            return nil
        }

        return String(data: data, encoding: .utf8)?.replacingOccurrences(of: "\0", with: " ")
    }

    static func parseSMBIOS(data: Data) -> [String] {
        guard data.count >= 4 else {
            return []
        }

        let bytes = [UInt8](data)
        var result: [String] = []
        var offset = 0

        while offset + 4 <= bytes.count {
            if bytes[offset] == 127 {
                break
            }

            let structureType = bytes[offset]
            let length = Int(bytes[offset + 1])

            if length < 4 || offset + length > bytes.count {
                break
            }

            var strings: [String] = []
            var stringOffset = offset + length

            while stringOffset < bytes.count {
                if bytes[stringOffset] == 0 {
                    if stringOffset == offset + length {
                        stringOffset += (stringOffset + 1 < bytes.count && bytes[stringOffset + 1] == 0) ? 2 : 1
                    } else {
                        stringOffset += 1
                    }

                    break
                }

                var end = stringOffset

                while end < bytes.count && bytes[end] != 0 {
                    end += 1
                }

                if let str = String(bytes: bytes[stringOffset ..< end], encoding: .utf8) ??
                    String(bytes: bytes[stringOffset ..< end], encoding: .ascii) {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    strings.append(trimmed)
                }

                stringOffset = end + 1
            }

            let allowedOffsets: [Int]

            switch structureType {
            case 1:
                allowedOffsets = [0x04, 0x05, 0x06, 0x1A]
            case 2:
                allowedOffsets = [0x04, 0x05, 0x06]
            default:
                allowedOffsets = []
            }

            for fieldOffset in allowedOffsets where fieldOffset < length {
                let strIdx = Int(bytes[offset + fieldOffset])

                if strIdx > 0 && strIdx <= strings.count {
                    let candidate = strings[strIdx - 1]

                    if !candidate.isEmpty && !result.contains(candidate) {
                        result.append(candidate)
                    }
                }
            }

            guard stringOffset > offset else {
                break
            }

            offset = stringOffset
        }

        return result
    }

    static func read(cpuBrand: String? = nil) -> LaptopIdentity {
        let evidence = readEvidence()

        var identity = resolve(
            strings: evidence.strings,
            pciIDs: evidence.pciIDs,
            lenovo: false,
            cpuBrand: cpuBrand ?? cpuBrandString()
        )
        identity.oemNamesPublished = evidence.oemNamesPublished

        return identity
    }

    static func readEvidence() -> Evidence {
        var strings: [String] = []
        var pciIDs = Set<String>()
        var oemNamesPublished = false
        func collect(_ entry: io_registry_entry_t) {
            for key in [
                "product-name",
                "model",
                "manufacturer",
                "board-product",
                "OEMProduct",
                "OEMVendor",
                "OEMBoard",
                "machine-type"
            ] {
                let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()

                if let string = text(value) {
                    strings.append(string)
                }
            }
        }

        for path in ["IODeviceTree:/", "IODeviceTree:/efi/platform"] {
            let entry = IORegistryEntryFromPath(kIOMasterPortDefault, path)

            if entry != 0 {
                collect(entry)
                IOObjectRelease(entry)
            }
        }

        let options = IORegistryEntryFromPath(kIOMasterPortDefault, "IODeviceTree:/options")

        if options != 0 {
            defer { IOObjectRelease(options) }
            var properties: Unmanaged<CFMutableDictionary>?

            if IORegistryEntryCreateCFProperties(options, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = properties?.takeRetainedValue() as? [String: Any] {
                // OpenCore publishes the oem-* names when ExposeSensitiveData includes OEM information.
                let oemKeys = ["oem-product", "oem-board", "oem-vendor", "OEMProduct", "OEMVendor"]

                for (key, value) in props where oemKeys.contains(String(key.split(separator: ":").last ?? "")) {
                    if let string = text(value) {
                        strings.append(string)
                        oemNamesPublished = true
                    }
                }
            }
        }

        var iterator: io_iterator_t = 0

        if IORegistryCreateIterator(
            kIOMasterPortDefault,
            kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively),
            &iterator
        ) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }

            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }

                if IOObjectConformsTo(entry, "IOPlatformExpertDevice") != 0 {
                    collect(entry)
                }

                if IOObjectConformsTo(entry, "AppleSMBIOS") != 0 {
                    if let value = IORegistryEntryCreateCFProperty(entry, "SMBIOS" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? Data {
                        strings.append(contentsOf: parseSMBIOS(data: value))
                    }
                }

                guard IOObjectConformsTo(entry, "IOPCIDevice") != 0 else {
                    if IOObjectConformsTo(entry, "IOACPIPlatformDevice") != 0 {
                        let sub = IORegistryEntryCreateCFProperty(entry, "_SUB" as CFString, kCFAllocatorDefault, 0)?
                            .takeRetainedValue() ??
                            IORegistryEntryCreateCFProperty(entry, "subsystem-id" as CFString, kCFAllocatorDefault, 0)?
                            .takeRetainedValue()

                        if let str = text(sub)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                            if str.count == 8 || str.count == 9 {
                                let v = String(str.prefix(4)).lowercased()
                                let d = String(str.suffix(4)).lowercased()

                                if v == "17aa" {
                                    pciIDs.insert("\(v):\(d)")
                                }
                            }
                        } else if let data = sub as? Data, data.count == 4 {
                            let val = UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 | UInt32(
                                data[3]
                            ) <<
                                24
                            let vLow = val & 0xffff
                            let vHigh = (val >> 16) & 0xffff

                            if vLow == 0x17aa {
                                pciIDs.insert(String(format: "%04x:%04x", vLow, vHigh))
                            } else if vHigh == 0x17aa {
                                pciIDs.insert(String(format: "%04x:%04x", vHigh, vLow))
                            }
                        } else if let num = sub as? NSNumber {
                            let val = num.uint32Value
                            let vLow = val & 0xffff
                            let vHigh = (val >> 16) & 0xffff

                            if vLow == 0x17aa {
                                pciIDs.insert(String(format: "%04x:%04x", vLow, vHigh))
                            } else if vHigh == 0x17aa {
                                pciIDs.insert(String(format: "%04x:%04x", vHigh, vLow))
                            }
                        }
                    }

                    continue
                }

                func number(_ key: String) -> UInt32? {
                    let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue()

                    if let value = value as? NSNumber {
                        return value.uint32Value
                    }

                    guard let data = value as? Data else {
                        return nil
                    }

                    if data.count == 2 {
                        return UInt32(data[0]) | UInt32(data[1]) << 8
                    }

                    if data.count == 4 {
                        return data.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
                    }

                    return nil
                }

                let vendor = number("subsystem-vendor-id")
                let device = number("subsystem-id") ?? number("subsystem-device-id")

                if let vendor = vendor, let device = device, vendor <= 0xffff, device <= 0xffff {
                    pciIDs.insert(String(format: "%04x:%04x", vendor, device))
                }
            }
        }

        return Evidence(strings: strings, pciIDs: pciIDs, oemNamesPublished: oemNamesPublished)
    }

    static func cpuBrandString() -> String? {
        #if canImport(Darwin)
            var size: size_t = 0

            guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0,
                  size <= 4096 else {
                return nil
            }

            var data = [CChar](repeating: 0, count: size + 1)

            guard sysctlbyname("machdep.cpu.brand_string", &data, &size, nil, 0) == 0 else {
                return nil
            }

            let str = String(cString: data).trimmingCharacters(in: .whitespacesAndNewlines)

            return str.isEmpty ? nil : str
        #else
            return nil
        #endif
    }
}
