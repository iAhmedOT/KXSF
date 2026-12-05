import Foundation

/// Last-known-good official schedule, persisted so a cold launch with the website unreachable can
/// still browse the schedule. It stores no credentials and deliberately does NOT keep the site's
/// "now playing" flag: that flag is only true at fetch time, so on restore it is always cleared and
/// the current show is derived (or left unknown) from the clock by the normal resolver.
public struct KXSFScheduleCacheEnvelope: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    /// A stored schedule older than this is discarded rather than shown (weekly grid; 7 days).
    public static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    struct ShowDTO: Codable, Equatable, Sendable {
        var day: String
        var name: String
        var timeRange: String
        var detailURL: URL
        var artworkURL: URL?
        var hostName: String?
    }

    public let version: Int
    public let fetchedAt: Date
    let shows: [ShowDTO]

    /// Nil for an empty schedule: an empty parse must never become the saved copy.
    public init?(schedule: KXSFSchedule, fetchedAt: Date) {
        let all = schedule.shows
        guard !all.isEmpty else { return nil }
        self.version = Self.currentVersion
        self.fetchedAt = fetchedAt
        self.shows = all.map {
            ShowDTO(day: $0.day.rawValue, name: $0.name, timeRange: $0.timeRange,
                    detailURL: $0.detailURL, artworkURL: $0.artworkURL, hostName: $0.hostName)
        }
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    /// The stored schedule if `data` decodes, is the current version, is non-empty, was fetched no
    /// more than `maxAge` ago and not in the future (clock skew). Otherwise nil.
    public static func restoreSchedule(from data: Data, now: Date = Date()) -> (schedule: KXSFSchedule, fetchedAt: Date)? {
        guard let envelope = try? JSONDecoder().decode(Self.self, from: data),
              envelope.version == currentVersion, !envelope.shows.isEmpty else { return nil }
        let age = now.timeIntervalSince(envelope.fetchedAt)
        guard age >= 0, age <= maxAge else { return nil }
        var byDay: [KXSFWeekday: [KXSFShow]] = [:]
        for dto in envelope.shows {
            guard let day = KXSFWeekday(rawValue: dto.day) else { continue }
            byDay[day, default: []].append(KXSFShow(
                day: day, name: dto.name,
                // Saved copies written before the parser correction keep the site's malformed range.
                timeRange: KXSFScheduleParser.correctedTimeRange(dto.timeRange, day: day, detailURL: dto.detailURL),
                detailURL: dto.detailURL,
                artworkURL: dto.artworkURL, hostName: dto.hostName, isNowPlaying: false))
        }
        let sections = KXSFWeekday.allCases.compactMap { day in
            byDay[day].map { KXSFScheduleSection(day: day, shows: $0) }
        }
        let schedule = KXSFSchedule(sections: sections)
        return schedule.shows.isEmpty ? nil : (schedule, envelope.fetchedAt)
    }
}

/// Decides when Listen may present the station-brand "KXSF Rewind" placeholder.
///
/// The website schedule alone never proves what is actually airing in a gap, so this is a
/// presentation choice for one known state only: a successfully loaded, nonempty, *live* (not
/// restored) schedule, fetched recently, with no show on air by the clock and no resolved current
/// show. Entries need NOT all be readable: only ambiguity that could be on air now blocks (see
/// `isGenuineGap`), so unrelated unreadable or start-only entries do not. A "now playing" marker
/// blocks unless its fully readable range has ended (stale marker); an unreadable-range marker
/// or one still in range blocks. Everything else (loading, empty, failed, saved copy, ambiguous
/// entries today, overlap, stale fetch) is NOT eligible and keeps the existing "KXSF Live"
/// fallback. No show, artist, artwork URL or metadata is created here.
public enum KXSFRewindPolicy {
    /// A live fetch older than this no longer supports a "genuine gap" (two fallback intervals).
    public static let maxLiveAge: TimeInterval = 2 * ScheduleRefreshPlanner.fallbackInterval

