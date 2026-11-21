/// What the play control and its accessibility description show for a player state.
/// No persistent written status: idle is play, loading is a spinner, and pause is shown
/// only once the player confirms playback (`.playing`). An error is visible only on failure.
public struct PlaybackPresentation: Equatable, Sendable {
    public enum Control: Equatable, Sendable {
        case play, loading, pause
    }

    public let control: Control
    public let accessibilityLabel: String
    public let accessibilityValue: String
    public let errorMessage: String?

    public init(state: PlaybackState) {
        switch state {
        case .idle:
            control = .play
            accessibilityLabel = "Play KXSF live stream"
            accessibilityValue = "Stopped"
            errorMessage = nil
        case .loading:
            control = .loading
            accessibilityLabel = "Cancel connection to KXSF"
            accessibilityValue = "Connecting"
            errorMessage = nil
        case .playing:
            control = .pause
            accessibilityLabel = "Pause KXSF live stream"
            accessibilityValue = "Playing"
            errorMessage = nil
        case .failed:
            control = .play
            accessibilityLabel = "Retry KXSF live stream"
            accessibilityValue = "Stream unavailable"
            errorMessage = "Stream unavailable. Try again."
        }
    }
}

public enum PlaybackEvent: Equatable, Sendable {
    case playRequested
}

/// Platform-neutral mirror of `AVPlayer.TimeControlStatus`.
public enum PlayerTimeControl: Equatable, Sendable {
    case paused, waiting, playing, unknown
}

public enum PlaybackFailure: Equatable, Sendable {
    case streamUnavailable
}

public enum PlaybackState: Equatable, Sendable {
    case idle
    case loading
    case playing
    case failed(PlaybackFailure)

    /// Loading or playing audio may continue in the background, so the schedule keeps refreshing.
    public var keepsScheduleRefreshing: Bool {
        switch self {
        case .loading, .playing: true
        case .idle, .failed: false
        }
    }

    public var isPlaying: Bool {
        switch self {
        case .playing:
            true
        case .idle, .loading, .failed:
            false
        }
    }

    /// Maps an AVPlayer `timeControlStatus` observation to app state.
    ///
    /// A `paused` status right after `play()` (the initial KVO callback) is not a stop: it is
    /// ignored while loading. Once playback was confirmed on this player, a `paused` status that
    /// the app did not request (the app's own stop tears the observer down first) means the
    /// system stopped it, so the state becomes `.idle` rather than staying `.playing`.
    /// Buffering (`waiting`) is always `.loading`, never stopped.
    public func applying(
        timeControl: PlayerTimeControl,
        itemFailed: Bool,
        hasConfirmedPlaying: Bool
    ) -> PlaybackState {
        switch timeControl {
        case .playing:
            return .playing
        case .waiting:
            return .loading
        case .paused:
            if itemFailed { return .failed(.streamUnavailable) }
            switch self {
            case .playing, .loading:
                return hasConfirmedPlaying ? .idle : self
            case .idle, .failed:
                return self
            }
        case .unknown:
            return .failed(.streamUnavailable)
        }
    }

    public func applying(_ event: PlaybackEvent) -> PlaybackState {
        switch (self, event) {
        case (.idle, .playRequested), (.failed, .playRequested):
            .loading
        default:
            self
        }
    }
}
