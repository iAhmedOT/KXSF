import KXSFCore
import SwiftUI
import UIKit

/// The watch UI is the iPhone Listen tab without the logo, adapted to a small screen: one
/// card (ultra-thin material, subtle border) holding only the current show's artwork and
/// title, and one circular player (`ListenView.playbackControl`). No labels, no eyebrow, no
/// navigation, and no metadata beyond the show.
struct WatchRadioView: View {
    @StateObject private var model = WatchRadioModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// System Reduce Motion, or (Debug builds only) the `-KXSFWatchUITestReduceMotion` launch
    /// argument so UI tests can exercise the reduced-motion title deterministically.
    private var reduceMotion: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-KXSFWatchUITestReduceMotion") { return true }
        #endif
        return systemReduceMotion
    }

    // Same values as KXSFColors in App/Shared/KXSFDesignSystem.swift (not compiled into the watch target).
    private static let signalRed = Color(red: 0.71, green: 0.11, blue: 0.14)
    private static let signalYellow = Color(red: 0.95, green: 0.77, blue: 0.10)

    /// iOS Listen uses a 108pt circle. On the watch it takes ~62% of the available width
    /// (108pt on the largest cases, smaller on narrow ones), never above 108 and never
    /// below the 44pt touch minimum.
    private static func buttonDiameter(forWidth width: CGFloat) -> CGFloat {
        min(max(width * 0.62, 44), 108)
    }

    /// Smallest the circle shrinks to when the card is tall (long titles, accessibility
    /// sizes). Below this the screen scrolls instead of shrinking the control further.
    private static let minimumProminentDiameter: CGFloat = 64
    private static let stackSpacing: CGFloat = 8
    /// Room for the circle's shadow (radius 6, y 3) and a little breathing space.
    private static let verticalReserve: CGFloat = 12

    /// Square show artwork beside the title; compact so the card plus circle fit 40mm.
    private static let artworkSize: CGFloat = 36

    @State private var statusCardHeight: CGFloat = 0
    @State private var errorMessageHeight: CGFloat = 0

    /// Width-based size, reduced so the card and circle both fit the viewport height on
    /// small cases (40mm). When the content cannot fit even at the minimum prominent size,
    /// the circle stops shrinking and the ScrollView takes over.
    private func diameter(viewport: CGSize, hasError: Bool) -> CGFloat {
        let widthBased = Self.buttonDiameter(forWidth: viewport.width)
        if dynamicTypeSize.isAccessibilitySize {
            return min(widthBased, Self.minimumProminentDiameter)
        }
        guard statusCardHeight > 0 else { return widthBased }
        var used = statusCardHeight + Self.stackSpacing + Self.verticalReserve
        if hasError { used += errorMessageHeight + Self.stackSpacing }
        let fitting = viewport.height - used
        return min(widthBased, max(fitting, Self.minimumProminentDiameter)).rounded(.down)
    }

    var body: some View {
        let presentation = model.presentation

        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: Self.stackSpacing) {
                    statusCard
                        .onGeometryHeight { statusCardHeight = $0 }
                    playbackButton(
                        presentation,
                        diameter: diameter(viewport: viewport.size, hasError: presentation.errorMessage != nil)
                    )

                    if let message = presentation.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryHeight { errorMessageHeight = $0 }
                            .accessibilityIdentifier("watch-error-message")
                    }
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        // Full-screen backdrop behind the content only; the GeometryReader above keeps its
        // safe-area viewport, so layout, scrolling and hit testing are unchanged.
        .background {
            WatchStationBackdrop(isPlaying: model.playback == .playing)
                .ignoresSafeArea()
        }
        .task {
            model.isSceneActive = scenePhase == .active
            await model.keepShowFresh()
        }
        .onChange(of: scenePhase) { _, phase in
            model.isSceneActive = phase == .active
            if phase == .active {
                Task { await model.refreshShow() }
            }
        }
    }

    private var statusCard: some View {
        // Either the verified show's artwork + title, or the official station logo + "KXSF",
        // always as a pair (no labels, no status wording).
        let card = model.card
        let isStation = card == .station
        return HStack(spacing: 8) {
            WatchCardArtwork(image: isStation ? nil : model.artworkImage, size: Self.artworkSize)
                .accessibilityLabel(card.artworkAccessibilityLabel)
                .accessibilityIdentifier(isStation ? "watch-station-logo" : "watch-show-artwork")

            // One line at full .headline bold size; scrolls (marquee) only when the measured
            // title is wider than its slot. Reduce Motion and accessibility sizes wrap the full
            // title instead (never scaled) and the screen scrolls vertically if needed.
            let allowsMotion = !reduceMotion && !dynamicTypeSize.isAccessibilitySize
            WatchMarqueeTitle(text: card.title, allowsMotion: allowsMotion)
                .foregroundStyle(.white)
                // Fresh view state (offset, measurements, loop) for every title / text size /
                // motion mode, so nothing from a previous show is ever retained.
                .id(WatchMarqueeTitle.Identity(text: card.title, dynamicTypeSize: dynamicTypeSize, allowsMotion: allowsMotion))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(card.accessibilityLabel)
                .accessibilityIdentifier(isStation ? "watch-station-text" : "watch-show-text")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.14), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch-status-card")
    }

    private func playbackButton(_ presentation: WatchPlaybackPresentation, diameter: CGFloat) -> some View {
        Button(action: model.togglePlayback) {
            Group {
                switch presentation.control {
                case .play:
                    Image(systemName: "play.fill")
                case .pause:
                    Image(systemName: "pause.fill")
                case .connecting:
                    ProgressView().controlSize(.large)
                }
            }
            .font(.system(size: diameter * 0.37, weight: .bold))
            .frame(width: diameter, height: diameter)
            .background(.ultraThinMaterial, in: Circle())
            .overlay { Circle().stroke(.white.opacity(0.18), lineWidth: 1) }
            .shadow(color: .black.opacity(0.34), radius: 6, y: 3)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .tint(presentation.control == .pause ? Self.signalRed : Self.signalYellow)
        .foregroundStyle(presentation.control == .pause ? Self.signalRed : Self.signalYellow)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityValue(presentation.accessibilityValue)
        .accessibilityIdentifier("watch-play-button")
    }
}

