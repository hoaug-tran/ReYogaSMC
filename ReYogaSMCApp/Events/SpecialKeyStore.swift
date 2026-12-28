// SPDX-License-Identifier: GPL-2.0-only
import Combine
import Foundation

struct SpecialKeyBinding: Identifiable {
    let event: UInt32
    let data: UInt32
    let name: String
    var id: String {
        "\(event):\(data)"
    }
}

enum SpecialKeyPolicy {
    // Only software shortcuts; firmware state, thermal and power events stay untouched.
    static func defaults(provider: String) -> [UInt32: [UInt32: EventDescriptor]] {
        let events: [UInt32: [UInt32: EventDescriptor]]

        switch provider {
        case "ThinkVPC":
            events = thinkEvents
        case "IdeaVPC":
            events = ideaEvents
        default:
            return [:]
        }

        return events.reduce(into: [:]) { result, entry in
            let keys = entry.value.filter { $0.value.remappable }

            if !keys.isEmpty {
                result[entry.key] = keys
            }
        }
    }
}

/// Publishes the active firmware-event map while keeping profile defaults separate from user overrides.
final class SpecialKeyStore: ObservableObject {
    @Published private(set) var bindings: [SpecialKeyBinding] = []
    func synchronize(provider: String, events: [UInt32: [UInt32: EventDescriptor]]) {
        let defaults = SpecialKeyPolicy.defaults(provider: provider)
        bindings = defaults.keys.sorted().flatMap { event -> [SpecialKeyBinding] in
            (defaults[event] ?? [:]).keys.sorted().compactMap { data in
                guard events[event]?[data] != nil, let original = defaults[event]?[data] else {
                    return nil
                }

                return SpecialKeyBinding(event: event, data: data, name: original.name)
            }
        }
    }

    func disconnect() {
        bindings = []
    }
}
