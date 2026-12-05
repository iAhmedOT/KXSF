import Combine
import Foundation
import KXSFCore

@MainActor
final class LiveShowStore: ObservableObject {
    nonisolated private static let scheduleURL = URL(string: "https://kxsf.fm/schedule-shows/")!
    nonisolated private static let youTubeVideosURL = URL(string: "https://www.youtube.com/@kxsfradio/videos")!
    nonisolated private static let userAgent = "KXSF/2.0 (iOS)"
    nonisolated private static let youTubeUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    nonisolated private static let refreshInterval: TimeInterval = 15 * 60
    nonisolated private static let hostRequestLimit = 5
    nonisolated private static let uploadLimit = 12
    nonisolated private static let uploadsCacheKey = "kxsf.live.last-known-good-uploads.v1"
    nonisolated private static let scheduleCacheKey = "kxsf.live.last-known-good-schedule.v1"

    @Published private(set) var schedule = KXSFSchedule(sections: []) {
        didSet { updatePresentation() }
    }
    @Published private(set) var uploads: [KXSFYouTubeUpload] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingUploads = false
    @Published private(set) var didFailToLoad = false {
        didSet { if didFailToLoad != oldValue { updatePresentation() } }
    }
    /// Fetch time of the stored schedule currently shown, or nil once a live fetch succeeded.
    /// While set, the schedule is for browsing only: no show is reported as on air.
    @Published private(set) var savedScheduleDate: Date? {
        didSet { updatePresentation() }
    }
    var isShowingSavedSchedule: Bool { savedScheduleDate != nil }
    /// True once the first refresh has been requested (it does not mean it succeeded).
    @Published private(set) var hasStartedInitialRefresh = false

    private var lastUploadsRefresh: Date?
    private var scheduleFetchedAt = Date()
    /// Found hosts plus a bounded (1 h) memory of pages confirmed to name no host.
    private var hostLookups = KXSFShowHostLookupCache()
    private var refreshController: ScheduleRefreshController!

    init() {
        refreshController = ScheduleRefreshController(
            schedule: { [weak self] in self?.schedule ?? KXSFSchedule(sections: []) },
            fetch: { [weak self] in await self?.performScheduleRefresh() ?? .cancelled }
        )
        if let data = UserDefaults.standard.data(forKey: Self.uploadsCacheKey),
           let cached = try? JSONDecoder().decode([KXSFYouTubeUpload].self, from: data) {
            uploads = Array(cached.prefix(Self.uploadLimit))
        }
        if let data = UserDefaults.standard.data(forKey: Self.scheduleCacheKey),
           let restored = KXSFScheduleCacheEnvelope.restoreSchedule(from: data) {
            schedule = restored.schedule
            savedScheduleDate = restored.fetchedAt
        }
        updatePresentation()
    }

    /// The one resolved on-air show every surface (Listen, Now Playing, CarPlay, Live Activity,
    /// artwork, Mac) reads: the site's non-stale "now playing" entry, or the one show the official
    /// clock places on air; nil otherwise (and always nil for a restored saved copy), so the UI
    /// stays truthful. Re-evaluated from the clock at show boundaries, not only on network success.
    @Published private(set) var currentShow: KXSFShow?
    /// True only for a proven gap in a recently loaded live schedule (never loading, outage,
    /// empty or restored saved data). Drives the "KXSF Rewind" Listen presentation.
    @Published private(set) var isRewindGap = false
    /// Receipt time of the last successful live fetch in this process; nil until one succeeds.
    private var liveFetchedAt: Date?
    /// Outcome of the last COMPLETED live refresh. Unlike `didFailToLoad` it is not cleared when a
    /// retry starts, so a failure keeps Rewind off until a retry succeeds, and a cancelled refresh
    /// keeps the previous outcome. Plain stored property: no Combine sink, no reentrance.
    private var lastCompletedRefreshFailed = false
    var showName: String? { currentShow?.name }

    /// The schedule with only `currentShow` flagged, for consumers that read the marker.
    var presentedSchedule: KXSFSchedule { schedule.presenting(currentShow) }

    private var presentationTask: Task<Void, Never>?

