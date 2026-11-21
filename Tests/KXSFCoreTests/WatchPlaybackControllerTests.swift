import XCTest
@testable import KXSFCore

@MainActor
private final class FakeActivator: WatchAudioRouteActivating {
    private(set) var pending: [CheckedContinuation<Void, Error>] = []
    private(set) var activationCount = 0

    func activate() async throws {
        activationCount += 1
        try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func succeed(_ index: Int = 0) { pending[index].resume() }
    func fail(_ index: Int = 0) { pending[index].resume(throwing: URLError(.cancelled)) }
}

@MainActor
private final class FakePlayer: WatchStreamPlayer {
    private(set) var startedURLs: [URL] = []
    private(set) var stopCount = 0
    private var callbacks: [@MainActor @Sendable (WatchStreamStatus) -> Void] = []

    func start(url: URL, onStatus: @escaping @MainActor @Sendable (WatchStreamStatus) -> Void) {
        startedURLs.append(url)
        callbacks.append(onStatus)
    }

    func stop() { stopCount += 1 }

    func report(_ status: WatchStreamStatus, session index: Int? = nil) {
        callbacks[index ?? callbacks.count - 1](status)
    }
}

@MainActor
final class WatchPlaybackControllerTests: XCTestCase {
    private let url = URL(string: "http://stream.kxsf.fm:8000/sfcr")!

    private func make() -> (WatchPlaybackController, FakeActivator, FakePlayer) {
        let activator = FakeActivator()
        let player = FakePlayer()
        return (WatchPlaybackController(streamURL: url, activator: activator, player: player), activator, player)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func test_play_connects_then_reports_playing_only_when_the_player_does() async {
        let (controller, activator, player) = make()
        controller.toggle()
        XCTAssertEqual(controller.state, .connecting)
        await settle()
        XCTAssertTrue(player.startedURLs.isEmpty, "must not start before the route is active")

        activator.succeed()
        await settle()
        XCTAssertEqual(player.startedURLs, [url])
        XCTAssertEqual(controller.state, .connecting, "starting the player is not playing")

        player.report(.buffering)
        XCTAssertEqual(controller.state, .connecting)
        player.report(.playing)
        XCTAssertEqual(controller.state, .playing)
    }

    func test_route_activation_failure_never_plays_and_is_retryable() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.fail()
        await settle()

        XCTAssertEqual(controller.state, .failed(.audioOutputUnavailable))
        XCTAssertTrue(player.startedURLs.isEmpty)

        controller.toggle()
        await settle()
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(activator.activationCount, 2)
        activator.succeed(1)
        await settle()
        XCTAssertEqual(player.startedURLs.count, 1)
    }

    func test_tap_during_connecting_cancels_and_late_activation_is_ignored() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        controller.toggle()
        XCTAssertEqual(controller.state, .idle)

        activator.succeed()
        await settle()
        XCTAssertTrue(player.startedURLs.isEmpty)
        XCTAssertEqual(controller.state, .idle)
    }

    func test_cancel_then_replay_ignores_the_stale_activation() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        controller.toggle()
        controller.toggle()
        await settle()
        XCTAssertEqual(activator.pending.count, 2)

        activator.succeed(0) // stale
        await settle()
        XCTAssertTrue(player.startedURLs.isEmpty)
        activator.succeed(1)
        await settle()
        XCTAssertEqual(player.startedURLs.count, 1)
    }

    func test_stream_failure_is_reported_and_retry_starts_a_new_session() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.succeed()
        await settle()
        player.report(.failed)
        XCTAssertEqual(controller.state, .failed(.streamUnavailable))
        XCTAssertEqual(player.stopCount, 1)

        player.report(.playing, session: 0)
        XCTAssertEqual(controller.state, .failed(.streamUnavailable), "late callbacks from a dead session are ignored")

        controller.toggle()
        XCTAssertEqual(controller.state, .connecting)
        await settle()
        activator.succeed(1)
        await settle()
        player.report(.playing)
        XCTAssertEqual(controller.state, .playing)
    }

    func test_initial_paused_report_does_not_cancel_connecting_but_pause_after_playing_stops() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.succeed()
        await settle()

        player.report(.paused)
        XCTAssertEqual(controller.state, .connecting)
        player.report(.playing)
        player.report(.paused)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(player.stopCount, 1)
    }

    func test_user_pause_stops_the_player() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.succeed()
        await settle()
        player.report(.playing)

        controller.toggle()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(player.stopCount, 1)
        player.report(.playing, session: 0)
        XCTAssertEqual(controller.state, .idle)
    }

    func test_interruption_pauses_and_resumes_only_when_the_system_allows() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.succeed()
        await settle()
        player.report(.playing)

        controller.interruptionBegan()
        XCTAssertEqual(controller.state, .idle)
        controller.interruptionEnded(shouldResume: true)
        XCTAssertEqual(controller.state, .connecting)
        await settle()
        activator.succeed(1)
        await settle()
        XCTAssertEqual(player.startedURLs.count, 2)

        player.report(.playing)
        controller.interruptionBegan()
        controller.interruptionEnded(shouldResume: false)
        XCTAssertEqual(controller.state, .idle)
    }

    func test_user_pause_during_interruption_voids_the_automatic_resume() async {
        let (controller, activator, player) = make()
        controller.toggle()
        await settle()
        activator.succeed()
        await settle()
        player.report(.playing)

        controller.interruptionBegan()
        controller.toggle() // user starts…
        await settle()
        controller.toggle() // …then stops again
        controller.interruptionEnded(shouldResume: true)
        XCTAssertEqual(controller.state, .idle)
    }

    func test_route_loss_stops_playback_and_is_ignored_when_idle() async {
        let (controller, activator, player) = make()
        controller.audioRouteLost()
        XCTAssertEqual(player.stopCount, 0)

        controller.toggle()
        await settle()
        activator.succeed()
        await settle()
        player.report(.playing)
        controller.audioRouteLost()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(player.stopCount, 1)
    }

    func test_presentation_labels_match_state() {
        XCTAssertEqual(WatchPlaybackPresentation(state: .idle).control, .play)
        XCTAssertEqual(WatchPlaybackPresentation(state: .connecting).control, .connecting)
        XCTAssertEqual(WatchPlaybackPresentation(state: .playing).control, .pause)
        XCTAssertEqual(WatchPlaybackPresentation(state: .playing).accessibilityLabel, "Pause KXSF live stream")
        let failed = WatchPlaybackPresentation(state: .failed(.streamUnavailable))
        XCTAssertEqual(failed.control, .play)
        XCTAssertNotNil(failed.errorMessage)
        XCTAssertNotNil(WatchPlaybackPresentation(state: .failed(.audioOutputUnavailable)).errorMessage)
        XCTAssertNil(WatchPlaybackPresentation(state: .idle).errorMessage)
    }
}
