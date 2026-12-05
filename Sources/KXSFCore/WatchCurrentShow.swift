import Foundation

/// What the watch app knows about the current show. There is deliberately no "last known"
/// case: when the official schedule cannot be read, the watch says so instead of showing a
/// show that may no longer be on air.
public enum WatchShowStatus: Equatable, Sendable {
    case loading
    case onAir(String)
    /// The schedule loaded but no entry is marked "now playing" and the official time
    /// ranges do not identify exactly one show.
    case notListed
    /// The schedule could not be fetched or understood.
    case unavailable

    public var displayText: String {
        switch self {
        case .loading: "Checking show…"
        case .onAir(let name): name
        case .notListed: "Show not listed"
        case .unavailable: "Show unavailable"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .loading: "Checking the current show"
        case .onAir(let name): "On air: \(name)"
        case .notListed: "The current show is not listed"
        case .unavailable: "The current show is unavailable"
        }
    }
}

/// What the watch status card shows: the current show's name, its own official artwork and,
/// when the official schedule supplies them, its host and time range. `artworkURL`, `hostName`
/// and `timeRange` are non-nil only for an identified on-air show; otherwise the view shows a
/// neutral placeholder, never a made-up show image, host or time.
public struct WatchShowPresentation: Equatable, Sendable {
    public let status: WatchShowStatus
    public let artworkURL: URL?
    /// Host from the schedule entry, trimmed, and nil when blank or already part of the title.
    public let hostName: String?
    /// Official time range text, trimmed; nil when blank.
    public let timeRange: String?

