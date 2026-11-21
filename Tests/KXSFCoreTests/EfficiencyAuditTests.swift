import Foundation
import Testing
@testable import KXSFCore

/// Synchronous so it can be used from async closures (Thread.isMainThread is unavailable there).
private func currentThreadIsMain() -> Bool { Thread.isMainThread }

// MARK: - B1 Live Activity update decision

struct LiveActivityUpdatePolicyTests {
    private struct State: Equatable { var title: String; var artwork: String? }

    @Test func identicalContentOnAnActiveActivityIsSkipped() {
        let s = State(title: "Show", artwork: "a")
        #expect(LiveActivityUpdatePolicy.decision(current: s, isActive: true, desired: s) == .skip)
    }

    @Test func changedArtworkOrTitleStillUpdates() {
        let current = State(title: "Show", artwork: nil)
        #expect(LiveActivityUpdatePolicy.decision(current: current, isActive: true, desired: State(title: "Show", artwork: "a")) == .update)
        #expect(LiveActivityUpdatePolicy.decision(current: current, isActive: true, desired: State(title: "Next", artwork: nil)) == .update)
    }

    @Test func nonActiveActivityIsNeverSkippedEvenWhenContentMatches() {
        let s = State(title: "Show", artwork: "a")
        #expect(LiveActivityUpdatePolicy.decision(current: s, isActive: false, desired: s) == .update)
    }
}

// MARK: - B3 cheap artwork presence check

struct ArtworkCachePresenceTests {
    private func makeCache() -> (KXSFArtworkFileCache, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (KXSFArtworkFileCache(directoryURL: directory), directory)
    }

    @Test func presenceAgreesWithRealReadsAcrossStoreReplaceAndExternalChange() throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(!cache.hasData(matching: "a"))

        try cache.store(Data([1, 2, 3]), revision: "a")
        #expect(cache.hasData(matching: "a") == (cache.data(matching: "a") != nil))
        #expect(cache.hasData(matching: "a"))
        #expect(!cache.hasData(matching: "b"))
        #expect(!cache.hasData(matching: nil))

        // Another process (widget/app) replaces the single entry: no stale answer.
        try cache.store(Data([9]), revision: "b")
        #expect(!cache.hasData(matching: "a"))
        #expect(cache.hasData(matching: "b"))

        // Another process deletes the bytes: revision file alone must not read as cached.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("current-show-artwork.data"))
        #expect(cache.data(matching: "b") == nil)
        #expect(!cache.hasData(matching: "b"))

