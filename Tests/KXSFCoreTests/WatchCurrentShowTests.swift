import XCTest
@testable import KXSFCore

final class WatchCurrentShowTests: XCTestCase {
    private func article(title: String, time: String, nowPlaying: Bool) -> String {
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

    private func page(_ articles: [String]) -> String {
        "<h2>Monday</h2>" + articles.joined(separator: "\n")
    }

    func test_selects_only_the_show_marked_now_playing() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true),
            article(title: "Evening Drive", time: "5 PM - 7 PM", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: mondayMidMorning), .onAir("Midday Waves"))
    }

    func test_schedule_without_a_now_playing_entry_is_not_listed_rather_than_a_guess() {
        let html = page([article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false)])
        // Monday 3 PM station time: outside the only listed range.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 15, 0)), .notListed)
    }

    // MARK: No "now playing" marker: official time ranges

    /// Monday 2026-11-16 is a Monday in station time (PST, no DST change nearby).
    private func station(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        KXSFStationClock.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private var twoShows: String {
        page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: false),
        ])
    }

    func test_without_a_marker_the_single_matching_range_is_on_air() {
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: twoShows, at: station(2026, 11, 16, 9, 0)), .onAir("Morning Mix"))
    }

    func test_range_boundaries_start_inclusive_end_exclusive() {
        func at(_ h: Int, _ m: Int) -> WatchShowStatus {
            WatchCurrentShowResolver.status(inScheduleHTML: twoShows, at: station(2026, 11, 16, h, m))
        }
        XCTAssertEqual(at(7, 59), .notListed)
        XCTAssertEqual(at(8, 0), .onAir("Morning Mix"))
        XCTAssertEqual(at(9, 59), .onAir("Morning Mix"))
        XCTAssertEqual(at(10, 0), .onAir("Midday Waves"))
        XCTAssertEqual(at(11, 59), .onAir("Midday Waves"))
        XCTAssertEqual(at(12, 0), .notListed)
    }

    func test_marker_wins_over_the_clock() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 9, 0)), .onAir("Midday Waves"))
    }

    func test_wrong_weekday_does_not_match() {
        // Tuesday 9 AM; the page only lists Monday.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: twoShows, at: station(2026, 11, 17, 9, 0)), .notListed)
    }

    func test_uses_station_time_not_device_or_utc_time() {
        // 2026-11-17 06:00 UTC is Monday 10:00 PM in Los Angeles but already Tuesday in UTC.
        let html = page([article(title: "Night Shift", time: "9 PM - 11 PM", nowPlaying: false)])
        let instant = Date(timeIntervalSince1970: 1_794_895_200)
        XCTAssertEqual(KXSFStationClock.weekday(of: instant), .monday)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: instant), .onAir("Night Shift"))
    }

    func test_show_crossing_midnight_is_on_air_after_midnight_on_the_next_day() {
        let html = "<h2>Sunday</h2>" + article(title: "Late Night", time: "10 PM - 2 AM", nowPlaying: false)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 15, 23, 0)), .onAir("Late Night"))
        // Monday 12:30 AM belongs to Sunday's show.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 0, 30)), .onAir("Late Night"))
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 2, 0)), .notListed)
    }

    func test_overlapping_ranges_are_ambiguous_and_not_guessed() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 11 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 10, 30)), .notListed)
        // Outside the overlap each show is still unambiguous.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 9, 0)), .onAir("Morning Mix"))
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 11, 30)), .onAir("Midday Waves"))
    }

    func test_malformed_range_on_the_same_day_makes_the_answer_uncertain() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false),
            article(title: "Mystery", time: "sometime", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 9, 0)), .notListed)
    }

    func test_start_only_show_that_began_after_the_candidate_is_ambiguous() {
        let html = page([
            article(title: "Morning Mix", time: "8 AM - 11 AM", nowPlaying: false),
            article(title: "Open Ended", time: "10:00 am - 10:00 am", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 10, 30)), .notListed)
        // Before the open-ended show starts the known range is still unambiguous.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 9, 0)), .onAir("Morning Mix"))
    }

    // MARK: Stale equal-endpoint marker ("2:00 PM - 2:00 PM")

    private func blueLewPage(marked: Bool = true, power: String = "4:00 PM - 6:00 PM", powerMarked: Bool = false) -> String {
        page([
            article(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: marked),
            article(title: "Power Machine", time: power, nowPlaying: powerMarked),
        ])
    }

    func test_equal_endpoint_marker_yields_to_the_unique_timed_show_on_air() {
        let html = blueLewPage()
        let at430 = station(2026, 11, 16, 16, 30)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: at430), .onAir("Power Machine"))
        XCTAssertEqual(KXSFScheduleParser.schedule(in: html).currentShow(at: at430)?.name, "Power Machine")
        XCTAssertEqual(KXSFScheduleParser.schedule(in: html).markedShow(at: at430)?.name, "Power Machine")
        XCTAssertEqual(WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: at430).timeRange, "4:00 PM - 6:00 PM")
        // The 4:00 PM boundary is inclusive.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 16, 0)), .onAir("Power Machine"))
    }

    func test_equal_endpoint_marker_is_kept_when_no_show_is_unambiguously_on_air() {
        let html = blueLewPage()
        for (h, m) in [(14, 30), (15, 59), (18, 0), (20, 0)] {
            XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, h, m)),
                           .onAir("The Blue Lew Show"), "\(h):\(m)")
        }
    }

    func test_equal_endpoint_marker_is_kept_when_competitor_is_unreadable_or_overlapping_or_unknown() {
        let at430 = station(2026, 11, 16, 16, 30)
        // Competitor with an unreadable range: the day is uncertain, so keep the marker.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: blueLewPage(power: "TBA"), at: at430), .onAir("The Blue Lew Show"))
        // Start-only competitor can never be confirmed.
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: blueLewPage(power: "4:00 PM - 6:00"), at: at430), .onAir("The Blue Lew Show"))
        // Two timed shows overlap: ambiguous.
        let overlap = page([
            article(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: true),
            article(title: "Power Machine", time: "4:00 PM - 6:00 PM", nowPlaying: false),
            article(title: "Other Show", time: "4:15 PM - 5:00 PM", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: overlap, at: at430), .onAir("The Blue Lew Show"))
        // A later start-only entry that already began could still be on air.
        let startedLater = page([
            article(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: true),
            article(title: "Power Machine", time: "4:00 PM - 6:00 PM", nowPlaying: false),
            article(title: "Late Starter", time: "4:10 PM - 4:10 PM", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: startedLater, at: at430), .onAir("The Blue Lew Show"))
    }

    /// Changed deliberately: a normal marker is no longer absolute. It still wins while its own
    /// range is live, but yields once that same-day range has ended and the clock places exactly
    /// one other show on air (see StaleMarkerAndScheduleCacheTests for the ambiguous/unknown cases).
    func test_normal_marker_wins_while_in_range_and_yields_only_after_its_range_ended() {
        let html = page([
            article(title: "Early Show", time: "2:00 PM - 4:00 PM", nowPlaying: true),
            article(title: "Power Machine", time: "4:00 PM - 6:00 PM", nowPlaying: false),
        ])
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 15, 59)), .onAir("Early Show"))
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 16, 30)), .onAir("Power Machine"))
    }

    func test_with_several_markers_a_trusted_one_beats_the_stale_equal_endpoint_one() {
        let html = blueLewPage(powerMarked: true)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 14, 30)), .onAir("Power Machine"))
    }

    func test_stale_marker_from_another_day_yields_to_todays_unique_show() {
        let html = "<h2>Sunday</h2>" + article(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: true)
            + "<h2>Monday</h2>" + article(title: "Power Machine", time: "4:00 PM - 6:00 PM", nowPlaying: false)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 16, 30)), .onAir("Power Machine"))
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 16, 17, 30)), .onAir("Power Machine"))
    }

    func test_overnight_show_is_a_valid_competitor_after_midnight() {
        let html = "<h2>Monday</h2>" + article(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: true)
            + article(title: "Night Owl", time: "10:00 PM - 2:00 AM", nowPlaying: false)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html, at: station(2026, 11, 17, 0, 30)), .onAir("Night Owl"))
    }

    func test_equal_endpoint_range_never_displays_as_a_two_to_two_range() {
        // Kept marker: only the reliable start is shown; raw text is untouched on the show.
        let html = blueLewPage()
        let before = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: station(2026, 11, 16, 15, 0))
        XCTAssertEqual(before.status, .onAir("The Blue Lew Show"))
        XCTAssertEqual(before.timeRange, "2:00 PM")
        let show = KXSFScheduleParser.schedule(in: html).shows[0]
        XCTAssertEqual(show.timeRange, "2:00 PM - 2:00 PM")
        XCTAssertEqual(show.displayTimeRange, "2:00 PM")
        // Valid ranges and other invalid formats are untouched.
        XCTAssertEqual(KXSFTimeRangeParser.displayText("10:00 PM - 2:00 AM"), "10:00 PM - 2:00 AM")
        XCTAssertEqual(KXSFTimeRangeParser.displayText("2 - 2 pm"), "2 - 2 pm")
        XCTAssertEqual(KXSFTimeRangeParser.displayText("2:00 PM - 4:00"), "2:00 PM - 4:00")
        XCTAssertEqual(KXSFTimeRangeParser.displayText("TBA"), "TBA")
        XCTAssertFalse(KXSFTimeRangeParser.hasEqualEndpoints("2:00 PM - 4:00"))
        XCTAssertNil(KXSFTimeRangeParser.parse("2:00 PM - 2:00 PM"))
    }

    @MainActor
    func test_downstream_surfaces_follow_the_corrected_show_and_hide_the_invalid_range() {
        let schedule = KXSFScheduleParser.schedule(in: blueLewPage())
        let at430 = station(2026, 11, 16, 16, 30)
        let at3 = station(2026, 11, 16, 15, 0)
        let metadata = CarPlayNowPlayingMetadata(state: .playing, schedule: schedule, now: at430)
        XCTAssertEqual(metadata.title, "Power Machine")
        XCTAssertEqual(CarPlayNowPlayingMetadata(state: .playing, schedule: schedule, now: at3).title, "The Blue Lew Show")
        // Artwork follows the corrected show, never the stale blue artwork.
        let art = page([
            artArticle(title: "The Blue Lew Show", time: "2:00 PM - 2:00 PM", nowPlaying: true, art: "https://kxsf.fm/blue.png"),
            artArticle(title: "Power Machine", time: "4:00 PM - 6:00 PM", nowPlaying: false, art: "https://kxsf.fm/power.png"),
        ])
        let artSchedule = KXSFScheduleParser.schedule(in: art)
        XCTAssertEqual(NowPlayingArtworkResolver<String>.expectedRevision(schedule: artSchedule, now: at430), "https://kxsf.fm/power.png")
        XCTAssertEqual(NowPlayingArtworkResolver<String>.expectedRevision(schedule: artSchedule, now: at3), "https://kxsf.fm/blue.png")
        XCTAssertEqual(WatchCurrentShowResolver.presentation(inScheduleHTML: art, at: at430).artworkURL?.absoluteString, "https://kxsf.fm/power.png")
    }

    // MARK: Shared schedule-level resolution (iPhone/Duo Listen screen)

    func test_schedule_current_show_at_date_falls_back_to_the_unambiguous_clock_show_without_a_marker() {
        let schedule = KXSFScheduleParser.schedule(in: twoShows)
        XCTAssertNil(schedule.currentShow)
        XCTAssertEqual(schedule.currentShow(at: station(2026, 11, 16, 9, 0))?.name, "Morning Mix")
    }

    func test_schedule_current_show_at_date_is_nil_outside_official_times_and_on_overlap() {
        let schedule = KXSFScheduleParser.schedule(in: twoShows)
        XCTAssertNil(schedule.currentShow(at: station(2026, 11, 16, 13, 0)))
        let overlap = KXSFScheduleParser.schedule(in: page([
            article(title: "Morning Mix", time: "8 AM - 11 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: false),
        ]))
        XCTAssertNil(overlap.currentShow(at: station(2026, 11, 16, 10, 30)))
        XCTAssertNil(KXSFSchedule(sections: []).currentShow(at: station(2026, 11, 16, 9, 0)))
    }

    func test_schedule_current_show_at_date_keeps_marker_priority_and_its_own_metadata() {
        let schedule = KXSFScheduleParser.schedule(in: page([
            article(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false),
            article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true),
        ]))
        let show = schedule.currentShow(at: station(2026, 11, 16, 9, 0))
        XCTAssertEqual(show, schedule.currentShow)
        XCTAssertEqual(show?.name, "Midday Waves")
    }

    @MainActor
    func test_model_uses_injected_clock_when_no_marker() async {
        let html = twoShows
        let model = WatchCurrentShowModel(fetchHTML: { html }, now: { Date(timeIntervalSince1970: 1_794_848_400) })
        // 2026-11-16 17:00 UTC = Monday 9:00 AM PST.
        await model.refresh()
        XCTAssertEqual(model.status, .onAir("Morning Mix"))
    }

    func test_page_that_is_not_a_schedule_is_unavailable() {
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: "<html>Maintenance</html>"), .unavailable)
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: ""), .unavailable)
    }

    func test_display_and_accessibility_text_is_honest_for_every_status() {
        XCTAssertEqual(WatchShowStatus.onAir("Midday Waves").displayText, "Midday Waves")
        XCTAssertEqual(WatchShowStatus.onAir("Midday Waves").accessibilityLabel, "On air: Midday Waves")
        XCTAssertEqual(WatchShowStatus.unavailable.displayText, "Show unavailable")
        XCTAssertEqual(WatchShowStatus.notListed.displayText, "Show not listed")
        XCTAssertEqual(WatchShowStatus.loading.displayText, "Checking show…")
    }

    // MARK: Card presentation: name + the show's own official artwork, nothing else

    private func artArticle(title: String, time: String, nowPlaying: Bool, art: String?) -> String {
        let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
        return """
        <article class="proradio-post">
          <a class="proradio-post__header__link" href="https://kxsf.fm/shows/\(slug)/">
            \(art.map { "<img src=\"\($0)\" alt=\"\">" } ?? "")
            <h3 class="proradio-post__title">\(title)</h3>
          </a>
          <p class="proradio-itemmetas">\(time)</p>
          \(nowPlaying ? "<span>Now Playing</span>" : "")
        </article>
        """
    }

    func test_marked_show_exposes_its_own_name_and_artwork_not_a_neighbours() {
        let html = page([
            artArticle(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false, art: "https://kxsf.fm/a/morning.jpg"),
            artArticle(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true, art: "https://kxsf.fm/a/midday.jpg"),
            artArticle(title: "Evening Drive", time: "5 PM - 7 PM", nowPlaying: false, art: "https://kxsf.fm/a/evening.jpg"),
        ])
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: mondayMidMorning)
        XCTAssertEqual(result.status, .onAir("Midday Waves"))
        XCTAssertEqual(result.title, "Midday Waves")
        XCTAssertEqual(result.artworkURL, URL(string: "https://kxsf.fm/a/midday.jpg"))
        XCTAssertEqual(result.artworkAccessibilityLabel, "Midday Waves artwork")
        XCTAssertEqual(result.accessibilityLabel, "Midday Waves")
    }

    func test_clock_selected_show_exposes_its_own_artwork() {
        let html = page([
            artArticle(title: "Morning Mix", time: "8 AM - 10 AM", nowPlaying: false, art: "https://kxsf.fm/a/morning.jpg"),
            artArticle(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: false, art: "https://kxsf.fm/a/midday.jpg"),
        ])
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: station(2026, 11, 16, 9, 0))
        XCTAssertEqual(result.status, .onAir("Morning Mix"))
        XCTAssertEqual(result.artworkURL, URL(string: "https://kxsf.fm/a/morning.jpg"))
    }

    func test_identified_show_without_artwork_has_nil_artwork_and_no_artwork_label() {
        let html = page([artArticle(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true, art: nil)])
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: mondayMidMorning)
        XCTAssertEqual(result.status, .onAir("Midday Waves"))
        XCTAssertNil(result.artworkURL)
        XCTAssertEqual(result.artworkAccessibilityLabel, "")
    }

    func test_overlap_and_schedule_gap_never_borrow_artwork() {
        let overlap = page([
            artArticle(title: "Morning Mix", time: "8 AM - 11 AM", nowPlaying: false, art: "https://kxsf.fm/a/morning.jpg"),
            artArticle(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: false, art: "https://kxsf.fm/a/midday.jpg"),
        ])
        let inOverlap = WatchCurrentShowResolver.presentation(inScheduleHTML: overlap, at: station(2026, 11, 16, 10, 30))
        XCTAssertEqual(inOverlap, .notListed)
        XCTAssertNil(inOverlap.artworkURL)
        XCTAssertEqual(inOverlap.title, "Show not listed")

        let gap = WatchCurrentShowResolver.presentation(inScheduleHTML: overlap, at: station(2026, 11, 16, 15, 0))
        XCTAssertEqual(gap, .notListed)
        XCTAssertNil(gap.artworkURL)
    }

    func test_unavailable_has_honest_title_and_no_artwork() {
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: "<html>Maintenance</html>")
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(result.title, "Show unavailable")
        XCTAssertNil(result.artworkURL)
        XCTAssertEqual(result.artworkAccessibilityLabel, "")
    }

    func test_artwork_is_discarded_for_any_status_that_is_not_an_identified_show() {
        let url = URL(string: "https://kxsf.fm/a/x.jpg")
        XCTAssertNil(WatchShowPresentation(status: .notListed, artworkURL: url).artworkURL)
        XCTAssertNil(WatchShowPresentation(status: .unavailable, artworkURL: url).artworkURL)
        XCTAssertNil(WatchShowPresentation(status: .loading, artworkURL: url).artworkURL)
        XCTAssertEqual(WatchShowPresentation(status: .onAir("X"), artworkURL: url).artworkURL, url)
    }

    func test_card_title_has_no_status_or_eyebrow_wording_for_any_state() {
        let all: [WatchShowPresentation] = [.loading, .notListed, .unavailable, WatchShowPresentation(status: .onAir("Midday Waves"), artworkURL: nil)]
        for item in all {
            for text in [item.title, item.accessibilityLabel, item.artworkAccessibilityLabel] {
                let lower = text.lowercased()
                for banned in ["san francisco", "now playing", "on air", "live on", "stream status", "connecting"] {
                    XCTAssertFalse(lower.contains(banned), "'\(text)' contains '\(banned)'")
                }
            }
        }
    }

    @MainActor
    func test_model_publishes_presentation_with_artwork_and_drops_it_on_failure() async {
        let html = page([artArticle(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true, art: "https://kxsf.fm/a/midday.jpg")])
        let box = ResponseBox(.success(html))
        let model = WatchCurrentShowModel(fetchHTML: { try box.get() }, now: { mondayMidMorning })
        var published: [WatchShowPresentation] = []
        model.onChange = { published.append($0) }

        await model.refresh()
        XCTAssertEqual(model.presentation.artworkURL, URL(string: "https://kxsf.fm/a/midday.jpg"))
        XCTAssertEqual(published.last?.title, "Midday Waves")

        box.set(.failure(URLError(.notConnectedToInternet)))
        await model.refresh()
        XCTAssertEqual(model.presentation, .unavailable)
        XCTAssertNil(model.presentation.artworkURL)
    }

    // MARK: Card content: show artwork + title together, or station logo + "KXSF" together

    private let art = URL(string: "https://kxsf.fm/a/midday.jpg")!

    func test_card_shows_the_show_only_when_title_and_loaded_artwork_both_exist() {
        let show = WatchShowPresentation(status: .onAir("Midday Waves"), artworkURL: art)
        XCTAssertEqual(show.card(artwork: .loaded), .show(title: "Midday Waves", artworkURL: art))
        XCTAssertEqual(show.card(artwork: .loaded).title, "Midday Waves")
        XCTAssertEqual(show.card(artwork: .loaded).accessibilityLabel, "Midday Waves")
        XCTAssertEqual(show.card(artwork: .loaded).artworkAccessibilityLabel, "Midday Waves artwork")
    }

    func test_card_is_station_while_artwork_loads_and_after_request_or_decode_error() {
        let show = WatchShowPresentation(status: .onAir("Midday Waves"), artworkURL: art)
        XCTAssertEqual(show.card(artwork: .loading), .station)
        XCTAssertEqual(show.card(artwork: .failed), .station)
        // The station card never carries the show's title.
        XCTAssertEqual(show.card(artwork: .loading).title, "KXSF")
        XCTAssertEqual(show.card(artwork: .failed).title, "KXSF")
    }

    func test_card_is_station_when_artwork_is_missing_even_if_load_claims_success() {
        let noArt = WatchShowPresentation(status: .onAir("Midday Waves"), artworkURL: nil)
        XCTAssertEqual(noArt.card(artwork: .loaded), .station)
        XCTAssertNil(noArt.artworkToLoad)
    }

    func test_card_is_station_when_the_title_is_missing_or_unverified() {
        for presentation in [WatchShowPresentation.loading, .notListed, .unavailable,
                             WatchShowPresentation(status: .onAir(""), artworkURL: art)] {
            XCTAssertEqual(presentation.card(artwork: .loaded), .station)
            XCTAssertNil(presentation.artworkToLoad)
        }
    }

    func test_station_card_text_is_exactly_kxsf_with_honest_accessibility() {
        let station = WatchCardContent.station
        XCTAssertEqual(station.title, "KXSF")
        XCTAssertEqual(station.accessibilityLabel, "KXSF")
        XCTAssertEqual(station.artworkAccessibilityLabel, "KXSF logo")
        for text in [station.title, station.accessibilityLabel, station.artworkAccessibilityLabel] {
            let lower = text.lowercased()
            for banned in ["san francisco", "now playing", "on air", "unavailable", "not listed", "checking"] {
                XCTAssertFalse(lower.contains(banned), "'\(text)' contains '\(banned)'")
            }
        }
    }

    func test_artwork_to_load_is_the_identified_shows_own_url() {
        XCTAssertEqual(WatchShowPresentation(status: .onAir("X"), artworkURL: art).artworkToLoad, art)
    }

    // MARK: Host and time metadata

    func test_schedule_host_and_time_propagate_to_the_presentation() {
        let html = page([article(title: "Midday Waves with Sam Host", time: "10 AM - 12 PM", nowPlaying: true)])
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: mondayMidMorning)
        XCTAssertEqual(result.status, .onAir("Midday Waves"))
        XCTAssertEqual(result.hostName, "Sam Host")
        XCTAssertEqual(result.timeRange, "10 AM - 12 PM")
        XCTAssertEqual(result.bylineText, "with Sam Host")
        XCTAssertEqual(result.metadata(for: .show(title: "Midday Waves", artworkURL: art)).hostName, "Sam Host")
        XCTAssertEqual(result.metadataAccessibilityLabel(for: .show(title: "Midday Waves", artworkURL: art)),
                       "with Sam Host, 10 AM - 12 PM")
    }

    func test_missing_host_is_not_invented_but_time_is_kept() {
        let html = page([article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true)])
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html, at: mondayMidMorning)
        XCTAssertNil(result.hostName)
        XCTAssertNil(result.bylineText)
        XCTAssertEqual(result.timeRange, "10 AM - 12 PM")
    }

    func test_blank_host_and_time_are_dropped_and_host_already_in_title_is_omitted() {
        let blank = WatchShowPresentation(status: .onAir("X"), hostName: "  \n", timeRange: " ")
        XCTAssertNil(blank.hostName)
        XCTAssertNil(blank.timeRange)
        let duplicate = WatchShowPresentation(status: .onAir("Sam Host Radio"), hostName: "Sam Host", timeRange: nil)
        XCTAssertNil(duplicate.hostName)
    }

    func test_metadata_is_hidden_on_the_station_fallback_and_for_unidentified_states() {
        let show = WatchShowPresentation(status: .onAir("Midday Waves"), artworkURL: art,
                                         hostName: "Sam Host", timeRange: "10 AM - 12 PM")
        let hidden = show.metadata(for: .station)
        XCTAssertNil(hidden.hostName)
        XCTAssertNil(hidden.timeRange)
        XCTAssertEqual(show.metadataAccessibilityLabel(for: .station), "")
        for state in [WatchShowStatus.loading, .notListed, .unavailable] {
            let p = WatchShowPresentation(status: state, artworkURL: art, hostName: "Sam Host", timeRange: "10 AM")
            XCTAssertNil(p.hostName)
            XCTAssertNil(p.timeRange)
        }
    }

    // MARK: Artwork model: deterministic success / request error / decode error (injected, no network)

    @MainActor
    func test_artwork_model_success_loads_and_exposes_bytes() async {
        let model = WatchArtworkModel(fetch: { _ in Data([1, 2, 3]) }, canDecode: { !$0.isEmpty })
        XCTAssertEqual(model.load, .loading)
        await model.setURL(art)
        XCTAssertEqual(model.load, .loaded)
        XCTAssertEqual(model.data, Data([1, 2, 3]))
    }

    @MainActor
    func test_artwork_model_request_error_stays_failed_with_no_data() async {
        let model = WatchArtworkModel(fetch: { _ in throw URLError(.notConnectedToInternet) }, canDecode: { _ in true })
        await model.setURL(art)
        XCTAssertEqual(model.load, .failed)
        XCTAssertNil(model.data)
    }

    @MainActor
    func test_artwork_model_decode_error_stays_failed_with_no_data() async {
        let model = WatchArtworkModel(fetch: { _ in Data([9]) }, canDecode: { _ in false })
        await model.setURL(art)
        XCTAssertEqual(model.load, .failed)
        XCTAssertNil(model.data)
    }

    @MainActor
    func test_artwork_model_nil_url_is_final_fallback_and_drops_previous_image() async {
        let model = WatchArtworkModel(fetch: { _ in Data([1]) }, canDecode: { _ in true })
        await model.setURL(art)
        XCTAssertEqual(model.load, .loaded)
        await model.setURL(nil)
        XCTAssertEqual(model.load, .failed)
        XCTAssertNil(model.data)
    }

    @MainActor
    func test_artwork_model_new_show_url_never_keeps_the_previous_image() async {
        let other = URL(string: "https://kxsf.fm/a/evening.jpg")!
        let model = WatchArtworkModel(
            fetch: { url in
                if url == other { throw URLError(.timedOut) }
                return Data([1])
            },
            canDecode: { _ in true }
        )
        await model.setURL(art)
        XCTAssertEqual(model.load, .loaded)
        await model.setURL(other)
        XCTAssertEqual(model.load, .failed)
        XCTAssertNil(model.data)
    }

    // MARK: Artwork model: real ordering (slow fetch, same-URL updates, caller cancellation)

    /// Fetch whose responses are released by the test. Like URLSession, a fetch whose task was
    /// cancelled throws `URLError(.cancelled)` instead of returning bytes.
    private final class GatedFetch: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [URL: CheckedContinuation<Void, Never>] = [:]
        private var started: [URL] = []

        var startedURLs: [URL] { lock.withLock { started } }

        func fetch(_ url: URL) async throws -> Data {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.withLock { started.append(url); waiting[url] = c }
            }
            if Task.isCancelled { throw URLError(.cancelled) }
            return Data(url.absoluteString.utf8)
        }

        func release(_ url: URL) {
            lock.withLock { waiting.removeValue(forKey: url) }?.resume()
        }
    }

    @MainActor
    private func waitUntilStarted(_ gate: GatedFetch, count: Int) async {
        for _ in 0..<1000 where gate.startedURLs.count < count { await Task.yield() }
        XCTAssertGreaterThanOrEqual(gate.startedURLs.count, count)
    }

    @MainActor
    func test_artwork_same_url_update_with_cancelled_caller_does_not_strand_or_fail_load() async {
        let gate = GatedFetch()
        let model = WatchArtworkModel(fetch: { try await gate.fetch($0) }, canDecode: { !$0.isEmpty })
        let first = Task { await model.setURL(art) }
        await waitUntilStarted(gate, count: 1)
        // Host-detail metadata update for the same show: old caller cancelled, new one started.
        first.cancel()
        let second = Task { await model.setURL(art) }
        await Task.yield()
        gate.release(art)
        await first.value
        await second.value
        XCTAssertEqual(model.url, art)
        XCTAssertEqual(model.load, .loaded)
        XCTAssertEqual(model.data, Data(art.absoluteString.utf8))
        XCTAssertEqual(gate.startedURLs, [art], "same URL must not restart the in-flight request")
    }

    @MainActor
    func test_artwork_rapid_same_url_updates_keep_one_request_and_notify_loaded_once() async {
        let gate = GatedFetch()
        let model = WatchArtworkModel(fetch: { try await gate.fetch($0) }, canDecode: { _ in true })
        var loadedNotifications = 0
        model.onChange = { if model.load == .loaded { loadedNotifications += 1 } }
        var tasks: [Task<Void, Never>] = []
        for _ in 0..<5 {
            tasks.last?.cancel()
            tasks.append(Task { await model.setURL(art) })
            await Task.yield()
        }
        await waitUntilStarted(gate, count: 1)
        gate.release(art)
        for task in tasks { await task.value }
        XCTAssertEqual(model.load, .loaded)
        XCTAssertEqual(gate.startedURLs.count, 1)
        XCTAssertEqual(loadedNotifications, 1)
    }

    @MainActor
    func test_artwork_older_result_never_clobbers_newer_url() async {
        let other = URL(string: "https://kxsf.fm/a/evening.jpg")!
        let gate = GatedFetch()
        let model = WatchArtworkModel(fetch: { try await gate.fetch($0) }, canDecode: { _ in true })
        let first = Task { await model.setURL(art) }
        await waitUntilStarted(gate, count: 1)
        let second = Task { await model.setURL(other) }
        await waitUntilStarted(gate, count: 2)
        XCTAssertNil(model.data)
        gate.release(other)
        await second.value
        gate.release(art) // the superseded request finishes late
        await first.value
        XCTAssertEqual(model.url, other)
        XCTAssertEqual(model.load, .loaded)
        XCTAssertEqual(model.data, Data(other.absoluteString.utf8))
    }

    @MainActor
    func test_artwork_older_result_never_clobbers_after_returning_to_nil() async {
        let gate = GatedFetch()
        let model = WatchArtworkModel(fetch: { try await gate.fetch($0) }, canDecode: { _ in true })
        let first = Task { await model.setURL(art) }
        await waitUntilStarted(gate, count: 1)
        await model.setURL(nil)
        gate.release(art)
        await first.value
        XCTAssertNil(model.url)
        XCTAssertNil(model.data)
        XCTAssertEqual(model.load, .failed)
    }

    @MainActor
    func test_artwork_failed_same_url_is_retried() async {
        let calls = LockedCounter()
        let model = WatchArtworkModel(
            fetch: { _ in
                if calls.next() == 1 { throw URLError(.timedOut) }
                return Data([7])
            },
            canDecode: { _ in true }
        )
        await model.setURL(art)
        XCTAssertEqual(model.load, .failed)
        await model.setURL(art)
        XCTAssertEqual(model.load, .loaded)
        XCTAssertEqual(model.data, Data([7]))
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    @MainActor
    func test_model_loads_current_show() async {
        let html = page([article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true)])
        let model = WatchCurrentShowModel(fetchHTML: { html }, now: { mondayMidMorning })
        XCTAssertEqual(model.status, .loading)
        await model.refresh()
        XCTAssertEqual(model.status, .onAir("Midday Waves"))
    }

    @MainActor
    func test_failed_refresh_discards_the_previous_show_instead_of_showing_it_stale() async {
        let html = page([article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true)])
        let box = ResponseBox(.success(html))
        let model = WatchCurrentShowModel(fetchHTML: { try box.get() }, now: { mondayMidMorning })

        await model.refresh()
        XCTAssertEqual(model.status, .onAir("Midday Waves"))

        box.set(.failure(URLError(.notConnectedToInternet)))
        await model.refresh()
        XCTAssertEqual(model.status, .unavailable)

        box.set(.success(html))
        await model.refresh()
        XCTAssertEqual(model.status, .onAir("Midday Waves"))
    }

    @MainActor
    func test_cancelled_refresh_does_not_report_a_failure() async {
        let model = WatchCurrentShowModel(fetchHTML: { throw CancellationError() })
        await model.refresh()
        XCTAssertNotEqual(model.status, .unavailable)
    }
}

