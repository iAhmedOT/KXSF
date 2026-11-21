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

    @Published private(set) var schedule = KXSFSchedule(sections: [])
    @Published private(set) var uploads: [KXSFYouTubeUpload] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingUploads = false
    @Published private(set) var didFailToLoad = false
    /// True once the first refresh has been requested (it does not mean it succeeded).
    @Published private(set) var hasStartedInitialRefresh = false

    private var lastUploadsRefresh: Date?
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
    }

    var currentShow: KXSFShow? { schedule.currentShow }
    var showName: String? { currentShow?.name }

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
    }

    /// Identity-keyed foreground registration (one id per scene/app); see
    /// `ScheduleRefreshController.setSceneActive`.
    func setSceneActive(_ scene: AnyHashable, active: Bool) {
        refreshController.setSceneActive(scene, active: active)
    }

    func setPlaybackState(_ state: PlaybackState) {
        refreshController.setPlaybackState(state)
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
                didFailToLoad = true
                return .failure
            }
            // Time the success from receipt, not from the end of the host fan-out below.
            refreshController.noteScheduleReceived()
            schedule = parsedSchedule
            await refreshShowHosts()
            return .success
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return .cancelled
            }
            didFailToLoad = true
            return .failure
        }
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
