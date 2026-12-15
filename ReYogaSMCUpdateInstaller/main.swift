import Foundation
import Security
import CryptoKit
import Darwin

// A one-shot package coordinator. It installs no daemon and accepts no shell commands.
let manager = FileManager.default
let stateRoot = URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC/Update")
var payloadRoot = URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC/UpdatePayload")

func fail(_ message: String) throws -> Never { throw SupportError.message(message) }

func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 60) throws -> Data {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: directory) }
    let file = directory.appendingPathComponent("output")
    guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { try fail("Cannot create installer output.") }
    let output = try FileHandle(forWritingTo: file)
    defer { try? output.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "HOME": "/var/root"]
    process.standardOutput = output; process.standardError = output; process.standardInput = FileHandle.nullDevice
    try process.run()
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while process.isRunning {
        let bytes = (try manager.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        if ProcessInfo.processInfo.systemUptime >= deadline || bytes > 1048576 {
            process.terminate(); usleep(100000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit(); try fail("The installer command exceeded its limit.")
        }
        usleep(50000)
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { try fail("Installer command failed: " + path) }
    return try Data(contentsOf: file)
}

func plist(_ path: String, _ arguments: [String]) throws -> [String: Any] {
    guard let value = try PropertyListSerialization.propertyList(from: run(path, arguments), format: nil) as? [String: Any] else {
        try fail("Invalid installer response.")
    }
    return value
}

func read(_ file: URL, limit: Int = 65536) throws -> Data {
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { try fail("Cannot read update input.") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit,
          let data = try handle.read(upToCount: limit + 1), data.count == Int(info.st_size) else { try fail("Invalid update input.") }
    return data
}

func protectedDirectory(_ directory: URL) throws {
    if !manager.fileExists(atPath: directory.path) {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    }
    let attributes = try manager.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == 0,
          ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0,
          directory.resolvingSymlinksInPath().path == directory.path else { try fail("Unsafe installer state directory.") }
}

func team(_ app: URL) throws -> String? {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code = code,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess else {
        try fail("Cannot verify the application signature.")
    }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { try fail("Cannot verify the application signature.") }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}

func target(_ device: String, uuid: String) throws -> URL {
    guard device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil, UUID(uuidString: uuid) != nil else {
        try fail("Invalid EFI partition identity.")
    }
    var info = try plist("/usr/sbin/diskutil", ["info", "-plist", device])
    guard info["DeviceIdentifier"] as? String == device, info["DiskUUID"] as? String == uuid,
          info["Content"] as? String == "EFI", info["Writable"] as? Bool != false else { try fail("The selected EFI partition changed.") }
    if info["MountPoint"] as? String != nil { _ = try run("/usr/sbin/diskutil", ["unmount", device]) }
    let mount = stateRoot.appendingPathComponent("EFI-" + uuid)
    try protectedDirectory(mount)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mount.path)
    _ = try run("/usr/sbin/diskutil", ["mount", "-mountPoint", mount.path, device])
    info = try plist("/usr/sbin/diskutil", ["info", "-plist", device])
    guard info["DiskUUID"] as? String == uuid, let path = info["MountPoint"] as? String, path == mount.path else { try fail("The EFI partition could not be confirmed.") }
    return URL(fileURLWithPath: path).appendingPathComponent("EFI/OC")
}

func checkedDriver(_ oc: URL, restoring: Bool = false) throws -> URL {
    let configuration = oc.appendingPathComponent("config.plist")
    let inspection = try EFIInstallation.inspect(configuration: configuration, bundleIdentifier: "org.reyoga.ReYogaSMC")
    guard inspection.vaultMode == "Optional", !inspection.vaultFilesPresent else { try fail("OpenCore Vault must be updated by its owner. No files were replaced.") }
    if restoring && inspection.drivers.isEmpty {
        let state = try JSONDecoder().decode(UpdateTransaction.State.self, from: read(stateRoot.appendingPathComponent("Backup/state.json")))
        guard state.driverName.hasSuffix(".kext"), !state.driverName.contains("/"), !state.driverName.contains("\\"),
              state.driverName != ".kext" else { try fail("Invalid recovery driver path.") }
        let configuration = try PropertyListSerialization.propertyList(from: read(configuration, limit: 1048576), format: nil) as? [String: Any]
        let entries = (configuration?["Kernel"] as? [String: Any])?["Add"] as? [[String: Any]] ?? []
        guard entries.filter({ $0["BundlePath"] as? String == state.driverName && $0["Enabled"] as? Bool == true }).count == 1 else { try fail("The recovery configuration no longer matches the backup.") }
        return oc.appendingPathComponent("Kexts").appendingPathComponent(state.driverName)
    }
    guard inspection.drivers.count == 1, let driver = inspection.drivers.first, driver.enabled else { try fail("Exactly one enabled ReYogaSMC entry is required.") }
    guard driver.path.hasSuffix(".kext"), !driver.path.contains("/"),
          driver.architecture == "Any" || driver.architecture == "x86_64" else { try fail("The driver path requires manual maintenance.") }
    return oc.appendingPathComponent("Kexts").appendingPathComponent(driver.path)
}

func verifiedArchive(_ stage: URL, key: Data) throws -> (manifest: UpdateManifest, archive: Data) {
    let manifest = try UpdateManifest.verified(read(stage.appendingPathComponent("update.json")),
        signature: read(stage.appendingPathComponent("update.sig")), publicKey: key)
    let archive = try read(stage.appendingPathComponent(manifest.package), limit: 268435456)
    guard archive.count == manifest.bytes, SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
        try fail("The update package failed verification.")
    }
    return (manifest, archive)
}

do {
    let arguments = CommandLine.arguments
    guard arguments.count >= 2 else { try fail("An installer operation is required.") }
    if arguments[1] == "verify-archive", arguments.count == 4, let key = Data(base64Encoded: arguments[3]) {
        let stage = URL(fileURLWithPath: arguments[2])
        let verified = try verifiedArchive(stage, key: key)
        try UpdateArchive.validate(String(decoding: run("/usr/bin/zipinfo", ["-l", stage.appendingPathComponent(verified.manifest.package).path]), as: UTF8.self))
        print("Verified archive " + verified.manifest.version)
        exit(0)
    }
    guard geteuid() == 0 else { try fail("Administrator authorization is required.") }
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    while String(decoding: try run("/bin/ps", ["-ax", "-o", "comm="]), as: UTF8.self).split(separator: "\n").contains(where: { $0.hasSuffix("/ReYogaSMC") || $0 == "ReYogaSMC" }) {
        guard ProcessInfo.processInfo.systemUptime < deadline else { try fail("Quit ReYogaSMC before replacing app or driver files.") }
        usleep(200000)
    }
    try protectedDirectory(URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC"))
    try protectedDirectory(stateRoot)
    let lock = open(stateRoot.appendingPathComponent("update.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { try fail("Another update is already running.") }
    defer { close(lock) }
    var console = stat()
    guard stat("/dev/console", &console) == 0, console.st_uid > 0, let account = getpwuid(console.st_uid) else { try fail("No signed-in user is available.") }
    let home = URL(fileURLWithPath: String(cString: account.pointee.pw_dir))
    let requestURL = home.appendingPathComponent("Library/Application Support/org.reyoga.ReYogaSMC/UpdateSelection.json")
    if arguments[1] == "install-verified", arguments.count == 4 {
        guard let publicKey = Data(base64Encoded: arguments[3]), publicKey.count == 32 else { try fail("The release signing key is not configured.") }
        let stage = URL(fileURLWithPath: arguments[2])
        let verified = try verifiedArchive(stage, key: publicKey)
        let manifest = verified.manifest, archive = verified.archive
        let work = stateRoot.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: work) }
        let file = work.appendingPathComponent("update.zip")
        try archive.write(to: file, options: .withoutOverwriting)
        let listing = String(decoding: try run("/usr/bin/zipinfo", ["-l", file.path]), as: UTF8.self)
        try UpdateArchive.validate(listing)
        let expanded = work.appendingPathComponent("expanded")
        try manager.createDirectory(at: expanded, withIntermediateDirectories: false)
        _ = try run("/usr/bin/ditto", ["-x", "-k", file.path, expanded.path])
        payloadRoot = expanded.appendingPathComponent("ReYogaSMC-Update")
        try protectedDirectory(payloadRoot)
        let currentHelper = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let recovery = stateRoot.appendingPathComponent("RecoveryInstaller")
        let replacement = stateRoot.appendingPathComponent(".RecoveryInstaller-" + UUID().uuidString)
        try manager.copyItem(at: currentHelper, to: replacement)
        try manager.setAttributes([.posixPermissions: 0o700, .ownerAccountID: 0], ofItemAtPath: replacement.path)
        if manager.fileExists(atPath: recovery.path) { try manager.removeItem(at: recovery) }
        try manager.moveItem(at: replacement, to: recovery)
        let input = try read(requestURL)
        let request = try JSONSerialization.jsonObject(with: input) as? [String: String] ?? [:]
        guard let device = request["device"], let uuid = request["uuid"],
              let expiryText = request["expires"], let expiry = TimeInterval(expiryText), expiry.isFinite,
              expiry >= Date().timeIntervalSince1970, expiry <= Date().addingTimeInterval(600).timeIntervalSince1970 else { try fail("No confirmed EFI target is available.") }
        guard device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil,
              UUID(uuidString: uuid) != nil else { try fail("Invalid EFI partition identity.") }
        let requestedLanguage = request["language"] ?? "en"
        let language = ["en", "vi", "zh-Hans"].contains(requestedLanguage) ? requestedLanguage : "en"
        let resources = Bundle(path: payloadRoot.appendingPathComponent("ReYogaSMC.app/Contents/Resources/" + language + ".lproj").path) ?? .main
        let prompt = renderLocalizedMessage("Install app and driver on EFI %@ (%@)? Verify this target before continuing.", arguments: [device, uuid], bundle: resources)
        func quoted(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let yes = resources.localizedString(forKey: "Continue", value: "Continue", table: nil)
        let cancel = resources.localizedString(forKey: "Cancel", value: "Cancel", table: nil)
        let script = "display dialog " + quoted(prompt) + " with title \"ReYogaSMC\" buttons {" + quoted(cancel) + ", " + quoted(yes) + "} default button 2 cancel button 1 with icon caution"
        _ = try run("/bin/launchctl", ["asuser", String(console.st_uid), "/usr/bin/sudo", "-u", "#" + String(console.st_uid), "/usr/bin/osascript", "-e", script])
        let oc = try target(device, uuid: uuid)
        defer { _ = try? run("/usr/sbin/diskutil", ["unmount", device]) }
        let driver = try checkedDriver(oc, restoring: true)
        let configHash = SHA256.hash(data: try read(oc.appendingPathComponent("config.plist"), limit: 1048576)).map { String(format: "%02x", $0) }.joined()
        guard request["configurationHash"] == configHash else { try fail("OpenCore configuration changed after confirmation.") }
        let journal = stateRoot.appendingPathComponent("Backup/state.json")
        if manager.fileExists(atPath: journal.path) {
            let state = try JSONDecoder().decode(UpdateTransaction.State.self, from: read(journal))
            if !["installed", "restored", "backing-up"].contains(state.phase) {
                try UpdateTransaction.apply(payload: .init(version: "", appHash: "", driverHash: ""), app: payloadRoot, driver: payloadRoot,
                                            installedApp: URL(fileURLWithPath: "/Applications/ReYogaSMC.app"), installedDriver: driver,
                                            stateFolder: stateRoot.appendingPathComponent("Backup"), partition: uuid, rollback: true)
                _ = try run("/usr/sbin/diskutil", ["unmount", device])
                try fail(resources.localizedString(forKey: "Previous version restored. Restart before using driver controls.", value: nil, table: nil))
            }
        }
        let payload = try JSONDecoder().decode(UpdateTransaction.Payload.self, from: read(payloadRoot.appendingPathComponent("payload.json")))
        let app = URL(fileURLWithPath: "/Applications/ReYogaSMC.app")
        let incoming = payloadRoot.appendingPathComponent("ReYogaSMC.app")
        let previousTeam = try team(app), incomingTeam = try team(incoming)
        let installedKey = Bundle(url: app)?.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String ?? ""
        let incomingKey = Bundle(url: incoming)?.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String ?? ""
        guard previousTeam == nil || previousTeam == incomingTeam,
              Data(base64Encoded: installedKey) == publicKey,
              Data(base64Encoded: incomingKey) == publicKey,
              payload.version == manifest.version,
              Bundle(url: incoming)?.bundleIdentifier == "org.reyoga.ReYogaSMC",
              Bundle(url: incoming)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == payload.version else { try fail("The application update identity is invalid.") }
        let driverInfo = payloadRoot.appendingPathComponent("ReYogaSMC.kext/Contents/Info.plist")
        let metadata = try PropertyListSerialization.propertyList(from: read(driverInfo), format: nil) as? [String: Any]
        guard metadata?["CFBundleIdentifier"] as? String == "org.reyoga.ReYogaSMC",
              metadata?["CFBundleVersion"] as? String == payload.version else { try fail("The driver update identity is invalid.") }
        let currentVersion = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard request["version"] == payload.version, request["action"] == "install" else { try fail("The installer selection does not match this package.") }
        guard payload.version.compare(currentVersion, options: .numeric) == .orderedDescending else { try fail("The update is not newer than the installed application.") }
        try UpdateTransaction.apply(payload: payload, app: incoming, driver: payloadRoot.appendingPathComponent("ReYogaSMC.kext"),
                                    installedApp: app, installedDriver: driver, stateFolder: stateRoot.appendingPathComponent("Backup"), partition: uuid)
        try? manager.removeItem(at: requestURL)
        print("installed")
    } else if arguments[1] == "restore", arguments.count == 4 {
        let oc = try target(arguments[2], uuid: arguments[3])
        defer { _ = try? run("/usr/sbin/diskutil", ["unmount", arguments[2]]) }
        let driver = try checkedDriver(oc, restoring: true)
        try UpdateTransaction.apply(payload: .init(version: "", appHash: "", driverHash: ""), app: payloadRoot, driver: payloadRoot,
                                    installedApp: URL(fileURLWithPath: "/Applications/ReYogaSMC.app"), installedDriver: driver,
                                    stateFolder: stateRoot.appendingPathComponent("Backup"), partition: arguments[3], rollback: true)
        print("restored")
    } else { try fail("Invalid installer operation.") }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}
