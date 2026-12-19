import Foundation

/// Admit only work that can begin now. Control messages never need a tool slot.
/// A busy client cannot consume every slot, even with several services enabled.
struct ExecutionBudget {
    private var clients: [UUID: Int] = [:]
    private var services: [ServiceKind: Int] = [:]
    private(set) var active = 0

    mutating func begin(_ id: UUID, _ kind: ServiceKind) throws {
        let limit: Int
        switch kind {
        case .capture: limit = 2
        case .shortcuts, .notes, .photos, .location: limit = 4
        case .calendar, .reminders, .contacts: limit = 8
        default: limit = 32
        }
        guard active < 64, clients[id, default: 0] < 8, services[kind, default: 0] < limit else {
            throw Busy()
        }
        clients[id, default: 0] += 1
        services[kind, default: 0] += 1
        active += 1
    }

    mutating func end(_ id: UUID, _ kind: ServiceKind) {
        active -= 1
        clients[id]? -= 1
        if clients[id] == 0 { clients[id] = nil }
        services[kind]? -= 1
    }

    struct Busy: ClientFacingError {
        var errorDescription: String? {
            "iMCP is busy. This call did not start. Retry after an outstanding call finishes."
        }
    }
}
