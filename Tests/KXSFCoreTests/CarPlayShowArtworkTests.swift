import Foundation
import Testing
@testable import KXSFCore

private func show(_ name: String, _ range: String, art: String?) -> KXSFShow {
    KXSFShow(
        day: .monday,
        name: name,
        timeRange: range,
        detailURL: URL(string: "https://kxsf.fm/shows/\(name.lowercased())/")!,
        artworkURL: art.flatMap { URL(string: $0) },
        hostName: nil,
        isNowPlaying: name == "Alpha"
    )
}

private func monday(_ hour: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: hour))!
}

private func presentation(_ shows: [KXSFShow], limit: Int = .max) -> CarPlayPresentation {
    CarPlayPresentation(
        state: .idle,
        schedule: KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: shows)]),
        isScheduleLoading: false,
        scheduleFailed: false,
        now: monday(10),
        upcomingLimit: limit
    )
}

private func url(_ s: String) -> URL { URL(string: "https://img.example/\(s).jpg")! }

struct CarPlayShowArtworkPresentationTests {
    @Test func eachShowKeepsItsOwnArtworkAndNilStaysNil() {
        // Deliberately out of chronological order in the source schedule.
        let p = presentation([
            show("Alpha", "10:00 am - 12:00 pm", art: "https://img.example/alpha.jpg"),
            show("Delta", "2:00 pm - 4:00 pm", art: "https://img.example/delta.jpg"),
            show("Bravo", "12:00 pm - 1:00 pm", art: nil),
            show("Charlie", "1:00 pm - 2:00 pm", art: "https://img.example/charlie.jpg"),
        ], limit: 3) // the window also wraps to next week's Alpha; the limit trims it
        #expect(p.upcoming.map(\.title) == ["Bravo", "Charlie", "Delta"])
        #expect(p.upcoming.map(\.artworkURL) == [nil, url("charlie"), url("delta")])
    }

    @Test func artworkSurvivesLimitAndLayoutCaps() {
        let p = presentation([
            show("Alpha", "10:00 am - 11:00 am", art: nil),
            show("Bravo", "11:00 am - 12:00 pm", art: "https://img.example/bravo.jpg"),
            show("Charlie", "12:00 pm - 1:00 pm", art: "https://img.example/charlie.jpg"),
            show("Delta", "1:00 pm - 2:00 pm", art: "https://img.example/delta.jpg"),
        ])
        // Station row + 2 upcoming rows only.
        let layout = CarPlayListenLayout(presentation: p, maximumItemCount: 3, maximumSectionCount: 2)
        #expect(layout.visibleArtworkURLs == [url("bravo"), url("charlie")])
        #expect(layout.isUpcomingTruncated)
    }

    @Test func currentShowArtworkIsFirstVisibleURLAndMatchesCurrentShow() {
        let p = presentation([
            show("Alpha", "10:00 am - 11:00 am", art: "https://img.example/alpha.jpg"),
            show("Bravo", "11:00 am - 12:00 pm", art: "https://img.example/bravo.jpg"),
        ], limit: 1)
        let layout = CarPlayListenLayout(presentation: p, maximumItemCount: 12, maximumSectionCount: 2)
        guard case let .station(station) = layout.sections[0].rows[0] else {
            Issue.record("missing station row"); return
        }
        #expect(station.title == "Alpha")
        #expect(station.artworkURL == url("alpha")) // the current show's own URL, not Bravo's
        #expect(layout.visibleArtworkURLs == [url("alpha"), url("bravo")])
    }

    @Test func currentShowWithoutOrWithBadArtworkUsesFallbackAndRequestsNothing() {
        for art in [nil, "http://img.example/a.jpg", "file:///tmp/a.jpg"] {
            let p = presentation([show("Alpha", "10:00 am - 11:00 am", art: art)], limit: 0)
            let layout = CarPlayListenLayout(presentation: p, maximumItemCount: 12, maximumSectionCount: 2)
            guard case let .station(station) = layout.sections[0].rows[0] else {
                Issue.record("missing station row"); return
            }
            #expect(station.artworkURL == nil, "\(art ?? "nil")")
            #expect(layout.visibleArtworkURLs.isEmpty)
        }
    }

