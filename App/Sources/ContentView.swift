import SwiftUI
import KXSFCore

struct ContentView: View {
    @ObservedObject var player: AudioPlayerService
    @ObservedObject var liveShow: LiveShowStore
    @State private var selectedTab: StationTab = .listen
    @State private var browserDestination: InAppBrowserDestination?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The ONE current-show palette for this scene. Listen and every secondary tab read it
    /// through `stationWashColors`; it is sampled only when the artwork URL changes.
    @StateObject private var washPalette = ArtworkPaletteModel(fetch: KXSFArtworkPaletteSampler.palette)
    /// Colours of the bundled KXSF logo, sampled once (offline) and used only by the Rewind wash.
    @State private var logoPalette: [ArtworkRGB] = []
    /// Stable identity of this scene's view, so each iPad scene registers independently.
    @State private var sceneID = UUID()

    /// Measured width of this scene's window. Layout follows available width,
    /// never a hardware model: a phone whose window becomes wide (e.g. a foldable's
    /// inner display) adopts the iPad shell, and returns to the phone shell when narrow.
    @State private var windowWidth: Double = 0

    private var isPadIdiom: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Wide shell: native sidebar-adaptable TabView with unified Listen + Shows.
    /// Otherwise iPhone keeps its custom bottom bar with separate Listen and Shows.
    private var shell: StationLayout.Shell {
        StationLayout.shell(isPadIdiom: isPadIdiom, windowWidth: windowWidth, verticalBar: verticalBarSignal)
    }

    /// System vertical-bar presentation trait read at the scene root (see `VerticalBarSignalReader`).
    /// Starts as `.unavailable` (custom shell) until a reader reports; never assumed present.
    @State private var verticalBarSignal: StationLayout.VerticalBarSignal = .unavailable

    var body: some View {
        Group {
            switch shell {
            case .wide:
                padRoot
            case .compactSystemTabs:
                compactSystemRoot
            case .compactCustom:
                phoneRoot
            }
        }
        .background { verticalBarReader }
        #if DEBUG
        .overlay(alignment: .topLeading) { shellProbe }
        #endif
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { windowWidth = $0 }
        .preferredColorScheme(.dark)
        .environment(\.stationWashColors, washColors)
        .task {
            liveShow.setSceneActive(sceneID, active: scenePhase == .active)
            await liveShow.refresh()
        }
        .task {
            guard logoPalette.isEmpty else { return }
            logoPalette = await KXSFArtworkPaletteSampler.logoPalette()
        }
        // Sampling happens only when the current show's artwork URL changes (never per frame).
        .task(id: liveShow.currentShow?.artworkURL) {
            washPalette.setArtwork(liveShow.currentShow?.artworkURL)
        }
        .onChange(of: scenePhase) { _, phase in
            liveShow.setSceneActive(sceneID, active: phase == .active)
            guard phase == .active else { return }
            // No-op unless the last attempt for this URL failed (then it retries once).
            washPalette.setArtwork(liveShow.currentShow?.artworkURL)
            Task { await liveShow.refresh() }
        }
        .onDisappear { liveShow.setSceneActive(sceneID, active: false) }
        .onOpenURL { url in
            guard url.scheme == "kxsf", url.host == "listen" else { return }
            selectedTab = .listen
        }
        .environment(\.openURL, OpenURLAction { url in
            browserDestination = InAppBrowserDestination(url: url)
            return .handled
        })
        .sheet(item: $browserDestination) { destination in
            InAppBrowser(url: destination.url)
                .ignoresSafeArea()
        }
    }

    // MARK: iPad

    /// iPad has no separate Shows destination: Listen unifies the live player
    /// and the schedule, so a `.shows` selection is displayed as Listen. The stored
    /// `.shows` is kept (not overwritten) while Listen stays selected, so folding
    /// back to the phone shell returns to Shows rather than silently changing it.
    private var padSelection: Binding<StationTab> {
        Binding(
            get: { selectedTab == .shows ? .listen : selectedTab },
            set: { newValue in
                if newValue == .listen && selectedTab == .shows { return }
                selectedTab = newValue
            }
        )
    }

