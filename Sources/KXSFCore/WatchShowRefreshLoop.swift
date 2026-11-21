import Foundation

/// The Watch app's periodic current-show refresh.
///
/// It refreshes once immediately (the scene state may not be known yet at launch), then once
/// per tick, but only while the scene is active. While the scene is inactive or in the
/// background (for example audio keeps the process alive after the wrist is lowered) the
/// schedule would only update an invisible card, so the network request is skipped. Returning
/// to the foreground triggers its own immediate refresh in the view, so the card is never
/// shown stale after waking. The loop stops when its task is cancelled or `sleep` throws.
public enum WatchShowRefreshLoop {
    @MainActor
    public static func run(
        isActive: @MainActor () -> Bool,
        refresh: @MainActor () async -> Void,
        sleep: @MainActor () async throws -> Void
    ) async {
        guard !Task.isCancelled else { return }
        await refresh()
        while !Task.isCancelled {
            do { try await sleep() } catch { return }
            guard !Task.isCancelled else { return }
            if isActive() { await refresh() }
        }
    }
}