    public init(status: WatchShowStatus, artworkURL: URL? = nil, hostName: String? = nil, timeRange: String? = nil) {
        self.status = status
        // Artwork and metadata only ever belong to an identified show.
        guard case .onAir(let name) = status else {
            self.artworkURL = nil
            self.hostName = nil
            self.timeRange = nil
            return
        }
        self.artworkURL = artworkURL
        let host = hostName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.hostName = (host?.isEmpty ?? true)
            ? nil
            : KXSFHTMLText.preferredHostName(showTitle: name, candidateHost: host)
        let time = timeRange.map { KXSFTimeRangeParser.displayText($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        self.timeRange = (time?.isEmpty ?? true) ? nil : time
    }

    public init(show: KXSFShow) {
        self.init(status: .onAir(show.name), artworkURL: show.artworkURL,
                  hostName: show.hostName, timeRange: show.timeRange)
    }

    /// Byline text ("with <host>") or nil.
    public var bylineText: String? { hostName.map { "with \($0)" } }

    /// Host and time for the card, only while the card is showing this show's verified
    /// artwork + title pair. The station fallback never carries show metadata.
    public func metadata(for card: WatchCardContent) -> (hostName: String?, timeRange: String?) {
        guard case .show = card else { return (nil, nil) }
        return (hostName, timeRange)
    }

    /// Spoken metadata, e.g. "with Sam Host, 6 to 10 AM"; empty when none.
    public func metadataAccessibilityLabel(for card: WatchCardContent) -> String {
        let meta = metadata(for: card)
        return [meta.hostName.map { "with \($0)" }, meta.timeRange].compactMap { $0 }.joined(separator: ", ")
    }

    public static let loading = WatchShowPresentation(status: .loading)
    public static let notListed = WatchShowPresentation(status: .notListed)
    public static let unavailable = WatchShowPresentation(status: .unavailable)

    /// The only text on the card.
    public var title: String { status.displayText }

    /// Describes the show artwork for VoiceOver; no status wording. Empty when the image is
    /// only a placeholder, so the view hides it instead of announcing a made-up image.
    public var artworkAccessibilityLabel: String {
        if case .onAir(let name) = status, artworkURL != nil { return "\(name) artwork" }
        return ""
    }

    /// Spoken for the title: the show's name alone, or the honest fallback sentence.
    public var accessibilityLabel: String {
        if case .onAir(let name) = status { return name }
        return status.accessibilityLabel
    }
}

/// Result of fetching and decoding the current show's artwork.
public enum WatchArtworkLoad: Equatable, Sendable {
    case loading
    case loaded
    case failed
}

/// What the watch info card actually displays. Either the verified show's own artwork and
/// title together, or the official station logo and "KXSF" together; never a mix.
public enum WatchCardContent: Equatable, Sendable {
    case station
    case show(title: String, artworkURL: URL)

    /// The only station name the fallback shows.
    public static let stationName = "KXSF"

    public var title: String {
        switch self {
        case .station: Self.stationName
        case .show(let title, _): title
        }
    }

    /// Spoken for the card's text: the displayed title only, matching what is on screen.
    public var accessibilityLabel: String { title }

    /// Describes the artwork actually displayed (the station logo or the show artwork).
    public var artworkAccessibilityLabel: String {
        switch self {
        case .station: "KXSF logo"
        case .show(let title, _): "\(title) artwork"
        }
    }
}

extension WatchShowPresentation {
    /// The show's artwork and title are shown together only when the show is verified, has
    /// artwork, and that artwork has actually loaded. Everything else (no title, no artwork,
    /// still loading, request or decode failure) shows the station logo and "KXSF", so the
    /// logo is never paired with a show title and a title never appears over a stand-in.
    public func card(artwork: WatchArtworkLoad) -> WatchCardContent {
        guard case .onAir(let name) = status, !name.isEmpty,
              let artworkURL, artwork == .loaded
        else { return .station }
        return .show(title: name, artworkURL: artworkURL)
    }

    /// The URL the card should try to load, or nil when the station fallback is final.
    public var artworkToLoad: URL? {
        if case .onAir(let name) = status, !name.isEmpty { return artworkURL }
        return nil
    }
}

/// Fetches the show artwork through injected seams so success, request failure and decode
/// failure are testable without a network. Any failure leaves the station fallback in place.
@MainActor
public final class WatchArtworkModel {
    public private(set) var url: URL?
    public private(set) var load: WatchArtworkLoad = .loading
    /// Verified image bytes for the current `url` once `load == .loaded`.
    public private(set) var data: Data?
    public var onChange: (@MainActor () -> Void)?

    private let fetch: @Sendable (URL) async throws -> Data
    private let canDecode: @Sendable (Data) -> Bool

    public init(
        fetch: @escaping @Sendable (URL) async throws -> Data,
        canDecode: @escaping @Sendable (Data) -> Bool
    ) {
        self.fetch = fetch
        self.canDecode = canDecode
    }

    /// Starts loading for `url` (nil resets to the final fallback). A change of URL drops
    /// the previous image immediately, so another show's artwork is never kept.
    ///
    /// The load runs in a task owned by this model, so cancelling a caller never cancels or
    /// strands it. Repeating the URL already loading (or loaded) joins that load instead of
    /// restarting it; a failed URL is retried. Only the newest request may publish a result.
    public func setURL(_ newURL: URL?) async {
        if newURL == url, newURL == nil || load != .failed {
            await inFlight?.value
            return
        }
        inFlight?.cancel()
        inFlight = nil
        generation += 1
        let token = generation
        url = newURL
        data = nil
        guard let target = newURL else {
            load = .failed
            onChange?()
            return
        }
        load = .loading
        onChange?()
        let fetch = fetch
        let canDecode = canDecode
        let task = Task { [weak self] in
            var bytes: Data?
            var failed = false
            do { bytes = try await fetch(target) } catch { failed = true }
            guard let self, self.generation == token else { return }
            self.inFlight = nil
            if !failed, let bytes, canDecode(bytes) {
                self.data = bytes
                self.load = .loaded
            } else {
                self.load = .failed
            }
            self.onChange?()
        }
        inFlight = task
        await task.value
    }

    private var generation = 0
    private var inFlight: Task<Void, Never>?
}

public enum WatchCurrentShowResolver {
    /// Official schedule page, the same source the iPhone and Mac apps read.
    public static let scheduleURL = URL(string: "https://kxsf.fm/schedule-shows/")!

    /// Reuses `KXSFScheduleParser`. An empty parse means the page was not a schedule
    /// (outage page, layout change), which is `unavailable`, not "no show".
    ///
    /// Selection order: (1) the entry the site marks "now playing"; (2) only when the page
    /// has no marker at all, the single show whose official range (station time,
    /// America/Los_Angeles, start inclusive, end exclusive) contains `date`, per
    /// `KXSFUpNext.unambiguousCurrentOccurrence`. Overlaps, unreadable or start-only
    /// ranges yield `notListed`.
    public static func status(inScheduleHTML html: String, at date: Date = Date()) -> WatchShowStatus {
        presentation(inScheduleHTML: html, at: date).status
    }

    /// Same selection as `status(inScheduleHTML:at:)`, plus the identified show's own official
    /// artwork URL. Nothing is fetched here, and artwork is never taken from any show other
    /// than the one selected.
    public static func presentation(inScheduleHTML html: String, at date: Date = Date()) -> WatchShowPresentation {
        presentation(in: KXSFScheduleParser.schedule(in: html), at: date)
    }

    /// Presentation and diagnosis from one already-parsed schedule, so a refresh parses the page
    /// once. Identical to `presentation(inScheduleHTML:at:)` / `diagnosis(inScheduleHTML:at:)`.
    public static func resolution(
        in schedule: KXSFSchedule, at date: Date
    ) -> (presentation: WatchShowPresentation, diagnosis: WatchScheduleDiagnosis) {
        let presentation = presentation(in: schedule, at: date)
        return (presentation, diagnosis(in: schedule, presentation: presentation, at: date))
    }

    static func presentation(in schedule: KXSFSchedule, at date: Date) -> WatchShowPresentation {
        guard !schedule.shows.isEmpty else { return .unavailable }
        if let show = selectedShow(in: schedule, at: date) { return WatchShowPresentation(show: show) }
        return .notListed
    }

    /// The show `presentation(in:at:)` identifies, or nil when none is identified.
    public static func selectedShow(in schedule: KXSFSchedule, at date: Date) -> KXSFShow? {
        guard !schedule.shows.isEmpty else { return nil }
        let marked = schedule.shows.filter(\.isNowPlaying)
        if let first = marked.first {
            // A marker whose own range is equal-endpoint ("2 PM - 2 PM") is only as trustworthy as
            // the site's cache. Such a marker yields to a different show the official clock
            // places on air unambiguously.
            let trusted = marked.filter { !KXSFTimeRangeParser.hasEqualEndpoints($0.timeRange) }
            // A marker with a fully readable range is stale when none of its occurrences (today's,
            // or yesterday's overnight one; start inclusive, end exclusive) contains `date`. Then
            // the marker is dropped and only a single unambiguous clock match may replace it, else
            // there is no program. Unreadable/start-only ranges cannot prove staleness and keep
            // the marker; so does a same-day marker whose start is still ahead.
            if let live = trusted.first(where: { !markerIsStale($0, at: date) }) {
                return live.name.isEmpty ? nil : live
            }
            let marker = trusted.isEmpty ? first : nil
            if let occurrence = KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: date),
               !occurrence.show.name.isEmpty,
               !(marker.map { occurrence.show.day == $0.day && occurrence.show.id == $0.id } ?? false) {
                return occurrence.show
            }
            guard let marker else { return nil }
            return marker.name.isEmpty ? nil : marker
        }
        if let occurrence = KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: date),
           !occurrence.show.name.isEmpty {
            return occurrence.show
        }
        return nil
    }

