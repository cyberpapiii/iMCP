import XCTest
@testable import iMCP

extension ServiceRegistry {
    /// The test bundle does not inherit the app's WeatherKit compilation flag.
    static var includingWeather: [ServiceEntry] {
        entries.contains { $0.kind == .weather } ? entries : entries + [weather]
    }
}

final class ServiceRegistryTests: XCTestCase {
    func testMenuOrderAndPersistedSwitches() {
        let entries = ServiceRegistry.includingWeather
        XCTAssertEqual(
            entries.map { "\($0.name) = \($0.enabledKey)" },
            [
                "Browser History = browserHistoryEnabled",
                "Calendar = calendarEnabled",
                "Call History = callHistoryEnabled",
                "Capture = captureEnabled",
                "Contacts = contactsEnabled",
                "Location = locationEnabled",
                "Maps = mapsEnabled",
                "Messages = messagesEnabled",
                "Notes = notesEnabled",
                "Notifications = notificationsEnabled",
                "Photos = photosEnabled",
                "Reminders = remindersEnabled",
                "Screen Time = screenTimeEnabled",
                "Shortcuts = shortcutsEnabled",
                "Utilities = utilitiesEnabled",
                "Weather = weatherEnabled",
            ]
        )
        XCTAssertEqual(entries.filter(\.defaultEnabled).map(\.name), ["Location", "Maps", "Utilities"])
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "Each switch must control a distinct service")
    }

    private func switches(enabled: Bool) -> [ServiceSwitch] {
        ServiceRegistry.entries.map { ServiceSwitch(entry: $0, isEnabled: { enabled }, setEnabled: { _ in }) }
    }

    /// The services that need Full Disk Access say so through their own
    /// permission; Browser History has no file picker to offer.
    func testFullDiskAccessServicesAreTheOnesThatDeclareIt() {
        let configs = switches(enabled: true)
        XCTAssertEqual(
            ServiceSwitch.fullDiskAccessNames(from: configs),
            ["Browser History", "Call History", "Messages", "Notifications", "Screen Time"]
        )
        XCTAssertEqual(
            BrowserHistoryService.shared.permission.explanation,
            "Needs Full Disk Access to read this data. Allow iMCP in System Settings > Privacy & Security > "
                + "Full Disk Access."
        )
        XCTAssertTrue(
            MessageService.shared.permission.explanation?.hasSuffix("in the iMCP menu to choose its database.") == true
        )
    }

}
