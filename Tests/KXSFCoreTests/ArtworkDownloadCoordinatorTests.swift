import Foundation
import Testing
@testable import KXSFCore

private let urlA = URL(string: "https://kxsf.fm/art/a.jpg")!
private let urlB = URL(string: "https://kxsf.fm/art/b.jpg")!
private let bytesA = Data("image-a".utf8)
private let bytesB = Data("image-b".utf8)

/// Holds each fetch open until the test completes it, so ordering is fully controlled.
private actor FetchControl {
    private var pending: [URL: CheckedContinuation<Data, Error>] = [:]
    private(set) var requested: [URL] = []

    func fetch(_ url: URL) async throws -> Data {
        requested.append(url)
        return try await withCheckedThrowingContinuation { pending[url] = $0 }
    }

    func complete(_ url: URL, with data: Data) async {
        while pending[url] == nil { await Task.yield() }
        pending.removeValue(forKey: url)?.resume(returning: data)
    }

    func fail(_ url: URL) async {
        while pending[url] == nil { await Task.yield() }
        pending.removeValue(forKey: url)?.resume(throwing: URLError(.badServerResponse))
    }
}

@MainActor
private final class Harness {
    let control = FetchControl()
    /// The schedule's current show artwork URL.
    var current: URL?
    /// Single-entry cache like KXSFArtworkFileCache: storing replaces whatever was there.
    var cache: (revision: String, data: Data)?
    var stores: [String] = []
    var didStoreRevisions: [String] = []
    var coordinator: ArtworkDownloadCoordinator!

    init(current: URL?) {
        self.current = current
        let control = control
        coordinator = ArtworkDownloadCoordinator(
            currentArtworkURL: { [unowned self] in self.current },
            isCached: { [unowned self] in self.cache?.revision == $0 },
            fetch: { try await control.fetch($0) },
            store: { [unowned self] data, revision in
                self.stores.append(revision)
                self.cache = (revision, data)
            },
            didStore: { [unowned self] in self.didStoreRevisions.append($0) }
        )
    }

    func settle() async {
        for _ in 0..<100 { await Task.yield() }
    }
}

@MainActor
struct ArtworkDownloadCoordinatorTests {
    @Test func staleDownloadCannotOverwriteNewerShowsCache() async {
        let h = Harness(current: urlA)
        #expect(h.coordinator.prepare(for: urlA) == .started)
        h.current = urlB
        #expect(h.coordinator.prepare(for: urlB) == .started)

        // The old show's download finishes after the schedule moved on.
        await h.control.complete(urlA, with: bytesA)
        await h.settle()
        #expect(h.stores.isEmpty)
        #expect(h.cache == nil)

        await h.control.complete(urlB, with: bytesB)
        await h.coordinator.waitForIdle()
        #expect(h.stores == [urlB.absoluteString])
        #expect(h.cache?.data == bytesB)
        #expect(h.didStoreRevisions == [urlB.absoluteString])
    }

    @Test func downloadIsDroppedWhenScheduleChangedEvenBeforeNewPrepare() async {
        let h = Harness(current: urlA)
        h.coordinator.prepare(for: urlA)
        // Schedule already shows B; the coordinator has not been told yet.
        h.current = urlB
        await h.control.complete(urlA, with: bytesA)
        await h.coordinator.waitForIdle()
        #expect(h.stores.isEmpty)
        #expect(h.didStoreRevisions.isEmpty)
        // A failed/irrelevant attempt does not wedge a later retry.
        h.current = urlA
        #expect(h.coordinator.prepare(for: urlA) == .started)
    }

    @Test func noArtworkCancelsInFlightDownloadAndNothingIsStored() async {
        let h = Harness(current: urlA)
        h.coordinator.prepare(for: urlA)
        h.current = nil
        #expect(h.coordinator.prepare(for: nil) == .noArtwork)
        await h.control.complete(urlA, with: bytesA)
        await h.settle()
        #expect(h.stores.isEmpty)
        #expect(h.cache == nil)

        h.current = urlA
        #expect(h.coordinator.prepare(for: urlA) == .started)
    }

    @Test func sameRevisionIsRequestedOnceAndStoredOnce() async {
        let h = Harness(current: urlA)
        #expect(h.coordinator.prepare(for: urlA) == .started)
        #expect(h.coordinator.prepare(for: urlA) == .alreadyRequested)
        await h.control.complete(urlA, with: bytesA)
        await h.coordinator.waitForIdle()
        #expect(await h.control.requested == [urlA])
        #expect(h.stores == [urlA.absoluteString])
        #expect(h.didStoreRevisions == [urlA.absoluteString])
        // Now cached: no new download.
        #expect(h.coordinator.prepare(for: urlA) == .cached)
        #expect(await h.control.requested == [urlA])
    }

