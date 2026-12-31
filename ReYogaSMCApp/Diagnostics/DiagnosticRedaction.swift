// SPDX-License-Identifier: GPL-2.0-only
import Foundation

// One export owns this policy and its discovered identifiers. Original files remain unchanged.
struct DiagnosticRedaction {
    /// Staging limits bound work before ZIP creation: 16 MiB per file, 128 MiB total, 64 files and 32 nested levels.
    /// Identifier discovery retains at most 256 encoded forms, each 6...4096 bytes; shorter values are masked by field
    /// context.
    private static let maximumFileBytes = 16 * 1024 * 1024
    private static let maximumDepth = 32
    private static let maximumArchiveBytes = 128 * 1024 * 1024
    private static let maximumFiles = 64
    private static let minimumIdentifierBytes = 6
    private static let maximumIdentifierBytes = 4096
    private static let maximumIdentifierForms = 256
    /// Network names are counted apart from serials, so a crowded radio environment cannot fail an export early.
    private static let maximumNetworkNames = 4096

    private enum ACPI {
        /// ACPI System Description Table common-header length, in bytes; AML scanning starts after it.
        static let headerBytes = 36
        /// Zero-based index of the SDT checksum byte; the complete exported table must sum to zero modulo 256.
        static let checksumOffset = 9
        /// AML StringPrefix opcode identifying a following NUL-terminated string payload.
        static let stringPrefix: UInt8 = 0x0d
        /// Project-selected ASCII X replacement for exported secret bytes; preserves AML string and table lengths.
        static let maskByte: UInt8 = 0x58
    }

    private var identifiers = Set<String>()
    private var identifierPattern: NSRegularExpression?
    private var binaryIdentifiers = Set<Data>()
    private var networkNames = Set<String>()
    private var networkNamePattern: NSRegularExpression?
    private var identifierLimitExceeded = false

    /// These compile-time patterns recognize credential syntax in unstructured output.
    /// Structured key filtering remains separate so ordinary hotkey and firmware keys are preserved.
    private static let assignments = try! NSRegularExpression(
        pattern: #"(?:"([^"\r\n]{1,128})"|'([^'\r\n]{1,128})'|((?i:serial[ \t]+number|api[ \t]+key)|[A-Za-z_][A-Za-z0-9_.-]{0,127}))[ \t]*[:=][ \t]*("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|<[^>\r\n]*>|[^\s,;}\]\x00]+)"#
    )
    private static let privateKeys = try! NSRegularExpression(
        pattern: #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----[\s\S]*?(?:-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----|$)"#
    )
    private static let queryCredentials = try! NSRegularExpression(
        pattern: #"(?i)([?&](?:key|api_key|access_token|token|client_secret|password|jwt|sig|signature)=)[^&#\s"']+"#
    )
    private static let urlCredentials = try! NSRegularExpression(
        pattern: #"([A-Za-z][A-Za-z0-9+.-]*://)[^/?#\s@]+@"#
    )
    private static let cookieHeaders = try! NSRegularExpression(
        pattern: #"(?im)^([ \t]*(?:Cookie|Set-Cookie)[ \t]*:)[^\r\n]*"#
    )
    private static let credentials = try! NSRegularExpression(
        pattern: #"(?i)\b(?:Bearer|Basic)[ \t]+[A-Za-z0-9+/._~=-]+|\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16})\b"#
    )

