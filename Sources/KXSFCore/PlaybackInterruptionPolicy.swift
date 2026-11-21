import Foundation

/// Decides how a live stream reacts to audio-session interruptions (calls, Siri, other
/// audio apps, CarPlay navigation prompts). Platform-neutral so the rules are testable.
///
/// Live radio cannot resume a buffer, so "pause" tears the stream down and "resume" reconnects.
/// The player only resumes after an interruption it caused, and only when the system says to.
public struct PlaybackInterruptionPolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none, pause, resume
    }

    /// True while we are paused because of an interruption that may later allow a resume.
    public private(set) var isResumePending = false

    /// How long after a system-induced pause an interruption-began notification is still
    /// attributed to it. Notification and KVO ordering is not guaranteed, so either may arrive first.
    public static let systemPauseWindow: TimeInterval = 2

    private var systemPausedAt: Date?
    private var routeLostAt: Date?

    public init() {}

    /// The player was stopped by the system (not by the user). If an interruption-began
    /// notification follows within `systemPauseWindow`, it is treated as the cause.
    public mutating func playbackPausedBySystem(at date: Date = .now) {
        systemPausedAt = date
    }

    /// The audio route disappeared (headphones unplugged, Bluetooth/CarPlay disconnected). A route
    /// loss is never a reason to restart audio, and when it sits close to an interruption we cannot
    /// tell which one paused the stream, so we refuse to auto-resume.
    /// Residual risk: relative ordering of route-change and interruption notifications is not
    /// device-validated; an ambiguous overlap errs towards staying paused.
    public mutating func routeBecameUnavailable(at date: Date = .now) {
        routeLostAt = date
        isResumePending = false
    }

    private func routeLossIsNear(_ date: Date) -> Bool {
        guard let routeLostAt else { return false }
        return abs(date.timeIntervalSince(routeLostAt)) <= Self.systemPauseWindow
    }

    /// An interruption began. Only an active (loading/playing) stream is paused and remembered.
    public mutating func interruptionBegan(state: PlaybackState, at date: Date = .now) -> Action {
        let systemPausedAt = self.systemPausedAt
        self.systemPausedAt = nil
        switch state {
        case .loading, .playing:
            // A route loss just before the stream was torn down makes the cause ambiguous.
            isResumePending = !routeLossIsNear(date)
            return .pause
        case .idle:
            // Already stopped by the system just before this notification arrived.
            if let systemPausedAt {
                let elapsed = date.timeIntervalSince(systemPausedAt)
                isResumePending = elapsed >= 0 && elapsed <= Self.systemPauseWindow
                    && !routeLossIsNear(systemPausedAt) && !routeLossIsNear(date)
            } else {
                isResumePending = false
            }
            return .none
        case .failed:
            isResumePending = false
            return .none
        }
    }

    /// An interruption ended. Resumes only if we paused for it, the system says
    /// `shouldResume`, and the user has not changed the player since.
    public mutating func interruptionEnded(shouldResume: Bool, state: PlaybackState) -> Action {
        defer { isResumePending = false }
        guard isResumePending, shouldResume else { return .none }
        switch state {
        case .idle: return .resume
        case .loading, .playing, .failed: return .none
        }
    }

    /// The user explicitly played or paused; any pending automatic resume is void.
    public mutating func userChangedPlayback() {
        isResumePending = false
        systemPausedAt = nil
        routeLostAt = nil
    }
}
