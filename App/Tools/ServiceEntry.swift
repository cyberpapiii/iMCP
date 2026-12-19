enum ServiceKind: String {
    case browserHistory = "Browser History"
    case calendar = "Calendar"
    case callHistory = "Call History"
    case capture = "Capture"
    case contacts = "Contacts"
    case location = "Location"
    case maps = "Maps"
    case messages = "Messages"
    case notes = "Notes"
    case notifications = "Notifications"
    case photos = "Photos"
    case reminders = "Reminders"
    case screenTime = "Screen Time"
    case shortcuts = "Shortcuts"
    case utilities = "Utilities"
    case weather = "Weather"
}

struct ServiceEntry {
    let activation = ServiceActivation()
    let service: any Service
    let kind: ServiceKind
    /// A persisted UserDefaults key; it must never change.
    let enabledKey: String
    let defaultEnabled: Bool

    var name: String { kind.rawValue }
    var id: String { Self.id(of: service) }

    /// The one place a service's ID is derived. Nothing persists it; it only
    /// has to agree between the toggles and the tool gate.
    static func id(of service: any Service) -> String {
        id(of: type(of: service))
    }

    static func id(of type: any Service.Type) -> String {
        String(describing: type)
    }
}

/// Join only an outstanding prompt. Grants may change between calls.
actor ServiceActivation {
    private var pending: Task<Void, Error>?

    func request(_ operation: @escaping @Sendable () async throws -> Void) -> Task<Void, Error> {
        if let pending { return pending }
        let task = Task {
            defer { pending = nil }
            try await operation()
        }
        pending = task
        return task
    }

    func run(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        try Task.checkCancellation()
        try await request(operation).value
        try Task.checkCancellation()
    }
}
