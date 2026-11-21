import Foundation
import Testing
@testable import KXSFCore

/// Deterministic tests for how AVPlayer `timeControlStatus` observations map to app state.
/// These exercise the same reducer `AudioPlayerService` calls from its KVO observer.
struct PlaybackObservationTests {
    private func reduce(
        _ state: PlaybackState,
        _ control: PlayerTimeControl,
        itemFailed: Bool = false,
        confirmed: Bool
    ) -> PlaybackState {
        state.applying(timeControl: control, itemFailed: itemFailed, hasConfirmedPlaying: confirmed)
    }

    @Test func initialPausedWhileLoadingStaysLoading() {
        #expect(reduce(.loading, .paused, confirmed: false) == .loading)
    }

    @Test func systemPauseAfterRealPlayingBecomesIdle() {
        #expect(reduce(.playing, .paused, confirmed: true) == .idle)
    }

    @Test func systemPauseDuringRebufferAfterPlayingBecomesIdle() {
        #expect(reduce(.loading, .paused, confirmed: true) == .idle)
    }

    @Test func bufferingAfterPlayingIsLoadingNotIdle() {
        #expect(reduce(.playing, .waiting, confirmed: true) == .loading)
    }

    @Test func playingIsPlaying() {
        #expect(reduce(.loading, .playing, confirmed: false) == .playing)
    }

    @Test func failedItemWinsOverPause() {
        #expect(reduce(.loading, .paused, itemFailed: true, confirmed: false) == .failed(.streamUnavailable))
        #expect(reduce(.playing, .paused, itemFailed: true, confirmed: true) == .failed(.streamUnavailable))
    }

    @Test func unknownStatusFails() {
        #expect(reduce(.loading, .unknown, confirmed: false) == .failed(.streamUnavailable))
    }

    @Test func pauseNeverRevivesIdleOrFailed() {
        #expect(reduce(.idle, .paused, confirmed: true) == .idle)
        #expect(reduce(.failed(.streamUnavailable), .paused, confirmed: true) == .failed(.streamUnavailable))
    }
}

struct PlaybackSystemPauseRaceTests {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func systemPauseThenInterruptionBeganStillResumesWhenAllowed() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        #expect(policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(0.2)) == .none)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .resume)
    }

    @Test func systemPauseThenInterruptionWithoutShouldResumeDoesNotResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        _ = policy.interruptionBegan(state: .idle, at: t0)
        #expect(policy.interruptionEnded(shouldResume: false, state: .idle) == .none)
    }

    @Test func staleSystemPauseDoesNotArmResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        _ = policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(60))
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func clockMovingBackwardsDoesNotArmResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        _ = policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(-5))
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func userActionVoidsSystemPause() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        policy.userChangedPlayback()
        _ = policy.interruptionBegan(state: .idle, at: t0)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func systemPauseIsConsumedByOneInterruption() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        _ = policy.interruptionBegan(state: .idle, at: t0)
        _ = policy.interruptionEnded(shouldResume: true, state: .idle)
        _ = policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(0.5))
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }
}
