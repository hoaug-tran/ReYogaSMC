// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Security
import CryptoKit
import Darwin

// A one-shot package coordinator. It installs no daemon and accepts no shell commands.
let manager = FileManager.default
/// Root-owned update journal, recovery installer and private EFI mount directories.
let stateRoot = URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC/Update")
/// Payload location for recovery; verified installs replace it with a private extraction path.
var payloadRoot = URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC/UpdatePayload")

/// Size and timing bounds for root-owned work; exceeding a bound aborts the operation.
enum InstallerLimits {
    /// Merged stdout/stderr ceiling for one helper command.
    static let commandOutputBytes = 1024 * 1024
    /// Default ceiling for update metadata files.
    static let metadataBytes = 64 * 1024
    /// OpenCore config.plist ceiling.
    static let configurationBytes = 1024 * 1024
    /// Helper liveness and output polling period, and the grace period after SIGTERM.
    static let pollMicroseconds: useconds_t = 50_000
    static let terminationGraceMicroseconds: useconds_t = 100_000
}

/// Abort the current operation by throwing SupportError.message; the entry point prints it and exits 1.
func fail(_ message: String) throws -> Never {
    throw SupportError.message(message)
}

/// Execute an absolute executable path without a shell and return merged stdout/stderr bytes.
/// timeout is seconds (60 by default); output is polled against a 1 MiB ceiling.
/// Launch errors, nonzero exit, elapsed timeout and observed output overflow throw.
func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 60) throws -> Data {
    // Workspace mode 0700 and output mode 0600 keep command diagnostics private to the installer.
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(
        at: directory,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer { try? manager.removeItem(at: directory) }
    let file = directory.appendingPathComponent("output")

    guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else {
        try fail("Cannot create installer output.")
    }

    let output = try FileHandle(forWritingTo: file)
    defer { try? output.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "HOME": "/var/root"]
    process.standardOutput = output
    process.standardError = output
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let deadline = ProcessInfo.processInfo.systemUptime + timeout

    while process.isRunning {
        let bytes = (try manager.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0

        if ProcessInfo.processInfo.systemUptime >= deadline || bytes > InstallerLimits.commandOutputBytes {
            // Allow the grace period for termination, then kill and reap before releasing output resources.
            process.terminate()
            usleep(InstallerLimits.terminationGraceMicroseconds)

            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }

            process.waitUntilExit()
            try fail("The installer command exceeded its limit.")
        }

        // Poll liveness and output size without blocking the child on a pipe.
        usleep(InstallerLimits.pollMicroseconds)
    }

    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        try fail("Installer command failed: " + path)
    }

    return try Data(contentsOf: file)
}

/// Run the command and require its output to decode as a property-list dictionary.
/// Command failures and invalid response types propagate to the caller.
func plist(_ path: String, _ arguments: [String]) throws -> [String: Any] {
    guard let value = try PropertyListSerialization
        .propertyList(from: run(path, arguments), format: nil) as? [String: Any] else {
        try fail("Invalid installer response.")
    }

    return value
}

/// Read a nonempty regular file through a no-follow descriptor; limit is bytes (64 KiB by default).
/// Reject a symlink at the final path component, oversized files and byte counts that disagree with fstat.
func read(_ file: URL, limit: Int = InstallerLimits.metadataBytes) throws -> Data {
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)

    guard descriptor >= 0 else {
        try fail("Cannot read update input.")
    }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    // O_NOFOLLOW protects the final component; the opened descriptor supplies both metadata and bytes.
    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit,
          let data = try handle.read(upToCount: limit + 1),
          data.count == Int(info.st_size) else {
        try fail("Invalid update input.")
    }

    return data
}

/// Create or validate a root-owned directory with no group/other write bits.
/// Existing symlink components or unsafe ownership/permissions cause failure.
func protectedDirectory(_ directory: URL) throws {
    if !manager.fileExists(atPath: directory.path) {
        try manager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
    }

    // Mode 0755 permits traversal; mask 0022 rejects group/other writers without requiring exact mode bits.
    let attributes = try manager.attributesOfItem(atPath: directory.path)

    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == 0,
          ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0,
          directory.resolvingSymlinksInPath().path == directory.path
    else {
        try fail("Unsafe installer state directory.")
    }
}

