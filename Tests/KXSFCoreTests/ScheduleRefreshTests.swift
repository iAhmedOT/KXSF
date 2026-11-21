import Foundation
import Testing
@testable import KXSFCore

private func station(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ s: Int = 0) -> Date {
    KXSFStationClock.calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
}

/// A schedule with a single daily-ish pair of shows so boundaries are known: 10-12 and 12-2 on Mon.
private func scheduleHTML() -> KXSFSchedule {
    KXSFSchedule(sections: [
        KXSFScheduleSection(day: .monday, shows: [
            show("a", "Alpha", "10:00 am - 12:00 pm", nowPlaying: true),
            show("b", "Bravo", "12:00 pm - 2:00 pm", nowPlaying: false),
        ])
    ])
}

private func show(_ id: String, _ name: String, _ range: String, nowPlaying: Bool) -> KXSFShow {
    KXSFShow(
        day: .monday, name: name, timeRange: range,
        detailURL: URL(string: "https://kxsf.fm/\(id)")!, artworkURL: nil,
        isNowPlaying: nowPlaying
    )
}

struct ScheduleRefreshPlannerTests {
    // 2026-01-05 is a Monday.
    private let monday10_30 = station(2026, 1, 5, 10, 30)

    @Test func throttleHoldsInsideTheShowWithinFifteenMinutes() {
        let last = monday10_30
        let now = last.addingTimeInterval(5 * 60)
        #expect(!ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: last, now: now))
    }

    @Test func throttleIsBypassedOnceABoundaryPassedSinceLastSuccess() {
        let last = station(2026, 1, 5, 11, 55)
        let beforeGrace = station(2026, 1, 5, 12, 0, 5)
        let afterGrace = station(2026, 1, 5, 12, 0, 20)
        #expect(!ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: last, now: beforeGrace))
        #expect(ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: last, now: afterGrace))
    }

    @Test func fifteenMinuteFallbackStillApplies() {
        let last = station(2026, 1, 5, 10, 5)
        #expect(ScheduleRefreshPlanner.isDue(
            schedule: scheduleHTML(), lastSuccess: last, now: last.addingTimeInterval(15 * 60)))
    }

    @Test func clockMovedBackwardsIsDueAndNeverNegativeWait() {
        let last = station(2026, 1, 5, 11, 0)
        let now = station(2026, 1, 5, 9, 0)
        #expect(ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: last, now: now))
    }

    @Test func emptyScheduleIsAlwaysDue() {
        #expect(ScheduleRefreshPlanner.isDue(
            schedule: KXSFSchedule(sections: []), lastSuccess: monday10_30, now: monday10_30))
        #expect(ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: nil, now: monday10_30))
    }

    @Test func nextWakeIsBoundaryPlusGraceWhenSooner() {
        let last = station(2026, 1, 5, 11, 50)
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: scheduleHTML(), lastSuccess: last, lastAttempt: last, consecutiveFailures: 0, now: last)
        #expect(wake == station(2026, 1, 5, 12, 0, 15))
    }

    @Test func nextWakeFallsBackToFifteenMinutesWhenBoundaryIsFar() {
        let last = station(2026, 1, 5, 10, 0)
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: scheduleHTML(), lastSuccess: last, lastAttempt: last, consecutiveFailures: 0, now: last)
        #expect(wake == last.addingTimeInterval(15 * 60))
    }

    @Test func unknownScheduleUsesFallbackOnly() {
        let last = monday10_30
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: [
                show("x", "Mystery", "TBA", nowPlaying: true)])]),
            lastSuccess: last, lastAttempt: last, consecutiveFailures: 0, now: last)
        #expect(wake == last.addingTimeInterval(15 * 60))
    }

    @Test func failureBackoffIsBoundedAndExponential() {
        let t = monday10_30
        func wake(_ n: Int) -> TimeInterval {
            ScheduleRefreshPlanner.nextWake(
                schedule: scheduleHTML(), lastSuccess: nil, lastAttempt: t, consecutiveFailures: n, now: t)
                .timeIntervalSince(t)
        }
        #expect(wake(1) == 30)
        #expect(wake(2) == 60)
        #expect(wake(3) == 120)
        #expect(wake(50) == 300)
    }

    @Test func staleMarkerAfterShowEndedIsTreatedAsDueNotAsOnAir() {
        // Last success 11:50, flagged show (Alpha) ended 12:00; at 12:10 a refresh is due.
        let last = station(2026, 1, 5, 11, 50)
        let now = station(2026, 1, 5, 12, 10)
        #expect(ScheduleRefreshPlanner.isDue(schedule: scheduleHTML(), lastSuccess: last, now: now))
    }
}

