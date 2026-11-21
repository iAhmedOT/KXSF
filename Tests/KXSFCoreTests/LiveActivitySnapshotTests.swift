import Combine
import Foundation
import Testing
@testable import KXSFCore

private let artA = URL(string: "https://kxsf.fm/art/a.jpg")!
private let artB = URL(string: "https://kxsf.fm/art/b.jpg")!

private func show(_ name: String, art: URL?, host: String? = nil) -> KXSFShow {
    KXSFShow(
        day: .monday,
        name: name,
        timeRange: "6:00 AM – 8:00 AM",
        detailURL: URL(string: "https://kxsf.fm/shows/\(name.lowercased())")!,
        artworkURL: art,
        hostName: host,
        isNowPlaying: true
    )
}

/// The pre-fix `KXSFLiveActivityManager` semantics: `synchronize` overwrote `desiredState`
/// with whatever arrived last, regardless of when the values were computed.
private actor LastArrivalWinsReceiver {
    private(set) var applied: LiveActivitySnapshot?
    func synchronize(_ snapshot: LiveActivitySnapshot) { applied = snapshot }
}

/// The fixed receiver semantics: same, but behind `LiveActivitySnapshotGate`.
private actor GatedReceiver {
    private var gate = LiveActivitySnapshotGate()
    private(set) var applied: LiveActivitySnapshot?
    private(set) var rejected: [UInt64] = []
    func synchronize(_ snapshot: LiveActivitySnapshot) {
        guard gate.accept(snapshot) else { rejected.append(snapshot.sequence); return }
        applied = snapshot
    }
}

@MainActor
private final class Cache {
    var revision: String?
    func isCached(_ r: String) -> Bool { revision == r }
}

// MARK: - Root-cause reproductions

@Suite("Live Activity snapshot ordering")
@MainActor
struct LiveActivitySnapshotOrderingTests {
    /// Interleaving reproduced deterministically (not via the scheduler):
    /// 1. A player/schedule sink emission while artwork A is still downloading builds a snapshot
    ///    with no artwork (cache miss) and hands it to an unstructured Task.
    /// 2. Before that Task reaches the Live Activity actor, the download finishes, A is stored and
    ///    `didStore` delivers a snapshot carrying revision A.
    /// 3. The older Task now arrives.
    @Test("Stale no-artwork update arriving late clears newer artwork under last-arrival semantics")
    func staleUpdateClearsArtworkWithoutGate() async {
        let cache = Cache()
        let source = LiveActivitySnapshotSource(isArtworkCached: cache.isCached)
        let current = show("Morning", art: artA, host: "Sam")

        let fromSink = source.snapshot(show: current, isPlaying: true)
        #expect(fromSink.artworkRevision == nil)
        cache.revision = artA.absoluteString // download stored
        let fromDidStore = source.snapshot(show: current, isPlaying: true)
        #expect(fromDidStore.artworkRevision == artA.absoluteString)

        let old = LastArrivalWinsReceiver()
        await old.synchronize(fromDidStore)
        await old.synchronize(fromSink) // late arrival
        // Reproduces the bug: the activity ends up with no artwork although A is cached.
        #expect(await old.applied?.artworkRevision == nil)

        let fixed = GatedReceiver()
        await fixed.synchronize(fromDidStore)
        await fixed.synchronize(fromSink)
        #expect(await fixed.applied?.artworkRevision == artA.absoluteString)
        #expect(await fixed.rejected == [fromSink.sequence])
    }

    @Test("In-order updates are all applied, including a newer show with no cached art")
    func newerUpdatesAlwaysWin() async {
        let cache = Cache()
        cache.revision = artA.absoluteString
        let source = LiveActivitySnapshotSource(isArtworkCached: cache.isCached)
        let receiver = GatedReceiver()

        await receiver.synchronize(source.snapshot(show: show("A", art: artA), isPlaying: true))
        #expect(await receiver.applied?.artworkRevision == artA.absoluteString)

        // Show changes to B; cache still holds A, so B must not borrow A's image.
        let b = source.snapshot(show: show("B", art: artB), isPlaying: true)
        await receiver.synchronize(b)
        #expect(await receiver.applied?.showTitle == "B")
        #expect(await receiver.applied?.artworkRevision == nil)

        // B's art downloads later (a retry after a failure behaves the same: just a newer snapshot).
        cache.revision = artB.absoluteString
        await receiver.synchronize(source.snapshot(show: show("B", art: artB), isPlaying: true))
        #expect(await receiver.applied?.artworkRevision == artB.absoluteString)
        #expect(await receiver.rejected.isEmpty)
    }

