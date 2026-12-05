import Foundation

/// Platform-neutral content for the CarPlay templates. The iOS app maps this onto
/// CarPlay templates; nothing here imports CarPlay so the rules are unit-testable.
///
/// Truthfulness rules:
/// - The current show is only what the station schedule flags as on air; never invented.
/// - Upcoming shows come from `KXSFUpNext.upcoming` and are informational, not a queue.
/// - Loading/failure mirror the shared player state; nothing is claimed as playing early.
public struct CarPlayPresentation: Equatable, Sendable {
    /// Upper bound requested from `KXSFUpNext`, which only models about a week ahead, so this
    /// is not a promise of a full schedule. The list layout applies CarPlay's real caps.
    public static let unboundedUpcomingLimit = Int.max

    public enum Action: Equatable, Sendable {
        case play, cancelConnection, pause
    }

    public struct ShowLine: Equatable, Sendable {
        public let title: String
        public let detail: String
        /// This show's own artwork URL (verified HTTPS), or nil. Never borrowed from another show.
        public let artworkURL: URL?

        public init(title: String, detail: String, artworkURL: URL? = nil) {
            self.title = title
            self.detail = detail
            self.artworkURL = CarPlayArtworkPolicy.verified(artworkURL)
        }
    }

    public let action: Action
    public let errorMessage: String?
    public let currentShow: ShowLine?
    public let upcoming: [ShowLine]
    public let isScheduleLoading: Bool
    public let scheduleFailed: Bool
    /// Shown instead of an empty upcoming list; nil when there are upcoming shows.
    public let upcomingEmptyText: String?

    public init(
        state: PlaybackState,
        schedule: KXSFSchedule,
        isScheduleLoading: Bool,
        scheduleFailed: Bool,
        now: Date,
        upcomingLimit: Int = CarPlayPresentation.unboundedUpcomingLimit
    ) {
        self.isScheduleLoading = isScheduleLoading
        self.scheduleFailed = scheduleFailed

        switch state {
        case .idle:
            action = .play
            errorMessage = nil
        case .loading:
            action = .cancelConnection
            errorMessage = nil
        case .playing:
            action = .pause
            errorMessage = nil
        case .failed:
            action = .play
            errorMessage = "Stream unavailable. Try again."
        }

        currentShow = schedule.markedShow(at: now).map { show in
            ShowLine(title: show.name, detail: Self.detail(for: show), artworkURL: show.artworkURL)
        }

        let occurrences = KXSFUpNext.upcoming(in: schedule, at: now, limit: max(0, upcomingLimit))
        // The window runs about a week ahead, so a show that is not today carries its weekday
        // (from the schedule's own day heading) to keep a recurring show from reading as today.
        let today = KXSFStationClock.calendar
        upcoming = occurrences.map { occurrence in
            let isToday = today.isDate(occurrence.start, inSameDayAs: now)
            return ShowLine(
                title: occurrence.show.name,
                detail: Self.detail(for: occurrence.show, dayLabel: isToday ? nil : occurrence.show.day.rawValue),
                artworkURL: occurrence.show.artworkURL
            )
        }

        if !upcoming.isEmpty {
            upcomingEmptyText = nil
        } else if isScheduleLoading {
            upcomingEmptyText = "Loading schedule…"
        } else if scheduleFailed {
            upcomingEmptyText = "Schedule unavailable."
        } else {
            upcomingEmptyText = "Up next is unavailable right now."
        }
    }

