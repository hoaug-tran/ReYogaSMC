// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Combine
import AppKit
import CryptoKit

/// Coordinates update discovery, bounded downloads, verification and installer handoff.
/// Published state belongs to the main thread, and `status` always holds localized text.
/// A new operation or cancel() invalidates pending work through `generation`.
final class UpdateCoordinator: NSObject, ObservableObject, URLSessionDownloadDelegate {
    struct Partition: Identifiable {
        let device: String
        let uuid: String
        /// OpenCore reported this partition as the one it booted from.
        let booted: Bool
        var id: String {
            uuid
        }
    }

    /// Package download progress. Speed stays nil until it has been measured.
    struct Transfer: Equatable {
        let receivedBytes: Int64
        let totalBytes: Int64
        let bytesPerSecond: Double?

        var fraction: Double {
            Double(receivedBytes) / Double(max(1, totalBytes))
        }

        var secondsRemaining: Double? {
            guard let speed = bytesPerSecond, speed > 0 else {
                return nil
            }

            return Double(max(0, totalBytes - receivedBytes)) / speed
        }
    }

    /// Network, storage and timing policy for one update.
    private enum Policy {
        /// A transfer that receives nothing for this long counts as stalled and is retried.
        static let stallSeconds: TimeInterval = 60
        /// Upper bound for one package download attempt on a slow connection.
        static let downloadSeconds: TimeInterval = 3600
        /// Delays before each automatic retry of a transient failure. Downloads resume from the bytes received.
        static let retryDelays: [TimeInterval] = [2, 5, 15]
        /// The download, its staged copy and the installer's extracted payload.
        static let packageCopies: Int64 = 3
        /// Speed is measured at most this often and smoothed so a burst does not swing the estimate.
        static let speedSampleSeconds: TimeInterval = 0.5
        static let speedSmoothing = 0.3
        static let stagePrefix = "ReYogaUpdate-"
        static let installedApp = "/Applications/ReYogaSMC.app"
        /// GPT partition GUID in OpenCore's boot-path variable, for example HD(1,GPT,<GUID>,0x28,0x64000).
        static let bootPathVariable = "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:boot-path"
    }

    /// An HTTP answer other than success, kept apart from transport errors so retries can tell them apart.
    private struct HTTPStatusError: Error {
        let code: Int
        let rateLimitReset: Date?
        let rateLimited: Bool
    }

    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var partitions: [Partition] = []
    @Published private(set) var preparedVersion = ""
    @Published private(set) var transfer: Transfer?
    @Published private(set) var canCancel = true
    /// A failed download can continue from its received bytes, or start again from the verified manifest.
    @Published private(set) var canResume = false
    private var manifest: UpdateManifest?
    private var package: URL?
    private var packageSource: URL?
    private var stage: URL?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var resumeData: Data?
    private var retryAttempt = 0
    private var retryWork: DispatchWorkItem?
    private var activity: NSObjectProtocol?
    private var speedSample: (time: TimeInterval, bytes: Int64)?
    private var generation: UInt64 = 0
    private var handedToInstaller = false
    private var cancellation: OperationCancellation?
    private let queue = DispatchQueue(label: "org.reyoga.update", qos: .utility)

    var configured: Bool {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String,
              Data(base64Encoded: text)?.count == 32 else {
            return false
        }

        return true
    }

    #if DEBUG
        /// Review fixtures render from the build folder but show the controls of an installed copy.
        private var previewInstalled = false
    #endif

    /// The signed installer replaces /Applications/ReYogaSMC.app, so a copy elsewhere cannot update itself.
    var installedInApplications: Bool {
        #if DEBUG
            if previewInstalled {
                return true
            }
        #endif

        return Bundle.main.bundleURL.standardizedFileURL.path == Policy.installedApp
    }