    @Test func artworkFollowsCurrentShowAcrossTransition() {
        func current(_ flagged: String) -> CarPlayListenLayout {
            let shows = ["Alpha", "Bravo"].map { name in
                KXSFShow(
                    day: .monday, name: name, timeRange: "10:00 am - 11:00 am",
                    detailURL: URL(string: "https://kxsf.fm/shows/\(name)/")!,
                    artworkURL: url(name.lowercased()), hostName: nil, isNowPlaying: name == flagged
                )
            }
            let p = CarPlayPresentation(
                state: .idle,
                schedule: KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: shows)]),
                isScheduleLoading: false, scheduleFailed: false, now: monday(10), upcomingLimit: 0
            )
            return CarPlayListenLayout(presentation: p, maximumItemCount: 12, maximumSectionCount: 2)
        }
        #expect(current("Alpha").visibleArtworkURLs == [url("alpha")])
        #expect(current("Bravo").visibleArtworkURLs == [url("bravo")])
    }

    @Test func duplicateURLsAreRequestedOnceButBothRowsKeepIt() {
        let shared = "https://img.example/shared.jpg"
        let p = presentation([
            show("Alpha", "10:00 am - 11:00 am", art: nil),
            show("Bravo", "11:00 am - 12:00 pm", art: shared),
            show("Charlie", "12:00 pm - 1:00 pm", art: shared),
        ], limit: 2)
        #expect(p.upcoming.compactMap(\.artworkURL).count == 2)
        let layout = CarPlayListenLayout(presentation: p, maximumItemCount: 12, maximumSectionCount: 2)
        #expect(layout.visibleArtworkURLs == [url("shared")])
    }

    @Test func nonHTTPSAndMalformedURLsAreTreatedAsNoArtwork() {
        for bad in ["http://img.example/a.jpg", "file:///etc/passwd", "https://user:pw@img.example/a.jpg", "/relative.jpg", "https:///x.jpg"] {
            let line = CarPlayPresentation.ShowLine(title: "t", detail: "d", artworkURL: URL(string: bad))
            #expect(line.artworkURL == nil, "\(bad)")
        }
        #expect(CarPlayPresentation.ShowLine(title: "t", detail: "d").artworkURL == nil)
    }

    @Test func placeholderRowsCarryNoArtwork() {
        let layout = CarPlayListenLayout(presentation: presentation([]), maximumItemCount: 12, maximumSectionCount: 2)
        #expect(layout.visibleArtworkURLs.isEmpty)
    }
}

