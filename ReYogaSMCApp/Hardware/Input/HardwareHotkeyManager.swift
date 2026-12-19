import Foundation
import ApplicationServices
import Combine

final class HardwareHotkeyManager: ObservableObject {
    @Published private(set) var hasInputMonitoringPermission = false
    private let mapping: FunctionKeyMappingStore
    private var restored = false

    init(mapping: FunctionKeyMappingStore) {
        self.mapping = mapping
    }

    // Native mappings remain available when the Lenovo firmware driver disconnects.
    func disconnect() { mapping.setProfile(nil) }
    func stop() { mapping.stop() }

    func refreshPermissions(profileID: String, driverReady: Bool) {
        hasInputMonitoringPermission = CGPreflightListenEventAccess()
        mapping.setProfile(driverReady ? HardwareProfiles.hotkeys(for: profileID) : nil)
        if !restored {
            restored = true
            if UserDefaults.standard.object(forKey: "FunctionKeyMappingEnabled") == nil,
               UserDefaults.standard.bool(forKey: "LegionHotkeysEnabled") { mapping.setEnabled(true) }
            else { mapping.restart() }
        }
    }

}
