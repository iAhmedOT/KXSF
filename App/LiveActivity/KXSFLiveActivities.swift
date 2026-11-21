import ActivityKit
import SwiftUI
import WidgetKit

@main
struct KXSFLiveActivities: WidgetBundle {
    var body: some Widget {
        KXSFNowPlayingLiveActivity()
        KXSFHomeWidget()
    }
}

private struct KXSFNowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KXSFLiveActivityAttributes.self) { context in
            KXSFLiveActivityFamilyContent(
                context: context,
                medium: { mediumContent(context: context) }
            )
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveArtwork(revision: context.state.artworkRevision, size: 46)
                        .fixedSize()
                        .frame(maxHeight: .infinity, alignment: .center)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NOW PLAYING")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(KXSFColors.mediaOrange)
                        Text(context.state.showTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        activityMetadata(context: context)
                            .font(.caption2)
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    playbackButton(context: context, size: 38)
                        .frame(maxHeight: .infinity, alignment: .center)
                }
            } compactLeading: {
                // Pre-baked circular bitmap — SwiftUI clipShape is unreliable in compact DI.
                LiveArtwork(
                    revision: context.state.artworkRevision,
                    size: 24,
                    style: .compactIsland
                )
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(KXSFColors.mediaOrange)
                    .frame(minWidth: 16, minHeight: 16)
            } minimal: {
                LiveArtwork(
                    revision: context.state.artworkRevision,
                    size: 22,
                    style: .compactIsland
                )
            }
            .widgetURL(KXSFConstants.listenDeepLink)
            .keylineTint(KXSFColors.mediaOrange)
        }
        // Opt in to the .small family (CarPlay Dashboard, Watch Smart Stack). The default
        // (medium) family is still what iPhone Lock Screen renders.
        .supplementalActivityFamilies([.small])
    }

    private func mediumContent(
        context: ActivityViewContext<KXSFLiveActivityAttributes>
    ) -> some View {
            HStack(spacing: 14) {
                LiveArtwork(revision: context.state.artworkRevision, size: 60)
                    .fixedSize()

                VStack(alignment: .leading, spacing: 3) {
                    Text("NOW PLAYING")
                        .font(.caption2.weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(KXSFColors.mediaOrange)
                    Text(context.state.showTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    activityMetadata(context: context)
                }

                Spacer(minLength: 0)
                playbackButton(context: context, size: 46)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func activityMetadata(
        context: ActivityViewContext<KXSFLiveActivityAttributes>
    ) -> some View {
        HStack(spacing: 5) {
            if let hostName = context.state.hostName {
                Text("with \(hostName)")
            }
            if context.state.hostName != nil, context.state.timeRange != nil {
                Text("•")
            }
            if let timeRange = context.state.timeRange {
                Text(timeRange)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.70))
        .lineLimit(1)
    }

    private func playbackButton(
        context: ActivityViewContext<KXSFLiveActivityAttributes>,
        size: CGFloat
    ) -> some View {
        Button(intent: ToggleKXSFPlaybackIntent()) {
            Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.40, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(KXSFColors.signalRed, in: Circle())
                .overlay { Circle().stroke(.white.opacity(0.16), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(context.state.isPlaying ? "Pause KXSF live stream" : "Play KXSF live stream")
    }
}

/// Chooses between the existing medium Lock Screen layout and the compact `.small` layout.
/// `.small` is what CarPlay Dashboard (and Watch Smart Stack) request; iPhone Lock Screen
/// keeps rendering the medium layout unchanged.
private struct KXSFLiveActivityFamilyContent<Medium: View>: View {
    @Environment(\.activityFamily) private var activityFamily

    let context: ActivityViewContext<KXSFLiveActivityAttributes>
    @ViewBuilder let medium: () -> Medium

    var body: some View {
        switch activityFamily {
        case .small:
            KXSFSmallActivityView(state: context.state)
        default:
            medium()
        }
    }
}

/// Glanceable, non-interactive `.small` layout (CarPlay Dashboard, Watch Smart Stack).
/// Exactly three things: show art (the cached current-show art, or the official KXSF logo
/// when none is cached for this revision), the show title, and the host when one is
/// published. No station heading, status text, time, glyph or button.
private struct KXSFSmallActivityView: View {
    let state: KXSFLiveActivityAttributes.ContentState

    private static let artworkSide: CGFloat = 44

    var body: some View {
        HStack(spacing: 10) {
            LiveArtwork(
                revision: state.artworkRevision,
                size: Self.artworkSide,
                downsamplesToTile: true
            )
            .fixedSize()

            VStack(alignment: .leading, spacing: 2) {
                Text(state.showTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
                if let hostName = state.hostName {
                    Text(hostName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private var spokenLabel: Text {
        if let hostName = state.hostName {
            Text("\(state.showTitle), with \(hostName)")
        } else {
            Text(state.showTitle)
        }
    }
}

#if DEBUG
private enum KXSFActivityPreviewData {
    static let attributes = KXSFLiveActivityAttributes(stationName: "KXSF 102.5 FM")
    // Mock states mirror what KXSFLiveActivityManager publishes; artworkRevision nil
    // exercises the station-logo fallback (no fabricated artwork).
    static let playing = KXSFLiveActivityAttributes.ContentState(
        showTitle: "Morning Drive", hostName: "Sam Host", timeRange: "6–10 AM",
        artworkRevision: nil, isPlaying: true)
    static let paused = KXSFLiveActivityAttributes.ContentState(
        showTitle: "Morning Drive", hostName: nil, timeRange: nil,
        artworkRevision: nil, isPlaying: false)
    static let long = KXSFLiveActivityAttributes.ContentState(
        showTitle: "The Extraordinarily Long Weekend Retrospective Show With Many Guests",
        hostName: "A Very Long Host Name Indeed", timeRange: "10:30 PM – 1:30 AM",
        artworkRevision: nil, isPlaying: true)
    static let stationFallback = KXSFLiveActivityAttributes.ContentState(
        showTitle: "Live on KXSF", hostName: nil, timeRange: nil,
        artworkRevision: nil, isPlaying: true)
}

// Small family at the CarPlay Dashboard sizes Pixel validates (170×78, 240×78).
// artworkRevision is nil in every state, so this shows the official-logo fallback only.
// The repo has no real show-art fixture, so no "known art" preview is fabricated; a cached
// revision would come from the real app-group cache at runtime.
#Preview("Small family", traits: .fixedLayout(width: 500, height: 360)) {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(
            [
                KXSFActivityPreviewData.playing,
                KXSFActivityPreviewData.paused,
                KXSFActivityPreviewData.long,
                KXSFActivityPreviewData.stationFallback,
            ],
            id: \.self
        ) { state in
            HStack(spacing: 8) {
                KXSFSmallActivityView(state: state)
                    .frame(width: 170, height: 78)
                    .background(.black)
                KXSFSmallActivityView(state: state)
                    .frame(width: 240, height: 78)
                    .background(.black)
            }
        }
    }
}

#Preview(
    "Medium / Dynamic Island",
    as: .content,
    using: KXSFActivityPreviewData.attributes
) {
    KXSFNowPlayingLiveActivity()
} contentStates: {
    KXSFActivityPreviewData.playing
    KXSFActivityPreviewData.long
    KXSFActivityPreviewData.stationFallback
}
#endif