@MainActor
final class RefreshHarness {
    var now: Date
    var sleeps: [TimeInterval] = []
    var results: [ScheduleRefreshController.Outcome]
    var fetches = 0
    var schedule = scheduleHTML()
    var controller: ScheduleRefreshController!
    var stopAfter: Int

    init(now: Date, results: [ScheduleRefreshController.Outcome], stopAfter: Int) {
        self.now = now
        self.results = results
        self.stopAfter = stopAfter
        controller = ScheduleRefreshController(
            now: { [unowned self] in self.now },
            sleep: { [unowned self] seconds in
                self.sleeps.append(seconds)
                self.now = self.now.addingTimeInterval(seconds)
            },
            schedule: { [unowned self] in self.schedule },
            fetch: { [unowned self] in
                self.fetches += 1
                let r = self.results.isEmpty ? .failure : self.results.removeFirst()
                if self.fetches >= self.stopAfter { self.controller.stop() }
                return r
            }
        )
    }
}

@MainActor
struct ScheduleRefreshControllerTests {
    @Test func eventRefreshIsThrottledThenBypassedAtBoundary() async {
        let h = RefreshHarness(now: station(2026, 1, 5, 11, 50), results: [.success, .success], stopAfter: 99)
        await h.controller.refreshIfDue()
        #expect(h.fetches == 1)
        h.now = station(2026, 1, 5, 11, 55)
        await h.controller.refreshIfDue()
        #expect(h.fetches == 1)
        h.now = station(2026, 1, 5, 12, 0, 30)
        await h.controller.refreshIfDue()
        #expect(h.fetches == 2)
    }

    @Test func loopWakesAtBoundaryAndNeverBusyLoopsOnFailure() async {
        let h = RefreshHarness(
            now: station(2026, 1, 5, 11, 50),
            results: [.success, .failure, .failure, .failure, .success],
            stopAfter: 5)
        h.controller.start()
        await h.controller.waitUntilStopped()
        #expect(h.fetches == 5)
        // Sleeps: [floored initial, to 12:00:15 boundary, then backoff 30, 60]; the 5th fetch
        // follows a 120s backoff but stop() is called inside it, so only 4 sleeps happen
        // before the 5th fetch... the loop sleeps once before every fetch except none are free.
        #expect(h.sleeps.allSatisfy { $0 >= ScheduleRefreshPlanner.minimumSleep })
        #expect(h.sleeps.count == 5)
        #expect(Array(h.sleeps[2...4]) == [30, 60, 120])
    }

    @Test func failureKeepsLastKnownGoodAndDoesNotAdvanceLastSuccess() async {
        let h = RefreshHarness(now: station(2026, 1, 5, 10, 0), results: [.success, .failure], stopAfter: 99)
        await h.controller.refreshIfDue()
        let success = h.controller.lastSuccess
        h.now = station(2026, 1, 5, 12, 5)
        await h.controller.refreshIfDue()
        #expect(h.controller.lastSuccess == success)
        #expect(h.controller.consecutiveFailures == 1)
    }

    @Test func cancelledFetchIsNotCountedAsFailure() async {
        let h = RefreshHarness(now: station(2026, 1, 5, 10, 0), results: [.cancelled], stopAfter: 99)
        await h.controller.refreshIfDue()
        #expect(h.controller.consecutiveFailures == 0)
        #expect(h.controller.lastSuccess == nil)
    }

    @Test func stopCancelsTheLoopBeforeAnotherFetch() async {
        let h = RefreshHarness(now: station(2026, 1, 5, 10, 0), results: [.success, .success, .success], stopAfter: 1)
        h.controller.start()
        await h.controller.waitUntilStopped()
        #expect(h.fetches == 1)
    }

    @Test func overlappingRefreshesRunOnce() async {
        let h = RefreshHarness(now: station(2026, 1, 5, 10, 0), results: [.success, .success], stopAfter: 99)
        async let a: Void = h.controller.refreshIfDue()
        async let b: Void = h.controller.refreshIfDue()
        _ = await (a, b)
        #expect(h.fetches == 1)
    }
}

// MARK: - Controllable environment (no auto-advancing sleeps)

