import XCTest
@testable import KXSFCore

/// All schedule data here is synthetic fixture HTML/values, not a capture of the live site.
final class StaleMarkerAndScheduleCacheTests: XCTestCase {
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

    private func page(day: String = "Monday", _ articles: [String]) -> String {
        "<h2>\(day)</h2>" + articles.joined(separator: "\n")
    }

    /// 2026-11-16 is a Monday in station time.
    private func station(_ d: Int, _ h: Int, _ m: Int) -> Date {
        KXSFStationClock.calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }

    private func status(_ html: String, _ at: Date) -> WatchShowStatus {
        WatchCurrentShowResolver.status(inScheduleHTML: html, at: at)
    }

    // MARK: A. Stale valid-range marker

    func test_ended_marker_yields_to_the_one_unambiguous_current_show() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Power Machine", "4 PM - 6 PM", marked: false)])
        XCTAssertEqual(status(html, station(16, 16, 31)), .onAir("Power Machine"))
    }

    func test_marker_still_in_range_keeps_winning() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Power Machine", "4 PM - 6 PM", marked: false)])
        XCTAssertEqual(status(html, station(16, 14, 59)), .onAir("Carolyn"))
    }

    func test_equal_endpoints_of_marker_range_exclusive_end_boundary() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Next Up", "3 PM - 5 PM", marked: false)])
        // End is exclusive: at 3:00 the marked show has ended and the next one is unambiguous.
        XCTAssertEqual(status(html, station(16, 15, 0)), .onAir("Next Up"))
        XCTAssertEqual(status(html, station(16, 14, 59)), .onAir("Carolyn"))
    }

    // APPROVED BEHAVIOR CHANGE (2.3): these three used to keep the ended marker ("Carolyn"). A
    // fully readable marker range that excludes now is stale; with no single unambiguous clock
    // match the answer is "no program" (.notListed), never the stale marker. Not weakened: the
    // assertions now pin the approved outcome.
    func test_ended_marker_with_no_alternative_is_no_program_not_the_stale_marker() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Power Machine", "5 PM - 6 PM", marked: false)])
        XCTAssertEqual(status(html, station(16, 16, 31)), .notListed)
    }

    func test_ambiguous_alternative_is_no_program_not_the_stale_marker() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Overlap A", "4 PM - 6 PM", marked: false),
                         article("Overlap B", "4 PM - 7 PM", marked: false)])
        XCTAssertEqual(status(html, station(16, 16, 31)), .notListed)
    }

    func test_unreadable_other_entry_makes_alternative_ambiguous_so_no_program() {
        let html = page([article("Carolyn", "12 PM - 3 PM", marked: true),
                         article("Power Machine", "4 PM - 6 PM", marked: false),
                         article("Mystery", "sometime", marked: false)])
        XCTAssertEqual(status(html, station(16, 16, 31)), .notListed)
    }

    func test_marker_not_yet_started_is_not_treated_as_stale() {
        let html = page([article("Morning", "8 AM - 10 AM", marked: false),
                         article("Midday", "10 AM - 12 PM", marked: true)])
        XCTAssertEqual(status(html, station(16, 9, 0)), .onAir("Midday"))
    }

    func test_valid_overnight_marker_is_not_declared_stale() {
        let overnight = page(day: "Monday", [article("Late", "10 PM - 2 AM", marked: true),
                                              article("Clocked", "11 PM - 11:30 PM", marked: false)])
        XCTAssertEqual(status(overnight, station(16, 23, 10)), .onAir("Late"))
    }

    // APPROVED BEHAVIOR CHANGE (2.3): a marker listed for another weekday whose readable range
    // does not contain now used to win; it is now stale (no program).
    func test_marker_on_another_weekday_is_stale_and_gives_no_program() {
        let otherDay = page(day: "Tuesday", [article("Tuesday Show", "12 PM - 3 PM", marked: true)])
        XCTAssertEqual(status(otherDay, station(16, 16, 31)), .notListed)
    }

    func test_unreadable_marker_range_keeps_the_marker() {
        let html = page([article("Special Live", "all day", marked: true),
                         article("Power Machine", "4 PM - 6 PM", marked: false)])
        XCTAssertEqual(status(html, station(16, 16, 31)), .onAir("Special Live"))
    }

    // MARK: B. Schedule cache envelope

    private func sampleSchedule(marked: Bool = true) -> KXSFSchedule {
        KXSFScheduleParser.schedule(in: page([article("Carolyn", "12 PM - 3 PM", marked: marked),
                                              article("Power Machine", "4 PM - 6 PM", marked: false)]))
    }

    func test_cache_round_trips_within_age_and_drops_the_now_playing_flag() throws {
        let fetched = station(16, 12, 0)
        let envelope = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: sampleSchedule(), fetchedAt: fetched))
        let data = try XCTUnwrap(envelope.encoded())
        let restored = try XCTUnwrap(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: fetched.addingTimeInterval(3600)))
        XCTAssertEqual(restored.fetchedAt, fetched)
        XCTAssertEqual(restored.schedule.shows.map(\.name), ["Carolyn", "Power Machine"])
        XCTAssertFalse(restored.schedule.shows.contains(where: \.isNowPlaying))
    }

    func test_expired_future_dated_or_corrupt_cache_is_rejected() throws {
        let fetched = station(16, 12, 0)
        let data = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: sampleSchedule(), fetchedAt: fetched)?.encoded())
        let tooOld = fetched.addingTimeInterval(KXSFScheduleCacheEnvelope.maxAge + 1)
        XCTAssertNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: tooOld))
        XCTAssertNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: fetched.addingTimeInterval(-60)))
        XCTAssertNil(KXSFScheduleCacheEnvelope.restoreSchedule(from: Data("not json".utf8), now: fetched))
    }

    /// An old v1 saved copy written before the parser correction still holds the website's
    /// malformed Blue Lew range. Restore must apply the same correction, keep the saved copy
    /// (same fetchedAt) and leave valid/other values untouched. Synthetic data only.
    func test_restore_corrects_old_saved_blue_lew_range_without_discarding_the_copy() throws {
        let blueLew = URL(string: "https://kxsf.fm/shows/the-blue-lew-show-2pm/")!
        let other = URL(string: "https://kxsf.fm/shows/synthetic-other/")!
        func show(_ name: String, _ day: KXSFWeekday, _ range: String, _ url: URL) -> KXSFShow {
            KXSFShow(day: day, name: name, timeRange: range, detailURL: url,
                     artworkURL: nil, hostName: nil, isNowPlaying: false)
        }
        let old = KXSFSchedule(sections: [
            KXSFScheduleSection(day: .monday, shows: [
                show("The Blue Lew Show", .monday, "2:00 pm - 2:00 pm", blueLew),
                show("Synthetic Other", .monday, "4:00 pm - 6:00 pm", other)]),
            KXSFScheduleSection(day: .tuesday, shows: [
                show("The Blue Lew Show", .tuesday, "2:00 pm - 2:00 pm", blueLew)])
        ])
        let fetched = station(16, 12, 0)
        let data = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: old, fetchedAt: fetched)?.encoded())
        let restored = try XCTUnwrap(KXSFScheduleCacheEnvelope.restoreSchedule(from: data, now: station(16, 13, 0)))
        XCTAssertEqual(restored.fetchedAt, fetched)
        let monday = restored.schedule.shows.filter { $0.day == .monday }
        XCTAssertEqual(monday.first { $0.name == "The Blue Lew Show" }?.timeRange, "2:00 pm - 4:00 pm")
        XCTAssertEqual(monday.first { $0.name == "Synthetic Other" }?.timeRange, "4:00 pm - 6:00 pm")
        // Guard stays exact: the same text on another day is not corrected.
        XCTAssertEqual(restored.schedule.shows.first { $0.day == .tuesday }?.timeRange, "2:00 pm - 2:00 pm")
        XCTAssertFalse(restored.schedule.shows.contains(where: \.isNowPlaying))

        // A valid new time for the same show stays untouched.
        let future = KXSFSchedule(sections: [KXSFScheduleSection(day: .monday, shows: [
            show("The Blue Lew Show", .monday, "3:00 pm - 5:00 pm", blueLew)])])
        let data2 = try XCTUnwrap(KXSFScheduleCacheEnvelope(schedule: future, fetchedAt: fetched)?.encoded())
        let restored2 = try XCTUnwrap(KXSFScheduleCacheEnvelope.restoreSchedule(from: data2, now: station(16, 13, 0)))
        XCTAssertEqual(restored2.schedule.shows.first?.timeRange, "3:00 pm - 5:00 pm")
    }

    func test_empty_schedule_is_never_cached() {
        XCTAssertNil(KXSFScheduleCacheEnvelope(schedule: KXSFSchedule(sections: []), fetchedAt: Date()))
    }

    // MARK: C. KXSF Rewind eligibility (synthetic fixtures only)

    private func rewind(
        _ schedule: KXSFSchedule, at now: Date, savedCopy: Bool = false,
        fetchedAgo: TimeInterval? = 60, failed: Bool = false, currentShow: KXSFShow? = nil
    ) -> Bool {
        KXSFRewindPolicy.isEligible(
            schedule: schedule, isSavedCopy: savedCopy,
            liveFetchedAt: fetchedAgo.map { now.addingTimeInterval(-$0) },
            lastRefreshFailed: failed, currentShow: currentShow, now: now)
    }

    /// Carolyn 12-3 PM, Power Machine 4-6 PM (Monday): 3:00-4:00 PM is a real gap.
    func test_valid_loaded_live_schedule_gap_is_rewind() {
        let schedule = sampleSchedule(marked: false)
        let gap = station(16, 15, 30)
        XCTAssertNil(schedule.currentShow(at: gap))
        XCTAssertTrue(KXSFRewindPolicy.isGenuineGap(in: schedule, at: gap))
        XCTAssertTrue(rewind(schedule, at: gap))
        // Boundaries: end is exclusive, next start inclusive.
        XCTAssertTrue(rewind(schedule, at: station(16, 15, 0)))
        XCTAssertFalse(rewind(schedule, at: station(16, 14, 59)))
        XCTAssertFalse(rewind(schedule, at: station(16, 16, 0)))
    }

    func test_known_show_is_never_rewind() {
        let schedule = sampleSchedule(marked: false)
        let during = station(16, 13, 0)
        let show = schedule.currentShow(at: during)
        XCTAssertEqual(show?.name, "Carolyn")
        XCTAssertFalse(rewind(schedule, at: during, currentShow: show))
        XCTAssertFalse(rewind(schedule, at: during))
        // Even a hypothetical gap state with a show handed in stays a show, not Rewind.
        XCTAssertFalse(rewind(schedule, at: station(16, 15, 30), currentShow: show))
    }

    func test_empty_loading_failed_saved_and_stale_states_are_not_rewind() {
        let schedule = sampleSchedule(marked: false)
        let gap = station(16, 15, 30)
        XCTAssertFalse(rewind(KXSFSchedule(sections: []), at: gap))          // empty
        XCTAssertFalse(rewind(schedule, at: gap, fetchedAgo: nil))            // never loaded live (initial/outage)
        XCTAssertFalse(rewind(schedule, at: gap, failed: true))               // last refresh failed
        XCTAssertFalse(rewind(schedule, at: gap, savedCopy: true))            // restored saved copy
        XCTAssertFalse(rewind(schedule, at: gap, fetchedAgo: KXSFRewindPolicy.maxLiveAge + 1)) // stale fetch
        XCTAssertTrue(rewind(schedule, at: gap, fetchedAgo: KXSFRewindPolicy.maxLiveAge))
        XCTAssertFalse(rewind(schedule, at: gap, fetchedAgo: -5))             // fetched "in the future"
    }

    func test_unreadable_start_only_equal_endpoint_or_marked_schedules_are_not_rewind() {
        let gap = station(16, 15, 30)
        func schedule(_ articles: [String]) -> KXSFSchedule { KXSFScheduleParser.schedule(in: page(articles)) }
        let unreadable = schedule([article("Carolyn", "12 PM - 3 PM", marked: false),
                                   article("Mystery", "TBA", marked: false)])
        let startOnly = schedule([article("Carolyn", "12 PM - 3 PM", marked: false),
                                  article("Open", "2:00 pm - 2:00 pm", marked: false)])
        let overlap = schedule([article("A", "3 PM - 5 PM", marked: false),
                                article("B", "4 PM - 6 PM", marked: false)])
        // Unreadable today, and a start-only show today with no later known start, still block.
        for candidate in [unreadable, startOnly] {
            XCTAssertFalse(rewind(candidate, at: gap))
        }
        // A marker whose readable range is still current blocks (Carolyn 12-3 marked at 1 PM).
        XCTAssertFalse(rewind(sampleSchedule(marked: true), at: station(16, 13, 0)))
        // Overlap at 4:30 PM: the clock does not place exactly one show, so no Rewind either.
        XCTAssertFalse(rewind(overlap, at: station(16, 16, 30)))
    }

    // MARK: D. Scoped ambiguity (defect: unrelated-day entries must not disable Rewind)

    private func week(_ days: [(String, [String])]) -> KXSFSchedule {
        KXSFScheduleParser.schedule(in: days.map { page(day: $0.0, $0.1) }.joined(separator: "\n"))
    }

    /// Parser-produced weekly fixture shaped like the live page: an equal-endpoint entry on
    /// another weekday plus an unreadable one, and a real Monday gap 3-4 PM.
    func test_weekly_schedule_with_other_day_equal_endpoint_still_has_gap() {
        let schedule = week([
            ("Monday", [article("Carolyn", "12 PM - 3 PM", marked: false),
                        article("Power Machine", "4 PM - 6 PM", marked: false)]),
            ("Wednesday", [article("Open", "2:00 pm - 2:00 pm", marked: false),
                           article("Mystery", "TBA", marked: false)]),
        ])
        XCTAssertEqual(schedule.shows.count, 4)
        let gap = station(16, 15, 30)
        XCTAssertTrue(KXSFRewindPolicy.isGenuineGap(in: schedule, at: gap))
        XCTAssertTrue(rewind(schedule, at: gap))
        XCTAssertFalse(rewind(schedule, at: station(16, 13, 0)))   // a show is on
        XCTAssertFalse(rewind(schedule, at: station(16, 16, 30)))
    }

    func test_start_only_later_today_does_not_block_earlier_gap() {
        let schedule = week([("Monday", [article("Carolyn", "12 PM - 3 PM", marked: false),
                                         article("Late Open", "8:00 pm - 8:00 pm", marked: false)])])
        XCTAssertTrue(rewind(schedule, at: station(16, 15, 30)))
        XCTAssertFalse(rewind(schedule, at: station(16, 20, 30))) // started, end unknown
    }

    func test_start_only_earlier_today_blocks_unless_a_later_known_start_proves_it_ended() {
        let blocked = week([("Monday", [article("Open", "2:00 pm - 2:00 pm", marked: false),
                                        article("Early", "8 AM - 9 AM", marked: false)])])
        XCTAssertFalse(rewind(blocked, at: station(16, 15, 30)))
        let ended = week([("Monday", [article("Open", "2:00 pm - 2:00 pm", marked: false),
                                      article("After", "2:30 PM - 3 PM", marked: false)])])
        XCTAssertTrue(rewind(ended, at: station(16, 15, 30)))
    }

    func test_unreadable_today_blocks_but_unreadable_other_day_does_not() {
        let today = week([("Monday", [article("Carolyn", "12 PM - 3 PM", marked: false),
                                      article("Mystery", "TBA", marked: false)])])
        XCTAssertFalse(rewind(today, at: station(16, 15, 30)))
        let other = week([("Monday", [article("Carolyn", "12 PM - 3 PM", marked: false)]),
                          ("Friday", [article("Mystery", "TBA", marked: false)])])
        XCTAssertTrue(rewind(other, at: station(16, 15, 30)))
    }

    func test_overnight_show_from_yesterday_blocks_and_ends_exclusively() {
        let schedule = week([("Sunday", [article("Late", "10 PM - 2 AM", marked: false)]),
                             ("Monday", [article("Day", "6 AM - 9 AM", marked: false)])])
        XCTAssertFalse(rewind(schedule, at: station(16, 1, 0)))
        XCTAssertTrue(rewind(schedule, at: station(16, 2, 0)))
    }

    func test_yesterday_start_only_without_later_start_may_run_overnight_but_other_days_do_not() {
        let sundayOnly = week([("Sunday", [article("Open", "10:00 pm - 10:00 pm", marked: false)]),
                               ("Monday", [article("Day", "6 AM - 9 AM", marked: false)])])
        XCTAssertFalse(rewind(sundayOnly, at: station(16, 1, 0)))
        XCTAssertTrue(rewind(sundayOnly, at: station(16, 10, 0)))   // Monday's 6 AM start proves it ended
        let tuesday = week([("Tuesday", [article("Open", "10:00 pm - 10:00 pm", marked: false)]),
                            ("Monday", [article("Day", "6 AM - 9 AM", marked: false)])])
        XCTAssertTrue(rewind(tuesday, at: station(16, 1, 0)))
    }

    func test_stale_marker_is_ignored_but_current_or_unverifiable_marker_blocks() {
        let stale = sampleSchedule(marked: true)                    // marker Carolyn 12-3 PM
        XCTAssertTrue(rewind(stale, at: station(16, 15, 30)))
        XCTAssertFalse(rewind(stale, at: station(16, 14, 0)))       // current marker
        let otherDay = week([("Tuesday", [article("Tue", "12 PM - 3 PM", marked: true)]),
                             ("Monday", [article("Carolyn", "12 PM - 2 PM", marked: false)])])
        XCTAssertTrue(rewind(otherDay, at: station(16, 15, 30)))    // readable marker on another day is off-time
        let unreadable = week([("Monday", [article("Special", "all day", marked: true)])])
        XCTAssertFalse(rewind(unreadable, at: station(16, 15, 30)))
        let equal = week([("Monday", [article("Open", "2:00 pm - 2:00 pm", marked: true),
                                      article("Carolyn", "12 PM - 1 PM", marked: false)])])
        XCTAssertFalse(rewind(equal, at: station(16, 15, 30)))      // untrusted marker is never ignored
        let notStarted = week([("Monday", [article("Later", "8 PM - 9 PM", marked: true),
                                           article("Carolyn", "12 PM - 3 PM", marked: false)])])
        XCTAssertFalse(rewind(notStarted, at: station(16, 15, 30)))
    }

    func test_dst_spring_forward_and_fall_back_gaps() {
        let cal = KXSFStationClock.calendar
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        // 2026-03-08 (Sunday) spring forward: 1-3 AM show is one real hour; 3:30 AM is after it.
        let spring = week([("Sunday", [article("Night", "1 AM - 3 AM", marked: false),
                                       article("Morning", "6 AM - 8 AM", marked: false)])])
        XCTAssertFalse(rewind(spring, at: at(2026, 3, 8, 1, 30)))
        XCTAssertTrue(rewind(spring, at: at(2026, 3, 8, 4, 0)))
        // 2026-11-01 (Sunday) fall back: 12-3 AM spans four real hours.
        let fall = week([("Sunday", [article("Night", "12 AM - 3 AM", marked: false),
                                     article("Morning", "6 AM - 8 AM", marked: false)])])
        let threeAM = at(2026, 11, 1, 3, 0)
        XCTAssertTrue(rewind(fall, at: threeAM))
        XCTAssertFalse(rewind(fall, at: threeAM.addingTimeInterval(-60)))
    }

    func test_wash_colors_never_leak_between_show_and_rewind() {
        let show = sampleSchedule(marked: false).currentShow(at: station(16, 13, 0))
        let showColors = [ArtworkRGB(red: 0.5, green: 0.1, blue: 0.1)]
        let logoColors = [ArtworkRGB(red: 0.1, green: 0.5, blue: 0.1)]
        // Known show: its own palette, even when empty (missing art) and even if flagged rewind.
        XCTAssertEqual(KXSFRewindPolicy.washColors(currentShow: show, showPalette: showColors, isRewind: false, logoPalette: logoColors), showColors)
        XCTAssertEqual(KXSFRewindPolicy.washColors(currentShow: show, showPalette: [], isRewind: true, logoPalette: logoColors), [])
        // Rewind gap: logo colours. Any other no-show state: nothing (honest dark fallback).
        XCTAssertEqual(KXSFRewindPolicy.washColors(currentShow: nil, showPalette: [], isRewind: true, logoPalette: logoColors), logoColors)
        XCTAssertEqual(KXSFRewindPolicy.washColors(currentShow: nil, showPalette: [], isRewind: false, logoPalette: logoColors), [])
    }

    /// The bundled logo asset (not a synthetic palette) yields multiple distinct colours through
    /// the production extractor at the app's 32px sample size. Skipped when ImageIO is unavailable.
    func test_real_logo_asset_yields_multicolour_palette() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Assets.xcassets/KXSFLogo.imageset/logo.png")
        let data = try Data(contentsOf: url)
        let pixels = try XCTUnwrap(KXSFLogoSampleHelper.rgba(from: data, side: 32))
        let palette = ArtworkPalette.extract(rgba: pixels.rgba, width: pixels.width, height: pixels.height)
        XCTAssertGreaterThanOrEqual(palette.count, 2, "logo stripes should produce several colours")
        XCTAssertEqual(palette, ArtworkPalette.extract(rgba: pixels.rgba, width: pixels.width, height: pixels.height),
                       "deterministic")
    }
}

#if canImport(ImageIO)
import ImageIO
import CoreGraphics

/// Test-only mirror of the app's thumbnail + RGBA8 sampling.
private enum KXSFLogoSampleHelper {
    static func rgba(from data: Data, side: Int) -> (rgba: [UInt8], width: Int, height: Int)? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (pixels, w, h) : nil
    }
}
#else
private enum KXSFLogoSampleHelper {
    static func rgba(from data: Data, side: Int) -> (rgba: [UInt8], width: Int, height: Int)? { nil }
}
#endif
