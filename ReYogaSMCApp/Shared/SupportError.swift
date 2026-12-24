import Foundation

/// User-facing support failures whose messages are localized at the presentation boundary.
enum SupportError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self {
            return localizedMessage(text)
        }

        return nil
    }
}
