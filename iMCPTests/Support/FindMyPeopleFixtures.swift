import Foundation

@testable import iMCP

/// LocalStorage key storage over two in-memory Keychain items.
func peopleKeyStorage(
    database: InMemoryKeychainItem = InMemoryKeychainItem(),
    identity: InMemoryKeychainItem = InMemoryKeychainItem(),
    randomSecret: @escaping @Sendable () -> Data? = { Data(repeating: 8, count: 32) }
) -> LocalStorageKeyStorage {
    LocalStorageKeyStorage(databaseKey: database.calls, identitySecret: identity.calls, randomSecret: randomSecret)
}

/// A Find My People gate that is on with both secrets stored, so what it
/// answers is up to `loadPeople`.
func peopleReady(
    quiescePeopleSampling: @escaping @Sendable () async -> Void = {},
    database: InMemoryKeychainItem = InMemoryKeychainItem(Data(repeating: 3, count: 32)),
    identity: InMemoryKeychainItem = InMemoryKeychainItem(Data(repeating: 4, count: 32)),
    loadPeople: @escaping FindMyPeopleReadiness.PeopleLoader = { _ in [] }
) -> FindMyPeopleReadiness {
    FindMyPeopleReadiness(
        storage: peopleKeyStorage(database: database, identity: identity),
        peopleEnabled: true,
        quiescePeopleSampling: quiescePeopleSampling,
        loadPeople: loadPeople
    )
}

/// A friend as the LocalStorage provider reads one.
func localStoragePerson(
    id: String,
    name: String,
    latitude: Double = 40.7,
    timestamp: Date? = Date(timeIntervalSince1970: 1_700_000_000)
) -> LocalStoragePerson {
    LocalStoragePerson(
        serverIdentifier: id,
        displayName: name,
        fix: LocalStoragePersonFix(
            latitude: latitude,
            longitude: -73.9,
            horizontalAccuracy: 12,
            timestamp: timestamp,
            verticalAccuracy: 8,
            altitude: 25,
            speed: 1.5,
            course: 90,
            motionActivityState: 2,
            locationLabel: "Work"
        ),
        source: "findmylocateagent-localstorage"
    )
}

/// The payload the user-run capture seals: magic, nonce, baseline digest,
/// installation binding, database key.
func bootstrapPayload(
    databaseKey: Data,
    nonce: UUID,
    baselineDigest: Data,
    installationBinding: Data
) -> Data {
    FindMyPeopleBootstrap.payloadMagic + withUnsafeBytes(of: nonce.uuid) { Data($0) }
        + baselineDigest + installationBinding + databaseKey
}
