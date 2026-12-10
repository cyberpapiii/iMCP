import Foundation

/// One of the signed-in user's iPhones, as Settings lists it.
struct TrackablePhone: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let model: String?
}

/// Which iPhone the owner chose to follow. Two iPhones on one Apple ID both
/// report fixes, and following whichever reported last makes the history
/// jump between them, so the choice is the owner's and it stays until they
/// change it. Nil means no choice: the phone seen most recently.
struct TrackedPhoneChoice: Sendable {
    let read: @Sendable () -> String?
    let write: @Sendable (String?) -> Void

    static let saved = TrackedPhoneChoice(
        read: { UserDefaults.standard.string(forKey: PreferenceKey.locationTrackedPhone) },
        write: { UserDefaults.standard.set($0, forKey: PreferenceKey.locationTrackedPhone) }
    )
}
