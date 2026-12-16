import AppKit
import ImageIO
import SwiftUI
import Combine
import KXSFCore

// MARK: - Lifecycle contract
//
// * The app is a regular (Dock + app menu) app: `LSUIElement` is NOT set in Info.plist.
// * `MacAppDelegate` owns the one `MacRadioPlayer`, `LiveShowStore`, and `MenuBarSession`.
//   Views only observe them, so showing, hiding, minimizing or closing the window never
//   creates, restarts, or stops playback.
// * The red close button closes the window only: `applicationShouldTerminateAfterLastWindowClosed`
//   is false, so the process, the status item, and playback keep running.
// * The yellow button minimizes to the Dock (standard window behaviour).
// * The status-item popover has "Open KXSF Window"; a Dock click does the same.
// * Quit is explicit: app menu / Cmd-Q, or "Quit KXSF" in the popover. Both terminate.

enum MacWindowID {
    static let main = "kxsf-main"
}

@main
struct KXSFMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate

    var body: some Scene {
        Window("KXSF", id: MacWindowID.main) {
            MacMainView(delegate: delegate)
        }
        .defaultSize(width: 980, height: 760)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    // Lifetime is the app's, not the window's or the panel's.
    let player = MacRadioPlayer()
    let store = LiveShowStore()
    lazy var session = MenuBarSession(transport: player)
    private var titleItem: NSStatusItem!

    private let popover = NSPopover()
    private var subscriptions = Set<AnyCancellable>()

    /// Registered by the main window's view, which owns SwiftUI's `openWindow` action.
    var openMainWindowAction: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        titleItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        titleItem.button?.target = self
        titleItem.button?.action = #selector(togglePanel)
        titleItem.button?.image = NSImage(named: "KXSFLogo")
        titleItem.button?.image?.size = NSSize(width: 19, height: 19)
        titleItem.button?.imagePosition = .imageLeading
        titleItem.button?.setAccessibilityLabel("KXSF: open player")

        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = NSSize(width: 380, height: 520)
        popover.contentViewController = NSHostingController(
            rootView: MacPlayerPanel(
                session: session,
                player: player,
                store: store,
                openWindow: { [weak self] in self?.showMainWindow() }
            )
        )
        store.$currentShow.sink { [weak self] show in
            self?.updateStatus(show: show)
        }.store(in: &subscriptions)
        // Playback demand lives with the delegate (app lifetime), not the window: loading/playing
        // keeps the schedule timer running with the window closed or menu-bar only. `sink` gets
        // the new value (never re-read `player.state` here: @Published emits on willSet). The
        // delegate is captured weakly, and the subscription is owned by `subscriptions`.
        player.$state.sink { [weak self] state in
            self?.store.setPlaybackState(state)
        }.store(in: &subscriptions)
        // Foreground demand follows NSApplication activation, not window visibility.
        store.setSceneActive(Self.appSceneID, active: NSApp.isActive)
        Task { await store.refresh() }
    }

    private static let appSceneID = "mac-application"

    func applicationDidBecomeActive(_ notification: Notification) {
        store.setSceneActive(Self.appSceneID, active: true)
        Task { await store.refresh() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        store.setSceneActive(Self.appSceneID, active: false)
    }

    private func updateStatus(show: KXSFShow?) {
        let name = show?.name ?? "KXSF 102.5 FM"
        titleItem.button?.title = " " + (name.count > 24 ? String(name.prefix(23)) + "…" : name)
        titleItem.button?.toolTip = name

    }

    /// Closing the last window must not quit: the menu-bar player keeps running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Dock click with no visible window (closed or minimized) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    func showMainWindow() {
        popover.performClose(nil)
        NSApp.activate()
        for window in NSApp.windows where window.isMiniaturized && window.canBecomeMain {
            window.deminiaturize(nil)
        }
        // For a single-instance `Window` scene this re-creates a closed window, or
        // fronts the existing one. It never touches the player.
        openMainWindowAction?()
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = titleItem.button {
            session.isPanelPresented = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
    func popoverDidClose(_ notification: Notification) { session.isPanelPresented = false }
    func applicationWillTerminate(_ notification: Notification) { player.pause() }
}

// MARK: - Main window (iPad-inspired: Listen unifies live player + schedule)

private enum MacDestination: String, CaseIterable, Identifiable {
    case listen = "Listen"
    case video = "KXSF Video"
    case about = "About"

    var id: Self { self }

    var icon: String {
        switch self {
        case .listen: "dot.radiowaves.left.and.right"
        case .video: "play.tv"
        case .about: "info.circle"
        }
    }
}

private enum MacPalette {
    static let yellow = Color(red: 0.95, green: 0.77, blue: 0.10)
    static let red = Color(red: 0.71, green: 0.11, blue: 0.14)
    static let canvas = Color(red: 0.05, green: 0.05, blue: 0.06)
}

struct MacMainView: View {
    let delegate: MacAppDelegate
    @ObservedObject private var player: MacRadioPlayer
    @ObservedObject private var store: LiveShowStore
    @State private var destination: MacDestination? = .listen
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The one current-show palette for the window; sampled only when the artwork URL changes.
    @StateObject private var washPalette = ArtworkPaletteModel(fetch: MacArtworkSampler.palette)
    @State private var logoPalette: [ArtworkRGB] = []

    /// Wash drifts only on Listen with confirmed playback, an active window, Reduce Motion off.
    private var washMotionAllowed: Bool {
        (destination ?? .listen) == .listen && player.state.isPlaying
            && scenePhase == .active && !reduceMotion
    }

    /// Same semantics as iPad: a known show keeps its artwork palette; the station-logo palette
    /// is used only for the Rewind gap and drops out when a show or any non-Rewind state returns.
    private var washColors: [ArtworkRGB] {
        #if DEBUG
        if MacRewindUITestFixture.isActive {
            return KXSFRewindPolicy.washColors(
                currentShow: nil, showPalette: [],
                isRewind: MacRewindUITestFixture.isRewind && !MacRewindUITestFixture.isOutage,
                logoPalette: logoPalette)
        }
        #endif
        return KXSFRewindPolicy.washColors(
            currentShow: store.currentShow, showPalette: washPalette.colors,
            isRewind: store.isRewindGap, logoPalette: logoPalette)
    }

    init(delegate: MacAppDelegate) {
        self.delegate = delegate
        _player = ObservedObject(wrappedValue: delegate.player)
        _store = ObservedObject(wrappedValue: delegate.store)
    }

    var body: some View {
        NavigationSplitView {
            List(MacDestination.allCases, selection: $destination) { item in
                Label(item.rawValue, systemImage: item.icon)
                    .tag(item)
                    .accessibilityIdentifier("mac-sidebar-\(item.rawValue)")
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            ZStack {
                MacArtworkWash(
                    colors: washColors,
                    isAnimating: washMotionAllowed,
                    animatesChanges: !reduceMotion
                )
                .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch destination ?? .listen {
                        case .listen: MacListenPage(delegate: delegate, player: player, store: store)
                        case .video: MacVideoPage(store: store)
                        case .about: MacAboutPage()
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 28)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 480)
        .preferredColorScheme(.dark)
        .tint(MacPalette.yellow)
        .task {
            delegate.openMainWindowAction = { openWindow(id: MacWindowID.main) }
            await store.refresh()
        }
        .task {
            guard logoPalette.isEmpty else { return }
            logoPalette = await MacLogoSampler.palette()
        }
        // Sampling happens only when the current show's artwork URL changes (never per frame).
        .task(id: store.currentShow?.artworkURL) {
            washPalette.setArtwork(store.currentShow?.artworkURL)
        }
        .onChange(of: scenePhase) { _, phase in
            // No-op unless the last attempt for this URL failed (then it retries once).
            if phase == .active { washPalette.setArtwork(store.currentShow?.artworkURL) }
        }
    }
}

/// Source-local twin of `KXSFLogoCutout` (StationPages.swift), which the Mac target does not
/// compile. Identical algorithm: near-black pixels connected to the border become transparent,
/// with a 3px feathered band; enclosed black lettering stays opaque.
private enum MacLogoCutout {
    static let image: CGImage? = make()

    private static func make() -> CGImage? {
        guard let source = NSImage(named: "KXSFHorizontalLogo")?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = source.width, h = source.height
        guard w > 2, h > 2 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        func peak(_ i: Int) -> Int { Int(max(px[i * 4], px[i * 4 + 1], px[i * 4 + 2])) }
        let darkLimit = 50, solidAt = 120, bandPasses = 3

        var exterior = [Bool](repeating: false, count: w * h)
        var stack = [Int]()
        func seed(_ i: Int) {
            if !exterior[i], peak(i) < darkLimit { exterior[i] = true; stack.append(i) }
        }
        for x in 0..<w { seed(x); seed((h - 1) * w + x) }
        for y in 0..<h { seed(y * w); seed(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            if x > 0 { seed(i - 1) }
            if x < w - 1 { seed(i + 1) }
            if y > 0 { seed(i - w) }
            if y < h - 1 { seed(i + w) }
        }
        guard exterior.contains(true) else { return nil }

        var band = exterior
        for _ in 0..<bandPasses {
            var next = band
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    if band[i] { continue }
                    if (x > 0 && band[i - 1]) || (x < w - 1 && band[i + 1])
                        || (y > 0 && band[i - w]) || (y < h - 1 && band[i + w]) { next[i] = true }
                }
            }
            band = next
        }

        for i in 0..<(w * h) {
            if exterior[i] {
                px[i * 4] = 0; px[i * 4 + 1] = 0; px[i * 4 + 2] = 0; px[i * 4 + 3] = 0
            } else if band[i] {
                let p = peak(i)
                guard p < solidAt else { continue }
                let t = Double(max(0, p - darkLimit)) / Double(solidAt - darkLimit)
                let alpha = t * t * (3 - 2 * t)
                let cap = UInt8(min(255, alpha * 255))
                for c in 0..<3 { px[i * 4 + c] = min(px[i * 4 + c], cap) }
                px[i * 4 + 3] = cap
            }
        }

        return px.withUnsafeMutableBytes { buf -> CGImage? in
            CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }
}

private struct MacPageHeader: View {
    let eyebrow: String
    let title: String
    /// Listen only: compact horizontal KXSF logo, trailing on the title row (same artwork,
    /// scale and position as the iPad/Duo Listen header). Falls back to stacked when narrow.
    var showsHorizontalLogo: Bool = false

    private var headerText: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow)
                .font(.caption.weight(.bold))
                .tracking(1.15)
                .foregroundStyle(MacPalette.yellow)
            Text(title)
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Same large transparent cutout treatment as the iPad/Duo-inner header (max 288pt wide,
    /// aspect preserved, shrinks on narrow windows).
    private var headerLogo: some View {
        Group {
            if let cutout = MacLogoCutout.image {
                Image(decorative: cutout, scale: 1).resizable()
            } else {
                Image("KXSFHorizontalLogo").resizable()
            }
        }
        .scaledToFit()
        .frame(maxWidth: 288)
        .accessibilityLabel("KXSF")
        .accessibilityIdentifier("kxsf-horizontal-logo")
    }

    var body: some View {
        if showsHorizontalLogo {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    headerText
                    Spacer(minLength: 12)
                    headerLogo
                }
                VStack(alignment: .leading, spacing: 12) {
                    headerText
                    headerLogo
                }
            }
        } else {
            headerText
        }
    }
}

// MARK: Artwork wash

/// Downloads and downsamples the current show's artwork off the main thread (HTTPS only, 200,
/// size-capped) and extracts the palette with `ArtworkPalette`. Any failure returns `[]`, which
/// leaves the plain dark canvas (nothing invented). Source-local twin of the iOS sampler, since
/// the Mac target does not compile `ListenView.swift`.
private enum MacArtworkSampler {
    private static let sampleSide = 32

    nonisolated static func palette(for url: URL) async -> [ArtworkRGB] {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200,
            data.count <= 2_000_000,
            !Task.isCancelled
        else { return [] }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: sampleSide,
        ]
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return [] }

        let width = thumbnail.width, height = thumbnail.height
        guard width > 0, height > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, !Task.isCancelled else { return [] }
        return ArtworkPalette.extract(rgba: pixels, width: width, height: height)
    }
}

