//  Created by Zhen on 10/11/20.
//  Copyright © 2020 Zhen. All rights reserved.
import AppKit
import Carbon
import os.log
import SwiftUI

@NSApplicationMain
/// Composes application windows, menu-bar controls and the driver connection.
/// Window and workspace callbacks run on the main thread.
class AppDelegate: NSObject, NSApplicationDelegate {
    let defaults = ReYogaConstants.userDefaults
    private lazy var driver = DriverConnection(manager: .shared, prepareControls: { [weak self] in
        self?.setupControlsWindow()
    })

    var statusItem: NSStatusItem?
    var controlsWindow: NSWindow?
    private var flagsMonitor: Any?
    /// Accessibility or Input Monitoring was missing at launch; see PrivacyRelaunch.
    private var permissionMissingAtLaunch = false
    private var relaunchAfterPermissionQuit = false
    private lazy var quickMenu = MenuBarControls(
        manager: .shared,
        openControls: { [weak self] in self?.showControlsWindow() },
        openPerformance: { [weak self] in
            self?.defaults.set(
                ControlsPage.performance.rawValue,
                forKey: "ControlsPage"
            )
            self?.showControlsWindow()
        }
    )

    // MARK: - CapsLock

    var capslockTimer: Timer?
    var capslockState = false
    @objc func showCapslock(sender: Timer) {
        let current = GetCurrentKeyModifiers() & UInt32(alphaLock) != 0

        if current != capslockState {
            showOSDRes("Caps Lock", current ? "On" : "Off", current ? .kCapslockOn : .kCapslockOff)
            capslockState = current
        }
    }

    func attemptDriverConnection() {
        if HardwareManager.shared.firmwareEventsUnavailable {
            driver.close()
        }

        driver.connect()
    }

    func closeDriverConnection() {
        driver.close()
    }

    @objc func resetShortcutsToDefaults() {
        driver.resetShortcutsToDefaults()
    }

    // MARK: - Menu

    @IBAction func openAboutPanel(_ sender: NSMenuItem?) {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(sender)
    }

    @objc func iconWakeup() {
        statusItem?.button?.image = ReYogaBrand.menuImage()
        statusItem?.button?.title = ""
        statusItem?.button?.toolTip = localizedMessage("ReYogaSMC. Right-click for readings and power profiles.")
        HardwareManager.shared.restoreAfterWake()
    }

    @objc func systemWillSleep() {
        driver.prepareForSleep()
    }

    // MARK: - Application

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        permissionMissingAtLaunch = PrivacyRelaunch.permissionsMissing()

        for item in NSApp.mainMenu?.items.first?.submenu?.items ?? [] {
            if item.action == #selector(openAboutPanel(_:)) {
                item.title = loc(.sidebarAboutApp)
            }

