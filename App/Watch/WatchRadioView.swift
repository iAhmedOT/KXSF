import KXSFCore
import SwiftUI
import UIKit

/// The watch UI is the iPhone Listen tab without the logo, adapted to a small screen: one
/// card (glass, with a material fallback) over an artwork-derived background, holding only the current show's artwork and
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
    /// Muted gray for the host byline (white at 72%, as on iPhone).
    private static let mutedGray = Color.white.opacity(0.72)

    /// Adaptive vertical budget. The GeometryReader height is the safe-area viewport (the
    /// system top area is already excluded). From it we subtract the measured text block (and
    /// error message), the fixed gaps and a small reserve for the button shadow; what remains is
    /// shared between artwork and button. The button takes ~45% (44-72pt); artwork gets the rest
    /// (up to 96pt). When space is tight the artwork shrinks first (down to 30pt) while the
    /// button stays >= 44pt; if even that does not fit, the content scrolls.
    /// Layout: one row with the artwork at the left and the play button at the right (same
    /// size), the title + host centered below. Both squares share one size, 64-76pt, limited by
    /// the viewport width (two squares + the row gap + side margins) and by the height left
    /// after the text. If even 64pt does not fit vertically, the content scrolls.
    private static let maximumSide: CGFloat = 76
    private static let minimumSide: CGFloat = 64
    /// Gap between artwork and button (8-12pt, wider on larger watches).
    private static let minimumRowSpacing: CGFloat = 8
    private static let maximumRowSpacing: CGFloat = 12
    /// Gap between the row and the text, and above the error message.
    private static let stackSpacing: CGFloat = 4
    private static let horizontalMargin: CGFloat = 6
    /// Layout margin inside the safe viewport (the system top area is already excluded), and
    /// room for the circle's shadow.
    private static let verticalMargin: CGFloat = 0
    private static let shadowReserve: CGFloat = 4

    @State private var measuredTextHeight: CGFloat = 38
    @State private var measuredErrorHeight: CGFloat = 0

    private func rowSpacing(viewportWidth: CGFloat) -> CGFloat {
        viewportWidth >= 180 ? Self.maximumRowSpacing : (viewportWidth >= 165 ? 10 : Self.minimumRowSpacing)
    }

    private func sizes(viewport: CGSize, hasError: Bool) -> (side: CGFloat, spacing: CGFloat) {
        let spacing = rowSpacing(viewportWidth: viewport.width)
        let widthLimit = (viewport.width - 2 * Self.horizontalMargin - spacing) / 2
        var fixed = 2 * Self.verticalMargin + Self.shadowReserve + Self.stackSpacing + measuredTextHeight
        if hasError { fixed += Self.stackSpacing + measuredErrorHeight }
        let heightLimit = viewport.height - fixed
        // Never clip horizontally; otherwise fit height down to 64pt, then scroll.
        var side = min(Self.maximumSide, widthLimit, max(heightLimit, Self.minimumSide)).rounded(.down)
        side = max(side, min(Self.minimumSide, widthLimit.rounded(.down)))
        if dynamicTypeSize.isAccessibilitySize { side = min(side, Self.minimumSide) }
        return (max(side, 40), spacing)
    }

    var body: some View {
        let presentation = model.presentation

        GeometryReader { viewport in
            ScrollView {
                let layout = sizes(viewport: viewport.size, hasError: presentation.errorMessage != nil)
                VStack(spacing: Self.stackSpacing) {
                    statusStack(artworkSize: layout.side, button: {
                        playbackButton(presentation, diameter: layout.side)
                    }, rowSpacing: layout.spacing)

                    if let message = presentation.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(WatchHeightReader())
                            .onPreferenceChange(WatchHeightKey.self) { measuredErrorHeight = $0 }
                            .accessibilityIdentifier("watch-error-message")
                    }
                }
                .padding(.horizontal, Self.horizontalMargin)
                .padding(.vertical, Self.verticalMargin)
                .padding(.bottom, Self.shadowReserve)
                // Centered when it fits; scrolls when it does not.
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .center)
            }
            .scrollIndicators(.hidden)
        }
        // Full-screen backdrop behind the content only; the GeometryReader above keeps its
        // safe-area viewport, so layout, scrolling and hit testing are unchanged.
        .background {
            WatchArtworkBackdrop(
                colors: model.washColors,
                // Motion only for confirmed playback, an active scene and Reduce Motion off
                // (luminance-reduced is checked inside). Idle, loading, failed: static.
                isAnimating: model.playback == .playing && scenePhase == .active && !reduceMotion,
                animatesChanges: !reduceMotion
            )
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

    /// Surface-less, centered status stack (no glass card): artwork, title, host, time.
    private func statusStack<Control: View>(
        artworkSize: CGFloat,
        @ViewBuilder button: () -> Control,
        rowSpacing: CGFloat
    ) -> some View {
        // Either the verified show's artwork + title, or the official station logo + "KXSF",
        // always as a pair (no labels, no status wording).
        let card = model.card
        let isStation = card == .station
        return VStack(spacing: Self.stackSpacing) {
            // Artwork left, play button right, same row and size.
            HStack(spacing: rowSpacing) {
                WatchCardArtwork(image: isStation ? nil : model.artworkImage, size: artworkSize)
                    .accessibilityLabel(card.artworkAccessibilityLabel)
                    .accessibilityIdentifier(isStation ? "watch-station-logo" : "watch-show-artwork")
                button()
            }
            .frame(maxWidth: .infinity)

            // Title/host share the artwork's left edge: the text block is exactly the centered
            // row's width (2 * side + spacing), left aligned inside it.
            let rowWidth = 2 * artworkSize + rowSpacing

            // One line at full .headline bold size; scrolls (marquee) only when the measured
            // title is wider than its slot. Reduce Motion and accessibility sizes wrap the full
            // title instead (never scaled) and the screen scrolls vertically if needed.
            let allowsMotion = !reduceMotion && !dynamicTypeSize.isAccessibilitySize
            // Host and time exist only for the verified show/artwork pair; the station
            // fallback shows just "KXSF".
            let meta = model.show.metadata(for: card)
            VStack(alignment: .leading, spacing: 1) {
                WatchMarqueeTitle(text: card.title, allowsMotion: allowsMotion)
                    .foregroundStyle(.white)
                    // Fresh view state (offset, measurements, loop) for every title / text size /
                    // motion mode, so nothing from a previous show is ever retained.
                    .id(WatchMarqueeTitle.Identity(text: card.title, dynamicTypeSize: dynamicTypeSize, allowsMotion: allowsMotion))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(card.accessibilityLabel)
                    .accessibilityIdentifier(isStation ? "watch-station-text" : "watch-show-text")
                if let host = meta.hostName {
                    WatchMarqueeTitle(text: "with \(host)", allowsMotion: allowsMotion, font: .caption2)
                        .foregroundStyle(Self.mutedGray)
                        .id(WatchMarqueeTitle.Identity(text: "with \(host)", dynamicTypeSize: dynamicTypeSize, allowsMotion: allowsMotion))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("with \(host)")
                        .accessibilityIdentifier("watch-show-host")
                }
            }
            // Same width as the row, so the left edges line up with the artwork's.
            .frame(width: rowWidth, alignment: .leading)
            // One-line height is independent of width; wrapped text only runs at the 64pt side.
            .background(WatchHeightReader())
            .onPreferenceChange(WatchHeightKey.self) { measuredTextHeight = $0 }
        }
        .frame(maxWidth: .infinity)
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
            .modifier(WatchSurface(shape: Circle(), interactive: true, strokeOpacity: 0.18))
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

private struct WatchHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Reports the height of the view it is the background of.
private struct WatchHeightReader: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: WatchHeightKey.self, value: proxy.size.height.rounded(.up))
        }
    }
}