/// Palette of the bundled `KXSFLogo` asset (Rewind wash only). Mac twin of the iOS
/// `KXSFArtworkPaletteSampler.logoPalette`: same 32px downsample and `ArtworkPalette.extract`;
/// no network, no synthetic colours. Unreadable asset yields `[]` (dark fallback).
private enum MacLogoSampler {
    nonisolated static func palette() async -> [ArtworkRGB] {
        await Task.detached(priority: .utility) { () -> [ArtworkRGB] in
            guard let nsImage = NSImage(named: "KXSFLogo"),
                  let image = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  image.width > 0, image.height > 0 else { return [] }
            let scale = 32.0 / Double(max(image.width, image.height))
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return [] }
            return ArtworkPalette.extract(rgba: pixels, width: width, height: height)
        }.value
    }
}

#if DEBUG
/// Debug-only Mac twin of `KXSFRewindUITestFixture` (the Mac target does not compile
/// `ListenView.swift`). Same flags; only chooses presentation. Compiled out of Release.
enum MacRewindUITestFixture {
    static var isRewind: Bool { ProcessInfo.processInfo.arguments.contains("-KXSFUITestRewind") }
    static var isOutage: Bool { ProcessInfo.processInfo.arguments.contains("-KXSFUITestRewindOutage") }
    static var isActive: Bool { isRewind || isOutage }
}
#endif