            if item.action == #selector(NSApplication.terminate(_:)) {
                item.title = loc(.sidebarQuitApp)
            }
        }
        #if DEBUG
            if ApplicationReviewHarness.startIfRequested(
                manager: .shared,
                hasDriverConnection: { [weak self] in
                    guard let self = self else {
                        return false
                    }

                    return self.driver.hasConnection
                },
                setupWindows: { [weak self] in self?.setupStatusItem()
                    self?.setupControlsWindow()
                }
            ) {
                return
            }
        #endif
        HardwareManager.shared.configureFeedback(HardwareFeedbackPresenter.show)
        HardwareManager.shared.configureApplicationActions(
            isControlsWindowVisible: { [weak self] in self?.controlsWindow?.isVisible == true },
            closeDriverConnection: { [weak self] in self?.closeDriverConnection() }
        )
        HardwareManager.shared.keyMapping.perform = { [weak self] output in
            SystemHotkeyActions.perform(
                output,
                service: HardwareManager.shared.service,
                toggleTouchpad: { HardwareManager.shared.toggleTouchpad() },
                openControls: { [weak self] in self?.openControlsWindow(nil) }
            )
        }

        ReYogaPreferences.shared.migrateLegacySettings()

        if let icon = Bundle.main.url(forResource: "ReYogaSMC", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: icon)
        }

        ReYogaPreferences.shared.begin()

        if !ReYogaConstants.isRendering {
            ReYogaPreferences.shared.appearance.apply()
        }

        setupStatusItem()
        setupControlsWindow()
        driver.configureEventActions(
            showSettings: { [weak self] in self?.showSettings() },
            toggleControls: { [weak self] in self?.toggleControlsWindow(nil) },
            refreshHardware: { HardwareManager.shared.refreshAll() }
        )
        HardwareManager.shared.refreshPermissions()
        attemptDriverConnection()
        let loginEvent = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        let isLoginLaunch = loginEvent || CommandLine.arguments.contains("--login-item")
        ReYogaDiagnostics.shared.record("app_launched", [
            "loginItem": isLoginLaunch,
            "location": Self.bundleLocation(Bundle.main.bundlePath)
        ])

        if LaunchPresentation.showsWindow(
            isLoginLaunch: isLoginLaunch,
            hideOnLogin: ReYogaPreferences.shared.hideOnLogin
        ) {
            DispatchQueue.main.async { self.showControlsWindow() }
        }

        capslockState = GetCurrentKeyModifiers() & UInt32(alphaLock) != 0

        if capslockState {
            driver.updateModifierFlags(driver.modifierFlags.union(.capsLock))
        }

        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flagsCallBack)
    }

    /// Coarse bundle location for diagnostics. macOS relaunches after a privacy prompt only from
    /// a location Launch Services tracks; translocated copies run from a randomized read-only path.
    static func bundleLocation(_ path: String) -> String {
        if path.contains("/AppTranslocation/") {
            return "translocated"
        }

        if path.hasPrefix("/Applications/") {
            return "applications"
        }

        return path.hasPrefix("/Volumes/") ? "external_volume" : "other"
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlsWindow()

        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if DEBUG
            if ApplicationReviewHarness.isRendering {
                return
            }
        #endif
        HardwareManager.shared.refreshPermissions()
        ReYogaPreferences.shared.refreshLoginStatus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        relaunchAfterPermissionQuit = PrivacyRelaunch.isPermissionQuit(
            NSAppleEventManager.shared().currentAppleEvent,
            permissionMissingAtLaunch: permissionMissingAtLaunch
        )

        return .terminateNow
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        #if DEBUG
            if ApplicationReviewHarness.isRendering {
                return
            }
        #endif
        let shutdownStart = ProcessInfo.processInfo.systemUptime
        HardwareManager.shared.shutdown()
        ReYogaDiagnostics.shared.record("app_terminating", [
            "shutdownMilliseconds": Int((ProcessInfo.processInfo.systemUptime - shutdownStart) * 1000)
        ])
        driver.saveConfig()
        ReYogaPreferences.shared.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default.removeObserver(self)

        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }

        capslockTimer?.invalidate()
        capslockTimer = nil
        closeDriverConnection()

        if relaunchAfterPermissionQuit {
            let scheduled = PrivacyRelaunch.scheduleRelaunch(
                bundlePath: Bundle.main.bundlePath,
                processID: ProcessInfo.processInfo.processIdentifier
            )
            ReYogaDiagnostics.shared.record("app_relaunch_after_permission_quit", ["scheduled": scheduled])
        }
    }

    // MARK: - Configuration

    func setupStatusItem() {
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(iconWakeup),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )

        if driver.hide {
            os_log("Icon hidden", type: .info)

            return
        }

        guard statusItem == nil else {
            return
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.image = ReYogaBrand.menuImage()
        statusItem?.button?.title = ""
        statusItem?.button?.toolTip = localizedMessage("ReYogaSMC. Right-click for readings and power profiles.")
        statusItem?.button?.setAccessibilityLabel("ReYogaSMC")
    }

    @objc func toggleControlsWindow(_ sender: AnyObject? = nil) {
        setupControlsWindow()

        guard let window = controlsWindow else {
            return
        }

        if window.isVisible && window.isKeyWindow {
            window.orderOut(nil)
        } else {
            showControlsWindow()
        }
    }

    @objc func openControlsWindow(_ sender: AnyObject?) {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = statusItem?.button {
            quickMenu.show(for: button)

            return
        }

        toggleControlsWindow(sender)
    }

    private func showControlsWindow() {
        setupControlsWindow()
        HardwareManager.shared.refreshAll()
        NSApp.activate(ignoringOtherApps: true)
        controlsWindow?.makeKeyAndOrderFront(nil)
    }

    /// The controls window frame. DEBUG review renders use the same frame so screenshots match the app.
    static func makeControlsWindow(size: NSSize, showAbout: @escaping () -> Void) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Like Finder and System Settings, the sidebar runs up under the window buttons.
        // The title stays set for Mission Control and the Window menu.
        window.title = "ReYogaSMC"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        let titlebarControls = NSTitlebarAccessoryViewController()
        titlebarControls.layoutAttribute = .leading
        titlebarControls.view = NSHostingView(rootView: TitlebarControls(showAbout: showAbout))
        titlebarControls.view.frame = NSRect(x: 0, y: 0, width: TitlebarControls.width, height: 28)
        window.addTitlebarAccessoryViewController(titlebarControls)

        return window
    }

    func setupControlsWindow() {
        guard controlsWindow == nil else {
            return
        }

        let window = Self.makeControlsWindow(
            size: NSSize(width: AppTheme.windowWidth, height: AppTheme.windowHeight),
            showAbout: { [weak self] in self?.openAboutPanel(nil) }
        )
        window.contentMinSize = NSSize(width: AppTheme.width, height: AppTheme.height)
        window.isReleasedWhenClosed = false
        let actions = HardwareControlsActions(
            retryDriverConnection: { [weak self] in self?.attemptDriverConnection() },
            resetShortcuts: { [weak self] in self?.resetShortcutsToDefaults() }
        )
        let controller = NSHostingController(rootView: HardwareControlsView(
            manager: HardwareManager.shared,
            actions: actions
        ))

        if #available(macOS 13.0, *) {
            controller.sizingOptions = []
        }

        window.contentViewController = controller
        window.setContentSize(NSSize(width: AppTheme.windowWidth, height: AppTheme.windowHeight))
        window.center()
        window.setFrameAutosaveName("ReYogaMainWorkspace")
        controlsWindow = window

        if let button = statusItem?.button {
            button.target = self
            button.action = #selector(openControlsWindow(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusItem?.menu = nil
        }
    }

    func showSettings(tab: Int = 0) {
        ReYogaColorPanel.shared.dismiss()
        ReYogaPreferences.shared.refreshLoginStatus()
        defaults.set((tab == 2 ? ControlsPage.diagnostics : .settings).rawValue, forKey: "ControlsPage")
        showControlsWindow()
    }

    func flagsCallBack(event: NSEvent) {
        if !driver.hideCapslock {
            if event.modifierFlags.contains(.capsLock) != driver.modifierFlags.contains(.capsLock) {
                capslockTimer = Timer.scheduledTimer(
                    timeInterval: 0.05,
                    target: self,
                    selector: #selector(showCapslock(sender:)),
                    userInfo: nil,
                    repeats: false
                )
            }
        }

        driver.updateModifierFlags(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
    }
}
