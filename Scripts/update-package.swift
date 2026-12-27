// SPDX-License-Identifier: GPL-2.0-only
import Foundation

let arguments = CommandLine.arguments

guard arguments.count == 3 else {
    exit(2)
}

// Arguments are payload directory and stable version. The two digests cover copied app/kext bundles.
// payload.json is the installer payload schema; its version must match the surrounding update package.
let folder = URL(fileURLWithPath: arguments[1])
let payload = UpdateTransaction.Payload(
    version: arguments[2],
    appHash: try UpdateTransaction
        .digest(folder.appendingPathComponent("ReYogaSMC.app")),
    driverHash: try UpdateTransaction
        .digest(folder.appendingPathComponent("ReYogaSMC.kext"))
)
try JSONEncoder().encode(payload).write(to: folder.appendingPathComponent("payload.json"), options: .atomic)