    /// Six colon- or hyphen-separated octets. Darwin omits leading zeros in some messages; the lookarounds keep
    /// longer sequences such as IPv6 addresses and hex dumps intact.
    private static let hardwareAddresses = try! NSRegularExpression(
        pattern: #"(?i)(?<![0-9a-f])(?<!\b[0-9a-f][:-])(?<!\b[0-9a-f]{2}[:-])(?<!\b[0-9a-f]{3}:)(?<!\b[0-9a-f]{4}:)(?<!::)(?:[0-9a-f]{1,2}(?::[0-9a-f]{1,2}){5}|[0-9a-f]{2}(?:-[0-9a-f]{2}){5})(?![0-9a-f]|[:-][0-9a-f])"#
    )
    /// Home folders name the account in crash reports and logs; /Users/Shared names nobody.
    private static let homeFolders = try! NSRegularExpression(
        pattern: #"(/Users/)(?!Shared(?:/|\b))[^/\s:'"]+"#
    )
    /// Wi-Fi scan records declare the SSID byte length before the quoted name: ssid[ 8]='name'.
    private static let scannedNetworks = try! NSRegularExpression(
        pattern: #"(?i)\bssid\[[ \t]*([0-9]{1,3})\][ \t]*=[ \t]*'"#
    )
    /// AWDL peer lists print a name directly before the parenthesized address: <Non-SDB: name:(address).
    private static let networkPeers = try! NSRegularExpression(
        pattern: #"(<[A-Za-z-]{1,16}: )([^\r\n<>]{1,64}?)(?=:\([0-9A-Fa-f]{1,2}:)"#
    )

    /// Normalized key suffixes cover serials and credential payloads, not arbitrary names containing "key".
    private static let sensitiveSuffixes = [
        "serial", "serialkey", "privatekey", "privatekeypem", "privatekeydata", "privatekeybytes",
        "apikey", "licensekey", "secret", "accesstoken", "refreshtoken", "authtoken", "sessiontoken", "csrftoken"
    ]

    /// Exact normalized identifiers include hardware identity secrets, authentication headers and credential
    /// containers.
    /// Changing this set changes exported evidence and must be checked against non-secret protocol keys.
    private static let sensitiveKeys: Set<String> = [
        "tokens", "apikeys", "passwords", "secrets", "credentials", "privatekeys",
        "serial",
        "ioplatformuuid",
        "systemuuid",
        "systemid",
        "smuuid",
        "mlb",
        "rom",
        "boardserial",
        "passwd",
        "passphrase",
        "token",
        "apitoken",
        "bearertoken",
        "idtoken",
        "jwt",
        "authorization",
        "secretkey",
        "accesskey",
        "accesskeyid",
        "secretaccesskey",
        "awsaccesskeyid",
        "awssecretaccesskey",
        "productkey",
        "activationkey",
        "recoverykey",
        "cookie",
        "setcookie",
        "proxyauthorization",
        "ssid",
        "bssid"
    ]

    /// Classify a structured field using normalized credential and serial names.
    /// - Parameter name: Original field name; punctuation and case do not affect matching.
    /// - Returns: Whether the field's payload must be masked, without treating every firmware "key" as a secret.
    static func isSensitiveKey(_ name: String) -> Bool {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }

        if key.contains("serialnumber") || key.contains("password") {
            return true
        }

