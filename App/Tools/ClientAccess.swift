import Foundation

enum ClientAccess: Codable, Equatable, Sendable {
    case all
    case readOnly
    case selected(Set<String>)

    // New tools require review before entering this set, even if annotated read-only.
    static let localReads: Set<String> = [
        "browser_history_search", "calendars_list", "calls_fetch", "contacts_me", "contacts_search",
        "events_fetch", "location_friend", "location_friends", "location_history", "location_places",
        "messages_fetch", "notes_fetch", "notes_folders", "notes_search", "notifications_fetch",
        "photos_albums", "photos_fetch_image", "reminders_fetch", "reminders_lists",
        "screentime_device_activity", "screentime_usage", "screentime_web_usage", "shortcuts_list",
    ]

    func permits(_ name: String) -> Bool {
        switch self {
        case .all: true
        case .readOnly: Self.localReads.contains(name)
        case .selected(let names): names.contains(name)
        }
    }

    var title: String {
        switch self {
        case .all: "All enabled tools"
        case .readOnly: "Local reads"
        case .selected(let names): "\(names.count) selected"
        }
    }
}

struct ToolChoice: Equatable, Sendable {
    let name: String
    let detail: String
    let enabled: Bool

    init(_ tool: ToolDefinition, enabled: Set<String>) {
        name = tool.localTool.name
        self.enabled = enabled.contains(tool.serviceID)
        if tool.kind == .capture {
            detail = "Live capture"
        } else if ClientAccess.localReads.contains(name) {
            detail = "Local read"
        } else if tool.localTool.annotations.readOnlyHint == true {
            detail = "Read · may contact a service"
        } else {
            detail = "Action · may change data or affect devices"
        }
    }
}