        // Truncated/empty bytes are not data either.
        try Data().write(to: directory.appendingPathComponent("current-show-artwork.data"))
        #expect(!cache.hasData(matching: "b"))
    }

    private var artworkFile: String { "current-show-artwork.data" }

    /// A minimal but structurally complete JPEG: SOI ... EOI.
    private var completeJPEG: Data { Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x01, 0x02, 0xFF, 0xD9]) }

    @Test func unreadableArtworkFileIsNotReportedAsCached() throws {
        let (cache, directory) = makeCache()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: directory.appendingPathComponent(artworkFile).path)
            try? FileManager.default.removeItem(at: directory)
        }
        try cache.store(completeJPEG, revision: "a")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.appendingPathComponent(artworkFile).path)
        // The real read fails, so presence must agree and a re-fetch is allowed.
        #expect(cache.data(matching: "a") == nil)
        #expect(!cache.hasData(matching: "a"))
        #expect(!cache.hasData(matching: "a", requiringCompleteJPEG: true))
    }

    @Test func artworkPathThatIsADirectoryIsNotCached() throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try cache.store(completeJPEG, revision: "a")
        let path = directory.appendingPathComponent(artworkFile)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(!cache.hasData(matching: "a"))
        #expect(!cache.hasData(matching: "a", requiringCompleteJPEG: true))
    }

    @Test func truncatedOrNonJPEGBytesFailTheJPEGCheckButNotTheGenericOne() throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try cache.store(completeJPEG, revision: "a")
        #expect(cache.hasData(matching: "a", requiringCompleteJPEG: true))

        // Truncated mid-stream (no EOI), garbage, and a single byte: all would be fetched again.
        for bad in [Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]), Data([1, 2, 3, 4]), Data([0xFF]), Data([0xFF, 0xD8])] {
            try bad.write(to: directory.appendingPathComponent(artworkFile))
            #expect(!cache.hasData(matching: "a", requiringCompleteJPEG: true))
        }
        // Generic presence keeps the old contract for non-JPEG callers.
        try Data([1, 2, 3, 4]).write(to: directory.appendingPathComponent(artworkFile))
        #expect(cache.hasData(matching: "a"))
    }

    @Test func corruptCachedArtworkRecoversWhenReplacedWithFreshBytes() throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try cache.store(completeJPEG, revision: "a")
        try Data([0xFF, 0xD8, 0x00]).write(to: directory.appendingPathComponent(artworkFile))
        #expect(!cache.hasData(matching: "a", requiringCompleteJPEG: true))   // would trigger a fetch
        try cache.store(completeJPEG, revision: "a")                          // the re-fetch's store
        #expect(cache.hasData(matching: "a", requiringCompleteJPEG: true))
        #expect(cache.data(matching: "a") == completeJPEG)
    }

    @Test func nonUTF8OrMismatchedRevisionFileIsNotCached() throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try cache.store(completeJPEG, revision: "a")
        try Data([0xFF, 0xFE]).write(to: directory.appendingPathComponent("current-show-artwork.revision"))
        #expect(!cache.hasData(matching: "a"))
        #expect(!cache.hasData(matching: "a", requiringCompleteJPEG: true))
    }
}

// MARK: - B5 host lookup cache

struct HostLookupCacheTests {
    private let url = URL(string: "https://kxsf.fm/shows/x/")!
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func confirmedNoHostIsNotRequeriedWithinTTLThenRecovers() {
        var cache = KXSFShowHostLookupCache(missingHostTTL: 3600)
        #expect(cache.needsLookup(url, now: t0))
        cache.record(.noHost, for: url, now: t0)
        #expect(!cache.needsLookup(url, now: t0.addingTimeInterval(3599)))
        #expect(cache.needsLookup(url, now: t0.addingTimeInterval(3600)))
    }

    @Test func transientFailureIsNeverCached() {
        var cache = KXSFShowHostLookupCache(missingHostTTL: 3600)
        cache.record(.failed, for: url, now: t0)
        #expect(cache.needsLookup(url, now: t0))
        #expect(cache.hosts.isEmpty)
    }

    @Test func foundHostIsKeptAndReplacesEarlierMissing() {
        var cache = KXSFShowHostLookupCache(missingHostTTL: 3600)
        cache.record(.noHost, for: url, now: t0)
        cache.record(.host("Ann"), for: url, now: t0.addingTimeInterval(10))
        #expect(cache.hosts[url] == "Ann")
        #expect(!cache.needsLookup(url, now: t0.addingTimeInterval(100_000)))
    }

    @Test func failureAfterNoHostDoesNotExtendOrClearTheMissingEntry() {
        var cache = KXSFShowHostLookupCache(missingHostTTL: 3600)
        cache.record(.noHost, for: url, now: t0)
        cache.record(.failed, for: url, now: t0.addingTimeInterval(10))
        #expect(!cache.needsLookup(url, now: t0.addingTimeInterval(20)))
        #expect(cache.needsLookup(url, now: t0.addingTimeInterval(3600)))
    }

    @Test func pruningDropsShowsThatLeftTheSchedule() {
        var cache = KXSFShowHostLookupCache(missingHostTTL: 3600)
        let other = URL(string: "https://kxsf.fm/shows/y/")!
        cache.record(.noHost, for: url, now: t0)
        cache.record(.noHost, for: other, now: t0)
        cache.prune(keeping: [other])
        #expect(cache.needsLookup(url, now: t0))
        #expect(!cache.needsLookup(other, now: t0))
    }
}

