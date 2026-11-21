import Foundation
import Testing
@testable import KXSFCore

struct PlaybackInterruptionPolicyTests {
    @Test func activeStreamIsPausedAndResumedWhenSystemAllows() {
        for active in [PlaybackState.loading, .playing] {
            var policy = PlaybackInterruptionPolicy()
            #expect(policy.interruptionBegan(state: active) == .pause)
            #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .resume)
        }
    }

    @Test func doesNotResumeWithoutSystemPermission() {
        var policy = PlaybackInterruptionPolicy()
        _ = policy.interruptionBegan(state: .playing)
        #expect(policy.interruptionEnded(shouldResume: false, state: .idle) == .none)
        #expect(!policy.isResumePending)
    }

    @Test func inactiveStreamIsNeverStartedByAnInterruption() {
        for inactive in [PlaybackState.idle, .failed(.streamUnavailable)] {
            var policy = PlaybackInterruptionPolicy()
            #expect(policy.interruptionBegan(state: inactive) == .none)
            #expect(policy.interruptionEnded(shouldResume: true, state: inactive) == .none)
        }
    }

    @Test func userActionDuringInterruptionVoidsResume() {
        var policy = PlaybackInterruptionPolicy()
        _ = policy.interruptionBegan(state: .playing)
        policy.userChangedPlayback()
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func doesNotResumeIfPlayerIsAlreadyActiveOrFailed() {
        for state in [PlaybackState.loading, .playing, .failed(.streamUnavailable)] {
            var policy = PlaybackInterruptionPolicy()
            _ = policy.interruptionBegan(state: .playing)
            #expect(policy.interruptionEnded(shouldResume: true, state: state) == .none)
        }
    }

    @Test func endWithoutBeginIsNoOp() {
        var policy = PlaybackInterruptionPolicy()
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    // MARK: - Route loss vs. interruption race

    private let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func routeLossPauseFollowedByUnrelatedCallDoesNotAutoResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        policy.routeBecameUnavailable(at: t0.addingTimeInterval(0.1))
        #expect(policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(1)) == .none)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func routeLossReportedAfterInterruptionBeganStillBlocksResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        #expect(policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(0.5)) == .none)
        policy.routeBecameUnavailable(at: t0.addingTimeInterval(0.6))
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func routeLossJustBeforeCallPausesButDoesNotResume() {
        var policy = PlaybackInterruptionPolicy()
        policy.routeBecameUnavailable(at: t0)
        #expect(policy.interruptionBegan(state: .playing, at: t0.addingTimeInterval(0.5)) == .pause)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func staleRouteLossDoesNotBlockALaterGenuineInterruption() {
        var policy = PlaybackInterruptionPolicy()
        policy.routeBecameUnavailable(at: t0)
        #expect(policy.interruptionBegan(state: .playing, at: t0.addingTimeInterval(60)) == .pause)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .resume)
    }

    @Test func systemPauseThenInterruptionStillResumesWithoutRouteLoss() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        #expect(policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(0.5)) == .none)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .resume)
    }

    @Test func userActionAfterSystemPauseVoidsLaterAttribution() {
        var policy = PlaybackInterruptionPolicy()
        policy.playbackPausedBySystem(at: t0)
        policy.userChangedPlayback()
        #expect(policy.interruptionBegan(state: .idle, at: t0.addingTimeInterval(0.5)) == .none)
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }

    @Test func routeLossAfterUserPauseDoesNotCreateResume() {
        var policy = PlaybackInterruptionPolicy()
        _ = policy.interruptionBegan(state: .playing, at: t0)
        policy.userChangedPlayback()
        policy.routeBecameUnavailable(at: t0.addingTimeInterval(1))
        #expect(policy.interruptionEnded(shouldResume: true, state: .idle) == .none)
    }
}
