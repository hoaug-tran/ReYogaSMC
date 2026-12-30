// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Release identity shared by the app and the driver, such as `2.2.2` or `2.2.2-beta.4`.
/// Controls rely on driver properties and firmware values that change between releases, so the two must match.
struct DriverRelease: Equatable {
    enum Compatibility: Equatable {
        case matched
        /// Different but close releases: controls stay available and the user is asked to install a matching pair.
        case mismatched(app: String, driver: String)
        /// The driver has no release identity (built before 2.2.2) or is more than `maximumDistance` releases away.
        /// Firmware writes are refused; sensors keep working.
        case incompatible(app: String, driver: String?)

        var blocksControls: Bool {
            if case .incompatible = self {
                return true
            }

            return false
        }
    }

    /// Releases further apart than this cannot share controls.
    static let maximumDistance = 2
    static let blockedReason =
        "The driver comes from a different release than the app. Install both from the same release and restart."

    let major: Int
    let minor: Int
    let patch: Int
    /// Prerelease channel and number, such as ("beta", 4); nil for a stable release.
    let prerelease: (channel: String, number: Int)?

    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }

        guard numbers.count == 3, let major = numbers[0], let minor = numbers[1], let patch = numbers[2],
              major >= 0, minor >= 0, patch >= 0 else {
            return nil
        }

        self.major = major
        self.minor = minor
        self.patch = patch

        guard parts.count == 2 else {
            prerelease = nil
            return
        }

        let label = parts[1].split(separator: ".", omittingEmptySubsequences: false)

        guard label.count == 2, ["alpha", "beta", "rc"].contains(label[0]), let number = Int(label[1]), number > 0
        else {
            return nil
        }

        prerelease = (String(label[0]), number)
    }

    static func == (lhs: DriverRelease, rhs: DriverRelease) -> Bool {
        lhs.major == rhs.major && lhs.minor == rhs.minor && lhs.patch == rhs.patch &&
            lhs.prerelease?.channel == rhs.prerelease?.channel && lhs.prerelease?.number == rhs.prerelease?.number
    }

    /// Release order: version numbers first, then a prerelease before its stable release, then alpha, beta and rc
    /// by number.
    func isNewer(than other: DriverRelease) -> Bool {
        let numbers = [major, minor, patch]
        let otherNumbers = [other.major, other.minor, other.patch]

        guard numbers == otherNumbers else {
            return numbers.lexicographicallyPrecedes(otherNumbers) == false
        }

        switch (prerelease, other.prerelease) {
        case (nil, nil), (_?, nil):
            return false
        case (nil, _?):
            return true
        case let (left?, right?):
            let order = ["alpha", "beta", "rc"]
            let leftRank = order.firstIndex(of: left.channel) ?? 0
            let rightRank = order.firstIndex(of: right.channel) ?? 0

            return leftRank == rightRank ? left.number > right.number : leftRank > rightRank
        }
    }

    /// Number of releases between two identities; nil when the major or minor version differs.
    func distance(to other: DriverRelease) -> Int? {
        guard major == other.major, minor == other.minor else {
            return nil
        }

        guard patch == other.patch else {
            return abs(patch - other.patch)
        }

        switch (prerelease, other.prerelease) {
        case (nil, nil):
            return 0
        case let (left?, right?) where left.channel == right.channel:
            return abs(left.number - right.number)
        default:
            // A stable release and its prerelease, or two prerelease channels of one version.
            return 1
        }
    }

    /// `app` is the app's own release; `driver` is the driver's `ReleaseVersion` property, nil when it is absent.
    /// Different identities that cannot be parsed are treated as incompatible.
    static func compatibility(app: String, driver: String?) -> Compatibility {
        guard let driver = driver, !driver.isEmpty else {
            return .incompatible(app: app, driver: nil)
        }

        guard driver != app else {
            return .matched
        }

        guard let appRelease = DriverRelease(app), let driverRelease = DriverRelease(driver),
              let distance = appRelease.distance(to: driverRelease) else {
            return .incompatible(app: app, driver: driver)
        }

        if distance == 0 {
            return .matched
        }

        return distance > maximumDistance ? .incompatible(app: app, driver: driver) :
            .mismatched(app: app, driver: driver)
    }

    /// Turns every driver control off with one explanation when the releases cannot work together.
    static func gate(
        _ features: [String: HardwareFeatureStatus],
        compatibility: Compatibility
    ) -> [String: HardwareFeatureStatus] {
        guard compatibility.blocksControls else {
            return features
        }

        return features.mapValues { status in
            HardwareFeatureStatus(
                available: false,
                reason: blockedReason,
                backend: status.backend,
                state: status.state == .unsupported ? .unsupported : .firmwareBlocked
            )
        }
    }
}
