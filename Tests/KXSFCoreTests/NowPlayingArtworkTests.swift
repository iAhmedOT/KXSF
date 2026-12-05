import Foundation
import Testing
@testable import KXSFCore

private func show(_ name: String, art: String?, flagged: Bool = true) -> KXSFShow {
    KXSFShow(
        day: .monday, name: name, timeRange: "10:00 am - 12:00 pm",
        detailURL: URL(string: "https://kxsf.fm/shows/\(name)/")!,
        artworkURL: art.flatMap(URL.init(string:)), hostName: nil, isNowPlaying: flagged
    )
}

private func schedule(_ shows: KXSFShow...) -> KXSFSchedule {
    KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: shows)])
}

/// Monday 2026-11-16 11:00 station time, inside the fixtures' 10:00 am - 12:00 pm window.
private let fixedNow: Date = {
    var calendar = KXSFStationClock.calendar
    calendar.timeZone = KXSFStationClock.calendar.timeZone
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 11))!
}()

// Test-clock overloads: same calls as before, pinned to the fixtures' Monday 11:00.
extension NowPlayingArtworkResolver {
    fileprivate func choice(state: PlaybackState, schedule: KXSFSchedule) -> NowPlayingArtworkChoice<Artwork> {
        choice(state: state, schedule: schedule, now: fixedNow)
    }
    fileprivate func isRelevant(loadedRevision: String, state: PlaybackState, schedule: KXSFSchedule) -> Bool {
        isRelevant(loadedRevision: loadedRevision, state: state, schedule: schedule, now: fixedNow)
    }
    fileprivate static func expectedRevision(schedule: KXSFSchedule) -> String? {
        expectedRevision(schedule: schedule, now: fixedNow)
    }
}

extension CarPlayNowPlayingMetadata {
    fileprivate init(state: PlaybackState, schedule: KXSFSchedule) {
        self.init(state: state, schedule: schedule, now: fixedNow)
    }
}

private let artA = "https://kxsf.fm/a.jpg"
private let artB = "https://kxsf.fm/b.jpg"

/// "Artwork" is just the decoded string so tests can see which bytes were used.
@MainActor
private final class Cache {
    var store: [String: Data] = [:]
    var decodes = 0
    func resolver() -> NowPlayingArtworkResolver<String> {
        NowPlayingArtworkResolver<String>(
            loadData: { [self] in store[$0] },
            makeArtwork: { [self] data in
                decodes += 1
                let text = String(decoding: data, as: UTF8.self)
                return text == "INVALID" ? nil : text
            }
        )
    }
}

@MainActor
struct NowPlayingArtworkTests {
    @Test func idleAdvertisesNoArtwork() {
        let cache = Cache(); cache.store[artA] = Data("A".utf8)
        let resolver = cache.resolver()
        #expect(resolver.choice(state: .idle, schedule: schedule(show("A", art: artA))) == .none)
    }

