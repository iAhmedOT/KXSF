import Foundation

// MARK: - What a watch-face complication can honestly say
//
// A complication is a timeline the system renders on its own schedule. It is NOT the iPhone
// Live Activity (which iOS may mirror to the Smart Stack) and it has no link to playback:
// it never knows whether the stream is playing, and it must not look like it does. It only
// says what the official kxsf.fm schedule lists for the time shown, or that it cannot tell.
// Refreshes are requested, not guaranteed: the system budgets them.

public struct WatchComplicationEntry: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// The official schedule lists this show for this entry's time.
        case onAir(name: String, timeRange: String?)
        /// The schedule loaded but does not identify exactly one show for this time.
        case notListed
        /// No usable schedule, or the data is too old to keep showing.
        case unavailable
        /// Gallery / first-render placeholder. Carries no claim about the station.
        case placeholder
    }

    public let date: Date
    public let content: Content

    public init(date: Date, content: Content) {
        self.date = date
        self.content = content
    }
}

public struct WatchComplicationPlan: Equatable, Sendable {
    public let entries: [WatchComplicationEntry]
    /// When to ask the system for a new timeline. A request, not a guarantee.
    public let refreshAfter: Date
}

public enum WatchComplicationTimeline {
    /// Entries are never planned further out than this; past it the complication says the
    /// data is unavailable rather than keep showing a show that may be long over.
    public static let horizon: TimeInterval = 3 * 3600
    public static let maximumRefreshInterval: TimeInterval = 30 * 60
    public static let minimumRefreshInterval: TimeInterval = 5 * 60
    public static let failureRetryInterval: TimeInterval = 15 * 60
    /// Slack after a show boundary before asking for fresh data (the site flips its marker late).
    static let boundaryRefreshSlack: TimeInterval = 2 * 60
    static let maximumEntries = 8

    /// Plan for an unreadable or failed schedule fetch.
    public static func failurePlan(at now: Date) -> WatchComplicationPlan {
        WatchComplicationPlan(
            entries: [WatchComplicationEntry(date: now, content: .unavailable)],
            refreshAfter: now.addingTimeInterval(failureRetryInterval)
        )
    }

    /// First entry: the same selection the watch app uses (site marker, else the single
    /// clock match). Later entries: the official time ranges only, because the marker only
    /// describes the moment the page was fetched. Final entry: `unavailable` at the horizon.
    public static func plan(inScheduleHTML html: String, at now: Date) -> WatchComplicationPlan {
        let schedule = KXSFScheduleParser.schedule(in: html)
        guard !schedule.shows.isEmpty else { return failurePlan(at: now) }

        var entries = [WatchComplicationEntry(date: now, content: nowContent(in: schedule, html: html, at: now))]

        let horizonEnd = now.addingTimeInterval(horizon)
        var boundaries = Set<Date>()
        if let current = KXSFUpNext.currentOccurrence(in: schedule, at: now), let end = current.end {
            boundaries.insert(end)
        }
        for occurrence in KXSFUpNext.upcoming(in: schedule, at: now, limit: maximumEntries) {
            boundaries.insert(occurrence.start)
            if let end = occurrence.end { boundaries.insert(end) }
        }
        let ordered = boundaries
            .filter { $0 > now && $0 < horizonEnd }
            .sorted()

        for boundary in ordered where entries.count < maximumEntries - 1 {
            let content = clockContent(in: schedule, at: boundary)
            if entries.last?.content != content {
                entries.append(WatchComplicationEntry(date: boundary, content: content))
            }
        }
        entries.append(WatchComplicationEntry(date: horizonEnd, content: .unavailable))

        let nextBoundary = ordered.first.map { $0.addingTimeInterval(boundaryRefreshSlack) }
        let capped = now.addingTimeInterval(maximumRefreshInterval)
        let earliest = now.addingTimeInterval(minimumRefreshInterval)
        let refresh = max(earliest, min(capped, nextBoundary ?? capped))
        return WatchComplicationPlan(entries: entries, refreshAfter: refresh)
    }

    private static func nowContent(in schedule: KXSFSchedule, html: String, at now: Date) -> WatchComplicationEntry.Content {
        guard case .onAir(let name) = WatchCurrentShowResolver.status(inScheduleHTML: html, at: now) else {
            return .notListed
        }
        // Prefer the marked entry's own time; otherwise the clock match's.
        let range = schedule.markedShow(at: now)?.displayTimeRange
            ?? KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: now)?.show.displayTimeRange
        return .onAir(name: name, timeRange: range)
    }

    private static func clockContent(in schedule: KXSFSchedule, at date: Date) -> WatchComplicationEntry.Content {
        guard let occurrence = KXSFUpNext.unambiguousCurrentOccurrence(in: schedule, at: date),
              !occurrence.show.name.isEmpty
        else { return .notListed }
        return .onAir(name: occurrence.show.name, timeRange: occurrence.show.displayTimeRange)
    }
}

/// Text for each accessory family. Pure so the copy is testable without WidgetKit.
public struct WatchComplicationPresentation: Equatable, Sendable {
    public static let stationName = "KXSF"
    public static let eyebrow = "KXSF 102.5 FM"
    public static let openPrompt = "Open to listen"

    /// Rectangular: small station line, then the show (or an honest fallback).
    public let eyebrow: String
    public let title: String
    public let detail: String
    /// Circular: the station mark only. A ring this size cannot carry a show name.
    public let circularLabel: String
    /// Inline: one short line.
    public let inlineText: String
    public let accessibilityLabel: String

    public init(content: WatchComplicationEntry.Content) {
        eyebrow = Self.eyebrow
        circularLabel = Self.stationName
        switch content {
        case .onAir(let name, let timeRange):
            title = name
            detail = timeRange.flatMap { $0.isEmpty ? nil : $0 } ?? Self.openPrompt
            inlineText = "\(Self.stationName) \(name)"
            accessibilityLabel = "KXSF 102.5 FM. Schedule lists \(name)\(timeRange.map { ", \($0)" } ?? ""). Opens the KXSF watch app."
        case .notListed:
            title = "Show not listed"
            detail = Self.openPrompt
            inlineText = "\(Self.stationName) \(Self.openPrompt)"
            accessibilityLabel = "KXSF 102.5 FM. The schedule does not list a current show. Opens the KXSF watch app."
        case .unavailable:
            title = "Show unavailable"
            detail = Self.openPrompt
            inlineText = "\(Self.stationName) \(Self.openPrompt)"
            accessibilityLabel = "KXSF 102.5 FM. The current show is unavailable. Opens the KXSF watch app."
        case .placeholder:
            title = "Live radio"
            detail = Self.openPrompt
            inlineText = "\(Self.stationName) \(Self.openPrompt)"
            accessibilityLabel = "KXSF 102.5 FM. Opens the KXSF watch app."
        }
    }
}
