// SPDX-License-Identifier: GPL-2.0-only
import Foundation

/// Thread-safe, one-way cancellation token for one operation generation.
/// Cancellation does not drain work; owners must still wait for or reject stale completions.
final class OperationCancellation {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }

        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func check() throws {
        if isCancelled {
            throw CocoaError(.userCancelled)
        }
    }
}
