import Foundation

public enum WatchPlaybackFailure: Equatable, Sendable {
    case streamUnavailable
    /// Audio route activation failed or was dismissed; nothing was played.
    case audioOutputUnavailable
}

public enum WatchPlaybackState: Equatable, Sendable {
    case idle
    case connecting
    case playing
    case failed(WatchPlaybackFailure)

    public var isActive: Bool {
        switch self {
        case .connecting, .playing: true
        case .idle, .failed: false
        }
    }
}

/// What the player reports. Mirrors AVPlayer's `timeControlStatus` plus item failure.
public enum WatchStreamStatus: Equatable, Sendable {
    case buffering
    case playing
    case paused
    case failed
}

/// The single play control, its accessibility text, and any error line.
public struct WatchPlaybackPresentation: Equatable, Sendable {
    public enum Control: Equatable, Sendable { case play, connecting, pause }

    public let control: Control
    public let accessibilityLabel: String
    public let accessibilityValue: String
    public let errorMessage: String?

    public init(state: WatchPlaybackState) {
        switch state {
        case .idle:
            control = .play
            accessibilityLabel = "Play KXSF live stream"
            accessibilityValue = "Stopped"
            errorMessage = nil
        case .connecting:
            control = .connecting
            accessibilityLabel = "Cancel connection to KXSF"
            accessibilityValue = "Connecting"
            errorMessage = nil
        case .playing:
            control = .pause
            accessibilityLabel = "Pause KXSF live stream"
            accessibilityValue = "Playing"
            errorMessage = nil
        case .failed(.streamUnavailable):
            control = .play
            accessibilityLabel = "Retry KXSF live stream"
            accessibilityValue = "Stream unavailable"
            errorMessage = "Stream unavailable. Tap to retry."
        case .failed(.audioOutputUnavailable):
            control = .play
            accessibilityLabel = "Retry KXSF live stream"
            accessibilityValue = "No audio output"
            errorMessage = "No audio output. Connect Bluetooth headphones, then tap to retry."
        }
    }
}

/// Seam over the watch audio route (AVAudioSession `.playback` + `.longFormAudio`
/// `activate(options:)`). Throws when no route was chosen or activation failed.
@MainActor
public protocol WatchAudioRouteActivating {
    func activate() async throws
}

/// Seam over AVPlayer. The callback belongs to this `start`; implementations must stop
/// reporting after `stop()`.
@MainActor
public protocol WatchStreamPlayer: AnyObject {
    func start(url: URL, onStatus: @escaping @MainActor @Sendable (WatchStreamStatus) -> Void)
    func stop()
}

/// Playback state machine for the watch. It claims `playing` only when the player says so,
/// never starts the player if route activation fails or the tap was cancelled, and treats
/// a live stream as non-resumable (a pause tears it down).
@MainActor
public final class WatchPlaybackController {
    public private(set) var state: WatchPlaybackState = .idle {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    public var onStateChange: (@MainActor (WatchPlaybackState) -> Void)?

    private let streamURL: URL
    private let activator: any WatchAudioRouteActivating
    private let player: any WatchStreamPlayer
    private var interruptionPolicy = PlaybackInterruptionPolicy()
    private var generation = 0
    private var startTask: Task<Void, Never>?

    public init(
        streamURL: URL,
        activator: any WatchAudioRouteActivating,
        player: any WatchStreamPlayer
    ) {
        self.streamURL = streamURL
        self.activator = activator
        self.player = player
    }

    /// The one user action: connecting/playing → stop (cancels a pending connection),
    /// idle/failed → start (retry).
    public func toggle() {
        interruptionPolicy.userChangedPlayback()
        if state.isActive { stop() } else { start() }
    }

    public func stop() {
        generation += 1
        startTask?.cancel()
        startTask = nil
        player.stop()
        state = .idle
    }

    // MARK: Interruptions and routes

    public func interruptionBegan() {
        if interruptionPolicy.interruptionBegan(state: policyState) == .pause {
            stop()
        }
    }

    public func interruptionEnded(shouldResume: Bool) {
        if interruptionPolicy.interruptionEnded(shouldResume: shouldResume, state: policyState) == .resume {
            start()
        }
    }

    /// The output route disappeared (headphones disconnected). Stop rather than keep
    /// reporting playback to nowhere or switch to the speaker unasked.
    public func audioRouteLost() {
        guard state.isActive else { return }
        interruptionPolicy.userChangedPlayback()
        stop()
    }

    // MARK: Private

    private var policyState: PlaybackState {
        switch state {
        case .idle: .idle
        case .connecting: .loading
        case .playing: .playing
        case .failed: .failed(.streamUnavailable)
        }
    }

    private func start() {
        guard startTask == nil, !state.isActive else { return }
        generation += 1
        let token = generation
        state = .connecting

        startTask = Task { [weak self] in
            guard let activator = self?.activator else { return }
            do {
                try await activator.activate()
            } catch {
                guard let self, self.generation == token else { return }
                self.startTask = nil
                self.state = .failed(.audioOutputUnavailable)
                return
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.startTask = nil
            self.player.start(url: self.streamURL) { [weak self] status in
                self?.handle(status, token: token)
            }
        }
    }

    private func handle(_ status: WatchStreamStatus, token: Int) {
        guard token == generation, startTask == nil, state != .idle else { return }
        switch status {
        case .buffering:
            state = .connecting
        case .playing:
            state = .playing
        case .paused:
            // AVPlayer reports paused before playback begins; only a pause after we were
            // playing is real, and a live stream cannot resume from it.
            if state == .playing { stop() }
        case .failed:
            generation += 1
            player.stop()
            state = .failed(.streamUnavailable)
        }
    }
}