// MARK: - B2 CarPlay render scheduling

@MainActor
struct CarPlayRenderSchedulerTests {
    private nonisolated func layout(_ title: String, _ artwork: URL? = nil) -> CarPlayListenLayout {
        let show = KXSFShow(
            day: .monday, name: title, timeRange: "10:00 am - 12:00 pm",
            detailURL: URL(string: "https://kxsf.fm/shows/x/")!, artworkURL: artwork,
            hostName: nil, isNowPlaying: true
        )
        let schedule = KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: [show])])
        return CarPlayListenLayout(
            presentation: CarPlayPresentation(
                state: .idle, schedule: schedule, isScheduleLoading: false,
                scheduleFailed: false, now: Date(timeIntervalSince1970: 1_794_848_400)
            ),
            maximumItemCount: 12, maximumSectionCount: 2
        )
    }

    private final class Box { var title = "A"; var artwork: URL?; var applied: [CarPlayListenLayout] = [] }

    private func make(_ box: Box) -> CarPlayRenderScheduler {
        CarPlayRenderScheduler(
            makeLayout: { layout(box.title, box.artwork) },
            apply: { box.applied.append($0) }
        )
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test func burstOfRequestsCoalescesToOneRenderOfTheLatestState() async {
        let box = Box(); let s = make(box)
        s.requestRender(); box.title = "B"; s.requestRender(); box.title = "C"; s.requestRender()
        await settle()
        #expect(box.applied.count == 1)
        #expect(box.applied.first == layout("C"))
    }

    @Test func unchangedLayoutIsNotReapplied() async {
        let box = Box(); let s = make(box)
        s.requestRender(); await settle()
        s.requestRender(); await settle()
        #expect(box.applied.count == 1)
    }

    @Test func genuineChangesIncludingArtworkAndRepeatedBackToOldValuesStillApply() async {
        let box = Box(); let s = make(box)
        s.requestRender(); await settle()
        box.title = "B"; s.requestRender(); await settle()
        box.artwork = URL(string: "https://kxsf.fm/a.jpg"); s.requestRender(); await settle()
        box.title = "A"; box.artwork = nil; s.requestRender(); await settle()
        #expect(box.applied.count == 4)
    }

    @Test func renderNowAppliesSynchronouslyAndSupersedesPendingRequest() async {
        let box = Box(); let s = make(box)
        s.requestRender()
        s.renderNow()
        #expect(box.applied.count == 1)
        await settle()
        #expect(box.applied.count == 1)
    }

    @Test func stoppedSchedulerNeverRendersPendingOrFutureRequests() async {
        let box = Box(); let s = make(box)
        s.requestRender()
        s.stop()
        s.requestRender(); s.renderNow()
        await settle()
        #expect(box.applied.isEmpty)
    }
}

// MARK: - B4 off-main artwork preparation

@MainActor
struct ArtworkPreparationTests {
    private let urlA = URL(string: "https://kxsf.fm/art/a.jpg")!
    private let urlB = URL(string: "https://kxsf.fm/art/b.jpg")!

