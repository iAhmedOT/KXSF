import Foundation

/// One ordered description of what the Live Activity should show.
///
/// Snapshots are created synchronously on the main actor (where the player state, schedule
/// and artwork cache are mutated) and then delivered to the Live Activity actor through
/// unstructured tasks. Those deliveries can arrive out of creation order, so each snapshot
/// carries a monotonically increasing `sequence` and the receiver applies only newer ones
/// (`LiveActivitySnapshotGate`). Without that, an older "artwork not cached yet" snapshot
/// that arrives late overwrites the newer snapshot that carries the freshly stored artwork
/// revision, and the activity keeps showing the station-logo fallback until some unrelated
/// player/schedule change happens.
public struct LiveActivitySnapshot: Equatable, Sendable {
    public static let fallbackTitle = "Live on KXSF"

    public let sequence: UInt64
    public let showTitle: String
    public let hostName: String?
    public let timeRange: String?
    /// The current show's artwork URL string, only when the shared cache holds those bytes.
    public let artworkRevision: String?
    public let isPlaying: Bool

    public init(
        sequence: UInt64,
        showTitle: String,
        hostName: String?,
        timeRange: String?,
        artworkRevision: String?,
        isPlaying: Bool
    ) {
        self.sequence = sequence
        self.showTitle = showTitle
        self.hostName = hostName
        self.timeRange = timeRange
        self.artworkRevision = artworkRevision
        self.isPlaying = isPlaying
    }
}

/// Builds sequenced snapshots on the main actor.
///
/// Callers pass the player state and show explicitly. They must not re-read `@Published`
/// properties inside a Combine sink: `@Published` emits on *willSet*, so during the sink
/// the property still holds the previous value (see `LiveActivitySnapshotTests`).
@MainActor
public final class LiveActivitySnapshotSource {
    private let isArtworkCached: @MainActor (String) -> Bool
    private var lastSequence: UInt64 = 0

    public nonisolated init(isArtworkCached: @escaping @MainActor (String) -> Bool) {
        self.isArtworkCached = isArtworkCached
    }

    public func snapshot(show: KXSFShow?, isPlaying: Bool) -> LiveActivitySnapshot {
        lastSequence += 1
        // Only reference bytes that are really cached for *this* show, so the activity never
        // points at a mismatched or missing image (the view then shows the station logo).
        let revision = show?.artworkURL?.absoluteString
        let cachedRevision = revision.flatMap { isArtworkCached($0) ? $0 : nil }
        let hostName = show?.hostName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LiveActivitySnapshot(
            sequence: lastSequence,
            showTitle: show?.name ?? LiveActivitySnapshot.fallbackTitle,
            hostName: (hostName?.isEmpty ?? true) ? nil : hostName,
            timeRange: show?.displayTimeRange,
            artworkRevision: cachedRevision,
            isPlaying: isPlaying
        )
    }
}

/// Receiver-side ordering: accepts a snapshot only if it is newer than the last accepted one.
public struct LiveActivitySnapshotGate: Sendable {
    public private(set) var lastAcceptedSequence: UInt64?

    public init() {}

    public mutating func accept(_ snapshot: LiveActivitySnapshot) -> Bool {
        if let lastAcceptedSequence, snapshot.sequence <= lastAcceptedSequence { return false }
        lastAcceptedSequence = snapshot.sequence
        return true
    }
}

/// Decides whether a playing-state apply needs to call `Activity.update`.
///
/// The comparison is against the activity's *live* content as reported by ActivityKit at apply
/// time (never a remembered "last applied" value), so an externally dismissed/ended activity, a
/// failed request or a system-side change can never be hidden by a stale cache. Anything other
/// than an active activity with identical content is updated.
public enum LiveActivityUpdatePolicy {
    public enum Decision: Equatable, Sendable { case skip, update }

    public static func decision<State: Equatable>(current: State, isActive: Bool, desired: State) -> Decision {
        isActive && current == desired ? .skip : .update
    }
}

/// Pixel budget for Live Activity artwork in the compact `.small` family.
///
/// The shared cache stores a 512 px square JPEG (sized for the iPhone Lock Screen). The `.small`
/// family (CarPlay Dashboard, Watch Smart Stack) shows a ~44 pt tile, so the view decodes a
/// thumbnail no larger than the tile at the display scale. This keeps the image the system has to
/// carry for that family proportional to what is drawn. It is a mitigation for a suspected
/// image-size limit when the view is rendered off-device; that limit is not verified here.
public enum LiveActivityArtworkSizing {
    public static func maximumPixelSide(pointSide: Double, displayScale: Double) -> Int {
        let scale = min(max(displayScale, 1), 3)
        let side = max(pointSide, 1)
        return Int((side * scale).rounded(.up))
    }
}
