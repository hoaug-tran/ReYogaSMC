// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Validates archive paths, entry types and aggregate size before extraction.
enum UpdateArchive {
    /// Parse zipinfo's Unix listing before extraction. Only two app-owned bundles and metadata are accepted.
    /// - Returns: Uncompressed bytes of all entries, which extraction will write.
    @discardableResult
    static func validate(_ listing: String) throws -> Int {
        var entries = 0, bytes = 0
        var paths = Set<String>()

        for line in listing.split(separator: "\n") {
            guard line.first == "-" || line.first == "d" || line.first == "l" else {
                continue
            }

            let fields = line.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: true)

            guard fields.count == 10, fields[0].count == 10,
                  fields[0].first == "-" || fields[0].first == "d", let size = Int(fields[3]),
                  size >= 0, size <= UpdateManifest.maximumPackageBytes - bytes, entries < 8192 else {
                throw SupportError.message("The update archive is unsafe or exceeds its limit.")
            }

            let path = String(fields[9])
            let components = path.split(separator: "/", omittingEmptySubsequences: false)

            guard path.utf8.count <= 1024, !path.contains("\\"), !path.contains(":"),
                  !path.contains("\r"), !path.contains("\t"), !path.hasPrefix("/"),
                  !components.contains(".."), !components.contains("."),
                  !components.dropLast().contains(""),
                  paths.insert(path).inserted,
                  path == "ReYogaSMC-Update/" || path == "ReYogaSMC-Update/payload.json" ||
                  path.hasPrefix("ReYogaSMC-Update/ReYogaSMC.app/") || path
                  .hasPrefix("ReYogaSMC-Update/ReYogaSMC.kext/") else {
                throw SupportError.message("The update archive contains an invalid path.")
            }

            bytes += size
            entries += 1
        }

        guard entries > 0, paths.contains("ReYogaSMC-Update/payload.json"),
              paths.contains("ReYogaSMC-Update/ReYogaSMC.app/Contents/Info.plist"),
              paths.contains("ReYogaSMC-Update/ReYogaSMC.kext/Contents/Info.plist") else {
            throw SupportError.message("The update archive is incomplete.")
        }

        guard let summary = listing.split(separator: "\n").last,
              summary.hasPrefix("\(entries) files,") || summary.hasPrefix("\(entries) file,") else {
            throw SupportError.message("The update archive entry count is invalid.")
        }

        return bytes
    }
}
