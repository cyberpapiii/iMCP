import Foundation
import XCTest

@testable import iMCP

func accountLoginBody(includeFindMy: Bool = true) -> [String: Any] {
    var services: [String: Any] = [
        "reminders": ["url": "https://p42-remindersws.icloud.com:443", "status": "active"]
    ]
    if includeFindMy {
        services["findme"] = ["url": "https://p42-fmipweb.icloud.com:443", "status": "active"]
    }
    return ["dsInfo": ["dsid": "12345"], "webservices": services]
}

/// The salt and B below are arbitrary well-formed values. The point of these
/// tests is the flow around SRP, not SRP itself, which `ICloudSRPTests` covers.
let challengeBody: [String: Any] = [
    "salt": Data(repeating: 0x11, count: 16).base64EncodedString(),
    "b": Data(repeating: 0x22, count: 256).base64EncodedString(),
    "c": "challenge-cookie",
    "iteration": 20,
    "protocol": "s2k",
]

/// A credential storage over a fresh in-memory item, and a read of what it
/// holds. Make an `InMemoryKeychainItem` directly to make it fail.
func storageInMemory() -> (ICloudCredentialStorage, () -> Data?) {
    let item = InMemoryKeychainItem()
    return (item.iCloudCredentialStorage, { item.data })
}

func storedWebAuthCookie(_ value: String) -> ICloudStoredCookie {
    ICloudStoredCookie(name: "X-APPLE-WEBAUTH-TOKEN", value: value, domain: ".icloud.com", path: "/", expiresAt: nil)
}

/// The tokens of a sign-in and nothing else, so a restore has to validate.
func storedTokens(trustedAt: Date = Date()) -> ICloudCredentials {
    ICloudCredentials(
        accountName: "user@example.com",
        accountCountry: "USA",
        sessionToken: "stored-session-token",
        trustToken: "stored-trust-token",
        webAuthToken: "webauth",
        webAuthUser: "webuser",
        trustedAt: trustedAt
    )
}

/// A whole saved session, endpoints and cookies included, which a restore
/// adopts without asking Apple.
func storedSession(
    password: String? = "pw",
    clientID: String? = nil,
    cookies: [ICloudStoredCookie]? = [storedWebAuthCookie("old")]
) -> ICloudCredentials {
    var credentials = storedTokens(trustedAt: Date().addingTimeInterval(-3_600))
    credentials.dsid = "12345"
    credentials.webservices = ["findme": URL(string: "https://p42-fmipweb.icloud.com:443")!]
    credentials.cookies = cookies
    credentials.password = password
    credentials.clientID = clientID
    return credentials
}

/// The record a test storage holds, which has to be there.
func savedCredentials(
    _ data: Data?,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> ICloudCredentials {
    try JSONDecoder().decode(ICloudCredentials.self, from: XCTUnwrap(data, file: file, line: line))
}

/// A cookie as Apple sets one on the session's jar.
func appleCookie(
    _ value: String,
    name: String = "X-APPLE-WEBAUTH-TOKEN",
    domain: String = ".icloud.com",
    expires: Date? = nil
) -> HTTPCookie {
    var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: "/"]
    properties[.expires] = expires
    return HTTPCookie(properties: properties)!
}

/// Find My's answer with the owner's one iPhone, located.
func deviceListBody() -> [String: Any] {
    let location: [String: Any] = ["latitude": 40.7, "longitude": -73.9, "timeStamp": 1_700_000_000_000.0]
    let phone: [String: Any] = [
        "id": "phone-1", "name": "Casey's iPhone", "deviceClass": "iPhone", "location": location,
    ]
    return ["serverContext": ["a": 1], "content": [phone]]
}

/// Find My accepting a session whose account has no devices.
let emptyDeviceListBody: [String: Any] = ["content": [Any](), "serverContext": [String: Any]()]

extension ScriptedTransport {
    /// The handshake before the password proof, which every sign-in starts
    /// with. The test stubs what `signin/complete` answers.
    func stubSignInHandshake() {
        stub("authorize/signin", headers: ["scnt": "scnt-1"])
        stub("signin/init", headers: ["X-Apple-ID-Session-Id": "session-1"], json: challengeBody)
    }

    /// A password sign-in Apple accepts without a code. A nil `trustToken`
    /// is Apple honoring the one it was sent.
    func stubSignIn(trustToken: String? = "fresh-trust-token", accountLogin: [String: Any] = accountLoginBody()) {
        stubSignInHandshake()
        var headers = ["X-Apple-Session-Token": "fresh-session-token", "X-Apple-ID-Account-Country": "USA"]
        headers["X-Apple-TwoSV-Trust-Token"] = trustToken
        stub("signin/complete", headers: headers)
        stub("accountLogin", json: accountLogin)
    }

    /// The same password sign-in, stopped at the request for a code.
    func stubSignInAskingForACode() {
        stubSignInHandshake()
        stub("signin/complete", status: 409, json: ["authType": "hsa2"])
    }
}

extension ICloudCredentialStorage {
    /// Plants `credentials` as the stored record, whatever was there. The app
    /// writes only through `update`; this is that call for a test's setup.
    @discardableResult
    func save(_ credentials: ICloudCredentials) async -> Bool {
        do {
            return try await update { _ in credentials } != nil
        } catch {
            return false
        }
    }
}
