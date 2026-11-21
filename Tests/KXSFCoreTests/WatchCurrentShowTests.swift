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
        XCTAssertEqual(WatchCurrentShowResolver.status(inScheduleHTML: html), .onAir("Midday Waves"))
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
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html)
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
        let result = WatchCurrentShowResolver.presentation(inScheduleHTML: html)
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
        let model = WatchCurrentShowModel(fetchHTML: { try box.get() })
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

    @MainActor
    func test_model_loads_current_show() async {
        let html = page([article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true)])
        let model = WatchCurrentShowModel(fetchHTML: { html })
        XCTAssertEqual(model.status, .loading)
        await model.refresh()
        XCTAssertEqual(model.status, .onAir("Midday Waves"))
    }

    @MainActor
    func test_failed_refresh_discards_the_previous_show_instead_of_showing_it_stale() async {
        let html = page([article(title: "Midday Waves", time: "10 AM - 12 PM", nowPlaying: true)])
        let box = ResponseBox(.success(html))
        let model = WatchCurrentShowModel(fetchHTML: { try box.get() })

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

private final class ResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<String, Error>
    init(_ result: Result<String, Error>) { self.result = result }
    func set(_ new: Result<String, Error>) { lock.lock(); result = new; lock.unlock() }
    func get() throws -> String { lock.lock(); defer { lock.unlock() }; return try result.get() }
}