    func discoverPartitions() {
        guard !busy else {
            return
        }

        busy = true
        status = localizedMessage("Looking for EFI partitions...")
        let cancellation = beginOperation()
        generation &+= 1
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            let result = Result { () -> [Partition] in
                try cancellation.check()
                let data = try self.command("/usr/sbin/diskutil", ["list", "-plist", "physical"])
                let list = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                let disks = list?["AllDisksAndPartitions"] as? [[String: Any]] ?? []
                let booted = self.bootedPartitionUUID()
                var result: [Partition] = []
                var seen = Set<String>()
                let deadline = ProcessInfo.processInfo.systemUptime + 30

                for disk in disks.prefix(128) {
                    for entry in (disk["Partitions"] as? [[String: Any]] ?? []).prefix(128)
                        where entry["Content"] as? String == "EFI" {
                        guard let device = entry["DeviceIdentifier"] as? String,
                              device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil
                        else {
                            continue
                        }

                        guard result.count < 32, ProcessInfo.processInfo.systemUptime < deadline else {
                            throw SupportError.message("EFI discovery exceeded its limit.")
                        }

                        let info = try self.diskInfo(device)
                        try cancellation.check()

                        if let uuid = info["DiskUUID"] as? String, UUID(uuidString: uuid) != nil,
                           seen.insert(uuid).inserted {
                            result.append(Partition(
                                device: device,
                                uuid: uuid,
                                booted: uuid.caseInsensitiveCompare(booted ?? "") == .orderedSame
                            ))
                        }
                    }
                }

                return result
            }

            DispatchQueue.main.async {
                guard generation == self.generation else {
                    return
                }

                self.busy = false

                switch result {
                case .success(let found):
                    self.partitions = found

                    if found.isEmpty {
                        self.status = localizedMessage("No EFI partitions found.")
                    } else if found.contains(where: \.booted) {
                        self.status = localizedMessage("The EFI partition OpenCore started from is selected.")
                    } else {
                        self.status = localizedMessage("Select the EFI partition used by OpenCore.")
                    }
                case .failure(let error):
                    self.status = Self.describe(error)
                }
            }
        }
    }

    func prepare() {
        guard !busy, configured,
              let repository = ReleaseService.repositoryPage(
                  Bundle.main.object(forInfoDictionaryKey: "ReYogaRepositoryURL") as? String
              ),
              let keyText = Bundle.main.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String,
              let key = Data(base64Encoded: keyText) else {
            return
        }

        guard installedInApplications else {
            status = localizedMessage("Move ReYogaSMC to Applications before updating the app and driver.")

            return
        }

        busy = true
        status = localizedMessage("Checking the latest release...")
        preparedVersion = ""
        package = nil
        packageSource = nil
        manifest = nil
        resumeData = nil
        canResume = false
        removeStage()
        let cancellation = beginOperation()
        generation &+= 1
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            do {
                self.removeAbandonedStages()
                try cancellation.check()

                // Signed installation accepts stable releases only: GitHub's latest release is never a draft or
                // a prerelease, and the installer's version contract has no prerelease label. These github.com
                // downloads do not count against the API limit shared by everyone behind one public address.
                func signedFile(_ name: String, limit: Int) throws -> Data {
                    do {
                        return try self.fetchRetrying(
                            repository.appendingPathComponent("releases/latest/download/" + name),
                            limit: limit,
                            cancellation: cancellation
                        )
                    } catch let status as HTTPStatusError where status.code == 404 {
                        throw SupportError.message("This release has no signed installer.")
                    }
                }

                let data = try signedFile("update.json", limit: UpdateManifest.maximumManifestBytes)
                let signature = try signedFile("update.sig", limit: 64)
                let manifest = try UpdateManifest.verified(data, signature: signature, publicKey: key)
                let current = ReleaseService.installedVersion() ?? "0"

                guard ReleaseService.isNewerVersion(manifest.version, than: current)
                else {
                    throw SupportError.message("No newer signed installer is available.")
                }

                // The tag of the release the verified manifest belongs to, so a later release cannot replace it.
                let source = repository.appendingPathComponent(
                    "releases/download/v" + manifest.version + "/" + manifest.package
                )
                let temporary = FileManager.default.temporaryDirectory
                try UpdateTransaction.requireFreeSpace([(temporary, Int64(manifest.bytes) * Policy.packageCopies)])
                let folder = temporary.appendingPathComponent(Policy.stagePrefix + UUID().uuidString)
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
                try data.write(to: folder.appendingPathComponent("update.json"), options: .atomic)
                try signature.write(to: folder.appendingPathComponent("update.sig"), options: .atomic)
                DispatchQueue.main.async {
                    guard self.generation == generation else {
                        try? FileManager.default.removeItem(at: folder)

                        return
                    }

                    self.stage = folder
                    self.manifest = manifest
                    self.packageSource = source
                    self.retryAttempt = 0
                    self.startDownload()
                }
            } catch {
                DispatchQueue.main.async {
                    if self.generation == generation {
                        self.finish(error)
                    }
                }
            }
        }
    }

    /// Continue a failed download from its received bytes, or start it again when the server gave no resume data.
    func resumeDownload() {
        guard !busy, canResume, manifest != nil, packageSource != nil, stage != nil else {
            return
        }

        busy = true
        canResume = false
        _ = beginOperation()
        generation &+= 1
        retryAttempt = 0
        startDownload()
    }

    func launchInstaller(partition: Partition) {
        guard !busy, package != nil, let manifest = manifest, let stage = stage else {
            return
        }

        guard installedInApplications else {
            status = localizedMessage("Move ReYogaSMC to Applications before updating the app and driver.")

            return
        }

        busy = true
        status = localizedMessage("Checking installation target...")
        let cancellation = beginOperation()
        let deadline = Date().addingTimeInterval(300).timeIntervalSince1970
        generation &+= 1
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            do {
                try cancellation.check()
                let info = try self.diskInfo(partition.device)

                guard info["DiskUUID"] as? String == partition.uuid, info["Content"] as? String == "EFI",
                      let path = info["MountPoint"] as? String else {
                    throw SupportError
                        .message("Mount the selected EFI partition in Disk Utility, then retry. No files were changed.")
                }

                let config = URL(fileURLWithPath: path).appendingPathComponent("EFI/OC/config.plist")
                let inspection = try EFIInstallation.inspect(
                    configuration: config,
                    bundleIdentifier: ReYogaConstants.suiteName
                )

                guard inspection.vaultMode == "Optional", !inspection.vaultFilesPresent,
                      inspection.drivers.count == 1, inspection.drivers.first?.enabled == true else {
                    throw SupportError
                        .message("The EFI target requires manual review. Check Vault and the enabled driver entry.")
                }

                let hash = try EFIInstallation.configurationHash(config)
                let folder = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/org.reyoga.ReYogaSMC")
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let language = Bundle.main.preferredLocalizations.first ?? "en"
                let request = [
                    "device": partition.device,
                    "uuid": partition.uuid,
                    "configurationHash": hash,
                    "action": "install",
                    "version": manifest.version,
                    "expires": String(deadline),
                    "language": language
                ]
                try JSONSerialization.data(withJSONObject: request).write(
                    to: folder.appendingPathComponent("UpdateSelection.json"),
                    options: .atomic
                )

                guard let publicKey = Bundle.main.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String,
                      Data(base64Encoded: publicKey)?.count == 32,
                      let helper = Bundle.main.url(forAuxiliaryExecutable: "org.reyoga.ReYogaSMC.UpdateInstaller")
                else {
                    throw SupportError.message("The update recovery tool is unavailable.")
                }

                let helperData = try Data(contentsOf: helper, options: .mappedIfSafe)

                guard helperData.count <= 16 * 1024 * 1024
                else {
                    throw SupportError.message("The update recovery tool is unavailable.")
                }

                let helperHash = SHA256.hash(data: helperData).map { String(format: "%02x", $0) }.joined()
                try cancellation.check()
                func shell(_ value: String) -> String {
                    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
                }

                let operation =
                    "set -eu; umask 077; work=$(/usr/bin/mktemp -d /private/var/tmp/ReYogaInstall.XXXXXXXX); trap '/bin/rm -rf \"$work\"' EXIT; " +
                    "/usr/bin/install -m 700 " + shell(helper.path) + " \"$work/installer\"; " +
                    "test \"$(/usr/bin/shasum -a 256 \"$work/installer\" | /usr/bin/cut -d ' ' -f 1)\" = " +
                    shell(helperHash) + "; " +
                    "\"$work/installer\" install-verified " + shell(stage.path) + " " + shell(publicKey)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [
                    "-e",
                    Self.handoffScript(
                        operation,
                        success: localizedMessage("Update installed. Restart to load the new driver.")
                    )
                ]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                DispatchQueue.main.async {
                    guard generation == self.generation else {
                        return
                    }

                    do {
                        try process.run()
                        self.handedToInstaller = true
                        self.canCancel = false
                        NSApp.terminate(nil)
                    } catch {
                        self.finish(error)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if generation == self.generation {
                        self.finish(error)
                    }
                }
            }
        }
    }

    func cancel() {
        guard !handedToInstaller, canCancel else {
            return
        }

        cancellation?.cancel()
        cancellation = nil
        generation &+= 1
        releaseTransfer()
        resumeData = nil
        canResume = false
        preparedVersion = ""
        package = nil
        busy = false
        status = localizedMessage("Update cancelled")
        removeStage()
    }

    func restore(_ partition: Partition) {
        guard !busy, partition.device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil,
              UUID(uuidString: partition.uuid) != nil else {
            return
        }

        busy = true
        generation &+= 1
        let cancellation = beginOperation()
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            do {
                try cancellation.check()
                let tool = "/Library/Application Support/ReYogaSMC/Update/RecoveryInstaller"
                var ancestor = URL(fileURLWithPath: tool).deletingLastPathComponent()

                while ancestor.path != "/" {
                    let value = try FileManager.default.attributesOfItem(atPath: ancestor.path)

                    guard value[.type] as? FileAttributeType == .typeDirectory,
                          (value[.ownerAccountID] as? NSNumber)?.intValue == 0,
                          ((value[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0 else {
                        throw SupportError.message("No trusted update recovery tool is installed.")
                    }

                    ancestor.deleteLastPathComponent()
                }

                let attributes = try FileManager.default.attributesOfItem(atPath: tool)

                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0,
                      ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0 else {
                    throw SupportError.message("No trusted update recovery tool is installed.")
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [
                    "-e",
                    Self.handoffScript(
                        "'" + tool + "' restore " + partition.device + " " + partition.uuid,
                        success: localizedMessage("Previous version restored. Restart before using driver controls.")
                    )
                ]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                DispatchQueue.main.async {
                    guard generation == self.generation else {
                        return
                    }

                    do {
                        try process.run()
                        self.handedToInstaller = true
                        self.canCancel = false
                        NSApp.terminate(nil)
                    } catch {
                        self.finish(error)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if generation == self.generation {
                        self.finish(error)
                    }
                }
            }
        }
    }

    /// AppleScript that runs the privileged operation after ReYogaSMC quits, reports the outcome and opens the app
    /// again, whether the operation succeeded, failed or the administrator prompt was cancelled.
    static func handoffScript(_ operation: String, success: String) -> String {
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") +
                "\""
        }

        let button = quoted(localizedMessage("OK"))

        return "try\ndo shell script " + quoted(operation) + " with administrator privileges\n" +
            "display dialog " + quoted(success) + " with title \"ReYogaSMC\" buttons {" + button +
            "} default button 1\n" +
            "on error message number code\n" +
            "if code is not -128 then display dialog message with title \"ReYogaSMC\" buttons {" + button +
            "} default button 1 with icon caution\n" +
            "end try\n" +
            "do shell script \"/usr/bin/open " + Policy.installedApp + "\""
    }

    #if DEBUG
        /// Review fixture for one update state. It starts no network, disk or installer work.
        static func preview(_ state: String) -> UpdateCoordinator {
            let updater = UpdateCoordinator()
            let bytes: Int64 = 3_144_080
            updater.previewInstalled = true

            switch state {
            case "download":
                updater.busy = true
                updater.transfer = Transfer(receivedBytes: 1_887_436, totalBytes: bytes, bytesPerSecond: 412_000)
                updater.status = localizedMessage(
                    "Downloading %@ (%@)...",
                    "2.2.3",
                    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                )
            case "retry":
                updater.busy = true
                updater.status = localizedMessage(
                    "Connection interrupted. Retrying in %@ s (attempt %@ of %@)...",
                    "5",
                    "2",
                    "3"
                )
            case "resume":
                updater.canResume = true
                updater.status = localizedMessage(
                    "The connection to GitHub was lost. Try again or resume the download."
                )
            default:
                updater.preparedVersion = "2.2.3"
                updater.partitions = [
                    Partition(device: "disk0s1", uuid: "0F2C6A91-5B7E-4D1A-9C3B-2E8F7A6D4C10", booted: true),
                    Partition(device: "disk2s1", uuid: "7B1E4D52-3A9C-4F6E-8D2B-91C0E5A7F384", booted: false)
                ]
                updater.status = localizedMessage("The EFI partition OpenCore started from is selected.")
            }

            return updater
        }
    #endif

    static var pendingVersion: String? {
        guard let state = updateState, state.phase == "installed" else {
            return nil
        }

        return state.version
    }

    /// The installed update whose driver still waits for a restart. When the app was replaced by hand afterwards,
    /// the journal describes an older pair and says nothing about the driver.
    static func pendingRestart(installed: String?, app: String, driver: String) -> String? {
        installed == app && driver != app ? installed : nil
    }

    static var recoveryAvailable: Bool {
        updateState?.canRestore == true
    }

    private static var updateState: UpdateTransaction.State? {
        try? UpdateTransaction
            .readState(URL(fileURLWithPath: "/Library/Application Support/ReYogaSMC/Update/Backup/state.json"))
    }

    func mount(_ partition: Partition) {
        guard !busy,
              partition.device.range(of: "^disk[0-9]{1,3}s[0-9]{1,3}$", options: .regularExpression) != nil
        else {
            return
        }

        busy = true
        status = localizedMessage("Mounting selected EFI...")
        let cancellation = beginOperation()
        canCancel = false
        generation &+= 1
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            do {
                try cancellation.check()
                let before = try self.diskInfo(partition.device)

                guard before["DiskUUID"] as? String == partition.uuid,
                      before["Content"] as? String == "EFI"
                else {
                    throw SupportError.message("The selected EFI partition changed.")
                }

                let script = "do shell script \"/usr/sbin/diskutil mount " + partition.device + "\" with administrator privileges"
                defer { returnFocusAfterAdministratorPrompt() }
                _ = try self.command("/usr/bin/osascript", ["-e", script])
                let after = try self.diskInfo(partition.device)

                guard after["DiskUUID"] as? String == partition.uuid,
                      after["MountPoint"] as? String != nil
                else {
                    throw SupportError.message("The EFI partition could not be confirmed.")
                }

                DispatchQueue.main.async {
                    if generation == self.generation {
                        self.busy = false
                        self.canCancel = true
                        self.status = localizedMessage("Selected EFI mounted. Review the target before installation.")
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if generation == self.generation {
                        self.finish(error)
                    }
                }
            }
        }
    }

    private func finish(_ error: Error?) {
        busy = false
        canCancel = true
        releaseTransfer()

        if let error = error {
            status = Self.describe(error)
        }
    }

    /// Stop the transfer, a pending retry and the sleep assertion. Resume data stays for resumeDownload().
    private func releaseTransfer() {
        retryWork?.cancel()
        retryWork = nil
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        transfer = nil
        speedSample = nil

        if let activity = activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    /// Start or resume the package download on the main queue. Caller has set manifest, packageSource and stage.
    private func startDownload() {
        guard let manifest = manifest, let source = packageSource else {
            finish(SupportError.message("The update download failed."))

            return
        }

        releaseTransfer()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Policy.stallSeconds
        config.timeoutIntervalForResource = Policy.downloadSeconds
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.session = session
        let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: source)
        resumeData = nil
        self.task = task
        transfer = Transfer(receivedBytes: 0, totalBytes: Int64(manifest.bytes), bytesPerSecond: nil)
        status = localizedMessage(
            "Downloading %@ (%@)...",
            manifest.version,
            ByteCountFormatter.string(fromByteCount: Int64(manifest.bytes), countStyle: .file)
        )
        // A download that outlives the display timeout keeps the Mac awake; the user can still sleep it.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Downloading a ReYogaSMC update"
        )
        task.resume()
    }

    /// Retry a transient failure after the next policy delay, or stop and offer resumeDownload().
    private func downloadFailed(_ error: Error) {
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            resumeData = data
        }

        releaseTransfer()

        guard Self.isTransient(error), retryAttempt < Policy.retryDelays.count else {
            canResume = manifest != nil && packageSource != nil && stage != nil
            finish(error)

            return
        }

        let delay = Policy.retryDelays[retryAttempt]
        retryAttempt += 1
        status = localizedMessage(
            "Connection interrupted. Retrying in %@ s (attempt %@ of %@)...",
            String(Int(delay)),
            String(retryAttempt),
            String(Policy.retryDelays.count)
        )
        let generation = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == generation, self.busy else {
                return
            }

            self.startDownload()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Remove stages that an earlier run left behind when it quit or crashed during a download.
    private func removeAbandonedStages() {
        let temporary = FileManager.default.temporaryDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil))
            ?? []

        for entry in entries.prefix(1024) where entry.lastPathComponent.hasPrefix(Policy.stagePrefix) &&
            UUID(uuidString: String(entry.lastPathComponent.dropFirst(Policy.stagePrefix.count))) != nil {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// GPT partition GUID OpenCore booted from, or nil when the variable is absent or unreadable.
    private func bootedPartitionUUID() -> String? {
        guard let data = try? command("/usr/sbin/nvram", [Policy.bootPathVariable]) else {
            return nil
        }

        let text = String(decoding: data, as: UTF8.self)

        guard let range = text.range(
            of: "HD\\([0-9]+,GPT,[0-9A-Fa-f-]{36}",
            options: .regularExpression
        ) else {
            return nil
        }

        return String(text[range].suffix(36))
    }

    private func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
            ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
            .contains(url.host ?? "")
    }

    private func beginOperation() -> OperationCancellation {
        cancellation?.cancel()
        // Only the package download reports bytes; every operation starts without a measured fraction.
        transfer = nil
        let cancellation = OperationCancellation()
        self.cancellation = cancellation

        return cancellation
    }

    /// The message for a rate-limited request, naming the reset time when GitHub gave one.
    static func rateLimitMessage(_ reset: Date?) -> String {
        guard let reset = reset else {
            return localizedMessage("GitHub is limiting requests from this network. Try again later.")
        }

        return localizedMessage(
            "GitHub is limiting requests from this network. Try again after %@.",
            DateFormatter.localizedString(from: reset, dateStyle: .none, timeStyle: .short)
        )
    }

    /// Network failures that a later attempt can succeed after: lost or slow connections and GitHub server errors.
    private static func isTransient(_ error: Error) -> Bool {
        if let status = error as? HTTPStatusError {
            return !status.rateLimited && (500 ... 599).contains(status.code)
        }

        guard let error = error as? URLError else {
            return false
        }

        return [
            .timedOut,
            .networkConnectionLost,
            .notConnectedToInternet,
            .cannotConnectToHost,
            .cannotFindHost,
            .dnsLookupFailed,
            .resourceUnavailable
        ].contains(error.code)
    }

    /// Localized text for a failure, naming the likely cause of common network errors.
    private static func describe(_ error: Error) -> String {
        if let status = error as? HTTPStatusError {
            if status.rateLimited {
                return rateLimitMessage(status.rateLimitReset)
            }

            return status.code == 404 ?
                localizedMessage("The update file is missing from the release. Try again later.") :
                localizedMessage("GitHub update service returned HTTP %@.", String(status.code))
        }

        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return localizedMessage("No internet connection. Connect to a network, then try again.")
            case .timedOut, .networkConnectionLost:
                return localizedMessage("The connection to GitHub was lost. Try again or resume the download.")
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                return localizedMessage("GitHub could not be reached. Check the network, proxy or firewall.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
                 .clientCertificateRequired:
                return localizedMessage(
                    "A secure connection to GitHub failed. Check the date and time, proxy or network filter."
                )
            case .cannotCreateFile, .cannotWriteToFile, .cannotMoveFile:
                return localizedMessage("The download could not be saved. Check free space, then try again.")
            case .cancelled:
                return localizedMessage("Update cancelled")
            default:
                break
            }
        }

        if (error as? CocoaError)?.code == .userCancelled {
            return localizedMessage("Update cancelled")
        }

        return error.localizedDescription
    }

    /// Fetch small update metadata, retrying transient failures with the policy delays.
    private func fetchRetrying(_ url: URL, limit: Int, cancellation: OperationCancellation) throws -> Data {
        var attempt = 0

        while true {
            do {
                return try fetch(url, limit: limit, cancellation: cancellation)
            } catch {
                guard Self.isTransient(error), attempt < Policy.retryDelays.count else {
                    throw error
                }

                let resume = ProcessInfo.processInfo.systemUptime + Policy.retryDelays[attempt]
                attempt += 1

                while ProcessInfo.processInfo.systemUptime < resume {
                    try cancellation.check()
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
        }
    }

    private func fetch(_ url: URL, limit: Int, cancellation: OperationCancellation) throws -> Data {
        try cancellation.check()
        let response = UpdateResponse(limit: limit)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: response, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        task.resume()
        let deadline = ProcessInfo.processInfo.systemUptime + 30

        while response.completed.wait(timeout: .now() + .milliseconds(100)) != .success {
            try cancellation.check()

            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw URLError(.timedOut)
            }
        }

        try cancellation.check()

        if let status = response.httpStatus, status.statusCode != 200 {
            throw HTTPStatusError(
                code: status.statusCode,
                rateLimitReset: ReleaseService.rateLimitReset(status),
                rateLimited: ReleaseService.isRateLimited(status)
            )
        }

        if let error = response.error {
            throw error
        }

        return response.data
    }

    private func diskInfo(_ device: String) throws -> [String: Any] {
        let data = try command("/usr/sbin/diskutil", ["info", "-plist", device])

        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    private func command(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try DiagnosticCollector.run(
            executable,
            arguments,
            name: "update",
            folder: folder,
            timeout: timeout,
            maximumBytes: 1048576
        )

        guard result["state"] as? String == "completed"
        else {
            throw SupportError.message("The update command failed or timed out.")
        }

        return try Data(contentsOf: folder.appendingPathComponent("update.txt"))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(allowed) == true ? request : nil)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard downloadTask === task, let manifest = manifest else {
            return
        }

        let expected = Int64(manifest.bytes)

        guard totalBytesWritten <= expected, totalBytesExpectedToWrite <= expected else {
            downloadTask.cancel()
            task = nil
            finish(SupportError.message("The update package failed verification."))

            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        var speed = transfer?.bytesPerSecond

        if let sample = speedSample {
            let elapsed = now - sample.time

            if elapsed >= Policy.speedSampleSeconds {
                let current = Double(totalBytesWritten - sample.bytes) / elapsed
                speed = speed.map { $0 + Policy.speedSmoothing * (current - $0) } ?? current
                speedSample = (now, totalBytesWritten)
            }
        } else {
            speedSample = (now, totalBytesWritten)
        }

        transfer = Transfer(receivedBytes: totalBytesWritten, totalBytes: expected, bytesPerSecond: speed)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didResumeAtOffset fileOffset: Int64,
        expectedTotalBytes: Int64
    ) {
        guard downloadTask === task, let manifest = manifest else {
            return
        }

        speedSample = nil
        transfer = Transfer(receivedBytes: fileOffset, totalBytes: Int64(manifest.bytes), bytesPerSecond: nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask === task else {
            return
        }

        // A resumed download ends with 206 Partial Content; anything else carries an error page, not the package.
        if let response = downloadTask.response as? HTTPURLResponse, ![200, 206].contains(response.statusCode) {
            downloadFailed(HTTPStatusError(
                code: response.statusCode,
                rateLimitReset: ReleaseService.rateLimitReset(response),
                rateLimited: ReleaseService.isRateLimited(response)
            ))

            return
        }

        do {
            guard let manifest = manifest, let folder = stage else {
                throw SupportError.message("The update download failed.")
            }

            let file = folder.appendingPathComponent(manifest.package)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: location, to: file)
            releaseTransfer()
            status = localizedMessage("Verifying the update package...")
            let generation = generation
            queue.async {
                do {
                    try Self.verifyPackage(file, manifest: manifest)
                    DispatchQueue.main.async {
                        guard generation == self.generation else {
                            return
                        }

                        self.package = file
                        self.preparedVersion = manifest.version
                        self.status = localizedMessage("Update verified. Select the EFI target before installing.")
                        self.finish(nil)

                        if self.partitions.isEmpty {
                            self.discoverPartitions()
                        }
                    }
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    DispatchQueue.main.async {
                        if generation == self.generation {
                            self.finish(error)
                        }
                    }
                }
            }
        } catch {
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task, let error = error else {
            return
        }

        self.task = nil
        downloadFailed(error)
    }

    /// Check the package length and SHA-256 against the signed manifest, reading 1 MiB at a time.
    private static func verifyPackage(_ file: URL, manifest: UpdateManifest) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes = 0

        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            bytes += chunk.count

            guard bytes <= manifest.bytes else {
                throw SupportError.message("The update package failed verification.")
            }

            hash.update(data: chunk)
        }

        guard bytes == manifest.bytes,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
            throw SupportError.message("The update package failed verification.")
        }
    }

    private func removeStage() {
        if let stage = stage {
            try? FileManager.default.removeItem(at: stage)
        }

        stage = nil
    }

    deinit {
        cancellation?.cancel()
        retryWork?.cancel()
        session?.invalidateAndCancel()

        if let activity = activity {
            ProcessInfo.processInfo.endActivity(activity)
        }
    }
}

private final class UpdateResponse: NSObject, URLSessionDataDelegate {
    let completed = DispatchSemaphore(value: 0)
    private(set) var data = Data()
    private(set) var error: Error?
    /// The final HTTP response; the caller turns a status other than 200 into an error it can retry or explain.
    private(set) var httpStatus: HTTPURLResponse?
    private let limit: Int
    init(limit: Int) {
        self.limit = limit
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let url = request.url
        completionHandler(
            url?.scheme == "https" && url?.user == nil && url?.password == nil && url?.port == nil &&
                [
                    "github.com",
                    "release-assets.githubusercontent.com",
                    "objects.githubusercontent.com"
                ]
                .contains(url?.host ?? "") ? request : nil
        )
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        httpStatus = response as? HTTPURLResponse

        guard httpStatus?.statusCode == 200, response.expectedContentLength <= limit else {
            error = SupportError.message("Invalid update download response.")
            completionHandler(.cancel)

            return
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
        guard bytes.count <= limit - data.count
        else {
            error = SupportError.message("The update response exceeds its limit.")
            dataTask.cancel()

            return
        }

        data.append(bytes)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        self.error = self.error ?? error
        completed.signal()
    }
}
