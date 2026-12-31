// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Stops kept CPU limits from being applied again after they may have cut the power.
/// A marker holding the boot session is on disk while kept limits are active. One left by an earlier boot means
/// that session ended without a normal quit; it stays until limits are kept again.
struct CPULimitGuard {
    let file: URL
    let bootSession: String

    /// Nil when macOS does not report a boot session or a support folder; kept limits then stay off.
    static func current() -> CPULimitGuard? {
        var size = 0

        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
            return nil
        }

        var value = [CChar](repeating: 0, count: size)

        guard sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0,
              let support = try? FileManager.default.url(
                  for: .applicationSupportDirectory,
                  in: .userDomainMask,
                  appropriateFor: nil,
                  create: true
              ) else {
            return nil
        }

        return CPULimitGuard(
            file: support.appendingPathComponent("ReYogaSMC/ActiveCPULimits"),
            bootSession: String(cString: value)
        )
    }

    /// True when the marker belongs to another boot or cannot be read, as after a write cut short by a power loss.
    var wasInterrupted: Bool {
        FileManager.default.fileExists(atPath: file.path) && markedSession != bootSession
    }

    private var markedSession: String? {
        try? String(contentsOf: file, encoding: .utf8)
    }

    /// Writes the marker through the drive cache, so it survives a power cut right after a limit is applied.
    /// - Returns: False when the marker is not safely on disk; the limits must not be applied then.
    func arm() -> Bool {
        guard markedSession != bootSession else {
            return true
        }

        let replacesMarker = FileManager.default.fileExists(atPath: file.path)

        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(bootSession.utf8).write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }

            if fcntl(handle.fileDescriptor, F_FULLFSYNC) == -1 {
                try handle.synchronize()
            }

            return true
        } catch {
            if !replacesMarker {
                disarm()
            }

            return false
        }
    }

    func disarm() {
        try? FileManager.default.removeItem(at: file)
    }

    /// Removes only the marker of this boot, so one that records an earlier power loss is never lost.
    func retire() {
        if markedSession == bootSession {
            disarm()
        }
    }
}
