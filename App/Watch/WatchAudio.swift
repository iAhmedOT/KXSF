import AVFoundation
import KXSFCore
import UIKit

enum WatchAudioRouteError: Error {
    case notActivated
}

/// Playback category with the long-form audio route policy, then async activation, which
/// lets watchOS present route selection (speaker on supported models, otherwise Bluetooth).
/// Any failure or dismissal throws, so the controller never starts the player.
@MainActor
struct WatchAudioRouteActivator: WatchAudioRouteActivating {
    func activate() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        guard try await session.activate(options: []) else {
            throw WatchAudioRouteError.notActivated
        }
    }
}

#if DEBUG
/// UI-test seam (see `WatchRadioModel.makeActivator`): always reports no audio route.
@MainActor
struct WatchUITestFailingRouteActivator: WatchAudioRouteActivating {
    func activate() async throws { throw WatchAudioRouteError.notActivated }
}

/// UI-test seam (see `WatchRadioModel.makeScheduleFetcher`): fixed schedule pages in the
/// official markup, so the real parser and resolver run on them.
enum WatchUITestSchedule {
    static let longTitleText = "The Extraordinarily Long Overnight Community Radio Show of Late Night Jazz, Dub and Field Recordings from the Bay"

    static let knownTitleText = "Midday Waves"
    /// Deterministic test artwork URL on a reserved, non-resolving host: the UI test proves
    /// the card keeps the URL's slot and falls back to the placeholder, never a real fetch.
    static let knownArtworkURL = "https://artwork.invalid/midday-waves.jpg"

    private static func page(title: String, marked: Bool, time: String = "1 AM - 2 AM", artwork: String? = nil) -> String {
        """
        <h2>Monday</h2>
        <article class="proradio-post">
          <a class="proradio-post__header__link" href="https://kxsf.fm/shows/ui-test/">
            \(artwork.map { "<img src=\"\($0)\" alt=\"\">" } ?? "")
            <h3 class="proradio-post__title">\(title)</h3>
          </a>
          <p class="proradio-itemmetas">\(time)</p>
          \(marked ? "<span>Now Playing</span>" : "")
        </article>
        """
    }

    static let longTitle = page(title: longTitleText, marked: true)
    static let longTitleWithArtwork = page(title: longTitleText, marked: true, artwork: knownArtworkURL)

    /// Decodable PNG bytes from the bundled `KXSFLogo` asset already in the watch target; no
    /// network. `nil` if the asset cannot be loaded (the caller then fails the fetch). Used
    /// only when `-KXSFWatchUITestArtwork success` is passed.
    static var artworkFixtureData: Data? {
        UIImage(named: "KXSFLogo")?.pngData()
    }
    /// DEBUG fixture only: the entry carries a host so the byline and time can be verified.
    static let known = page(title: "\(knownTitleText) with Sam Host", marked: true, artwork: knownArtworkURL)
    static let knownWithoutArtwork = page(title: knownTitleText, marked: true)
    /// Parses fine, nothing is marked and the range is unreadable, so the clock cannot
    /// place it: always "Show not listed", at any time of day.
    static let unlisted = page(title: "Not On Right Now", marked: false, time: "Varies")
}
#endif

/// AVPlayer-backed stream. Reports what AVPlayer reports; each `start` is a new session and
/// callbacks from an earlier session are dropped.
@MainActor
final class WatchAVStreamPlayer: WatchStreamPlayer {
    private var player: AVPlayer?
    private var observations: [NSKeyValueObservation] = []
    private var session = 0

    func start(url: URL, onStatus: @escaping @MainActor @Sendable (WatchStreamStatus) -> Void) {
        stop()
        session += 1
        let current = session

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.player = player

        let publish: @Sendable (AVPlayer, AVPlayerItem) -> Void = { [weak self] player, item in
            let status = Self.status(of: player, item: item)
            Task { @MainActor [weak self] in
                guard let self, self.session == current, self.player != nil else { return }
                onStatus(status)
            }
        }

        observations = [
            player.observe(\.timeControlStatus, options: [.new]) { player, _ in
                guard let item = player.currentItem else { return }
                publish(player, item)
            },
            item.observe(\.status, options: [.new]) { [weak player] item, _ in
                guard let player else { return }
                publish(player, item)
            },
        ]
        player.play()
    }

    func stop() {
        session += 1
        observations.forEach { $0.invalidate() }
        observations = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private nonisolated static func status(of player: AVPlayer, item: AVPlayerItem) -> WatchStreamStatus {
        if item.status == .failed { return .failed }
        switch player.timeControlStatus {
        case .playing: return .playing
        case .waitingToPlayAtSpecifiedRate: return .buffering
        case .paused: return .paused
        @unknown default: return .failed
        }
    }
}