    private var padRoot: some View {
        TabView(selection: padSelection) {
            Tab(StationTab.listen.title, systemImage: StationTab.listen.icon, value: StationTab.listen) {
                padPage(animatesWash: true) {
                    ShowsView(
                        liveShow: liveShow,
                        player: player,
                        // Approved large transparent (cutout) header logo on iPad and Duo inner;
                        // Mac uses the same treatment in KXSFMacApp.swift.
                        showsHorizontalLogo: true,
                        enlargesHeaderLogo: true
                    )
                }
            }
            Tab(StationTab.live.title, systemImage: StationTab.live.icon, value: StationTab.live) {
                padPage { KXSFLiveView(liveShow: liveShow) }
            }
            Tab(StationTab.about.title, systemImage: StationTab.about.icon, value: StationTab.about) {
                padPage { AboutKXSFView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(KXSFColors.signalYellow)
    }

    /// Palette colours for the wash (DEBUG gradient preview substitutes synthetic colours).
    private var washColors: [ArtworkRGB] {
        #if DEBUG
        if KXSFGradientPreview.isEnabled { return KXSFGradientPreview.colors }
        // Rewind/outage fixtures: deterministic, ignore any real show; Rewind still uses the
        // production logo palette, outage has no colours (existing dark fallback).
        if KXSFRewindUITestFixture.isActive {
            return KXSFRewindPolicy.washColors(
                currentShow: nil, showPalette: [],
                isRewind: KXSFRewindUITestFixture.isRewind && !KXSFRewindUITestFixture.isOutage,
                logoPalette: logoPalette)
        }
        #endif
        // A known show always keeps its own artwork palette; the brand (logo) colours are used
        // only for the Rewind gap and drop out as soon as a show or any non-Rewind state returns.
        return KXSFRewindPolicy.washColors(
            currentShow: liveShow.currentShow, showPalette: washPalette.colors,
            isRewind: liveShow.isRewindGap, logoPalette: logoPalette)
    }

    /// Listen's wash may drift only while playback is confirmed, the scene is active and Reduce
    /// Motion is off. DEBUG `-KXSFGradientPreview` also enables it (compiled out of Release).
    private var washMotionAllowed: Bool {
        #if DEBUG
        if KXSFGradientPreview.isEnabled { return !reduceMotion && scenePhase == .active }
        #endif
        return player.state.isPlaying && scenePhase == .active && !reduceMotion
    }

    /// Static wash for secondary tabs (no logo fade, no timeline), or the subtly moving one for
    /// wide-shell Listen. `dimming` keeps dense content readable.
    private func washBackground(animated: Bool, dimming: Double = 0) -> some View {
        KXSFArtworkGradientBackground(
            colors: washColors,
            blackHold: 0,
            dissolve: 0,
            isAnimating: animated,
            animatesChanges: !reduceMotion,
            showsLogoFade: false,
            isStatic: !animated,
            dimming: dimming
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Wide shell (iPad and Duo inner) page: artwork wash behind the existing content and layout.
    /// `animatesWash` is only passed by Listen; it still needs confirmed playback, an active
    /// scene, the Listen tab selected and Reduce Motion off.
    private func padPage<Content: View>(
        animatesWash: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        ZStack {
            washBackground(
                animated: animatesWash && padSelection.wrappedValue == .listen && washMotionAllowed,
                dimming: 0.3
            )
            content()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.stationBottomClearance, 24)
        .environment(\.stationGlassSurfaces, true)
    }

    /// Compact-phone secondary tab page (Duo outer system tabs and regular iPhone): static wash,
    /// glass surfaces, scrolling content untouched.
    /// `bottomClearance` is 24 under the system tab bar; the custom iPhone dock keeps the default.
    private func compactSecondaryPage<Content: View>(
        bottomClearance: CGFloat? = nil,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        ZStack {
            washBackground(animated: false)
            content()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.stationBottomClearance, bottomClearance ?? 112)
        .environment(\.stationGlassSurfaces, true)
    }

    // MARK: Vertical bar signal

    /// Reader lives in its own `@available` view so the deployment target (iOS 18) is unaffected.
    @ViewBuilder
    private var verticalBarReader: some View {
        if #available(iOS 27.1, *) {
            VerticalBarSignalReader { verticalBarSignal = $0 }
        } else {
            Color.clear.onAppear { verticalBarSignal = .unavailable }
        }
    }

    #if DEBUG
    /// Debug-only, non-interactive probe for independent UI verification of the real
    /// system state. `accessibilityValue` is "signal=<unavailable|absent|present>;shell=<…>;width=<pt>",
    /// published from what the root actually read; nothing is overridden or simulated.
    private var shellProbe: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("station-shell-probe")
            .accessibilityValue("signal=\(verticalBarSignal.rawValue);shell=\(shell.rawValue);width=\(Int(windowWidth))")
    }
    #endif

    // MARK: Compact phone, system TabView

    /// Standard system TabView for a compact phone window whose system bar is vertical.
    /// All four destinations are kept; selection is shared with the custom shell.
    private var compactSystemRoot: some View {
        TabView(selection: $selectedTab) {
            Tab(StationTab.listen.title, systemImage: StationTab.listen.icon, value: StationTab.listen) {
                // Listen draws its own black-topped wash (and its own bottom clearance).
                ZStack {
                    Color.black.ignoresSafeArea()
                    ListenView(player: player, liveShow: liveShow, usesHorizontalLogo: true)
                        .frame(maxWidth: 820)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .environment(\.stationBottomClearance, 24)
            }
            Tab(StationTab.shows.title, systemImage: StationTab.shows.icon, value: StationTab.shows) {
                compactSecondaryPage(bottomClearance: 24) { ShowsView(liveShow: liveShow) }
            }
            Tab(StationTab.live.title, systemImage: StationTab.live.icon, value: StationTab.live) {
                compactSecondaryPage(bottomClearance: 24) { KXSFLiveView(liveShow: liveShow) }
            }
            Tab(StationTab.about.title, systemImage: StationTab.about.icon, value: StationTab.about) {
                compactSecondaryPage(bottomClearance: 24) { AboutKXSFView() }
            }
        }
        .tint(KXSFColors.signalYellow)
    }

    // MARK: iPhone

    private var phoneRoot: some View {
        GeometryReader { geometry in
            let navigationHeight: CGFloat = 70
            // Bar dips up to 16pt into the bottom safe area (home indicator
            // devices). With no bottom inset (home-button devices) it would
            // fall off screen, so it sits 8pt above the edge instead.
            let navigationSafeAreaOverlap = min(16, geometry.safeAreaInsets.bottom - 8)

            ZStack {
                // Listen draws its own wash with the logo fade; the other tabs share the static
                // current-show wash. The dock below is unchanged.
                if selectedTab == .listen {
                    Color.black.ignoresSafeArea()
                } else {
                    washBackground(animated: false)
                }

                selectedDestination
                    .environment(\.stationNavigationReservedHeight, navigationHeight - navigationSafeAreaOverlap + 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                StationTabBar(selectedTab: $selectedTab)
                    .frame(width: geometry.size.width - 40, height: navigationHeight)
                    .position(
                        x: geometry.size.width / 2,
                        y: geometry.size.height + navigationSafeAreaOverlap - (navigationHeight / 2)
                    )
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    @ViewBuilder
    private var selectedDestination: some View {
        switch selectedTab {
        case .listen:
            // Regular iPhone only (not the Duo outer Listen in compactSystemRoot).
            ListenView(player: player, liveShow: liveShow, usesHorizontalLogo: true,
                       raisesHorizontalLogo: true)
        case .shows:
            ShowsView(liveShow: liveShow).environment(\.stationGlassSurfaces, true)
        case .live:
            KXSFLiveView(liveShow: liveShow).environment(\.stationGlassSurfaces, true)
        case .about:
            AboutKXSFView().environment(\.stationGlassSurfaces, true)
        }
    }
}

/// Reads the system's vertical-bar presentation trait and reports it. Separate and
/// availability-gated; `toolbarVerticalEdge` is optional, and nil is reported as `.absent`.
@available(iOS 27.1, *)
private struct VerticalBarSignalReader: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    let report: (StationLayout.VerticalBarSignal) -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: edge, initial: true) { _, newEdge in
                report(newEdge == nil ? .absent : .present)
            }
    }
}

enum StationTab: String, CaseIterable, Identifiable {
    case listen, shows, live, about

    var id: Self { self }

    var title: String {
        switch self {
        case .listen: "Listen"
        case .shows: "Shows"
        case .live: "KXSF Video"
        case .about: "About"
        }
    }

    var icon: String {
        switch self {
        case .listen: "dot.radiowaves.left.and.right"
        case .shows: "music.mic"
        case .live: "play.tv"
        case .about: "info.circle"
        }
    }
}

struct StationBackdrop: View {
    let isLive: Bool

    var body: some View {
        ZStack {
            KXSFColors.canvas
            Circle()
                .fill(KXSFColors.signalRed.opacity(isLive ? 0.22 : 0.14))
                .frame(width: 340, height: 340)
                .blur(radius: 104)
                .offset(x: -120, y: -240)
            Circle()
                .fill(KXSFColors.signalYellow.opacity(isLive ? 0.12 : 0.07))
                .frame(width: 260, height: 260)
                .blur(radius: 100)
                .offset(x: 150, y: 180)
            LinearGradient(
                colors: [.clear, .black.opacity(0.40)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .accessibilityHidden(true)
    }
}

private struct StationTabBar: View {
    @Binding var selectedTab: StationTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(StationTab.allCases) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 19, weight: .semibold))
                        Text(tab.title)
                            .font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(selectedTab == tab ? KXSFColors.signalYellow : .white.opacity(0.70))
                    .background {
                        if selectedTab == tab {
                            Capsule().fill(.white.opacity(0.12))
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab-\(tab.rawValue)")
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .padding(Self.capsulePadding)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().stroke(.white.opacity(0.14), lineWidth: 1) }
        #if DEBUG
        // Debug-only, non-interactive probe. Its frame is NOT used (a clear background shape
        // reports an infinite frame under AX); it only publishes the production padding so UI
        // tests derive the capsule edge from the tab buttons' real frames minus this value.
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityIdentifier("station-tab-bar-padding")
                .accessibilityValue("\(Self.capsulePadding)")
        }
        #endif
    }

    /// Space between the tab buttons and the visible capsule edge (single source of truth).
    static let capsulePadding: CGFloat = 6
}

#Preview {
    ContentView(player: .shared, liveShow: LiveShowStore())
}
