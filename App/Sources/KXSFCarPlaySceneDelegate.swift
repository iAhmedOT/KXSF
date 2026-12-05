import Combine
import CarPlay
import KXSFCore
import UIKit

/// CarPlay audio scene (non-navigation, no window). CarPlay can connect before the phone UI
/// ever launches, so everything here goes through `KXSFAppCoordinator.shared`; this file must
/// never create its own player or schedule store.
@MainActor
final class KXSFCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var controller: KXSFCarPlayController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        let controller = KXSFCarPlayController(
            interfaceController: interfaceController,
            coordinator: .shared
        )
        self.controller = controller
        controller.start()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        tearDown()
    }

    /// Ends the CarPlay session only. Playback is deliberately left as it is.
    private func tearDown() {
        controller?.stop()
        controller = nil
    }
}

/// UIImage is immutable once built; wrapped so it can cross from the download task.
struct CarPlayShowImage: @unchecked Sendable {
    let image: UIImage
}

/// Builds and keeps the CarPlay templates in sync with the shared player and schedule.
@MainActor
final class KXSFCarPlayController {
    private let interfaceController: CPInterfaceController
    private let coordinator: KXSFAppCoordinator
    private var cancellables: Set<AnyCancellable> = []

    /// Single root list (no tab bar).
    private let listenTemplate: CPListTemplate

    /// Row artwork (current and upcoming): memory-only, bounded, URL-keyed, separate from the
    /// single-entry current-show file cache.
    private var artworkLoader: CarPlayShowArtworkLoader<CarPlayShowImage>!
    /// Items from the latest render only, by artwork URL, so a finished download patches the
    /// rows that currently show that URL (and no others) via `setImage`.
    private var visibleItems: [URL: [CPListItem]] = [:]
    private var isStopped = false
    /// Coalesces bursts of publisher emissions into one render and skips unchanged layouts.
    private var renderScheduler: CarPlayRenderScheduler!
    private lazy var fallbackImage: UIImage = Self.stationLogo(side: CPListItem.maximumImageSize)

    init(interfaceController: CPInterfaceController, coordinator: KXSFAppCoordinator) {
        self.interfaceController = interfaceController
        self.coordinator = coordinator

        listenTemplate = CPListTemplate(title: "KXSF 102.5 FM", sections: [])

        let side = CPListItem.maximumImageSize
        artworkLoader = CarPlayShowArtworkLoader(
            fetch: { url in try await Self.downloadImage(url, side: side) },
            onImageLoaded: { [weak self] url, image in
                guard let self, !self.isStopped else { return }
                for item in self.visibleItems[url] ?? [] { item.setImage(image.image) }
            }
        )
        renderScheduler = CarPlayRenderScheduler(
            makeLayout: { [unowned self] in self.currentLayout() },
            apply: { [unowned self] layout in self.listenTemplate.updateSections(self.listenSections(layout)) }
        )
    }

    func start() {
        coordinator.carPlaySession.connect()
        renderScheduler.renderNow()

        interfaceController.setRootTemplate(listenTemplate, animated: false, completion: nil)

        let store = coordinator.liveShow
        Publishers.CombineLatest4(
            coordinator.player.$state,
            store.$schedule,
            store.$isLoading,
            store.$didFailToLoad
        )
        .combineLatest(store.$currentShow)
        .sink { [weak self] _, _ in
            // @Published emits before the value lands; the scheduler renders once on the next
            // main-actor turn from the latest state.
            self?.renderScheduler.requestRender()
        }
        .store(in: &cancellables)

        // Cold launch from CarPlay: the phone UI may never have run, so start the schedule load.
        store.setRefreshDemand(.carPlay, active: true)
        Task { await store.refresh() }
    }

    func stop() {
        isStopped = true
        renderScheduler.stop()
        coordinator.liveShow.setRefreshDemand(.carPlay, active: false)
        cancellables.removeAll()
        artworkLoader.reset()
        visibleItems = [:]
        coordinator.carPlaySession.disconnect()
    }

    // MARK: - Artwork

