// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import CryptoKit
import Darwin

// The private key comes from a protected file supplied by the release operator.
let arguments = CommandLine.arguments

if arguments.count == 3 && arguments[1] == "--generate-key" {
    let file = URL(fileURLWithPath: arguments[2])
    let key = Curve25519.Signing.PrivateKey()
    // 0600 grants only owner read/write; O_EXCL/O_NOFOLLOW reject replacement and symbolic links.
    let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)

    guard descriptor >= 0 else {
        fputs("Cannot create the signing key. Existing files are never overwritten.\n", stderr)
        exit(1)
    }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: key.rawRepresentation)
    try handle.close()
    print(key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}

guard arguments.count == 4 else {
    fputs("Usage: sign-update private-key-file package output-directory\n", stderr)
    exit(2)
}

let package = URL(fileURLWithPath: arguments[2])
let name = package.lastPathComponent
// Archive basename is part of the updater contract; version text excludes this prefix and the .zip suffix.
let prefix = "ReYogaSMC-Update-"

guard name.hasPrefix(prefix), name.hasSuffix(".zip") else {
    exit(2)
}

let version = String(name.dropFirst(prefix.count).dropLast(4))

// Match the updater's bounded stable-version grammar: three decimal components, each 1...8 digits.
guard version.range(of: "^[0-9]{1,8}\\.[0-9]{1,8}\\.[0-9]{1,8}$", options: .regularExpression) != nil else {
    exit(2)
}

let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
let data = try Data(contentsOf: package, options: .mappedIfSafe)

// Matches UpdateManifest.maximumPackageBytes: nonempty packages up to 256 MiB; reject before signing.
guard (1 ... 268435456).contains(data.count) else {
    exit(2)
}

let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
// These four keys form the signed update manifest. Sorted JSON bytes are the exact signature input.
let metadata: [String: Any] = ["version": version, "package": name, "bytes": data.count, "sha256": hash]
let manifest = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
let folder = URL(fileURLWithPath: arguments[3])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
try manifest.write(to: folder.appendingPathComponent("update.json"), options: .atomic)
try key.signature(for: manifest).write(to: folder.appendingPathComponent("update.sig"), options: .atomic)
print("Signed update manifest. Public key: " + key.publicKey.rawRepresentation.base64EncodedString())