// MARK: Detail-page host enrichment

extension WatchCurrentShowTests {
    private func hostPage(_ title: String, host: String?) -> String {
        let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
        // The schedule carries a host only as "<title> with <host>" in the entry title.
        let displayTitle = host.map { "\(title) with \($0)" } ?? title
        let hostLine = ""
        return """
        <h2>Monday</h2>
        <article class="proradio-post">
          <a class="proradio-post__header__link" href="https://kxsf.fm/shows/\(slug)/">
            <h3 class="proradio-post__title">\(displayTitle)</h3>
          </a>
          <p class="proradio-itemmetas">10 AM - 12 PM</p>
          \(hostLine)
          <span>Now Playing</span>
        </article>
        """
    }

    private func detail(host: String) -> String {
        "<h3><a href=\"https://kxsf.fm/members/x/\">\(host)</a></h3>"
    }

    @MainActor
    func test_detail_host_is_used_when_schedule_has_none() async {
        let html = hostPage("Mitches Brew", host: nil)
        let log = FetchLog()
        let model = WatchCurrentShowModel(
            fetchHTML: { html },
            now: { mondayMidMorning },
            fetchDetailHTML: { url in log.record(url); return "<h3><a href=\"https://kxsf.fm/members/mitch-rocket/\">Mitch Rocket</a></h3>" }
        )
        await model.refresh()
        await model.waitForHostEnrichment()
        XCTAssertEqual(model.presentation.status, .onAir("Mitches Brew"))
        XCTAssertEqual(model.presentation.hostName, "Mitch Rocket")
        XCTAssertEqual(model.presentation.bylineText, "with Mitch Rocket")
        XCTAssertEqual(model.presentation.timeRange, "10 AM - 12 PM")
        XCTAssertEqual(log.urls.map(\.absoluteString), ["https://kxsf.fm/shows/mitches-brew/"])

        // A later refresh keeps the learned host without another request.
        await model.refresh()
        await model.waitForHostEnrichment()
        XCTAssertEqual(model.presentation.hostName, "Mitch Rocket")
        XCTAssertEqual(log.urls.count, 1)
    }

