// SPDX-License-Identifier: GPL-2.0-only
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Result of a bounded release check, including transport, HTTP and version-selection outcomes.
enum ReleaseCheckResult {
    case transportFailure(String)
    case noPublicRelease
    case httpFailure(Int)
    /// GitHub refused the request under its rate limit; the date is when the limit resets, when it said so.
    case rateLimited(Date?)
    case available(tag: String, url: URL)
    case upToDate
    case unversioned(tag: String, url: URL)
    case invalidResponse

    var succeeded: Bool {
        switch self {
        case .transportFailure, .httpFailure, .rateLimited, .invalidResponse:
            return false
        default:
            return true
        }
    }
}

/// Which published releases an update check considers. Stable reads GitHub's latest release, which never is a
/// prerelease, from the redirect of its github.com page. Prerelease reads the recent release list from the GitHub
/// API and offers the newest stable or prerelease build.
enum UpdateChannel: String, CaseIterable {
    case stable
    case prerelease
}

// Request and response policy; observable preferences and HUD updates stay on main.
enum ReleaseService {
    /// Releases read from the list for the prerelease channel, newest first.
    private static let releaseListLimit = 20

    /// Maximum JSON response size in bytes, enforced while receiving data as well as against declared content length.
    private static let maximumResponseBytes = 1024 * 1024

    // A session supplies a serial delegate queue for its single release request.
    private final class Response: NSObject, URLSessionDataDelegate {
        private let version: String
        private let channel: UpdateChannel
        private let completion: (ReleaseCheckResult) -> Void
        private var body = Data()
        private var rejected = false
        /// The latest release page response; its URL names the tag, so the page itself is not downloaded.
        private var latestPage: URLResponse?

        init(version: String, channel: UpdateChannel, completion: @escaping (ReleaseCheckResult) -> Void) {
            self.version = version
            self.channel = channel
            self.completion = completion
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let url = request.url
            let host = channel == .stable ? "github.com" : "api.github.com"
            completionHandler(
                url?.scheme == "https" && url?.host == host &&
                    url?.port == nil && url?.user == nil && url?.password == nil ? request : nil
            )
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if channel == .stable {
                latestPage = response
                completionHandler(.cancel)

                return
            }

            rejected = response.expectedContentLength > Int64(maximumResponseBytes)
            completionHandler(rejected ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !rejected else {
                return
            }

            guard data.count <= maximumResponseBytes - body.count else {
                rejected = true
                dataTask.cancel()

                return
            }

            body.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            session.finishTasksAndInvalidate()

            if channel == .stable {
                // Cancelling the page body ends the task with an error once its response has arrived.
                completion(parseLatest(
                    response: latestPage,
                    error: latestPage == nil ? error : nil,
                    currentVersion: version
                ))

                return
            }

            completion(rejected ? .invalidResponse : parseList(
                data: body,
                response: task.response,
                error: error,
                currentVersion: version
            ))
        }
    }

    /// The configured repository page, accepted only as https://github.com/<owner>/<name>.
    static func repositoryPage(_ text: String?) -> URL? {
        guard let text = text, let url = URL(string: text), url.scheme == "https", url.host == "github.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else {
            return nil
        }

        let path = url.path.split(separator: "/", omittingEmptySubsequences: false)

        guard path.count == 3, path[0].isEmpty,
              !path.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return nil
        }

