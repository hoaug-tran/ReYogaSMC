// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import ApplicationServices
import Combine

/// Coordinates hotkey permissions and lifecycle around the supplied mapping store.
final class HardwareHotkeyManager: ObservableObject {
    @Published private(set) var hasAccessibilityPermission = false
    @Published private(set) var hasInputMonitoringPermission = false
    private let mapping: FunctionKeyMappingStore
    private var restored = false
    private var autoRestartedAfterFailure = false
    private var profileID = ""
    private var driverReady = false
    private var accessibilityObserver: NSObjectProtocol?
    private var recheckGeneration = 0
    private var stopped = false

    init(mapping: FunctionKeyMappingStore) {
        self.mapping = mapping
    }

    // Native mappings remain available when the Lenovo firmware driver disconnects.
    func disconnect() {
        driverReady = false
        profileID = ""
        mapping.setProfile(nil)
    }

    func stop() {
        stopped = true

        if let observer = accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            accessibilityObserver = nil
        }

        recheckGeneration += 1
        mapping.stop()
    }

    /// Call on the main thread. The first call restores the saved mapping state; later calls restart a mapping that
    /// stopped for lack of permission once the permission is present.
    func refreshPermissions(profileID: String, driverReady: Bool) {
        guard !stopped else {
            return
        }

        self.profileID = profileID
        self.driverReady = driverReady
        observeAccessibilityChanges()
        let previousAccessibility = hasAccessibilityPermission
        let previousInputMonitoring = hasInputMonitoringPermission
        let accessibilityGranted = AXIsProcessTrusted()
        hasAccessibilityPermission = accessibilityGranted
        hasInputMonitoringPermission = CGPreflightListenEventAccess()
        mapping.setProfile(driverReady ? HardwareProfiles.hotkeys(for: profileID) : nil)

        if mapping.running || !accessibilityGranted {
            autoRestartedAfterFailure = false
        }

        if !restored {
            restored = true

            if UserDefaults.standard.object(forKey: "FunctionKeyMappingEnabled") == nil,
               UserDefaults.standard.bool(forKey: "LegionHotkeysEnabled") {
                mapping.setEnabled(true)
            } else {
                mapping.restart()
            }
        } else if mapping.enabled {
            let accessibilityGained = accessibilityGranted && !previousAccessibility
            let inputMonitoringChanged = previousInputMonitoring != hasInputMonitoringPermission

            // A newly granted permission always gets a restart; otherwise retry a failed start only once per
            // activation so a tap that macOS keeps refusing does not loop.
            if !mapping.running && accessibilityGranted && (accessibilityGained || !autoRestartedAfterFailure) {
                autoRestartedAfterFailure = true
                mapping.restart()
            } else if inputMonitoringChanged && mapping.running {
                mapping.restart()
            }
        }
    }

    /// macOS posts this distributed notification when the Accessibility list changes, before AXIsProcessTrusted
    /// reports the new value. Two bounded rechecks cover that delay without polling.
    private func observeAccessibilityChanges() {
        guard accessibilityObserver == nil, !stopped else {
            return
        }

        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleRecheck()
        }
    }

    private func scheduleRecheck() {
        recheckGeneration += 1
        let generation = recheckGeneration

        for delay in [0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, self.recheckGeneration == generation, self.accessibilityObserver != nil else {
                    return
                }

                self.refreshPermissions(profileID: self.profileID, driverReady: self.driverReady)
            }
        }
    }
}
