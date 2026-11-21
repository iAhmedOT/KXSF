import SwiftUI
import KXSFCore

struct ListenView: View {
    @ObservedObject var player: AudioPlayerService
    @ObservedObject var liveShow: LiveShowStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Environment(\.stationNavigationReservedHeight) private var navigationReserved

    private var stackSpacing: CGFloat { dynamicTypeSize.isAccessibilitySize ? 16 : 24 }
    private var topPadding: CGFloat { dynamicTypeSize.isAccessibilitySize ? 12 : 24 }
    private var maxLogoSize: CGFloat { dynamicTypeSize.isAccessibilitySize ? 220 : 280 }
    private let playButtonSize: CGFloat = 108
    private let minLogoSize: CGFloat = 96

    /// Logo edge that lets logo, status card and play button all fit above the
    /// floating bar for the height actually available; text sizes are untouched.
    private func logoSize(availableHeight: CGFloat, width: CGFloat) -> CGFloat {
        let fixed = topPadding + stackSpacing * 2 + statusContentHeight + 36 + playButtonSize
        let room = availableHeight - navigationReserved - fixed
        return max(minLogoSize, min(maxLogoSize, width - 40, room))
    }

    /// Landscape at default text size. Accessibility sizes keep the scrolling vertical stack.
    private func usesSideBySideLayout(size: CGSize) -> Bool {
        size.width > size.height && !dynamicTypeSize.isAccessibilitySize
    }

    private func isAccessibilityLandscape(_ size: CGSize) -> Bool {
        size.width > size.height && dynamicTypeSize.isAccessibilitySize
    }

