import Foundation
import Testing
@testable import KXSFCore

// Tester scenario: play, leave the screen / background the app during show A, come back after show
// B has started while audio kept playing, and expect title + artwork URL + palette to be B's
// without a force quit.
//
// What is real here: ScheduleRefreshController (demand, boundary + grace, backoff, coalescing),
// KXSFSchedule.currentShow(at:) (the resolver LiveShowStore.currentShow uses) and
// ArtworkPaletteModel. What is a fixture: the clock, the sleep, the "official site" responses
// (test target only) and `StoreFixture.performRefresh`, a line-for-line mirror of
// LiveShowStore.performScheduleRefresh (the store itself lives in the app target, which the
// package tests cannot import). No real network, no real SwiftUI invalidation.

private func station(_ h: Int, _ mi: Int = 0, _ s: Int = 0) -> Date {
    // 2026-01-05 is a Monday.
    KXSFStationClock.calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: h, minute: mi, second: s))!
}

/// Seconds from the 11:50:00 success to the 12:00:00 boundary plus the planner's grace, derived
/// from the real planner constant rather than hand-counted (10 min + 15 s = 615 s).
private let untilGrace: TimeInterval = 600 + ScheduleRefreshPlanner.boundaryGrace

private let artAlpha = URL(string: "https://kxsf.fm/art/alpha.jpg")!
private let artBravo = URL(string: "https://kxsf.fm/art/bravo.jpg")!
private let greyPalette = [ArtworkRGB(red: 0.45, green: 0.45, blue: 0.45)]
private let tealPalette = [ArtworkRGB(red: 0.1, green: 0.5, blue: 0.5)]

private func entry(_ id: String, _ name: String, _ range: String, art: URL, marked: Bool) -> KXSFShow {
    KXSFShow(day: .monday, name: name, timeRange: range,
             detailURL: URL(string: "https://kxsf.fm/shows/\(id)")!, artworkURL: art, isNowPlaying: marked)
}

/// The official page as the site would render it. Alpha 10-12, Bravo 12-2 (station time).
private func page(alphaMarked: Bool, bravoMarked: Bool) -> KXSFSchedule {
    KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: [
        entry("alpha", "Alpha", "10:00 am - 12:00 pm", art: artAlpha, marked: alphaMarked),
        entry("bravo", "Bravo", "12:00 pm - 2:00 pm", art: artBravo, marked: bravoMarked),
    ])])
}

@MainActor
private final class StoreFixture {
    enum Response {
        case page(KXSFSchedule)
        /// Network error / non-200.
        case offline
        /// 200 but nothing parseable.
        case empty
        /// Does not return until `releaseGate()`.
        case gated(KXSFSchedule)
    }

    var now: Date
    var responses: [Response] = []
    private(set) var schedule = KXSFSchedule(sections: [])
    private(set) var requests = 0
    private(set) var sleeps: [TimeInterval] = []
    let palette = ArtworkPaletteModel(fetch: { url in
        if url == artAlpha { return greyPalette }
        if url == artBravo { return tealPalette }
        return []
    })
    private(set) var controller: ScheduleRefreshController!
    private var sleepers: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextSleeperID = 0
    private var gate: CheckedContinuation<Void, Never>?

    init(now: Date) {
        self.now = now
        controller = ScheduleRefreshController(
            now: { [unowned self] in self.now },
            sleep: { [unowned self] seconds in try await self.sleep(seconds) },
            schedule: { [unowned self] in self.schedule },
            fetch: { [unowned self] in await self.performRefresh() }
        )
    }

    /// What the Listen screen shows (title + artwork URL come from the same resolved show).
    var resolved: KXSFShow? { schedule.currentShow(at: now) }

    /// What ContentView does when the resolved artwork URL changes or the scene becomes active.
    func syncPalette() { palette.setArtwork(resolved?.artworkURL) }

    /// Mirror of LiveShowStore.performScheduleRefresh.
    private func performRefresh() async -> ScheduleRefreshController.Outcome {
        requests += 1
        let response = responses.isEmpty ? Response.offline : responses.removeFirst()
        let parsed: KXSFSchedule?
        switch response {
        case .page(let s): parsed = s
        case .offline: parsed = nil
        case .empty: parsed = KXSFSchedule(sections: [])
        case .gated(let s):
            await withCheckedContinuation { gate = $0 }
            parsed = s
        }
        guard !Task.isCancelled else { return .cancelled }
        guard let parsed, !parsed.shows.isEmpty else { return .failure } // last-known-good kept
        controller.noteScheduleReceived()
        schedule = parsed
        return .success
    }

    func releaseGate() { gate?.resume(); gate = nil }
    var isGateWaiting: Bool { gate != nil }