/// Artwork-colour wash behind every window page. `isAnimating` is true only for Listen while
/// playback is confirmed, the window is active and Reduce Motion is off; otherwise a static
/// phase-0 render with no timeline. No colours means the plain dark canvas.
private struct MacArtworkWash: View {
    let colors: [ArtworkRGB]
    let isAnimating: Bool
    let animatesChanges: Bool

    var body: some View {
        ZStack {
            MacPalette.canvas
            GeometryReader { proxy in
                Group {
                    if isAnimating {
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                            blobs(size: proxy.size, t: timeline.date.timeIntervalSinceReferenceDate)
                        }
                    } else {
                        blobs(size: proxy.size, t: 0)
                    }
                }
                .compositingGroup()
            }
            .opacity(colors.isEmpty ? 0 : 1)
            .animation(animatesChanges ? .easeInOut(duration: 1.4) : nil, value: colors)
            // Keeps dense content and white text readable over the brightest colours.
            Color.black.opacity(0.3)
            LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func blobs(size: CGSize, t: Double) -> some View {
        let w = size.width, h = size.height
        // Same four-field renderer as KXSFArtworkGradientBackground (iPhone/iPad/Duo).
        let baseRadius = max(w, h) * 0.32
        let palette = Array(colors.prefix(3))
        return ZStack {
            ForEach(0..<GradientMotion.blobCount, id: \.self) { index in
                if let style = GradientMotion.style(index: index, paletteCount: palette.count) {
                    let color = palette[style.colorIndex]
                    let c = GradientMotion.center(index: index, time: t)
                    let base = Color(red: color.red * style.tone,
                                     green: color.green * style.tone,
                                     blue: color.blue * style.tone)
                    let radius = baseRadius * style.radiusScale * GradientMotion.swell(index: index, time: t)
                    Circle()
                        .fill(RadialGradient(
                            stops: GradientMotion.falloff.map {
                                .init(color: base.opacity(style.opacity * $0.alpha), location: $0.location)
                            },
                            center: .center, startRadius: 0, endRadius: radius
                        ))
                        .frame(width: radius * 2, height: radius * 2)
                        .position(x: c.x * w, y: c.y * h)
                }
            }
        }
        .frame(width: w, height: h)
    }
}

// MARK: Listen

private struct MacListenPage: View {
    let delegate: MacAppDelegate
    @ObservedObject var player: MacRadioPlayer
    @ObservedObject var store: LiveShowStore
    @State private var expandedDay: KXSFWeekday?