    private func logoImage(_ side: CGFloat) -> some View {
        Image("KXSFLogo")
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.65), radius: 24, y: 16)
            .accessibilityLabel("KXSF 102.5 FM, San Francisco Community Radio")
    }

    var body: some View {
        GeometryReader { geometry in
            let logo = logoSize(availableHeight: geometry.size.height, width: geometry.size.width)
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [.black, .black, .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 340 : 390)
                .ignoresSafeArea(edges: .top)
                .accessibilityHidden(true)

                ScrollView {
                    if usesSideBySideLayout(size: geometry.size) {
                        // Short landscape: a vertical stack (logo + card + 108pt play) is taller
                        // than the space above the floating bar, so the play button ended up
                        // under the capsule. Logo left, card + play right: nothing to scroll.
                        let room = geometry.size.height - navigationReserved - topPadding
                        let side = max(minLogoSize, min(maxLogoSize, room))
                        HStack(spacing: 24) {
                            logoImage(side)
                            VStack(spacing: 16) {
                                statusPanel
                                playbackControl
                            }
                            .frame(maxWidth: 420)
                        }
                        .padding(.top, topPadding)
                        .padding(.horizontal, 20)
                        .padding(.bottom, max(navigationReserved, 24))
                        .frame(maxWidth: .infinity, alignment: .top)
                    } else {
                        VStack(spacing: stackSpacing) {
                            logoImage(logo)

                            statusPanel

                            playbackControl
                        }
                        .padding(.top, topPadding)
                        .padding(.horizontal, 20)
                        // AX landscape only: the scroll view fills the screen behind the
                        // capsule and its tall card leaves the play circle flush against the
                        // capsule at the end of the scroll; reserve extra room below it.
                        .padding(.bottom, max(navigationReserved, 24)
                                 + (isAccessibilityLandscape(geometry.size) ? 24 : 0))
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var statusPanel: some View {
        Group {
            if let currentShow = nowPlayingShow {
                HStack(spacing: 16) {
                    ShowArtwork(show: currentShow, size: 104)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("NOW PLAYING")
                            .font(.caption2.weight(.bold))
                            .tracking(1.1)
                            .foregroundStyle(KXSFColors.signalYellow)
                        Text(currentShow.name)
                            .font(.title3.weight(.bold))
                            // Accessibility sizes show the whole title; the card grows to fit it.
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .foregroundStyle(.white)
                            .kxsfDebugCardPart("now-playing-title")
                        if let hostName = currentShow.hostName {
                            Text("with \(hostName)")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                                .kxsfDebugCardPart("now-playing-host")
                        }
                        Text(currentShow.timeRange)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(KXSFColors.signalYellow)
                            .kxsfDebugCardPart("now-playing-time")
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("now-playing-card")
                .accessibilityLabel("Now playing: \(currentShow.name), \(currentShow.hostName ?? "host unavailable"), \(currentShow.timeRange)")
                .kxsfDebugCardPartProbes()
            } else {
                VStack(spacing: 6) {
                    Text(statusEyebrow)
                        .font(.caption.weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(KXSFColors.signalYellow)
                    Text(statusTitle)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                }
                .accessibilityIdentifier("playback-status")
                .accessibilityLabel(player.state.isPlaying ? "Live on KXSF" : statusTitle)
            }
        }
        .frame(maxWidth: .infinity, minHeight: statusContentHeight, maxHeight: statusMaxHeight)
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
        .overlay {
            RoundedRectangle(cornerRadius: 28)
                .stroke(.white.opacity(0.14), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback-status-card")
    }

    private var playbackControl: some View {
        playbackButton
            .buttonStyle(.plain)
            .background(.ultraThinMaterial, in: Circle())
            .overlay { Circle().stroke(.white.opacity(0.18), lineWidth: 1) }
            .shadow(color: .black.opacity(0.34), radius: 16, y: 8)
    }

    private var playbackButton: some View {
        Button(action: player.togglePlayback) {
            Group {
                if player.state == .loading {
                    ProgressView()
                        .controlSize(.large)
                } else {
                    Image(systemName: player.state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 38, weight: .bold))
                }
            }
            .frame(width: playButtonSize, height: playButtonSize)
            .contentShape(Circle())
        }
        .tint(player.state.isPlaying ? KXSFColors.signalRed : KXSFColors.signalYellow)
        .frame(width: playButtonSize, height: playButtonSize)
        // The Button is itself the single accessibility element (full 108pt frame, action and
        // button trait intact); identifier and label sit directly on it, no wrapper element.
        .accessibilityIdentifier("playback-control")
        .accessibilityLabel(playbackControlLabel)
    }

    private var playbackControlLabel: String {
        switch player.state {
        case .loading: "Cancel connection to KXSF"
        case .playing: "Pause KXSF live stream"
        case .idle, .failed: "Play KXSF live stream"
        }
    }

    private var statusEyebrow: String {
        switch player.state {
        case .playing: "ON AIR NOW"
        case .loading: "CONNECTING"
        case .failed: "STREAM STATUS"
        case .idle: "SAN FRANCISCO"
        }
    }

    private var statusTitle: String {
        switch player.state {
        case .idle: "Listen Now"
        case .loading: "Connecting to KXSF…"
        case .playing: liveShow.showName ?? "Live on KXSF"
        case .failed: "Stream unavailable"
        }
    }

    private var statusContentHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 148 : 104
    }

    /// Default sizes keep the fixed card height (stable across idle/playing). Accessibility
    /// sizes treat `statusContentHeight` as a minimum only, so long show text is never clipped;
    /// the page scrolls instead.
    private var statusMaxHeight: CGFloat? {
        dynamicTypeSize.isAccessibilitySize ? nil : statusContentHeight
    }

    /// The show the card presents: the schedule's current show while audio plays.
    private var nowPlayingShow: KXSFShow? {
        #if DEBUG
        if KXSFListenUITestFixture.isEnabled { return KXSFListenUITestFixture.show }
        #endif
        return player.state.isPlaying ? liveShow.currentShow : nil
    }
}

#if DEBUG
private struct KXSFCardPartKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}
#endif

extension View {
    /// Debug-only: records the bounds of a card text part so UI tests can read its frame.
    @ViewBuilder
    fileprivate func kxsfDebugCardPart(_ id: String) -> some View {
        #if DEBUG
        anchorPreference(key: KXSFCardPartKey.self, value: .bounds) { [id: $0] }
        #else
        self
        #endif
    }

    /// Debug-only geometry probes. The card stays ONE combined VoiceOver element with the full
    /// label; these are separate, non-interactive siblings (applied after the combine) whose
    /// frames equal the title / host / time text. Compiled out of Release.
    @ViewBuilder
    fileprivate func kxsfDebugCardPartProbes() -> some View {
        #if DEBUG
        overlayPreferenceValue(KXSFCardPartKey.self) { parts in
            GeometryReader { proxy in
                ForEach(parts.keys.sorted(), id: \.self) { id in
                    let rect = proxy[parts[id]!]
                    Color.clear
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                        .accessibilityElement()
                        .accessibilityIdentifier(id)
                }
            }
        }
        #else
        self
        #endif
    }
}

#if DEBUG
/// Debug-only presentation fixture for UI tests (`-KXSFUITestLongLiveShow`). It replaces only
/// what `ListenView` presents; it never touches the schedule store, player, widget snapshot,
/// Live Activity or network, and is compiled out of Release builds. The content is synthetic
/// test text, not station data.
enum KXSFListenUITestFixture {
    static let argument = "-KXSFUITestLongLiveShow"
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    static let name = "The Extended Late Night Community Radio Experimental Sounds and Field Recordings Hour"
    static let host = "Alexandria Montgomery-Featherstone"
    static let timeRange = "10:00 pm - 12:00 am"

    /// No artwork URL: the card shows the standard artwork placeholder at its real 104pt size,
    /// so the test needs no network.
    static let show = KXSFShow(
        day: .monday,
        name: name,
        timeRange: timeRange,
        detailURL: URL(string: "https://fixture.invalid/long-live-show")!,
        artworkURL: nil,
        hostName: host,
        isNowPlaying: true
    )
}
#endif

struct ShowArtwork: View {
    let show: KXSFShow
    let size: CGFloat

    var body: some View {
        Group {
            if let artworkURL = show.artworkURL {
                AsyncImage(url: artworkURL, transaction: Transaction(animation: .default)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        artworkFallback
                    }
                }
            } else {
                artworkFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var artworkFallback: some View {
        ZStack {
            LinearGradient(
                colors: [KXSFColors.signalRed, Color(red: 0.12, green: 0.08, blue: 0.04)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundStyle(KXSFColors.signalYellow)
        }
    }
}