    /// True only when `show` has a fully readable range and no occurrence of it (today's, or
    /// yesterday's overnight one) contains `date`, and it is not a same-day show still to start.
    /// Station calendar and wall-clock resolution, so DST nights and weekday rollover are exact.
    static func markerIsStale(_ show: KXSFShow, at date: Date) -> Bool {
        guard let range = KXSFTimeRangeParser.parse(show.timeRange) else { return false }
        let calendar = KXSFStationClock.calendar
        let today = calendar.startOfDay(for: date)
        func wall(_ day: Date, _ minute: Int, plusDays: Int) -> Date? {
            guard let base = calendar.date(byAdding: .day, value: plusDays, to: day) else { return nil }
            var parts = calendar.dateComponents([.year, .month, .day], from: base)
            parts.hour = minute / 60
            parts.minute = minute % 60
            return calendar.date(from: parts)
        }
        var startsLaterToday = false
        for offset in [-1, 0] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  KXSFStationClock.weekday(of: day) == show.day,
                  let start = wall(day, range.startMinute, plusDays: 0),
                  let end = wall(day, range.endMinute, plusDays: range.crossesMidnight ? 1 : 0),
                  end > start else { continue }
            if start <= date && date < end { return false }
            if offset == 0 && start > date { startsLaterToday = true }
        }
        return !startsLaterToday
    }

    /// Why `status(inScheduleHTML:at:)` answered what it did, as counts and flags only (no
    /// show names), so a "Show not listed" result on a real capture can be explained without
    /// guessing. Pure: it never changes the answer.
    public static func diagnosis(inScheduleHTML html: String, at date: Date = Date()) -> WatchScheduleDiagnosis {
        let schedule = KXSFScheduleParser.schedule(in: html)
        return diagnosis(in: schedule, presentation: presentation(in: schedule, at: date), at: date)
    }

    private static func diagnosis(
        in schedule: KXSFSchedule, presentation: WatchShowPresentation, at date: Date
    ) -> WatchScheduleDiagnosis {
        var full = 0, startOnly = 0, unreadable = 0
        for show in schedule.shows {
            if KXSFTimeRangeParser.parse(show.timeRange) != nil { full += 1 }
            else if KXSFTimeRangeParser.parseStart(show.timeRange) != nil { startOnly += 1 }
            else { unreadable += 1 }
        }
        return WatchScheduleDiagnosis(
            showCount: schedule.shows.count,
            markedNowPlayingCount: schedule.shows.filter(\.isNowPlaying).count,
            fullRangeCount: full,
            startOnlyRangeCount: startOnly,
            unreadableRangeCount: unreadable,
            clockPlacesAShowOnAir: KXSFUpNext.currentOccurrence(in: schedule, at: date) != nil,
            clockPlacesExactlyOneShowOnAir: KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: date) != nil,
            stationWeekday: KXSFStationClock.weekday(of: date),
            result: presentation.status
        )
    }
}

