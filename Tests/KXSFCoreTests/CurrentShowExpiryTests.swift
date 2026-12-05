import XCTest
@testable import KXSFCore

/// 2.3 stale-show regressions against production APIs (`KXSFSchedule.currentShow`, `presenting`,
/// `nextPresentationCheck`, `NowPlayingArtworkResolver`). Synthetic schedules only. The app-target
/// store/coordinator wiring is not importable here, so these prove the pure selection and timing
/// the wiring calls, not the SwiftUI/AVFoundation/OS behavior.
final class CurrentShowExpiryTests: XCTestCase {
    private func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ s: Int = 0) -> Date {
        KXSFStationClock.calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    private func show(_ day: KXSFWeekday, _ name: String, _ range: String, marked: Bool = false,
                      art: String? = nil) -> KXSFShow {
        KXSFShow(day: day, name: name, timeRange: range,
                 detailURL: URL(string: "https://kxsf.fm/shows/\(name.lowercased().replacingOccurrences(of: " ", with: "-"))/")!,
                 artworkURL: art.flatMap(URL.init(string:)), isNowPlaying: marked)
    }

    private func schedule(_ shows: [KXSFShow]) -> KXSFSchedule {
        var order: [KXSFWeekday] = []
        for s in shows where !order.contains(s.day) { order.append(s.day) }
        return KXSFSchedule(sections: order.map { d in
            KXSFScheduleSection(day: d, shows: shows.filter { $0.day == d })
        })
    }

    // 2026-11-15 is a Sunday, 2026-11-16 a Monday.

    func test_overnight_marker_valid_across_midnight_and_half_open_end() {
        let s = schedule([show(.sunday, "Night Owl", "10 PM - 2 AM", marked: true)])
        XCTAssertEqual(s.currentShow(at: at(2026, 11, 15, 22, 0))?.name, "Night Owl") // start inclusive
        XCTAssertEqual(s.currentShow(at: at(2026, 11, 16, 1, 59, 59))?.name, "Night Owl") // Sunday -> Monday
        XCTAssertNil(s.currentShow(at: at(2026, 11, 16, 2, 0)))                          // end exclusive
        XCTAssertNil(s.currentShow(at: at(2026, 11, 18, 12, 0)))                         // days later
    }

    func test_saturday_overnight_marker_rolls_into_sunday() {
        let s = schedule([show(.saturday, "Late", "11 PM - 3 AM", marked: true)])
        XCTAssertEqual(s.currentShow(at: at(2026, 11, 15, 1, 0))?.name, "Late") // Sunday 1 AM
        XCTAssertNil(s.currentShow(at: at(2026, 11, 15, 3, 0)))
    }

    func test_marker_expires_by_clock_alone_without_any_new_schedule() {
        let s = schedule([show(.monday, "Carolyn", "12 PM - 3 PM", marked: true),
                          show(.monday, "Later", "5 PM - 6 PM")])
        XCTAssertEqual(s.currentShow(at: at(2026, 11, 16, 14, 59, 59))?.name, "Carolyn")
        XCTAssertNil(s.currentShow(at: at(2026, 11, 16, 15, 0)))
        XCTAssertNil(s.presenting(s.currentShow(at: at(2026, 11, 16, 15, 0))).markedShow(at: at(2026, 11, 16, 15, 0)))
    }

    func test_unreadable_start_only_and_equal_endpoint_markers_stay_conservative() {
        for range in ["all day", "2 PM - 4", "2 PM - 2 PM"] {
            let s = schedule([show(.monday, "Special", range, marked: true)])
            XCTAssertEqual(s.currentShow(at: at(2026, 11, 17, 16, 31))?.name, "Special", range)
        }
    }

    func test_unreadable_marker_is_kept_but_never_given_invented_times() {
        let s = schedule([show(.monday, "Special", "sometime", marked: true)])
        XCTAssertEqual(s.currentShow(at: at(2026, 11, 16, 16, 31))?.timeRange, "sometime")
    }

    func test_spring_forward_marker_is_one_real_hour() {
        // 2026-03-08: 2 AM -> 3 AM. "1 AM - 3 AM" is one real hour (1:00 PST to 3:00 PDT).
        let s = schedule([show(.sunday, "Springy", "1 AM - 3 AM", marked: true)])
        XCTAssertEqual(s.currentShow(at: at(2026, 3, 8, 1, 30))?.name, "Springy")
        XCTAssertNil(s.currentShow(at: at(2026, 3, 8, 3, 0)))
    }

    func test_fall_back_marker_lasts_four_real_hours() {
        // 2026-11-01: "12 AM - 3 AM" spans the repeated 1 AM hour: 4 real hours.
        let s = schedule([show(.sunday, "Falling", "12 AM - 3 AM", marked: true)])
        let start = at(2026, 11, 1, 0, 0)
        XCTAssertEqual(s.currentShow(at: start.addingTimeInterval(3.5 * 3600))?.name, "Falling")
        XCTAssertNil(s.currentShow(at: start.addingTimeInterval(4 * 3600)))
    }

    @MainActor
    func test_no_marker_unique_scheduled_show_agrees_across_selector_presenting_and_artwork() {
        let art = "https://kxsf.fm/art/a.jpg"
        let s = schedule([show(.monday, "Alpha", "12 PM - 3 PM", art: art),
                          show(.monday, "Beta", "3 PM - 5 PM")])
        let now = at(2026, 11, 16, 13, 0)
        XCTAssertNil(s.markedShow(at: now)) // marker-only consumers see nothing...
        let resolved = s.currentShow(at: now)
        XCTAssertEqual(resolved?.name, "Alpha")
        let presented = s.presenting(resolved) // ...until fed the one resolved show
        XCTAssertEqual(presented.markedShow(at: now)?.name, "Alpha")
        XCTAssertEqual(NowPlayingArtworkResolver<Int>.expectedRevision(schedule: presented, now: now), art)
        XCTAssertEqual(CarPlayPresentation(state: .idle, schedule: presented,
                                           isScheduleLoading: false, scheduleFailed: false, now: now)
            .currentShow?.title, "Alpha")
    }

    func test_presenting_nil_flags_nothing_and_changes_no_metadata() {
        let s = schedule([show(.monday, "Alpha", "12 PM - 3 PM", marked: true, art: "https://kxsf.fm/a.jpg")])
        let none = s.presenting(nil)
        XCTAssertNil(none.markedShow(at: at(2026, 11, 16, 13, 0)))
        XCTAssertEqual(none.shows.map(\.name), s.shows.map(\.name))
        XCTAssertEqual(none.shows.map(\.artworkURL), s.shows.map(\.artworkURL))
        XCTAssertEqual(none.shows.map(\.timeRange), s.shows.map(\.timeRange))
    }

    @MainActor
    func test_artwork_choice_follows_injected_now() {
        let art = "https://kxsf.fm/art/a.jpg"
        let s = schedule([show(.monday, "Alpha", "12 PM - 3 PM", marked: true, art: art)])
        let resolver = NowPlayingArtworkResolver<Int>(loadData: { _ in Data([1]) }, makeArtwork: { _ in 7 })
        let before = resolver.choice(state: .playing, schedule: s, now: at(2026, 11, 16, 14, 0))
        let after = resolver.choice(state: .playing, schedule: s, now: at(2026, 11, 16, 15, 0))
        XCTAssertEqual(before, .show(revision: art, artwork: 7))
        XCTAssertEqual(after, .fallback)
    }

    func test_next_presentation_check_is_bounded_and_boundary_aware() {
        let s = schedule([show(.monday, "Carolyn", "12 PM - 3 PM", marked: true),
                          show(.monday, "Later", "5 PM - 6 PM")])
        let fallback = ScheduleRefreshPlanner.fallbackInterval
        // Far from a boundary: capped at the fallback interval.
        XCTAssertEqual(s.nextPresentationCheck(after: at(2026, 11, 16, 13, 0)),
                       at(2026, 11, 16, 13, 0).addingTimeInterval(fallback))
        // Near the end: wakes exactly at the boundary.
        XCTAssertEqual(s.nextPresentationCheck(after: at(2026, 11, 16, 14, 59, 0)), at(2026, 11, 16, 15, 0))
        // Never sooner than the minimum sleep, and never in the past; empty schedule is capped.
        let tight = at(2026, 11, 16, 14, 59, 59).addingTimeInterval(0.5)
        XCTAssertGreaterThanOrEqual(s.nextPresentationCheck(after: tight).timeIntervalSince(tight),
                                    ScheduleRefreshPlanner.minimumSleep)
        let now = at(2026, 11, 16, 9, 0)
        XCTAssertEqual(KXSFSchedule(sections: []).nextPresentationCheck(after: now), now.addingTimeInterval(fallback))
    }

    func test_restored_cache_stays_truthful_when_store_presents_nil() throws {
        let live = schedule([show(.monday, "Alpha", "12 PM - 3 PM", marked: true)])
        let data = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: live, fetchedAt: at(2026, 11, 16, 12, 30))?.encoded())
        let restored = try XCTUnwrap(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: at(2026, 11, 16, 13, 0))).schedule
        // The store reports nil for a saved copy and `presenting(nil)` flags nothing.
        XCTAssertNil(restored.presenting(nil).markedShow(at: at(2026, 11, 16, 13, 0)))
    }
}
