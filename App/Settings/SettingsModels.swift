import SwiftUI

/// A page of Settings, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case overview
    case general
    case permissions
    case clients
    case location
    case about

    /// The sidebar's blocks. `overview` sits above them, on its own.
    enum Group: CaseIterable {
        case setup
        case data
        case app
    }

    var id: Self { self }

    struct Page {
        let group: Group?
        let title: String
        let systemImage: String
        let color: Color
        let keywords: [String]
    }

    var page: Page {
        switch self {
        case .overview:
            Page(
                group: nil,
                title: "iMCP",
                systemImage: "server.rack",
                color: .blue,
                keywords: ["server", "status", "running", "on", "off", "switch"]
            )
        case .general:
            Page(
                group: .setup,
                title: "General",
                systemImage: "gearshape.fill",
                color: .gray,
                keywords: ["menu bar", "login", "launch", "startup", "always", "running", "relaunch"]
            )
        case .permissions:
            Page(
                group: .setup,
                title: "Permissions",
                systemImage: "lock.shield.fill",
                color: .blue,
                keywords: ["full disk access", "icloud", "account", "sign in", "grant", "privacy", "services"]
            )
        case .clients:
            Page(
                group: .setup,
                title: "Clients",
                systemImage: "app.connected.to.app.below.fill",
                color: .teal,
                keywords: ["paired", "unpair", "agent", "connect", "claude", "codex"]
            )
        case .location:
            Page(
                group: .data,
                title: ServiceKind.location.rawValue,
                systemImage: ServiceKind.location.presentation.iconName,
                color: ServiceKind.location.presentation.color,
                keywords: ["find my", "people", "history", "places", "visits"]
            )
        case .about:
            Page(
                group: .app,
                title: "About",
                systemImage: "info.circle.fill",
                color: .gray,
                keywords: ["version", "github", "source", "issue", "bug", "copyright"]
            )
        }
    }

    func matches(_ search: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let page = self.page
        let haystack = ([page.title] + page.keywords).joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }
}

/// The pages visited, for Back and Forward. Going back and then to a new page
/// drops the pages ahead, as a browser does.
struct SettingsHistory {
    private var pages: [SettingsPane] = [.overview]
    private var index = 0

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < pages.count - 1 }

    /// Records a page the owner chose. Choosing the page already shown, which
    /// is also what Back and Forward lead to, records nothing.
    mutating func visit(_ pane: SettingsPane) {
        guard pages[index] != pane else { return }
        pages = Array(pages[...index]) + [pane]
        index += 1
    }

    mutating func back() -> SettingsPane {
        if canGoBack { index -= 1 }
        return pages[index]
    }

    mutating func forward() -> SettingsPane {
        if canGoForward { index += 1 }
        return pages[index]
    }
}

/// The answer a permission row in Settings gives.
enum ServicePermissionStatus: Equatable {
    case checking
    case granted
    case notGranted
    case notEnabled

    /// Whether a permission is granted. Nil is still checking.
    init(granted: Bool?) {
        switch granted {
        case nil: self = .checking
        case true?: self = .granted
        case false?: self = .notGranted
        }
    }

    /// The iCloud account, labelled by the same answer that orders its row.
    init(_ iCloud: ICloudStatus.Report) {
        if iCloud.needsOwner {
            self = .notGranted
        } else {
            self = iCloud.isWorking ? .checking : .granted
        }
    }

    var needsOwner: Bool { self == .notGranted }
}

/// The same items with the ones that need the owner moved to the front. The
/// order is otherwise kept, so a row only moves when its own answer changes.
func missingFirst<Item>(_ items: [Item], status: (Item) -> ServicePermissionStatus) -> [Item] {
    items.filter { status($0).needsOwner } + items.filter { !status($0).needsOwner }
}

/// What the owner is asked before paired clients are forgotten.
struct UnpairRequest: Equatable {
    /// Nil means every paired client.
    var fingerprints: [String]?
    var title: String
    var message: String
    var confirmLabel: String

    static let all = UnpairRequest(
        fingerprints: nil,
        title: "Unpair All Clients?",
        message: "Every paired client will have to ask for approval again before it can connect.",
        confirmLabel: "Unpair All"
    )

    static func clients(_ clients: [PairedClient]) -> UnpairRequest? {
        guard let first = clients.first else { return nil }
        let fingerprints = clients.map(\.fingerprint)
        guard clients.count == 1 else {
            return UnpairRequest(
                fingerprints: fingerprints,
                title: "Unpair \(clients.count) Clients?",
                message: "They will have to ask for approval again before they can connect.",
                confirmLabel: "Unpair"
            )
        }
        let name = first.label.isEmpty ? "This client" : first.label
        return UnpairRequest(
            fingerprints: fingerprints,
            title: "Unpair Client?",
            message: "\(name) will have to ask for approval again before it can connect.",
            confirmLabel: "Unpair"
        )
    }
}
