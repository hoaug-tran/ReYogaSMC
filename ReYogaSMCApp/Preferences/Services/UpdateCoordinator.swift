import Foundation
import Combine
import AppKit
import CryptoKit

/// Coordinates update discovery, bounded downloads, verification and installer handoff.
/// Published progress belongs to the main thread; cancellation invalidates pending work.
final class UpdateCoordinator: NSObject, ObservableObject, URLSessionDownloadDelegate {
    struct Partition: Identifiable {
        let device: String
        let uuid: String
        var id: String {
            uuid
        }
    }

    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var partitions: [Partition] = []
    @Published private(set) var preparedVersion = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var canCancel = true
    private var manifest: UpdateManifest?
    private var package: URL?
    private var stage: URL?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var expectedBytes: Int64 = 0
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

    func discoverPartitions() {
        guard !busy else {
            return
        }

        busy = true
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
                                uuid: uuid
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
                case .success(let partitions):
                    self.partitions = partitions
                    self.status = partitions.isEmpty ? "No EFI partitions found." : "Select the EFI partition used by OpenCore."
                case .failure(let error):
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func prepare() {
        guard !busy, configured,
              let repository = Bundle.main.object(forInfoDictionaryKey: "ReYogaRepositoryID") as? String,
              // Signed installation accepts stable releases only; the installer's version contract has no
              // prerelease label.
              let request = ReleaseService.request(repository: repository, channel: .stable),
              let keyText = Bundle.main.object(forInfoDictionaryKey: "ReYogaUpdatePublicKey") as? String,
              let key = Data(base64Encoded: keyText) else {
            return
        }

        busy = true
        status = "Preparing update..."
        preparedVersion = ""
        package = nil
        let cancellation = beginOperation()
        generation &+= 1
        let generation = generation
        queue.async { [weak self] in
            guard let self = self else {
                return
            }

            do {
                try cancellation.check()
                let metadata = try self.fetch(request.url!, limit: 1048576, cancellation: cancellation)

                guard let release = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
                      release["draft"] as? Bool == false, release["prerelease"] as? Bool == false,
                      let assets = release["assets"] as? [[String: Any]],
                      assets.count <= 128 else {
                    throw SupportError.message("Invalid release response from GitHub.")
                }

                func asset(_ name: String) throws -> URL {
                    let matches = assets.filter { $0["name"] as? String == name }

                    guard matches.count == 1, let link = matches[0]["browser_download_url"] as? String,
                          let url = URL(string: link), self.allowed(url), url.host == "github.com" else {
                        throw SupportError.message("This release has no signed installer.")
                    }

                    return url
                }

                let data = try self.fetch(
                    asset("update.json"),
                    limit: UpdateManifest.maximumManifestBytes,
                    cancellation: cancellation
                )
                let signature = try self.fetch(asset("update.sig"), limit: 64, cancellation: cancellation)
                let manifest = try UpdateManifest.verified(data, signature: signature, publicKey: key)
                let current = ReleaseService.installedVersion() ?? "0"

                guard ReleaseService.isNewerVersion(manifest.version, than: current)
                else {
                    throw SupportError.message("No newer signed installer is available.")
                }

                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ReYogaUpdate-" + UUID().uuidString)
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

                    self.removeStage()
                    self.stage = folder
                    self.manifest = manifest
                    self.expectedBytes = Int64(manifest.bytes)
                    let config = URLSessionConfiguration.ephemeral
                    config.timeoutIntervalForRequest = 30
                    config.timeoutIntervalForResource = 180
                    let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
                    self.session = session

                    do {
                        self.task = session.downloadTask(with: try asset(manifest.package))
                        self.task?.resume()
                    } catch {
                        self.finish(error)
                    }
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

    func launchInstaller(partition: Partition) {
        guard !busy, package != nil, let manifest = manifest, let stage = stage else {
            return
        }

        guard Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/ReYogaSMC.app" else {
            status = "Move ReYogaSMC to Applications before updating the app and driver."

            return
        }

        busy = true
        status = "Checking installation target..."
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
                func apple(_ value: String) -> String {
                    "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(
                            of: "\"",
                            with: "\\\""
                        ) + "\""
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [
                    "-e",
                    "try\ndo shell script " + apple(operation) + " with administrator privileges\ndisplay dialog " +
                        apple(localizedMessage(
                            "Update staged. Restart to load the new driver."
                        )) + " buttons {\"OK\"} default button 1\non error message number code\ndisplay dialog message buttons {\"OK\"} default button 1 with icon caution\nend try"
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
        task?.cancel()
        session?.invalidateAndCancel()
        task = nil
        session = nil
        preparedVersion = ""
        package = nil
        busy = false
        status = "Update cancelled"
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

                let script = "do shell script \"'" + tool + "' restore " + partition.device + " " + partition.uuid + "\" with administrator privileges"
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                func quoted(_ text: String) -> String {
                    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(
                            of: "\"",
                            with: "\\\""
                        ) + "\""
                }

                let success =
                    quoted(localizedMessage("Previous version restored. Restart before using driver controls."))
                process.arguments = [
                    "-e",
                    "try\n" + script + "\ndisplay dialog " + success + " buttons {\"OK\"} default button 1\non error message number code\ndisplay dialog message buttons {\"OK\"} default button 1 with icon caution\nend try"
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

    static var pendingVersion: String? {
        guard let state = updateState, state.phase == "installed" else {
            return nil
        }

        return state.version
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
        status = "Mounting selected EFI..."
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
                        self.status = "Selected EFI mounted. Review the target before installation."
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
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil

        if let error = error {
            status = error.localizedDescription
        }
    }

    private func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
            ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
            .contains(url.host ?? "")
    }

    private func beginOperation() -> OperationCancellation {
        cancellation?.cancel()
        // Only the package download reports bytes; every operation starts without a measured fraction.
        progress = 0
        let cancellation = OperationCancellation()
        self.cancellation = cancellation

        return cancellation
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
                throw SupportError.message("The update download timed out.")
            }
        }

        try cancellation.check()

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
        guard downloadTask === task else {
            return
        }

        guard totalBytesWritten <= expectedBytes,
              totalBytesExpectedToWrite <= expectedBytes else {
            downloadTask.cancel()

            return
        }

        progress = Double(totalBytesWritten) / Double(max(1, expectedBytes))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask === task else {
            return
        }

        do {
            guard let manifest = manifest, let folder = stage,
                  (downloadTask.response as? HTTPURLResponse)?.statusCode == 200
            else {
                throw SupportError.message("The update download failed.")
            }

            let file = folder.appendingPathComponent(manifest.package)
            try FileManager.default.moveItem(at: location, to: file)
            let generation = generation
            queue.async {
                do {
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)

                    guard data.count == manifest.bytes,
                          SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
                        throw SupportError.message("The update package failed verification.")
                    }

                    DispatchQueue.main.async {
                        guard generation == self.generation else {
                            return
                        }

                        self.package = file
                        self.preparedVersion = manifest.version
                        self.status = "Update verified. Select the EFI target before installing."
                        self.finish(nil)
                    }
                } catch {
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
        if task === self.task, let error = error {
            finish(error)
        }
    }

    private func removeStage() {
        if let stage = stage {
            try? FileManager.default.removeItem(at: stage)
        }

        stage = nil
    }

    deinit { cancellation?.cancel()
        session?.invalidateAndCancel()
    }
}

private final class UpdateResponse: NSObject, URLSessionDataDelegate {
    let completed = DispatchSemaphore(value: 0)
    private(set) var data = Data()
    private(set) var error: Error?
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
                    "api.github.com",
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
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= limit else {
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