    @Test func cacheHitCancelsStaleInFlightDownloadForAnotherShow() async {
        let h = Harness(current: urlB)
        h.coordinator.prepare(for: urlB)
        // A is current again and already cached; B's late bytes must not replace it.
        h.current = urlA
        h.cache = (urlA.absoluteString, bytesA)
        #expect(h.coordinator.prepare(for: urlA) == .cached)
        await h.control.complete(urlB, with: bytesB)
        await h.settle()
        #expect(h.stores.isEmpty)
        #expect(h.cache?.data == bytesA)
    }

    @Test func staleCompletionDoesNotDisturbNewerRequestState() async {
        let h = Harness(current: urlA)
        h.coordinator.prepare(for: urlA)
        h.current = urlB
        h.coordinator.prepare(for: urlB)
        await h.control.complete(urlA, with: bytesA)
        await h.settle()
        // B is still in flight: it must not be restarted or forgotten by A's late finish.
        #expect(h.coordinator.prepare(for: urlB) == .alreadyRequested)
        #expect(await h.control.requested == [urlA, urlB])
        await h.control.complete(urlB, with: bytesB)
        await h.coordinator.waitForIdle()
        #expect(h.stores == [urlB.absoluteString])
    }

    @Test func failedDownloadAllowsRetryAndStoresNothing() async {
        let h = Harness(current: urlA)
        h.coordinator.prepare(for: urlA)
        await h.control.fail(urlA)
        await h.coordinator.waitForIdle()
        #expect(h.stores.isEmpty)
        #expect(h.coordinator.prepare(for: urlA) == .started)
    }

    @Test func emptyBytesAreNeverStored() async {
        let h = Harness(current: urlA)
        h.coordinator.prepare(for: urlA)
        await h.control.complete(urlA, with: Data())
        await h.coordinator.waitForIdle()
        #expect(h.stores.isEmpty)
    }
}

// MARK: - Current-run metadata and no mismatched image

private func show(_ name: String, art: URL?, flagged: Bool) -> KXSFShow {
    KXSFShow(
        day: .monday, name: name, timeRange: "10:00 am - 12:00 pm",
        detailURL: URL(string: "https://kxsf.fm/shows/\(name.lowercased())/")!,
        artworkURL: art, hostName: nil, isNowPlaying: flagged
    )
}

private func schedule(_ shows: [KXSFShow]) -> KXSFSchedule {
    KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: shows)])
}

/// Monday 2026-11-16 11:00 station time, inside the fixtures' 10:00 am - 12:00 pm window.
private let fixedNow = KXSFStationClock.calendar.date(
    from: DateComponents(year: 2026, month: 11, day: 16, hour: 11))!

extension NowPlayingArtworkResolver {
    fileprivate func choice(state: PlaybackState, schedule: KXSFSchedule) -> NowPlayingArtworkChoice<Artwork> {
        choice(state: state, schedule: schedule, now: fixedNow)
    }
    fileprivate func isRelevant(loadedRevision: String, state: PlaybackState, schedule: KXSFSchedule) -> Bool {
        isRelevant(loadedRevision: loadedRevision, state: state, schedule: schedule, now: fixedNow)
    }
}

@MainActor
struct ArtworkCurrentShowIntegrationTests {
    @Test func staleArtworkNeverAppearsForADifferentTitleAndCurrentRunUpdates() async {
        let showA = show("Alpha", art: urlA, flagged: true)
        let showB = show("Bravo", art: urlB, flagged: false)
        let showBLive = show("Bravo", art: urlB, flagged: true)
        let showAOff = show("Alpha", art: urlA, flagged: false)
        var sched = schedule([showA, showB])

        let h = Harness(current: sched.currentShow?.artworkURL)
        let resolver = NowPlayingArtworkResolver<String>(
            loadData: { [unowned h] in h.cache?.revision == $0 ? h.cache?.data : nil },
            makeArtwork: { String(decoding: $0, as: UTF8.self) }
        )

        h.coordinator.prepare(for: sched.currentShow?.artworkURL)
        // Schedule rolls over to Bravo while Alpha's art is still downloading.
        sched = schedule([showAOff, showBLive])
        h.current = sched.currentShow?.artworkURL
        h.coordinator.prepare(for: h.current)

        await h.control.complete(urlA, with: bytesA)
        await h.settle()
        // Title is Bravo; Alpha's image is not in the cache, so the logo fallback is used.
        #expect(sched.currentShow?.name == "Bravo")
        #expect(resolver.choice(state: .playing, schedule: sched) == .fallback)
        #expect(!resolver.isRelevant(loadedRevision: urlA.absoluteString, state: .playing, schedule: sched))

        await h.control.complete(urlB, with: bytesB)
        await h.coordinator.waitForIdle()
        #expect(h.didStoreRevisions == [urlB.absoluteString])
        #expect(resolver.isRelevant(loadedRevision: urlB.absoluteString, state: .playing, schedule: sched))
        #expect(resolver.choice(state: .playing, schedule: sched) == .show(revision: urlB.absoluteString, artwork: "image-b"))
        // Idle never advertises artwork, whatever is cached.
        #expect(resolver.choice(state: .idle, schedule: sched) == .none)
    }
}
