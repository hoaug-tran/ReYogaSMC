import Foundation
import ApplicationServices
import Combine

/// Coordinates hotkey permissions and lifecycle around the supplied mapping store.
final class HardwareHotkeyManager: ObservableObject {
    @Published private(set) var hasInputMonitoringPermission = false
    private let mapping: FunctionKeyMappingStore
    private var restored = false
    private var autoRestartedAfterFailure = false

    init(mapping: FunctionKeyMappingStore) {
        self.mapping = mapping
    }

    // Native mappings remain available when the Lenovo firmware driver disconnects.
    func disconnect() {
        mapping.setProfile(nil)
    }

    func stop() {
        mapping.stop()
    }

    func refreshPermissions(profileID: String, driverReady: Bool) {
        let previousInputMonitoring = hasInputMonitoringPermission
        let accessibilityGranted = AXIsProcessTrusted()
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
            let inputMonitoringChanged = previousInputMonitoring != hasInputMonitoringPermission

            if !mapping.running && accessibilityGranted && !autoRestartedAfterFailure {
                autoRestartedAfterFailure = true
                mapping.restart()
            } else if inputMonitoringChanged && mapping.running {
                mapping.restart()
            }
        }
    }
}