    private actor Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var opened = false
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiting = $0 }
        }
        func open() { opened = true; waiting?.resume(); waiting = nil }
    }

    private final class State { var current: URL?; var stored: [(String, Data)] = []; var didStore: [String] = []; var preparedOnMain: [Bool] = [] }

    @Test func preparationRunsOffMainAndStoresPreparedBytes() async {
        let state = State(); state.current = urlA
        let coordinator = ArtworkDownloadCoordinator(
            currentArtworkURL: { state.current },
            isCached: { _ in false },
            fetch: { _ in Data("raw".utf8) },
            transform: { data in
                #expect(!currentThreadIsMain())
                return Data("prepared-".utf8) + data
            },
            store: { data, rev in state.stored.append((rev, data)) },
            didStore: { state.didStore.append($0) }
        )
        #expect(coordinator.prepare(for: urlA) == .started)
        await coordinator.waitForIdle()
        #expect(state.stored.count == 1)
        #expect(state.stored.first?.1 == Data("prepared-raw".utf8))
        #expect(state.didStore == [urlA.absoluteString])
    }

    @Test func slowPreparationFinishingAfterShowChangeNeverStoresMismatchedArtwork() async {
        let state = State(); state.current = urlA
        let gate = Gate()
        let coordinator = ArtworkDownloadCoordinator(
            currentArtworkURL: { state.current },
            isCached: { _ in false },
            fetch: { _ in Data("raw".utf8) },
            transform: { data in await gate.wait(); return data },
            store: { data, rev in state.stored.append((rev, data)) },
            didStore: { state.didStore.append($0) }
        )
        #expect(coordinator.prepare(for: urlA) == .started)
        for _ in 0..<20 { await Task.yield() }
        state.current = urlB
        await gate.open()
        await coordinator.waitForIdle()
        #expect(state.stored.isEmpty)
        #expect(state.didStore.isEmpty)
        // Not wedged: the same URL can be requested again later.
        #expect(coordinator.prepare(for: urlA) == .started)
    }

    @Test func preparationFailureStoresNothingAndAllowsRetry() async {
        let state = State(); state.current = urlA
        let coordinator = ArtworkDownloadCoordinator(
            currentArtworkURL: { state.current },
            isCached: { _ in false },
            fetch: { _ in Data("raw".utf8) },
            transform: { _ in throw URLError(.cannotDecodeContentData) },
            store: { data, rev in state.stored.append((rev, data)) },
            didStore: { state.didStore.append($0) }
        )
        #expect(coordinator.prepare(for: urlA) == .started)
        await coordinator.waitForIdle()
        #expect(state.stored.isEmpty)
        #expect(coordinator.prepare(for: urlA) == .started)
    }
}

// MARK: - B7 Watch refresh loop skips network while the scene is not active

@MainActor
struct WatchShowRefreshLoopTests {
    private final class Script {
        var active: [Bool]            // value of isActive at each tick after the first
        var refreshes = 0
        var sleeps = 0
        init(active: [Bool]) { self.active = active }
    }

    private func run(_ script: Script) async {
        await WatchShowRefreshLoop.run(
            isActive: { script.active.isEmpty ? false : script.active.removeFirst() },
            refresh: { script.refreshes += 1 },
            sleep: {
                script.sleeps += 1
                if script.sleeps > 4 { throw CancellationError() }
            }
        )
    }

    @Test func firstIterationAlwaysRefreshesEvenBeforeSceneStateIsKnown() async {
        let script = Script(active: [])
        await run(script)
        // 1 unconditional + ticks 2...5 all inactive (empty list => false)
        #expect(script.refreshes == 1)
    }

    @Test func inactiveTicksSkipTheNetworkAndActiveTicksRefresh() async {
        let script = Script(active: [false, true, false, true])
        await run(script)
        #expect(script.refreshes == 1 + 2)
    }

    @Test func activeSceneKeepsPollingEveryTick() async {
        let script = Script(active: [true, true, true, true])
        await run(script)
        #expect(script.refreshes == 5)
    }

    @Test func cancellationStopsTheLoopWithoutFurtherRefreshes() async {
        let script = Script(active: [true, true, true, true])
        let task = Task { @MainActor in
            await WatchShowRefreshLoop.run(
                isActive: { true },
                refresh: { script.refreshes += 1 },
                sleep: { try await Task.sleep(for: .seconds(3600)) }
            )
        }
        for _ in 0..<20 { await Task.yield() }
        task.cancel()
        await task.value
        #expect(script.refreshes == 1)
    }
}

