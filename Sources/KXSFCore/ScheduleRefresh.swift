import Foundation

/// Pure timing rules for refreshing the station schedule. The website remains the source of
/// truth: nothing here decides what is on air, it only decides *when to ask again*.
public enum ScheduleRefreshPlanner {
    /// Upper bound between successful refreshes.
    public static let fallbackInterval: TimeInterval = 15 * 60
    /// Wait after a show boundary so the station page has time to flip its on-air marker.
    public static let boundaryGrace: TimeInterval = 15
    public static let initialBackoff: TimeInterval = 30
    public static let maxBackoff: TimeInterval = 5 * 60
    /// Never sleep less than this, so a due/past wake can never become a tight loop.
    public static let minimumSleep: TimeInterval = 1

    /// The earliest known show start/end strictly after `date`. Nil for an empty or unreadable
    /// schedule; entries without a stated end contribute only their start.
    static func nextBoundary(in schedule: KXSFSchedule, after date: Date) -> Date? {
        var candidates: [Date] = []
        if let end = KXSFUpNext.currentOccurrence(in: schedule, at: date)?.end { candidates.append(end) }
        if let start = KXSFUpNext.upcoming(in: schedule, at: date, limit: 1).first?.start { candidates.append(start) }
        return candidates.filter { $0 > date }.min()
    }

    /// Whether a refresh should run now, honouring error backoff as well as the success schedule.
    /// This is the single predicate used by both the event path and the sleeping loop.
    public static func isDue(
        schedule: KXSFSchedule,
        lastSuccess: Date?,
        lastAttempt: Date?,
        consecutiveFailures: Int,
        now: Date
    ) -> Bool {
        nextWake(
            schedule: schedule,
            lastSuccess: lastSuccess,
            lastAttempt: lastAttempt,
            consecutiveFailures: consecutiveFailures,
            now: now
        ) <= now
    }

    /// Whether a refresh should run now ignoring failure backoff (success timing only).
    public static func isDue(schedule: KXSFSchedule, lastSuccess: Date?, now: Date) -> Bool {
        guard let lastSuccess, !schedule.shows.isEmpty else { return true }
        // A moved-back clock cannot be trusted to measure elapsed time.
        guard now >= lastSuccess else { return true }
        return now >= successWake(schedule: schedule, lastSuccess: lastSuccess)
    }

    private static func successWake(schedule: KXSFSchedule, lastSuccess: Date) -> Date {
        var wake = lastSuccess.addingTimeInterval(fallbackInterval)
        if let boundary = nextBoundary(in: schedule, after: lastSuccess) {
            wake = min(wake, boundary.addingTimeInterval(boundaryGrace))
        }
        return wake
    }

    public static func backoff(consecutiveFailures: Int) -> TimeInterval {
        guard consecutiveFailures > 0 else { return 0 }
        let exponent = min(consecutiveFailures - 1, 10)
        return min(initialBackoff * pow(2, Double(exponent)), maxBackoff)
    }

    /// When the next refresh should be attempted. Due when this is `<= now`.
    public static func nextWake(
        schedule: KXSFSchedule,
        lastSuccess: Date?,
        lastAttempt: Date?,
        consecutiveFailures: Int,
        now: Date
    ) -> Date {
        if consecutiveFailures > 0, let lastAttempt {
            // `min(…, now)`: a clock moved backwards must not stretch the wait beyond one backoff.
            return min(lastAttempt, now).addingTimeInterval(backoff(consecutiveFailures: consecutiveFailures))
        }
        guard let lastSuccess, !schedule.shows.isEmpty, now >= lastSuccess else { return now }
        return successWake(schedule: schedule, lastSuccess: lastSuccess)
    }
}

