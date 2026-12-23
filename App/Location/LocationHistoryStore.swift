import CoreLocation
import Foundation
import OSLog

private let log = Logger.service("location.history")

extension LocationSubjectKey {
    static func person(of sample: LocationSample) -> String {
        person(provider: sample.provider, subjectID: sample.deviceID, personName: sample.personName)
    }
}

struct LocationSample: Sendable, Equatable {
    let provider: String
    /// The device, or for a Find My People row the friend's identifier.
    let deviceID: String
    let deviceName: String
    let personName: String
    let isMe: Bool
    let latitude: Double
    let longitude: Double
    let accuracyMeters: Double?
    let positionType: String?
    let timestamp: Date

    init(
        provider: String = LocationSampleProvider.web,
        deviceID: String,
        deviceName: String,
        personName: String,
        isMe: Bool,
        latitude: Double,
        longitude: Double,
        accuracyMeters: Double?,
        positionType: String?,
        timestamp: Date
    ) {
        self.provider = provider
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.personName = personName
        self.isMe = isMe
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.positionType = positionType
        self.timestamp = timestamp
    }
}

/// How a place got its name. Stored in `places.source`, because a place the
/// user typed deserves more trust than one derived.
enum NamedPlaceSource {
    static let manual = "manual"
    /// Where someone on the web provider was when it was named.
    static let person = "person"
    /// Where a Find My People friend was. Hidden while People is off.
    static let findMyPeople = LocationSampleProvider.people
}

/// A place the user has named, so history reads "Home" instead of a pair of
/// coordinates.
enum NamedPlaceKind {
    static let notable = "notable"
    static let label = "label"
}

struct NamedPlace: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let radiusMeters: Double
    /// One of `NamedPlaceSource`.
    let source: String
    let createdAt: Date
    /// `notable` is one of the user's own places: drawn on the map and
    /// significant to an agent. `label` only names a spot that was
    /// identified once, so a stay there gets a name without the place
    /// becoming part of the user's world.
    let kind: String

    init(
        id: String,
        name: String,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double,
        source: String,
        createdAt: Date,
        kind: String = NamedPlaceKind.notable
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.source = source
        self.createdAt = createdAt
        self.kind = kind
    }

    var isNotable: Bool { kind == NamedPlaceKind.notable }

    /// The name as the store keeps it: without the whitespace around it.
    /// Nil when nothing is left, which the store refuses.
    static func name(from typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Every lookup is by name, so names that differ only in case or in the
    /// whitespace around them are one name.
    static func isSameName(_ name: String, as other: String) -> Bool {
        let trimmed = { (name: String) in name.trimmingCharacters(in: .whitespacesAndNewlines) }
        return trimmed(name).caseInsensitiveCompare(trimmed(other)) == .orderedSame
    }

    func contains(latitude: Double, longitude: Double) -> Bool {
        CLLocation(latitude: self.latitude, longitude: self.longitude)
            .distance(from: CLLocation(latitude: latitude, longitude: longitude))
            <= radiusMeters
    }
}

/// How much the store holds, so the user never has to find the file to find out.
struct LocationHistorySummary: Sendable, Equatable {
    let sampleCount: Int
    let peopleSampleCount: Int
    let oldest: Date?
    let newest: Date?
    let placeCount: Int
}

enum LocationHistoryError: Swift.Error, ClientFacingError, Equatable {
    case unavailable
    case invalidRequest(String)
    case unknownPlace(String)
    case ambiguousPerson(String, identifiers: [String])

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "The location history store is unavailable."
        case .invalidRequest(let detail):
            return detail
        case .unknownPlace(let name):
            return "No place named \"\(name)\". Call location_places for the ones that exist."
        case .ambiguousPerson(let name, let identifiers):
            return LocationSubjectKey.ambiguousName(name, identifiers: identifiers)
        }
    }
}

