# SPDX-License-Identifier: GPL-2.0-only
"""Compile the production release policy without networking or app UI."""

import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class ReleaseServiceTests(unittest.TestCase):
    def test_preview_flags_are_debug_only(self):
        source = ROOT / 'ReYogaSMCApp/Shared/ReYogaConstants.swift'
        with tempfile.TemporaryDirectory() as directory:
            main = pathlib.Path(directory) / 'main.swift'
            main.write_text("""
#if DEBUG
precondition(ReYogaConstants.isRendering && ReYogaConstants.reviewExpanded && ReYogaConstants.isCheckingDriver)
#else
precondition(!ReYogaConstants.isRendering && !ReYogaConstants.reviewExpanded && !ReYogaConstants.isCheckingDriver)
#endif
""")
            for flags in (['-D', 'DEBUG'], ['-O']):
                with self.subTest(flags=flags):
                    binary = main.with_suffix('.exe')
                    subprocess.run(
                        ['swiftc', '-swift-version', '5', *flags, str(source), str(main), '-o', str(binary)],
                        check=True,
                        timeout=60,
                    )
                    subprocess.run(
                        [str(binary), '--render-ui', '--check-missing-driver'],
                        timeout=10,
                        env=dict(os.environ, REYOGA_UI_EXPANDED='1'),
                        check=True,
                    )

    def test_failed_attempt_retry_and_stop_cancel_late_publication(self):
        source = (ROOT / 'ReYogaSMCApp/Preferences/ReYogaPreferences.swift').read_text()
        policy = (ROOT / 'ReYogaSMCApp/Preferences/Services/ReleaseService.swift').read_text()
        methods = '\n'.join(
            function(source, signature)
            for signature in (
                'func stop(',
                'static func pastDate(',
                'private func checkIfDue(',
                'func checkForUpdates(',
                'func setAutomaticUpdates(',
            )
        )
        fixture = r'''
import Foundation
import Dispatch
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
ENUM
final class FakeTask {var cancelled=false;func cancel(){cancelled=true}}
final class ReYogaDiagnostics {static let shared=ReYogaDiagnostics();func record(_ e:String,_ d:[String:Any]){}}
var hud=0
func localizedMessage(_ key:String,_ args:CVarArg...)->String{String(format:key,arguments:args)}
func showOSDRaw(_ message:String,duration:UInt32=1000){hud += 1}
enum UpdateCoordinator {static func rateLimitMessage(_ reset:Date?)->String{"rate limited"}}
enum ReleaseService {
    static var completions:[(ReleaseCheckResult)->Void]=[]
    static func installedVersion()->String?{"0"}
    static func request(repositoryID:String?,repositoryURL:String?,channel:UpdateChannel)->URLRequest?{URLRequest(url:URL(string:"https://fixture.invalid")!)}
    static func check(request:URLRequest,currentVersion:String,channel:UpdateChannel,completion:@escaping(ReleaseCheckResult)->Void)->FakeTask{
        completions.append(completion);return FakeTask()
    }
}
final class ReYogaPreferences {
    let defaults:UserDefaults
    var timer:Timer?,updateTask:FakeTask?,releaseURL:URL?
    var updateGeneration:UInt64=0
    var stopped=false,checking=false,automaticUpdates=true
    var updateStatus=""
    var updateChannel=UpdateChannel.stable
    var lastUpdateCheck:Date?
    init(_ defaults:UserDefaults){self.defaults=defaults}
    func due(){checkIfDue()}
    // METHODS
}
func drainMain(){var drained=false;DispatchQueue.main.async{drained=true};let deadline=Date().addingTimeInterval(2)
while !drained && Date()<deadline{_ = RunLoop.current.run(mode:.default,before:deadline)};precondition(drained)}
do {
    let name="ReYogaUpdateTest-"+UUID().uuidString
    let defaults=UserDefaults(suiteName:name)!
    defer{defaults.removePersistentDomain(forName:name)}
    let prefs=ReYogaPreferences(defaults)
    prefs.due();precondition(ReleaseService.completions.count==1)
    ReleaseService.completions[0](.httpFailure(503));drainMain()
    precondition(defaults.object(forKey:"LastUpdateCheck")==nil,"Failed attempt suppressed retry for a day")
    precondition(prefs.lastUpdateCheck==nil,"Failed check published a successful timestamp")
    prefs.due();precondition(ReleaseService.completions.count==1,"Failure retry ignored cooldown")
    defaults.set(Date.distantPast,forKey:"LastUpdateAttempt")
    prefs.due();precondition(ReleaseService.completions.count==2)
    let task=prefs.updateTask!;let oldStatus=prefs.updateStatus
    prefs.stop();precondition(task.cancelled)
    ReleaseService.completions[1](.available(tag:"v9.9.9",url:URL(string:"https://github.com/fixture/release")!));drainMain()
    precondition(prefs.releaseURL==nil && prefs.updateStatus==oldStatus && hud==0,"Stopped request published or showed HUD")
    precondition(prefs.lastUpdateCheck==nil,"Stopped request published a successful timestamp")
    let active=ReYogaPreferences(defaults)
    active.checkForUpdates(manual:false)
    ReleaseService.completions[2](.upToDate);drainMain()
    precondition(active.lastUpdateCheck != nil && active.lastUpdateCheck == defaults.object(forKey:"LastUpdateCheck") as? Date,
                 "Successful timestamp did not match persisted state")
    // A clock that was ahead must not stop automatic checks until that date arrives.
    let future=Date().addingTimeInterval(365*86_400)
    precondition(ReYogaPreferences.pastDate(future)==nil && ReYogaPreferences.pastDate("bad")==nil)
    precondition(ReYogaPreferences.pastDate(Date.distantPast)==Date.distantPast)
    defaults.set(future,forKey:"LastUpdateCheck");defaults.set(future,forKey:"LastUpdateAttempt")
    let ahead=ReYogaPreferences(defaults)
    ahead.due();precondition(ReleaseService.completions.count==4,"A future timestamp suppressed the check")
    precondition(ahead.checking && !ahead.updateStatus.isEmpty)
    ahead.setAutomaticUpdates(false)
    precondition(!ahead.checking && ahead.updateStatus.isEmpty,"A cancelled check left its progress message")
    ahead.updateStatus="finished";ahead.setAutomaticUpdates(false)
    precondition(ahead.updateStatus=="finished","Turning checks off cleared a finished result")
}
print("PASS production update retry and cancellation")
'''.replace('ENUM', function(policy, 'enum ReleaseCheckResult') + '\n' + function(policy, 'enum UpdateChannel')).replace('// METHODS', methods)
        with tempfile.TemporaryDirectory() as directory:
            source_path = pathlib.Path(directory) / 'main.swift'
            source_path.write_text(fixture)
            executable = source_path.with_suffix('.exe')
            build = subprocess.run(
                ['swiftc', '-swift-version', '5', str(source_path), '-o', str(executable)],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=10)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    def test_request_and_response_boundaries(self):
        fixture = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

