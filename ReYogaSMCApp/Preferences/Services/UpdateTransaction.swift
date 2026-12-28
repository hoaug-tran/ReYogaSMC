// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import CryptoKit
import Darwin

/// Performs directory-based update staging and recovery for the package installer.
/// Authorization and volume mounting belong to the caller; journal phase strings
/// are persisted recovery states and must remain compatible with interrupted installs.
enum UpdateTransaction {
    struct Payload: Codable {
        let version: String
        let appHash: String
        let driverHash: String
    }

    struct State: Codable {
        var phase: String
        let version: String
        let partition: String
        let oldAppHash: String
        let oldDriverHash: String
        let appHash: String
        let driverHash: String
        let driverName: String

        var canRestore: Bool {
            [
                "prepared",
                "staging-driver",
                "replacing-driver",
                "staging-app",
                "replacing-app",
                "restoring",
                "recovery-required",
                "installed",
                "restored"
            ].contains(phase)
        }
    }

    /// Ceiling for the update journal written by the installer.
    static let maximumJournalBytes = 64 * 1024

    static func readState(_ file: URL, requireRoot: Bool = true) throws -> State {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)

        guard descriptor >= 0 else {
            throw SupportError.message("No update backup is available.")
        }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()

        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              !requireRoot || (attributes.st_uid == 0 && attributes.st_mode & 0o022 == 0),
              attributes.st_size > 0, attributes.st_size <= maximumJournalBytes,
              let data = try handle.read(upToCount: maximumJournalBytes + 1), data.count == attributes.st_size else {
            throw SupportError.message("The update backup failed verification.")
        }

