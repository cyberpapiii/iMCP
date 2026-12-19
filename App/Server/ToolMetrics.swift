import Foundation
import OSLog

/// Fixed-size process totals. No client, service, argument, result or error strings.
struct ToolMetrics: Sendable {
    enum Outcome { case success, failed, busy, cancelled }
    private(set) var calls = 0
    private(set) var failed = 0
    private(set) var cancelled = 0
    private(set) var busy = 0
    private(set) var highWater = 0
    private(set) var payloadBytes: UInt64 = 0
    private(set) var latency = Array(repeating: 0, count: 6)

    mutating func record(_ outcome: Outcome, elapsed: Duration, active: Int, bytes: Int) {
        calls += 1
        highWater = max(active, highWater)
        payloadBytes &+= UInt64(bytes)
        switch outcome {
        case .success: break
        case .failed: failed += 1
        case .cancelled: cancelled += 1
        case .busy: busy += 1
        }
        let bucket = [1, 10, 100, 1000, 10000].firstIndex { elapsed < .milliseconds($0) } ?? 5
        latency[bucket] += 1
        if calls.isMultiple(of: 256) {
            let summary =
                "calls=\(calls) failed=\(failed) cancelled=\(cancelled) busy=\(busy) peak=\(highWater) bytes=\(payloadBytes) latency=\(latency)"
            Logger.server.debug("Tool totals: \(summary, privacy: .public)")
        }
    }
}