    var body: some View {
        MacPageHeader(eyebrow: "LIVE RADIO & WEEKLY SCHEDULE", title: "Listen", showsHorizontalLogo: true)
        MacListenCard(session: delegate.session, player: player, store: store)
        scheduleSurface
            .task {
                if expandedDay == nil { expandedDay = KXSFStationClock.weekday(of: .now) }
            }
        Link(destination: URL(string: "https://kxsf.fm/shows/")!) {
            MacLinkLabel(title: "Browse the complete show archive", symbol: "arrow.up.right.square")
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var scheduleSurface: some View {
        if store.isLoading && store.schedule.shows.isEmpty {
            MacInfoCard(title: "Loading the schedule", detail: "Getting the latest programming directly from KXSF.", symbol: "dot.radiowaves.left.and.right")
        } else if store.schedule.shows.isEmpty {
            MacInfoCard(
                title: "Official schedule unavailable",
                detail: "KXSF’s schedule could not be loaded right now. The complete show archive is still available below.",
                symbol: "wifi.exclamationmark"
            )
        } else {
            VStack(alignment: .leading, spacing: 16) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    VStack(alignment: .leading, spacing: 10) {
                        Text("UP NEXT")
                            .font(.caption.weight(.bold))
                            .tracking(1.1)
                            .foregroundStyle(.white.opacity(0.62))
                            .accessibilityAddTraits(.isHeader)
                        switch KXSFUpNext.calculate(in: store.schedule, at: context.date) {
                        case .next(let occurrence):
                            MacShowRow(show: occurrence.show, prefix: "\(occurrence.show.day.rawValue.uppercased()) · ")
                                .accessibilityLabel("Up next: \(occurrence.show.name), \(occurrence.show.day.rawValue), \(occurrence.show.timeRange), Pacific time")
                                .accessibilityIdentifier("up-next-card")
                        case .unavailable:
                            Text("Up Next is unavailable right now. Browse the full schedule below.")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.68))
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                                .accessibilityIdentifier("up-next-unavailable")
                        }
                    }
                }

                Text("FULL SCHEDULE")
                    .font(.caption.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.62))

