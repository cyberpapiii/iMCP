import Combine
@testable import iMCP
import XCTest

/// A pairing code buys one client a trip past the approval dialog, so the two
/// things keeping it honest are single use and a short expiry.
final class PairingCodeIssuerTests: XCTestCase {
    func testIssuedCodeValidatesOnce() async {
        let issuer = PairingCodeIssuer()
        let issued = await issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let firstValidation = await issuer.redeem(issued.code, at: Date(timeIntervalSince1970: 1_100))
        let secondValidation = await issuer.redeem(issued.code, at: Date(timeIntervalSince1970: 1_200))
        XCTAssertEqual(firstValidation, .readOnly)
        XCTAssertNil(secondValidation)
    }

    func testExpiredCodeRejected() async {
        let issuer = PairingCodeIssuer()
        let issued = await issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let expiredAt = issued.expiresAt.addingTimeInterval(1)
        let validation = await issuer.redeem(issued.code, at: expiredAt)
        XCTAssertNil(validation)
    }

    func testWrongCodeRejected() async {
        let issuer = PairingCodeIssuer()
        _ = await issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let validation = await issuer.redeem("WRONG12", at: Date(timeIntervalSince1970: 1_100))
        XCTAssertNil(validation)
    }

    func testCodeIsDiscardedAfterThreeWrongGuesses() async {
        let issuer = PairingCodeIssuer()
        let issued = await issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let now = Date(timeIntervalSince1970: 1_100)
        for _ in 0 ..< PairingCodeIssuer.maxFailedAttempts {
            let wrong = await issuer.redeem("WRONG12", at: now)
            XCTAssertNil(wrong)
        }
        let validation = await issuer.redeem(issued.code, at: now)
        XCTAssertNil(validation)
    }

    /// The Connect window shows the code until told it is gone.
    @MainActor
    func testDiscardIsAnnouncedOnTheThirdWrongGuessOnly() {
        let issuer = PairingCodeIssuer()
        var events: [PairingCodeIssuer.Event] = []
        let subscription = issuer.events.sink { events.append($0) }
        defer { subscription.cancel() }

        let issued = issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let now = Date(timeIntervalSince1970: 1_100)
        for expected in [0, 0, 1] {
            _ = issuer.redeem("WRONG12", at: now)
            XCTAssertEqual(events.count, expected)
        }
        XCTAssertEqual(events, [.exhausted(code: issued.code)])
    }

    /// A used code is announced as used, which is what lets the Connect
    /// window wait to say who it paired.
    @MainActor
    func testRedeemingTheCodeAnnouncesItAsRedeemed() {
        let issuer = PairingCodeIssuer()
        var events: [PairingCodeIssuer.Event] = []
        let subscription = issuer.events.sink { events.append($0) }
        defer { subscription.cancel() }

        let issued = issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(issuer.redeem(issued.code, at: Date(timeIntervalSince1970: 1_100)), .readOnly)
        XCTAssertNil(issuer.redeem(issued.code, at: Date(timeIntervalSince1970: 1_200)))

        XCTAssertEqual(events, [.redeemed(code: issued.code)])
    }

    func testCodeSurvivesTwoWrongGuesses() async {
        let issuer = PairingCodeIssuer()
        let issued = await issuer.issue(access: .readOnly, at: Date(timeIntervalSince1970: 1_000))
        let now = Date(timeIntervalSince1970: 1_100)
        for _ in 0 ..< 2 {
            let wrong = await issuer.redeem("WRONG12", at: now)
            XCTAssertNil(wrong)
        }
        let validation = await issuer.redeem(issued.code, at: now)
        XCTAssertEqual(validation, .readOnly)
    }
}
