import Foundation

/// One person's track over one range, on the one device that was carried.
struct LocationTrack: Sendable {
    /// The person's samples, every device.
    let samples: [LocationSample]
    let timeline: DeviceTimeline

    var person: String? { samples.max(by: { $0.timestamp < $1.timestamp })?.personName }

    var deviceName: String? { timeline.deviceName.isEmpty ? nil : timeline.deviceName }

    var deviceSamples: [LocationSample] { samples.filter { $0.deviceID == timeline.deviceID } }

    static func subject(of samples: [LocationSample]) -> [LocationSample] {
        let mine = samples.filter(\.isMe)
        return mine.isEmpty ? samples : mine
    }

    /// The user's own track, read the same way by `location_timeline` and the
    /// Location window: the signed-in user's samples when there are any
    /// (everyone's otherwise), without Find My People rows.
    static func read(
        from store: LocationHistoryStore,
        range: Range<Date>,
        now: Date,
        places: [NamedPlace],
        minimumDwell: TimeInterval = LocationPolicy.defaultDwell,
        fallbackDevice: String? = nil
    ) async throws -> LocationTrack {
        let samples = try await store.samples(
            person: nil,
            device: nil,
            from: range.lowerBound,
            to: range.upperBound,
            limit: LocationPolicy.historyReadCap,
            includePeople: false
        )
        return LocationTrack(
            samples: subject(of: samples),
            range: range,
            now: now,
            places: places,
            minimumDwell: minimumDwell,
            fallbackDevice: fallbackDevice
        )
    }

    /// `samples` are one person's. One device, not all of them: a Mac sitting
    /// at home and a phone out in the world would otherwise interleave into a
    /// track that teleports. The most-moved device is the one that was carried.
    init(
        samples: [LocationSample],
        range: Range<Date>,
        now: Date,
        places: [NamedPlace],
        minimumDwell: TimeInterval = LocationPolicy.defaultDwell,
        fallbackDevice: String? = nil
    ) {
        self.samples = samples
        timeline = VisitInference.timeline(
            deviceID: VisitInference.mostMovedDevice(in: samples) ?? fallbackDevice ?? "",
            samples: samples,
            range: range,
            now: now,
            places: places,
            minimumDwell: minimumDwell
        )
    }
}
