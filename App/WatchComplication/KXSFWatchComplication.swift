import AppIntents
import KXSFCore
import SwiftUI
import WidgetKit

// A watch-FACE complication, driven by a WidgetKit timeline.
//
// It is not the iPhone Live Activity (iOS may mirror that to the Smart Stack separately)
// and it has no connection to the iPhone or to playback. It shows what the official kxsf.fm
// schedule lists, or says it cannot tell. Tapping opens the KXSF watch app, where the one
// play button lives. The system decides when timelines actually reload.

@main
struct KXSFWatchComplicationBundle: WidgetBundle {
    var body: some Widget {
        KXSFShowComplication()
    }
}

/// No options. WidgetKit's async provider API is only offered with an intent, so this is an
/// empty one; it exposes nothing to configure.
struct KXSFComplicationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "KXSF Show"
    static let description = IntentDescription("The show KXSF's schedule lists.")
}

struct KXSFShowComplication: Widget {
    static let kind = "KXSFShowComplication"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: KXSFComplicationIntent.self, provider: KXSFComplicationProvider()) { entry in
            KXSFComplicationView(entry: entry)
        }
        .configurationDisplayName("KXSF Show")
        .description("The show KXSF's schedule lists. Updated on the system's schedule. Tap to open KXSF and listen.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

// MARK: - Timeline

struct KXSFComplicationEntry: TimelineEntry {
    let date: Date
    let content: WatchComplicationEntry.Content
}

struct KXSFComplicationProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> KXSFComplicationEntry {
        KXSFComplicationEntry(date: Date(), content: .placeholder)
    }

    func snapshot(for configuration: KXSFComplicationIntent, in context: Context) async -> KXSFComplicationEntry {
        // No network in a snapshot: a gallery preview shows labeled sample copy, anything
        // else shows the neutral placeholder.
        let content: WatchComplicationEntry.Content = context.isPreview
            ? .onAir(name: "Sample Show", timeRange: "10:00 am - 12:00 pm")
            : .placeholder
        return KXSFComplicationEntry(date: Date(), content: content)
    }

    func timeline(for configuration: KXSFComplicationIntent, in context: Context) async -> Timeline<KXSFComplicationEntry> {
        let now = Date()
        let plan: WatchComplicationPlan
        do {
            let html = try await Self.fetchSchedule()
            plan = WatchComplicationTimeline.plan(inScheduleHTML: html, at: now)
        } catch {
            plan = WatchComplicationTimeline.failurePlan(at: now)
        }
        return Timeline(
            entries: plan.entries.map { KXSFComplicationEntry(date: $0.date, content: $0.content) },
            // A request. The system budgets reloads and may run it later.
            policy: .after(plan.refreshAfter)
        )
    }

    /// watchOS asks for recommendations so the complication can be offered without configuration.
    /// There are no options, so a single recommendation with the empty intent covers it.
    func recommendations() -> [AppIntentRecommendation<KXSFComplicationIntent>] {
        [AppIntentRecommendation(intent: KXSFComplicationIntent(), description: "KXSF Show")]
    }

    private static func fetchSchedule() async throws -> String {
        var request = URLRequest(url: WatchCurrentShowResolver.scheduleURL)
        request.setValue("KXSF/2.2 (watchOS complication)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Views

/// Same values as KXSFColors in App/Shared/KXSFDesignSystem.swift (not compiled into this target).
private enum StationBrand {
    static let signalYellow = Color(red: 0.95, green: 0.77, blue: 0.10)
    static let symbol = "dot.radiowaves.left.and.right"
}

struct KXSFComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: KXSFComplicationEntry

    var body: some View {
        let presentation = WatchComplicationPresentation(content: entry.content)
        switch family {
        case .accessoryCircular:
            circular(presentation)
        case .accessoryInline:
            inline(presentation)
        default:
            rectangular(presentation)
        }
    }

    private func rectangular(_ p: WatchComplicationPresentation) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(p.eyebrow)
                .font(.system(size: 11, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(StationBrand.signalYellow)
                .widgetAccentable()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(p.title)
                .font(.headline.weight(.bold))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            Text(p.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func circular(_ p: WatchComplicationPresentation) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: StationBrand.symbol)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(StationBrand.signalYellow)
                    .widgetAccentable()
                Text(p.circularLabel)
                    .font(.system(size: 12, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func inline(_ p: WatchComplicationPresentation) -> some View {
        Label(p.inlineText, systemImage: StationBrand.symbol)
            .lineLimit(1)
            .accessibilityLabel(p.accessibilityLabel)
    }
}

// MARK: - Preview fixtures (Xcode canvas only; not compiled into Release)

#if DEBUG
enum KXSFComplicationPreviewFixtures {
    private static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static let entries: [KXSFComplicationEntry] = [
        .init(date: base, content: .onAir(name: "Midday Waves", timeRange: "10:00 am - 12:00 pm")),
        .init(date: base.addingTimeInterval(60), content: .onAir(
            name: "The Extraordinarily Long Overnight Community Radio Show",
            timeRange: "12:00 am - 3:00 am"
        )),
        .init(date: base.addingTimeInterval(120), content: .notListed),
        .init(date: base.addingTimeInterval(180), content: .unavailable),
        .init(date: base.addingTimeInterval(240), content: .placeholder),
    ]
}

// The timeline builder takes one entry per expression, so each fixture is listed explicitly.
#Preview("Rectangular", as: .accessoryRectangular) {
    KXSFShowComplication()
} timeline: {
    KXSFComplicationPreviewFixtures.entries[0]
    KXSFComplicationPreviewFixtures.entries[1]
    KXSFComplicationPreviewFixtures.entries[2]
    KXSFComplicationPreviewFixtures.entries[3]
    KXSFComplicationPreviewFixtures.entries[4]
}

#Preview("Circular", as: .accessoryCircular) {
    KXSFShowComplication()
} timeline: {
    KXSFComplicationPreviewFixtures.entries[0]
    KXSFComplicationPreviewFixtures.entries[1]
    KXSFComplicationPreviewFixtures.entries[2]
    KXSFComplicationPreviewFixtures.entries[3]
    KXSFComplicationPreviewFixtures.entries[4]
}

#Preview("Inline", as: .accessoryInline) {
    KXSFShowComplication()
} timeline: {
    KXSFComplicationPreviewFixtures.entries[0]
    KXSFComplicationPreviewFixtures.entries[1]
    KXSFComplicationPreviewFixtures.entries[2]
    KXSFComplicationPreviewFixtures.entries[3]
    KXSFComplicationPreviewFixtures.entries[4]
}
#endif
