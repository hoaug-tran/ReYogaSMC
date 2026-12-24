import Foundation
import CryptoKit

/// Authenticated stable-release metadata. Verify the original bytes before decoding or trusting paths and sizes.
struct UpdateManifest: Codable {
    let version: String
    let package: String
    let bytes: Int
    let sha256: String

    static func verified(_ data: Data, signature: Data, publicKey: Data) throws -> UpdateManifest {
        guard data.count <= 65536, signature.count == 64, publicKey.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: data) else {
            throw SupportError.message("The update signature is invalid.")
        }

        let manifest = try JSONDecoder().decode(Self.self, from: data)

        guard manifest.version.range(of: "^[0-9]{1,8}\\.[0-9]{1,8}\\.[0-9]{1,8}$", options: .regularExpression) != nil,
              manifest.package == "ReYogaSMC-Update-\(manifest.version).zip",
              (1 ... 268435456).contains(manifest.bytes), manifest.sha256.count == 64,
              manifest.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw SupportError.message("The update manifest is invalid.")
        }

        return manifest
    }
}
