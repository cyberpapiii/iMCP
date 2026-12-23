import Foundation

/// What the app logs at each step of a connection's auth preamble. A failed
/// handshake is diagnosed from a user's Console log by grepping these.
enum AuthPreambleDiagnostics {
    static let challengeSent = "auth-preamble challenge sent"
    static let verifiedPaired = "auth-preamble verified-paired"
    static let verifiedUnpaired = "auth-preamble verified-unpaired"
    static let invalidSignature = "auth-preamble invalid-signature"
    static let noResponseGrace = "auth-preamble no-response-grace"
}

/// What a connection proved with its AUTH-RESPONSE.
enum ConnectionAuth: Equatable {
    case none
    case invalidSignature
    case verifiedUnpaired(fingerprint: String)
    /// Paired already, or it redeemed a pairing code (`byCode`). A code's
    /// pairing is saved only once the connection is admitted: a connection
    /// that is dropped first must not leave a paired key that admits its
    /// next reconnect without asking.
    case preAuthenticated(fingerprint: String, byCode: Bool)
}

enum ConnectionPhase: Equatable {
    case settingUp
    case awaitingApproval
    case approved
    case removing
}

/// One connection's trust and progress, and the rules that follow from them.
/// `ServerNetworkManager` keeps one per accepted socket.
struct ConnectionSession: Equatable {
    enum Admission: Equatable {
        case admit(pairingFingerprint: String?)
        case ask(verifiedFingerprint: String?)
        case deny(DenialReason)
    }

    enum DenialReason: Equatable {
        case invalidSignature
        case approvalQueueFull
    }

    /// Requests an unapproved session may make before it is closed. Serving
    /// rejections forever leaves a client polling on a healthy socket; cut
    /// loose, it reconnects and runs pairing or approval from scratch.
    static let unapprovedRequestLimit = 3

    var auth: ConnectionAuth
    var phase: ConnectionPhase
    private(set) var unapprovedRequests = 0

    init(auth: ConnectionAuth = .none, phase: ConnectionPhase = .settingUp) {
        self.auth = auth
        self.phase = phase
    }

    var isApproved: Bool { phase == .approved }

    var isStalledSetup: Bool { phase == .settingUp }

    /// The initialize-time decision. A valid signature proves only that the
    /// peer holds a key, which any client can, so an unpaired one is asked
    /// about; a broken or forged handshake is refused without asking.
    func admission(hasRoomToAwaitApproval: Bool) -> Admission {
        switch auth {
        case .preAuthenticated(let fingerprint, let byCode):
            return .admit(pairingFingerprint: byCode ? fingerprint : nil)
        case .invalidSignature:
            return .deny(.invalidSignature)
        case .none:
            return hasRoomToAwaitApproval ? .ask(verifiedFingerprint: nil) : .deny(.approvalQueueFull)
        case .verifiedUnpaired(let fingerprint):
            return hasRoomToAwaitApproval ? .ask(verifiedFingerprint: fingerprint) : .deny(.approvalQueueFull)
        }
    }

    mutating func recordUnapprovedRequest() -> Bool {
        unapprovedRequests += 1
        return unapprovedRequests >= Self.unapprovedRequestLimit
    }
}
