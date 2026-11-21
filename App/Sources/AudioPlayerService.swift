import AVFoundation
import Combine
import KXSFCore
import WidgetKit

@MainActor
final class AudioPlayerService: NSObject, ObservableObject, RadioTransport {
    static let shared = AudioPlayerService()

    @Published private(set) var state: PlaybackState = .idle {
        didSet {
            guard oldValue.isPlaying != state.isPlaying else { return }
            if KXSFPlaybackSnapshot.setIsPlaying(state.isPlaying) {
                WidgetCenter.shared.reloadTimelines(ofKind: KXSFConstants.homeWidgetKind)
            }
        }
    }

    private let endpoint: any StreamEndpointProviding
    private var player: AVPlayer?
    private var timeControlObservation: NSKeyValueObservation?
    private var startupTask: Task<Void, Never>?
    private var playbackGeneration = 0
    /// True once the current AVPlayer has reported `.playing`; reset per player.
    private var hasConfirmedPlaying = false
    private var interruptionPolicy = PlaybackInterruptionPolicy()
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    init(endpoint: any StreamEndpointProviding = DirectKXSFEndpoint()) {
        self.endpoint = endpoint
        super.init()
        observeInterruptions()
        observeRouteLoss()
    }

    /// A lost route (unplugged headphones, disconnected car) must never lead to an automatic
    /// resume, even if a call interruption arrives right after it.
    private func observeRouteLoss() {
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard let reasonValue,
                  AVAudioSession.RouteChangeReason(rawValue: reasonValue) == .oldDeviceUnavailable
            else { return }
            Task { @MainActor [weak self] in
                self?.interruptionPolicy.routeBecameUnavailable()
            }
        }
    }

    func togglePlayback() {
        switch state {
        case .loading, .playing:
            pause()
        case .idle, .failed:
            play()
        }
    }

    /// User- or remote-command-initiated play. Voids any pending automatic resume.
    func play() {
        interruptionPolicy.userChangedPlayback()
        startPlayback()
    }

    /// User- or remote-command-initiated pause. Voids any pending automatic resume.
    func pause() {
        interruptionPolicy.userChangedPlayback()
        stopPlayback()
    }

    private func startPlayback() {
        guard startupTask == nil else { return }
        switch state {
        case .idle, .failed:
            break
        case .loading, .playing:
            return
        }

        playbackGeneration += 1
        let generation = playbackGeneration
        state = state.applying(.playRequested)

        startupTask = Task { [weak self] in
            guard await Self.configureAudioSession() else {
                guard let self, generation == self.playbackGeneration, !Task.isCancelled else { return }
                self.startupTask = nil
                self.state = .failed(.streamUnavailable)
                return
            }
            guard let self, generation == self.playbackGeneration, !Task.isCancelled else { return }

            let player = AVPlayer(url: self.endpoint.liveStreamURL)
            self.player = player
            self.observePlaybackState(of: player)
            self.startupTask = nil
            player.play()
        }
    }

    private func stopPlayback() {
        playbackGeneration += 1
        startupTask?.cancel()
        startupTask = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        player?.pause()
        player = nil
        state = .idle
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            let typeValue = info?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume)
                self?.handleInterruption(type, shouldResume: shouldResume)
            }
        }
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        switch type {
        case .began:
            if interruptionPolicy.interruptionBegan(state: state) == .pause {
                stopPlayback()
            }
        case .ended:
            if interruptionPolicy.interruptionEnded(shouldResume: shouldResume, state: state) == .resume {
                startPlayback()
            }
        @unknown default:
            break
        }
    }

    private nonisolated static func configureAudioSession() async -> Bool {
        await Task.detached(priority: .userInitiated) {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                return true
            } catch {
                return false
            }
        }.value
    }

    private func observePlaybackState(of player: AVPlayer) {
        hasConfirmedPlaying = false
        timeControlObservation?.invalidate()
        timeControlObservation = player.observe(
            \.timeControlStatus,
            options: [.initial, .new]
        ) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player === player else { return }

                let control: PlayerTimeControl
                switch player.timeControlStatus {
                case .playing: control = .playing
                case .waitingToPlayAtSpecifiedRate: control = .waiting
                case .paused: control = .paused
                @unknown default: control = .unknown
                }
                if control == .playing { self.hasConfirmedPlaying = true }

                let next = self.state.applying(
                    timeControl: control,
                    itemFailed: player.currentItem?.status == .failed,
                    hasConfirmedPlaying: self.hasConfirmedPlaying
                )
                if next == .idle, self.state != .idle {
                    // The system paused a stream we were playing (route loss, interruption, ...).
                    // Live radio cannot resume a buffer: tear down so every surface reports idle.
                    self.interruptionPolicy.playbackPausedBySystem()
                    self.stopPlayback()
                } else {
                    self.state = next
                }
            }
        }
    }
}
