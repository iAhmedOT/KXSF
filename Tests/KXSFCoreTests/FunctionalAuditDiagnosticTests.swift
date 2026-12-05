import XCTest
@testable import KXSFCore

/// Audit diagnostics against production APIs (synthetic HTML). Tests named `test_OBSERVED_DEFECT_*`
/// assert the EXPECTED behavior and currently FAIL, documenting a defect; they are not weakened.
/// Core simulation only: this does not reproduce iOS suspension or app wiring.
final class FunctionalAuditDiagnosticTests: XCTestCase {
    private func article(_ title: String, _ time: String, marked: Bool) -> String {
        """
        <article class="proradio-post">
          <a class="proradio-post__header__link" href="https://kxsf.fm/shows/\(title.lowercased().replacingOccurrences(of: " ", with: "-"))/">
            <h3 class="proradio-post__title">\(title)</h3>
          </a>
          <p class="proradio-itemmetas">\(time)</p>
          \(marked ? "<span>Now Playing</span>" : "")
        </article>
        """
    }

    private func page(_ day: String, _ articles: [String]) -> String {
        "<h2>\(day)</h2>" + articles.joined(separator: "\n")
    }

    /// 2026-11-16 is a Monday in station time.
    private func station(_ d: Int, _ h: Int, _ m: Int) -> Date {
        KXSFStationClock.calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }

    private func schedule(_ html: String) -> KXSFSchedule { KXSFScheduleParser.schedule(in: html) }

    // OBSERVED DEFECT 1: the app keeps the last live schedule (with its marker) after a failed
    // refresh. Next day (Tuesday) the Monday marker still wins. Expected: not Carolyn on Tuesday.
    func test_OBSERVED_DEFECT_marker_from_previous_weekday_still_wins_next_day() {
        let s = schedule(page("Monday", [article("Carolyn", "12 PM - 3 PM", marked: true)]))
        XCTAssertNotEqual(s.currentShow(at: station(17, 16, 31))?.name, "Carolyn")
    }

    // OBSERVED DEFECT 2: marker ended today, no competitor (gap) -> ended show stays on air.
    // (Existing test_ended_marker_with_no_alternative... pins this; reported as a defect.)
    func test_OBSERVED_DEFECT_ended_marker_in_gap_stays_on_air() {
        let s = schedule(page("Monday", [article("Carolyn", "12 PM - 3 PM", marked: true),
                                         article("Later", "5 PM - 6 PM", marked: false)]))
        XCTAssertNil(s.currentShow(at: station(16, 16, 31)))
    }

    // OBSERVED DEFECT 3: overnight marker never goes stale, even days later.
    func test_OBSERVED_DEFECT_overnight_marker_never_expires() {
        let s = schedule(page("Monday", [article("Night Owl", "10 PM - 2 AM", marked: true)]))
        XCTAssertNotEqual(s.currentShow(at: station(19, 12, 0))?.name, "Night Owl") // Thursday noon
    }

    // PROVEN OK: restored cache has no marker, so every marker-reading surface yields nil
    // (not a stale show) unless the clock is unambiguous.
    func test_restored_cache_drops_marker_for_markedShow() throws {
        let live = schedule(page("Monday", [article("Carolyn", "12 PM - 3 PM", marked: true),
                                            article("Gap", "5 PM - 6 PM", marked: false)]))
        let data = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: live, fetchedAt: station(16, 13, 0))?.encoded())
        let restored = try XCTUnwrap(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: station(16, 14, 0))).schedule
        XCTAssertNil(restored.markedShow(at: station(16, 14, 0)))
        XCTAssertNil(restored.shows.first(where: { $0.isNowPlaying }))
    }

    // PROVEN OK: cache age bounds (7 days inclusive, future rejected).
    func test_cache_age_bounds() throws {
        let live = schedule(page("Monday", [article("Carolyn", "12 PM - 3 PM", marked: false)]))
        let t = station(16, 13, 0)
        let data = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: live, fetchedAt: t)?.encoded())
        XCTAssertNotNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: t.addingTimeInterval(7 * 86400)))
        XCTAssertNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: t.addingTimeInterval(7 * 86400 + 1)))
        XCTAssertNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: t.addingTimeInterval(-1)))
    }
}