/// Validate the app signature on all architectures and return its optional signing team ID.
/// Missing/invalid signatures throw; a successfully validated signature may have no team identifier.
func team(_ app: URL) throws -> String? {
    var code: SecStaticCode?

    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code = code,
          SecStaticCodeCheckValidity(
              code,
              SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate),
              nil
          ) == errSecSuccess else {
        try fail("Cannot verify the application signature.")
    }

    var info: CFDictionary?

    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
    else {
        try fail("Cannot verify the application signature.")
    }

    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}

/// Revalidate the BSD partition name and UUID, then mount EFI privately unless diskutil reports it unwritable.
/// Return its EFI/OC URL and transfer unmount responsibility to the caller.
/// Post-mount verification failures request cleanup of the private mount without replacing the original error.
/// A stable release replaces its own pre-releases, which share its numeric version; nothing else goes back or sideways.
func packageReplaces(
    version: String,
    prerelease: String,
    installedVersion: String,
    installedPrerelease: String
) -> Bool {
    switch version.compare(installedVersion, options: .numeric) {
    case .orderedDescending:
        return true
    case .orderedSame:
        return prerelease.isEmpty && !installedPrerelease.isEmpty
    case .orderedAscending:
        return false
    }
}

/// Keep a root-only (0700) copy of helper as the recovery tool. The rename replaces the previous tool in one step,
/// so a failed or interrupted copy leaves that tool in place.
func installRecoveryTool(_ helper: URL) throws {
    let recovery = stateRoot.appendingPathComponent("RecoveryInstaller")
    let replacement = stateRoot.appendingPathComponent(".RecoveryInstaller-" + UUID().uuidString)
    defer { try? manager.removeItem(at: replacement) }
    try manager.copyItem(at: helper, to: replacement)
    try manager.setAttributes([.posixPermissions: 0o700, .ownerAccountID: 0], ofItemAtPath: replacement.path)

    guard rename(replacement.path, recovery.path) == 0 else {
        try fail("The update recovery tool is unavailable.")
    }
}

func target(_ device: String, uuid: String) throws -> URL {
    // Accept diskNsM partition names with one to three digits per component; never whole disks.
    guard device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil,
          UUID(uuidString: uuid) != nil else {
        try fail("Invalid EFI partition identity.")
    }

    var info = try plist("/usr/sbin/diskutil", ["info", "-plist", device])

    guard info["DeviceIdentifier"] as? String == device, info["DiskUUID"] as? String == uuid,
          info["Content"] as? String == "EFI",
          info["Writable"] as? Bool != false else {
        try fail("The selected EFI partition changed.")
    }

    if info["MountPoint"] as? String != nil {
        _ = try run("/usr/sbin/diskutil", ["unmount", device])
    }

    let mount = stateRoot.appendingPathComponent("EFI-" + uuid)
    try protectedDirectory(mount)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mount.path)
    _ = try run("/usr/sbin/diskutil", ["mount", "-mountPoint", mount.path, device])
    var callerOwnsMount = false
    defer {
        if !callerOwnsMount {
            // Release only our private mount; cleanup failure must preserve the verification error.
            _ = try? run("/usr/sbin/diskutil", ["unmount", mount.path])
        }
    }

    info = try plist("/usr/sbin/diskutil", ["info", "-plist", device])

    guard info["DiskUUID"] as? String == uuid, let path = info["MountPoint"] as? String,
          path == mount.path else {
        try fail("The EFI partition could not be confirmed.")
    }

    callerOwnsMount = true

    return URL(fileURLWithPath: path).appendingPathComponent("EFI/OC")
}

