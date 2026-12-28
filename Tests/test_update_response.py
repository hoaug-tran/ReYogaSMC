# SPDX-License-Identifier: GPL-2.0-only
"""Execute bounded response and redirect validation without making network requests."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'macOS URLSession required')
class UpdateResponseTests(unittest.TestCase):
    def test_response_redirects_and_byte_limit(self):
        source = (ROOT / 'ReYogaSMCApp/Preferences/Services/UpdateCoordinator.swift').read_text()
        response = function(source, 'private final class UpdateResponse')
        with tempfile.TemporaryDirectory() as name:
            root = pathlib.Path(name)
            main = root / 'main.swift'
            main.write_text(
                'import Foundation\n' + response + r'''
let session = URLSession(configuration: .ephemeral)
defer { session.invalidateAndCancel() }
let task = session.dataTask(with: URL(string: "https://api.github.com")!)
private let response = UpdateResponse(limit: 4)
let redirect = HTTPURLResponse(url: URL(string: "https://github.com")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
for url in ["http://github.com/file", "https://evil.invalid/file", "https://user@github.com/file", "https://github.com:443/file",
            "https://api.github.com/file"] {
    response.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: URL(string: url)!)) { request in
        precondition(request == nil, "Untrusted redirect accepted")
    }
}
for url in ["https://github.com/example/project/releases/download/v2.2.2/update.json",
            "https://release-assets.githubusercontent.com/asset", "https://objects.githubusercontent.com/asset"] {
    var followed = false
    response.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: URL(string: url)!)) { request in
        followed = request != nil
    }
    precondition(followed, "Release download redirect refused")
}
var allowed = false
let header = HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "4"])!
response.urlSession(session, dataTask: task, didReceive: header) { allowed = $0 == .allow }
precondition(allowed)
response.urlSession(session, dataTask: task, didReceive: Data([1, 2, 3, 4]))
precondition(response.data.count == 4)
response.urlSession(session, dataTask: task, didReceive: Data([5]))
precondition(response.error != nil && response.data.count == 4)
private let oversized = UpdateResponse(limit: 4)
let long = HTTPURLResponse(url: header.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "5"])!
oversized.urlSession(session, dataTask: task, didReceive: long) { precondition($0 == .cancel) }
precondition(oversized.error != nil)
print("PASS redirect scheme, host, credentials, ports, response size and stream limits")
''',
                encoding='utf-8',
            )
            built = subprocess.run(
                [
                    'swiftc',
                    '-swift-version',
                    '5',
                    str(ROOT / 'ReYogaSMCApp/Shared/LocalizedKey.swift'),
                    str(ROOT / 'ReYogaSMCApp/Shared/SupportError.swift'),
                    str(main),
                    '-o',
                    str(root / 'test'),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            run = subprocess.run([str(root / 'test')], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
