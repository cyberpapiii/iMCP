import Foundation

/// What happened, in order, written by callbacks and tasks the test does not
/// await. `Counter` is enough when only the number matters.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) { lock.withLock { entries.append(entry) } }

    var all: [String] { lock.withLock { entries } }
}
