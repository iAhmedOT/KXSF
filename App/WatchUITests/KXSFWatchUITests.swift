import XCTest

/// Launches the real KXSFWatch app. These tests prove UI state transitions only.
/// They never prove audible playback: the simulator has no audio route to verify.
final class KXSFWatchUITests: XCTestCase {
    private let idleLabel = "Play KXSF live stream"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func wait(for predicate: String, on element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private let longTitle = "The Extraordinarily Long Overnight Community Radio Show of Late Night Jazz, Dub and Field Recordings from the Bay"

    // MARK: Status card (iOS Listen tab statusPanel + playbackControl, adapted to the watch)
    //
    // The schedule is replaced by the debug-only `-KXSFWatchUITestSchedule` fixture, which
    // still runs the real parser and resolver. These prove layout and fallback copy only.

    /// Asserts the card is the station fallback: official logo + "KXSF" together, no show
    /// title, no status/eyebrow wording.
    @MainActor
    private func assertStationCard(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.staticTexts["watch-station-text"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), file: file, line: line)
        XCTAssertTrue(wait(for: "label == 'KXSF'", on: title, timeout: 20), "Title was '\(title.label)'", file: file, line: line)
        let logo = element("watch-station-logo", in: app)
        XCTAssertTrue(logo.exists, "Station logo must accompany the station name", file: file, line: line)
        XCTAssertEqual(logo.label, "KXSF logo", file: file, line: line)
        XCTAssertFalse(app.staticTexts["watch-show-text"].exists, "No show title may appear on the station card", file: file, line: line)
        XCTAssertFalse(element("watch-show-artwork", in: app).exists, file: file, line: line)
        for banned in ["watch-status-eyebrow", "SAN FRANCISCO", "NOW PLAYING", "ON AIR NOW", "Show unavailable", "Show not listed", "Checking show…", longTitle] {
            XCTAssertFalse(app.staticTexts[banned].exists, "'\(banned)' must not be shown", file: file, line: line)
        }
    }