/// Gate the test fetches can park on, so completion order is controlled.
private actor Gates {
    private var continuations: [URL: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var started: [URL] = []
    func wait(_ url: URL) async {
        started.append(url)
        await withCheckedContinuation { continuations[url, default: []].append($0) }
    }
    /// Resumes every parked fetch for `url` (a cancelled and a re-requested one may both wait).
    func open(_ url: URL) { continuations.removeValue(forKey: url)?.forEach { $0.resume() } }
    func startedCount() -> Int { started.count }
}

@MainActor
private final class Recorder {
    var loaded: [URL] = []
}

@MainActor
struct CarPlayShowArtworkLoaderTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func loadsOnceCachesAndNotifiesOnce() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return u.lastPathComponent },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("a")])
        await settle()
        await gates.open(url("a"))
        await loader.waitForIdle()
        #expect(loader.image(for: url("a")) == "a.jpg")
        #expect(recorder.loaded == [url("a")])

        loader.update(wanted: [url("a")]) // cached: no new fetch
        await loader.waitForIdle()
        #expect(await gates.startedCount() == 1)
        #expect(recorder.loaded.count == 1)
    }

    @Test func concurrencyIsBounded() async {
        let gates = Gates()
        let loader = CarPlayShowArtworkLoader<String>(
            maxConcurrent: 2,
            fetch: { u in await gates.wait(u); return "x" },
            onImageLoaded: { _, _ in }
        )
        loader.update(wanted: [url("a"), url("b"), url("c"), url("d")])
        await settle()
        #expect(loader.inFlightCount == 2)
        #expect(await gates.startedCount() == 2)
        await gates.open(url("a"))
        await settle()
        #expect(loader.inFlightCount == 2) // c took the freed slot
        #expect(await gates.startedCount() == 3)
        for name in ["b", "c", "d"] { await gates.open(url(name)); await settle() }
        await loader.waitForIdle()
        #expect(loader.inFlightCount == 0)
    }

    @Test func staleCompletionAfterScheduleChangeIsIgnored() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return "img" },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("old")])
        await settle()
        loader.update(wanted: [url("new")]) // schedule changed; "old" no longer visible
        await settle()
        await gates.open(url("old")) // late completion
        await settle()
        #expect(loader.image(for: url("old")) == nil)
        #expect(recorder.loaded.isEmpty)
        await gates.open(url("new"))
        await loader.waitForIdle()
        #expect(recorder.loaded == [url("new")])
    }

    @Test func lateDownloadForPreviousCurrentShowNeverPairsWithNewCurrentShow() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return u.lastPathComponent },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("alpha")]) // Alpha on air
        await settle()
        loader.update(wanted: [url("bravo")]) // transition to Bravo before Alpha's image lands
        await settle()
        await gates.open(url("alpha")) // late completion
        await settle()
        #expect(loader.image(for: url("alpha")) == nil)
        #expect(recorder.loaded.isEmpty) // owner never told to patch any row with Alpha's image
        await gates.open(url("bravo"))
        await loader.waitForIdle()
        #expect(recorder.loaded == [url("bravo")])
        #expect(loader.image(for: url("bravo")) == "bravo.jpg")
    }

    @Test func returningToACancelledURLRefetchesAndIgnoresTheOldCompletion() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return "img" },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("a")])
        await settle()
        loader.update(wanted: [url("b")]) // cancels a
        loader.update(wanted: [url("a")]) // a is wanted again: new request, new token
        await settle()
        #expect(await gates.startedCount() >= 2)
        await gates.open(url("a"))
        await settle()
        await gates.open(url("b"))
        await loader.waitForIdle()
        // a was delivered exactly once; b was no longer wanted when it finished.
        #expect(recorder.loaded.filter { $0 == url("a") }.count == 1)
        #expect(!recorder.loaded.contains(url("b")))
    }

    @Test func currentAndUpcomingSharingAURLShareOneDownload() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return "img" },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        // Current show and a recurring upcoming show with the same artwork.
        loader.update(wanted: [url("shared"), url("shared"), url("other")])
        await settle()
        #expect(await gates.startedCount() == 2)
        await gates.open(url("shared"))
        await gates.open(url("other"))
        await loader.waitForIdle()
        #expect(recorder.loaded.filter { $0 == url("shared") }.count == 1)
    }

    @Test func resetOnDisconnectDropsEverythingAndIgnoresLateCompletion() async {
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return "img" },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("a")])
        await settle()
        loader.reset()
        #expect(loader.inFlightCount == 0)
        await gates.open(url("a"))
        await settle()
        #expect(recorder.loaded.isEmpty)
        #expect(loader.image(for: url("a")) == nil)
    }

    @Test func failureFallsBackAndIsNotRetriedInALoop() async {
        struct Boom: Error {}
        let gates = Gates()
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); throw Boom() },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("bad")])
        await settle()
        await gates.open(url("bad"))
        await loader.waitForIdle()
        #expect(loader.image(for: url("bad")) == nil)
        loader.update(wanted: [url("bad")])
        loader.update(wanted: [url("bad")])
        await settle()
        #expect(await gates.startedCount() == 1)
        #expect(recorder.loaded.isEmpty)
    }

    @Test func undecodableResultCountsAsFailure() async {
        let recorder = Recorder()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { _ in nil },
            onImageLoaded: { u, _ in recorder.loaded.append(u) }
        )
        loader.update(wanted: [url("a")])
        await loader.waitForIdle()
        #expect(loader.image(for: url("a")) == nil)
        #expect(recorder.loaded.isEmpty)
    }

    @Test func unverifiedURLsNeverTriggerNetwork() async {
        let gates = Gates()
        let loader = CarPlayShowArtworkLoader<String>(
            fetch: { u in await gates.wait(u); return "x" },
            onImageLoaded: { _, _ in }
        )
        loader.update(wanted: [URL(string: "http://img.example/a.jpg")!, URL(string: "file:///tmp/a.jpg")!])
        await settle()
        #expect(loader.inFlightCount == 0)
        #expect(await gates.startedCount() == 0)
    }

    @Test func cacheIsBoundedButKeepsWantedImages() async {
        let loader = CarPlayShowArtworkLoader<String>(
            maxConcurrent: 1,
            maxCachedImages: 2,
            fetch: { u in u.lastPathComponent },
            onImageLoaded: { _, _ in }
        )
        for name in ["a", "b", "c"] {
            loader.update(wanted: [url(name)])
            await loader.waitForIdle()
        }
        #expect(loader.image(for: url("a")) == nil)
        #expect(loader.image(for: url("b")) != nil)
        #expect(loader.image(for: url("c")) != nil)
    }
}
