import ImageIO
import SwiftUI
import KXSFCore

struct ListenView: View {
    @ObservedObject var player: AudioPlayerService
    @ObservedObject var liveShow: LiveShowStore
    /// Compact-phone Listen (outer Duo and regular iPhone): horizontal wordmark instead of the
    /// square logo, artwork-derived background and glass surfaces.
    var usesHorizontalLogo: Bool = false
    /// Regular iPhone Listen only (set at `ContentView.phoneRoot`; Duo outer leaves it false):
    /// the horizontal logo is top-aligned inside its unchanged box and its top padding is moved
    /// to the bottom, so the logo sits higher without changing anything below it.
    var raisesHorizontalLogo: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Environment(\.stationNavigationReservedHeight) private var navigationReserved
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Palette of the current show's artwork, owned once by `ContentView` and shared with the
    /// secondary tabs (no second download/extraction here).
    @Environment(\.stationWashColors) private var sharedWashColors
    @State private var isVisible = false
    /// Global maxY of the horizontal logo's padded frame (0 until measured; outer Duo only).
    @State private var logoBottom: CGFloat = 0
    /// Length of the short black-to-colour dissolve below the logo, in points.
    private static let logoDissolve: CGFloat = 35
    /// Regular iPhone (raised logo): gradual dissolve from the real artwork bottom.
    private static let raisedLogoDissolve: CGFloat = 48

    /// Real extracted palette; DEBUG builds launched with `-KXSFGradientPreview` use a synthetic
    /// vivid palette instead (visual test only; compiled out of Release).
    private var gradientColors: [ArtworkRGB] {
        #if DEBUG
        if KXSFGradientPreview.isEnabled { return KXSFGradientPreview.colors }
        #endif
        return sharedWashColors
    }

    /// True only while the player confirms playback. The DEBUG gradient preview argument also
    /// enables it so motion can be inspected without audio (compiled out of Release).
    private var isGradientMotionAllowed: Bool {
        #if DEBUG
        if KXSFGradientPreview.isEnabled { return true }
        #endif
        return player.state.isPlaying
    }

    private var stackSpacing: CGFloat { dynamicTypeSize.isAccessibilitySize ? 16 : 24 }
    private var topPadding: CGFloat { dynamicTypeSize.isAccessibilitySize ? 12 : 24 }
    private var maxLogoSize: CGFloat { dynamicTypeSize.isAccessibilitySize ? 220 : 280 }
    private let playButtonSize: CGFloat = 108
    /// Show title size on the stacked (regular iPhone / Duo outer) card: 33pt bold at the default
    /// text size (was .title, 28pt), scaling with Dynamic Type.
    @ScaledMetric(relativeTo: .title) private var showTitleSize: CGFloat = 33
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