/// Resolve one enabled ReYogaSMC entry in an unvaulted OpenCore installation.
/// restoring permits the recorded backup name only when the live driver list is empty
/// and the matching Kernel/Add entry is still enabled. This function does not modify files.
func checkedDriver(_ oc: URL, restoring: Bool = false) throws -> URL {
    let configuration = oc.appendingPathComponent("config.plist")
    let inspection = try EFIInstallation.inspect(configuration: configuration, bundleIdentifier: "org.reyoga.ReYogaSMC")

    guard inspection.vaultMode == "Optional",
          !inspection.vaultFilesPresent
    else {
        try fail("OpenCore Vault must be updated by its owner. No files were replaced.")
    }

    if restoring && inspection.drivers.isEmpty {
        let state = try JSONDecoder().decode(
            UpdateTransaction.State.self,
            from: read(stateRoot.appendingPathComponent("Backup/state.json"))
        )

        guard state.driverName.hasSuffix(".kext"), !state.driverName.contains("/"), !state.driverName.contains("\\"),
              state.driverName != ".kext" else {
            try fail("Invalid recovery driver path.")
        }

        // OpenCore config.plist may exceed the default metadata limit; allow at most 1 MiB.
        let configuration = try PropertyListSerialization.propertyList(
            from: read(configuration, limit: InstallerLimits.configurationBytes),
            format: nil
        ) as? [String: Any]
        let entries = (configuration?["Kernel"] as? [String: Any])?["Add"] as? [[String: Any]] ?? []

        guard entries.filter({ $0["BundlePath"] as? String == state.driverName && $0["Enabled"] as? Bool == true })
            .count == 1 else {
            try fail("The recovery configuration no longer matches the backup.")
        }

        return oc.appendingPathComponent("Kexts").appendingPathComponent(state.driverName)
    }

    guard inspection.drivers.count == 1, let driver = inspection.drivers.first,
          driver.enabled else {
        try fail("Exactly one enabled ReYogaSMC entry is required.")
    }

    // This installer handles one flat kext path for Any/x86_64; other layouts require manual maintenance.
    guard driver.path.hasSuffix(".kext"), !driver.path.contains("/"),
          driver.architecture == "Any" || driver.architecture == "x86_64"
    else {
        try fail("The driver path requires manual maintenance.")
    }

    return oc.appendingPathComponent("Kexts").appendingPathComponent(driver.path)
}

/// Verify update.json/update.sig with key, then require the package size and SHA-256 to match.
/// Metadata reads use the default 64 KiB bound; package reads allow at most 256 MiB.
/// Return the verified manifest and archive bytes; no package content is executed here.
func verifiedArchive(_ stage: URL, key: Data) throws -> (manifest: UpdateManifest, archive: Data) {
    let manifest = try UpdateManifest.verified(
        read(stage.appendingPathComponent("update.json")),
        signature: read(stage.appendingPathComponent("update.sig")),
        publicKey: key
    )
    let archive = try read(stage.appendingPathComponent(manifest.package), limit: UpdateManifest.maximumPackageBytes)

    guard archive.count == manifest.bytes,
          SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
        try fail("The update package failed verification.")
    }

    return (manifest, archive)
}