    /// A show whose title is very long but whose artwork cannot load (the fixture host does
    /// not resolve, a real request error) must not show that title: the card stays the
    /// station logo + "KXSF", on screen, with a control of at least 44pt.
    @MainActor
    func test_long_title_without_loaded_artwork_stays_station_and_on_screen() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "long"])
        assertStationCard(app)
        let title = app.staticTexts["watch-station-text"]

        let card = element("watch-status-card", in: app)
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(card.exists)
        XCTAssertFalse(app.staticTexts["watch-status-eyebrow"].exists, "The card must not have an eyebrow")
        XCTAssertTrue(button.exists)

        let screen = app.frame
        let tolerance: CGFloat = 1
        XCTAssertGreaterThanOrEqual(card.frame.minX, screen.minX - tolerance)
        XCTAssertLessThanOrEqual(card.frame.maxX, screen.maxX + tolerance)
        // The station name is fully inside the card.
        XCTAssertGreaterThanOrEqual(title.frame.minX, card.frame.minX - tolerance)
        XCTAssertLessThanOrEqual(title.frame.maxX, card.frame.maxX + tolerance)
        XCTAssertGreaterThanOrEqual(title.frame.minY, card.frame.minY - tolerance)
        XCTAssertLessThanOrEqual(title.frame.maxY, card.frame.maxY + tolerance)

        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        XCTAssertGreaterThanOrEqual(button.frame.minX, screen.minX - tolerance)
        XCTAssertLessThanOrEqual(button.frame.maxX, screen.maxX + tolerance)
        XCTAssertEqual(button.label, idleLabel)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// Regression for the 40mm clipping defect: at default text size the idle circle and the
    /// status card must both sit fully inside the screen without scrolling, and the circle
    /// must be hittable and at least 44pt. Runs on whichever watch the destination is, so it
    /// is most meaningful on the smallest (40mm) simulator/device.
    @MainActor
    func test_idle_control_and_status_card_fit_the_viewport_without_scrolling() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "unlisted"])
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        let card = element("watch-status-card", in: app)
        XCTAssertTrue(card.exists)
        // Let the measured-height layout pass settle.
        Thread.sleep(forTimeInterval: 1)

        let screen = app.frame
        let tolerance: CGFloat = 1
        let buttonFrame = button.frame
        XCTAssertGreaterThanOrEqual(buttonFrame.width, 44)
        XCTAssertGreaterThanOrEqual(buttonFrame.height, 44)
        XCTAssertGreaterThanOrEqual(buttonFrame.minX, screen.minX - tolerance)
        XCTAssertLessThanOrEqual(buttonFrame.maxX, screen.maxX + tolerance)
        XCTAssertGreaterThanOrEqual(buttonFrame.minY, screen.minY - tolerance)
        XCTAssertLessThanOrEqual(buttonFrame.maxY, screen.maxY + tolerance, "Idle control is clipped at the bottom of the screen")
        XCTAssertTrue(screen.insetBy(dx: -tolerance, dy: -tolerance).contains(buttonFrame), "Control not fully inside the viewport")
        XCTAssertTrue(screen.insetBy(dx: -tolerance, dy: -tolerance).contains(card.frame), "Status card not fully inside the viewport")
        XCTAssertLessThanOrEqual(card.frame.maxY, buttonFrame.minY + tolerance, "Card and control overlap")
        XCTAssertTrue(button.isHittable, "Idle control is not hittable without scrolling")
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// With a long title the screen scrolls rather than clipping: the button is reachable.
    @MainActor
    func test_long_title_screen_scrolls_so_the_control_stays_reachable() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "long"])
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        for _ in 0..<4 where !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, "Play button could not be scrolled into reach")
    }

    @MainActor
    func test_unlisted_show_shows_station_logo_and_name_and_playback_is_still_offered() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "unlisted"])
        assertStationCard(app)
        add(XCTAttachment(screenshot: app.screenshot()))
        let button = app.buttons["watch-play-button"]
        XCTAssertEqual(button.label, idleLabel)
        XCTAssertEqual(button.value as? String, "Stopped")
    }

    @MainActor
    func test_schedule_failure_shows_station_logo_and_name_and_never_invents_a_show() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "failure"])
        assertStationCard(app)
        add(XCTAttachment(screenshot: app.screenshot()))
        XCTAssertEqual(app.buttons["watch-play-button"].label, idleLabel)
    }

    /// One screen, one button: the card has no extra controls and the app has no navigation.
    @MainActor
    func test_screen_has_exactly_one_button_and_no_navigation() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "unlisted"])
        XCTAssertTrue(app.buttons["watch-play-button"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.buttons.count, 1)
        XCTAssertEqual(app.navigationBars.count, 0)
        XCTAssertEqual(app.tabBars.count, 0)
    }

    /// After a failed play the error is reported by the button and its separate message; the
    /// card itself stays artwork + title (no status text enters it).
    @MainActor
    func test_error_state_is_separate_from_the_card() {
        let app = launch(arguments: ["-KXSFWatchUITestNoAudioRoute", "-KXSFWatchUITestSchedule", "unlisted"])
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        button.tap()
        XCTAssertTrue(wait(for: "value == 'No audio output'", on: button, timeout: 15))
        XCTAssertFalse(app.staticTexts["STREAM STATUS"].exists)
        XCTAssertFalse(app.staticTexts["watch-status-eyebrow"].exists)
        XCTAssertTrue(app.staticTexts["watch-error-message"].exists)
        let card = element("watch-status-card", in: app)
        XCTAssertFalse(card.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'No audio output'")).count > 0,
                       "Error text must not be inside the show card")
    }

    // MARK: Artwork + title card, 40mm/46mm bounds

    /// Known show with an artwork URL whose request fails (the fixture host `artwork.invalid`
    /// never resolves; nothing is faked as a success): the card must stay the station logo +
    /// "KXSF" and must NOT pair the logo with "Midday Waves". Card and button fit the viewport
    /// at default text size and are hittable without scrolling.
    @MainActor
    func test_known_show_with_failed_artwork_request_stays_station_and_everything_fits() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "known"])
        assertStationCard(app)
        // Give the failing request time to finish, then confirm it never flipped to the show.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(app.staticTexts["Midday Waves"].exists, "Show title must not appear without its artwork")
        assertStationCard(app)
        let title = app.staticTexts["watch-station-text"]
        let card = element("watch-status-card", in: app)
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(card.exists)
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        // Only text inside the card is the station name.
        XCTAssertEqual(card.staticTexts.count, 1, "Card text elements: \(card.staticTexts.allElementsBoundByIndex.map(\.label))")
        // Title sits right of the logo (HStack), inside the card.
        let tolerance: CGFloat = 1
        XCTAssertGreaterThanOrEqual(title.frame.minX, card.frame.minX - tolerance)
        XCTAssertLessThanOrEqual(title.frame.maxX, card.frame.maxX + tolerance)

        Thread.sleep(forTimeInterval: 1)
        let screen = app.frame.insetBy(dx: -tolerance, dy: -tolerance)
        XCTAssertTrue(screen.contains(card.frame), "Card not fully inside the viewport: \(card.frame) vs \(app.frame)")
        XCTAssertTrue(screen.contains(button.frame), "Button not fully inside the viewport: \(button.frame) vs \(app.frame)")
        XCTAssertLessThanOrEqual(card.frame.maxY, button.frame.minY + tolerance, "Card and control overlap")
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        XCTAssertEqual(button.frame.width, button.frame.height, accuracy: 1, "Control stays round")
        XCTAssertTrue(button.isHittable, "Control is not hittable without scrolling")
        XCTAssertEqual(button.label, idleLabel)
        XCTAssertEqual(app.buttons.count, 1)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    // MARK: Artwork-success card (debug-only injected artwork bytes)
    //
    // `-KXSFWatchUITestArtwork success` supplies embedded, decodable PNG bytes for the fixture
    // artwork URL only. The schedule parser, resolver, decode check and card logic are real.
    // Screenshot launch args (Pixel): `-KXSFWatchUITestSchedule known -KXSFWatchUITestArtwork success`
    // and, for the long title on 40mm: `-KXSFWatchUITestSchedule long-art -KXSFWatchUITestArtwork success`.

    /// Waits for the show title + artwork pair, then asserts the station card is entirely gone.
    @MainActor
    private func assertShowCard(_ app: XCUIApplication, title expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.staticTexts["watch-show-text"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), "Show title never appeared", file: file, line: line)
        XCTAssertTrue(wait(for: "label == '\(expected)'", on: title, timeout: 20), "Title was '\(title.label)'", file: file, line: line)
        let artwork = element("watch-show-artwork", in: app)
        XCTAssertTrue(artwork.waitForExistence(timeout: 5), "Artwork must appear with the title", file: file, line: line)
        XCTAssertEqual(artwork.label, "\(expected) artwork", file: file, line: line)
        XCTAssertFalse(app.staticTexts["watch-station-text"].exists, "Station name must not appear on the show card", file: file, line: line)
        XCTAssertFalse(element("watch-station-logo", in: app).exists, "Station logo must not appear on the show card", file: file, line: line)
        for banned in ["KXSF", "watch-status-eyebrow", "NOW PLAYING", "ON AIR NOW", "Show unavailable", "Show not listed", "Checking show…", "STREAM STATUS"] {
            XCTAssertFalse(app.staticTexts[banned].exists, "'\(banned)' must not be shown", file: file, line: line)
        }
    }

    @MainActor
    private func assertShowCardLayout(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let card = element("watch-status-card", in: app)
        let artwork = element("watch-show-artwork", in: app)
        let title = app.staticTexts["watch-show-text"]
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(card.exists && button.exists, file: file, line: line)
        Thread.sleep(forTimeInterval: 1)
        let tolerance: CGFloat = 1
        let screen = app.frame.insetBy(dx: -tolerance, dy: -tolerance)
        let cardBounds = card.frame.insetBy(dx: -tolerance, dy: -tolerance)
        XCTAssertTrue(screen.contains(card.frame), "Card outside viewport: \(card.frame) vs \(app.frame)", file: file, line: line)
        XCTAssertTrue(cardBounds.contains(artwork.frame), "Artwork clipped by card: \(artwork.frame) vs \(card.frame)", file: file, line: line)
        XCTAssertTrue(cardBounds.contains(title.frame), "Title clipped by card: \(title.frame) vs \(card.frame)", file: file, line: line)
        XCTAssertGreaterThan(artwork.frame.width, 0, file: file, line: line)
        XCTAssertGreaterThan(title.frame.height, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(artwork.frame.maxX, title.frame.minX + tolerance, "Artwork and title overlap", file: file, line: line)
        XCTAssertLessThanOrEqual(card.frame.maxY, button.frame.minY + tolerance, "Card and control overlap", file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, file: file, line: line)
        XCTAssertEqual(button.label, idleLabel, file: file, line: line)
        XCTAssertEqual(app.buttons.count, 1, file: file, line: line)
    }

    @MainActor
    func test_known_show_with_successful_artwork_shows_artwork_and_title_as_a_pair() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "known", "-KXSFWatchUITestArtwork", "success"])
        assertShowCard(app, title: "Midday Waves")
        assertShowCardLayout(app)
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(screenContains(app, button.frame), "Button not fully inside the viewport: \(button.frame)")
        XCTAssertTrue(button.isHittable, "Control is not hittable without scrolling")
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// Long title with artwork loaded: the pair appears, nothing is clipped by the card, the
    /// title is ONE line (marquee, not wrapped or scaled), it visibly moves, VoiceOver still
    /// gets the full title exactly once, and the control stays reachable (scrolling allowed).
    @MainActor
    func test_long_title_with_successful_artwork_is_a_moving_one_line_marquee_and_control_stays_reachable() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "long-art", "-KXSFWatchUITestArtwork", "success"])
        assertShowCard(app, title: longTitle)
        assertShowCardLayout(app)
        let title = app.staticTexts["watch-show-text"]
        let artwork = element("watch-show-artwork", in: app)
        // One .headline line is shorter than the 36pt artwork; two lines would be taller.
        XCTAssertLessThanOrEqual(title.frame.height, artwork.frame.height + 1, "Long title must be one line, was \(title.frame)")
        assertFullTitleExposedOnce(app, longTitle)

        let frames = titleFrames(title, count: 16, interval: 0.5)
        XCTAssertGreaterThanOrEqual(Set(frames).count, 3, "Overflowing title did not visibly scroll across 16 frames")
        assertFullTitleExposedOnce(app, longTitle)
        // While it is scrolling, the moving copies must not widen the card or the title slot.
        assertShowCardLayout(app)
        XCTAssertLessThanOrEqual(title.frame.width, app.frame.width, "Title slot widened by the marquee: \(title.frame)")

        let button = app.buttons["watch-play-button"]
        for _ in 0..<4 where !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, "Play button could not be scrolled into reach")
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    // MARK: Title marquee
    //
    // Motion is observed, not assumed: consecutive screenshots of the title element (its
    // frame is the fixed, clipped title slot) are compared pixel-for-pixel via PNG bytes.

    /// Captures `count` screenshots of `element`, `interval` seconds apart. The first, a middle
    /// and the last frame are attached for review.
    @MainActor
    private func titleFrames(_ element: XCUIElement, count: Int, interval: TimeInterval) -> [Data] {
        var frames: [Data] = []
        for index in 0..<count {
            if index > 0 { Thread.sleep(forTimeInterval: interval) }
            let shot = element.screenshot()
            frames.append(shot.pngRepresentation)
            if index == 0 || index == count / 2 || index == count - 1 {
                let attachment = XCTAttachment(screenshot: shot)
                attachment.name = "title-frame-\(index)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        return frames
    }

    /// The full title is one accessibility element (decorative moving/measuring copies hidden).
    @MainActor
    private func assertFullTitleExposedOnce(_ app: XCUIApplication, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", expected))
        XCTAssertEqual(matches.count, 1, "Full title must be exposed exactly once", file: file, line: line)
        let card = element("watch-status-card", in: app)
        XCTAssertEqual(card.staticTexts.count, 1, "Card text elements: \(card.staticTexts.allElementsBoundByIndex.map(\.label))", file: file, line: line)
        XCTAssertEqual(app.buttons.count, 1, "The title must not add a control", file: file, line: line)
    }

    /// A title that fits ("KXSF") never moves: every frame over 4s (well past the 1.5s start
    /// pause, when an overflowing title would already be scrolling) is pixel-identical.
    @MainActor
    func test_short_title_stays_stationary() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "unlisted"])
        assertStationCard(app)
        let title = app.staticTexts["watch-station-text"]
        Thread.sleep(forTimeInterval: 1)
        let frames = titleFrames(title, count: 9, interval: 0.5)
        XCTAssertEqual(Set(frames).count, 1, "Short title moved or flickered")
        assertFullTitleExposedOnce(app, "KXSF")
    }

    /// Reduce Motion (Debug launch-argument override of the system setting): no marquee, the
    /// complete title wraps over several lines at full size, nothing moves, VoiceOver gets it
    /// once, and the control is still reachable by scrolling.
    @MainActor
    func test_reduce_motion_wraps_full_title_without_motion() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "long-art", "-KXSFWatchUITestArtwork", "success", "-KXSFWatchUITestReduceMotion"])
        assertShowCard(app, title: longTitle)
        assertWrappedStationaryLongTitle(app)
    }

    /// Accessibility text size: full title wraps (never scaled, never moving), control reachable.
    /// Skips only when the simulator ignores the content-size launch argument, detected
    /// independently by the control not taking its accessibility-size diameter (<= 64pt).
    @MainActor
    func test_accessibility_text_size_wraps_full_title_without_motion() throws {
        let app = launch(arguments: [
            "-KXSFWatchUITestSchedule", "long-art", "-KXSFWatchUITestArtwork", "success",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        assertShowCard(app, title: longTitle)
        let button = app.buttons["watch-play-button"]
        guard button.frame.width <= 65 else {
            throw XCTSkip("Content-size launch argument not honored here (control \(button.frame.width)pt)")
        }
        assertWrappedStationaryLongTitle(app)
    }

    @MainActor
    private func assertWrappedStationaryLongTitle(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.staticTexts["watch-show-text"]
        let artwork = element("watch-show-artwork", in: app)
        let card = element("watch-status-card", in: app)
        let button = app.buttons["watch-play-button"]
        Thread.sleep(forTimeInterval: 1)
        let tolerance: CGFloat = 1
        XCTAssertGreaterThan(title.frame.height, artwork.frame.height * 2, "Full title must wrap over several lines, was \(title.frame)", file: file, line: line)
        let cardBounds = card.frame.insetBy(dx: -tolerance, dy: -tolerance)
        XCTAssertTrue(cardBounds.contains(title.frame), "Title clipped by card: \(title.frame) vs \(card.frame)", file: file, line: line)
        XCTAssertTrue(cardBounds.contains(artwork.frame), "Artwork clipped by card", file: file, line: line)
        XCTAssertLessThanOrEqual(card.frame.maxY, button.frame.minY + tolerance, "Card and control overlap", file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, file: file, line: line)
        assertFullTitleExposedOnce(app, longTitle, file: file, line: line)

        let frames = titleFrames(title, count: 7, interval: 0.5)
        XCTAssertEqual(Set(frames).count, 1, "Title moved with motion disabled", file: file, line: line)

        for _ in 0..<6 where !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, "Play button could not be scrolled into reach", file: file, line: line)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    @MainActor
    private func screenContains(_ app: XCUIApplication, _ frame: CGRect) -> Bool {
        app.frame.insetBy(dx: -1, dy: -1).contains(frame)
    }

    /// Known show without artwork: the station logo + "KXSF" (never the title alone), same fit.
    @MainActor
    func test_known_show_without_artwork_uses_station_logo_and_name_and_still_fits() {
        let app = launch(arguments: ["-KXSFWatchUITestSchedule", "known-no-art"])
        assertStationCard(app)
        XCTAssertFalse(app.staticTexts["Midday Waves"].exists, "Show title must not appear without its artwork")
        let card = element("watch-status-card", in: app)
        let button = app.buttons["watch-play-button"]
        Thread.sleep(forTimeInterval: 1)
        let tolerance: CGFloat = 1
        let screen = app.frame.insetBy(dx: -tolerance, dy: -tolerance)
        XCTAssertTrue(screen.contains(card.frame))
        XCTAssertTrue(screen.contains(button.frame))
        XCTAssertTrue(button.isHittable)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// Real launch, real route and stream. Whatever the simulator does with the tap, the
    /// control must leave the idle state, report one of the truthful states, and be
    /// stoppable. The observed state is recorded; "Playing" here is the app's report,
    /// not evidence that sound came out of anything.
    @MainActor
    func test_tapping_play_on_the_real_app_leaves_idle_and_reports_a_truthful_state() {
        let app = launch()
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "Play button not found")
        XCTAssertEqual(button.label, idleLabel)
        XCTAssertEqual(button.value as? String, "Stopped")

        button.tap()

        XCTAssertTrue(
            wait(for: "label != %@".replacingOccurrences(of: "%@", with: "'\(idleLabel)'"), on: button, timeout: 30),
            "Tap did not change the control from idle"
        )
        // Label and value are read from ONE accessibility snapshot per poll. Reading them via
        // separate queries can straddle a Connecting -> Playing transition and pair mismatched
        // halves. Poll (bounded) until a single snapshot holds an allowed coherent pair.
        let allowed: [String: String] = [
            "Connecting": "Cancel connection to KXSF",
            "Playing": "Pause KXSF live stream",
            "No audio output": "Retry KXSF live stream",
            "Stream unavailable": "Retry KXSF live stream",
        ]
        var observedValue = ""
        var observedLabel = ""
        var lastSeen = ""
        let deadline = Date().addingTimeInterval(15)
        var coherent = false
        repeat {
            if let snapshot = try? button.snapshot() {
                let value = snapshot.value as? String ?? ""
                let label = snapshot.label
                lastSeen = "'\(value)' / '\(label)'"
                if let expected = allowed[value], expected == label {
                    observedValue = value
                    observedLabel = label
                    coherent = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        XCTAssertTrue(coherent, "No allowed (value, label) pair in a single snapshot; last saw \(lastSeen)")

        let note = XCTAttachment(string: "Observed after tap: \(observedValue) (\(observedLabel)). UI state only; audio output is not verified.")
        note.lifetime = .keepAlways
        add(note)
        add(XCTAttachment(screenshot: app.screenshot()))

        // Error states must show their message; active states must be cancellable to idle.
        if observedValue == "No audio output" || observedValue == "Stream unavailable" {
            XCTAssertTrue(app.staticTexts["watch-error-message"].waitForExistence(timeout: 5))
        } else {
            // Re-read: it may have moved between Connecting and Playing; either way one tap stops it.
            if button.value as? String == "Connecting" || button.value as? String == "Playing" {
                button.tap()
                XCTAssertTrue(wait(for: "value == 'Stopped'", on: button, timeout: 15), "Second tap did not return to Stopped")
                XCTAssertEqual(button.label, idleLabel)
            }
        }
    }

    // MARK: Full-screen station backdrop
    //
    // The backdrop is decorative (accessibility-hidden, non-hit-testable) and sits behind the
    // content. It cannot be queried directly; these prove it does not cover the control or
    // disturb the card/control/error layout.

    /// A raw screen-coordinate tap at the control's centre (hit-testing whatever is on top,
    /// not the accessibility element) must reach the control, and the resulting error layout
    /// keeps card, control and message stacked without overlap and inside the screen width.
    @MainActor
    func test_backdrop_does_not_intercept_the_control_or_overlap_the_layout() {
        let app = launch(arguments: ["-KXSFWatchUITestNoAudioRoute", "-KXSFWatchUITestSchedule", "unlisted"])
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        assertStationCard(app)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(button.isHittable, "Control is not hittable over the backdrop")
        XCTAssertEqual(button.value as? String, "Stopped")
        XCTAssertEqual(app.buttons.count, 1, "The backdrop must not add any control")
        add(XCTAttachment(screenshot: app.screenshot()))

        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        origin.withOffset(CGVector(dx: button.frame.midX - app.frame.minX, dy: button.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(wait(for: "value == 'No audio output'", on: button, timeout: 15), "Screen tap did not reach the control")

        let card = element("watch-status-card", in: app)
        let message = app.staticTexts["watch-error-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let tolerance: CGFloat = 1
        XCTAssertLessThanOrEqual(card.frame.maxY, button.frame.minY + tolerance, "Card and control overlap")
        XCTAssertLessThanOrEqual(button.frame.maxY, message.frame.minY + tolerance, "Control and error message overlap")
        for frame in [card.frame, button.frame, message.frame] {
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX - tolerance)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX + tolerance)
        }
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// Deterministic: the debug-only launch argument replaces just the audio-route seam with
    /// one that always fails. This tests the app's error presentation and retry, not audio.
    @MainActor
    func test_play_with_no_audio_route_shows_a_truthful_error_and_stays_retryable() {
        let app = launch(arguments: ["-KXSFWatchUITestNoAudioRoute"])
        let button = app.buttons["watch-play-button"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        XCTAssertEqual(button.label, idleLabel)

        button.tap()

        XCTAssertTrue(wait(for: "value == 'No audio output'", on: button, timeout: 15))
        XCTAssertEqual(button.label, "Retry KXSF live stream")
        let message = app.staticTexts["watch-error-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("No audio output"))
        XCTAssertNotEqual(button.value as? String, "Playing")

        // Retry is offered and fails the same way, never silently "playing".
        button.tap()
        XCTAssertTrue(wait(for: "value == 'No audio output'", on: button, timeout: 15))
    }
}