for repository: String? in [nil, "", "invalid", "-1", "0", "+1", "18446744073709551616"] {
    assert(ReleaseService.request(repositoryID: repository, repositoryURL: nil, channel: .prerelease) == nil)
}
for page: String? in [nil, "", "not a URL", "http://github.com/example/project", "https://github.com/example",
                      "https://github.com/example/project/releases", "https://github.com.evil.test/example/project",
                      "https://api.github.com/example/project", "https://user@github.com/example/project",
                      "https://github.com:444/example/project", "https://github.com/example/project?tab=1",
                      "https://github.com/example/project#top", "https://github.com/../project", "https://github.com/example/."] {
    assert(ReleaseService.request(repositoryID: "123", repositoryURL: page, channel: .stable) == nil)
}
// Stable reads the github.com page that redirects to the latest release; it ignores the repository ID.
let request = ReleaseService.request(repositoryID: nil, repositoryURL: "https://github.com/example/project", channel: .stable)!
assert(request.url!.absoluteString == "https://github.com/example/project/releases/latest")
assert(request.value(forHTTPHeaderField: "Accept") == nil)
let listRequest = ReleaseService.request(repositoryID: "123", repositoryURL: nil, channel: .prerelease)!
assert(listRequest.url!.absoluteString == "https://api.github.com/repositories/123/releases?per_page=20")
assert(listRequest.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
for request in [request, listRequest] {
    assert(request.timeoutInterval == 20 && request.value(forHTTPHeaderField: "User-Agent") == "ReYogaSMC")
}

func latest(_ page: String = "https://github.com/example/project/releases/tag/v2.2.0", status: Int = 200,
            headers: [String: String]? = nil, error: Error? = nil, current: String = "2.1.1") -> ReleaseCheckResult {
    let response = HTTPURLResponse(url: URL(string: page)!, statusCode: status, httpVersion: nil, headerFields: headers)!
    return ReleaseService.parseLatest(response: error == nil ? response : nil, error: error, currentVersion: current)
}
func release(_ tag: String, id: Int, repository: String = "example/project", draft: Bool = false) -> [String: Any] {
    ["tag_name": tag, "draft": draft, "url": "https://api.github.com/repos/\(repository)/releases/\(id)",
     "html_url": "https://github.com/\(repository)/releases/tag/\(tag)"]
}
func list(_ releases: [[String: Any]], current: String) -> ReleaseCheckResult {
    let data = try! JSONSerialization.data(withJSONObject: releases)
    let response = HTTPURLResponse(url: listRequest.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    return ReleaseService.parseList(data: data, response: response, error: nil, currentVersion: current)
}
// The prerelease channel offers the newest identity in the list, stable or not, regardless of list order.
let betas = [release("v2.2.2-beta.4", id: 4), release("v2.2.2-beta.5", id: 5), release("v2.2.1", id: 1)]
guard case .available(let betaTag, _) = list(betas, current: "2.2.2-beta.4"), betaTag == "v2.2.2-beta.5" else {
    fatalError("newer beta not offered")
}
guard case .upToDate = list(betas, current: "2.2.2-beta.5") else { fatalError("current beta offered again") }
guard case .available(let finalTag, _) = list(betas + [release("v2.2.2", id: 6)], current: "2.2.2-beta.5"),
      finalTag == "v2.2.2" else { fatalError("stable release did not follow its betas") }
guard case .available(let rcTag, _) = list([release("v2.2.2-rc.1", id: 7), release("v2.2.2-beta.9", id: 8)],
    current: "2.2.1"), rcTag == "v2.2.2-rc.1" else { fatalError("rc did not follow beta") }
guard case .upToDate = list([release("v2.2.3-beta.1", id: 9, draft: true), release("v2.2.2", id: 6)], current: "2.2.2")
else {
    fatalError("draft offered")
}
guard case .noPublicRelease = list([release("v2.2.3-beta.1", id: 9, draft: true)], current: "2.2.2") else {
    fatalError("draft-only list treated as public")
}
guard case .noPublicRelease = list([], current: "2.2.2") else { fatalError("empty list hidden") }
guard case .invalidResponse = list([release("v2.2.2-beta.5", id: 5), release("v9.0.0", id: 2, repository: "other/project")],
    current: "2.2.2-beta.4") else { fatalError("release from another repository accepted") }
guard case .unversioned = list([release("nightly", id: 3)], current: "2.2.2") else { fatalError("unversioned list hidden") }
let objectResponse = HTTPURLResponse(url: listRequest.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
guard case .invalidResponse = ReleaseService.parseList(data: try! JSONSerialization.data(withJSONObject: release("v3.0.0", id: 3)),
    response: objectResponse, error: nil, currentVersion: "2.2.2") else { fatalError("object accepted as list") }
guard case .invalidResponse = list((1...21).map { release("v2.2.\($0)", id: $0) }, current: "2.2.2") else {
    fatalError("oversized release list accepted")
}
if case .available(let tag, let page) = latest() {
    assert(tag == "v2.2.0" && page.absoluteString == "https://github.com/example/project/releases/tag/v2.2.0")
} else { fatalError("new release lost") }
for tag in ["v2.1.1", "2.0.9"] {
    guard case .upToDate = latest("https://github.com/example/project/releases/tag/\(tag)") else { fatalError("older release offered") }
}
guard case .available = latest("https://github.com/example/project/releases/tag/2.10.0") else { fatalError("numeric ordering lost") }
guard case .unversioned = latest("https://github.com/example/project/releases/tag/v2.2.0-beta") else {
    fatalError("prerelease policy changed")
}
assert(ReleaseService.formatVersion("2.2.2", prerelease: nil) == "2.2.2")
assert(ReleaseService.formatVersion("2.2.2", prerelease: "") == "2.2.2")
assert(ReleaseService.formatVersion("2.2.2", prerelease: "beta.1") == "2.2.2-beta.1")
assert(ReleaseService.formatVersion("2.2.2", prerelease: " rc.2 ") == "2.2.2-rc.2")
assert(ReleaseService.formatVersion("", prerelease: "beta.1") == nil)
assert(ReleaseService.isNewerVersion("2.2.2", than: "2.2.2-beta.1"))
assert(ReleaseService.isNewerVersion("2.2.2", than: "2.2.2-rc.1"))
assert(!ReleaseService.isNewerVersion("2.2.2", than: "2.2.2"))
assert(!ReleaseService.isNewerVersion("2.2.1", than: "2.2.2-beta.1"))
assert(ReleaseService.isNewerVersion("2.10.0", than: "2.2.2-beta.1"))
assert(ReleaseService.isNewerVersion("2.2.2-beta.5", than: "2.2.2-beta.4"))
assert(!ReleaseService.isNewerVersion("2.2.2-beta.4", than: "2.2.2-beta.5"))
assert(ReleaseService.isNewerVersion("2.2.2-rc.1", than: "2.2.2-beta.9"))
assert(!ReleaseService.isNewerVersion("2.2.2-beta.1", than: "2.2.2"))
assert(ReleaseService.isNewerVersion("2.2.3-alpha.1", than: "2.2.2"))
assert(ReleaseService.isNewerVersion("2.2.2", than: "0"))
assert(!ReleaseService.isNewerVersion("2.2", than: "0"))
guard case .available(let stableTag, _) = latest("https://github.com/example/project/releases/tag/v2.2.2", current: "2.2.2-beta.1"),
      stableTag == "v2.2.2" else { fatalError("beta did not upgrade to stable release") }
guard case .upToDate = latest("https://github.com/example/project/releases/tag/v2.2.1", current: "2.2.2-beta.1") else {
    fatalError("beta offered older stable downgrade")
}
// A repository without releases redirects to its release list; a missing repository answers 404.
guard case .noPublicRelease = latest("https://github.com/example/project/releases") else { fatalError("empty release list hidden") }
guard case .noPublicRelease = latest(status: 404) else { fatalError("404 policy lost") }
guard case .httpFailure(503) = latest(status: 503) else { fatalError("HTTP error hidden") }
guard case .rateLimited(let reset?) = latest(status: 429, headers: ["Retry-After": "60"]),
      abs(reset.timeIntervalSinceNow - 60) < 5 else { fatalError("web rate limit hidden") }
guard case .transportFailure = latest(error: URLError(.timedOut)) else { fatalError("transport failure hidden") }
guard case .invalidResponse = ReleaseService.parseLatest(response: nil, error: nil, currentVersion: "2.1.1") else {
    fatalError("missing response accepted")
}
guard case .available = latest("https://github.com/renamed/new-project/releases/tag/v2.2.0") else { fatalError("repository rename rejected") }
for page in ["http://github.com/example/project/releases/tag/v3", "https://github.com.evil.test/a/b/releases/tag/v3",
             "https://api.github.com/example/project/releases/tag/v3", "https://github.com/example/project/issues/1",
             "https://github.com/example/project/releases/download/v2.2.0", "https://github.com/example/project/releases/tag",
             "https://github.com/example/project/releases/tag/v2.2.0/extra",
             "https://user@github.com/example/project/releases/tag/v2.2.0",
             "https://github.com:444/example/project/releases/tag/v2.2.0",
             "https://github.com/example/project/releases/tag/v2.2.0?other=true",
             "https://github.com/example/project/releases/tag/v2.2.0#notes"] {
    guard case .invalidResponse = latest(page) else { fatalError("untrusted release page accepted: \(page)") }
}
let response = HTTPURLResponse(url: listRequest.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
for data: Data? in [nil, Data("not JSON".utf8), Data("{}".utf8)] {
    guard case .invalidResponse = ReleaseService.parseList(data: data, response: response, error: nil,
        currentVersion: "2.1.1") else { fatalError("invalid response accepted") }
}
let large = try! JSONSerialization.data(withJSONObject: [["tag_name": "v3", "html_url": "https://github.com/example/project/releases/tag/v3",
    "body": String(repeating: "a", count: 1024 * 1024)]])
guard case .invalidResponse = ReleaseService.parseList(data: large, response: response, error: nil,
    currentVersion: "2.1.1") else { fatalError("oversized metadata accepted") }
for apiLink in ["https://api.github.com/repos/other/project/releases/42",
                "https://api.github.com/repos/example/project/issues/42", "https://evil.test/repos/example/project/releases/42",
                "http://api.github.com/repos/example/project/releases/42", "https://api.github.com/repos/example/project/releases/0",
                "https://user@api.github.com/repos/example/project/releases/42",
                "https://api.github.com/repos/example/project/releases/42?next=1"] {
    let entry: [String: Any] = ["tag_name": "v2.2.0", "url": apiLink, "html_url": "https://github.com/example/project/releases/tag/v2.2.0"]
    guard case .invalidResponse = list([entry], current: "2.1.1") else { fatalError("unrelated release identity accepted") }
}
for link in ["http://github.com/example/project/releases/tag/v2.2.0", "https://github.com/example/project/issues/1",
             "https://github.com/example/project/releases/tag/v9.0.0", "https://github.com:444/example/project/releases/tag/v2.2.0"] {
    let entry: [String: Any] = ["tag_name": "v2.2.0", "url": "https://api.github.com/repos/example/project/releases/42", "html_url": link]
    guard case .invalidResponse = list([entry], current: "2.1.1") else { fatalError("untrusted release URL accepted") }
}
print("PASS release request, versions, failures and URL boundaries")
'''
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            path = directory / 'main.swift'
            path.write_text(fixture, encoding='utf-8')
            executable = directory / 'release-policy'
            build = subprocess.run(
                [
                    'swiftc',
                    '-swift-version',
                    '5',
                    str(ROOT / 'ReYogaSMCApp/Preferences/Services/ReleaseService.swift'),
                    str(ROOT / 'ReYogaSMCApp/Hardware/Driver/DriverRelease.swift'),
                    str(ROOT / 'ReYogaSMCApp/Hardware/Controls/HardwareFeatureStatus.swift'),
                    str(path),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


if __name__ == '__main__':
    unittest.main()