/// Sleeps and fetches stay suspended until the test releases them, so real interleavings
/// (event refresh vs. loop wake vs. slow fetch vs. stop) can be reproduced.
@MainActor
final class ManualScheduleEnvironment {
    var now: Date
    var schedule = scheduleHTML()
    /// When non-empty, fetches complete immediately with these results instead of suspending.
    var autoFetchResults: [ScheduleRefreshController.Outcome] = []
    private(set) var requestedSleeps: [TimeInterval] = []
    private(set) var fetchCount = 0
    private var sleepers: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextSleeperID = 0
    private var fetchWaiters: [CheckedContinuation<ScheduleRefreshController.Outcome, Never>] = []

    init(now: Date) { self.now = now }

    var outstandingSleepers: Int { sleepers.count }
    var fetchesInFlight: Int { fetchWaiters.count }

    func makeController() -> ScheduleRefreshController {
        ScheduleRefreshController(
            now: { [unowned self] in self.now },
            sleep: { [unowned self] seconds in try await self.sleep(seconds) },
            schedule: { [unowned self] in self.schedule },
            fetch: { [unowned self] in await self.fetch() }
        )
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        let id = nextSleeperID
        nextSleeperID += 1
        requestedSleeps.append(seconds)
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

    private func fetch() async -> ScheduleRefreshController.Outcome {
        fetchCount += 1
        if !autoFetchResults.isEmpty { return autoFetchResults.removeFirst() }
        return await withCheckedContinuation { fetchWaiters.append($0) }
    }

    /// Wakes every sleeper as if its timer elapsed normally (even ones a cancel already targeted).
    func fireSleepers() {
        let pending = sleepers
        sleepers = [:]
        for (_, c) in pending { c.resume() }
    }

    func finishFetch(_ outcome: ScheduleRefreshController.Outcome) {
        fetchWaiters.removeFirst().resume(returning: outcome)
    }

    func settle() async { for _ in 0..<300 { await Task.yield() } }

    func until(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<3000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }
}

@MainActor
final class Flag { var value = false }

@MainActor
struct ScheduleRefreshRaceTests {
    @Test func fastInitialFetchDoesNotTriggerSecondFetchWhenTheLoopWakes() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = [.success, .success]
        let c = env.makeController()
        // LiveShowStore.refresh(): start the loop, then refreshIfDue.
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        await c.refreshIfDue()
        #expect(env.fetchCount == 1)
        env.fireSleepers() // the original 1s sleep elapses after the fast fetch
        await env.settle()
        #expect(env.fetchCount == 1)
        #expect((env.requestedSleeps.last ?? 0) > 60, "loop should be re-planned to the real wake")
        c.stop()
        await c.waitUntilStopped()
    }

