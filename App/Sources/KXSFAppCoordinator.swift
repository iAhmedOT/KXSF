import Combine
import Foundation
import KXSFCore
import WidgetKit

@MainActor
final class KXSFAppCoordinator: ObservableObject {
    /// The one long-lived coordinator. The phone window scene and the CarPlay scene (which may
    /// connect first, on a cold launch from the car) must both use this instance so there is
    /// exactly one LiveShowStore, one AudioPlayerService (and so one AVPlayer), and one set of
    /// remote-command handlers.
    static let shared = KXSFAppCoordinator()

    let player: AudioPlayerService
    let liveShow: LiveShowStore
    let carPlaySession: CarPlaySession

    private let nowPlaying: KXSFNowPlayingController
    private var cancellables: Set<AnyCancellable> = []
    private var artworkDownloads: ArtworkDownloadCoordinator!

    private init(
        player: AudioPlayerService = .shared,
        liveShow: LiveShowStore = LiveShowStore()
    ) {
        self.player = player
        self.liveShow = liveShow
        // The shared isPlaying flag is only written when in-memory state changes, so a process
        // killed mid-playback leaves it stale `true` while this launch starts idle. Reconcile it
        // once with the real current state (writes only on mismatch; one timeline reload).
        if KXSFPlaybackSnapshot.setIsPlaying(player.state.isPlaying) {
            WidgetCenter.shared.reloadTimelines(ofKind: KXSFConstants.homeWidgetKind)
        }
        let session = CarPlaySession(transport: player)
        self.carPlaySession = session
        self.nowPlaying = KXSFNowPlayingController(session: session)
        self.artworkDownloads = ArtworkDownloadCoordinator(
            currentArtworkURL: { [weak liveShow] in liveShow?.currentShow?.artworkURL },
            isCached: { KXSFArtworkRepository.hasData(matching: $0) },
            fetch: { url in
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 5_000_000 else {
                    throw URLError(.badServerResponse)
                }
                return data
            },
            // Decode/crop/JPEG-encode run off the main actor; only the small write is on main,
            // after the coordinator re-verifies the show is still current.
            transform: { data in try KXSFArtworkRepository.prepareSquareJPEG(from: data) },
            store: { data, revision in try KXSFArtworkRepository.storePrepared(data, revision: revision) },
            didStore: { [weak self] revision in
                guard let self, self.latestShow?.artworkURL?.absoluteString == revision else { return }
                WidgetCenter.shared.reloadTimelines(ofKind: KXSFConstants.homeWidgetKind)
                // Refresh system Now Playing artwork now that the cache has it.
                self.nowPlaying.artworkDidLoad(revision: revision)
                // Newer sequence than any snapshot built before the store, so a late
                // "not cached yet" snapshot from the sink can no longer clear this revision.
                self.publishLiveActivity()
            }
        )

        player.$state
            .combineLatest(liveShow.$schedule)
            .sink { [weak self] state, schedule in
                guard let self else { return }
                // @Published emits on willSet: use these values, never re-read
                // `player.state` / `liveShow.schedule` here (they still hold the old value).
                self.latestState = state
                self.latestShow = schedule.currentShow
                // Keep the schedule timer alive while audio is loading/playing (it may be
                // backgrounded or in a car); drop that reason when idle/failed.
                self.liveShow.setPlaybackState(state)
                self.nowPlaying.update(state: state, schedule: schedule)
                let show = schedule.currentShow
                let programChanged = KXSFPlaybackSnapshot.setProgram(
                    title: show?.name,
                    timeRange: show?.timeRange,
                    artworkURL: show?.artworkURL
                )
                if programChanged {
                    WidgetCenter.shared.reloadTimelines(ofKind: KXSFConstants.homeWidgetKind)
                }

                // The snapshot already carries the revision when it is cached, so a cache hit
                // needs no second update (the old extra update re-read the stale willSet state).
                self.publishLiveActivity()
                // Stale-download protection (cancel, newest-request token, current-URL check
                // right before the cache store) lives in ArtworkDownloadCoordinator.
                self.artworkDownloads.prepare(for: show?.artworkURL)
            }
            .store(in: &cancellables)
    }

    /// Latest values delivered by the `$state`/`$schedule` sink (post-change values).
    private var latestState: PlaybackState = .idle
    private var latestShow: KXSFShow?
    private let liveActivitySnapshots = LiveActivitySnapshotSource(
        isArtworkCached: { KXSFArtworkRepository.hasData(matching: $0) }
    )

    /// Builds the sequenced snapshot synchronously on the main actor (so sequence order is
    /// causal order) and delivers it; the manager drops anything older than it has applied.
    private func publishLiveActivity() {
        let snapshot = liveActivitySnapshots.snapshot(show: latestShow, isPlaying: latestState.isPlaying)
        Task { await KXSFLiveActivityManager.shared.synchronize(snapshot) }
    }
}