    @MainActor
    func test_no_detail_fetch_when_schedule_host_is_present() async {
        let html = hostPage("Midday Waves", host: "Sam Host")
        XCTAssertEqual(KXSFScheduleParser.schedule(in: html).currentShow?.hostName, "Sam Host")
        let log = FetchLog()
        let model = WatchCurrentShowModel(
            fetchHTML: { html },
            now: { mondayMidMorning },
            fetchDetailHTML: { url in log.record(url); return "" }
        )
        await model.refresh()
        await model.waitForHostEnrichment()
        XCTAssertEqual(model.presentation.hostName, "Sam Host")
        XCTAssertTrue(log.urls.isEmpty)
    }

    @MainActor
    func test_missing_or_failed_detail_host_leaves_nil_and_does_not_repeat() async {
        let html = hostPage("Mitches Brew", host: nil)
        for outcome in [Result<String, Error>.success("<p>nothing here</p>"),
                        .failure(URLError(.timedOut))] {
            let log = FetchLog()
            let clock = ClockBox(mondayMidMorning)
            let model = WatchCurrentShowModel(
                fetchHTML: { html },
                now: { clock.date },
                fetchDetailHTML: { url in log.record(url); return try outcome.get() },
                retryInterval: 600
            )
            await model.refresh()
            await model.waitForHostEnrichment()
            XCTAssertEqual(model.presentation.status, .onAir("Mitches Brew"))
            XCTAssertNil(model.presentation.hostName)
            XCTAssertEqual(log.urls.count, 1)

            await model.refresh()
            await model.waitForHostEnrichment()
            XCTAssertEqual(log.urls.count, 1, "no repeated traffic inside the retry interval")

            clock.date = clock.date.addingTimeInterval(601)
            await model.refresh()
            await model.waitForHostEnrichment()
            XCTAssertEqual(log.urls.count, 2, "retries once after the interval")
            XCTAssertNil(model.presentation.hostName)
        }
    }

