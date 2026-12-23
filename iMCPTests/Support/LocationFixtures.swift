import Foundation
import XCTest

@testable import iMCP

/// A session that has never been signed in and never reaches Apple.
@MainActor let signedOutTestSession = ICloudSession(transport: ScriptedTransport(), storage: storageInMemory().0)

/// Venue lookups that find nothing, without asking Maps.
let noVenues = VenueLookup { _, _, _ in [] }

/// A fix from the owner's own iPhone, "Casey's iPhone", unless a test says
/// otherwise.
func locationSample(
    deviceID: String = "phone",
    deviceName: String = "Casey's iPhone",
    personName: String = "Casey",
    isMe: Bool = true,
    latitude: Double = 40.7464,
    longitude: Double = -74.9445,
    accuracyMeters: Double? = 15,
    positionType: String? = "Wifi",
    timestamp: Date
) -> LocationSample {
    LocationSample(
        deviceID: deviceID,
        deviceName: deviceName,
        personName: personName,
        isMe: isMe,
        latitude: latitude,
        longitude: longitude,
        accuracyMeters: accuracyMeters,
        positionType: positionType,
        timestamp: timestamp
    )
}

/// A friend's fix as the sampler records one from Find My People.
func friendSample(
    deviceID: String,
    personName: String = "Alex",
    latitude: Double = 41,
    longitude: Double = -74,
    timestamp: Date
) -> LocationSample {
    LocationSample(
        provider: LocationSampleProvider.people,
        deviceID: deviceID,
        deviceName: "Find My People",
        personName: personName,
        isMe: false,
        latitude: latitude,
        longitude: longitude,
        accuracyMeters: 10,
        positionType: nil,
        timestamp: timestamp
    )
}

/// A place named by hand, whose id is its name.
func namedPlace(
    _ name: String,
    at point: (latitude: Double, longitude: Double),
    radiusMeters: Double = 100,
    kind: String = NamedPlaceKind.notable
) -> NamedPlace {
    NamedPlace(
        id: name,
        name: name,
        latitude: point.latitude,
        longitude: point.longitude,
        radiusMeters: radiusMeters,
        source: NamedPlaceSource.manual,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        kind: kind
    )
}

/// A device as Find My's web client lists one.
func findMyDevice(
    id: String,
    name: String,
    deviceClass: String? = "iPhone",
    ownerID: String? = nil,
    location: FindMyFix? = nil
) -> FindMyDevice {
    FindMyDevice(
        id: id,
        name: name,
        model: deviceClass,
        deviceClass: deviceClass,
        batteryLevel: nil,
        batteryStatus: nil,
        isThisDevice: false,
        ownerID: ownerID,
        canPlaySound: true,
        location: location
    )
}

func findMyFix(latitude: Double = 40.7, longitude: Double = -73.9, timestamp: Date) -> FindMyFix {
    FindMyFix(
        latitude: latitude,
        longitude: longitude,
        horizontalAccuracy: 12,
        timestamp: timestamp,
        positionType: "GPS",
        isOld: false
    )
}

extension FindMyClient {
    /// A client over `transport` for an account that has Find My.
    static func testing(_ transport: ScriptedTransport) -> FindMyClient {
        let findMy = URL(string: "https://p1-fmipweb.icloud.com")!
        let account = try! ICloudAccount(dsid: "1234", webservices: ["findme": findMy])
        return FindMyClient(transport: transport, account: account, clientID: "client-id")
    }
}

extension XCTestCase {
    /// A history in a directory of its own, removed when the current test ends.
    func temporaryHistoryStore(now: @escaping @Sendable () -> Date = { Date() }) -> LocationHistoryStore {
        LocationHistoryStore(url: temporaryDirectoryURL().appendingPathComponent("history.sqlite"), now: now)
    }
}

extension LocationWindowModel {
    /// A model with no Find My session and lookups that find nothing, so it
    /// never asks Apple or Maps.
    static func testing(
        store: LocationHistoryStore,
        venueLookup: VenueLookup = noVenues,
        addressLoader: @escaping ReverseGeocoder.Loader = { _, _ in nil },
        samplerStatus: @escaping @Sendable () async -> LocationSamplerStatus = {
            LocationSamplerStatus(isRunning: true)
        },
        clock: WallClock = .live
    ) -> LocationWindowModel {
        LocationWindowModel(
            store: store,
            venueLookup: venueLookup,
            addressLoader: addressLoader,
            session: { signedOutTestSession },
            samplerStatus: samplerStatus,
            clock: clock
        )
    }
}

/// A Find My People gate that is switched off and holds no secrets.
func peopleSwitchedOff() -> FindMyPeopleReadiness {
    FindMyPeopleReadiness(
        storage: peopleKeyStorage(),
        peopleEnabled: false,
        loadPeople: { _ in [] }
    )
}

extension LocationService {
    /// A service whose store, session, and lookups are the test's own, so it
    /// never reads the app's history, session, or Maps.
    static func testing(
        peopleReadiness: FindMyPeopleReadiness,
        historyStore: LocationHistoryStore,
        session: @escaping SessionProvider = { signedOutTestSession },
        venueLookup: VenueLookup = noVenues,
        addresses: @escaping ReverseGeocoder.Loader = { _, _ in nil }
    ) -> LocationService {
        LocationService(
            peopleReadiness: peopleReadiness,
            historyStore: historyStore,
            session: session,
            sampler: LocationSampler(store: historyStore, peopleLoader: { [] }, chosenPhone: { nil }),
            venueLookup: venueLookup,
            addresses: addresses
        )
    }
}