/// The iOS `StationBackdrop` (App/Sources/ContentView.swift) adapted to the watch: same
/// canvas, red and yellow glows, playback-dependent opacities and clear-to-black overlay.
/// The iPhone version uses fixed points for a ~393×852pt phone; here every size, blur and
/// offset is that same fraction of the actual full-screen size, so the glows sit in the same
/// relative positions (red top-left, yellow lower-right) on any watch case.
private struct WatchStationBackdrop: View {
    /// True only in the confirmed `.playing` state, as iOS passes `PlaybackState.isPlaying`.
    let isPlaying: Bool

    // Same values as KXSFColors in App/Shared/KXSFDesignSystem.swift (not compiled into the watch target).
    private static let canvas = Color(red: 0.02, green: 0.02, blue: 0.02)
    private static let signalRed = Color(red: 0.71, green: 0.11, blue: 0.14)
    private static let signalYellow = Color(red: 0.95, green: 0.77, blue: 0.10)

    /// iPhone reference canvas the iOS point values were tuned on.
    private static let referenceWidth: CGFloat = 393
    private static let referenceHeight: CGFloat = 852

    var body: some View {
        GeometryReader { proxy in
            // Sizes, blur and x offsets scale with width (keeps each glow's softness-to-size
            // ratio); y offsets scale with height (keeps each glow's vertical position).
            let x = proxy.size.width / Self.referenceWidth
            let y = proxy.size.height / Self.referenceHeight
            let scale = x

            ZStack {
                Self.canvas
                Circle()
                    .fill(Self.signalRed.opacity(isPlaying ? 0.22 : 0.14))
                    .frame(width: 340 * scale, height: 340 * scale)
                    .blur(radius: 104 * scale)
                    .offset(x: -120 * x, y: -240 * y)
                Circle()
                    .fill(Self.signalYellow.opacity(isPlaying ? 0.12 : 0.07))
                    .frame(width: 260 * scale, height: 260 * scale)
                    .blur(radius: 100 * scale)
                    .offset(x: 150 * x, y: 180 * y)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.40)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The card title. With motion allowed it is a single line at full `.headline` bold size; if
/// the title's one-line width exceeds the slot left beside the artwork it scrolls right to
/// left as a seamless loop (rules and timings in `KXSFCore.WatchTitleMarquee`), only while
/// the app is active and not luminance-reduced. Otherwise (Reduce Motion, accessibility text
/// sizes) the full title wraps over as many lines as it needs.
///
/// Geometry: no view in this subtree is ever laid out wider than the slot. (The previous
/// version placed `.fixedSize()` copies of the title in a background and an overlay. They did
/// not resize the card, but XCUITest reported the card's frame as the union of the slot and
/// those natural-width copies at their target offset. On 42mm, with a 906pt title, that came
/// out as x −880, width 1844, which is exactly the strip at `-travel`.) Overflow is now
/// decided by `ViewThatFits`, which lays out only the child it picks. The moving copies are
/// drawn in a slot-sized `Canvas`, and the slot has zero ideal width, so the title's natural
/// width can never feed into the card's size.
///
/// Accessibility: the whole view is exposed as ONE static text carrying the full title; every
/// drawn copy is decorative.
private struct WatchMarqueeTitle: View {
    let text: String
    let allowsMotion: Bool

    /// Changes whenever the title must start over from a clean state.
    struct Identity: Hashable {
        let text: String
        let dynamicTypeSize: DynamicTypeSize
        let allowsMotion: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private static let font = Font.headline.weight(.bold)

    private var isActive: Bool { scenePhase == .active && !isLuminanceReduced }

    var body: some View {
        content
            // The slot is exactly the width the card's HStack leaves after the artwork. Zero
            // ideal width means that even an unconstrained (ideal-size) probe never sees the
            // title's natural width, so the title can never widen the card.
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            .accessibilityRepresentation { Text(verbatim: text) }
    }

    @ViewBuilder
    private var content: some View {
        if !allowsMotion {
            // `WatchTitleMarquee.layout` is `.wrapped` exactly when motion is not allowed.
            line
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        } else {
            // The first child is used only when the title's one-line ideal width fits the
            // slot: a still title, same layout as before. Otherwise the marquee strip is
            // used, which is always exactly slot-sized.
            ViewThatFits(in: .horizontal) {
                line.lineLimit(1)
                WatchMarqueeStrip(text: text, font: Self.font, isActive: isActive)
            }
            .accessibilityHidden(true)
        }
    }

    private var line: some View {
        Text(verbatim: text).font(Self.font)
    }
}

/// The overflowing title's slot: a hidden one-line copy sets the slot's height (its width is
/// the offered slot width, never the title's natural width). The visible copies are drawn in
/// a `Canvas` of exactly that size, so no laid-out frame extends past the slot. The text is
/// resolved and measured with the environment's font, Dynamic Type size and foreground style.
///
/// Motion is a pure function of elapsed time (`WatchTitleMarquee.offset`). It runs on an
/// animation timeline only while the app is active and not luminance-reduced; otherwise the
/// timeline is paused and the title rests at the start. Each new title / text size / motion
/// mode is a new view (see `.id` at the call site) and every return to active restarts the
/// cycle, so nothing from a previous show carries over.
private struct WatchMarqueeStrip: View {
    let text: String
    let font: Font
    let isActive: Bool

    @State private var cycleStart = Date.now

    private static let trailingFade: CGFloat = 10

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                TimelineView(.animation(paused: !isActive)) { timeline in
                    Canvas { context, size in
                        var title = context.resolve(Text(verbatim: text).font(font))
                        title.shading = .style(.foreground)
                        let textWidth = title.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
                        let key = WatchTitleMarquee.RunKey(
                            text: text,
                            textWidth: textWidth,
                            availableWidth: size.width,
                            allowsMotion: true,
                            isActive: isActive
                        )
                        guard let plan = key.plan else {
                            context.draw(title, at: .zero, anchor: .topLeading)
                            return
                        }
                        let x = WatchTitleMarquee.offset(elapsed: timeline.date.timeIntervalSince(cycleStart), plan: plan)
                        context.draw(title, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                        context.draw(title, at: CGPoint(x: x + plan.travel, y: 0), anchor: .topLeading)
                    }
                }
            }
            .clipped()
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: Self.trailingFade)
                }
            }
            .onChange(of: isActive) { _, _ in cycleStart = .now }
    }
}

/// The card's image: the verified show's decoded artwork, or (when `image` is nil) the
/// official KXSF station logo from the shared asset catalog. No other placeholder exists.
private struct WatchCardArtwork: View {
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image("KXSFLogo").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        }
    }
}

private struct HeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private extension View {
    /// Reports this view's laid-out height.
    func onGeometryHeight(_ perform: @escaping (CGFloat) -> Void) -> some View {
        background(GeometryReader { Color.clear.preference(key: HeightPreferenceKey.self, value: $0.size.height) })
            .onPreferenceChange(HeightPreferenceKey.self, perform: perform)
    }
}