    @Test func slowInFlightFetchIsNotRetriedEverySecond() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        let slow = Task { await c.refreshIfDue() }
        #expect(await env.until { env.fetchesInFlight == 1 })
        for _ in 0..<5 {
            env.fireSleepers()
            await env.settle()
        }
        #expect(env.fetchCount == 1)
        #expect(env.requestedSleeps.filter { $0 == 1 }.count <= 1, "must not poll while a fetch is in flight")
        env.finishFetch(.success)
        await slow.value
        c.stop()
        await c.waitUntilStopped()
    }

    @Test func externalRefreshReplansALongSleep() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = [.success, .success]
        let c = env.makeController()
        await c.refreshIfDue()
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        #expect(env.requestedSleeps == [900])
        env.now = station(2026, 1, 5, 10, 16)
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
        await env.settle()
        #expect(env.requestedSleeps.count >= 2, "a successful external refresh must replan the loop")
        #expect(env.requestedSleeps.last == 900)
        #expect(env.outstandingSleepers == 1)
        c.stop()
        await c.waitUntilStopped()
    }

    @Test func repeatedEventCallersRespectFailureBackoff() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = Array(repeating: .failure, count: 6)
        let c = env.makeController()
        await c.refreshIfDue()
        #expect(env.fetchCount == 1)
        env.now = station(2026, 1, 5, 10, 0, 1)
        await c.refreshIfDue() // scene active
        env.now = station(2026, 1, 5, 10, 0, 10)
        await c.refreshIfDue() // CarPlay connect
        #expect(env.fetchCount == 1, "inside the 30s backoff no caller may fetch")
        env.now = station(2026, 1, 5, 10, 0, 31)
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
        env.now = station(2026, 1, 5, 10, 1, 0) // 29s after 2nd failure; backoff is now 60s
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
    }

    @Test func failureAfterOldSuccessStillBacksOff() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = [.success, .failure, .failure, .failure]
        let c = env.makeController()
        await c.refreshIfDue()
        env.now = station(2026, 1, 5, 10, 15)
        await c.refreshIfDue() // fallback elapsed, fails
        #expect(env.fetchCount == 2)
        env.now = station(2026, 1, 5, 10, 15, 5)
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
        env.now = station(2026, 1, 5, 10, 15, 31)
        await c.refreshIfDue()
        #expect(env.fetchCount == 3)
    }

    @Test func clockMovedBackwardsDuringBackoffIsBounded() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = Array(repeating: .failure, count: 6)
        let c = env.makeController()
        await c.refreshIfDue()
        env.now = station(2026, 1, 5, 8, 0) // two hours back
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        #expect((env.requestedSleeps.first ?? .infinity) <= 30, "a regressed clock must not sleep for hours")
        env.now = station(2026, 1, 5, 8, 0, 10)
        await c.refreshIfDue()
        #expect(env.fetchCount == 1)
        env.now = station(2026, 1, 5, 8, 0, 31)
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
        c.stop()
        await c.waitUntilStopped()
    }

    @Test func waitUntilStoppedReallyWaitsForTheInFlightLoopFetch() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        env.fireSleepers()
        #expect(await env.until { env.fetchesInFlight == 1 })
        c.stop()
        let finished = Flag()
        let waiter = Task {
            await c.waitUntilStopped()
            finished.value = true
        }
        await env.settle()
        #expect(!finished.value, "loop is still suspended inside its fetch")
        env.finishFetch(.failure)
        await waiter.value
        #expect(finished.value)
        #expect(c.consecutiveFailures == 0, "a stopped loop's late failure is stale and must not count")
        #expect(env.outstandingSleepers == 0)
        #expect(env.fetchCount == 1)
    }

    @Test func restartWhileOldFetchSuspendedLeavesOneLoopAndNoExtraFetch() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        env.fireSleepers()
        #expect(await env.until { env.fetchesInFlight == 1 })
        c.stop()
        c.start()
        await env.settle()
        env.finishFetch(.success)
        await env.settle()
        #expect(env.fetchCount == 1)
        #expect(env.outstandingSleepers == 1)
        c.stop()
        await c.waitUntilStopped()
        #expect(await env.until { env.outstandingSleepers == 0 })
    }

    @Test func droppingTheControllerEndsTheLoopAndReleasesIt() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        weak var weakController: ScheduleRefreshController?
        do {
            let c = env.makeController()
            weakController = c
            c.start()
            #expect(await env.until { env.outstandingSleepers == 1 })
        }
        await env.settle()
        #expect(weakController == nil, "the loop must not retain its controller while sleeping")
        #expect(await env.until { env.outstandingSleepers == 0 })
    }
}