    /// Recomputes `currentShow` from the injected clock (publishes only on change) and re-arms the
    /// boundary timer.
    func updatePresentation(now: Date = Date()) {
        let resolved = isShowingSavedSchedule ? nil : schedule.currentShow(at: now)
        if resolved != currentShow { currentShow = resolved }
        // Station-brand "KXSF Rewind" presentation: only for a recent successful LIVE load with a
        // proven gap (see `KXSFRewindPolicy`). Presentation only; no show or metadata is created.
        let rewind = KXSFRewindPolicy.isEligible(
            schedule: schedule, isSavedCopy: isShowingSavedSchedule, liveFetchedAt: liveFetchedAt,
            lastRefreshFailed: didFailToLoad || lastCompletedRefreshFailed, currentShow: resolved, now: now)
        if rewind != isRewindGap { isRewindGap = rewind }
        armPresentationTimer(now: now)
    }

    /// One sleeping task, only while something demands live data (active scene, playback, CarPlay).
    /// It wakes at the next known show boundary (at most every 15 minutes), re-resolves from the
    /// clock, and re-arms. With no demand nothing runs; reactivation calls `updatePresentation`.
    private func armPresentationTimer(now: Date) {
        presentationTask?.cancel()
        presentationTask = nil
        guard refreshController?.isLoopRunning == true else { return }
        let delay = max(schedule.nextPresentationCheck(after: now).timeIntervalSince(now), 1)
        presentationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.updatePresentation()
        }
    }

    /// Event-driven refresh (scene active, CarPlay connect, manual). Runs only when due: first
    /// load, a show boundary passed since the last success, the 15-minute fallback elapsed, or the
    /// clock moved backwards — and never inside a failure-backoff window. Concurrent loads are
    /// coalesced by the controller. The website stays the source of truth; failures keep the
    /// last-known-good schedule. This does not start the timer loop; see `setRefreshDemand`.
    func refresh() async {
        hasStartedInitialRefresh = true
        await refreshController.refreshIfDue()
    }

    /// Declares why the schedule should keep refreshing by itself (boundary/fallback/backoff
    /// timer): an active scene, audio loading/playing, or a connected CarPlay session. With no
    /// reason left the timer stops, so a backgrounded, silent app makes no scheduled requests.
    func setRefreshDemand(_ reason: ScheduleRefreshController.Demand, active: Bool) {
        refreshController.setDemand(reason, active: active)
        updatePresentation()
    }

    /// Identity-keyed foreground registration (one id per scene/app); see
    /// `ScheduleRefreshController.setSceneActive`.
    func setSceneActive(_ scene: AnyHashable, active: Bool) {
        refreshController.setSceneActive(scene, active: active)
        updatePresentation()
    }

    func setPlaybackState(_ state: PlaybackState) {
        refreshController.setPlaybackState(state)
        updatePresentation()
    }

    private func performScheduleRefresh() async -> ScheduleRefreshController.Outcome {
        // The controller guarantees a single load at a time.
        isLoading = true
        didFailToLoad = false
        defer { isLoading = false }

        do {
            let parsedSchedule = try await Self.loadSchedule()
            // A stopped/cancelled loop must not publish a result nobody is waiting for.
            guard !Task.isCancelled else { return .cancelled }
            guard !parsedSchedule.shows.isEmpty else {
                markRefreshFailed()
                return .failure
            }
            // Time the success from receipt, not from the end of the host fan-out below.
            refreshController.noteScheduleReceived()
            scheduleFetchedAt = Date()
            liveFetchedAt = scheduleFetchedAt
            schedule = parsedSchedule
            savedScheduleDate = nil
            lastCompletedRefreshFailed = false
            updatePresentation()
            persistSchedule()
            await refreshShowHosts()
            persistSchedule()
            return .success
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return .cancelled
            }
            markRefreshFailed()
            return .failure
        }
    }

    /// Failure/empty result: record it and republish Rewind eligibility explicitly (one bounded
    /// call; `updatePresentation` writes `@Published` values only when they change).
    private func markRefreshFailed() {
        lastCompletedRefreshFailed = true
        didFailToLoad = true
        updatePresentation()
    }

    /// Saves only a non-empty live schedule (the envelope refuses an empty one) and never the
    /// site's now-playing flag. Failed or empty fetches never reach this, so the old copy stays.
    private func persistSchedule() {
        guard savedScheduleDate == nil,
              let data = KXSFScheduleCacheEnvelope(schedule: schedule, fetchedAt: scheduleFetchedAt)?.encoded()
        else { return }
        UserDefaults.standard.set(data, forKey: Self.scheduleCacheKey)
    }

    func refreshUploads() async {
        if let lastUploadsRefresh,
           Date().timeIntervalSince(lastUploadsRefresh) < Self.refreshInterval,
           !uploads.isEmpty {
            return
        }
        guard !isLoadingUploads else { return }
        isLoadingUploads = true
        defer { isLoadingUploads = false }

        do {
            let parsed = try await KXSFRetry.run(
                maxAttempts: 3,
                delay: { failedAttempt in
                    try await Task.sleep(for: .milliseconds(300 * failedAttempt))
                },
                operation: { _ in
                    let pageData = try await Self.fetchYouTubeVideosPage()
                    let result = await Task.detached {
                        KXSFYouTubePageParser.uploads(in: String(decoding: pageData, as: UTF8.self))
                    }.value
                    guard !result.isEmpty else { throw URLError(.cannotParseResponse) }
                    return Array(result.prefix(Self.uploadLimit))
                }
            )
            uploads = parsed
            lastUploadsRefresh = .now
            if let data = try? JSONEncoder().encode(parsed) {
                UserDefaults.standard.set(data, forKey: Self.uploadsCacheKey)
            }
        } catch {
            // Preserve the last known good official YouTube list on transient failures.
        }
    }

    private nonisolated static func fetchYouTubeVideosPage() async throws -> Data {
        var request = URLRequest(url: youTubeVideosURL)
        request.setValue(youTubeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private nonisolated static func fetch(_ url: URL, timeout: TimeInterval = 15) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private nonisolated static func loadSchedule() async throws -> KXSFSchedule {
        let data = try await fetch(scheduleURL)
        return await Task.detached {
            KXSFScheduleParser.schedule(in: String(decoding: data, as: UTF8.self))
        }.value
    }

    private func refreshShowHosts() async {
        let now = Date()
        hostLookups.prune(keeping: Set(schedule.shows.map(\.detailURL)))
        var unresolved = schedule.showsPrioritizingCurrent().filter { hostLookups.needsLookup($0.detailURL, now: now) }

        if unresolved.first?.isNowPlaying == true {
            await refreshHosts(for: [unresolved.removeFirst()])
        }

        for start in stride(from: 0, to: unresolved.count, by: Self.hostRequestLimit) {
            let end = min(start + Self.hostRequestLimit, unresolved.count)
            await refreshHosts(for: Array(unresolved[start..<end]))
        }
    }

    private func refreshHosts(for batch: [KXSFShow]) async {
        let entries = await withTaskGroup(
            of: (URL, KXSFHostLookupOutcome).self, returning: [(URL, KXSFHostLookupOutcome)].self
        ) { group in
            for show in batch {
                group.addTask {
                    do {
                        // `fetch` throws unless HTTP 200, so only a successful page reaches the parse.
                        let data = try await Self.fetch(show.detailURL, timeout: 10)
                        let host = KXSFShowDetailParser.hostName(in: String(decoding: data, as: UTF8.self))
                        let outcome: KXSFHostLookupOutcome = host.map(KXSFHostLookupOutcome.host) ?? .noHost
                        return (show.detailURL, outcome)
                    } catch {
                        // Transient (network, status, cancellation): never negative-cached.
                        return (show.detailURL, .failed)
                    }
                }
            }

            var results: [(URL, KXSFHostLookupOutcome)] = []
            for await entry in group {
                results.append(entry)
            }
            return results
        }

        let now = Date()
        for (url, outcome) in entries {
            hostLookups.record(outcome, for: url, now: now)
        }
        schedule = schedule.enrichingHosts(hostLookups.hosts)
    }
}