                ForEach(store.schedule.sections(startingWith: KXSFStationClock.weekday(of: .now))) { section in
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { expandedDay == section.day },
                            set: { expandedDay = $0 ? section.day : nil }
                        )
                    ) {
                        VStack(spacing: 10) {
                            ForEach(section.shows) { show in
                                MacShowRow(show: show, prefix: "")
                                    .accessibilityLabel("\(show.name), \(show.day.rawValue), \(show.timeRange)")
                            }
                        }
                        .padding(.top, 10)
                    } label: {
                        Text(section.day.rawValue.uppercased()).font(.headline)
                    }
                    .padding(14)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("schedule-shows-content")
        }
    }
}

/// Current show + play control. Compact width: play centred on top, show beneath at full
/// width. Wide: show on the left, play on the right. No persistent status text; the control
/// is play (idle), a spinner (loading), pause (confirmed playing only), and an error row
/// with retry appears only on failure. Playback goes through the shared `MenuBarSession`.
private struct MacListenCard: View {
    let session: MenuBarSession
    @ObservedObject var player: MacRadioPlayer
    @ObservedObject var store: LiveShowStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var cardWidth: Double = 0

    private var presentation: PlaybackPresentation { PlaybackPresentation(state: player.state) }

    private var isStacked: Bool {
        StationLayout.stacksListenCard(availableWidth: cardWidth, accessibilityText: dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        VStack(spacing: 12) {
            if isStacked {
                VStack(spacing: 16) {
                    playButton
                    identity.frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("listen-layout-compact")
            } else {
                HStack(spacing: 16) {
                    identity.frame(maxWidth: .infinity, alignment: .leading)
                    playButton
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("listen-layout-wide")
            }
            if let message = presentation.errorMessage {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MacPalette.yellow)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("playback-error")
                    Button("Try again") { session.togglePlayback() }
                        .accessibilityIdentifier("playback-retry")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.14), lineWidth: 1) }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { cardWidth = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback-status-card")
    }

    private var currentShow: KXSFShow? {
        #if DEBUG
        if MacRewindUITestFixture.isActive { return nil }
        #endif
        return store.currentShow
    }

    private var showsRewind: Bool {
        #if DEBUG
        if MacRewindUITestFixture.isActive { return MacRewindUITestFixture.isRewind && !MacRewindUITestFixture.isOutage }
        #endif
        return store.isRewindGap && store.currentShow == nil
    }

    @ViewBuilder
    private var identity: some View {
        if let show = currentShow {
            Link(destination: show.detailURL) {
                HStack(spacing: 14) {
                    MacArtwork(url: show.artworkURL, size: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ON AIR NOW")
                            .font(.caption2.weight(.bold))
                            .tracking(1.1)
                            .foregroundStyle(MacPalette.yellow)
                        Text(show.name)
                            .font(.title3.weight(.bold))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                        if let host = show.hostName {
                            Text("with \(host)").font(.subheadline).foregroundStyle(.white.opacity(0.72))
                        }
                        Text(show.displayTimeRange)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MacPalette.yellow)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("On air now, \(show.name), \(show.hostName.map { "with \($0), " } ?? "")\(show.displayTimeRange)")
            .accessibilityIdentifier("on-air-now-card")
        } else if showsRewind {
            HStack(spacing: 14) {
                Image("KXSFLogo").resizable().scaledToFit().frame(width: 84, height: 84)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("KXSF Rewind")
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Prerecorded shows previously aired on KXSF 102.5")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("KXSF Rewind, Prerecorded shows previously aired on KXSF 102.5")
            .accessibilityIdentifier("station-identity-card")
        } else {
            HStack(spacing: 14) {
                Image("KXSFLogo").resizable().scaledToFit().frame(width: 84, height: 84)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("SAN FRANCISCO")
                        .font(.caption2.weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(MacPalette.yellow)
                    Text("KXSF 102.5 FM").font(.title3.weight(.bold))
                    Text("Community Radio").font(.subheadline).foregroundStyle(.white.opacity(0.72))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("KXSF 102.5 FM, San Francisco Community Radio")
            .accessibilityIdentifier("station-identity-card")
        }
    }

    private var playButton: some View {
        Button { session.togglePlayback() } label: {
            Group {
                switch presentation.control {
                case .loading: ProgressView().controlSize(.regular)
                case .pause: Image(systemName: "pause.fill").font(.system(size: 30, weight: .bold))
                case .play: Image(systemName: "play.fill").font(.system(size: 30, weight: .bold))
                }
            }
            .frame(width: 80, height: 80)
            .background(.white.opacity(0.10), in: Circle())
            .overlay { Circle().stroke(.white.opacity(0.18), lineWidth: 1) }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(presentation.control == .pause ? MacPalette.red : MacPalette.yellow)
        .accessibilityIdentifier("playback-control")
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityValue(presentation.accessibilityValue)
    }
}

// MARK: Video

private struct MacVideoPage: View {
    @ObservedObject var store: LiveShowStore

    var body: some View {
        MacPageHeader(eyebrow: "WATCH PERFORMANCES FROM THE STATION", title: "KXSF Video")
            .task { await store.refreshUploads() }
        if store.isLoadingUploads && store.uploads.isEmpty {
            MacInfoCard(title: "Loading KXSF Video", detail: "Getting the latest official uploads from KXSF’s YouTube channel.", symbol: "play.tv")
        } else if store.uploads.isEmpty {
            MacInfoCard(title: "KXSF Video is unavailable", detail: "The latest uploads could not be loaded right now. Open the official channel below.", symbol: "wifi.exclamationmark")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(store.uploads) { upload in
                    Link(destination: upload.watchURL) {
                        HStack(spacing: 14) {
                            AsyncImage(url: upload.thumbnailURL) { phase in
                                if case let .success(image) = phase {
                                    image.resizable().scaledToFill()
                                } else {
                                    ZStack { MacPalette.red; Image(systemName: "play.fill") }
                                }
                            }
                            .frame(width: 108, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                            Text(upload.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("kxsf-live-content")
        }
        Link(destination: URL(string: "https://youtube.com/@kxsfradio")!) {
            MacLinkLabel(title: "Open KXSF on YouTube", symbol: "play.rectangle")
        }
        .buttonStyle(.plain)
    }
}

// MARK: About

private struct MacAboutPage: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var contentWidth: Double = 0

    private let socialLinks: [(title: String, url: URL, symbol: String)] = [
        ("Instagram", URL(string: "https://www.instagram.com/kxsfradio/")!, "camera.fill"),
        ("Facebook", URL(string: "https://www.facebook.com/kxsfradio/")!, "f.circle.fill"),
        ("X", URL(string: "https://x.com/kxsfradio/")!, "x.circle.fill"),
        ("YouTube", URL(string: "https://www.youtube.com/@kxsfradio")!, "play.rectangle.fill"),
    ]

    var body: some View {
        MacPageHeader(eyebrow: "SAN FRANCISCO COMMUNITY RADIO", title: "About KXSF")

        MacInfoCard(
            title: "Broadcasting diverse voices",
            detail: "KXSF 102.5 FM is a San Francisco Community Radio project: an all-volunteer, IRS-recognized 501(c)(3) nonprofit supporting creative, socially aware, and community-led programming.",
            symbol: "building.2"
        )
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { contentWidth = $0 }
        .accessibilityIdentifier("about-intro-card")

        let visit = Link(destination: URL(string: "https://kxsf.fm/")!) {
            MacLinkLabel(title: "Visit KXSF.FM", symbol: "globe")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("about-visit-link")
        let support = Link(destination: URL(string: "https://kxsf.fm/support/")!) {
            MacLinkLabel(title: "Support KXSF", symbol: "heart.fill", accent: MacPalette.red)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("about-support-link")

        Group {
            if StationLayout.aboutActionsSideBySide(availableWidth: contentWidth, accessibilityText: dynamicTypeSize.isAccessibilitySize) {
                HStack(spacing: 12) { visit; support }
            } else {
                VStack(spacing: 12) { visit; support }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("about-actions")

        VStack(alignment: .leading, spacing: 12) {
            Text("FOLLOW KXSF")
                .font(.caption.weight(.bold))
                .tracking(1.1)
                .foregroundStyle(MacPalette.yellow)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(socialLinks, id: \.title) { social in
                    Link(destination: social.url) {
                        HStack(spacing: 10) {
                            Image(systemName: social.symbol).font(.title3.weight(.semibold)).frame(width: 28)
                            Text(social.title).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                        .overlay { RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.12), lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open KXSF on \(social.title)")
                }
            }
        }
    }
}

// MARK: Shared small views

private struct MacArtwork: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [MacPalette.red, Color(red: 0.12, green: 0.08, blue: 0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.34, weight: .bold))
                        .foregroundStyle(MacPalette.yellow)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct MacShowRow: View {
    let show: KXSFShow
    let prefix: String

    var body: some View {
        Link(destination: show.detailURL) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(prefix)\(show.timeRange)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MacPalette.yellow)
                    Text(show.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let host = show.hostName {
                        Text("with \(host)").font(.caption).foregroundStyle(.white.opacity(0.66))
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.48))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.11), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }
}

private struct MacInfoCard: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(MacPalette.yellow)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.08), in: Circle())
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.68))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.14), lineWidth: 1) }
    }
}

private struct MacLinkLabel: View {
    let title: String
    let symbol: String
    var accent: Color = MacPalette.yellow

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24)
            Text(title).font(.headline)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold))
        }
        .foregroundStyle(accent)
        .frame(maxWidth: .infinity, minHeight: 52)
        .padding(.horizontal, 16)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.12), lineWidth: 1) }
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - Menu-bar popover (unchanged behaviour; adds "Open KXSF Window")

