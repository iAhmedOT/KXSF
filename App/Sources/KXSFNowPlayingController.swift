import Combine
import Foundation
import KXSFCore
import MediaPlayer
import UIKit

/// Publishes truthful live-stream metadata to the system (Lock Screen, CarPlay Now Playing)
/// and routes remote commands to the single shared player through `CarPlaySession`.
/// It never creates a player of its own.
@MainActor
final class KXSFNowPlayingController {
    private let session: CarPlaySession
    /// Kept so targets live as long as this controller; the controller lives for the process
    /// (owned by the shared coordinator), so they are never removed.
    private var commandTargets: [(MPRemoteCommand, Any)] = []

    init(session: CarPlaySession) {
        self.session = session
        registerCommands()
    }

    /// Current show artwork from the shared cache (the same revision widgets and Live
    /// Activities use); unusable or missing data falls back to the KXSF logo.
    private let artworkResolver = NowPlayingArtworkResolver<MPMediaItemArtwork>(
        loadData: { KXSFArtworkRepository.data(matching: $0) },
        makeArtwork: { data in
            UIImage(data: data).flatMap { image in
                image.size.width > 0 && image.size.height > 0 ? KXSFNowPlayingController.mediaArtwork(image) : nil
            }
        }
    )
    private lazy var fallbackArtwork: MPMediaItemArtwork? = Self.logoImage().map(Self.mediaArtwork)
    private var latestState: PlaybackState = .idle
    private var latestSchedule = KXSFSchedule(sections: [])

    func update(state: PlaybackState, schedule: KXSFSchedule) {
        latestState = state
        latestSchedule = schedule
        publish()
    }

    /// Called when the coordinator finishes caching artwork for `revision`. Re-publishes only
    /// if that revision is still the current show's while playback is active, so a late
    /// completion for a previous show (or after idle) changes nothing.
    func artworkDidLoad(revision: String) {
        guard artworkResolver.isRelevant(loadedRevision: revision, state: latestState, schedule: latestSchedule) else { return }
        publish()
    }

    private func publish() {
        let state = latestState
        let metadata = CarPlayNowPlayingMetadata(state: state, schedule: latestSchedule)
        // Idle with nothing to resume: clear instead of advertising a stale session.
        if case .idle = state {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPNowPlayingInfoPropertyIsLiveStream: metadata.isLiveStream,
            MPNowPlayingInfoPropertyPlaybackRate: metadata.playbackRate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        switch artworkResolver.choice(state: state, schedule: latestSchedule) {
        case .none:
            break
        case let .show(_, artwork):
            info[MPMediaItemPropertyArtwork] = artwork
        case .fallback:
            if let fallbackArtwork { info[MPMediaItemPropertyArtwork] = fallbackArtwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = state.isPlaying ? .playing : .paused
    }

    /// The request handler runs off the main actor, so it captures only the immutable image.
    private nonisolated static func mediaArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Official bundled logo on black, matching the Live Activity fallback tile.
    private static func logoImage() -> UIImage? {
        guard let logo = UIImage(named: "KXSFLogo") else { return nil }
        let side: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let inset = side * 0.12
            let bounds = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
            let scale = min(bounds.width / logo.size.width, bounds.height / logo.size.height)
            let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
            logo.draw(in: CGRect(
                x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                width: size.width, height: size.height
            ))
        }
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()

        for command in [
            center.nextTrackCommand, center.previousTrackCommand,
            center.seekForwardCommand, center.seekBackwardCommand,
            center.skipForwardCommand, center.skipBackwardCommand,
            center.changePlaybackPositionCommand, center.changePlaybackRateCommand,
        ] {
            command.isEnabled = false
        }

        add(center.playCommand) { $0.handleRemotePlay() }
        add(center.pauseCommand) { $0.handleRemotePause() }
        add(center.stopCommand) { $0.handleRemotePause() }
        add(center.togglePlayPauseCommand) { $0.handleRemoteToggle() }
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (CarPlaySession) -> Void) {
        command.isEnabled = true
        let target = command.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            // The system may call this off the main actor; hop onto it.
            Task { @MainActor in action(self.session) }
            return .success
        }
        commandTargets.append((command, target))
    }
}
