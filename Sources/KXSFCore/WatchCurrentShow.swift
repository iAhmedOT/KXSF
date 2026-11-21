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

/// What the watch status card shows: the current show's name and its own official artwork,
/// nothing else (no host, time range or status wording). `artworkURL` is non-nil only for an
/// identified on-air show whose schedule entry carried artwork; otherwise the view shows a
/// neutral placeholder, never a made-up show image.
public struct WatchShowPresentation: Equatable, Sendable {
    public let status: WatchShowStatus
    public let artworkURL: URL?

    public init(status: WatchShowStatus, artworkURL: URL? = nil) {
        self.status = status
        // Artwork only ever belongs to an identified show.
        if case .onAir = status { self.artworkURL = artworkURL } else { self.artworkURL = nil }
    }

    public init(show: KXSFShow) {
        self.init(status: .onAir(show.name), artworkURL: show.artworkURL)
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
    public func setURL(_ newURL: URL?) async {
        if newURL == url, newURL == nil || load != .failed { return }
        url = newURL
        data = nil
        guard let target = newURL else {
            load = .failed
            onChange?()
            return
        }
        load = .loading
        onChange?()
        do {
            let bytes = try await fetch(target)
            try Task.checkCancellation()
            guard url == target else { return }
            if canDecode(bytes) {
                data = bytes
                load = .loaded
            } else {
                load = .failed
            }
        } catch is CancellationError {
            if url == target { url = nil; load = .loading }
            return
        } catch {
            guard url == target else { return }
            load = .failed
        }
        onChange?()
    }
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
        if schedule.shows.contains(where: \.isNowPlaying) {
            guard let show = schedule.currentShow, !show.name.isEmpty else { return .notListed }
            return WatchShowPresentation(show: show)
        }
        if let occurrence = KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: date),
           !occurrence.show.name.isEmpty {
            return WatchShowPresentation(show: occurrence.show)
        }
        return .notListed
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

    public init(
        fetchHTML: @escaping @Sendable () async throws -> String,
        now: @escaping @Sendable () -> Date = { Date() },
        parse: @escaping @Sendable (String) -> KXSFSchedule = { KXSFScheduleParser.schedule(in: $0) }
    ) {
        self.fetchHTML = fetchHTML
        self.now = now
        self.parse = parse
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
            let resolved = await Task.detached {
                WatchCurrentShowResolver.resolution(in: parse(html), at: date)
            }.value
            lastDiagnosis = resolved.diagnosis
            presentation = resolved.presentation
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            presentation = .unavailable
        }
    }
}
