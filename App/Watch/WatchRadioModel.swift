import AVFoundation
import Combine
import ImageIO
import KXSFCore
import OSLog
import UIKit
import WatchKit

/// Owns the watch's own playback and current-show state. Nothing here talks to the iPhone.
@MainActor
final class WatchRadioModel: ObservableObject {
    @Published private(set) var playback: WatchPlaybackState = .idle
    @Published private(set) var show: WatchShowPresentation = .loading

    private let controller: WatchPlaybackController
    private let showModel: WatchCurrentShowModel
    private var observers: [NSObjectProtocol] = []

    init() {
        controller = WatchPlaybackController(
            streamURL: DirectKXSFEndpoint().liveStreamURL,
            activator: Self.makeActivator(),
            player: WatchAVStreamPlayer()
        )
        showModel = WatchCurrentShowModel(fetchHTML: Self.makeScheduleFetcher())
        artworkModel = WatchArtworkModel(fetch: Self.makeArtworkFetcher(), canDecode: { UIImage(data: $0) != nil })

        controller.onStateChange = { [weak self] in self?.playback = $0 }
        showModel.onChange = { [weak self] presentation in
            guard let self else { return }
            self.show = presentation
            // Loads only the identified show's own artwork; nil resets to the station card.
            self.artworkTask?.cancel()
            self.artworkTask = Task { [artworkModel = self.artworkModel] in
                await artworkModel.setURL(presentation.artworkToLoad)
            }
        }
        artworkModel.onChange = { [weak self] in
            guard let self else { return }
            self.artworkLoad = self.artworkModel.load
            self.artworkURL = self.artworkModel.url
            self.artworkImage = self.artworkModel.data.flatMap(Self.displayImage)
        }
        observeAudioSession()
    }

    @Published private var artworkLoad: WatchArtworkLoad = .loading
    @Published private var artworkURL: URL?
    @Published private(set) var artworkImage: UIImage?
    private let artworkModel: WatchArtworkModel
    private var artworkTask: Task<Void, Never>?

    /// What the info card shows. The show (artwork + title) appears only once that show's own
    /// artwork has loaded and decoded; until then, and after any error, the station logo and
    /// "KXSF" are shown together.
    var card: WatchCardContent {
        let load: WatchArtworkLoad = (artworkURL == show.artworkToLoad && artworkImage != nil) ? artworkLoad : .loading
        return show.card(artwork: load)
    }

    /// Card artwork is drawn aspect-fill into a 36 pt square. Large source images are decoded
    /// at no more than twice that size in pixels (whole image kept, aspect unchanged; the view
    /// still crops). Any failure of the ImageIO path, or a source already small enough, uses
    /// the plain `UIImage(data:)` decode exactly as before.
    private static let cardArtworkPoints: CGFloat = 36

    private static func displayImage(from data: Data) -> UIImage? {
        let scale = WKInterfaceDevice.current().screenScale
        let fillSide = Int((cardArtworkPoints * scale * 2).rounded(.up))
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            let maxPixel = ArtworkDownsamplePlan.maxPixelSize(pixelWidth: width, pixelHeight: height, fillSide: fillSide),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ] as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: thumbnail)
    }

    /// Debug builds only: `-KXSFWatchUITestArtwork success` replaces just the artwork fetch with
    /// embedded, decodable image bytes, and only for the fixture schedule's artwork URL; any
    /// other URL still fails. Without the argument (and always in Release) the real network
    /// fetch runs, so a failed request still falls back to the station card.
    private static func makeArtworkFetcher() -> @Sendable (URL) async throws -> Data {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-KXSFWatchUITestArtwork"),
           index + 1 < arguments.count, arguments[index + 1] == "success" {
            return { url in
                guard url.absoluteString == WatchUITestSchedule.knownArtworkURL else { throw URLError(.fileDoesNotExist) }
                guard let data = WatchUITestSchedule.artworkFixtureData else { throw URLError(.cannotDecodeContentData) }
                return data
            }
        }
        #endif
        return fetchArtwork
    }

    private static let fetchArtwork: @Sendable (URL) async throws -> Data = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    var presentation: WatchPlaybackPresentation { WatchPlaybackPresentation(state: playback) }

    func togglePlayback() { controller.toggle() }

    func refreshShow() async {
        await showModel.refresh()
        // Counts and flags only (no show names): explains a "Show not listed" result.
        if let diagnosis = showModel.lastDiagnosis {
            Self.log.info("schedule parse: \(diagnosis.summary, privacy: .public)")
        }
    }

    private static let log = Logger(subsystem: "com.KXSF.fm.watchkitapp", category: "schedule")

    /// Mirrors the scene phase (set by the view). Background ticks skip the network; the view
    /// refreshes immediately when the scene becomes active again.
    var isSceneActive = true

    /// Refreshes now, then every five minutes while the view is alive and the scene is active.
    func keepShowFresh() async {
        await WatchShowRefreshLoop.run(
            isActive: { [weak self] in self?.isSceneActive ?? false },
            refresh: { [weak self] in await self?.refreshShow() },
            sleep: { try await Task.sleep(for: .seconds(5 * 60)) }
        )
    }

    /// Debug builds only: `-KXSFWatchUITestNoAudioRoute` makes route activation fail so a UI
    /// test can observe the "No audio output" error deterministically. It replaces only the
    /// route seam; it never exercises or simulates real audio.
    private static func makeActivator() -> any WatchAudioRouteActivating {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-KXSFWatchUITestNoAudioRoute") {
            return WatchUITestFailingRouteActivator()
        }
        #endif
        return WatchAudioRouteActivator()
    }

    /// Debug builds only: `-KXSFWatchUITestSchedule long|long-art|known|known-no-art|unlisted|failure`
    /// replaces just the schedule fetch with a fixed page (a very long show title, a known
    /// show with official-style artwork, the same without artwork, no listed show, or a
    /// failure) so layout and fallback UI tests are deterministic. Release builds always
    /// fetch the official schedule.
    private static func makeScheduleFetcher() -> @Sendable () async throws -> String {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-KXSFWatchUITestSchedule"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "long": return { WatchUITestSchedule.longTitle }
            case "known": return { WatchUITestSchedule.known }
            case "long-art": return { WatchUITestSchedule.longTitleWithArtwork }
            case "known-no-art": return { WatchUITestSchedule.knownWithoutArtwork }
            case "unlisted": return { WatchUITestSchedule.unlisted }
            case "failure": return { throw URLError(.notConnectedToInternet) }
            default: break
            }
        }
        #endif
        return fetchSchedule
    }

    private static let fetchSchedule: @Sendable () async throws -> String = {
        var request = URLRequest(url: WatchCurrentShowResolver.scheduleURL)
        request.setValue("KXSF/2.2 (watchOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            let typeValue = info?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
                switch type {
                case .began:
                    self?.controller.interruptionBegan()
                case .ended:
                    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume)
                    self?.controller.interruptionEnded(shouldResume: shouldResume)
                @unknown default:
                    break
                }
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let reasonValue,
                      AVAudioSession.RouteChangeReason(rawValue: reasonValue) == .oldDeviceUnavailable
                else { return }
                self?.controller.audioRouteLost()
            }
        })
    }
}
