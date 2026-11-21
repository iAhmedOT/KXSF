import KXSFCore
import XCTest

final class WatchTitleMarqueeTests: XCTestCase {
    // MARK: Overflow threshold (measured widths, not a word/character guess)

    func test_title_that_fits_or_exactly_fills_the_slot_does_not_overflow() {
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 80, availableWidth: 94, allowsMotion: true), .singleLine(overflows: false))
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 94, availableWidth: 94, allowsMotion: true), .singleLine(overflows: false))
        // Layout rounding within tolerance is not overflow.
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 94.5, availableWidth: 94, allowsMotion: true), .singleLine(overflows: false))
    }

    func test_title_wider_than_the_slot_overflows() {
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 94.6, availableWidth: 94, allowsMotion: true), .singleLine(overflows: true))
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 880, availableWidth: 94, allowsMotion: true), .singleLine(overflows: true))
    }

    func test_unmeasured_widths_never_overflow() {
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 0, availableWidth: 94, allowsMotion: true), .singleLine(overflows: false))
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 880, availableWidth: 0, allowsMotion: true), .singleLine(overflows: false))
        XCTAssertNil(WatchTitleMarquee.plan(textWidth: 880, availableWidth: 0, allowsMotion: true, isActive: true))
    }

    // MARK: Motion plan

    func test_short_title_never_moves() {
        XCTAssertNil(WatchTitleMarquee.plan(textWidth: 40, availableWidth: 94, allowsMotion: true, isActive: true))
    }

    func test_long_title_moves_its_width_plus_gap_at_constant_speed() throws {
        let plan = try XCTUnwrap(WatchTitleMarquee.plan(textWidth: 268, availableWidth: 94, allowsMotion: true, isActive: true))
        XCTAssertEqual(plan.travel, 268 + WatchTitleMarquee.gap)
        XCTAssertEqual(plan.duration, plan.travel / WatchTitleMarquee.speed, accuracy: 1e-9)
        XCTAssertEqual(plan.duration, 10, accuracy: 1e-9)
        XCTAssertTrue((25...35).contains(WatchTitleMarquee.speed))
        XCTAssertTrue((1...2).contains(WatchTitleMarquee.startPause))
    }

    func test_reduce_motion_or_accessibility_sizes_wrap_and_never_move() {
        XCTAssertEqual(WatchTitleMarquee.layout(textWidth: 880, availableWidth: 94, allowsMotion: false), .wrapped)
        XCTAssertNil(WatchTitleMarquee.plan(textWidth: 880, availableWidth: 94, allowsMotion: false, isActive: true))
    }

    func test_inactive_app_never_moves_even_when_overflowing() {
        XCTAssertNil(WatchTitleMarquee.plan(textWidth: 880, availableWidth: 94, allowsMotion: true, isActive: false))
    }

    // MARK: Restart key

    func test_new_title_width_motion_or_activity_restarts_the_loop() {
        let base = WatchTitleMarquee.RunKey(text: "A", textWidth: 300, availableWidth: 94, allowsMotion: true, isActive: true)
        XCTAssertNotEqual(base, .init(text: "B", textWidth: 300, availableWidth: 94, allowsMotion: true, isActive: true))
        XCTAssertNotEqual(base, .init(text: "A", textWidth: 340, availableWidth: 94, allowsMotion: true, isActive: true))
        XCTAssertNotEqual(base, .init(text: "A", textWidth: 300, availableWidth: 110, allowsMotion: true, isActive: true))
        XCTAssertNotEqual(base, .init(text: "A", textWidth: 300, availableWidth: 94, allowsMotion: false, isActive: true))
        XCTAssertNotEqual(base, .init(text: "A", textWidth: 300, availableWidth: 94, allowsMotion: true, isActive: false))
    }

    func test_new_title_plan_uses_only_the_new_measurement() throws {
        let long = WatchTitleMarquee.RunKey(text: "Long", textWidth: 600, availableWidth: 94, allowsMotion: true, isActive: true)
        let short = WatchTitleMarquee.RunKey(text: "Short", textWidth: 50, availableWidth: 94, allowsMotion: true, isActive: true)
        XCTAssertEqual(try XCTUnwrap(long.plan).travel, 600 + WatchTitleMarquee.gap)
        XCTAssertNil(short.plan, "A short replacement title must stop moving")
    }

    // MARK: Time-driven offset

    func test_offset_rests_at_start_during_the_start_pause() throws {
        let plan = try XCTUnwrap(WatchTitleMarquee.plan(textWidth: 268, availableWidth: 94, allowsMotion: true, isActive: true))
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: -1, plan: plan), 0)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: 0, plan: plan), 0)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: WatchTitleMarquee.startPause, plan: plan), 0)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: .nan, plan: plan), 0)
    }

    func test_offset_moves_left_at_constant_speed_then_holds_at_travel() throws {
        let plan = try XCTUnwrap(WatchTitleMarquee.plan(textWidth: 268, availableWidth: 94, allowsMotion: true, isActive: true))
        let pause = WatchTitleMarquee.startPause
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: pause + 1, plan: plan), -WatchTitleMarquee.speed, accuracy: 1e-9)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: pause + 2, plan: plan), -2 * WatchTitleMarquee.speed, accuracy: 1e-9)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: pause + plan.duration, plan: plan), -plan.travel, accuracy: 1e-9)
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: pause + plan.duration + WatchTitleMarquee.settle / 2, plan: plan), -plan.travel, accuracy: 1e-9)
        // Never past travel: the second copy lands exactly where the first began.
        for step in 0..<200 {
            let offset = WatchTitleMarquee.offset(elapsed: Double(step) * 0.1, plan: plan)
            XCTAssertLessThanOrEqual(offset, 0)
            XCTAssertGreaterThanOrEqual(offset, -plan.travel - 1e-9)
        }
    }

    func test_offset_repeats_every_cycle_from_rest() throws {
        let plan = try XCTUnwrap(WatchTitleMarquee.plan(textWidth: 268, availableWidth: 94, allowsMotion: true, isActive: true))
        let cycle = WatchTitleMarquee.startPause + plan.duration + WatchTitleMarquee.settle
        XCTAssertEqual(WatchTitleMarquee.offset(elapsed: cycle + 0.5, plan: plan), 0)
        XCTAssertEqual(
            WatchTitleMarquee.offset(elapsed: cycle + WatchTitleMarquee.startPause + 3, plan: plan),
            WatchTitleMarquee.offset(elapsed: WatchTitleMarquee.startPause + 3, plan: plan),
            accuracy: 1e-6
        )
    }

    func test_sub_pixel_remeasurement_does_not_restart_the_loop() {
        let a = WatchTitleMarquee.RunKey(text: "A", textWidth: 300.1, availableWidth: 94.05, allowsMotion: true, isActive: true)
        let b = WatchTitleMarquee.RunKey(text: "A", textWidth: 299.9, availableWidth: 93.95, allowsMotion: true, isActive: true)
        XCTAssertEqual(a, b)
    }
}