struct MacPlayerPanel: View {
    @Bindable var session: MenuBarSession
    @ObservedObject var player: MacRadioPlayer
    @ObservedObject var store: LiveShowStore
    var openWindow: () -> Void = {}

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("KXSF 102.5 FM").font(.headline)
                Spacer()
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh official schedule")
            }
            Picker("Destination", selection: $session.selectedTab) {
                ForEach(MenuBarTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                switch session.selectedTab {
                case .listen: listen
                case .shows: shows
                case .about: about
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open KXSF Window") { openWindow() }
                Button("Quit KXSF") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(20)
        .frame(width: 380, height: 520)
    }

    private var status: String {
        switch player.state {
        case .idle: "Ready to listen"
        case .loading: "Connecting to KXSF…"
        case .playing: "Playing live"
        case .failed: "Stream unavailable. Try again."
        }
    }

    private var listen: some View {
        VStack(spacing: 14) {
            AsyncImage(url: store.currentShow?.artworkURL) { image in
                image.resizable().scaledToFill()
            } placeholder: { Image("KXSFLogo").resizable().scaledToFit() }
            .frame(width: 136, height: 136).clipShape(RoundedRectangle(cornerRadius: 20))
            Text(store.currentShow?.name ?? "San Francisco Community Radio")
                .font(.title3.bold()).multilineTextAlignment(.center)
            if let host = store.currentShow?.hostName { Text("with \(host)").foregroundStyle(.secondary) }
            if let time = store.currentShow?.displayTimeRange { Text(time).font(.caption) }
            Button { session.togglePlayback() } label: {
                Label(player.state == .loading ? "Cancel connection" : player.state.isPlaying ? "Pause" : "Listen live", systemImage: player.state == .loading ? "xmark" : player.state.isPlaying ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.borderedProminent).tint(.red)
        }.padding(.vertical, 8)
    }

    private var shows: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.schedule.shows.isEmpty {
                Text(store.isLoading ? "Loading official schedule…" : "Official schedule unavailable.")
                Link("Open KXSF schedule", destination: URL(string: "https://kxsf.fm/schedule-shows/")!)
            }
            ForEach(store.schedule.sections) { section in
                DisclosureGroup(section.day.rawValue) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(section.shows) { show in
                            Link(destination: show.detailURL) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(show.name).fontWeight(.semibold)
                                    Text(show.displayTimeRange).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.padding(.vertical, 8)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("San Francisco Community Radio").font(.title3.bold())
            Text("Listen live to KXSF 102.5 FM and explore the station’s official programming.")
            Link("Visit KXSF", destination: URL(string: "https://kxsf.fm/")!)
            Link("Support KXSF", destination: URL(string: "https://kxsf.fm/support/")!)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