// CLI: verify-archive STAGE BASE64_KEY is unprivileged. install-verified STAGE BASE64_KEY
// and restore BSD_PARTITION UUID require root; failures print one error and exit with status 1.
do {
    let arguments = CommandLine.arguments

    guard arguments.count >= 2 else {
        try fail("An installer operation is required.")
    }

    // This verification-only command is available without administrator privileges.
    if arguments[1] == "verify-archive", arguments.count == 4, let key = Data(base64Encoded: arguments[3]) {
        let stage = URL(fileURLWithPath: arguments[2])
        let verified = try verifiedArchive(stage, key: key)
        try UpdateArchive.validate(String(
            decoding: run("/usr/bin/zipinfo", ["-l", stage.appendingPathComponent(verified.manifest.package).path]),
            as: UTF8.self
        ))
        print("Verified archive " + verified.manifest.version)
        exit(0)
    }

    guard geteuid() == 0 else {
        try fail("Administrator authorization is required.")
    }

    // A 15 s app-exit deadline is checked between bounded process queries.
    let deadline = ProcessInfo.processInfo.systemUptime + 15

    while String(decoding: try run("/bin/ps", ["-ax", "-o", "comm="]), as: UTF8.self).split(separator: "\n")
        .contains(where: { $0.hasSuffix("/ReYogaSMC") || $0 == "ReYogaSMC" }) {
        guard ProcessInfo.processInfo.systemUptime < deadline
        else {
            try fail("Quit ReYogaSMC before replacing app or driver files.")
        }

        // Retry the app-exit query every 200 ms.
        usleep(200000)
    }

    try protectedDirectory(URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC"))
    try protectedDirectory(stateRoot)
    // Create a 0600 lock file on first use; nonblocking flock serializes install/restore.
    let lock = open(stateRoot.appendingPathComponent("update.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)

    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        try fail("Another update is already running.")
    }

    defer { close(lock) }
    var console = stat()

    guard stat("/dev/console", &console) == 0, console.st_uid > 0,
          let account = getpwuid(console.st_uid) else {
        try fail("No signed-in user is available.")
    }

    let home = URL(fileURLWithPath: String(cString: account.pointee.pw_dir))
    // The app writes this selection; its fields remain untrusted until all checks below succeed.
    let requestURL = home
        .appendingPathComponent("Library/Application Support/org.reyoga.ReYogaSMC/UpdateSelection.json")

    if arguments[1] == "install-verified", arguments.count == 4 {
        // Raw Ed25519 release-verification public keys contain 32 bytes.
        guard let publicKey = Data(base64Encoded: arguments[3]),
              publicKey.count == 32 else {
            try fail("The release signing key is not configured.")
        }

        let stage = URL(fileURLWithPath: arguments[2])
        let verified = try verifiedArchive(stage, key: publicKey)
        let manifest = verified.manifest, archive = verified.archive
        try UpdateTransaction.requireFreeSpace([(stateRoot, Int64(archive.count))])
        let work = stateRoot.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(
            at: work,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? manager.removeItem(at: work) }
        let file = work.appendingPathComponent("update.zip")
        try archive.write(to: file, options: .withoutOverwriting)
        let listing = String(decoding: try run("/usr/bin/zipinfo", ["-l", file.path]), as: UTF8.self)
        let expandedBytes = try UpdateArchive.validate(listing)
        try UpdateTransaction.requireFreeSpace([(stateRoot, Int64(expandedBytes))])
        let expanded = work.appendingPathComponent("expanded")
        try manager.createDirectory(at: expanded, withIntermediateDirectories: false)
        _ = try run("/usr/bin/ditto", ["-x", "-k", file.path, expanded.path])
        payloadRoot = expanded.appendingPathComponent("ReYogaSMC-Update")
        try protectedDirectory(payloadRoot)
        try installRecoveryTool(URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath())
        let input = try read(requestURL)
        let request = try JSONSerialization.jsonObject(with: input) as? [String: String] ?? [:]

        // Selection schema: partition device/UUID, Unix expiry, version/action and config hash.
        // A selection must still be valid and expire within ten minutes; language is display-only.
        guard let device = request["device"], let uuid = request["uuid"],
              let expiryText = request["expires"], let expiry = TimeInterval(expiryText), expiry.isFinite,
              expiry >= Date().timeIntervalSince1970,
              expiry <= Date().addingTimeInterval(600).timeIntervalSince1970
        else {
            try fail("No confirmed EFI target is available.")
        }

        guard device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil,
              UUID(uuidString: uuid) != nil else {
            try fail("Invalid EFI partition identity.")
        }

        let requestedLanguage = request["language"] ?? "en"
        let language = ["en", "vi", "zh-Hans", "it"].contains(requestedLanguage) ? requestedLanguage : "en"
        let resources = Bundle(
            path: payloadRoot
                .appendingPathComponent("ReYogaSMC.app/Contents/Resources/" + language + ".lproj").path
        ) ?? .main
        let prompt = renderLocalizedMessage(
            "Install app and driver on EFI %@ (%@)? Verify this target before continuing.",
            arguments: [device, uuid],
            bundle: resources
        )
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(
                    of: "\"",
                    with: "\\\""
                ) + "\""
        }

        let yes = resources.localizedString(forKey: "Continue", value: "Continue", table: nil)
        let cancel = resources.localizedString(forKey: "Cancel", value: "Cancel", table: nil)
        let script = "display dialog " + quoted(prompt) + " with title \"ReYogaSMC\" buttons {" + quoted(cancel) +
            ", " +
            quoted(yes) + "} default button 2 cancel button 1 with icon caution"
        // Cancel makes osascript exit nonzero; the user gets 10 minutes to answer.
        do {
            _ = try run(
                "/bin/launchctl",
                [
                    "asuser",
                    String(console.st_uid),
                    "/usr/bin/sudo",
                    "-u",
                    "#" + String(console.st_uid),
                    "/usr/bin/osascript",
                    "-e",
                    script
                ],
                timeout: 600
            )
        } catch {
            try fail("The installation was not confirmed.")
        }
        let oc = try target(device, uuid: uuid)
        defer { _ = try? run("/usr/sbin/diskutil", ["unmount", device]) }
        let driver = try checkedDriver(oc, restoring: true)
        // Bind the root operation to the exact config.plist confirmed by the app.
        let configHash = SHA256.hash(data: try read(
            oc.appendingPathComponent("config.plist"),
            limit: InstallerLimits.configurationBytes
        ))
        .map { String(
            format: "%02x",
            $0
        ) }.joined()

        guard request["configurationHash"] == configHash
        else {
            try fail("OpenCore configuration changed after confirmation.")
        }

        let journal = stateRoot.appendingPathComponent("Backup/state.json")

        if manager.fileExists(atPath: journal.path) {
            let state = try JSONDecoder().decode(UpdateTransaction.State.self, from: read(journal))

            // installed/restored are settled; backing-up has not replaced the live pair.
            // Interrupted replacement phases recover the previous pair before accepting a new install.
            if !["installed", "restored", "backing-up"].contains(state.phase) {
                try UpdateTransaction.apply(
                    payload: .init(version: "", appHash: "", driverHash: ""),
                    app: payloadRoot,
                    driver: payloadRoot,
                    installedApp: URL(fileURLWithPath: "/Applications/ReYogaSMC.app"),
                    installedDriver: driver,
                    stateFolder: stateRoot.appendingPathComponent("Backup"),
                    partition: uuid,
                    rollback: true
                )
                _ = try run("/usr/sbin/diskutil", ["unmount", device])
                try fail(resources.localizedString(
                    forKey: "Previous version restored. Restart before using driver controls.",
                    value: nil,
                    table: nil
                ))
            }
        }

        let payload = try JSONDecoder().decode(
            UpdateTransaction.Payload.self,
            from: read(payloadRoot.appendingPathComponent("payload.json"))
        )
        let app = URL(fileURLWithPath: "/Applications/ReYogaSMC.app")
        let incoming = payloadRoot.appendingPathComponent("ReYogaSMC.app")
        let previousTeam = try team(app), incomingTeam = try team(incoming)
        // ReYogaUpdatePublicKey is the base64 release-trust key embedded in both app bundles.
        let installedKey = Bundle(url: app)?.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String ?? ""
        let incomingPrerelease = Bundle(url: incoming)?
            .object(forInfoDictionaryKey: "ReYogaPrereleaseTag") as? String ?? ""
        let incomingKey = Bundle(url: incoming)?.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String ?? ""

        // Signed packages carry stable releases only; a tagged build would install under the stable version.
        guard previousTeam == nil || previousTeam == incomingTeam,
              incomingPrerelease.isEmpty,
              Data(base64Encoded: installedKey) == publicKey,
              Data(base64Encoded: incomingKey) == publicKey,
              payload.version == manifest.version,
              Bundle(url: incoming)?.bundleIdentifier == "org.reyoga.ReYogaSMC",
              Bundle(url: incoming)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == payload
                  .version else {
            try fail("The application update identity is invalid.")
        }

        let driverInfo = payloadRoot.appendingPathComponent("ReYogaSMC.kext/Contents/Info.plist")
        let metadata = try PropertyListSerialization.propertyList(from: read(driverInfo), format: nil) as? [String: Any]

        guard metadata?["CFBundleIdentifier"] as? String == "org.reyoga.ReYogaSMC",
              metadata?["CFBundleVersion"] as? String == payload.version
        else {
            try fail("The driver update identity is invalid.")
        }

        let installed = Bundle(url: app)
        let currentVersion = installed?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

        guard request["version"] == payload.version,
              request["action"] == "install" else {
            try fail("The installer selection does not match this package.")
        }

        guard packageReplaces(
            version: payload.version,
            prerelease: incomingPrerelease,
            installedVersion: currentVersion,
            installedPrerelease: installed?.object(forInfoDictionaryKey: "ReYogaPrereleaseTag") as? String ?? ""
        ) else {
            try fail("The update is not newer than the installed application.")
        }

        try UpdateTransaction.apply(
            payload: payload,
            app: incoming,
            driver: payloadRoot.appendingPathComponent("ReYogaSMC.kext"),
            installedApp: app,
            installedDriver: driver,
            stateFolder: stateRoot.appendingPathComponent("Backup"),
            partition: uuid
        )
        try? manager.removeItem(at: requestURL)
        print("installed")
    } else if arguments[1] == "restore", arguments.count == 4 {
        let oc = try target(arguments[2], uuid: arguments[3])
        defer { _ = try? run("/usr/sbin/diskutil", ["unmount", arguments[2]]) }
        let driver = try checkedDriver(oc, restoring: true)
        try UpdateTransaction.apply(
            payload: .init(version: "", appHash: "", driverHash: ""),
            app: payloadRoot,
            driver: payloadRoot,
            installedApp: URL(fileURLWithPath: "/Applications/ReYogaSMC.app"),
            installedDriver: driver,
            stateFolder: stateRoot.appendingPathComponent("Backup"),
            partition: arguments[3],
            rollback: true
        )
        print("restored")
    } else {
        try fail("Invalid installer operation.")
    }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}