    @MainActor
    func test_non_https_detail_url_is_never_fetched() async {
        let html = hostPage("Mitches Brew", host: nil).replacingOccurrences(of: "https://kxsf.fm/shows", with: "http://kxsf.fm/shows")
        let log = FetchLog()
        let model = WatchCurrentShowModel(fetchHTML: { html }, now: { mondayMidMorning }, fetchDetailHTML: { url in log.record(url); return "" })
        await model.refresh()
        await model.waitForHostEnrichment()
        XCTAssertTrue(log.urls.isEmpty)
        XCTAssertNil(model.presentation.hostName)
    }

    @MainActor
    func test_stale_detail_host_is_not_applied_to_a_new_show() async {
        let box = ResponseBox(.success(hostPage("Old Show", host: nil)))
        let gate = Gate()
        let model = WatchCurrentShowModel(
            fetchHTML: { try box.get() },
            now: { mondayMidMorning },
            fetchDetailHTML: { url in
                if url.absoluteString.contains("old-show") {
                    await gate.wait()
                    return "<h3><a href=\"https://kxsf.fm/members/o/\">Old Host</a></h3>"
                }
                return "<p>no host</p>"
            }
        )
        await model.refresh()
        while !gate.isWaiting { await Task.yield() }

        box.set(.success(hostPage("New Show", host: nil)))
        await model.refresh()
        await model.waitForHostEnrichment()
        XCTAssertEqual(model.presentation.status, .onAir("New Show"))

        gate.open()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(model.presentation.status, .onAir("New Show"))
        XCTAssertNil(model.presentation.hostName)
    }