    @Test func usesCachedArtworkForCurrentShowRevision() {
        let cache = Cache(); cache.store[artA] = Data("A".utf8)
        let resolver = cache.resolver()
        for state in [PlaybackState.loading, .playing, .failed(.streamUnavailable)] {
            #expect(resolver.choice(state: state, schedule: schedule(show("A", art: artA)))
                == .show(revision: artA, artwork: "A"))
        }
    }

    @Test func fallsBackWhileMissingOrNoShowOrNoArtworkURL() {
        let cache = Cache()
        let resolver = cache.resolver()
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA))) == .fallback)
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: nil))) == .fallback)
        #expect(resolver.choice(state: .playing, schedule: KXSFSchedule(sections: [])) == .fallback)
        // Unflagged show: no current show is claimed, so its artwork is never used.
        cache.store[artA] = Data("A".utf8)
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA, flagged: false))) == .fallback)
    }

    @Test func invalidOrEmptyCachedDataFallsBack() {
        let cache = Cache()
        let resolver = cache.resolver()
        cache.store[artA] = Data("INVALID".utf8)
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA))) == .fallback)
        cache.store[artA] = Data()
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA))) == .fallback)
    }

    @Test func changedRevisionNeverReusesPreviousShowArtwork() {
        let cache = Cache()
        cache.store[artA] = Data("A".utf8)
        let resolver = cache.resolver()
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA)))
            == .show(revision: artA, artwork: "A"))
        // Next show's art not cached yet: fallback, not A's picture.
        #expect(resolver.choice(state: .playing, schedule: schedule(show("B", art: artB))) == .fallback)
        cache.store = [artB: Data("B".utf8)]
        #expect(resolver.choice(state: .playing, schedule: schedule(show("B", art: artB)))
            == .show(revision: artB, artwork: "B"))
        // Back to A after the single-entry cache was replaced by B: A is gone, so fallback.
        #expect(resolver.choice(state: .playing, schedule: schedule(show("A", art: artA))) == .fallback)
    }

    @Test func sameRevisionIsDecodedOnceUntilBytesChange() {
        let cache = Cache(); cache.store[artA] = Data("A1".utf8)
        let resolver = cache.resolver()
        let current = schedule(show("A", art: artA))
        _ = resolver.choice(state: .playing, schedule: current)
        _ = resolver.choice(state: .loading, schedule: current)
        #expect(cache.decodes == 1)
        cache.store[artA] = Data("A2".utf8)
        #expect(resolver.choice(state: .playing, schedule: current) == .show(revision: artA, artwork: "A2"))
        #expect(cache.decodes == 2)
    }

    @Test func lateCompletionForPriorShowIsIrrelevant() {
        let resolver = Cache().resolver()
        let nowB = schedule(show("B", art: artB))
        #expect(!resolver.isRelevant(loadedRevision: artA, state: .playing, schedule: nowB))
        #expect(resolver.isRelevant(loadedRevision: artB, state: .playing, schedule: nowB))
    }

    @Test func lateCompletionAfterIdleOrWithoutShowIsIrrelevant() {
        let resolver = Cache().resolver()
        #expect(!resolver.isRelevant(loadedRevision: artA, state: .idle, schedule: schedule(show("A", art: artA))))
        #expect(!resolver.isRelevant(loadedRevision: artA, state: .playing, schedule: KXSFSchedule(sections: [])))
        #expect(!resolver.isRelevant(loadedRevision: artA, state: .playing, schedule: schedule(show("A", art: nil))))
    }

    @Test func loadCompletionUpgradesFallbackToShowArtworkAndFailureKeepsFallback() {
        let cache = Cache()
        let resolver = cache.resolver()
        let current = schedule(show("A", art: artA))
        #expect(resolver.choice(state: .playing, schedule: current) == .fallback)
        // Failure: nothing stored, so it stays on the fallback.
        #expect(resolver.choice(state: .playing, schedule: current) == .fallback)
        // Success: relevant, and the re-resolve now returns the show artwork.
        cache.store[artA] = Data("A".utf8)
        #expect(resolver.isRelevant(loadedRevision: artA, state: .playing, schedule: current))
        #expect(resolver.choice(state: .playing, schedule: current) == .show(revision: artA, artwork: "A"))
    }

    @Test func metadataAndArtworkComeFromTheSameCurrentShow() {
        let cache = Cache(); cache.store[artA] = Data("A".utf8)
        let resolver = cache.resolver()
        let current = schedule(show("A", art: artA))
        let metadata = CarPlayNowPlayingMetadata(state: .playing, schedule: current)
        #expect(metadata.title == "A")
        #expect(NowPlayingArtworkResolver<String>.expectedRevision(schedule: current) == artA)
        #expect(resolver.choice(state: .playing, schedule: current) == .show(revision: artA, artwork: "A"))
        let none = KXSFSchedule(sections: [])
        #expect(CarPlayNowPlayingMetadata(state: .playing, schedule: none).title == "KXSF Live")
        #expect(NowPlayingArtworkResolver<String>.expectedRevision(schedule: none) == nil)
    }
}