@MainActor
struct ScheduleRefreshLifecycleTests {
    @Test func loopRunsOnlyWhileSomeDemandExists() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        #expect(!c.isLoopRunning)
        c.setDemand(.foreground, active: true)
        c.setDemand(.playback, active: true)
        #expect(await env.until { env.outstandingSleepers == 1 })
        // App goes to background but audio keeps playing: still refreshing.
        c.setDemand(.foreground, active: false)
        #expect(c.isLoopRunning)
        // Playback stops too: no more scheduled work.
        c.setDemand(.playback, active: false)
        #expect(!c.isLoopRunning)
        await c.waitUntilStopped()
        #expect(await env.until { env.outstandingSleepers == 0 })
        env.now = station(2026, 1, 5, 12, 0)
        env.fireSleepers()
        await env.settle()
        #expect(env.fetchCount == 0, "a backgrounded, silent app must not fetch on a timer")
    }

    @Test func carPlayDemandAloneKeepsTheLoopAlive() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.setDemand(.carPlay, active: true)
        #expect(c.isLoopRunning)
        c.setDemand(.carPlay, active: false)
        #expect(!c.isLoopRunning)
    }

    // MARK: Scene registry / playback demand (the same entry points the iOS and Mac apps call)

    @Test func oneInactiveSceneDoesNotClearAnotherActiveScene() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.setSceneActive("A", active: true)
        c.setSceneActive("B", active: true)
        c.setSceneActive("A", active: false)
        #expect(c.isLoopRunning, "B is still active")
        #expect(await env.until { env.outstandingSleepers == 1 })
        c.setSceneActive("B", active: false)
        #expect(!c.isLoopRunning)
        await c.waitUntilStopped()
        #expect(await env.until { env.outstandingSleepers == 0 })
    }

    @Test func repeatedAndDuplicateSceneEventsNeverUnderflowOrDoubleCount() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.setSceneActive("A", active: false) // teardown before ever activating
        #expect(!c.isLoopRunning)
        for _ in 0..<3 { c.setSceneActive("A", active: true) }
        c.setSceneActive("A", active: false)
        #expect(!c.isLoopRunning, "three activations of one scene are still one registration")
        c.setSceneActive("A", active: false)
        c.setSceneActive("A", active: true)
        #expect(c.isLoopRunning, "a prior extra deactivation must not leave a negative count")
        c.setSceneActive("A", active: false)
        #expect(!c.isLoopRunning)
        await c.waitUntilStopped()
    }

    @Test func closingOneSceneKeepsTheOthersAndTheLoopStopsWhenAllAreGone() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.setSceneActive("A", active: true)
        c.setSceneActive("B", active: true)
        c.setSceneActive("A", active: false) // A's onDisappear after its phase already went inactive
        c.setSceneActive("A", active: false)
        #expect(c.hasActiveScene && c.isLoopRunning)
        c.setSceneActive("B", active: false)
        #expect(!c.hasActiveScene && !c.isLoopRunning)
        await c.waitUntilStopped()
    }

    @Test func playbackCarPlayAndSceneDemandsAreAUnion() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        let c = env.makeController()
        c.setSceneActive("A", active: true)
        c.setPlaybackState(.loading)
        c.setDemand(.carPlay, active: true)
        c.setSceneActive("A", active: false)
        #expect(c.isLoopRunning)
        c.setPlaybackState(.playing)
        c.setPlaybackState(.failed(.streamUnavailable))
        #expect(c.isLoopRunning, "CarPlay still holds it")
        c.setDemand(.carPlay, active: false)
        #expect(!c.isLoopRunning)
        c.setPlaybackState(.playing)
        #expect(c.isLoopRunning, "playback alone (window closed / menu bar only)")
        c.setPlaybackState(.idle)
        #expect(!c.isLoopRunning)
        await c.waitUntilStopped()
        #expect(await env.until { env.outstandingSleepers == 0 })
        env.now = station(2026, 1, 5, 12, 0)
        env.fireSleepers()
        await env.settle()
        #expect(env.fetchCount == 0, "no demand left: no background timer fetch")
    }

    @Test func reactivatingAfterBackgroundRefreshesWhenDue() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = [.success, .success]
        let c = env.makeController()
        c.setSceneActive("A", active: true)
        await c.refreshIfDue()
        c.setSceneActive("A", active: false)
        await c.waitUntilStopped()
        env.now = station(2026, 1, 5, 12, 5)
        c.setSceneActive("A", active: true) // what the app does on activation, then refresh
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
        c.setSceneActive("A", active: false)
        await c.waitUntilStopped()
    }

    @Test func playbackStateMapping() {
        #expect(PlaybackState.loading.keepsScheduleRefreshing)
        #expect(PlaybackState.playing.keepsScheduleRefreshing)
        #expect(!PlaybackState.idle.keepsScheduleRefreshing)
        #expect(!PlaybackState.failed(.streamUnavailable).keepsScheduleRefreshing)
    }

    @Test func demandCanBeRestartedCleanlyAfterStop() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 10, 0))
        env.autoFetchResults = [.success, .success]
        let c = env.makeController()
        c.setDemand(.foreground, active: true)
        #expect(await env.until { env.outstandingSleepers == 1 })
        c.setDemand(.foreground, active: false)
        await c.waitUntilStopped()
        c.setDemand(.foreground, active: true)
        #expect(await env.until { env.outstandingSleepers == 1 })
        await c.refreshIfDue()
        env.fireSleepers()
        await env.settle()
        #expect(env.fetchCount == 1, "only the event refresh fetched; no old sleep caused another")
        c.setDemand(.foreground, active: false)
        await c.waitUntilStopped()
    }

    @Test func successClockTracksReceiptNotTheEndOfEnrichment() async {
        // Schedule received 11:59:50; slow host enrichment finishes 12:00:10, after the 12:00
        // boundary. The 15-minute clock must start at 11:59:50 so the boundary is still honoured.
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 11, 59, 50))
        let c = env.makeController()
        let slow = Task { await c.refreshIfDue() }
        #expect(await env.until { env.fetchesInFlight == 1 })
        c.noteScheduleReceived()
        env.now = station(2026, 1, 5, 12, 0, 10)
        env.finishFetch(.success)
        await slow.value
        #expect(c.lastSuccess == station(2026, 1, 5, 11, 59, 50))
        // Boundary 12:00 + 15s grace has not elapsed at 12:00:10; due at 12:00:15.
        env.now = station(2026, 1, 5, 12, 0, 14)
        env.autoFetchResults = [.success]
        await c.refreshIfDue()
        #expect(env.fetchCount == 1)
        env.now = station(2026, 1, 5, 12, 0, 15)
        await c.refreshIfDue()
        #expect(env.fetchCount == 2)
    }

    @Test func loopPlansTheBoundaryWakeFromReceiptTime() async {
        let env = ManualScheduleEnvironment(now: station(2026, 1, 5, 11, 59, 50))
        let c = env.makeController()
        c.start()
        #expect(await env.until { env.outstandingSleepers == 1 })
        let slow = Task { await c.refreshIfDue() }
        #expect(await env.until { env.fetchesInFlight == 1 })
        c.noteScheduleReceived()
        env.now = station(2026, 1, 5, 12, 0, 10)
        env.finishFetch(.success)
        await slow.value
        #expect(await env.until { env.outstandingSleepers == 1 })
        // 12:00:15 is 5s after "now", not 15 minutes away.
        #expect(env.requestedSleeps.last == 5)
        c.stop()
        await c.waitUntilStopped()
    }

    @Test func plannerBoundsBackoffWhenLastAttemptIsInTheFuture() {
        let now = station(2026, 1, 5, 8, 0)
        let future = station(2026, 1, 5, 10, 0)
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: scheduleHTML(), lastSuccess: nil, lastAttempt: future,
            consecutiveFailures: 1, now: now)
        #expect(wake.timeIntervalSince(now) == 30)
        #expect(!ScheduleRefreshPlanner.isDue(
            schedule: scheduleHTML(), lastSuccess: nil, lastAttempt: future,
            consecutiveFailures: 1, now: now))
    }

    @Test func plannerDueRespectsBackoffAndSuccessTiming() {
        let t = station(2026, 1, 5, 10, 0)
        let s = scheduleHTML()
        #expect(ScheduleRefreshPlanner.isDue(
            schedule: s, lastSuccess: nil, lastAttempt: nil, consecutiveFailures: 0, now: t))
        #expect(!ScheduleRefreshPlanner.isDue(
            schedule: s, lastSuccess: t, lastAttempt: t, consecutiveFailures: 0, now: t.addingTimeInterval(60)))
        #expect(!ScheduleRefreshPlanner.isDue(
            schedule: s, lastSuccess: t, lastAttempt: t.addingTimeInterval(900), consecutiveFailures: 1,
            now: t.addingTimeInterval(920)))
        #expect(ScheduleRefreshPlanner.isDue(
            schedule: s, lastSuccess: t, lastAttempt: t.addingTimeInterval(900), consecutiveFailures: 1,
            now: t.addingTimeInterval(930)))
    }

    @Test func boundaryWakeSurvivesTheSpringForwardGap() {
        // 2026-03-08 (Sunday): 2:00 am PST jumps to 3:00 am PDT. A show 1:00–3:00 am lasts one
        // real hour; last success 1:55 am PST, so the boundary is 5 real minutes away.
        let sunday = KXSFSchedule(sections: [
            KXSFScheduleSection(day: .sunday, shows: [
                KXSFShow(
                    day: .sunday, name: "Night", timeRange: "1:00 am - 3:00 am",
                    detailURL: URL(string: "https://kxsf.fm/night")!, artworkURL: nil, isNowPlaying: true)
            ])
        ])
        let last = station(2026, 3, 8, 1, 55)
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: sunday, lastSuccess: last, lastAttempt: last, consecutiveFailures: 0, now: last)
        #expect(wake == station(2026, 3, 8, 3, 0, 15))
        #expect(wake.timeIntervalSince(last) == 5 * 60 + 15)
    }
}