        return try JSONDecoder().decode(State.self, from: data)
    }

    /// Puts staged in destination's place. Where the volume swaps names in one rename (APFS),
    /// a power loss leaves the old or the new item, never neither; staged then holds the old item
    /// for the caller to remove. Elsewhere (FAT on the EFI partition) a failed swap changes
    /// nothing, the destination is removed first and the journal restores it on the next run.
    static func replace(_ destination: URL, with staged: URL, manager: FileManager) throws {
        guard manager.fileExists(atPath: destination.path) else {
            try manager.moveItem(at: staged, to: destination)

            return
        }

        if renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 {
            return
        }

        try manager.removeItem(at: destination)
        try manager.moveItem(at: staged, to: destination)
    }

    /// Free space each volume keeps beyond the files an operation writes, for metadata and journals.
    static let freeSpaceMarginBytes: Int64 = 16 * 1024 * 1024

    /// Allocated bytes of a file or bundle, counted the same way the copy will need them.
    static func allocatedBytes(_ item: URL) throws -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        let values = try item.resourceValues(forKeys: keys)

        if values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }

        var total: Int64 = 0
        var enumerationError: Error?
        let iterator = FileManager.default.enumerator(
            at: item,
            includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in
                enumerationError = error

                return false
            }
        )

        while let file = iterator?.nextObject() as? URL {
            let values = try file.resourceValues(forKeys: keys)

            if values.isRegularFile == true {
                total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            }
        }

        if let error = enumerationError {
            throw error
        }

        return total
    }

    /// Bytes a volume can still take. APFS reports purgeable space through the important-usage value; FAT and
    /// HFS+ volumes, such as the EFI partition, report only the plain value.
    static func availableBytes(_ folder: URL) throws -> Int64 {
        let values = try folder.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])

        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }

        guard let plain = values.volumeAvailableCapacity else {
            throw SupportError.message("The free space of a volume could not be read.")
        }

        return Int64(plain)
    }

    /// Fail before any file changes when a volume lacks room. Needs on one volume are added together, and each
    /// volume keeps `freeSpaceMarginBytes` spare.
    static func requireFreeSpace(
        _ needs: [(folder: URL, bytes: Int64)],
        available: (URL) throws -> Int64 = availableBytes
    ) throws {
        var volumes: [String: (folder: URL, bytes: Int64)] = [:]

        for need in needs {
            let volume = try need.folder.resourceValues(forKeys: [.volumeURLKey]).volume?.path ?? need.folder.path
            let current = volumes[volume]?.bytes ?? 0
            volumes[volume] = (need.folder, current + need.bytes)
        }

        for (volume, need) in volumes.sorted(by: { $0.key < $1.key }) {
            let required = need.bytes + freeSpaceMarginBytes
            let free = try available(need.folder)

            guard free >= required else {
                let formatter = ByteCountFormatter()
                formatter.countStyle = .file

                throw SupportError.message(renderLocalizedMessage(
                    "Not enough free space on %@: %@ needed, %@ available. No files were changed.",
                    arguments: [volume, formatter.string(fromByteCount: required), formatter.string(fromByteCount: free)],
                    bundle: .main
                ))
            }
        }
    }

    static func digest(_ folder: URL) throws -> String {
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw SupportError.message("The update contains an unsafe file.")
        }

        guard let resolved = realpath(folder.path, nil)
        else {
            throw SupportError.message("The update contains an invalid bundle.")
        }

        defer { free(resolved) }
        let basePath = String(cString: resolved)
        let folder = URL(fileURLWithPath: basePath, isDirectory: true)
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let base = try folder.resourceValues(forKeys: keys)
        var enumerationError: Error?

        guard base.isDirectory == true, base.isSymbolicLink != true,
              let iterator = manager.enumerator(
                  at: folder,
                  includingPropertiesForKeys: Array(keys),
                  errorHandler: { _, error in
                      enumerationError = error

                      return false
                  }
              ) else {
            throw SupportError.message("The update contains an invalid bundle.")
        }

        var files: [URL] = [], total = 0

        for case let file as URL in iterator {
            let values = try file.resourceValues(forKeys: keys)

            guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else {
                throw SupportError.message("The update contains an unsafe file.")
            }

            if values.isRegularFile == true {
                let size = values.fileSize ?? 0

                guard size >= 0, size <= UpdateManifest.maximumPackageBytes - total, files.count < 4096 else {
                    throw SupportError.message("The update exceeds its size limit.")
                }

                total += size
                files.append(file)
            }
        }

        if let error = enumerationError {
            throw error
        }

        guard !files.isEmpty else {
            throw SupportError.message("The update contains an invalid bundle.")
        }

        var hash = SHA256()

        for file in files.sorted(by: { $0.path < $1.path }) {
            guard let resolvedFile = realpath(file.path, nil)
            else {
                throw SupportError.message("The update contains an unsafe file.")
            }

            let filePath = String(cString: resolvedFile)
            free(resolvedFile)

            guard filePath.hasPrefix(basePath + "/")
            else {
                throw SupportError.message("The update contains an unsafe file.")
            }

            let relative = String(filePath.dropFirst(basePath.count + 1))
            hash.update(data: Data((relative + "\0").utf8))
            let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)

            guard descriptor >= 0 else {
                throw SupportError.message("The update contains an unsafe file.")
            }

            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var attributes = stat()

            guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
                  attributes.st_size >= 0,
                  attributes.st_size <= UpdateManifest.maximumPackageBytes
            else {
                throw SupportError.message("The update contains an unsafe file.")
            }

            var bytesRead = 0
            var content = SHA256()

            while let data = try handle.read(upToCount: 65536), !data.isEmpty {
                guard data.count <= Int(attributes.st_size) - bytesRead
                else {
                    throw SupportError.message("The installation changed during update preparation.")
                }

                bytesRead += data.count
                content.update(data: data)
            }

            guard bytesRead == attributes.st_size
            else {
                throw SupportError.message("The installation changed during update preparation.")
            }

            hash.update(data: Data(content.finalize()))
        }

        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func apply(
        payload: Payload,
        app: URL,
        driver: URL,
        installedApp: URL,
        installedDriver: URL,
        stateFolder: URL,
        partition: String,
        rollback: Bool = false,
        checkpoint: (String) throws -> Void = { _ in }
    ) throws {
        let manager = FileManager.default
        let journal = stateFolder.appendingPathComponent("state.json")
        let appBackup = stateFolder.appendingPathComponent("Previous.app")
        let driverBackup = stateFolder.appendingPathComponent("Previous.kext")

        if !rollback {
            guard try digest(app) == payload.appHash, try digest(driver) == payload.driverHash else {
                throw SupportError.message("The update payload failed verification.")
            }
        }

        func save(_ state: State) throws {
            try JSONEncoder().encode(state).write(to: journal, options: .atomic)
            // The installer runs under umask 077; the app reads the journal as the user to offer recovery.
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: journal.path)
            let file = try FileHandle(forWritingTo: journal)
            defer { try? file.close() }
            try file.synchronize()
        }

        func restore(_ state: inout State) throws {
            guard try digest(appBackup) == state.oldAppHash, try digest(driverBackup) == state.oldDriverHash else {
                throw SupportError.message("The update backup failed verification.")
            }

            // Each backup is copied beside the item it replaces before the swap.
            try requireFreeSpace([
                (installedDriver.deletingLastPathComponent(), try allocatedBytes(driverBackup)),
                (installedApp.deletingLastPathComponent(), try allocatedBytes(appBackup))
            ])
            state.phase = "restoring"
            try save(state)

            for (backup, destination, expected, replacement) in [
                (driverBackup, installedDriver, state.oldDriverHash, state.driverHash),
                (appBackup, installedApp, state.oldAppHash, state.appHash)
            ] {
                if manager.fileExists(atPath: destination.path) {
                    let observed = try digest(destination)

                    guard observed == expected || observed == replacement else {
                        throw SupportError.message("The installation changed during update preparation.")
                    }
                }

                let temporary = destination.deletingLastPathComponent()
                    .appendingPathComponent(".ReYogaSMC-restore-" + UUID().uuidString)
                try manager.copyItem(at: backup, to: temporary)

                if geteuid() ==
                    0 {
                    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
                }

                defer { try? manager.removeItem(at: temporary) }

                guard try digest(temporary) == expected
                else {
                    throw SupportError.message("The update backup failed verification.")
                }

                try replace(destination, with: temporary, manager: manager)
            }

            state.phase = "restored"
            try save(state)
        }

        if manager.fileExists(atPath: journal.path) {
            var previous = try readState(journal, requireRoot: geteuid() == 0)
            // A finished update has nothing left to recover, so a later manual change or another EFI
            // partition only makes its journal stale; this update backs up the installed pair again.
            let settled = !rollback && ["installed", "restored"].contains(previous.phase)

            guard settled || previous.partition == partition
            else {
                throw SupportError.message("Select the partition used for the pending update.")
            }

            guard settled || previous.driverName == installedDriver.lastPathComponent else {
                throw SupportError.message("The recovery configuration no longer matches the backup.")
            }

            if previous.phase == "backing-up" {
                guard try digest(installedApp) == previous.oldAppHash,
                      try digest(installedDriver) == previous.oldDriverHash else {
                    throw SupportError.message("The installation changed during update preparation.")
                }

                try manager.removeItem(at: stateFolder)
            } else {
                if !settled {
                    try restore(&previous)

                    return
                }

                let archive = stateFolder.deletingLastPathComponent().appendingPathComponent(
                    "History",
                    isDirectory: true
                )
                try manager.createDirectory(at: archive, withIntermediateDirectories: true)
                let existing = try manager.contentsOfDirectory(
                    at: archive,
                    includingPropertiesForKeys: [.creationDateKey]
                ).sorted {
                    ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) <
                        ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
                }

                for old in existing.prefix(max(0, existing.count - 1))
                    where UUID(uuidString: old.lastPathComponent) != nil {
                    try manager.removeItem(at: old)
                }

                try manager.moveItem(at: stateFolder, to: archive.appendingPathComponent(UUID().uuidString))
            }
        }

        guard !rollback else {
            throw SupportError.message("No update backup is available.")
        }

        let appHash = try digest(installedApp), driverHash = try digest(installedDriver)
        // Backups of the installed pair go to the state folder; each new item is staged beside the one it
        // replaces. stateFolder may not exist yet, so its parent names the volume.
        try requireFreeSpace([
            (stateFolder.deletingLastPathComponent(), try allocatedBytes(installedApp) + allocatedBytes(installedDriver)),
            (installedApp.deletingLastPathComponent(), try allocatedBytes(app)),
            (installedDriver.deletingLastPathComponent(), try allocatedBytes(driver))
        ])
        try manager.createDirectory(
            at: stateFolder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        var state = State(
            phase: "backing-up",
            version: payload.version,
            partition: partition,
            oldAppHash: appHash,
            oldDriverHash: driverHash,
            appHash: payload.appHash,
            driverHash: payload.driverHash,
            driverName: installedDriver.lastPathComponent
        )
        try save(state)

        do {
            try manager.copyItem(at: installedApp, to: appBackup)
            try manager.copyItem(at: installedDriver, to: driverBackup)
        } catch {
            try? manager.removeItem(at: stateFolder)
            throw error
        }

        if geteuid() == 0 {
            for backup in [appBackup, driverBackup] {
                let entries = manager.enumerator(at: backup, includingPropertiesForKeys: [.isSymbolicLinkKey])
                var files = [backup]

                while let file = entries?.nextObject() as? URL {
                    files.append(file)
                }

                for file in files {
                    guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
                    else {
                        throw SupportError.message("The update contains an unsafe file.")
                    }

                    try manager.setAttributes([.ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: file.path)
                }

                try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backup.path)
            }
        }

        guard try digest(appBackup) == appHash, try digest(driverBackup) == driverHash else {
            throw SupportError.message("The update backup failed verification.")
        }

        if geteuid() == 0 {
            sync()
        }

        state.phase = "prepared"
        try save(state)

        do {
            for (name, source, destination, original, expected) in [
                ("driver", driver, installedDriver, driverHash, payload.driverHash),
                ("app", app, installedApp, appHash, payload.appHash)
            ] {
                state.phase = "staging-" + name
                try save(state)
                try checkpoint(state.phase)
                let temporary = destination.deletingLastPathComponent()
                    .appendingPathComponent(".ReYogaSMC-stage-" + UUID().uuidString)
                defer { try? manager.removeItem(at: temporary) }
                try manager.copyItem(at: source, to: temporary)

                guard try digest(temporary) == expected, try digest(destination) == original else {
                    throw SupportError.message("The installation changed during update preparation.")
                }

                state.phase = "replacing-" + name
                try save(state)
                try checkpoint(state.phase)
                try replace(destination, with: temporary, manager: manager)

                guard try digest(destination) == expected
                else {
                    throw SupportError.message("The installed update failed verification.")
                }

                try checkpoint("verified-" + name)
            }

            if geteuid() == 0 {
                sync()
            }

            state.phase = "installed"
            try save(state)
        } catch {
            let original = error

            do {
                try restore(&state)
            } catch {
                state.phase = "recovery-required"
                try? save(state)
                throw SupportError
                    .message(
                        "Update failed and restoration is incomplete. Keep the backup and restore it before restarting."
                    )
            }

            throw original
        }
    }
}
