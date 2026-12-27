# SPDX-License-Identifier: GPL-2.0-only
"""Exercise persisted language choices and login-only window presentation."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
class ApplicationOptionsTests(unittest.TestCase):
    def test_language_persistence_and_login_presentation(self):
        source = (ROOT / 'ReYogaSMCApp/Preferences/ReYogaPreferences.swift').read_text(encoding='utf-8')
        methods = '\n'.join(function(source, signature) for signature in ('func setHideOnLogin(', 'func setLanguage(', 'func setAppearance('))
        fixture = r'''import Foundation
func localizedMessage(_ source: String) -> String { source }
enum ReYogaConstants { static let suiteName = "ReYogaOptionsTests-" + UUID().uuidString }
final class Preferences {
    let defaults: UserDefaults
    var hideOnLogin = false
    var language = AppLanguage.system
    var appearance = AppAppearance.auto
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    METHODS
}
let suite = ReYogaConstants.suiteName
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.register(defaults: ["AppleLanguages": ["en"]])
precondition(AppLanguage.saved(in: defaults) == .system)
let preferences = Preferences(defaults)
for language in AppLanguage.allCases {
    preferences.setLanguage(language)
    precondition(preferences.language == language)
    precondition(AppLanguage.saved(in: defaults) == language)
    if language == .system { precondition(defaults.persistentDomain(forName: suite)?["AppleLanguages"] == nil) }
    else { precondition(defaults.stringArray(forKey: "AppleLanguages") == [language.rawValue]) }
}
for (code, language) in [("en-US", AppLanguage.english), ("vi-VN", .vietnamese),
                          ("zh-Hans-CN", .simplifiedChinese), ("zh-CN", .simplifiedChinese), ("it-IT", .italian),
                          ("zh-Hant", .system), ("fr", .system)] {
    defaults.set([code], forKey: "AppleLanguages")
    precondition(AppLanguage.saved(in: defaults) == language)
}
defaults.set("invalid", forKey: "AppleLanguages")
precondition(AppLanguage.saved(in: defaults) == .system)
for hidden in [false, true] {
    preferences.setHideOnLogin(hidden)
    precondition(preferences.hideOnLogin == hidden && defaults.bool(forKey: "HideOnLogin") == hidden)
    for login in [false, true] {
        precondition(LaunchPresentation.showsWindow(isLoginLaunch: login, hideOnLogin: hidden) == !(login && hidden))
    }
}
precondition(AppAppearance.saved(in: defaults) == .auto)
for appearance in AppAppearance.allCases {
    preferences.setAppearance(appearance)
    precondition(preferences.appearance == appearance && AppAppearance.saved(in: defaults) == appearance)
    precondition((defaults.string(forKey: "AppAppearance") == nil) == (appearance == .auto))
}
defaults.set("sepia", forKey: "AppAppearance")
precondition(AppAppearance.saved(in: defaults) == .auto)
print("PASS language and appearance persistence, region aliases, malformed values, and login/manual launch matrix")
'''.replace('METHODS', methods)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory)
            (path / 'main.swift').write_text(fixture, encoding='utf-8')
            executable = path / 'options'
            result = subprocess.run(
                [
                    'swiftc',
                    '-swift-version',
                    '5',
                    str(ROOT / 'ReYogaSMCApp/Preferences/ApplicationOptions.swift'),
                    str(path / 'main.swift'),
                    '-o',
                    str(executable),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            run = subprocess.run([str(executable)], capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)


class ApplicationOptionsWiringTests(unittest.TestCase):
    def test_login_detection_and_explicit_reopen(self):
        source = (ROOT / 'ReYogaSMCApp/Application/AppDelegate.swift').read_text(encoding='utf-8')
        startup = function(source, 'func applicationDidFinishLaunching(')
        self.assertIn('keyAELaunchedAsLogInItem', startup)
        self.assertIn('LaunchPresentation.showsWindow(', startup)
        self.assertIn('ReYogaPreferences.shared.hideOnLogin', startup)
        reopen = function(source, 'func applicationShouldHandleReopen(')
        self.assertIn('showControlsWindow()', reopen)
        helper = (ROOT / 'ReYogaSMCHelper/main.swift').read_text(encoding='utf-8')
        self.assertIn('configuration.arguments = ["--login-item"]', helper)
        self.assertIn('configuration.activates = false', helper)


if __name__ == '__main__':
    unittest.main()