extension KXSFSchedule {
    /// The current show using the same rule as the watch: the site's "now playing" entry, or,
    /// only when the page has no marker at all, the single show the official clock places on
    /// air. Never guesses on overlaps or unreadable ranges, and never invents host/artwork.
    public func currentShow(at date: Date) -> KXSFShow? {
        WatchCurrentShowResolver.selectedShow(in: self, at: date)
    }

    /// Like `currentShow` (the site's marker, no clock fallback when nothing is marked), except
    /// that a marker with an equal-endpoint range ("2 PM - 2 PM") yields to a different show the
    /// official clock places on air unambiguously. Use for surfaces that read the marker.
    public func markedShow(at date: Date) -> KXSFShow? {
        shows.contains(where: \.isNowPlaying) ? currentShow(at: date) : nil
    }

    /// A copy whose only "now playing" flag is on `show` (matched by weekday and detail URL), or
    /// no flag at all when `show` is nil. Surfaces that read the marker (`markedShow`: Now
    /// Playing, CarPlay, artwork, Live Activity, Mac) then agree with the one resolved show,
    /// including a clock-resolved show on a page with no marker, and show nothing for a saved
    /// copy. No metadata is added or changed.
    public func presenting(_ show: KXSFShow?) -> KXSFSchedule {
        KXSFSchedule(sections: sections.map { section in
            KXSFScheduleSection(day: section.day, shows: section.shows.map { entry in
                let flagged = show.map { $0.day == entry.day && $0.id == entry.id } ?? false
                guard entry.isNowPlaying != flagged else { return entry }
                return KXSFShow(day: entry.day, name: entry.name, timeRange: entry.timeRange,
                                detailURL: entry.detailURL, artworkURL: entry.artworkURL,
                                hostName: entry.hostName, isNowPlaying: flagged)
            })
        })
    }