/// Maps' answer for one spot: the venues around it, closest first, and its
/// street address.
struct SpotLookup: Sendable, Equatable, Codable {
    var venues: [NearbyVenue]
    var address: String?
}

/// The device recording without Find My People rows: what tool health and the
/// window both mean by "recording".
struct DeviceRecording: Sendable, Equatable {
    let began: Date
    /// The newest fix, the signed-in user's own when there is one.
    let latest: LocationSample
}

/// iMCP's own record of where devices have been.
///
/// Apple exposes no location history at all through Find My — only the latest
/// fix — so anything historical has to be recorded here as it happens. Nothing
/// in this file leaves the Mac.
actor LocationHistoryStore {
    private let url: URL
    private let now: @Sendable () -> Date
    private var database: WritableSQLite?
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(
        url: URL = LocationHistoryStore.defaultURL(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.url = url
        self.now = now
    }

    deinit {
        watchers.values.forEach { $0.finish() }
    }

    /// One element after every write that changed what the store holds: a
    /// new sample, a delete, a purge, or a place change.
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(id) }
        }
        return stream
    }

    /// Bumped with every change `changes()` reports.
    private(set) var revision = 0

    private func stopWatching(_ id: UUID) {
        watchers[id] = nil
    }

    private func changed() {
        revision += 1
        watchers.values.forEach { $0.yield() }
    }

    static func defaultURL() -> URL {
        WireContract.appSupportDirectory().appendingPathComponent("location-history.sqlite")
    }

    // MARK: - Writing

    /// Appends samples, refreshing mutable labels on fixes already recorded.
    ///
    /// Find My answers from a cache, so the poller sees the same fix many times
    /// over. `(provider, subject, timestamp)` is the logical identity and the insert ignores
    /// conflicts, which makes recording idempotent instead of filling the store
    /// with duplicates of one position. Names may change after the fix was first
    /// seen, so a repeated fix refreshes those display-only fields.
    func record(_ samples: [LocationSample]) throws -> Int {
        guard !samples.isEmpty else { return 0 }
        let sql = """
            INSERT INTO samples (subject_id, subject_kind, source_device_id, \(Self.sampleColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(provider, subject_id, timestamp) DO UPDATE SET
                device_name = excluded.device_name,
                person_name = excluded.person_name
            WHERE samples.device_name IS NOT excluded.device_name
               OR samples.person_name IS NOT excluded.person_name
            """
        let written = try query { db in
            let written = try samples.reduce(0) { try $0 + db.run(sql, Self.subject(of: $1) + Self.values(of: $1)) }
            try prune(db)
            return written
        }
        try enforceOwnerOnlyPermissions()
        if written > 0 { changed() }
        return written
    }

    // MARK: - Reading

    func samples(
        person: String? = nil,
        device: String? = nil,
        from start: Date,
        to end: Date,
        everySeconds interval: Int? = nil,
        limit: Int = 1000,
        offset: Int = 0,
        includePeople: Bool
    ) throws -> [LocationSample] {
        var conditions = ["timestamp >= ?", "timestamp < ?"]
        var values: [SQLiteValue] = [.double(start.timeIntervalSince1970), .double(end.timeIntervalSince1970)]
        if !includePeople {
            conditions.append("provider != ?")
            values.append(.text(LocationSampleProvider.people))
        }
        // A web person's identifier names no column: it is the provider and
        // a lowercased name, so rows are matched on the whole key as read.
        var webPerson: String?
        if let person {
            switch LocationSubjectKey.parse(person) {
            case .friend(let identifier):
                conditions.append("provider = ? AND subject_id = ?")
                values.append(.text(LocationSampleProvider.people))
                values.append(.text(identifier))
            case .webPerson(let identifier):
                conditions.append("provider = ?")
                values.append(.text(LocationSampleProvider.web))
                webPerson = identifier
            case .name:
                if includePeople {
                    let matches = try logicalPersonIdentifiers(named: person)
                    guard matches.count < 2 else {
                        throw LocationHistoryError.ambiguousPerson(person, identifiers: matches)
                    }
                }
                conditions.append("person_name = ? COLLATE NOCASE")
                values.append(.text(person))
            }
        }
        if let device {
            conditions.append("device_name = ? COLLATE NOCASE")
            values.append(.text(device))
        }
        let sql = """
            SELECT \(Self.sampleColumns) FROM samples
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY timestamp DESC, rowid DESC
            """
        // Read newest first so a full `limit` drops the oldest rows, never
        // the latest; the result goes back out in time order. Downsampling
        // keeps the newest sample in each bucket per device.
        var lastBucket: [String: Int] = [:]
        var skip = offset
        let newestFirst = try rows(sql, values, limit: limit) { row -> LocationSample? in
            try Task.checkCancellation()
            guard let sample = Self.sample(from: row) else { return nil }
            if let webPerson, LocationSubjectKey.person(of: sample) != webPerson { return nil }
            if let interval, interval > 0 {
                let bucket = Int(sample.timestamp.timeIntervalSince1970) / interval
                // Per device: a person's phone and watch thin independently.
                let identity = "\(sample.provider):\(sample.deviceID)"
                if lastBucket[identity] == bucket { return nil }
                lastBucket[identity] = bucket
            }
            if skip > 0 {
                skip -= 1
                return nil
            }
            return sample
        }
        return newestFirst.reversed()
    }

    /// How much the store holds and how far back. Counting is cheap enough to
    /// do on demand and always honest.
    func summary() throws -> LocationHistorySummary {
        let sql = """
            SELECT COUNT(*), MIN(timestamp), MAX(timestamp),
                   SUM(CASE WHEN provider = ? THEN 1 ELSE 0 END)
            FROM samples
            """
        let placeCount = try places(includePeople: true).count
        let summaries = try rows(sql, [.text(LocationSampleProvider.people)]) { row in
            LocationHistorySummary(
                sampleCount: Int(row.int64(0)),
                peopleSampleCount: Int(row.int64(3)),
                oldest: row.isNull(1) ? nil : Date(timeIntervalSince1970: row.double(1)),
                newest: row.isNull(2) ? nil : Date(timeIntervalSince1970: row.double(2)),
                placeCount: placeCount
            )
        }
        guard let summary = summaries.first else { throw LocationHistoryError.unavailable }
        return summary
    }

    func deviceRecording() throws -> DeviceRecording? {
        let devicesOnly = [SQLiteValue.text(LocationSampleProvider.people)]
        let latest = try rows(
            """
            SELECT \(Self.sampleColumns) FROM samples
            WHERE provider != ?
            ORDER BY is_me DESC, timestamp DESC
            LIMIT 1
            """,
            devicesOnly,
            Self.sample(from:)
        )
        let began = try rows("SELECT MIN(timestamp) FROM samples WHERE provider != ?", devicesOnly) {
            Date(timeIntervalSince1970: $0.double(0))
        }
        guard let latest = latest.first, let began = began.first else { return nil }
        return DeviceRecording(began: began, latest: latest)
    }

    /// Throws the recorded positions away. Named places survive: they are
    /// something the user typed, not something the sampler collected.
    func deleteSamples() throws {
        try query {
            try $0.execute(
                "DELETE FROM samples; DELETE FROM routes; DELETE FROM spots; PRAGMA wal_checkpoint(TRUNCATE)"
            )
        }
        changed()
    }

    /// The routes Maps gave for steps of the track, by `RouteMatching.Leg`
    /// key. They are worked out from the recorded positions, so they are
    /// kept here and go with them: deleting the history deletes them, and
    /// they age out with it.
    func routes(for keys: [String]) throws -> [String: RouteMatching.Answer] {
        try savedBlobs("path", in: "routes", for: keys).mapValues { path in
            let size = MemoryLayout<Double>.size
            let count = path.count / size
            guard count >= 4 else { return RouteMatching.Answer.none }
            return path.withUnsafeBytes { bytes in
                .path(
                    stride(from: 0, to: count - 1, by: 2).map {
                        CLLocationCoordinate2D(
                            latitude: bytes.loadUnaligned(fromByteOffset: $0 * size, as: Double.self),
                            longitude: bytes.loadUnaligned(fromByteOffset: ($0 + 1) * size, as: Double.self)
                        )
                    }
                )
            }
        }
    }

    /// Keeps one route; "no route" is an empty blob. Not a change to the
    /// history, so nothing watching the store reloads for it.
    func saveRoute(_ answer: RouteMatching.Answer, for key: String) throws {
        var values: [Double] = []
        if case .path(let points) = answer {
            values = points.flatMap { [$0.latitude, $0.longitude] }
        }
        try saveBlob(values.withUnsafeBytes { Data($0) }, as: "path", in: "routes", for: key)
    }

    /// What Maps said about the spots the window's stops were at: the
    /// venues nearby and the street address, by building key. Like routes,
    /// they come from the recorded positions and go with them.
    func spots(for keys: [String]) throws -> [String: SpotLookup] {
        try savedBlobs("value", in: "spots", for: keys).compactMapValues {
            try? JSONDecoder().decode(SpotLookup.self, from: $0)
        }
    }

    /// Keeps one spot's lookup. Not a change to the history.
    func saveSpot(_ spot: SpotLookup, for key: String) throws {
        try saveBlob(try JSONEncoder().encode(spot), as: "value", in: "spots", for: key)
    }

    private func savedBlobs(_ column: String, in table: String, for keys: [String]) throws -> [String: Data] {
        var found: [String: Data] = [:]
        // SQLite's variable limit is far above a week of steps, but a long
        // range is read in pages anyway.
        for start in stride(from: 0, to: keys.count, by: 500) {
            let page = keys[start ..< min(keys.count, start + 500)]
            let placeholders = page.map { _ in "?" }.joined(separator: ",")
            let sql = "SELECT key, \(column) FROM \(table) WHERE key IN (\(placeholders))"
            for (key, blob) in try rows(sql, page.map(SQLiteValue.text), { ($0.text(0), $0.blob(1)) }) {
                if let key { found[key] = blob ?? Data() }
            }
        }
        return found
    }

    private func saveBlob(_ blob: Data, as column: String, in table: String, for key: String) throws {
        try query {
            try $0.run(
                "INSERT OR REPLACE INTO \(table) (key, \(column), saved_at) VALUES (?, ?, ?)",
                [.text(key), .blob(blob), .double(now().timeIntervalSince1970)]
            )
        }
    }

    func deletePeopleSamples() throws {
        try query { db in
            try db.run("DELETE FROM samples WHERE provider = ?", [.text(LocationSampleProvider.people)])
            changed()
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    var fileURL: URL { url }

    func places(includePeople: Bool) throws -> [NamedPlace] {
        try rows(
            """
            SELECT id, name, latitude, longitude, radius, source, created_at, kind
            FROM places WHERE ? OR source != ? ORDER BY name ASC
            """,
            [.int(includePeople ? 1 : 0), .text(NamedPlaceSource.findMyPeople)]
        ) { row in
            guard let id = row.text(0), let name = row.text(1), let source = row.text(5), let kind = row.text(7)
            else { return nil }
            return NamedPlace(
                id: id,
                name: name,
                latitude: row.double(2),
                longitude: row.double(3),
                radiusMeters: row.double(4),
                source: source,
                createdAt: Date(timeIntervalSince1970: row.double(6)),
                kind: kind
            )
        }
    }

    /// Creates a place, or moves and renames one that already exists.
    ///
    /// Named places are matched by name because that is the only handle a
    /// caller has; `renaming` is what makes a rename different from creating a
    /// second place at the same spot.
    @discardableResult
    func setPlace(
        name typed: String,
        latitude: Double,
        longitude: Double,
        radiusMeters: Double,
        source: String,
        kind: String = NamedPlaceKind.notable,
        renaming previousName: String? = nil
    ) throws -> NamedPlace {
        let name = try Self.requireName(typed)
        try Self.validate(latitude: latitude, longitude: longitude, radiusMeters: radiusMeters)
        let existing = try places(includePeople: true)
        let target = previousName ?? name
        let match = existing.first { NamedPlace.isSameName($0.name, as: target) }
        if previousName != nil, match == nil {
            throw LocationHistoryError.unknownPlace(target)
        }
        if previousName != nil {
            try Self.requireUnused(name, by: match?.id, in: existing)
        }
        return try write(
            NamedPlace(
                id: match?.id ?? UUID().uuidString,
                name: name,
                latitude: latitude,
                longitude: longitude,
                radiusMeters: radiusMeters,
                source: source,
                createdAt: match?.createdAt ?? Date(),
                kind: kind
            )
        )
    }

    /// Changes the place with `id` in place: its name, radius and kind, and
    /// its centre only when one is given. Its source and creation date stay,
    /// so a place the user found by address search is never moved or
    /// relabelled by renaming it.
    @discardableResult
    func updatePlace(
        id: String,
        name typed: String,
        latitude: Double? = nil,
        longitude: Double? = nil,
        radiusMeters: Double,
        kind: String
    ) throws -> NamedPlace {
        let name = try Self.requireName(typed)
        let existing = try places(includePeople: true)
        guard let place = existing.first(where: { $0.id == id }) else {
            throw LocationHistoryError.unknownPlace(name)
        }
        let latitude = latitude ?? place.latitude
        let longitude = longitude ?? place.longitude
        try Self.validate(latitude: latitude, longitude: longitude, radiusMeters: radiusMeters)
        try Self.requireUnused(name, by: id, in: existing)
        return try write(
            NamedPlace(
                id: id,
                name: name,
                latitude: latitude,
                longitude: longitude,
                radiusMeters: radiusMeters,
                source: place.source,
                createdAt: place.createdAt,
                kind: kind
            )
        )
    }

    private static func validate(latitude: Double, longitude: Double, radiusMeters: Double) throws {
        let radius = LocationPolicy.PlaceRadius.bounds
        guard
            CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)),
            radius.contains(radiusMeters)
        else {
            throw LocationHistoryError.invalidRequest(
                "Latitude must be -90 to 90, longitude -180 to 180, and radiusMeters "
                    + "\(Int(radius.lowerBound)) to \(Int(radius.upperBound))."
            )
        }
    }

    private static func requireName(_ typed: String) throws -> String {
        guard let name = NamedPlace.name(from: typed) else {
            throw LocationHistoryError.invalidRequest("A place needs a name.")
        }
        return name
    }

    /// Every lookup is by name, so two rows sharing one would be
    /// indistinguishable.
    private static func requireUnused(_ name: String, by id: String?, in places: [NamedPlace]) throws {
        guard places.contains(where: { $0.id != id && NamedPlace.isSameName($0.name, as: name) })
        else { return }
        throw LocationHistoryError.invalidRequest("A place named \"\(name)\" already exists. Choose another name.")
    }

    private func write(_ place: NamedPlace) throws -> NamedPlace {
        let sql = """
            INSERT INTO places (id, name, latitude, longitude, radius, source, created_at, kind)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                latitude = excluded.latitude,
                longitude = excluded.longitude,
                radius = excluded.radius,
                source = excluded.source,
                kind = excluded.kind
            """
        try query {
            try $0.run(
                sql,
                [
                    .text(place.id), .text(place.name), .double(place.latitude), .double(place.longitude),
                    .double(place.radiusMeters), .text(place.source), .double(place.createdAt.timeIntervalSince1970),
                    .text(place.kind),
                ]
            )
        }
        changed()
        return place
    }

    /// Matched by name, case-insensitively, because that is the handle a tool
    /// client has.
    @discardableResult
    func deletePlace(named name: String) throws -> Bool {
        guard let match = try places(includePeople: true).first(where: { NamedPlace.isSameName($0.name, as: name) })
        else { return false }
        return try deletePlace(id: match.id)
    }

    @discardableResult
    func deletePlace(id: String) throws -> Bool {
        guard try query({ try $0.run("DELETE FROM places WHERE id = ?", [.text(id)]) }) > 0 else { return false }
        changed()
        return true
    }

    // MARK: - Connection

    /// Every use of the file goes through here, so what SQLite says about a
    /// failure is logged and callers see one error.
    @discardableResult
    private func query<T>(_ body: (WritableSQLite) throws -> T) throws -> T {
        do {
            return try body(try connection())
        } catch let error where error is SQLiteQueryError || error is WritableSQLite.OpenError {
            log.error("Location history store failed: \(error.localizedDescription, privacy: .public)")
            throw LocationHistoryError.unavailable
        }
    }

    private func rows<T>(
        _ sql: String,
        _ bindings: [SQLiteValue],
        limit: Int? = nil,
        _ row: (SQLiteRow) throws -> T?
    ) throws -> [T] {
        try query { try $0.rows(sql, bindings, limit: limit, row) }
    }

    private func connection() throws -> WritableSQLite {
        if let database { return database }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard
                FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            else {
                throw LocationHistoryError.unavailable
            }
        }
        let db = try WritableSQLite(path: url.path)
        try Self.migrate(db)
        try prune(db)
        try enforceOwnerOnlyPermissions()
        database = db
        return db
    }

    private func prune(_ db: WritableSQLite) throws {
        let cutoff = SQLiteValue.double(now().addingTimeInterval(-LocationPolicy.retention).timeIntervalSince1970)
        try db.run("DELETE FROM samples WHERE timestamp < ?", [cutoff])
        try db.run("DELETE FROM routes WHERE saved_at < ?", [cutoff])
        try db.run("DELETE FROM spots WHERE saved_at < ?", [cutoff])
    }

    private static func migrate(_ db: WritableSQLite) throws {
        let initialStatements = [
            "PRAGMA journal_mode = WAL",
            "PRAGMA secure_delete = ON",
            "PRAGMA temp_store = MEMORY",
            """
            CREATE TABLE IF NOT EXISTS samples (
                provider TEXT NOT NULL DEFAULT 'find-my-web',
                subject_id TEXT NOT NULL,
                subject_kind TEXT NOT NULL DEFAULT 'device',
                source_device_id TEXT,
                device_id TEXT NOT NULL,
                device_name TEXT NOT NULL,
                person_name TEXT NOT NULL,
                is_me INTEGER NOT NULL,
                latitude REAL NOT NULL,
                longitude REAL NOT NULL,
                accuracy REAL,
                position_type TEXT,
                timestamp REAL NOT NULL,
                PRIMARY KEY (provider, subject_id, timestamp)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS spots (
                key TEXT PRIMARY KEY,
                value BLOB NOT NULL,
                saved_at REAL NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS routes (
                key TEXT PRIMARY KEY,
                path BLOB NOT NULL,
                saved_at REAL NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS places (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                latitude REAL NOT NULL,
                longitude REAL NOT NULL,
                radius REAL NOT NULL,
                source TEXT NOT NULL,
                created_at REAL NOT NULL,
                kind TEXT NOT NULL DEFAULT 'notable'
            )
            """,
        ]
        try initialStatements.forEach(db.execute)

        try db.execute("BEGIN IMMEDIATE")
        do {
            let columns = try columns(of: "samples", db)
            let additions = [
                ("provider", "ALTER TABLE samples ADD COLUMN provider TEXT NOT NULL DEFAULT 'find-my-web'"),
                ("subject_id", "ALTER TABLE samples ADD COLUMN subject_id TEXT"),
                ("subject_kind", "ALTER TABLE samples ADD COLUMN subject_kind TEXT NOT NULL DEFAULT 'device'"),
                ("source_device_id", "ALTER TABLE samples ADD COLUMN source_device_id TEXT"),
            ]
            for (column, sql) in additions where !columns.contains(column) {
                try db.execute(sql)
            }
            if try !Self.columns(of: "places", db).contains("kind") {
                try db.execute("ALTER TABLE places ADD COLUMN kind TEXT NOT NULL DEFAULT 'notable'")
            }
            let statements = [
                "UPDATE samples SET subject_id = device_id WHERE subject_id IS NULL OR subject_id = ''",
                "UPDATE samples SET source_device_id = device_id WHERE source_device_id IS NULL AND provider = 'find-my-web'",
                "CREATE INDEX IF NOT EXISTS samples_by_time ON samples (timestamp)",
                "CREATE UNIQUE INDEX IF NOT EXISTS samples_by_subject_fix ON samples (provider, subject_id, timestamp)",
                "PRAGMA user_version = 2",
            ]
            try statements.forEach(db.execute)
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    private static func columns(of table: String, _ db: WritableSQLite) throws -> Set<String> {
        Set(try db.rows("PRAGMA table_info(\(table))") { $0.text(1) })
    }

    private func logicalPersonIdentifiers(named name: String) throws -> [String] {
        let sql = """
            SELECT DISTINCT provider, subject_id, person_name FROM samples
            WHERE person_name = ? COLLATE NOCASE
            """
        let identifiers = try rows(sql, [.text(name)]) { row -> String? in
            guard let provider = row.text(0), let subjectID = row.text(1), let personName = row.text(2)
            else { return nil }
            return LocationSubjectKey.person(provider: provider, subjectID: subjectID, personName: personName)
        }
        return Set(identifiers).sorted()
    }

    private func enforceOwnerOnlyPermissions() throws {
        let manager = FileManager.default
        try manager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.deletingLastPathComponent().path
        )
        for protectedURL in [url, URL(fileURLWithPath: url.path + "-wal"), URL(fileURLWithPath: url.path + "-shm")]
        where manager.fileExists(atPath: protectedURL.path) {
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: protectedURL.path)
        }
    }

    /// The columns `values(of:)` writes and `sample(from:)` reads, in order.
    private static let sampleColumns = """
        provider, device_id, device_name, person_name, is_me, latitude, longitude, \
        accuracy, position_type, timestamp
        """

    private static func values(of sample: LocationSample) -> [SQLiteValue] {
        [
            .text(sample.provider),
            .text(sample.deviceID),
            .text(sample.deviceName),
            .text(sample.personName),
            .int(sample.isMe ? 1 : 0),
            .double(sample.latitude),
            .double(sample.longitude),
            sample.accuracyMeters.map(SQLiteValue.double) ?? .null,
            sample.positionType.map(SQLiteValue.text) ?? .null,
            .double(sample.timestamp.timeIntervalSince1970),
        ]
    }

    private static func sample(from row: SQLiteRow) -> LocationSample? {
        guard let provider = row.text(0), let deviceID = row.text(1), let deviceName = row.text(2),
            let personName = row.text(3)
        else { return nil }
        return LocationSample(
            provider: provider,
            deviceID: deviceID,
            deviceName: deviceName,
            personName: personName,
            isMe: row.bool(4),
            latitude: row.double(5),
            longitude: row.double(6),
            accuracyMeters: row.isNull(7) ? nil : row.double(7),
            positionType: row.text(8),
            timestamp: Date(timeIntervalSince1970: row.double(9))
        )
    }

    /// `subject_id`, `subject_kind` and `source_device_id`. They follow from
    /// the provider and the device, and only the file spells them out.
    private static func subject(of sample: LocationSample) -> [SQLiteValue] {
        [
            .text(sample.deviceID),
            .text(LocationSubjectKind.name(provider: sample.provider)),
            sample.provider == LocationSampleProvider.web ? .text(sample.deviceID) : .null,
        ]
    }
}
