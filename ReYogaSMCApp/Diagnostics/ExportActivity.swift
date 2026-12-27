// SPDX-License-Identifier: GPL-2.0-only
import Foundation
import Combine

// Main-thread state for a user-requested export, independent of window lifetime.
/// Main-thread progress for one export, retained independently of the diagnostics view.
/// Only callbacks carrying the current identifier can update or finish the operation.
final class ExportActivity: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var status = ""
    @Published private(set) var startedAt: Date?
    @Published private(set) var output: URL?
    private var identifier: UUID?

    func begin(_ message: String) -> UUID? {
        guard !running else {
            return nil
        }

        let identifier = UUID()
        self.identifier = identifier
        output = nil
        startedAt = Date()
        status = message
        running = true

        return identifier
    }

    func progress(for identifier: UUID) -> (String) -> Void {
        { [weak self] message in
            DispatchQueue.main.async {
                guard let self = self, self.identifier == identifier, self.running else {
                    return
                }

                self.status = message
            }
        }
    }

    func finish(_ result: Result<URL, Error>, identifier: UUID) {
        guard self.identifier == identifier, running else {
            return
        }

        running = false

        switch result {
        case .success(let output):
            self.output = output
            status = "Export saved"
        case .failure(let error):
            status = error.localizedDescription
        }
    }
}
