import Foundation
import XCTest

@testable import iMCP

/// What a sign-in or validation makes of the record it replaces, which is the
/// only copy of the password and tokens.
final class ICloudStoredRecordTests: XCTestCase {
    private let moment = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private var previous: ICloudCredentials {
        ICloudCredentials(
            accountName: "old@example.com",
            accountCountry: "USA",
            sessionToken: "old-session",
            trustToken: "old-trust",
            webAuthToken: "old-webauth",
            webAuthUser: "old-webuser",
            trustedAt: Date(timeIntervalSinceReferenceDate: 700_000_000),
            dsid: "old-dsid",
            webservices: ["findme": URL(string: "https://p1-fmipweb.icloud.com:443")!],
            cookies: [
                ICloudStoredCookie(name: "session", value: "old", domain: ".icloud.com", path: "/", expiresAt: nil)
            ],
            updatedAt: Date(timeIntervalSinceReferenceDate: 700_000_100),
            password: "old-pw",
            clientID: "old-client",
            lastAutomaticReauthenticationAt: Date(timeIntervalSinceReferenceDate: 700_000_200),
            lastUnattendedPasswordAt: Date(timeIntervalSinceReferenceDate: 700_000_300),
            accountRepairPending: false
        )
    }

    private func saved(_ data: Data?) throws -> ICloudCredentials {
        try JSONDecoder().decode(ICloudCredentials.self, from: try XCTUnwrap(data))
    }

    /// A manual sign-in whose steps return a session token and nothing else:
    /// no trust token, no country, no cookies.
    private func bareSignIn(loginBody: [String: Any]) async throws -> (
        record: ICloudCredentials, clientID: String, error: Error?
    ) {
        let transport = ScriptedTransport()
        let (storage, data) = storageInMemory()
        await storage.save(previous)
        transport.stub("authorize/signin")
        transport.stub("signin/init", json: challengeBody)
        transport.stub("signin/complete", headers: ["X-Apple-Session-Token": "new-session"])
        transport.stub("accountLogin", json: loginBody)
        let client = ICloudAuthClient(transport: transport, storage: storage, now: { [moment] in moment })
        var failure: Error?
        do {
            _ = try await client.signIn(accountName: "new@example.com", password: "new-pw")
        } catch {
            failure = error
        }
        return (try saved(data()), await client.clientID, failure)
    }

    /// With an account the session replaces the old one whole: what it did
    /// not bring is gone, and only the password guard's stamps carry over.
    func testAnAccountReplacesTheOldSessionWhole() async throws {
        let (record, clientID, error) = try await bareSignIn(loginBody: accountLoginBody())

        XCTAssertNil(error)
        var expected = previous
        expected.accountName = "new@example.com"
        expected.accountCountry = ""
        expected.sessionToken = "new-session"
        expected.trustToken = nil
        expected.webAuthToken = nil
        expected.webAuthUser = nil
        expected.trustedAt = moment
        expected.dsid = "12345"
        expected.webservices = try ICloudAccount(
            accountLoginBody: JSONSerialization.data(withJSONObject: accountLoginBody())
        ).webservices
        expected.cookies = []
        expected.updatedAt = moment
        expected.password = "new-pw"
        expected.clientID = clientID
        XCTAssertEqual(record, expected)
    }

    /// A repair gate that names no endpoints updates the record in place:
    /// whatever the session did not bring survives.
    func testAGateWithoutAnAccountKeepsWhatTheSessionDidNotBring() async throws {
        var body = accountLoginBody(includeFindMy: false)
        body["termsUpdateNeeded"] = true
        let (record, clientID, error) = try await bareSignIn(loginBody: body)

        XCTAssertEqual(error as? ICloudAuthError, .accountRepairRequired)
        var expected = previous
        expected.accountName = "new@example.com"
        expected.sessionToken = "new-session"
        expected.updatedAt = moment
        expected.password = "new-pw"
        expected.clientID = clientID
        expected.accountRepairPending = true
        XCTAssertEqual(record, expected)
    }

    /// The gate takes a new trust token and a filled jar, but not a new
    /// `trustedAt`.
    func testAGateWithoutAnAccountTakesTheNewTokenAndJar() async throws {
        let transport = ScriptedTransport()
        let (storage, data) = storageInMemory()
        await storage.save(previous)
        var body = accountLoginBody()
        body["termsUpdateNeeded"] = true
        transport.stub(
            "validate",
            headers: ["X-Apple-TwoSV-Trust-Token": "new-trust", "X-Apple-ID-Account-Country": "CAN"],
            json: body
        )
        transport.install([
            try XCTUnwrap(
                HTTPCookie(properties: [
                    .name: ICloudCookie.webAuthToken, .value: "new-webauth", .domain: ".icloud.com", .path: "/",
                ])
            )
        ])
        let client = ICloudAuthClient(transport: transport, storage: storage, now: { [moment] in moment })

        let outcome = await client.recover(.findMyRejected)

        XCTAssertEqual(outcome.label, "accountRepairRequired")
        let record = try saved(data())
        XCTAssertEqual(record.trustToken, "new-trust")
        XCTAssertEqual(record.trustedAt, previous.trustedAt)
        XCTAssertEqual(record.accountCountry, "CAN")
        XCTAssertEqual(Set(record.cookies?.map(\.value) ?? []), ["old", "new-webauth"])
        XCTAssertEqual(record.webAuthToken, "new-webauth")
        XCTAssertEqual(record.webAuthUser, "old-webuser")
        XCTAssertEqual(record.dsid, "old-dsid")
        XCTAssertEqual(record.webservices, previous.webservices)
    }
}
