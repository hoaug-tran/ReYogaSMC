// SPDX-License-Identifier: GPL-2.0-only
import AppKit

/// Builds a fresh menu from the current hardware snapshot on the main thread.
/// Retains the manager and window actions; menu tags carry driver mode values, not localized labels.
final class MenuBarControls: NSObject {
    private let manager: HardwareManager
    private let openControls: () -> Void
    private let openPerformance: () -> Void

    init(manager: HardwareManager, openControls: @escaping () -> Void, openPerformance: @escaping () -> Void) {
        self.manager = manager
        self.openControls = openControls
        self.openPerformance = openPerformance
    }

    func show(for button: NSStatusBarButton) {
        let menu = NSMenu()
        let identity = NSMenuItem(title: manager.localizedModelName, action: nil, keyEquivalent: "")
        menu.addItem(identity)
        let readings = manager.monitoringReadings

        for reading in readings {
            let item = NSMenuItem(
                title: localizedMessage(reading.name) + ": " + MetricFormat.sensor(reading),
                action: nil,
                keyEquivalent: ""
            )
            item.toolTip = localizedMessage(reading.source)
            menu.addItem(item)
        }

        if readings.isEmpty {
            menu.addItem(NSMenuItem(
                title: localizedMessage("No valid sensor readings available."),
                action: nil,
                keyEquivalent: ""
            ))
        }

        menu.addItem(.separator())

        if manager.hasPowerProfiles {
            var modes = [
                (PowerProfileID.quiet, "leaf.fill"),
                (PowerProfileID.balanced, "speedometer"),
                (PowerProfileID.performance, "flame.fill")
            ]

            if manager.supportsCustomThermalMode {
                modes.append((PowerProfileID.custom, "slider.horizontal.3"))
            }

            for (mode, symbol) in modes {
                let item = NSMenuItem(
                    title: localizedMessage(controlValueLabel("SmartFanMode", target: mode)),
                    action: #selector(selectProfile(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = mode
                item.state = manager.powerProfilesReady && manager.selectedPowerProfile == mode ? .on : .off
                item.isEnabled = manager.powerProfilesReady && manager.isProfileAvailable(mode)
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }

            menu.addItem(.separator())
        }

        let performance = NSMenuItem(
            title: loc(.sidebarTabPerformance),
            action: #selector(showPerformance),
            keyEquivalent: ""
        )
        performance.target = self
        menu.addItem(performance)
        let controls = NSMenuItem(
            title: localizedMessage("Open ReYogaSMC"),
            action: #selector(showControls),
            keyEquivalent: ""
        )
        controls.target = self
        menu.addItem(controls)
        // A menu bar app keeps Quit at the end of its status menu, which stays reachable when the window is hidden.
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: loc(.sidebarQuitApp),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.target = NSApp
        menu.addItem(quit)
        menu.autoenablesItems = false

        for item in menu.items where item.action == nil {
            item.isEnabled = false
        }

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
    }

    @objc private func selectProfile(_ item: NSMenuItem) {
        guard manager.powerProfilesReady else {
            return
        }

        manager.setPowerProfile(item.tag)
    }

    @objc private func showControls() {
        openControls()
    }

    @objc private func showPerformance() {
        openPerformance()
    }
}