/// The iOS Listen artwork wash adapted to the watch: neutral dark canvas, up to three colours
/// taken from the current show's artwork (`WatchRadioModel.washColors`) as soft radial blobs
/// positioned by `KXSFCore.GradientMotion`, darkened for contrast, and heavier toward the bottom.
/// With no colours (idle, loading, failed, no artwork) it is plain dark: nothing is invented.
///
/// Motion is cheap (blob offsets only, no image work) and runs on a 20 fps timeline only while
/// `isAnimating` and the display is not luminance-reduced (Always-On); otherwise the wash is a
/// static phase-0 render with no TimelineView at all.
private struct WatchArtworkBackdrop: View {
    let colors: [ArtworkRGB]
    let isAnimating: Bool
    let animatesChanges: Bool
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private static let canvas = Color(red: 0.02, green: 0.02, blue: 0.02)

    /// Same strength as the iPhone `canvasTintOpacity`.
    private static let canvasTint = 0.32

    private var shouldMove: Bool { isAnimating && !isLuminanceReduced }

    var body: some View {
        ZStack {
            Self.canvas
            GeometryReader { proxy in
                Group {
                    if shouldMove {
                        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
                            blobs(size: proxy.size, t: timeline.date.timeIntervalSinceReferenceDate)
                        }
                    } else {
                        blobs(size: proxy.size, t: 0)
                    }
                }
                .compositingGroup()
            }
            .opacity(colors.isEmpty ? 0 : (isLuminanceReduced ? 0.45 : 1))
            .animation(animatesChanges ? .easeInOut(duration: 1.4) : nil, value: colors)
            // Keeps the glass card and white text readable over the brightest artwork colours.
            // (Lightened from 0.3 / 0.5 so the artwork wash and its motion stay visible.)
            Color.black.opacity(0.18)
            LinearGradient(colors: [.clear, .black.opacity(0.38)], startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func blobs(size: CGSize, t: Double) -> some View {
        let w = size.width, h = size.height
        // Same four-field renderer as KXSFArtworkGradientBackground; radius is proportional to
        // the (smaller) watch screen.
        let baseRadius = max(w, h) * 0.32
        let palette = Array(colors.prefix(3))
        return ZStack {
            // Full-canvas base tint of the first real artwork colour (as the iPhone
            // `fillsCanvas` base does), so the screen is never near-black between blobs.
            if let first = palette.first {
                Color(red: first.red * Self.canvasTint,
                      green: first.green * Self.canvasTint,
                      blue: first.blue * Self.canvasTint)
            }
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

/// Glass surface for the card and play circle. watchOS 26+: one native tinted glass layer.
/// Reduce Transparency: solid dark fill + stroke. Older watchOS: the previous ultra-thin
/// material + hairline stroke.
private struct WatchSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let strokeOpacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color.black.opacity(0.82), in: shape)
                .overlay { shape.stroke(.white.opacity(0.28), lineWidth: 1) }
        } else if #available(watchOS 26.0, *) {
            content.glassEffect(
                interactive ? Glass.regular.tint(.black.opacity(0.28)).interactive()
                            : Glass.regular.tint(.black.opacity(0.28)),
                in: shape
            )
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay { shape.stroke(.white.opacity(strokeOpacity), lineWidth: 1) }
        }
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
    /// Defaults to the card title's font; the host line passes its own.
    var font: Font = WatchMarqueeTitle.titleFont

    /// Changes whenever the title must start over from a clean state.
    struct Identity: Hashable {
        let text: String
        let dynamicTypeSize: DynamicTypeSize
        let allowsMotion: Bool
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    fileprivate static let titleFont = Font.headline.weight(.bold)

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
                WatchMarqueeStrip(text: text, font: font, isActive: isActive)
            }
            .accessibilityHidden(true)
        }
    }

    private var line: some View {
        Text(verbatim: text).font(font)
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

