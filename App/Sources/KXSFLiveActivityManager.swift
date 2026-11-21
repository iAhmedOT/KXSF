import ActivityKit
import KXSFCore
import OSLog

actor KXSFLiveActivityManager {
    static let shared = KXSFLiveActivityManager()

    private struct DesiredState: Equatable, Sendable {
        let content: KXSFLiveActivityAttributes.ContentState
        let isPlaying: Bool
    }

    private let logger = Logger(subsystem: "com.KXSF.fm", category: "LiveActivity")
    private var desiredState: DesiredState?
    private var worker: Task<Void, Never>?
    /// Snapshots reach this actor through unstructured tasks and can arrive out of creation
    /// order; only newer ones are applied, so a late stale snapshot cannot clear newer artwork
    /// or end a newer playing activity.
    private var gate = LiveActivitySnapshotGate()

    func synchronize(_ snapshot: LiveActivitySnapshot) {
        guard gate.accept(snapshot) else {
            logger.debug("Dropped stale Live Activity snapshot \(snapshot.sequence, privacy: .public)")
            return
        }
        desiredState = DesiredState(
            content: KXSFLiveActivityAttributes.ContentState(
                showTitle: snapshot.showTitle,
                hostName: snapshot.hostName,
                timeRange: snapshot.timeRange,
                artworkRevision: snapshot.artworkRevision,
                isPlaying: snapshot.isPlaying
            ),
            isPlaying: snapshot.isPlaying
        )

        guard worker == nil else { return }
        worker = Task { await drainDesiredStates() }
    }

    private func drainDesiredStates() async {
        while let state = desiredState {
            desiredState = nil
            await apply(state)
        }
        worker = nil
    }

    private func apply(_ desired: DesiredState) async {
        let content = ActivityContent(state: desired.content, staleDate: nil)
        let activities = Activity<KXSFLiveActivityAttributes>.activities

        if desired.isPlaying {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                logger.info("Live Activities are disabled")
                return
            }

            if let activity = activities.first {
                // Compare with the activity's live content and state right now (no remembered
                // "last applied" value), so a dismissed/ended/replaced activity always updates.
                let current = activity.content
                let isCurrent = activity.activityState == .active && current.staleDate == nil
                if LiveActivityUpdatePolicy.decision(
                    current: current.state, isActive: isCurrent, desired: desired.content
                ) == .update {
                    await activity.update(content)
                }
                for duplicate in activities.dropFirst() {
                    await duplicate.end(content, dismissalPolicy: .immediate)
                }
            } else {
                do {
                    _ = try Activity.request(
                        attributes: KXSFLiveActivityAttributes(stationName: "KXSF 102.5 FM"),
                        content: content,
                        pushType: nil
                    )
                } catch {
                    logger.error("Unable to start Live Activity: \(error.localizedDescription, privacy: .public)")
                }
            }
        } else {
            for activity in activities {
                await activity.end(content, dismissalPolicy: .immediate)
            }
        }
    }
}