        return url
    }

    /// GitHub answers 429, or 403 with no requests left, when an address exceeds its anonymous API limit.
    static func isRateLimited(_ response: HTTPURLResponse) -> Bool {
        response.statusCode == 429 ||
            (response.statusCode == 403 && response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0")
    }

    /// When the rate limit lifts, from `x-ratelimit-reset` (Unix seconds) or `retry-after` (seconds from now).
    static func rateLimitReset(_ response: HTTPURLResponse, now: Date = Date()) -> Date? {
        if let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init),
           reset > 0 {
            return Date(timeIntervalSince1970: reset)
        }

        if let delay = response.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init), delay >= 0 {
            return now.addingTimeInterval(delay)
        }

        return nil
    }

    static func formatVersion(_ shortVersion: String?, prerelease: String?) -> String? {
        guard let base = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty else {
            return nil
        }

        let tag = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return tag.isEmpty ? base : "\(base)-\(tag)"
    }

    static func installedVersion(bundle: Bundle = .main) -> String? {
        formatVersion(
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            prerelease: bundle.object(forInfoDictionaryKey: "ReYogaPrereleaseTag") as? String
        )
    }

    /// True when `candidate` is a release identity after `currentVersion`, such as 2.2.2-beta.5 after
    /// 2.2.2-beta.4, or 2.2.2 after 2.2.2-rc.1. An unreadable installed version counts as older than any release.
    static func isNewerVersion(_ candidate: String, than currentVersion: String) -> Bool {
        guard let candidate = DriverRelease(candidate) else {
            return false
        }

        guard let current = DriverRelease(currentVersion) else {
            return true
        }

        return candidate.isNewer(than: current)
    }

    /// The request for one update check. Stable asks github.com for the latest release page, which does not count
    /// against the API limit that GitHub shares between everyone behind one public address. Prerelease reads the
    /// API release list by repository ID, which survives GitHub renames.
    static func request(repositoryID: String?, repositoryURL: String?, channel: UpdateChannel) -> URLRequest? {
        let url: URL?

        switch channel {
        case .stable:
            url = repositoryPage(repositoryURL)?.appendingPathComponent("releases/latest")
        case .prerelease:
            guard let repository = repositoryID, !repository.isEmpty,
                  repository.allSatisfy({ $0 >= "0" && $0 <= "9" }), let identity = UInt64(repository), identity > 0
            else {
                return nil
            }

            url = URL(string: "https://api.github.com/repositories/\(repository)/releases?per_page=\(releaseListLimit)")
        }

        guard let url = url else {
            return nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("ReYogaSMC", forHTTPHeaderField: "User-Agent")

        if channel == .prerelease {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        }

        return request
    }

    @discardableResult
    static func check(
        request: URLRequest,
        currentVersion: String,
        channel: UpdateChannel,
        completion: @escaping (ReleaseCheckResult) -> Void
    ) -> URLSessionDataTask {
        let delegate = Response(version: currentVersion, channel: channel, completion: completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()

        return task
    }

    /// Read the tag from the page github.com redirected the latest release to. A repository without releases
    /// redirects to its release list instead.
    static func parseLatest(response: URLResponse?, error: Error?, currentVersion: String) -> ReleaseCheckResult {
        if let error = error {
            return .transportFailure(error.localizedDescription)
        }

        guard let response = response as? HTTPURLResponse, let page = response.url, page.scheme == "https",
              page.host == "github.com", page.user == nil, page.password == nil, page.port == nil,
              page.query == nil, page.fragment == nil else {
            return .invalidResponse
        }

        let code = response.statusCode

        if code == 404 {
            return .noPublicRelease
        }

        if isRateLimited(response) {
            return .rateLimited(rateLimitReset(response))
        }

        guard code == 200 else {
            return .httpFailure(code)
        }

        let path = page.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)

        guard path.count >= 4, path[0].isEmpty, !path[1].isEmpty, !path[2].isEmpty, path[3] == "releases",
              !path.contains("."), !path.contains("..") else {
            return .invalidResponse
        }

        if path.count == 4 {
            return .noPublicRelease
        }

        guard path.count == 6, path[4] == "tag", !path[5].isEmpty else {
            return .invalidResponse
        }

        let tag = path[5]
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag

        guard DriverRelease(version) != nil else {
            return .unversioned(tag: tag, url: page)
        }

        return isNewerVersion(version, than: currentVersion) ? .available(tag: tag, url: page) : .upToDate
    }

    /// Read the API release list and pick the newest published identity.
    static func parseList(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        currentVersion: String
    ) -> ReleaseCheckResult {
        if let error = error {
            return .transportFailure(error.localizedDescription)
        }

        guard let response = response as? HTTPURLResponse, let source = response.url,
              source.scheme == "https", source.host == "api.github.com", source.user == nil,
              source.password == nil, source.port == nil else {
            return .invalidResponse
        }

        let code = response.statusCode

        if code == 404 {
            return .noPublicRelease
        }

        if isRateLimited(response) {
            return .rateLimited(rateLimitReset(response))
        }

        guard code == 200 else {
            return .httpFailure(code)
        }

        guard let data = data, data.count <= maximumResponseBytes,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return .invalidResponse
        }

        guard let list = json as? [[String: Any]], list.count <= releaseListLimit else {
            return .invalidResponse
        }

        // Drafts are not public; GitHub lists them only to maintainers.
        let entries = list.filter { $0["draft"] as? Bool != true }

        var releases: [PublishedRelease] = []

        for entry in entries {
            // One release with an untrusted identity, or from another repository, rejects the whole response.
            guard let release = PublishedRelease(entry),
                  releases.first.map({ $0.repository == release.repository }) ?? true else {
                return .invalidResponse
            }

            releases.append(release)
        }

        guard let first = releases.first else {
            return .noPublicRelease
        }

        let versioned = releases.compactMap { release in DriverRelease(release.version).map { (release, $0) } }

        guard var newest = versioned.first else {
            return .unversioned(tag: first.tag, url: first.url)
        }

        for candidate in versioned.dropFirst() where candidate.1.isNewer(than: newest.1) {
            newest = candidate
        }

        return isNewerVersion(newest.0.version, than: currentVersion)
            ? .available(tag: newest.0.tag, url: newest.0.url) : .upToDate
    }

    /// A release whose tag, web page and API identity belong to one repository on github.com.
    private struct PublishedRelease {
        let tag: String
        let url: URL
        /// Owner and name from the release page path.
        let repository: String
        /// The tag without its leading "v".
        var version: String {
            tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        }

        init?(_ json: [String: Any]) {
            guard let tag = json["tag_name"] as? String, let link = json["html_url"] as? String,
                  let apiLink = json["url"] as? String, let apiURL = URL(string: apiLink),
                  apiURL.scheme == "https", apiURL.host == "api.github.com", apiURL.user == nil,
                  apiURL.password == nil, apiURL.port == nil, apiURL.query == nil, apiURL.fragment == nil,
                  !tag.isEmpty, let url = URL(string: link), url.scheme == "https", url.host == "github.com",
                  url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else {
                return nil
            }

            let path = url.path.split(separator: "/", omittingEmptySubsequences: false)
            let apiPath = apiURL.path.split(separator: "/", omittingEmptySubsequences: false)

            guard path.count == 6, path[0].isEmpty, !path[1].isEmpty, !path[2].isEmpty,
                  path[3] == "releases", path[4] == "tag", path[5] == tag,
                  !path.contains("."), !path.contains(".."), apiPath.count == 6,
                  apiPath[0].isEmpty, apiPath[1] == "repos", apiPath[2] == path[1], apiPath[3] == path[2],
                  apiPath[4] == "releases", let releaseID = UInt64(apiPath[5]),
                  releaseID > 0 else {
                return nil
            }

            self.tag = tag
            self.url = url
            repository = path[1] + "/" + path[2]
        }
    }
}