    /// True only when the clock proves that no listed show is on air, judged at `date` in station
    /// time. Ambiguity is scoped to now: only entries that could be on air now (or a marker that
    /// is current/unverifiable) block. An unreadable or equal-endpoint entry on an unrelated day,
    /// a start-only show that starts later today, one a later known start proves ended, and a
    /// marker whose readable range has ended (stale) do not. Today's unreadable entries, a
    /// start-only show with no later known start before now (today, or yesterday's possible
    /// overnight), overlaps, and current or unverifiable markers all block.
    public static func isGenuineGap(in schedule: KXSFSchedule, at date: Date) -> Bool {
        let shows = schedule.shows
        guard !shows.isEmpty else { return false }
        for marker in shows where marker.isNowPlaying {
            guard KXSFTimeRangeParser.parse(marker.timeRange) != nil,
                  WatchCurrentShowResolver.markerIsStale(marker, at: date) else { return false }
        }
        guard schedule.currentShow(at: date) == nil else { return false }
        guard KXSFUpNext.currentOccurrence(in: schedule, at: date) == nil else { return false }
        return !hasUnresolvedEntryNow(in: shows, at: date)
    }

    /// True when an entry without a readable end could be on air at `date`.
    private static func hasUnresolvedEntryNow(in shows: [KXSFShow], at date: Date) -> Bool {
        let calendar = KXSFStationClock.calendar
        let today = calendar.startOfDay(for: date)
        let days = [-1, 0].compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        func wallClock(_ day: Date, _ minute: Int) -> Date? {
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = minute / 60
            parts.minute = minute % 60
            return calendar.date(from: parts)
        }
        // Known starts (readable or start-only) of yesterday and today prove earlier shows ended.
        var knownStarts: [Date] = []
        for day in days {
            let weekday = KXSFStationClock.weekday(of: day)
            for show in shows where show.day == weekday {
                let minute = KXSFTimeRangeParser.parse(show.timeRange)?.startMinute
                    ?? KXSFTimeRangeParser.parseStart(show.timeRange)
                if let minute, let start = wallClock(day, minute) { knownStarts.append(start) }
            }
        }
        let todayWeekday = KXSFStationClock.weekday(of: date)
        for show in shows where KXSFTimeRangeParser.parse(show.timeRange) == nil {
            if let minute = KXSFTimeRangeParser.parseStart(show.timeRange) {
                for day in days where KXSFStationClock.weekday(of: day) == show.day {
                    guard let start = wallClock(day, minute), start <= date else { continue } // later today cannot be on yet
                    if !knownStarts.contains(where: { $0 > start && $0 <= date }) { return true }
                }
            } else if show.day == todayWeekday {
                return true // unreadable today: may run any time today
            }
        }
        return false
    }

    public static func isEligible(
        schedule: KXSFSchedule,
        isSavedCopy: Bool,
        liveFetchedAt: Date?,
        lastRefreshFailed: Bool,
        currentShow: KXSFShow?,
        now: Date
    ) -> Bool {
        guard currentShow == nil, !isSavedCopy, !lastRefreshFailed,
              let fetched = liveFetchedAt else { return false }
        let age = now.timeIntervalSince(fetched)
        guard age >= 0, age <= maxLiveAge else { return false }
        return isGenuineGap(in: schedule, at: now)
    }

    /// Wash colours for the shared background. A known show ALWAYS uses its own artwork palette
    /// (possibly empty, never the brand colours); the logo palette is used only for Rewind.
    public static func washColors(
        currentShow: KXSFShow?,
        showPalette: [ArtworkRGB],
        isRewind: Bool,
        logoPalette: [ArtworkRGB]
    ) -> [ArtworkRGB] {
        if currentShow != nil { return showPalette }
        return isRewind ? logoPalette : showPalette
    }
}
