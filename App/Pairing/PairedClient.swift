import Foundation

/// A client trusted via public-key fingerprint after pairing.
///
/// Fingerprint format: see `AuthPreamble.clientPublicKeyFingerprint`.
struct PairedClient: Codable, Identifiable, Equatable {
    let fingerprint: String
    let label: String
    let addedAt: Date

    struct Policy: Codable, Equatable, Sendable {
        let revision: UUID
        let access: ClientAccess
    }
    /// Nil only on a record saved before policies existed, which keeps every
    /// tool. A `let`, so leaving it out does not compile.
    let policy: Policy?
    var access: ClientAccess { policy?.access ?? .all }

    var id: String { fingerprint }

    /// The key as the approval prompt and Settings show it: its two ends.
    static func shortFingerprint(_ fingerprint: String) -> String {
        guard fingerprint.count > 16 else { return fingerprint }
        return "\(fingerprint.prefix(8))…\(fingerprint.suffix(8))"
    }
}

extension PairedClient {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fingerprint = try values.decode(String.self, forKey: .fingerprint)
        label = try values.decode(String.self, forKey: .label)
        addedAt = try values.decode(Date.self, forKey: .addedAt)
        // Only a legacy record may omit the policy. Null and malformed
        // policies must never turn into unrestricted access.
        policy = values.contains(.policy) ? try values.decode(Policy.self, forKey: .policy) : nil
    }
}
