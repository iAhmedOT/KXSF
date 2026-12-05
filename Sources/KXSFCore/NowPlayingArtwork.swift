import Foundation

/// What artwork the system Now Playing surface should carry.
public enum NowPlayingArtworkChoice<Artwork> {
    /// Nothing is being advertised (player idle), so no artwork at all.
    case none
    /// The official KXSF logo: no current show, no artwork URL, nothing cached for it yet,
    /// or the cached bytes are unusable.
    case fallback
    /// The cached artwork for the current show's `revision` (its artwork URL string).
    case show(revision: String, artwork: Artwork)
}

extension NowPlayingArtworkChoice: Equatable where Artwork: Equatable {}

/// Chooses Now Playing artwork from the *current* player state and schedule only, so a late
/// download for a previous show, or one that finished after playback went idle, can never put
/// the wrong picture next to the current title. The platform supplies how to read cached
/// bytes (`loadData`, keyed by revision) and how to turn them into an image (`makeArtwork`,
/// nil for unusable data); this type is UI-framework free so it is unit-testable.
@MainActor
public final class NowPlayingArtworkResolver<Artwork> {
    private let loadData: (String) -> Data?
    private let makeArtwork: (Data) -> Artwork?
    private var built: (revision: String, data: Data, artwork: Artwork)?

    public init(loadData: @escaping (String) -> Data?, makeArtwork: @escaping (Data) -> Artwork?) {
        self.loadData = loadData
        self.makeArtwork = makeArtwork
    }

    /// The revision the current show would use, whether or not it is cached yet.
    public static func expectedRevision(schedule: KXSFSchedule, now: Date = Date()) -> String? {
        guard let revision = schedule.markedShow(at: now)?.artworkURL?.absoluteString, !revision.isEmpty else { return nil }
        return revision
    }

    public func choice(state: PlaybackState, schedule: KXSFSchedule, now: Date = Date()) -> NowPlayingArtworkChoice<Artwork> {
        if case .idle = state { return .none }
        guard let revision = Self.expectedRevision(schedule: schedule, now: now) else {
            built = nil
            return .fallback
        }
        // Cache miss (still loading, failed, or replaced by another show's artwork).
        guard let data = loadData(revision), !data.isEmpty else {
            built = nil
            return .fallback
        }
        if let built, built.revision == revision, built.data == data {
            return .show(revision: revision, artwork: built.artwork)
        }
        guard let artwork = makeArtwork(data) else {
            built = nil
            return .fallback
        }
        built = (revision, data, artwork)
        return .show(revision: revision, artwork: artwork)
    }

    /// Whether an artwork cache load for `revision` that just finished matters for what is on
    /// air right now. False for a prior show's late completion and whenever idle.
    public func isRelevant(loadedRevision: String, state: PlaybackState, schedule: KXSFSchedule, now: Date = Date()) -> Bool {
        if case .idle = state { return false }
        return Self.expectedRevision(schedule: schedule, now: now) == loadedRevision
    }
}
