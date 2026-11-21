import SwiftUI
import KXSFCore

struct ContentView: View {
    @ObservedObject var player: AudioPlayerService
    @ObservedObject var liveShow: LiveShowStore
    @State private var selectedTab: StationTab = .listen
    @State private var browserDestination: InAppBrowserDestination?
    @Environment(\.scenePhase) private var scenePhase
    /// Stable identity of this scene's view, so each iPad scene registers independently.
    @State private var sceneID = UUID()

    /// iPad uses the native sidebar-adaptable TabView; iPhone keeps its
    /// existing custom bottom bar with separate Listen and Shows destinations.
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        Group {
            if isPad {
                padRoot
            } else {
                phoneRoot
            }
        }
        .preferredColorScheme(.dark)
        .task {
            liveShow.setSceneActive(sceneID, active: scenePhase == .active)
            await liveShow.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            liveShow.setSceneActive(sceneID, active: phase == .active)
            guard phase == .active else { return }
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
    /// and the schedule. A stray `.shows` selection maps to Listen.
    private var padSelection: Binding<StationTab> {
        Binding(
            get: { selectedTab == .shows ? .listen : selectedTab },
            set: { selectedTab = $0 }
        )
    }

    private var padRoot: some View {
        TabView(selection: padSelection) {
            Tab(StationTab.listen.title, systemImage: StationTab.listen.icon, value: StationTab.listen) {
                padPage { ShowsView(liveShow: liveShow, player: player) }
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

    private func padPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            StationBackdrop(isLive: player.state.isPlaying)
                .ignoresSafeArea()
            content()
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.stationBottomClearance, 24)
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
                StationBackdrop(isLive: player.state.isPlaying)
                    .ignoresSafeArea()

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
            ListenView(player: player, liveShow: liveShow)
        case .shows:
            ShowsView(liveShow: liveShow)
        case .live:
            KXSFLiveView(liveShow: liveShow)
        case .about:
            AboutKXSFView()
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