        return sensitiveKeys.contains(key) || sensitiveSuffixes.contains(where: key.hasSuffix)
    }

    /// Discover tagged identifiers before masking their echoed forms across an export.
    /// - Parameters:
    ///   - value: Foundation-compatible snapshot, collection or text to inspect without modifying it.
    ///   - depth: Internal recursion depth; callers start at zero.
    /// Exceeded depth/identifier bounds are retained as a failure state and rejected when preparing redaction.
    mutating func collectSensitiveValues(_ value: Any, depth: Int = 0) {
        guard depth < Self.maximumDepth else {
            identifierLimitExceeded = true

            return
        }

        if let dictionary = value as? NSDictionary {
            for (key, item) in dictionary {
                guard let name = key as? String else {
                    continue
                }

                if Self.isSensitiveKey(name) {
                    remember(item, field: name)
                } else {
                    collectSensitiveValues(item, depth: depth + 1)
                }
            }
        } else if let items = value as? [Any] {
            for item in items {
                collectSensitiveValues(item, depth: depth + 1)
            }
        } else if let text = value as? String {
            collectAssignments(text)
        }
    }

    /// Mask recognized credential syntax without changing the original string.
    /// - Parameters:
    ///   - original: Unstructured diagnostic text; ordinary paths and protocol keys remain available.
    ///   - depth: Internal nested-assignment depth; callers start at zero.
    /// - Returns: Sanitized text; arbitrary unlabelled values cannot always be identified as credentials.
    static func text(_ original: String, depth: Int = 0) -> String {
        guard depth < maximumDepth else {
            return "[nested text omitted]"
        }

        var result = original

        for range in networkNameRanges(in: original).reversed() {
            result.replaceSubrange(range, with: "redacted")
        }

        result = networkPeers.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1redacted"
        )
        result = hardwareAddresses.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "redacted"
        )
        result = homeFolders.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1redacted"
        )
        result = privateKeys.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "[private key redacted]"
        )
        result = credentials.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "redacted"
        )
        result = queryCredentials.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1redacted"
        )
        result = urlCredentials.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1redacted@"
        )
        result = cookieHeaders.stringByReplacingMatches(
            in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "$1 redacted"
        )

        return maskAssignments(result, depth: depth)
    }

    private static func maskAssignments(_ original: String, depth: Int) -> String {
        guard depth < maximumDepth else {
            return "[nested text omitted]"
        }

        var result = original
        let source = result as NSString

        for match in assignments.matches(in: result, range: NSRange(location: 0, length: source.length)).reversed() {
            guard let keyRange = (1 ... 3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
            else {
                continue
            }

            guard let range = Range(match.range(at: 4), in: result) else {
                continue
            }

            let value = source.substring(with: match.range(at: 4))
            let quote = value.first
            let quoted = quote == "\"" || quote == "'"
            let delimiter = quote.map(String.init) ?? ""

            if isSensitiveKey(source.substring(with: keyRange)) {
                result.replaceSubrange(range, with: quoted ? delimiter + "redacted" + delimiter : "redacted")
            } else if quoted {
                let sanitized = text(String(value.dropFirst().dropLast()), depth: depth + 1)
                result.replaceSubrange(range, with: delimiter + sanitized + delimiter)
            } else if value.contains("=") || value.contains(":") {
                // A log prefix such as "kern.bootargs:" takes the first assignment after it as its value.
                result.replaceSubrange(range, with: maskAssignments(value, depth: depth + 1))
            }
        }

        return result
    }

    /// Apply structured field filtering and already discovered identifier aliases.
    /// - Parameter value: Foundation-compatible value to copy and sanitize.
    /// - Returns: Sanitized value without changing the supplied snapshot.
    /// - Throws: Identifier preparation errors, including exceeded discovery bounds.
    mutating func redactSnapshot(_ value: Any) throws -> Any {
        try prepareIdentifiers()

        return redactValue(value)
    }

    /// Replaces a file the redactor cannot read as text; the rest of the archive still exports.
    static func omissionNotice(for file: URL, bytes: Int) -> Data {
        Data("Omitted: \(file.lastPathComponent) is not UTF-8 text, so it could not be redacted (\(bytes) bytes).\n".utf8)
    }

    /// Discover identifiers across staging files, then sanitize each file before packaging.
    /// - Parameter folder: Export-owned staging directory, never the user's original diagnostic files.
    /// - Throws: Bounds, file-type, symlink or I/O failures. Some staging files may already be
    ///   sanitized; the caller must discard staging and leave the destination ZIP unchanged.
    ///   A text file that is not UTF-8 cannot be redacted, so a notice replaces its content.
    mutating func sanitizeArchiveContents(in folder: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)

        guard files.count <= Self.maximumFiles else {
            throw CocoaError(.fileReadCorruptFile)
        }

        var totalBytes = 0

        // Discover tagged values before masking aliases in other files; retain only one file at a time.
        for file in files {
            let data = try readFile(file)
            totalBytes += data.count

            guard totalBytes <= Self.maximumArchiveBytes else {
                throw CocoaError(.fileReadCorruptFile)
            }

            if let propertyList = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                collectSensitiveValues(propertyList)
            } else if let json = try? JSONSerialization.jsonObject(with: data) {
                collectSensitiveValues(json)
            }

            if let text = String(data: data, encoding: .utf8) {
                collectAssignments(text)

                if file.pathExtension == "jsonl" {
                    for line in text.split(separator: "\n") {
                        if let item = try? JSONSerialization.jsonObject(with: Data(line.utf8)) {
                            collectSensitiveValues(item)
                        }
                    }
                }
            }
        }

        try prepareIdentifiers()

        for file in files {
            let data = try readFile(file)
            let sanitized: Data

            if file.pathExtension == "aml" {
                sanitized = redactACPITable(data)
            } else if let propertyList = try? PropertyListSerialization.propertyList(from: data, format: nil) {
                sanitized = try PropertyListSerialization.data(
                    fromPropertyList: redactValue(propertyList),
                    format: .xml,
                    options: 0
                )
            } else if file.pathExtension == "json", let json = try? JSONSerialization.jsonObject(with: data) {
                sanitized = try JSONSerialization.data(withJSONObject: redactValue(json), options: [.sortedKeys])
            } else if file.pathExtension == "jsonl" {
                guard let text = String(data: data, encoding: .utf8) else {
                    try Self.omissionNotice(for: file, bytes: data.count).write(to: file, options: .atomic)
                    continue
                }

                var lines: [String] = []

                for line in text.split(separator: "\n") {
                    guard let item = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
                        lines.append(#"{"redaction":"Malformed log record omitted"}"#)
                        continue
                    }

                    let encoded = try JSONSerialization.data(withJSONObject: redactValue(item), options: [.sortedKeys])
                    lines.append(String(decoding: encoded, as: UTF8.self))
                }

                sanitized = Data((lines.joined(separator: "\n") + "\n").utf8)
            } else {
                guard let text = String(data: data, encoding: .utf8) else {
                    try Self.omissionNotice(for: file, bytes: data.count).write(to: file, options: .atomic)
                    continue
                }

                sanitized = Data(redactText(maskNetworkNames(text)).utf8)
            }

            try sanitized.write(to: file, options: .atomic)

            if file.pathExtension == "aml", sanitized != data {
                let metadata: [String: Any] = [
                    "originalChecksumValid": data.reduce(UInt8(0), &+) == 0,
                    "sensitiveStringPayloadsMasked": true,
                    "originalBytes": data.count
                ]
                try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
                    .write(to: file.appendingPathExtension("redaction.plist"), options: .atomic)
            }
        }
    }

    private mutating func remember(_ value: Any, field: String, depth: Int = 0) {
        guard depth < Self.maximumDepth else {
            identifierLimitExceeded = true

            return
        }

        if let values = value as? [Any] {
            for item in values {
                remember(item, field: field, depth: depth + 1)
            }

            return
        }

        if let values = value as? NSDictionary {
            for item in values.allValues {
                remember(item, field: field, depth: depth + 1)
            }

            return
        }

        let data: Data

        if let text = value as? String {
            guard text != "redacted" else {
                return
            }

            data = Data(text.utf8)
        } else if let bytes = value as? Data {
            data = bytes
        } else if let number = value as? NSNumber {
            data = Data(number.stringValue.utf8)
        } else {
            return
        }

        let normalizedField = field.lowercased().filter { $0.isLetter || $0.isNumber }

        // Addresses are masked by their own pattern and never need an alias.
        if normalizedField == "bssid" {
            return
        }

        if normalizedField == "ssid" {
            if let name = String(data: data, encoding: .utf8) {
                rememberNetworkName(name)
            }

            return
        }

        // Short values stay masked by field name; global replacement would erase telemetry.
        guard data.count >= Self.minimumIdentifierBytes else {
            return
        }

        if binaryIdentifiers.contains(data) {
            return
        }

        guard data.count <= Self.maximumIdentifierBytes, identifiers.count < Self.maximumIdentifierForms else {
            identifierLimitExceeded = true

            return
        }

        let identifierField = normalizedField.contains("serial") || [
            "rom",
            "mlb",
            "ioplatformuuid",
            "systemuuid",
            "systemid",
            "smuuid"
        ].contains(normalizedField)

        if identifierField {
            if data.allSatisfy({ $0 == 0 }) || data.allSatisfy({ $0 == 0xff }) {
                return
            }

            if let text = String(data: data, encoding: .utf8),
               ["0", "X", "x"].contains(where: { text == String(repeating: $0, count: text.count) }) {
                return
            }
        }

        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters),
           text.utf8.count >= Self.minimumIdentifierBytes {
            identifiers.insert(text)
        }

        binaryIdentifiers.insert(data)
        identifiers.insert(data.base64EncodedString())
        let hex = data.map { String(format: "%02x", $0) }.joined()
        identifiers.insert(hex)
        identifiers.insert(hex.uppercased())
    }

    private mutating func collectAssignments(_ text: String, depth: Int = 0) {
        guard depth < Self.maximumDepth else {
            identifierLimitExceeded = true

            return
        }

        for range in Self.networkNameRanges(in: text) {
            rememberNetworkName(String(text[range]))
        }

        let source = text as NSString

        for match in Self.assignments.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let keyRange = (1 ... 3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
            else {
                continue
            }

            let value = source.substring(with: match.range(at: 4))

            if Self.isSensitiveKey(source.substring(with: keyRange)) {
                remember(
                    value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>")),
                    field: source.substring(with: keyRange)
                )
            } else if value.first == "\"" || value.first == "'" {
                collectAssignments(String(value.dropFirst().dropLast()), depth: depth + 1)
            } else if value.contains("=") || value.contains(":"), depth + 1 < Self.maximumDepth {
                // Long colon-separated values are ordinary output, so their depth does not fail the export.
                collectAssignments(value, depth: depth + 1)
            }
        }
    }

    /// Locate quoted SSIDs by declared byte length because a name may itself contain an apostrophe.
    /// - Returns: Ascending ranges without the quotes. An inconsistent length extends the range to the end of the line.
    private static func networkNameRanges(in text: String) -> [Range<String.Index>] {
        scannedNetworks.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let prefix = Range(match.range, in: text), let digits = Range(match.range(at: 1), in: text),
                  let length = Int(text[digits]) else {
                return nil
            }

            let start = prefix.upperBound

            if let end = text.utf8.index(start, offsetBy: length, limitedBy: text.utf8.endIndex),
               end < text.utf8.endIndex, text.utf8[end] == UInt8(ascii: "'") {
                return start ..< end
            }

            // An already masked name no longer matches its declared length; the rest of the line is still evidence.
            if text[start...].hasPrefix("redacted'") {
                return nil
            }

            return start ..< (text[start...].firstIndex(where: \.isNewline) ?? text.endIndex)
        }
    }

    private mutating func rememberNetworkName(_ name: String) {
        // A shorter name can be an ordinary word or number in kernel output.
        guard name.utf8.count >= Self.minimumIdentifierBytes, name != "redacted" else {
            return
        }

        guard networkNames.count < Self.maximumNetworkNames || networkNames.contains(name) else {
            identifierLimitExceeded = true

            return
        }

        networkNames.insert(name)
    }

    /// Mask echoed SSIDs in raw command output only: a network named after the laptop must not erase its model
    /// from the structured report.
    private func maskNetworkNames(_ text: String) -> String {
        networkNamePattern?.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "redacted"
        ) ?? text
    }

    private func redactText(_ original: String) -> String {
        var result = Self.text(original)

        if let pattern = identifierPattern {
            result = pattern.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "redacted"
            )
        }

        return result
    }

    private mutating func prepareIdentifiers() throws {
        guard !identifierLimitExceeded else {
            throw CocoaError(.fileReadCorruptFile)
        }

        identifierPattern = try Self.literalPattern(identifiers)
        networkNamePattern = try Self.literalPattern(networkNames)
    }

    /// Longest-first alternation, so a value containing another one is masked whole.
    private static func literalPattern(_ values: Set<String>) throws -> NSRegularExpression? {
        guard !values.isEmpty else {
            return nil
        }

        return try NSRegularExpression(
            pattern: values.sorted(by: { $0.count > $1.count }).map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "|")
        )
    }

    private func redactValue(_ value: Any, depth: Int = 0) -> Any {
        guard depth < Self.maximumDepth else {
            return "[nested value omitted]"
        }

        if let dictionary = value as? NSDictionary {
            var result: [String: Any] = [:]
            let encodedData: Data?

            if dictionary["encoding"] as? String == "base64", let text = dictionary["data"] as? String,
               let decoded = Data(base64Encoded: text), decoded.count <= Self.maximumFileBytes {
                encodedData = redactValue(decoded, depth: depth + 1) as? Data
            } else {
                encodedData = nil
            }

            for (key, item) in dictionary {
                if let encodedData = encodedData, (key as? String) == "data" {
                    result["data"] = encodedData.base64EncodedString()
                    continue
                }

                if let encodedData = encodedData, (key as? String) == "bytes" {
                    result["bytes"] = encodedData.count
                    continue
                }

                guard let name = key as? String, !DiagnosticSnapshot.transientExports.contains(name) else {
                    continue
                }

                result[redactText(name)] = Self.isSensitiveKey(name) ? "redacted" : redactValue(item, depth: depth + 1)
            }

            return result
        }

        if let items = value as? [Any] {
            return items.map { redactValue($0, depth: depth + 1) }
        }

        if let text = value as? String {
            return redactText(text)
        }

        if let bytes = value as? Data {
            if let text = String(data: bytes, encoding: .utf8) {
                let sanitized = redactText(text)

                if sanitized != text {
                    return Data(sanitized.utf8)
                }
            }

            var result = bytes

            for sensitive in binaryIdentifiers {
                var offset = result.startIndex

                while let range = result.range(of: sensitive, in: offset ..< result.endIndex) {
                    result.replaceSubrange(range, with: repeatElement(UInt8(0x58), count: sensitive.count))
                    offset = range.upperBound
                }
            }

            return result
        }

        return value
    }

    private func readFile(_ file: URL) throws -> Data {
        let attributes = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])

        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, size <= Self.maximumFileBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumFileBytes + 1) ?? Data()

        guard data.count <= Self.maximumFileBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }

        return data
    }

    private func redactACPITable(_ original: Data) -> Data {
        guard original.count >= ACPI.headerBytes else {
            return original
        }

        var bytes = [UInt8](original)
        var offset = ACPI.headerBytes
        var changed = false

        // Recognize printable NUL-terminated payloads after AML StringPrefix (0x0d). Keep byte lengths.
        while offset < bytes.count {
            guard bytes[offset] == ACPI.stringPrefix else {
                offset += 1
                continue
            }

            let start = offset + 1
            var end = start

            while end < bytes.count, end - start <= Self.maximumIdentifierBytes, (32 ... 126).contains(bytes[end]) {
                end += 1
            }

            if end < bytes.count, bytes[end] == 0,
               bytes[start ..< end].allSatisfy({ (32 ... 126).contains($0) }),
               let text = String(bytes: bytes[start ..< end], encoding: .ascii), redactText(text) != text {
                for index in start ..< end {
                    bytes[index] = ACPI.maskByte
                }

                changed = true
            }

            if end < bytes.count, bytes[end] == 0 {
                offset = end + 1
            } else {
                offset += 1
            }
        }

        if changed {
            bytes[ACPI.checksumOffset] = 0
            bytes[ACPI.checksumOffset] = 0 &- bytes.reduce(UInt8(0), &+)
        }

        return Data(bytes)
    }
}
