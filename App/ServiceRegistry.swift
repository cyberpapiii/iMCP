/// Every service the app offers, in menu order.
enum ServiceRegistry {
    static let entries: [ServiceEntry] = {
        var items: [ServiceEntry] = [
            ServiceEntry(
                service: BrowserHistoryService.shared,
                kind: .browserHistory,
                enabledKey: "browserHistoryEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: CalendarService.shared,
                kind: .calendar,
                enabledKey: "calendarEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: CallHistoryService.shared,
                kind: .callHistory,
                enabledKey: "callHistoryEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: CaptureService.shared,
                kind: .capture,
                enabledKey: "captureEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: ContactsService.shared,
                kind: .contacts,
                enabledKey: "contactsEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: LocationEnvironment.service,
                kind: .location,
                enabledKey: "locationEnabled",
                defaultEnabled: true
            ),
            ServiceEntry(service: MapsService.shared, kind: .maps, enabledKey: "mapsEnabled", defaultEnabled: true),
            ServiceEntry(
                service: MessageService.shared,
                kind: .messages,
                enabledKey: "messagesEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(service: NotesService.shared, kind: .notes, enabledKey: "notesEnabled", defaultEnabled: false),
            ServiceEntry(
                service: NotificationsService.shared,
                kind: .notifications,
                enabledKey: "notificationsEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: PhotoService.shared,
                kind: .photos,
                enabledKey: "photosEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: RemindersService.shared,
                kind: .reminders,
                enabledKey: "remindersEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: ScreenTimeService.shared,
                kind: .screenTime,
                enabledKey: "screenTimeEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: ShortcutsService.shared,
                kind: .shortcuts,
                enabledKey: "shortcutsEnabled",
                defaultEnabled: false
            ),
            ServiceEntry(
                service: UtilitiesService.shared,
                kind: .utilities,
                enabledKey: "utilitiesEnabled",
                defaultEnabled: true
            ),
        ]
        #if WEATHERKIT_AVAILABLE
            items.append(weather)
        #endif
        return items
    }()

    /// Listed only where WeatherKit is available.
    static let weather = ServiceEntry(
        service: WeatherService.shared,
        kind: .weather,
        enabledKey: "weatherEnabled",
        defaultEnabled: false
    )
}