    @MainActor
    func test_late_detail_host_is_ignored_after_schedule_becomes_unavailable() async {
        let box = ResponseBox(.success(hostPage("Old Show", host: nil)))
        let gate = Gate()
        let model = WatchCurrentShowModel(
            fetchHTML: { try box.get() },
            now: { mondayMidMorning },
            fetchDetailHTML: { _ in
                await gate.wait()
                return "<h3><a href=\"https://kxsf.fm/members/o/\">Old Host</a></h3>"
            }
        )
        await model.refresh()
        while !gate.isWaiting { await Task.yield() }
        box.set(.failure(URLError(.notConnectedToInternet)))
        await model.refresh()
        XCTAssertEqual(model.presentation, .unavailable)
        gate.open()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(model.presentation, .unavailable)
    }
}

/// Monday 2026-11-16 11:00 station time: inside the fixtures' "10 AM - 12 PM" Monday show, so
/// model tests never depend on the real clock.
private let mondayMidMorning = KXSFStationClock.calendar.date(
    from: DateComponents(year: 2026, month: 11, day: 16, hour: 11, minute: 0))!

private final class FetchLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func record(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
}

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var date: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return continuation != nil }
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened { lock.unlock(); c.resume() } else { continuation = c; lock.unlock() }
        }
    }
    func open() {
        lock.lock(); opened = true
        let c = continuation; continuation = nil
        lock.unlock()
        c?.resume()
    }
}

private final class ResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<String, Error>
    init(_ result: Result<String, Error>) { self.result = result }
    func set(_ new: Result<String, Error>) { lock.lock(); result = new; lock.unlock() }
    func get() throws -> String { lock.lock(); defer { lock.unlock() }; return try result.get() }
}
