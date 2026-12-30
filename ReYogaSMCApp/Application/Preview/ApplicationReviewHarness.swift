// SPDX-License-Identifier: GPL-2.0-only
#if DEBUG
    import AppKit
    import SwiftUI
    import IOKit

    // Explicit entry point; release startup never interprets review-only arguments.
    enum ApplicationReviewHarness {
        static var isRendering: Bool {
            ReYogaConstants.isRendering
        }

        static func startIfRequested(
            manager: HardwareManager,
            hasDriverConnection: @escaping () -> Bool,
            setupWindows: () -> Void
        ) -> Bool {
            if isRendering {
                renderUIReview(manager: manager)

                return true
            }

            guard ReYogaConstants.isCheckingDriver else {
                return false
            }

            manager.setDriverState(
                .missing,
                message: "ReYogaSMC.kext is required. Install a compatible driver and restart macOS."
            )
            setupWindows()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let clean = !hasDriverConnection() && manager.driverState == .missing
                print(
                    clean ? "PASS missing driver: no client; independent sensors and recovery controls available" :
                        "FAIL missing-driver startup"
                )
                NSApp.terminate(nil)
            }

            return true
        }

        private static func renderUIReview(manager: HardwareManager) {
            let fixture: NSDictionary? = ProcessInfo.processInfo.environment["REYOGA_UI_FIXTURE"].flatMap { path in
                guard let data = FileManager.default.contents(atPath: path) else {
                    return nil
                }

                return (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
            }

            if let fixture = fixture {
                manager.loadUIFixture(fixture)
            } else {
                let service = IOServiceGetMatchingService(kIOMasterPortDefault, IOServiceMatching("IdeaVPC"))

                if service != 0 {
                    manager.loadReadOnlyPreview(service)
                    IOObjectRelease(service)
                }
            }

            let directory = URL(
                fileURLWithPath: ProcessInfo.processInfo
                    .environment["REYOGA_UI_REVIEW_DIR"] ?? NSTemporaryDirectory()
            ).appendingPathComponent("ReYogaUIReview")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let suite = "org.reyoga.UIReview." + UUID().uuidString
            let reviewDefaults = UserDefaults(suiteName: suite)!
            let options = fixture?["UIReview"] as? [String: Any] ?? [:]
            let highContrast = options["IncreaseContrast"] as? Bool == true
            reviewDefaults.set(
                options["ColorStyle"] as? String ?? AppTheme.ColorStyle.subtle.rawValue,
                forKey: "ColorStyle"
            )
            reviewDefaults.set(3200.0, forKey: "FanDraft1")
            reviewDefaults.set(3000.0, forKey: "FanDraft2")
            let modes = [
                "overview",
                "overview-full",
                "performance",
                "performance-logical",
                "performance-memory",
                "performance-gpu",
                "performance-gpu-full",
                "performance-gpu-unavailable",
                "performance-empty",
                "performance-network",
                "performance-storage",
                "performance-sensors",
                "performance-wide",
                "performance-off",
                "keyboard",
                "keyboard-full",
                "keyboard-mapping",
                "keyboard-mapping-full",
                "keyboard-configured",
                "keyboard-configured-full",
                "keyboard-editor",
                "keyboard-sequence",
                "keyboard-active",
                "keyboard-rule-paused",
                "keyboard-capture",
                "keyboard-conflict",
                "keyboard-application",
                "keyboard-hid",
                "keyboard-error",
                "permissions-granted",
                "permissions-required",
                "performance-recording",
                "performance-paused",
                "performance-buffered-off",
                "device",
                "cooling",
                "battery",
                "battery-wide",
                "lighting",
                "diagnostics",
                "rgb",
                "settings",
                "missing-driver",
                "device-full",
                "cooling-full",
                "battery-full",
                "lighting-full",
                "diagnostics-full",
                "settings-full",
                "overview-cpu-two-fans",
                "overview-model-unknown",
                "overview-driver-mismatch",
                "overview-driver-incompatible",
                "overview-sidebar-collapsed",
                "efi-inspection",
                "update-download",
                "update-retry",
                "update-resume",
                "update-target",
                "performance-full",
                "performance-logical-full",
                "performance-memory-full",
                "performance-storage-full",
                "performance-network-full",
                "performance-sensors-full"
            ] + (0 ... 10).map { "overview-sensors-\($0)" } + [3, 5, 7].map { "overview-sensors-\($0)-wide" }
            // Each job calls its completion once its image is written, so captures never overlap the next job
            // and the app does not quit before the last capture finishes.
            var jobs: [(_ done: @escaping () -> Void) -> Void] = []

            for dark in [false, true] {
                let theme = dark ? "dark" : "light"
                let appearance = NSAppearance(
                    named: highContrast ?
                        (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua) :
                        (dark ? .darkAqua : .aqua)
                )

                for (name, prompt, symbol) in [
                    ("profile-success", localizedMessage("Power profile: Balanced"), "speedometer"),
                    (
                        "fan-success",
                        localizedMessage(
                            "%@: %@",
                            localizedMessage("Fan 1"),
                            localizedMessage("%@ RPM minimum", "3200")
                        ),
                        AppTheme.fanSymbol
                    ),
                    (
                        "fan-error",
                        localizedMessage(
                            "%@: requested %@ RPM, measured %@. The minimum has not been reached.",
                            localizedMessage("Fan 1"),
                            "3200",
                            "2900"
                        ),
                        "exclamationmark.triangle"
                    ),
                    (
                        "cpu-success",
                        localizedMessage("%@: %@", localizedMessage("CPU Boost Power Limit"), "65 W"),
                        "bolt.fill"
                    ),
                    (
                        "cpu-error",
                        localizedMessage(
                            "%@: %@",
                            localizedMessage("CPU Boost Power Limit"),
                            localizedMessage("Firmware error")
                        ),
                        "xmark.octagon"
                    ),
                    (
                        "transport-error",
                        String(format: localizedMessage("IOKit transport failed (0x%08x)"), UInt32(0xe00002c7)),
                        "xmark.octagon"
                    ),
                    (
                        "battery-error",
                        localizedMessage("Conservation: Firmware did not confirm the requested state"),
                        "xmark.octagon"
                    ),
                    (
                        "rgb-success",
                        localizedMessage("%@: sent to controller", localizedMessage("Static")),
                        "lightbulb"
                    ),
                    (
                        "rgb-error",
                        localizedMessage(
                            "%@: %@",
                            "RGB",
                            localizedMessage(
                                "macOS denied HID access. Enable Input Monitoring for ReYogaSMC, then retry discovery."
                            )
                        ),
                        "xmark.octagon"
                    ),
                    (
                        "export-success",
                        localizedMessage("SSDT compiled - review it and add it to OpenCore before rebooting"),
                        "checkmark.circle"
                    ),
                    (
                        "export-error",
                        localizedMessage(
                            "No unique compatible hardware profile matches. Export diagnostics for firmware review."
                        ),
                        "exclamationmark.triangle"
                    )
                ] {
                    jobs.append { done in
                        let window = NSWindow(
                            contentRect: NSRect(x: 0, y: 0, width: 320, height: 64),
                            styleMask: [.borderless],
                            backing: .buffered,
                            defer: false
                        )
                        window.isOpaque = false
                        window.backgroundColor = .clear
                        window.appearance = appearance
                        let view = HUDContentView(frame: window.contentLayoutRect)
                        window.contentView = view
                        window.setContentSize(view.configure(
                            prompt: prompt,
                            image: NSImage(systemSymbolName: symbol, accessibilityDescription: prompt)
                        ))
                        window.center()
                        window.orderFrontRegardless()
                        window.displayIfNeeded()
                        // Glass and vibrancy are composited outside the cached view bitmap.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            defer {
                                window.orderOut(nil)
                                done()
                            }
                            let file = directory.appendingPathComponent("hud-\(name)-\(theme).png")
                            captureHUD(window, to: file)
                        }
                    }
                }

                jobs.append { done in
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = localizedMessage("Change fan minimum?")
                    alert
                        .informativeText =
                        localizedMessage(
                            "This raises the minimum over the factory cooling curve; it does not set an unrestricted fixed speed. Higher minima increase fan noise and power use. Restore Auto returns control to the factory curve."
                        )
                    alert.addButton(withTitle: localizedMessage("Continue"))
                    alert.addButton(withTitle: localizedMessage("Cancel"))
                    alert.window.appearance = appearance
                    alert.layout()
                    alert.window.orderFront(nil)
                    alert.window.displayIfNeeded()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        defer {
                            alert.window.orderOut(nil)
                            done()
                        }

                        if let screenshot = CGWindowListCreateImage(
                            .null,
                            .optionIncludingWindow,
                            CGWindowID(alert.window.windowNumber),
                            [.boundsIgnoreFraming, .bestResolution]
                        ) {
                            let bitmap = NSBitmapImageRep(cgImage: screenshot)

                            if let data = bitmap.representation(using: .png, properties: [:]) {
                                try? data
                                    .write(to: directory.appendingPathComponent("confirm-fan-minimum-\(theme).png"))
                            }
                        }
                    }
                }

                jobs.append { done in
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = localizedMessage("Change CPU limits?")
                    alert
                        .informativeText =
                        localizedMessage(
                            "Higher limits can increase heat, fan noise and battery drain, and some laptops cut power without warning when the combined CPU and GPU power is too high. If the laptop shuts down, keep the firmware defaults. Lower limits can reduce performance. Only firmware-supported values are accepted. Reset restores the values saved before your edits in this power profile."
                        )
                    alert.addButton(withTitle: localizedMessage("Continue"))
                    alert.addButton(withTitle: localizedMessage("Cancel"))
                    alert.window.appearance = appearance
                    alert.layout()
                    alert.window.orderFront(nil)
                    alert.window.displayIfNeeded()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        defer {
                            alert.window.orderOut(nil)
                            done()
                        }

                        if let screenshot = CGWindowListCreateImage(
                            .null,
                            .optionIncludingWindow,
                            CGWindowID(alert.window.windowNumber),
                            [.boundsIgnoreFraming, .bestResolution]
                        ) {
                            let bitmap = NSBitmapImageRep(cgImage: screenshot)

                            if let data = bitmap.representation(using: .png, properties: [:]) {
                                try? data.write(to: directory.appendingPathComponent("confirm-cpu-power-\(theme).png"))
                            }
                        }
                    }
                }

                for mode in modes {
                    jobs.append { done in
                        reviewDefaults.set("*", forKey: "PinnedSensorKeys")

                        if let fixture = fixture {
                            manager.loadUIFixture(fixture)
                            reviewDefaults.set(
                                (fixture["UIReview"] as? [String: Any])?["LiveLog"] as? Bool ?? false,
                                forKey: "ShowLiveDiagnosticLog"
                            )

                            if let review = fixture["UIReview"] as? [String: Any],
                               let draft = review["PowerDraft"] as? String {
                                CPULimit.allCases.forEach {
                                    reviewDefaults.set(draft, forKey: "PowerDraft." + $0.rawValue)
                                }
                            }
                        }

                        if mode == "missing-driver" {
                            manager.loadMissingDriverPreview()
                        }

                        if mode.hasPrefix("overview-sensors-"), let count = Int(mode.split(separator: "-")[2]) {
                            manager.loadSensorLayoutPreview(count: count)
                            reviewDefaults.set(
                                ["TM0P", "TM0D", "TH0a", "TH0b", "TA0P", "TPCD"].map { "smc:" + $0 }
                                    .joined(separator: ","),
                                forKey: "PinnedSensorKeys"
                            )
                        }

                        if mode == "overview-model-unknown" {
                            manager.loadUnknownModelPreview()
                        }

                        if mode == "overview-driver-mismatch" {
                            manager.loadDriverReleasePreview(.mismatched(app: "2.2.3", driver: "2.2.2"))
                        }

                        if mode == "overview-driver-incompatible" {
                            manager.loadDriverReleasePreview(.incompatible(app: "2.2.2", driver: nil))
                        }

                        reviewDefaults.set(mode == "overview-sidebar-collapsed", forKey: "SidebarCollapsed")

                        if mode == "overview-cpu-two-fans" {
                            manager.loadSensorLayoutPreview(count: 4, includesGPU: false)
                        }

                        let mappingState = mode == "keyboard-rule-paused" ? "paused-rule" : mode == "keyboard-error" ?
                            "error" :
                            mode == "keyboard-capture" ? "recording" : mode.hasPrefix("keyboard-configured") ||
                            ["keyboard-active", "keyboard-conflict", "keyboard-application", "keyboard-hid"]
                            .contains(mode) ? "active" : ""
                        manager.keyMapping.loadPreview(
                            enabled: mode.hasPrefix("keyboard") && !["keyboard", "keyboard-full"].contains(mode),
                            profile: HardwareProfiles.hotkeys(for: manager.hotkeyProfileID),
                            configured: mode.hasPrefix("keyboard-configured") || [
                                "keyboard-rule-paused",
                                "keyboard-conflict"
                            ].contains(mode),
                            state: mappingState
                        )
                        reviewDefaults.set(
                            mode.hasPrefix("performance-logical") || mode == "performance-wide",
                            forKey: "LogicalCPUCharts"
                        )
                        let performanceSection = mode.replacingOccurrences(of: "performance-", with: "")
                            .replacingOccurrences(
                                of: "-full",
                                with: ""
                            )
                        reviewDefaults.set(
                            ["memory", "gpu", "network", "storage", "sensors"]
                                .contains(performanceSection) ? performanceSection : "cpu",
                            forKey: "PerformanceSection"
                        )
                        let size = NSSize(
                            width: mode == "rgb" ? 420 : mode.hasSuffix("-wide") ? 1040 : AppTheme.windowWidth,
                            height: mode == "rgb" ? 480 : mode
                                .hasSuffix("-full") ? (mode.hasPrefix("diagnostics") ? 3000 : 2000) : mode
                                .hasSuffix("-wide") ? 760 : AppTheme.windowHeight
                        )
                        reviewDefaults.set(mode != "performance-off", forKey: "SystemMonitoringEnabled")

                        if mode == "performance-gpu-unavailable" {
                            reviewDefaults.set(
                                "gpu",
                                forKey: "PerformanceSection"
                            )
                        }

                        let monitor = SystemMonitor(defaults: reviewDefaults)

                        if mode == "performance-gpu-unavailable" {
                            monitor.loadPreview(state: "gpu-unavailable")
                        }

                        if mode == "performance-empty" {
                            monitor.loadPreview(state: "empty")
                        }

                        if mode == "performance-recording" {
                            monitor.loadPreview(state: "recording")
                        }

                        if mode == "performance-paused" {
                            monitor.loadPreview(state: "paused")
                        }

                        if mode == "performance-buffered-off" {
                            monitor.loadPreview(state: "off")
                        }

                        let root = ReYogaReviewView(mode: mode, manager: manager, monitor: monitor)
                            .frame(width: size.width, height: size.height)
                            .defaultAppStorage(reviewDefaults)
                        let controller = NSHostingController(rootView: root)
                        let file = directory.appendingPathComponent("\(mode)-\(theme).png")
                        // Pages at the app's window size render in the app's own window frame, so the window
                        // buttons and title bar controls appear as they do on screen. Taller and wider pages, and
                        // views that are not the controls window, are cached offscreen.
                        let framed = size == NSSize(width: AppTheme.windowWidth, height: AppTheme.windowHeight) &&
                            ReYogaReviewView.showsControlsWindow(mode)
                        let window = framed ? AppDelegate.makeControlsWindow(size: size, showAbout: {}) : NSWindow(
                            contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless],
                            backing: .buffered,
                            defer: false
                        )
                        window.appearance = appearance
                        window.contentViewController = controller
                        window.setContentSize(size)
                        controller.view.frame = NSRect(origin: .zero, size: size)
                        controller.view.layoutSubtreeIfNeeded()

                        if framed {
                            window.center()
                            window.orderFrontRegardless()
                        }

                        // Let SwiftUI onAppear and layout updates finish, and the window server show a framed
                        // window, before capturing.
                        DispatchQueue.main.asyncAfter(deadline: .now() + (framed ? 0.25 : 0.12)) {
                            controller.view.layoutSubtreeIfNeeded()

                            guard framed else {
                                save(controller.view, to: file)
                                done()

                                return
                            }

                            window.displayIfNeeded()
                            captureWindow(window, to: file, attempts: 20) {
                                window.orderOut(nil)
                                done()
                            }
                        }
                    }
                }
            }

            func next(_ index: Int) {
                guard index < jobs.count else {
                    UserDefaults.standard.removePersistentDomain(forName: suite)
                    print("UI review saved: " + directory.path)
                    NSApp.terminate(nil)

                    return
                }

                let job = jobs[index]

                job {
                    // A short pause lets the window server remove the previous window before the next one appears.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { next(index + 1) }
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { next(0) }
        }

        /// Image of one on-screen window as the window server composites it, including glass and window buttons.
        private static func windowImage(_ window: NSWindow) -> NSBitmapImageRep? {
            guard window.isVisible,
                  let image = CGWindowListCreateImage(
                      .null,
                      .optionIncludingWindow,
                      CGWindowID(window.windowNumber),
                      [.boundsIgnoreFraming, .bestResolution]
                  ) else {
                return nil
            }

            return NSBitmapImageRep(cgImage: image)
        }

        /// A newly shown window can take several frames to reach the window server when other renders run at the
        /// same time; retry 100 ms apart. A window that never appears is saved from its content view, without the
        /// window frame, so the image set stays complete.
        private static func captureWindow(
            _ window: NSWindow,
            to url: URL,
            attempts: Int,
            completion: @escaping () -> Void
        ) {
            if let data = windowImage(window)?.representation(using: .png, properties: [:]) {
                do {
                    try data.write(to: url)
                } catch {
                    print("Window capture failed: \(error)")
                }

                completion()

                return
            }

            guard attempts > 1 else {
                print("Window not captured, saved without its frame: \(url.lastPathComponent)")

                if let view = window.contentView {
                    save(view, to: url)
                }

                completion()

                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                captureWindow(window, to: url, attempts: attempts - 1, completion: completion)
            }
        }

        private static func captureHUD(_ window: NSWindow, to url: URL) {
            guard let bitmap = windowImage(window) else {
                print("Cannot capture HUD window: \(url.lastPathComponent)")

                return
            }

            var darkest: CGFloat = 1
            var lightest: CGFloat = 0
            // Sample the text area only. A rounded border or an icon alone is insufficient.
            for y in stride(from: bitmap.pixelsHigh / 5, to: bitmap.pixelsHigh * 4 / 5, by: 2) {
                for x in stride(from: bitmap.pixelsWide / 4, to: bitmap.pixelsWide * 9 / 10, by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericGray) else {
                        continue
                    }

                    darkest = min(darkest, color.whiteComponent)
                    lightest = max(lightest, color.whiteComponent)
                }
            }

            guard lightest - darkest > 0.2, let data = bitmap.representation(using: .png, properties: [:]) else {
                print("Empty HUD text area: \(url.lastPathComponent)")

                return
            }

            do {
                try data.write(to: url)
            } catch {
                print("HUD capture failed: \(error)")
            }
        }

        private static func save(_ view: NSView, to url: URL) {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                return
            }

            view.cacheDisplay(in: view.bounds, to: bitmap)

            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                return
            }

            do {
                try data.write(to: url)
            } catch {
                print("UI review write failed: \(error)")
            }
        }
    }
#endif