    /// When the resolved current show should next be re-evaluated purely from the clock: the next
    /// known show start/end (no network needed), never later than `ScheduleRefreshPlanner.fallbackInterval`
    /// and never sooner than `minimumSleep`, so it can neither stall nor spin.
    public func nextPresentationCheck(after date: Date) -> Date {
        let cap = date.addingTimeInterval(ScheduleRefreshPlanner.fallbackInterval)
        let boundary = ScheduleRefreshPlanner.nextBoundary(in: self, after: date) ?? cap
        return max(min(boundary, cap), date.addingTimeInterval(ScheduleRefreshPlanner.minimumSleep))
    }
}

public struct WatchScheduleDiagnosis: Equatable, Sendable {
    public let showCount: Int
    public let markedNowPlayingCount: Int
    public let fullRangeCount: Int
    public let startOnlyRangeCount: Int
    public let unreadableRangeCount: Int
    public let clockPlacesAShowOnAir: Bool
    public let clockPlacesExactlyOneShowOnAir: Bool
    public let stationWeekday: KXSFWeekday
    public let result: WatchShowStatus

    /// One line for logs: counts and flags only.
    public var summary: String {
        "shows=\(showCount) marked=\(markedNowPlayingCount) full=\(fullRangeCount) startOnly=\(startOnlyRangeCount) unreadable=\(unreadableRangeCount) clockAny=\(clockPlacesAShowOnAir) clockExactlyOne=\(clockPlacesExactlyOneShowOnAir) day=\(stationWeekday.rawValue)"
    }
}

/// Loads the current show through an injected fetch so the selection and failure behavior
/// are testable without a network.
@MainActor
public final class WatchCurrentShowModel {
    public private(set) var presentation: WatchShowPresentation = .loading {
        didSet { if oldValue != presentation { onChange?(presentation) } }
    }
    public var status: WatchShowStatus { presentation.status }
    /// Counts-only explanation of the latest successful parse; nil until one succeeds.
    public private(set) var lastDiagnosis: WatchScheduleDiagnosis?
    public var onChange: (@MainActor (WatchShowPresentation) -> Void)?

    private let fetchHTML: @Sendable () async throws -> String
    private let now: @Sendable () -> Date
    private let parse: @Sendable (String) -> KXSFSchedule
    private var isRefreshing = false

    /// Optional detail-page fetch used only to learn the current show's host when the schedule
    /// entry has none. nil (the default) means no enrichment and no extra requests.
    private let fetchDetailHTML: (@Sendable (URL) async throws -> String)?
    /// Minimum wait before asking again about a detail page that failed or had no host.
    private let retryInterval: TimeInterval

    /// Detail page of the currently identified show (only while on air).
    private var currentDetailURL: URL?
    /// Single-entry cache for the current show's detail page. `host` nil = failed or no host.
    private var lookup: (url: URL, host: String?, at: Date)?
    private var enrichmentTask: Task<Void, Never>?
    private var enrichmentToken = 0