/// Drives schedule refreshes through one coherent scheduler.
///
/// * Every path (`refreshIfDue` from lifecycle/CarPlay/UI events and the sleeping loop) asks the
///   same question — "is `nextWake` in the past?" — so failure backoff and the 15-minute /
///   show-boundary rules apply identically everywhere. A woken loop re-checks real state; it never
///   fetches just because a timer fired.
/// * Loads are coalesced: while one is in flight other callers return immediately and the loop
///   waits for completion (it is re-planned when the load ends) instead of polling.
/// * Any state change (load start/end, stop, start) re-plans the loop, cancelling its old sleep. A
///   stale sleep that still returns is recognised by its plan token and causes no request.
/// * The loop only runs while there is demand (`setDemand`) so a backgrounded, silent app makes
///   no scheduled requests. Sleeping tasks do not run while the process is suspended; event-driven
///   reactivation calls `refreshIfDue`, which re-checks real time.
///
/// Clock, sleep and fetch are injected so the behaviour is deterministic under test.
@MainActor
public final class ScheduleRefreshController {
    public enum Outcome: Sendable { case success, failure, cancelled }

    /// Reasons the schedule should keep refreshing on its own.
    public struct Demand: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// A scene is active (iPhone, iPad, Mac window).
        public static let foreground = Demand(rawValue: 1 << 0)
        /// Audio is loading or playing (may continue in the background).
        public static let playback = Demand(rawValue: 1 << 1)
        /// A CarPlay session is connected.
        public static let carPlay = Demand(rawValue: 1 << 2)
    }

    /// Holds the tasks so they are cancelled when the controller goes away. The loop's closure
    /// never references this box (or the controller strongly), so there is no retain cycle.
    private final class TaskBox: @unchecked Sendable {
        var loop: Task<Void, Never>?
        var sleep: Task<Void, Error>?
        deinit {
            loop?.cancel()
            sleep?.cancel()
        }
    }

    private let now: @MainActor () -> Date
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private let schedule: @MainActor () -> KXSFSchedule
    private let fetch: @MainActor () async -> Outcome
    private let box = TaskBox()

    public private(set) var lastSuccess: Date?
    public private(set) var lastAttempt: Date?
    public private(set) var consecutiveFailures = 0
    public private(set) var isLoopRunning = false
    private var isRefreshing = false
    private var receivedAt: Date?
    private var runID = 0
    private var planToken = 0
    private var demand: Demand = []
    private var activeScenes: Set<AnyHashable> = []

    public init(
        now: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        schedule: @escaping @MainActor () -> KXSFSchedule,
        fetch: @escaping @MainActor () async -> Outcome
    ) {
        self.now = now
        self.sleep = sleep
        self.schedule = schedule
        self.fetch = fetch
    }

    // MARK: Events

    /// Refreshes only if due (first load, boundary crossed, fallback elapsed, clock moved back),
    /// and never inside a failure backoff window. Returns immediately if a load is in flight.
    public func refreshIfDue() async {
        await refreshIfDue(fromRun: nil)
    }

    /// Call from the fetch as soon as the schedule response has been received, before slow
    /// follow-up work (host enrichment). The 15-minute clock then tracks receipt time rather than
    /// the end of a fan-out that may cross a show boundary.
    public func noteScheduleReceived() {
        receivedAt = now()
    }

    /// Adds or removes a reason to keep refreshing automatically; the loop runs while any remain.
    public func setDemand(_ reason: Demand, active: Bool) {
        if active { demand.insert(reason) } else { demand.remove(reason) }
        if demand.isEmpty { stop() } else { start() }
    }

    /// Registers or unregisters one scene (identity-keyed) as actively in the foreground. The
    /// `.foreground` demand holds while *any* scene is registered, so an inactive iPad scene
    /// cannot clear it for another active one. Idempotent: repeated activation, duplicate
    /// deactivation, and teardown of a scene that never activated (or already deactivated) are
    /// safe no-ops, so event ordering cannot underflow or double count.
    public func setSceneActive(_ scene: AnyHashable, active: Bool) {
        if active { activeScenes.insert(scene) } else { activeScenes.remove(scene) }
        setDemand(.foreground, active: !activeScenes.isEmpty)
    }

    /// Whether any scene is currently registered active.
    public var hasActiveScene: Bool { !activeScenes.isEmpty }

    /// Maps the audio state to the `.playback` demand (loading/playing keep the timer alive even
    /// with no window or in the background; idle/failed release it).
    public func setPlaybackState(_ state: PlaybackState) {
        setDemand(.playback, active: state.keepsScheduleRefreshing)
    }

    // MARK: Loop

    public func start() {
        guard !isLoopRunning else { return }
        isLoopRunning = true
        runID += 1
        let run = runID
        box.loop = Task { [weak self] in
            while !Task.isCancelled {
                // `self` is only held while planning/attempting, never across the sleep.
                guard let sleeper = self?.beginSleep(run: run) else { return }
                let completed: Bool = await withTaskCancellationHandler {
                    (try? await sleeper.task.value) != nil
                } onCancel: {
                    sleeper.task.cancel()
                }
                guard !Task.isCancelled, let self, self.runID == run else { return }
                // A replanned (or cancelled-but-returned) sleep must not cause a request.
                guard completed, self.planToken == sleeper.token else { continue }
                await self.refreshIfDue(fromRun: run)
            }
        }
        replan()
    }

    public func stop() {
        guard isLoopRunning else { return }
        isLoopRunning = false
        runID += 1
        planToken += 1
        box.loop?.cancel()
        box.sleep?.cancel()
        box.sleep = nil
    }

    /// Test support: suspends until the most recent loop task has actually finished
    /// (including any fetch it was suspended in).
    func waitUntilStopped() async {
        await box.loop?.value
    }

    // MARK: Planning

    /// Discards the current sleep so the loop plans again from the real state.
    private func replan() {
        planToken += 1
        box.sleep?.cancel()
        box.sleep = nil
    }

    private func beginSleep(run: Int) -> (task: Task<Void, Error>, token: Int)? {
        guard isLoopRunning, run == runID else { return nil }
        let wait = secondsUntilNextWake()
        let sleep = self.sleep
        let task = Task { try await sleep(wait) }
        box.sleep = task
        return (task, planToken)
    }

    private func secondsUntilNextWake() -> TimeInterval {
        // A load in flight re-plans the loop when it ends; this is only an upper bound.
        if isRefreshing { return ScheduleRefreshPlanner.fallbackInterval }
        let current = now()
        normalizeClock(current)
        let wake = ScheduleRefreshPlanner.nextWake(
            schedule: schedule(),
            lastSuccess: lastSuccess,
            lastAttempt: lastAttempt,
            consecutiveFailures: consecutiveFailures,
            now: current
        )
        return max(wake.timeIntervalSince(current), ScheduleRefreshPlanner.minimumSleep)
    }

    /// An attempt "in the future" means the clock moved back; re-base so backoff stays bounded.
    private func normalizeClock(_ current: Date) {
        if let lastAttempt, lastAttempt > current { self.lastAttempt = current }
    }

    // MARK: Attempts

    private func refreshIfDue(fromRun run: Int?) async {
        let current = now()
        normalizeClock(current)
        guard ScheduleRefreshPlanner.isDue(
            schedule: schedule(),
            lastSuccess: lastSuccess,
            lastAttempt: lastAttempt,
            consecutiveFailures: consecutiveFailures,
            now: current
        ) else { return }
        await attempt(fromRun: run)
    }

    private func attempt(fromRun run: Int?) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        receivedAt = nil
        lastAttempt = now()
        replan()
        let outcome = await fetch()
        isRefreshing = false
        // A loop that was stopped while this fetch was suspended must not leave stale bookkeeping.
        let loopWasStopped = run != nil && run != runID
        switch outcome {
        case .success:
            // The data really arrived, so remember it — timed from receipt, not fan-out end.
            lastSuccess = receivedAt ?? now()
            consecutiveFailures = 0
        case .failure:
            if !loopWasStopped { consecutiveFailures += 1 }
        case .cancelled:
            break
        }
        receivedAt = nil
        replan()
    }
}