// MARK: - B9 downsample-to-fill sizing

struct ArtworkDownsamplePlanTests {
    @Test func largeSquareSourceShrinksToTheFillSide() {
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 2000, pixelHeight: 2000, fillSide: 100) == 100)
    }

    @Test func nonSquareSourceKeepsTheShorterSideAtLeastTheFillSide() {
        // 4:3 landscape: shorter side 1500 -> 150 needs longer side 2000*150/1500 = 200.
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 2000, pixelHeight: 1500, fillSide: 150) == 200)
        // Portrait is symmetric.
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 1500, pixelHeight: 2000, fillSide: 150) == 200)
        // Extreme panorama rounds up so the shorter side is never under the fill side.
        let m = ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 3001, pixelHeight: 1000, fillSide: 101)
        #expect(m == 304)   // ceil(3001 * 101 / 1000) = ceil(303.101)
    }

    @Test func sourcesAlreadyAtOrBelowTheFillSideAreNeverUpscaled() {
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 100, pixelHeight: 100, fillSide: 100) == nil)
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 80, pixelHeight: 400, fillSide: 100) == nil)
    }

    @Test func invalidDimensionsOrFillSideDoNotDownsample() {
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 0, pixelHeight: 500, fillSide: 100) == nil)
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 500, pixelHeight: -1, fillSide: 100) == nil)
        #expect(ArtworkDownsamplePlan.maxPixelSize(pixelWidth: 500, pixelHeight: 500, fillSide: 0) == nil)
    }
}

// MARK: - B6 Watch schedule parsed once

private final class ParseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    private var _onMain: [Bool] = []
    func hit() { lock.lock(); _count += 1; _onMain.append(Thread.isMainThread); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    var onMain: [Bool] { lock.lock(); defer { lock.unlock() }; return _onMain }
}

@MainActor
struct WatchSingleParseTests {
    private let html = """
    <h2>Monday</h2>
    <article class="proradio-post"><a class="proradio-post__header__link" href="https://kxsf.fm/shows/a/"><h3 class="proradio-post__title">Midday Waves</h3></a><p class="proradio-itemmetas">10 AM - 12 PM</p><span>Now Playing</span></article>
    <article class="proradio-post"><a class="proradio-post__header__link" href="https://kxsf.fm/shows/b/"><h3 class="proradio-post__title">Evening Drive</h3></a><p class="proradio-itemmetas">5 PM - 7 PM</p></article>
    """

    @Test func refreshParsesTheScheduleOnceOffMainAndMatchesTheStandaloneResolver() async {
        let counter = ParseCounter()
        let html = html
        let model = WatchCurrentShowModel(
            fetchHTML: { html },
            parse: { counter.hit(); return KXSFScheduleParser.schedule(in: $0) }
        )
        await model.refresh()
        #expect(counter.count == 1)
        #expect(counter.onMain == [false])
        #expect(model.presentation == WatchCurrentShowResolver.presentation(inScheduleHTML: html))
        #expect(model.lastDiagnosis == WatchCurrentShowResolver.diagnosis(inScheduleHTML: html))
    }

    @Test func nonScheduleAndFailurePathsKeepTheirResultsWithOneParseAtMost() async {
        let counter = ParseCounter()
        let bad = WatchCurrentShowModel(
            fetchHTML: { "<html>Maintenance</html>" },
            parse: { counter.hit(); return KXSFScheduleParser.schedule(in: $0) }
        )
        await bad.refresh()
        #expect(bad.status == .unavailable)
        #expect(counter.count == 1)

        let failing = WatchCurrentShowModel(
            fetchHTML: { throw URLError(.notConnectedToInternet) },
            parse: { counter.hit(); return KXSFScheduleParser.schedule(in: $0) }
        )
        await failing.refresh()
        #expect(failing.status == .unavailable)
        #expect(counter.count == 1)
    }
}