    private static func detail(for show: KXSFShow, dayLabel: String? = nil) -> String {
        // Missing pieces are omitted, never invented.
        [dayLabel, show.hostName.map { "with \($0)" }, show.displayTimeRange]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// Which show artwork URLs CarPlay may fetch: absolute HTTPS URLs with a host and no embedded
/// credentials. Anything else is treated as "no artwork" (the station logo is shown) and never
/// triggers a network request.
public enum CarPlayArtworkPolicy {
    public static func verified(_ url: URL?) -> URL? {
        guard
            let url,
            url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty,
            url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}

/// Platform-neutral assembly of the single Listen list (CarPlay root, no tab bar): one
/// compact station row (current show; the whole row is the primary play/cancel/pause/retry
/// action, so there is always a start path while idle) followed by informational upcoming
/// shows. There is deliberately no separate status row or full-width control row. Applies the template's section and item caps so the
/// CarPlay layer never hands CarPlay more than it allows. Upcoming is truncated first; the
/// station row is always kept when any capacity exists.
public struct CarPlayListenLayout: Equatable, Sendable {
    public enum Row: Equatable, Sendable {
        /// The on-air broadcast under the `Live` header. `detail` is host/time only (nil when
        /// neither is known) and never carries playback state; a genuine failure is the one
        /// exception and replaces it with the error message. `artworkURL` is the current show's
        /// own verified URL, or nil meaning the station logo. The whole row is the primary action.
        case station(Station)
        /// Informational: disabled (dimmed) with no handler, so no tap spinner.
        case upcoming(CarPlayPresentation.ShowLine)
        /// Disabled informational row shown instead of upcoming shows. Never a show.
        case upcomingPlaceholder(String)
    }

    public struct Station: Equatable, Sendable {
        public static let fallbackTitle = "KXSF 102.5 FM"

        public let title: String
        public let detail: String?
        public let artworkURL: URL?
        public let action: CarPlayPresentation.Action
        public let isFailure: Bool
        /// Describes the state and what a tap does. The row has no accessory glyph. It never
        /// claims the stream is playing unless the player confirmed it.
        public let accessibilityLabel: String

        public init(
            title: String, detail: String?, artworkURL: URL?,
            action: CarPlayPresentation.Action, isFailure: Bool, accessibilityLabel: String
        ) {
            self.title = title
            self.detail = detail
            self.artworkURL = artworkURL
            self.action = action
            self.isFailure = isFailure
            self.accessibilityLabel = accessibilityLabel
        }
    }

    public struct Section: Equatable, Sendable {
        public let header: String?
        public let rows: [Row]
    }

    public let sections: [Section]

    public static let liveHeader = "Live"
    public static let upNextHeader = "Up Next"

    public var itemCount: Int { sections.reduce(0) { $0 + $1.rows.count } }

    /// Upcoming shows actually listed (placeholders excluded).
    public let upcomingShown: Int

    /// True when the template caps cut off upcoming shows that exist. The list is then a
    /// partial view of what is next, never a complete weekly schedule.
    public let isUpcomingTruncated: Bool

    /// Distinct artwork URLs of every visible row (current show first, then upcoming in list
    /// order). This is what is worth downloading; shows cut off by the caps are never fetched.
    public var visibleArtworkURLs: [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for section in sections {
            for row in section.rows {
                let url: URL?
                switch row {
                case let .station(station): url = station.artworkURL
                case let .upcoming(line): url = line.artworkURL
                case .upcomingPlaceholder: url = nil
                }
                if let url, seen.insert(url).inserted { result.append(url) }
            }
        }
        return result
    }

    public init(
        presentation: CarPlayPresentation,
        maximumItemCount: Int,
        maximumSectionCount: Int
    ) {
        let current = presentation.currentShow
        let hostAndTime = current.map(\.detail).flatMap { $0.isEmpty ? nil : $0 }
        let station = Station(
            title: current?.title ?? Station.fallbackTitle,
            // Genuine failure replaces the byline; every other state shows host/time only.
            detail: presentation.errorMessage ?? hostAndTime,
            artworkURL: current?.artworkURL,
            action: presentation.action,
            isFailure: presentation.errorMessage != nil,
            accessibilityLabel: Self.accessibilityLabel(for: presentation)
        )
        var draft: [Section] = [Section(header: Self.liveHeader, rows: [.station(station)])]
        let upcomingRows: [Row] = presentation.upcoming.isEmpty
            ? [.upcomingPlaceholder(presentation.upcomingEmptyText ?? "Up next is unavailable right now.")]
            : presentation.upcoming.map { .upcoming($0) }
        draft.append(Section(header: Self.upNextHeader, rows: upcomingRows))

        var remaining = max(0, maximumItemCount)
        var result: [Section] = []
        for section in draft.prefix(max(0, maximumSectionCount)) {
            guard remaining > 0 else { break }
            let rows = Array(section.rows.prefix(remaining))
            remaining -= rows.count
            result.append(Section(header: section.header, rows: rows))
        }
        sections = result
        var shown = 0
        for section in result {
            for row in section.rows {
                if case .upcoming = row { shown += 1 }
            }
        }
        upcomingShown = shown
        isUpcomingTruncated = shown < presentation.upcoming.count
    }
}

extension CarPlayListenLayout {
    fileprivate static func accessibilityLabel(for presentation: CarPlayPresentation) -> String {
        switch presentation.action {
        case .cancelConnection: "Connecting to KXSF. Cancel"
        case .pause: "KXSF is playing live. Pause"
        case .play:
            presentation.errorMessage != nil
                ? "KXSF stream unavailable. Try again"
                : "KXSF live. Not playing. Play"
        }
    }
}

extension CarPlayListenLayout.Row {
    /// Only the station row is tappable. Upcoming rows and placeholders are informational:
    /// disabled (CarPlay dims them) because an enabled `CPListItem` without a handler shows a
    /// busy spinner on tap, and a no-op handler is deliberately not used.
    public var isEnabled: Bool {
        if case .station = self { return true }
        return false
    }

    /// Only the station row has a handler (play / cancel / pause / retry). Nothing navigates
    /// or queues.
    public var hasAction: Bool { isEnabled }
}

/// What the system Now Playing surface may show. Live stream: no duration, no elapsed
/// position, no seeking; rate is 1 only once the player confirms playback.
public struct CarPlayNowPlayingMetadata: Equatable, Sendable {
    public let title: String
    public let artist: String
    public let isLiveStream: Bool
    public let playbackRate: Double

    public init(state: PlaybackState, schedule: KXSFSchedule, now: Date = Date()) {
        let show = schedule.markedShow(at: now)
        title = show?.name ?? "KXSF Live"
        // A blank host is treated as missing; the fallback is the station name, never a person.
        let host = show?.hostName?.trimmingCharacters(in: .whitespacesAndNewlines)
        artist = host.flatMap { $0.isEmpty ? nil : $0 } ?? "KXSF 102.5 FM"
        isLiveStream = true
        playbackRate = state.isPlaying ? 1 : 0
    }
}

/// Owns the CarPlay session lifecycle only. The shared player outlives it: connecting or
/// disconnecting never starts or stops playback. Only explicit user actions do.
@MainActor
public final class CarPlaySession {
    public private(set) var isConnected = false
    public private(set) var connectCount = 0
    public private(set) var disconnectCount = 0
    private let transport: any RadioTransport

    public init(transport: any RadioTransport) {
        self.transport = transport
    }

    public func connect() {
        guard !isConnected else { return }
        isConnected = true
        connectCount += 1
    }

    public func disconnect() {
        guard isConnected else { return }
        isConnected = false
        disconnectCount += 1
    }

    /// Driver pressed the primary control (play / cancel / pause / retry).
    public func performPrimaryAction() {
        switch transport.state {
        case .idle, .failed: transport.play()
        case .loading, .playing: transport.pause()
        }
    }

    /// System remote play command. Never restarts a stream that is already starting/playing.
    public func handleRemotePlay() {
        switch transport.state {
        case .idle, .failed: transport.play()
        case .loading, .playing: break
        }
    }

    /// System remote pause command. Live radio pauses by stopping; idle is a no-op.
    public func handleRemotePause() {
        switch transport.state {
        case .loading, .playing: transport.pause()
        case .idle, .failed: break
        }
    }

    public func handleRemoteToggle() {
        performPrimaryAction()
    }
}
