import XCTest
@testable import KXSFCore

final class WatchComplicationTests: XCTestCase {
    private func article(title: String, time: String, nowPlaying: Bool = false) -> String {
        """
        <article class="proradio-post">
          <a class="proradio-post__header__link" href="https://kxsf.fm/shows/\(title.lowercased().replacingOccurrences(of: " ", with: "-"))/">
            <h3 class="proradio-post__title">\(title)</h3>
          </a>
          <p class="proradio-itemmetas">\(time)</p>
          \(nowPlaying ? "<span>Now Playing</span>" : "")
        </article>
        """
    }

    private func page(_ articles: [String]) -> String { "<h2>Monday</h2>" + articles.joined(separator: "\n") }

    /// Monday 2026-11-16 (PST).
    private func station(_ h: Int, _ m: Int, day: Int = 16) -> Date {
        KXSFStationClock.calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    private var threeShows: String {
        page([
            article(title: "Morning Mix", time: "8 AM - 10 AM"),
            article(title: "Midday Waves", time: "10 AM - 12 PM"),
            article(title: "Afternoon Drive", time: "12 PM - 2 PM"),
        ])
    }

    // MARK: Timeline

    func test_first_entry_is_dated_now_and_names_the_clock_show() {
        let now = station(9, 0)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        XCTAssertEqual(plan.entries.first, WatchComplicationEntry(date: now, content: .onAir(name: "Morning Mix", timeRange: "8 AM - 10 AM")))
    }

    func test_site_marker_wins_for_the_first_entry_only() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM"),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true),
        ])
        let now = station(9, 0)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: html, at: now)
        XCTAssertEqual(plan.entries.first?.content, .onAir(name: "Midday Waves", timeRange: "10 AM - 12 PM"))
        // The 10:00 entry would repeat the marker's show, so it is not emitted again.
        XCTAssertEqual(plan.entries.map(\.date), [now, now.addingTimeInterval(3 * 3600)])

        // Later entries come from the official ranges, not from the fetch-time marker.
        let marked = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: true),
            article(title: "Midday Waves", time: "10 AM - 12 PM"),
        ])
        let later = WatchComplicationTimeline.plan(inScheduleHTML: marked, at: station(9, 30))
        XCTAssertEqual(later.entries.map(\.content), [
            .onAir(name: "Morning Mix", timeRange: "8 AM - 10 AM"),
            .onAir(name: "Midday Waves", timeRange: "10 AM - 12 PM"),
            .notListed, // Midday ends at 12:00 and nothing is listed after it
            .unavailable,
        ])
        XCTAssertEqual(later.entries.map(\.date), [station(9, 30), station(10, 0), station(12, 0), station(12, 30)])
    }

    func test_entries_change_exactly_at_show_boundaries_and_are_sorted() {
        let now = station(8, 30) // horizon ends 11:30
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        let names = plan.entries.map { entry -> String in
            if case .onAir(let name, _) = entry.content { return name }
            return "-"
        }
        XCTAssertEqual(names, ["Morning Mix", "Midday Waves", "-"])
        XCTAssertEqual(plan.entries.map(\.date), [now, station(10, 0), now.addingTimeInterval(3 * 3600)])

        // Starting later reaches the third show, still bounded by the horizon.
        let later = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: station(10, 30))
        XCTAssertEqual(later.entries.map(\.date), [station(10, 30), station(12, 0), station(13, 30)])
        XCTAssertEqual(later.entries.map(\.content), [
            .onAir(name: "Midday Waves", timeRange: "10 AM - 12 PM"),
            .onAir(name: "Afternoon Drive", timeRange: "12 PM - 2 PM"),
            .unavailable,
        ])
        XCTAssertEqual(plan.entries.map(\.date), plan.entries.map(\.date).sorted())
    }

    func test_timeline_never_extends_past_the_horizon_and_ends_unavailable() {
        let now = station(9, 0)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        XCTAssertEqual(plan.entries.last?.content, .unavailable)
        XCTAssertEqual(plan.entries.last?.date, now.addingTimeInterval(WatchComplicationTimeline.horizon))
        XCTAssertTrue(plan.entries.allSatisfy { $0.date <= now.addingTimeInterval(WatchComplicationTimeline.horizon) })
        XCTAssertLessThanOrEqual(plan.entries.count, 8)
    }

    func test_gap_between_shows_is_not_listed_rather_than_a_guess() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM"),
            article(title: "Evening Drive", time: "11 AM - 1 PM"),
        ])
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: html, at: station(9, 0))
        XCTAssertEqual(plan.entries.map(\.content), [
            .onAir(name: "Morning Mix", timeRange: "8 AM - 10 AM"),
            .notListed,
            .onAir(name: "Evening Drive", timeRange: "11 AM - 1 PM"),
            .unavailable, // horizon (12:00) arrives before that show ends
        ])
    }

    func test_not_listed_now_is_reported_as_such() {
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: station(15, 0))
        XCTAssertEqual(plan.entries.first?.content, .notListed)
    }

    func test_unparseable_page_is_unavailable_with_a_retry() {
        let now = station(9, 0)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: "<html>Down for maintenance</html>", at: now)
        XCTAssertEqual(plan.entries, [WatchComplicationEntry(date: now, content: .unavailable)])
        XCTAssertEqual(plan.refreshAfter, now.addingTimeInterval(WatchComplicationTimeline.failureRetryInterval))
    }

    func test_failure_plan_is_unavailable_and_retries_later() {
        let now = station(9, 0)
        let plan = WatchComplicationTimeline.failurePlan(at: now)
        XCTAssertEqual(plan.entries, [WatchComplicationEntry(date: now, content: .unavailable)])
        XCTAssertEqual(plan.refreshAfter, now.addingTimeInterval(15 * 60))
    }

    // MARK: Refresh policy

    func test_refresh_waits_for_the_next_boundary_when_it_is_sooner_than_the_cap() {
        let now = station(9, 50)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        XCTAssertEqual(plan.refreshAfter, station(10, 2)) // 10:00 boundary + 2 min slack
    }

    func test_refresh_is_capped_when_the_next_boundary_is_far() {
        let now = station(8, 0)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        XCTAssertEqual(plan.refreshAfter, now.addingTimeInterval(30 * 60))
    }

    func test_refresh_is_never_requested_sooner_than_the_minimum() {
        let now = station(9, 59) // boundary + slack is 3 minutes away
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        XCTAssertEqual(plan.refreshAfter, now.addingTimeInterval(5 * 60))
    }

    func test_planning_is_deterministic() {
        let now = station(9, 0)
        XCTAssertEqual(
            WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now),
            WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: now)
        )
    }

    func test_uses_station_time_not_device_time() {
        // 2026-11-16 17:00 UTC is 9:00 AM Monday in Los Angeles.
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        let utc = utcCalendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 17, minute: 0))!
        XCTAssertEqual(KXSFStationClock.calendar.component(.hour, from: utc), 9)
        let plan = WatchComplicationTimeline.plan(inScheduleHTML: threeShows, at: utc)
        XCTAssertEqual(plan.entries.first?.content, .onAir(name: "Morning Mix", timeRange: "8 AM - 10 AM"))
    }

    // MARK: Presentation

    func test_on_air_presentation() {
        let p = WatchComplicationPresentation(content: .onAir(name: "Midday Waves", timeRange: "10 AM - 12 PM"))
        XCTAssertEqual(p.eyebrow, "KXSF 102.5 FM")
        XCTAssertEqual(p.title, "Midday Waves")
        XCTAssertEqual(p.detail, "10 AM - 12 PM")
        XCTAssertEqual(p.circularLabel, "KXSF")
        XCTAssertEqual(p.inlineText, "KXSF Midday Waves")
        XCTAssertTrue(p.accessibilityLabel.contains("Midday Waves"))
    }

    func test_on_air_without_a_time_range_falls_back_to_the_open_prompt() {
        XCTAssertEqual(WatchComplicationPresentation(content: .onAir(name: "X", timeRange: nil)).detail, "Open to listen")
        XCTAssertEqual(WatchComplicationPresentation(content: .onAir(name: "X", timeRange: "")).detail, "Open to listen")
    }

    func test_fallback_states_are_honest_and_never_claim_show_or_playback() {
        for content in [WatchComplicationEntry.Content.notListed, .unavailable, .placeholder] {
            let p = WatchComplicationPresentation(content: content)
            let allText = [p.eyebrow, p.title, p.detail, p.circularLabel, p.inlineText, p.accessibilityLabel]
                .joined(separator: " ").lowercased()
            XCTAssertEqual(p.inlineText, "KXSF Open to listen", "\(content)")
            XCTAssertFalse(allText.contains("now playing"), "\(content)")
            XCTAssertFalse(allText.contains("playing"), "\(content)")
            XCTAssertFalse(allText.contains("paused"), "\(content)")
        }
        XCTAssertEqual(WatchComplicationPresentation(content: .notListed).title, "Show not listed")
        XCTAssertEqual(WatchComplicationPresentation(content: .unavailable).title, "Show unavailable")
    }

    func test_no_presentation_implies_playback_state() {
        let contents: [WatchComplicationEntry.Content] = [
            .onAir(name: "Midday Waves", timeRange: "10 AM - 12 PM"), .notListed, .unavailable, .placeholder,
        ]
        for content in contents {
            let p = WatchComplicationPresentation(content: content)
            let text = [p.eyebrow, p.title, p.detail, p.inlineText, p.accessibilityLabel].joined(separator: " ").lowercased()
            XCTAssertFalse(text.contains("now playing"))
            XCTAssertFalse(text.contains("pause"))
            XCTAssertFalse(text.contains("paused"))
        }
    }

    // MARK: Diagnosis (the status-card eyebrow was removed; the card is artwork + title only)

    func test_diagnosis_explains_not_listed_with_counts_only() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM"),
            article(title: "Live Block", time: "2:00 pm - 2:00 pm"),
            article(title: "Mystery", time: "Varies"),
        ])
        let d = WatchCurrentShowResolver.diagnosis(inScheduleHTML: html, at: station(15, 0))
        XCTAssertEqual(d.showCount, 3)
        XCTAssertEqual(d.markedNowPlayingCount, 0)
        XCTAssertEqual(d.fullRangeCount, 1)
        XCTAssertEqual(d.startOnlyRangeCount, 1)
        XCTAssertEqual(d.unreadableRangeCount, 1)
        XCTAssertEqual(d.result, .notListed)
        XCTAssertFalse(d.summary.contains("Morning"))
        XCTAssertTrue(d.summary.contains("unreadable=1"))
    }

    func test_diagnosis_result_always_matches_status() {
        for hour in [7, 9, 11, 13, 15] {
            let at = station(hour, 0)
            XCTAssertEqual(
                WatchCurrentShowResolver.diagnosis(inScheduleHTML: threeShows, at: at).result,
                WatchCurrentShowResolver.status(inScheduleHTML: threeShows, at: at)
            )
        }
    }
}