    public init(
        fetchHTML: @escaping @Sendable () async throws -> String,
        now: @escaping @Sendable () -> Date = { Date() },
        parse: @escaping @Sendable (String) -> KXSFSchedule = { KXSFScheduleParser.schedule(in: $0) },
        fetchDetailHTML: (@Sendable (URL) async throws -> String)? = nil,
        retryInterval: TimeInterval = 30 * 60
    ) {
        self.fetchHTML = fetchHTML
        self.now = now
        self.parse = parse
        self.fetchDetailHTML = fetchDetailHTML
        self.retryInterval = retryInterval
    }

    /// Waits for any in-flight host lookup (used by tests).
    public func waitForHostEnrichment() async {
        await enrichmentTask?.value
    }

    private func cancelEnrichment() {
        enrichmentTask?.cancel()
        enrichmentTask = nil
        enrichmentToken += 1
    }

    /// Publishes a freshly resolved presentation, keeping a host already learned for the same
    /// show, and starts a lookup only when the host is unknown.
    private func publish(_ resolved: WatchShowPresentation, detailURL: URL?) {
        let sameShow = resolved.status == presentation.status && detailURL == currentDetailURL
        var next = resolved
        if case .onAir = resolved.status, resolved.hostName == nil,
           let detailURL, let lookup, lookup.url == detailURL, let host = lookup.host {
            next = Self.withHost(host, on: resolved)
        }
        if !sameShow || next.hostName != nil { cancelEnrichment() }
        currentDetailURL = detailURL
        presentation = next
        if case .onAir = next.status { startEnrichmentIfNeeded(for: next, detailURL: detailURL) }
    }

    private static func withHost(_ host: String, on base: WatchShowPresentation) -> WatchShowPresentation {
        WatchShowPresentation(status: base.status, artworkURL: base.artworkURL,
                              hostName: host, timeRange: base.timeRange)
    }

    private func startEnrichmentIfNeeded(for base: WatchShowPresentation, detailURL: URL?) {
        guard let fetchDetailHTML, base.hostName == nil, let url = detailURL,
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false
        else { return }
        let current = now()
        if let lookup, lookup.url == url, current.timeIntervalSince(lookup.at) < retryInterval { return }
        // A lookup for this same show is already running.
        if enrichmentTask != nil { return }
        enrichmentToken += 1
        let token = enrichmentToken
        enrichmentTask = Task { [weak self] in
            var host: String?
            do {
                let html = try await fetchDetailHTML(url)
                try Task.checkCancellation()
                host = KXSFShowDetailParser.hostName(in: html)
            } catch is CancellationError {
                return
            } catch {
                host = nil
            }
            guard let self, !Task.isCancelled, token == self.enrichmentToken,
                  self.currentDetailURL == url, self.presentation.status == base.status
            else { return }
            self.enrichmentTask = nil
            self.lookup = (url, host, self.now())
            if let host, self.presentation.hostName == nil {
                self.presentation = Self.withHost(host, on: self.presentation)
            }
        }
    }

    /// Fetches the schedule. A failure replaces any earlier show with `unavailable`;
    /// cancellation (the view went away) leaves the status untouched.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        if case .onAir = status {} else { presentation = .loading }

        do {
            let html = try await fetchHTML()
            try Task.checkCancellation()
            let date = now()
            // One parse, off the main actor; both results come from the same parsed schedule.
            let parse = parse
            let resolved = await Task.detached { () -> (WatchShowPresentation, WatchScheduleDiagnosis, URL?) in
                let schedule = parse(html)
                let result = WatchCurrentShowResolver.resolution(in: schedule, at: date)
                let url = WatchCurrentShowResolver.selectedShow(in: schedule, at: date)?.detailURL
                return (result.presentation, result.diagnosis, url)
            }.value
            try Task.checkCancellation()
            lastDiagnosis = resolved.1
            publish(resolved.0, detailURL: resolved.2)
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            cancelEnrichment()
            currentDetailURL = nil
            presentation = .unavailable
        }
    }
}