    private func sleep(_ seconds: TimeInterval) async throws {
        let id = nextSleeperID
        nextSleeperID += 1
        sleeps.append(seconds)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { sleepers[id] = c }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.sleepers.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    /// Time reaches `date` and every pending timer elapses.
    func advance(to date: Date) {
        now = date
        let pending = sleepers
        sleepers = [:]
        for (_, c) in pending { c.resume() }
    }

    func until(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<5000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    /// Waits until the loop has gone back to sleep for exactly `seconds` (so bookkeeping is done).
    func untilSleeping(_ seconds: TimeInterval) async -> Bool {
        await until { self.sleeps.last == seconds && self.sleepers.count >= 1 }
    }

    func settle() async { for _ in 0..<300 { await Task.yield() } }

    /// Foreground launch at the fixture's current time with audio playing.
    func launchPlaying() async {
        controller.setSceneActive("scene", active: true)
        controller.setPlaybackState(.playing)
        await controller.refreshIfDue()
        syncPalette()
        await palette.waitForIdle()
    }

    func stop() async {
        controller.setSceneActive("scene", active: false)
        controller.setPlaybackState(.idle)
        await controller.waitUntilStopped()
    }
}

@MainActor
struct ShowChangeWhileBackgroundedTests {
    private let alpha = page(alphaMarked: true, bravoMarked: false)
    private let bravo = page(alphaMarked: false, bravoMarked: true)

    @Test func backgroundedWithAudioThenReturnShowsNewTitleArtworkAndPalette() async {
        let f = StoreFixture(now: station(11, 50))
        f.responses = [.page(alpha), .page(bravo)]
        await f.launchPlaying()
        #expect(f.resolved?.name == "Alpha")
        #expect(f.resolved?.artworkURL == artAlpha)
        #expect(f.palette.colors == greyPalette)
        // Next wake is the 12:00 boundary + 15 s grace, 615 s after the 11:50:00 success.
        #expect(await f.untilSleeping(untilGrace))
        #expect(untilGrace == 615)

        // User leaves the screen; audio keeps playing, so the timer must stay alive.
        f.controller.setSceneActive("scene", active: false)
        #expect(f.controller.isLoopRunning)
        // Between the boundary and the refresh the page still carries Alpha's marker, but Alpha's
        // own 10-12 range has ended and the official clock places exactly Bravo on air.
        f.now = station(12, 0, 10)
        #expect(f.resolved?.name == "Bravo")

        // Boundary + grace: the loop refreshes by itself in the background and the site has flipped.
        f.advance(to: station(12, 0, 15))
        #expect(await f.until { f.requests == 2 && f.resolved?.name == "Bravo" })
        #expect(f.resolved?.artworkURL == artBravo)
        await f.settle()

        // User returns: activation + the view's `.task(id: artworkURL)` re-sample the palette.
        f.controller.setSceneActive("scene", active: true)
        await f.controller.refreshIfDue()
        #expect(f.requests == 2, "already refreshed in the background; return must not refetch")
        f.syncPalette()
        #expect(f.palette.colors.isEmpty, "nothing from show A while B's palette loads")
        await f.palette.waitForIdle()
        #expect(f.palette.colors == tealPalette)
        #expect(f.resolved?.name == "Bravo")
        await f.stop()
    }

    @Test func returningAfterLongBackgroundWithoutTimerRefreshesOnActivation() async {
        // e.g. the process was suspended (no timer ran) and the user opens the app at 12:20.
        let f = StoreFixture(now: station(11, 50))
        f.responses = [.page(alpha), .page(bravo)]
        await f.launchPlaying()
        f.controller.setSceneActive("scene", active: false)
        f.controller.setPlaybackState(.idle)
        await f.controller.waitUntilStopped()
        f.now = station(12, 20)
        f.controller.setSceneActive("scene", active: true)
        await f.controller.refreshIfDue()
        #expect(f.requests == 2)
        #expect(f.resolved?.name == "Bravo")
        f.syncPalette()
        await f.palette.waitForIdle()
        #expect(f.palette.colors == tealPalette)
        await f.stop()
    }

    @Test func offlineAtBoundaryKeepsLastKnownGoodThenRecoversWithBackoff() async {
        let f = StoreFixture(now: station(11, 50))
        f.responses = [.page(alpha), .offline, .empty, .page(bravo)]
        await f.launchPlaying()
        let firstSuccess = f.controller.lastSuccess
        #expect(await f.untilSleeping(untilGrace))
        f.controller.setSceneActive("scene", active: false)

        f.advance(to: station(12, 0, 15))
        #expect(await f.untilSleeping(30))
        #expect(f.schedule == alpha, "an offline response must not wipe or change the schedule")
        // Schedule itself is unchanged; the stale marker's range ended, so the clock picks Bravo.
        #expect(f.resolved?.name == "Bravo")
        #expect(f.resolved?.artworkURL == artBravo)
        #expect(f.controller.consecutiveFailures == 1)
        #expect(f.controller.lastSuccess == firstSuccess)

        f.advance(to: station(12, 0, 45)) // 200 with nothing parseable counts as a failure too
        #expect(await f.untilSleeping(60))
        #expect(f.schedule == alpha)
        #expect(f.controller.consecutiveFailures == 2)

        f.advance(to: station(12, 1, 45))
        #expect(await f.until { f.resolved?.name == "Bravo" })
        #expect(f.resolved?.artworkURL == artBravo)
        await f.settle()
        #expect(f.controller.consecutiveFailures == 0)
        #expect(f.requests == 4)
        await f.stop()
    }

    @Test func concurrentEventsDuringARefreshShareOneRequestAndLandOnTheNewShow() async {
        let f = StoreFixture(now: station(11, 50))
        f.responses = [.page(alpha), .gated(bravo)]
        await f.launchPlaying()
        f.controller.setSceneActive("scene", active: false)
        f.now = station(12, 0, 20)

        // Foreground event, CarPlay-style event and the loop all ask while one request is out.
        let first = Task { await f.controller.refreshIfDue() }
        #expect(await f.until { f.isGateWaiting })
        f.controller.setSceneActive("scene", active: true)
        await f.controller.refreshIfDue()
        await f.controller.refreshIfDue()
        #expect(f.requests == 2, "one request in flight; later callers coalesce")
        #expect(f.resolved?.name == "Bravo", "Alpha's marked range ended at 12:00; the clock picks Bravo while the request is out")

        f.releaseGate()
        await first.value
        #expect(f.resolved?.name == "Bravo")
        #expect(f.resolved?.artworkURL == artBravo)
        await f.stop()
    }

    // MARK: Site marker lagging the clock

    @Test func siteMarkerStillOldAfterGraceYieldsToTheClockWhileRefreshWaitsForTheFifteenMinuteFallback() async {
        // If the site has not flipped its "now playing" marker 15 s after the boundary, the
        // refresh "succeeds" with Alpha still marked. lastSuccess is then after the boundary, so
        // the planner has no boundary left to retry and waits for the 15-minute fallback.
        // Whether the real site can lag this long is unproven; this pins what the code does.
        let f = StoreFixture(now: station(11, 50))
        f.responses = [.page(alpha), .page(alpha), .page(bravo)]
        await f.launchPlaying()
        #expect(await f.untilSleeping(untilGrace))
        f.controller.setSceneActive("scene", active: false)

        f.advance(to: station(12, 0, 15))
        #expect(await f.untilSleeping(900), "next wake is the 15-minute fallback, not a quick retry")
        #expect(f.resolved?.name == "Bravo", "the ended marker yields to the one unambiguous clock show")
        #expect(f.requests == 2)

        f.advance(to: station(12, 15, 15))
        #expect(await f.until { f.resolved?.name == "Bravo" })
        await f.stop()
    }

    @Test func responseReceivedJustAfterBoundaryWithOldMarkerAlsoWaitsForFallback() async {
        // A request sent before 12:00 whose (pre-flip) answer arrives after 12:00 is timed from
        // receipt, so it too suppresses the boundary retry.
        let f = StoreFixture(now: station(11, 44, 50))
        f.responses = [.page(alpha), .gated(alpha), .page(bravo)]
        await f.launchPlaying()
        f.controller.setSceneActive("scene", active: false)
        f.now = station(11, 59, 58)
        let late = Task { await f.controller.refreshIfDue() }
        #expect(await f.until { f.isGateWaiting })
        f.now = station(12, 0, 5)
        f.releaseGate()
        await late.value
        #expect(f.resolved?.name == "Bravo")
        #expect(f.controller.lastSuccess == station(12, 0, 5))
        #expect(await f.untilSleeping(900))
        await f.stop()
    }

    // MARK: Pure resolver

    @Test func withoutAnyMarkerTheResolverFollowsTheClockButNeedsSomethingToReRender() {
        // Resolution itself is clock-correct with no refresh at all; the UI only re-evaluates it
        // when something invalidates the view (a schedule publish, scene change, ...).
        let unmarked = page(alphaMarked: false, bravoMarked: false)
        #expect(unmarked.currentShow(at: station(11, 59, 59))?.name == "Alpha")
        #expect(unmarked.currentShow(at: station(12, 0, 1))?.name == "Bravo")
        #expect(unmarked.currentShow(at: station(12, 0, 1))?.artworkURL == artBravo)
    }

    @Test func aMarkerWinsOverTheClockUnlessItsOwnRangeHasEnded() {
        #expect(alpha.currentShow(at: station(11, 30))?.name == "Alpha")
        // Ended marker + exactly one clock show (Bravo 12-2) → the clock wins.
        #expect(alpha.currentShow(at: station(12, 30))?.name == "Bravo")
        #expect(bravo.currentShow(at: station(10, 30))?.name == "Bravo")
    }
}
