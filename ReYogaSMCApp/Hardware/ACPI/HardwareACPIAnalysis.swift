// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import IOKit
import Combine

// Requests, connection invalidation and ACPIExport completions run on main.
/// Main-thread ACPI operation state scoped to a driver-connection generation.
/// A disconnected operation cannot overwrite the new connection's result.
final class HardwareACPIAnalysis: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var startedAt: Date?
    private var connectionGeneration: UInt64 = 0

    func connectionChanged() {
        connectionGeneration &+= 1
        busy = false
        status = ""
        startedAt = nil
    }

    func generateThinkPadSSDT(service: io_service_t, output: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        guard !busy else {
            return
        }

        busy = true
        startedAt = Date()
        status = "Analyzing running ACPI tables…"
        let generation = connectionGeneration
        ACPIExport.exportThinkPadSSDT(service: service, output: output, progress: { [weak self] message in
            DispatchQueue.main.async {
                guard let self = self, self.busy, self.connectionGeneration == generation else {
                    return
                }

                self.status = message
            }
        }) { [weak self] result in
            let message: String

            switch result {
            case .success:
                message = "SSDT compiled. Review the analysis, install in OpenCore, reboot, then verify."
            case .failure(let error):
                message = error.localizedDescription
            }

            if self?.finish(message, generation: generation) == true {
                completion(result)
            }
        }
    }

    func verifyThinkPadSSDT(service: io_service_t) {
        guard !busy else {
            return
        }

        busy = true
        startedAt = Date()
        status = "Checking loaded SSDT and EC helpers…"
        let generation = connectionGeneration
        ACPIExport.verifyThinkPadSSDT(service: service) { [weak self] message in
            _ = self?.finish(message, generation: generation)
        }
    }

    private func finish(_ message: String, generation: UInt64) -> Bool {
        guard connectionGeneration == generation else {
            return false
        }

        busy = false
        status = message

        return true
    }
}
