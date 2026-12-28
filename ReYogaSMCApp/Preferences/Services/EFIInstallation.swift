// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Darwin
import CryptoKit

/// Read-only inspection of bounded OpenCore configuration and matching kext entries.
/// Vault status is reported so the installer can keep protected installations manual.
struct EFIInstallation {
    struct Driver: Identifiable {
        let path: String
        let version: String
        let enabled: Bool
        let architecture: String
        let minimumKernel: String
        let maximumKernel: String
        var id: String {
            path
        }
    }

    let configuration: URL
    let drivers: [Driver]
    let vaultMode: String
    let vaultFilesPresent: Bool

    static func inspect(configuration: URL, bundleIdentifier: String) throws -> EFIInstallation {
        let folder = configuration.deletingLastPathComponent().resolvingSymlinksInPath()
        let data = try read(configuration)

        guard let config = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let kernel = config["Kernel"] as? [String: Any],
              let entries = kernel["Add"] as? [[String: Any]], entries.count <= 512 else {
            throw SupportError.message("The selected file is not a supported OpenCore configuration.")
        }

        let security = (config["Misc"] as? [String: Any])?["Security"] as? [String: Any]
        let vaultMode = security?["Vault"] as? String ?? "Unknown"

        guard vaultMode.utf8.count <= 128 else {
            throw SupportError.message("The selected file is not a supported OpenCore configuration.")
        }

        var drivers: [Driver] = []
        var paths = Set<String>()

        for entry in entries {
            guard let path = entry["BundlePath"] as? String, !path.isEmpty, path.utf8.count <= 1024,
                  !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
                  !path.split(separator: "/", omittingEmptySubsequences: false)
                      .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw SupportError.message("The OpenCore configuration contains an invalid kext path.")
            }

            let bundle = folder.appendingPathComponent("Kexts", isDirectory: true).appendingPathComponent(path)
            let plistPath = entry["PlistPath"] as? String ?? "Contents/Info.plist"

            guard !plistPath.isEmpty, plistPath.utf8.count <= 1024,
                  !plistPath.hasPrefix("/"), !plistPath.contains("\\"), !plistPath.contains(":"),
                  !plistPath.split(separator: "/", omittingEmptySubsequences: false)
                      .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw SupportError.message("The OpenCore configuration contains an invalid kext path.")
            }

            let info = bundle.appendingPathComponent(plistPath)

            guard info.resolvingSymlinksInPath().path.hasPrefix(folder.path + "/Kexts/") else {
                throw SupportError.message("A kext path leaves the selected OpenCore folder.")
            }

            guard FileManager.default.fileExists(atPath: info.path) else {
                continue
            }

            let metadata = try PropertyListSerialization.propertyList(from: read(info), format: nil) as? [String: Any]

            guard metadata?["CFBundleIdentifier"] as? String == bundleIdentifier else {
                continue
            }

            guard paths.insert(path).inserted else {
                throw SupportError.message("The OpenCore configuration contains duplicate driver entries.")
            }

            guard let version = metadata?["CFBundleVersion"] as? String, !version.isEmpty,
                  version.utf8.count <= 128,
                  let enabled = entry["Enabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID() else {
                throw SupportError.message("The driver entry has invalid version or enabled-state metadata.")
            }

            let architecture = entry["Arch"] as? String ?? "Any"
            let minimum = entry["MinKernel"] as? String ?? ""
            let maximum = entry["MaxKernel"] as? String ?? ""

            guard architecture.utf8.count <= 128, minimum.utf8.count <= 128, maximum.utf8.count <= 128 else {
                throw SupportError.message("The driver entry has invalid version or enabled-state metadata.")
            }

            drivers.append(Driver(
                path: path,
                version: version,
                enabled: enabled.boolValue,
                architecture: architecture,
                minimumKernel: minimum,
                maximumKernel: maximum
            ))
        }

        return EFIInstallation(
            configuration: configuration,
            drivers: drivers,
            vaultMode: vaultMode,
            vaultFilesPresent: ["vault.plist", "vault.sig"].contains {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
        )
    }

    static func configurationHash(_ file: URL) throws -> String {
        SHA256.hash(data: try read(file)).map { String(format: "%02x", $0) }.joined()
    }

    private static func read(_ file: URL) throws -> Data {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)

        guard descriptor >= 0
        else {
            throw SupportError.message("The selected configuration or kext metadata could not be read.")
        }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()

        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_size > 0, attributes.st_size <= 1024 * 1024,
              let data = try handle.read(upToCount: 1024 * 1024 + 1), data.count == Int(attributes.st_size) else {
            throw SupportError.message("The selected configuration or kext metadata is invalid or exceeds 1 MiB.")
        }

        return data
    }
}