    /// Download (HTTPS only, 200, size-capped), decode and downscale off the main actor.
    private nonisolated static func downloadImage(_ url: URL, side: CGSize) async throws -> CarPlayShowImage? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard
            (response as? HTTPURLResponse)?.statusCode == 200,
            data.count <= 2_000_000,
            let source = UIImage(data: data),
            source.size.width > 0, source.size.height > 0
        else { return nil }
        try Task.checkCancellation()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: side, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: side))
            let scale = min(side.width / source.size.width, side.height / source.size.height)
            let size = CGSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: CGRect(
                x: (side.width - size.width) / 2, y: (side.height - size.height) / 2,
                width: size.width, height: size.height
            ))
        }
        return CarPlayShowImage(image: image)
    }

    /// Bundled KXSF logo on black (same treatment as the Now Playing fallback).
    private static func stationLogo(side: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: side, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: side))
            guard let logo = UIImage(named: "KXSFLogo"), logo.size.width > 0, logo.size.height > 0 else { return }
            let bounds = CGRect(origin: .zero, size: side).insetBy(dx: side.width * 0.12, dy: side.height * 0.12)
            let scale = min(bounds.width / logo.size.width, bounds.height / logo.size.height)
            let size = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
            logo.draw(in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                 width: size.width, height: size.height))
        }
    }

    // MARK: - Rendering

    private func currentLayout() -> CarPlayListenLayout {
        let store = coordinator.liveShow
        // Chronological upcoming from KXSFUpNext; the layout applies CPListTemplate's real caps.
        let presentation = CarPlayPresentation(
            state: coordinator.player.state,
            schedule: store.presentedSchedule,
            isScheduleLoading: store.isLoading,
            scheduleFailed: store.didFailToLoad,
            now: Date()
        )
        return CarPlayListenLayout(
            presentation: presentation,
            maximumItemCount: CPListTemplate.maximumItemCount,
            maximumSectionCount: CPListTemplate.maximumSectionCount
        )
    }

    /// Listen list: one station row (row tap = play/cancel/pause/retry), then upcoming shows.
    /// Section and item caps are applied by `CarPlayListenLayout` (unit-tested).
    private func listenSections(_ layout: CarPlayListenLayout) -> [CPListSection] {
        visibleItems = [:]
        let sections = layout.sections.map { section in
            CPListSection(
                items: section.rows.map(listItem(for:)),
                header: section.header,
                sectionIndexTitle: nil
            )
        }
        // Starts/cancels bounded downloads and returns immediately; finished images patch
        // the items registered above (current and upcoming alike; only the loader's bounded,
        // URL-keyed cache is used, never the single-entry current-show cache).
        artworkLoader.update(wanted: layout.visibleArtworkURLs)
        return sections
    }

    private func listItem(for row: CarPlayListenLayout.Row) -> CPListItem {
        // (`row` also supplies isEnabled/hasAction semantics from the tested layout.)
        switch row {
        case let .station(station):
            // The whole row stays tappable (play / cancel / pause / retry) as a safety path to
            // start playback, but it shows no play/pause/accessory glyph: artwork (cached) or
            // the station logo, title and byline only. A finished download patches it by URL.
            let cached = artworkLoader.image(for: station.artworkURL)
            let item = CPListItem(
                text: station.title,
                detailText: station.detail,
                image: cached?.image ?? fallbackImage
            )
            item.isEnabled = row.isEnabled
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    self?.coordinator.carPlaySession.performPrimaryAction()
                    completion()
                }
            }
            if let url = station.artworkURL { visibleItems[url, default: []].append(item) }
            return item
        case let .upcoming(line):
            // Informational: disabled (rendered dimmed, as requested) with no handler and no
            // no-op handler: enabled-without-handler shows a busy spinner on tap.
            let cached = artworkLoader.image(for: line.artworkURL)
            let item = CPListItem(text: line.title, detailText: line.detail, image: cached?.image ?? fallbackImage)
            item.isEnabled = row.isEnabled
            item.handler = nil
            if let url = line.artworkURL { visibleItems[url, default: []].append(item) }
            return item
        case let .upcomingPlaceholder(text):
            let item = CPListItem(text: text, detailText: nil)
            item.isEnabled = row.isEnabled // false: a status line, not a show
            return item
        }
    }
}
