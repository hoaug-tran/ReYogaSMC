import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Result of a bounded release check, including transport, HTTP and version-selection outcomes.
enum ReleaseCheckResult {
    case transportFailure(String)
    case noPublicRelease
    case httpFailure(Int)
    case available(tag: String, url: URL)
    case upToDate
    case unversioned(tag: String, url: URL)
    case invalidResponse

    var succeeded: Bool {
        switch self {
        case .transportFailure, .httpFailure, .invalidResponse:
            return false
        default:
            return true
        }
    }
}

// Request and response policy; observable preferences and HUD updates stay on main.
enum ReleaseService {
    /// Maximum JSON response size in bytes, enforced while receiving data as well as against declared content length.
    private static let maximumResponseBytes = 1024 * 1024

    // A session supplies a serial delegate queue for its single release request.
    private final class Response: NSObject, URLSessionDataDelegate {
        private let version: String
        private let completion: (ReleaseCheckResult) -> Void
        private var body = Data()
        private var rejected = false

        init(version: String, completion: @escaping (ReleaseCheckResult) -> Void) {
            self.version = version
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
            completionHandler(
                url?.scheme == "https" && url?.host == "api.github.com" &&
                    url?.port == nil && url?.user == nil && url?.password == nil ? request : nil
            )
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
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
            completion(rejected ? .invalidResponse : parse(
                data: body,
                response: task.response,
                error: error,
                currentVersion: version
            ))
        }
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

    static func isStableVersion(_ candidate: String, newerThan currentVersion: String) -> Bool {
        let parts = currentVersion.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(parts[0])
        let hasPrerelease = parts.count == 2 && !parts[1].isEmpty

        switch candidate.compare(base, options: .numeric) {
        case .orderedDescending:
            return true
        case .orderedSame:
            return hasPrerelease
        case .orderedAscending:
            return false
        }
    }

    static func request(repository: String?) -> URLRequest? {
        guard let repository = repository, !repository.isEmpty,
              repository.allSatisfy({ $0 >= "0" && $0 <= "9" }), let identity = UInt64(repository), identity > 0,
              let url = URL(string: "https://api.github.com/repositories/\(repository)/releases/latest")
        else {
            return nil
        }
        // Repository IDs survive GitHub renames.
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ReYogaSMC", forHTTPHeaderField: "User-Agent")

        return request
    }

    @discardableResult
    static func check(
        request: URLRequest,
        currentVersion: String,
        completion: @escaping (ReleaseCheckResult) -> Void
    ) -> URLSessionDataTask {
        let delegate = Response(version: currentVersion, completion: completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()

        return task
    }

    static func parse(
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

        guard code == 200 else {
            return .httpFailure(code)
        }

        guard let data = data, data.count <= maximumResponseBytes,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, let link = json["html_url"] as? String,
              let apiLink = json["url"] as? String, let apiURL = URL(string: apiLink),
              apiURL.scheme == "https", apiURL.host == "api.github.com", apiURL.user == nil,
              apiURL.password == nil, apiURL.port == nil, apiURL.query == nil, apiURL.fragment == nil,
              !tag.isEmpty, let url = URL(string: link), url.scheme == "https", url.host == "github.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else {
            return .invalidResponse
        }

        let path = url.path.split(separator: "/", omittingEmptySubsequences: false)
        let apiPath = apiURL.path.split(separator: "/", omittingEmptySubsequences: false)

        guard path.count == 6, path[0].isEmpty, !path[1].isEmpty, !path[2].isEmpty,
              path[3] == "releases", path[4] == "tag", path[5] == tag,
              !path.contains("."), !path.contains(".."), apiPath.count == 6,
              apiPath[0].isEmpty, apiPath[1] == "repos", apiPath[2] == path[1], apiPath[3] == path[2],
              apiPath[4] == "releases", let releaseID = UInt64(apiPath[5]),
              releaseID > 0 else {
            return .invalidResponse
        }

        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        let numeric = !components.isEmpty && components
            .allSatisfy { !$0.isEmpty && $0.allSatisfy { $0 >= "0" && $0 <= "9" } }

        guard numeric else {
            return .unversioned(tag: tag, url: url)
        }

        return isStableVersion(version, newerThan: currentVersion)
            ? .available(tag: tag, url: url) : .upToDate
    }
}