    @ViewBuilder
    private func logoImage(_ side: CGFloat, availableWidth: CGFloat) -> some View {
        if usesHorizontalLogo {
            // Root cause of the idle/show size jump: a flexible frame takes whatever the parent
            // proposes (up to its max), and the parent VStack proposes a different size once the
            // taller stacked card is present. Ideal size + fixedSize pins the proposal to the
            // same max box the idle state resolved to, so size and top position never change.
            // The art is bounded to 0.79 of that box (accepted ~387px vs ~489px measured on the
            // 699px reference screenshot); the outer frame keeps the original box so layout,
            // centering and vertical position are unchanged.
            let boxWidth = max(minLogoSize, min(availableWidth - 40, 360))
            let boxHeight = min(side, 140)
            let artScale: CGFloat = 387.0 / 489.0
            // Fitted size inside the same art box as before (asset is 851x315), computed so the
            // mask below sits on the image's own bounds and the layout does not change.
            let assetAspect: CGFloat = 851.0 / 315.0
            let fitWidth = min(boxWidth * artScale, boxHeight * artScale * assetAspect)
            // Same accepted transparent cutout as the iPad header: the outer black is removed so
            // the artwork wash shows through. No bottom fade mask.
            Group {
                if let cutout = KXSFLogoCutout.image {
                    Image(decorative: cutout, scale: 1).resizable()
                } else {
                    Image("KXSFHorizontalLogo").resizable()
                }
            }
                .frame(width: fitWidth, height: fitWidth / assetAspect)
                // Regular iPhone: art is top-aligned in the box, with the 8pt top padding restored
                // (8 top + 8 bottom = same 16pt total as before), so the logo sits ~8pt lower while
                // the card, play button and dock do not move. Duo keeps centred alignment.
                // Regular iPhone only: report the fitted image's own bottom (global coords), not
                // the padded 140pt container, so the dissolve starts at the real artwork bottom.
                .background {
                    if raisesHorizontalLogo {
                        GeometryReader { proxy in
                            Color.clear.preference(key: ListenLogoBottomKey.self,
                                                   value: proxy.frame(in: .global).maxY)
                        }
                    }
                }
                .frame(width: boxWidth, height: boxHeight,
                       alignment: raisesHorizontalLogo ? .top : .center)
                .padding(.top, 8)
                .padding(.bottom, 8)
                // Duo (unchanged): reports the padded backdrop bottom.
                .background {
                    if !raisesHorizontalLogo {
                        GeometryReader { proxy in
                            Color.clear.preference(key: ListenLogoBottomKey.self,
                                                   value: proxy.frame(in: .global).maxY)
                        }
                    }
                }
                .accessibilityLabel("KXSF 102.5 FM, San Francisco Community Radio")
        } else {
            Image("KXSFLogo")
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.65), radius: 24, y: 16)
                .accessibilityLabel("KXSF 102.5 FM, San Francisco Community Radio")
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let logo = logoSize(availableHeight: geometry.size.height, width: geometry.size.width)
            let originY = geometry.frame(in: .global).minY
            // Outer Duo: logo bottom in this view's coordinates (estimate until measured).
            let logoBottomLocal = logoBottom > 0 ? max(0, logoBottom - originY) : 170
            ZStack(alignment: .top) {
                if usesHorizontalLogo {
                    // Compact phone: no black/fade overlay; the artwork wash runs edge to edge
                    // behind the transparent logo.
                    EmptyView()
                } else {
                    LinearGradient(
                        colors: [.black, .black, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: dynamicTypeSize.isAccessibilitySize ? 340 : 390)
                    .ignoresSafeArea(edges: .top)
                    .accessibilityHidden(true)
                }

                ScrollView {
                    if usesSideBySideLayout(size: geometry.size) {
                        // Short landscape: a vertical stack (logo + card + 108pt play) is taller
                        // than the space above the floating bar, so the play button ended up
                        // under the capsule. Logo left, card + play right: nothing to scroll.
                        let room = geometry.size.height - navigationReserved - topPadding
                        let side = max(minLogoSize, min(maxLogoSize, room))
                        HStack(spacing: 24) {
                            logoImage(side, availableWidth: geometry.size.width * 0.4)
                            VStack(spacing: 16) {
                                statusPanel(stacked: false, artworkSize: 104)
                                playbackControl
                            }
                            .frame(maxWidth: 420)
                        }
                        .padding(.top, topPadding)
                        .padding(.horizontal, 20)
                        .padding(.bottom, max(navigationReserved, 24))
                        .frame(maxWidth: .infinity, alignment: .top)
                    } else {
                        // Regular iPhone (raised logo) gets extra breathing room between the play
                        // circle and the bottom dock; Duo outer has a side dock and needs none.
                        let bottomPadding = max(navigationReserved, 24)
                            + (isAccessibilityLandscape(geometry.size) ? 24 : 0)
                            + (raisesHorizontalLogo ? 20 : 0)
                        // Outer Duo with a current show: the card hugs its stacked content
                        // (artwork/title/host/time); spare height goes to the gaps outside it.
                        let stacked = usesHorizontalLogo && (nowPlayingShow != nil || showsStationFallback)
                        // logoBottomLocal already includes the top padding and the logo block, so
                        // topPadding is not subtracted again. The two gaps are reserved at their
                        // real minimums (logo→show 20, show→play 36), not the 24pt stack spacing.
                        let cardRoom = geometry.size.height - bottomPadding
                            - max(logoBottomLocal, 150) - playButtonSize - 20 - 36
                        // Text block (title up to two lines + host + time + 18pt of gaps),
                        // scaled with the title size; a longer title or larger text scrolls.
                        let textReserve = 140 * (showTitleSize / 33)
                        let artworkSize = dynamicTypeSize.isAccessibilitySize
                            ? 120 : max(104, min(280, cardRoom - textReserve, geometry.size.width - 90))
                        let flexibleGap = usesHorizontalLogo
                        VStack(spacing: 0) {
                            logoImage(logo, availableWidth: geometry.size.width)

                            // Compact phone: one flexible space before the show info, then a fixed
                            // modest gap to the play circle. Spare height stays above the info;
                            // the bottom padding keeps the circle clear of the dock. Overflow
                            // (long titles, large text) just scrolls.
                            if flexibleGap {
                                // Spare height is shared evenly by logo→show, show→play and the
                                // space below play; each keeps a minimum (show→play 36pt, 28pt at
                                // accessibility sizes) so nothing touches. Overflow scrolls.
                                Spacer(minLength: 0)
                                    .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 12 : 20)
                            } else {
                                Spacer(minLength: stackSpacing).frame(maxHeight: stackSpacing)
                            }

                            statusPanel(stacked: stacked, artworkSize: artworkSize)

                            if flexibleGap {
                                Spacer(minLength: 0)
                                    .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 28 : 36)
                            } else {
                                Spacer(minLength: stackSpacing).frame(maxHeight: stackSpacing)
                            }

                            playbackControl

                            if flexibleGap {
                                // Absorbs a share of spare height below play; the dock padding
                                // below it is unchanged.
                                Spacer(minLength: 0)
                            }
                        }
                        // Fill the visible height (below top/above bottom padding) so the
                        // spacers have room to grow; taller content simply scrolls.
                        .frame(minHeight: usesHorizontalLogo
                               ? max(0, geometry.size.height - topPadding - bottomPadding - 1) : 0,
                               alignment: .top)
                        .padding(.top, topPadding)
                        .padding(.horizontal, 20)
                        // AX landscape only: the scroll view fills the screen behind the
                        // capsule and its tall card leaves the play circle flush against the
                        // capsule at the end of the scroll; reserve extra room below it.
                        .padding(.bottom, bottomPadding)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .scrollIndicators(.hidden)
                // Outer Duo only: stay still when content fits; still scrolls (and bounces)
                // when long show names / accessibility sizes overflow. Others unchanged.
                .scrollBounceBehavior(usesHorizontalLogo ? .basedOnSize : .automatic,
                                      axes: .vertical)
            }
        }
        .onPreferenceChange(ListenLogoBottomKey.self) { value in
            if usesHorizontalLogo, value > 0, abs(value - logoBottom) > 0.5 { logoBottom = value }
        }
        // Experimental (outer Duo only): sits under all content and safe areas, never affects
        // layout or hit testing. The existing black top fade above stays in place on top of it.
        .background(alignment: .top) {
            if usesHorizontalLogo {
                KXSFArtworkGradientBackground(
                    colors: gradientColors,
                    blackHold: logoBottom > 0 ? logoBottom : 170,
                    dissolve: raisesHorizontalLogo ? Self.raisedLogoDissolve : Self.logoDissolve,
                    easedDissolve: raisesHorizontalLogo,
                    // Motion only reflects confirmed playback (never loading/failed/idle).
                    isAnimating: isVisible && scenePhase == .active && !reduceMotion
                        && isGradientMotionAllowed,
                    animatesChanges: !reduceMotion,
                    showsLogoFade: false,
                    fillsCanvas: true
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    /// Trimmed host name, or nil when missing/blank (the byline is then omitted).
    /// Also omitted when the title already carries the host (never repeated, never invented).
    private static func displayHost(_ name: String?, title: String) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return KXSFHTMLText.preferredHostName(showTitle: title, candidateHost: trimmed)
    }

    private func statusPanel(stacked: Bool, artworkSize: CGFloat) -> some View {
        Group {
            if let currentShow = nowPlayingShow, stacked {
                // Outer Duo: centred vertical stack that hugs its content. Unused height is
                // placed outside the card by the caller's flexible gaps.
                let host = Self.displayHost(currentShow.hostName, title: currentShow.name)
                // Both compact horizontal layouts (regular iPhone and Duo) use tight 4pt metadata gaps.
                VStack(spacing: 10) {
                    ShowArtwork(show: currentShow, size: artworkSize, usesLogoFallback: true)
                    VStack(spacing: 4) {
                    // One-line marquee when it overflows; Reduce Motion / accessibility sizes keep
                    // the full wrapped text (no line limit: long titles grow the card).
                    let marqueeMotion = !reduceMotion && !dynamicTypeSize.isAccessibilitySize
                    let marqueeActive = isVisible && scenePhase == .active
                    ListenMarqueeLine(text: currentShow.name,
                                      font: .system(size: showTitleSize, weight: .bold),
                                      allowsMotion: marqueeMotion, isActive: marqueeActive)
                        .id(ListenMarqueeLine.Identity(text: currentShow.name, dynamicTypeSize: dynamicTypeSize, allowsMotion: marqueeMotion))
                        .foregroundStyle(Color.white)
                        .kxsfDebugCardPart("now-playing-title")
                    if let host {
                        ListenMarqueeLine(text: "with \(host)", font: .title3,
                                          allowsMotion: marqueeMotion, isActive: marqueeActive)
                            .id(ListenMarqueeLine.Identity(text: "with \(host)", dynamicTypeSize: dynamicTypeSize, allowsMotion: marqueeMotion))
                            .foregroundStyle(.white.opacity(0.62))
                            .kxsfDebugCardPart("now-playing-host")
                    }
                    Text(currentShow.displayTimeRange)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(KXSFColors.signalYellow)
                        .kxsfDebugCardPart("now-playing-time")
                    }
                    if isStreamFailed {
                        Text("Stream unavailable")
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(KXSFColors.signalRed)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("now-playing-card")
                .accessibilityLabel(showAccessibilityLabel(currentShow, host: host))
                .kxsfDebugCardPartProbes()
            } else if let currentShow = nowPlayingShow {
                HStack(spacing: 16) {
                    ShowArtwork(show: currentShow, size: 104, usesLogoFallback: true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(player.state.isPlaying ? "NOW PLAYING" : "CURRENT SHOW")
                            .font(.caption2.weight(.bold))
                            .tracking(1.1)
                            .foregroundStyle(KXSFColors.signalYellow)
                        Text(currentShow.name)
                            .font(.title3.weight(.bold))
                            // Accessibility sizes show the whole title; the card grows to fit it.
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .foregroundStyle(.white)
                            .kxsfDebugCardPart("now-playing-title")
                        if let hostName = Self.displayHost(currentShow.hostName, title: currentShow.name) {
                            Text("with \(hostName)")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                                .kxsfDebugCardPart("now-playing-host")
                        }
                        Text(currentShow.displayTimeRange)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(KXSFColors.signalYellow)
                            .kxsfDebugCardPart("now-playing-time")
                        if isStreamFailed {
                            Text("Stream unavailable")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(KXSFColors.signalRed)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("now-playing-card")
                .accessibilityLabel(showAccessibilityLabel(currentShow, host: Self.displayHost(currentShow.hostName, title: currentShow.name)))
                .kxsfDebugCardPartProbes()
            } else if showsStationFallback {
                stationFallbackContent(stacked: stacked, artworkSize: artworkSize)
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
        .frame(maxWidth: .infinity, minHeight: stacked ? nil : statusContentHeight,
               maxHeight: stacked ? nil : statusMaxHeight)
        .padding(stacked ? 0 : 18)
        // Compact horizontal Listen status (show or loading/fallback): no card surface,
        // info sits directly on the wash.
        .modifier(OptionalListenSurface(isSurfaceless: usesHorizontalLogo,
                                        usesGlass: usesHorizontalLogo))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback-status-card")
    }

    /// No current show in the schedule: present the station itself. Render-only; no schedule
    /// entry, host or time is invented. A real `nowPlayingShow` always takes priority.
    private var showsStationFallback: Bool {
        #if DEBUG
        if KXSFRewindUITestFixture.isActive { return nowPlayingShow == nil }
        #endif
        return nowPlayingShow == nil && liveShow.currentShow == nil
    }

    /// Station-brand "KXSF Rewind" placeholder (easily reversible: return false here to restore
    /// "KXSF Live" everywhere). Only for a proven gap in a recent live schedule; the store decides
    /// (`KXSFRewindPolicy`). Outage, loading, empty, restored or unreadable schedules stay "KXSF Live".
    private var showsRewind: Bool {
        guard showsStationFallback else { return false }
        #if DEBUG
        if KXSFRewindUITestFixture.isActive {
            return KXSFRewindUITestFixture.isRewind && !KXSFRewindUITestFixture.isOutage
        }
        #endif
        return liveShow.isRewindGap && liveShow.currentShow == nil
    }

    private var stationTitle: String { showsRewind ? "KXSF Rewind" : "KXSF Live" }
    private static let rewindByline = "Prerecorded shows previously aired on KXSF 102.5"

    /// Byline: one line at regular sizes (12pt, mild shrink floor ≈ 11pt); wraps at accessibility sizes.
    private func rewindBylineText(centered: Bool) -> some View {
        Text(Self.rewindByline)
            .font(.system(size: 12))
            .multilineTextAlignment(centered ? .center : .leading)
            // Wide (non-centered) variant sits beside the logo, so it may wrap instead of truncating.
            .lineLimit(centered && !dynamicTypeSize.isAccessibilitySize ? 1 : nil)
            .minimumScaleFactor(centered && !dynamicTypeSize.isAccessibilitySize ? 0.92 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white.opacity(0.62))
    }

    private var stationFallbackLabel: String {
        let base = showsRewind ? "KXSF Rewind. \(Self.rewindByline)" : "KXSF Live"
        return isStreamFailed ? "\(base). Stream unavailable" : base
    }

    @ViewBuilder
    private func stationFallbackContent(stacked: Bool, artworkSize: CGFloat) -> some View {
        if stacked {
            VStack(spacing: 10) {
                stationLogo(size: artworkSize)
                VStack(spacing: 4) {
                    Text(stationTitle)
                        .font(.system(size: showTitleSize, weight: .bold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(Color.white)
                    if showsRewind {
                        rewindBylineText(centered: true)
                    }
                }
                if isStreamFailed {
                    Text("Stream unavailable")
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(KXSFColors.signalRed)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("now-playing-card")
            .accessibilityLabel(stationFallbackLabel)
        } else {
            HStack(spacing: 16) {
                stationLogo(size: 104)
                VStack(alignment: .leading, spacing: 6) {
                    Text(stationTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .foregroundStyle(.white)
                    if showsRewind {
                        rewindBylineText(centered: false)
                    }
                    if isStreamFailed {
                        Text("Stream unavailable")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(KXSFColors.signalRed)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("now-playing-card")
            .accessibilityLabel(stationFallbackLabel)
        }
    }

    /// Regular square station logo, aspect-fit (no recolor, no crop).
    private func stationLogo(size: CGFloat) -> some View {
        Image("KXSFLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var playbackControl: some View {
        playbackButton
            .buttonStyle(.plain)
            .modifier(ListenSurface(shape: Circle(),
                                    usesGlass: usesHorizontalLogo, interactive: true,
                                    strokeOpacity: 0.18))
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
                        // .plain / glass styles can leave the glyph white; set it explicitly.
                        .foregroundStyle(player.state.isPlaying ? KXSFColors.signalRed : KXSFColors.signalYellow)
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
        case .loading: usesHorizontalLogo ? "SAN FRANCISCO" : "CONNECTING"
        case .failed: "STREAM STATUS"
        case .idle: "SAN FRANCISCO"
        }
    }

    private var statusTitle: String {
        switch player.state {
        case .idle: "Listen Now"
        // Outer Duo never shows connection text; the play button carries the spinner.
        case .loading: usesHorizontalLogo ? "Listen Now" : "Connecting to KXSF…"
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
        if KXSFRewindUITestFixture.isActive { return nil }
        #endif
        // Outer Duo shows the current show whenever it is known (also idle, before playback);
        // loading/failed keep their explicit status text. Other screens: only while playing.
        // Outer Duo keeps the current show through idle, loading, playing and failed; the
        // spinner and failure state are communicated elsewhere without replacing the show.
        if usesHorizontalLogo { return liveShow.currentShow }
        return player.state.isPlaying ? liveShow.currentShow : nil
    }

    private var isStreamFailed: Bool {
        if case .failed = player.state { return true }
        return false
    }

    /// "Now playing" only while playback is confirmed; otherwise the show is just the current one.
    private func showAccessibilityLabel(_ show: KXSFShow, host: String?) -> String {
        var label = player.state.isPlaying ? "Now playing: " : "Current show: "
        label += show.name
        if let host { label += ", hosted by \(host)" }
        label += ", \(show.displayTimeRange)"
        if isStreamFailed { label += ". Stream unavailable" }
        return label
    }
}

private struct ListenLogoBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The status card's surface, omitted for the surfaceless compact-phone show info.
private struct OptionalListenSurface: ViewModifier {
    let isSurfaceless: Bool
    let usesGlass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSurfaceless {
            content
        } else {
            content.modifier(ListenSurface(shape: RoundedRectangle(cornerRadius: 28),
                                           usesGlass: usesGlass, interactive: false,
                                           strokeOpacity: 0.14))
        }
    }
}

/// Surface behind the Listen status card and play circle.
/// One-line centered marquee line for the stacked compact Listen status (title / host).
/// Fits: static, centered. Overflows: scrolls right-to-left as a seamless loop (rules in
/// `WatchTitleMarquee`) only while `isActive`. `ViewThatFits` lays out just one child and the
/// moving copies are drawn in a slot-sized `Canvas`, so the natural text width never widens
/// the parent. Reduce Motion / accessibility sizes keep the original wrapped multiline text.
/// The accessibility label is supplied by the enclosing combined card; drawn copies are hidden.
private struct ListenMarqueeLine: View {
    let text: String
    let font: Font
    let allowsMotion: Bool
    let isActive: Bool

    /// Fresh scroll state whenever text / text size / motion mode changes.
    struct Identity: Hashable {
        let text: String
        let dynamicTypeSize: DynamicTypeSize
        let allowsMotion: Bool
    }

    var body: some View {
        if allowsMotion {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: text).font(font).lineLimit(1)
                ListenMarqueeStrip(text: text, font: font, isActive: isActive)
            }
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .center)
            .accessibilityHidden(true)
        } else {
            Text(verbatim: text)
                .font(font)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ListenMarqueeStrip: View {
    let text: String
    let font: Font
    let isActive: Bool

    @State private var cycleStart = Date.now

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                TimelineView(.animation(paused: !isActive)) { timeline in
                    Canvas { context, size in
                        var line = context.resolve(Text(verbatim: text).font(font))
                        line.shading = .style(.foreground)
                        let textWidth = line.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
                        let key = WatchTitleMarquee.RunKey(
                            text: text, textWidth: textWidth, availableWidth: size.width,
                            allowsMotion: true, isActive: isActive)
                        guard let plan = key.plan else {
                            context.draw(line, at: .zero, anchor: .topLeading)
                            return
                        }
                        let x = WatchTitleMarquee.offset(elapsed: timeline.date.timeIntervalSince(cycleStart), plan: plan)
                        context.draw(line, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                        context.draw(line, at: CGPoint(x: x + plan.travel, y: 0), anchor: .topLeading)
                    }
                }
            }
            .clipped()
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: proxy.size.width) { _, _ in cycleStart = .now }
                }
            }
            .onChange(of: isActive) { _, _ in cycleStart = .now }
    }
}

/// Outer Duo (`usesGlass`) on iOS/macOS 26+: one native tinted Liquid Glass layer, so the moving
/// artwork gradient shows through. The system swaps glass for an opaque treatment under Reduce
/// Transparency; we also use an explicit solid dark fill so contrast is guaranteed.
/// Everything else (and older OSes) keeps the original `.ultraThinMaterial` + hairline stroke.
private struct ListenSurface<S: Shape>: ViewModifier {
    let shape: S
    let usesGlass: Bool
    let interactive: Bool
    let strokeOpacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesGlass, reduceTransparency {
            content
                .background(Color.black.opacity(0.82), in: shape)
                .overlay { shape.stroke(.white.opacity(0.28), lineWidth: 1) }
        } else if usesGlass, #available(iOS 26.0, macOS 26.0, *) {
            // No extra material/stroke: that would double up and mute the glass.
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay { shape.stroke(.white.opacity(strokeOpacity), lineWidth: 1) }
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private var glass: Glass {
        let base = Glass.regular.tint(.black.opacity(0.28))
        return interactive ? base.interactive() : base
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
/// Debug-only deterministic gradient preview (`-KXSFGradientPreview`). Synthetic colours, NOT
/// artwork; only replaces what the outer-Duo background draws. Absent in Release.
enum KXSFGradientPreview {
    static let argument = "-KXSFGradientPreview"
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }
    static let colors: [ArtworkRGB] = [
        ArtworkRGB(red: 0.62, green: 0.10, blue: 0.20),
        ArtworkRGB(red: 0.10, green: 0.45, blue: 0.62),
        ArtworkRGB(red: 0.20, green: 0.58, blue: 0.18),
    ]
}

/// Debug-only fixtures for the KXSF Rewind screenshot (`-KXSFUITestRewind`) and for the outage /
/// loading / saved-schedule look it must NOT be confused with (`-KXSFUITestRewindOutage`). They
/// only choose which presentation Listen and the wash use (no show, schedule, player, widget or
/// network is touched). The Rewind fixture still runs the production logo sampler and the real
/// brand wash. Compiled out of Release.
enum KXSFRewindUITestFixture {
    static let rewindArgument = "-KXSFUITestRewind"
    static let outageArgument = "-KXSFUITestRewindOutage"
    static var isRewind: Bool { ProcessInfo.processInfo.arguments.contains(rewindArgument) }
    static var isOutage: Bool { ProcessInfo.processInfo.arguments.contains(outageArgument) }
    /// Either fixture suppresses any real current show so the state is deterministic.
    static var isActive: Bool { isRewind || isOutage }
}

/// Debug-only presentation fixture for UI tests (`-KXSFUITestLongLiveShow`). It replaces only
/// what `ListenView` presents; it never touches the schedule store, player, widget snapshot,
/// Live Activity or network, and is compiled out of Release builds. The content is synthetic
/// test text, not station data.
enum KXSFListenUITestFixture {
    static let argument = "-KXSFUITestLongLiveShow"
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains(argument) || KXSFArtworkEdgesFixture.isEnabled
    }

    static let name = "The Extended Late Night Community Radio Experimental Sounds and Field Recordings Hour"
    static let host = "Alexandria Montgomery-Featherstone"
    static let timeRange = "10:00 pm - 12:00 am"

    /// No artwork URL (unless the artwork-edges fixture is on, which supplies a placeholder URL
    /// that is never fetched): the test needs no network.
    static var show: KXSFShow {
        KXSFShow(
            day: .monday,
            name: KXSFArtworkEdgesFixture.isEnabled ? "Artwork Edge Fixture" : name,
            timeRange: timeRange,
            detailURL: URL(string: "https://fixture.invalid/long-live-show")!,
            artworkURL: KXSFArtworkEdgesFixture.isEnabled ? URL(string: "https://fixture.invalid/art.png") : nil,
            hostName: host,
            isNowPlaying: true
        )
    }
}

/// Debug-only synthetic artwork (`-KXSFUITestArtworkEdges`, plus `-KXSFUITestArtworkWide` for a
/// non-square image) with red/green/blue/yellow markers at TL/TR/BL/BR. `ShowArtwork` feeds it
/// through its normal image fit/frame path. Compiled out of Release.
enum KXSFArtworkEdgesFixture {
    static let argument = "-KXSFUITestArtworkEdges"
    static let wideArgument = "-KXSFUITestArtworkWide"
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }
    static var isWide: Bool { ProcessInfo.processInfo.arguments.contains(wideArgument) }

    static let image: UIImage? = {
        guard isEnabled else { return nil }
        let size = isWide ? CGSize(width: 800, height: 450) : CGSize(width: 600, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let m: CGFloat = 90
            let marks: [(UIColor, CGRect)] = [
                (.red, CGRect(x: 0, y: 0, width: m, height: m)),
                (.green, CGRect(x: size.width - m, y: 0, width: m, height: m)),
                (.blue, CGRect(x: 0, y: size.height - m, width: m, height: m)),
                (.yellow, CGRect(x: size.width - m, y: size.height - m, width: m, height: m)),
            ]
            for (color, rect) in marks { color.setFill(); ctx.fill(rect) }
        }
    }()
}
#endif

/// Downloads and downsamples the show artwork off the main thread (HTTPS only, 200, size-capped,
/// same policy as CarPlay) and extracts the palette. Any failure returns `[]` (dark fallback).
enum KXSFArtworkPaletteSampler {
    private static let sampleSide = 32

    /// Palette of the bundled official `KXSFLogo` asset (used only for the KXSF Rewind wash).
    /// Same downsample size and the same `ArtworkPalette.extract` as show artwork; no network, no
    /// recolouring, no synthetic colours. The caller samples once and caches the result. An
    /// unreadable asset yields `[]` (honest dark fallback).
    nonisolated static func logoPalette() async -> [ArtworkRGB] {
        await Task.detached(priority: .utility) { () -> [ArtworkRGB] in
            guard let image = UIImage(named: "KXSFLogo")?.cgImage,
                  image.width > 0, image.height > 0 else { return [] }
            let longest = Double(max(image.width, image.height))
            let scale = Double(sampleSide) / longest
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

/// Slow, soft, music-player-style colour wash behind the outer Duo Listen screen. Pure black
/// at the top (behind the logo), dissolving downward; darkened again toward the tab bar so
/// text and controls keep contrast. With no palette it is plain dark (no invented colours).
/// The timeline only drives cheap offsets; no image work happens per frame.
struct KXSFArtworkGradientBackground: View {
    let colors: [ArtworkRGB]
    /// Screen-space y where the logo's black backdrop ends; black is held down to here.
    let blackHold: CGFloat
    /// Length of the short dissolve below `blackHold`.
    let dissolve: CGFloat
    /// Smoothstep-eased dissolve (regular iPhone). Default keeps the linear ramp.
    var easedDissolve: Bool = false
    let isAnimating: Bool
    let animatesChanges: Bool
    /// Secondary tabs: no logo, so no black logo hold/dissolve at the top.
    var showsLogoFade: Bool = true
    /// Secondary tabs: render the idle (phase 0) wash without any TimelineView.
    var isStatic: Bool = false
    /// Extra black over the colour wash (0...1). Wide shells use it so dense content stays readable.
    var dimming: Double = 0
    /// Compact Listen only: with a palette, fill the whole canvas (including the top) with a dark
    /// tint of the first real palette colour under the blobs. Empty palette keeps the dark fallback.
    var fillsCanvas: Bool = false

    private static let canvasTintOpacity = 0.32

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(colors: [.black, Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
            if fillsCanvas, let first = colors.first {
                // First palette colour at modest strength blended over black (no hard fade).
                Color(red: first.red * Self.canvasTintOpacity,
                      green: first.green * Self.canvasTintOpacity,
                      blue: first.blue * Self.canvasTintOpacity)
                    .transition(.opacity)
                    .animation(animatesChanges ? .easeInOut(duration: 1.4) : nil, value: colors)
            }
            wash
                .opacity(colors.isEmpty ? 0 : 1)
                .animation(animatesChanges ? .easeInOut(duration: 1.4) : nil, value: colors)
            if dimming > 0 { Color.black.opacity(dimming) }
            // Black stays pure behind the logo, dissolves right below it, and returns toward
            // the bottom bar.
            GeometryReader { proxy in
                let h = max(proxy.size.height, 1)
                let hold = min(max(blackHold - proxy.frame(in: .global).minY, 0) / h, 0.5)
                let end = min(hold + dissolve / h, 0.6)
                LinearGradient(
                    stops: showsLogoFade
                        ? [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: hold),
                        ]
                        + (easedDissolve
                           ? Self.easedStops(from: hold, to: end, startOpacity: 1) : [])
                        + [
                            .init(color: .black.opacity(0), location: end),
                            .init(color: .black.opacity(0), location: max(end, 0.65)),
                            .init(color: .black.opacity(0.55), location: 1),
                        ]
                        : [
                            .init(color: .black.opacity(0), location: 0),
                            .init(color: .black.opacity(0), location: 0.65),
                            .init(color: .black.opacity(0.55), location: 1),
                        ],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
    }

    /// Interior stops of a smoothstep black-opacity ramp from `startOpacity` to 0 between two
    /// gradient locations (end points are added by the caller).
    static func easedStops(from: CGFloat, to: CGFloat, startOpacity: Double) -> [Gradient.Stop] {
        [0.2, 0.4, 0.6, 0.8].map { t in
            let s = t * t * (3 - 2 * t)
            return Gradient.Stop(color: .black.opacity(startOpacity * (1 - s)),
                                 location: from + (to - from) * t)
        }
    }

    private var wash: some View {
        GeometryReader { proxy in
            if isStatic {
                blobs(size: proxy.size, t: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { timeline in
                    // Fixed phase when not animating (reduce motion / hidden): static, never frozen mid-jump.
                    blobs(size: proxy.size, t: isAnimating ? timeline.date.timeIntervalSinceReferenceDate : 0)
                }
            }
        }
        .compositingGroup()
    }

    private func blobs(size: CGSize, t: Double) -> some View {
        let w = size.width, h = size.height
        let baseRadius = max(w, h) * 0.32
        let palette = Array(colors.prefix(3))
        return ZStack {
            // Four smaller feathered fields. Each takes a real palette colour; fields that share a
            // colour (always, for grey/one-colour art) differ only in luminance, size and opacity,
            // so monochrome stays monochrome and no hue or saturation is invented.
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

struct ShowArtwork: View {
    let show: KXSFShow
    let size: CGFloat
    /// Listen only: missing/failed artwork shows the regular station logo instead of a note glyph.
    var usesLogoFallback = false

    var body: some View {
        Group {
            #if DEBUG
            if let test = KXSFArtworkEdgesFixture.image {
                // Same production fit/frame path as remote artwork, with synthetic corner art.
                fitted(Image(uiImage: test))
            } else {
                content
            }
            #else
            content
            #endif
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if let artworkURL = show.artworkURL {
            AsyncImage(url: artworkURL, transaction: Transaction(animation: .default)) { phase in
                switch phase {
                case .success(let image):
                    fitted(image)
                default:
                    artworkFallback
                }
            }
        } else {
            artworkFallback
        }
    }

    /// Actual artwork: whole image, aspect preserved, in a square slot. No crop, mask or overlay.
    /// Subtle rounding (~7pt on 210pt art, ~2pt on 58pt) is applied after `.scaledToFit()`, so it
    /// clips the image's actual rendered bounds, not the square slot. It trims a tiny corner area.
    private func fitted(_ image: Image, rounded: Bool = true) -> some View {
        image
            .resizable()
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: rounded ? min(size * 0.035, 8) : 0, style: .continuous))
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private var artworkFallback: some View {
        if usesLogoFallback {
            fitted(Image("KXSFLogo"), rounded: false)
        } else {
            noteFallback
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                        .stroke(.white.opacity(0.16), lineWidth: 1)
                }
        }
    }

    private var noteFallback: some View {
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
