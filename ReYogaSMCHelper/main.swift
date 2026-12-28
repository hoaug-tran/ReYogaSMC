// SPDX-License-Identifier: GPL-2.0-only
//  Created by Zhen on 10/12/20.
//  Copyright © 2020 Zhen. All rights reserved.
import AppKit

/// Login-item entry point. Resolve the containing app, launch it without activation, then exit.
class AppDelegate: NSObject, NSApplicationDelegate {
    /// Remove the stable `Helper` bundle-ID suffix and forward the main app's saved language.
    /// Application-launch errors show a localized alert; invalid helper identity/path terminates silently.
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        guard let identifier = Bundle.main.bundleIdentifier, identifier.hasSuffix("Helper") else {
            NSApp.terminate(nil)

            return
        }

        let mainBundleID = String(identifier.dropLast("Helper".count))
        let bundlePath = Bundle.main.bundlePath as NSString

        guard NSRunningApplication.runningApplications(withBundleIdentifier: mainBundleID).isEmpty else {
            return NSApp.terminate(self)
        }

        let pathComponents = bundlePath.pathComponents

        // Helper.app is nested at Contents/Library/LoginItems inside the main app.
        guard pathComponents.count > 4 else {
            NSApp.terminate(nil)

            return
        }

        let path = NSString.path(withComponents: Array(pathComponents.dropLast(4)))

        let appBundle = Bundle(path: path) ?? .main
        // AppleLanguages is Foundation's persisted localization preference for the main bundle.
        let preferences = UserDefaults(suiteName: mainBundleID)?.stringArray(forKey: "AppleLanguages")
        let language = Bundle.preferredLocalizations(from: appBundle.localizations, forPreferences: preferences).first
        let messages = language.flatMap { appBundle.path(forResource: $0, ofType: "lproj") }
            .flatMap(Bundle.init(path:)) ?? appBundle
        let configuration = NSWorkspace.OpenConfiguration()
        // The main app uses this startup flag to honor its hide-on-login preference.
        configuration.arguments = ["--login-item"]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error = error {
                    let alert = NSAlert()
                    alert.messageText = messages.localizedString(
                        forKey: "Could not open ReYogaSMC",
                        value: nil,
                        table: nil
                    )
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.addButton(withTitle: messages.localizedString(forKey: "OK", value: nil, table: nil))
                    alert.runModal()
                }

                NSApp.terminate(nil)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