    @Test("A late paused snapshot cannot end a newer playing activity, and vice versa")
    func playbackStateOrdering() async {
        let source = LiveActivitySnapshotSource(isArtworkCached: { _ in false })
        let receiver = GatedReceiver()
        let paused = source.snapshot(show: nil, isPlaying: false)
        let playing = source.snapshot(show: nil, isPlaying: true)
        await receiver.synchronize(playing)
        await receiver.synchronize(paused)
        #expect(await receiver.applied?.isPlaying == true)
    }

    @Test("Gate rejects duplicates and older sequences only")
    func gate() {
        var gate = LiveActivitySnapshotGate()
        func s(_ n: UInt64) -> LiveActivitySnapshot {
            LiveActivitySnapshot(sequence: n, showTitle: "x", hostName: nil, timeRange: nil,
                                 artworkRevision: nil, isPlaying: true)
        }
        let results = [s(2), s(2), s(1), s(5)].map { gate.accept($0) }
        #expect(results == [true, false, false, true])
        #expect(gate.lastAcceptedSequence == 5)
    }
}

// MARK: - @Published willSet reproduction

@MainActor
private final class Player: ObservableObject {
    @Published var isPlaying = false
}

@Suite("Combine @Published emits before the property changes")
@MainActor
struct PublishedWillSetTests {
    /// The pre-fix coordinator's cache-hit path re-read `player.state.isPlaying` from inside the
    /// `$state` sink. This shows that read returns the *previous* value: on loading → playing it
    /// reported "not playing", queuing a second update that could end the activity just started.
    @Test("Reading the property inside its own sink yields the old value")
    func sinkReadsOldValue() {
        let player = Player()
        var emitted: [Bool] = []
        var reread: [Bool] = []
        let c = player.$isPlaying.dropFirst().sink { value in
            emitted.append(value)
            reread.append(player.isPlaying)
        }
        player.isPlaying = true
        #expect(emitted == [true])
        #expect(reread == [false]) // stale
        c.cancel()
    }
}

// MARK: - Snapshot content

@Suite("Live Activity snapshot content")
@MainActor
struct LiveActivitySnapshotContentTests {
    @Test("No show falls back to the station title with no invented host or artwork")
    func noShow() {
        let s = LiveActivitySnapshotSource(isArtworkCached: { _ in true }).snapshot(show: nil, isPlaying: true)
        #expect(s.showTitle == LiveActivitySnapshot.fallbackTitle)
        #expect(s.hostName == nil)
        #expect(s.artworkRevision == nil)
    }

    @Test("Blank host is omitted; a real host is kept")
    func hostNormalization() {
        let source = LiveActivitySnapshotSource(isArtworkCached: { _ in false })
        #expect(source.snapshot(show: show("A", art: nil, host: "  \n"), isPlaying: true).hostName == nil)
        #expect(source.snapshot(show: show("A", art: nil, host: " Sam "), isPlaying: true).hostName == "Sam")
    }

    @Test("Sequences increase strictly")
    func sequences() {
        let source = LiveActivitySnapshotSource(isArtworkCached: { _ in false })
        let a = source.snapshot(show: nil, isPlaying: true)
        let b = source.snapshot(show: nil, isPlaying: true)
        #expect(b.sequence > a.sequence)
    }

    @Test("Small-family artwork pixel budget follows the tile, not the 512 px cache")
    func sizing() {
        #expect(LiveActivityArtworkSizing.maximumPixelSide(pointSide: 44, displayScale: 2) == 88)
        #expect(LiveActivityArtworkSizing.maximumPixelSide(pointSide: 44, displayScale: 3) == 132)
        #expect(LiveActivityArtworkSizing.maximumPixelSide(pointSide: 44, displayScale: 0) == 44)
        #expect(LiveActivityArtworkSizing.maximumPixelSide(pointSide: 44, displayScale: 9) == 132)
        #expect(LiveActivityArtworkSizing.maximumPixelSide(pointSide: 44, displayScale: 3) < 512)
    }
}
