import Foundation

/// Coalesces CarPlay list renders and skips ones that would change nothing.
///
/// The publishers that drive the list (player state, schedule, loading, failure) often emit in
/// bursts within one main-actor turn. `requestRender()` schedules at most one deferred render
/// (on the next main-actor turn, so `@Published` willSet values have landed) that always builds
/// the layout from the *latest* state. A layout equal to the one last applied is not applied
/// again: `CarPlayListenLayout` includes row text, artwork URLs, enabled/action semantics and the
/// accessibility label, so any visible or behavioral change still applies. Finished artwork
/// downloads patch existing items directly and never need a re-render.
@MainActor
public final class CarPlayRenderScheduler {
    private let makeLayout: @MainActor () -> CarPlayListenLayout
    private let apply: @MainActor (CarPlayListenLayout) -> Void
    private var lastApplied: CarPlayListenLayout?
    private var isPending = false
    private var isStopped = false

    public init(
        makeLayout: @escaping @MainActor () -> CarPlayListenLayout,
        apply: @escaping @MainActor (CarPlayListenLayout) -> Void
    ) {
        self.makeLayout = makeLayout
        self.apply = apply
    }

    /// Schedules one render for the next main-actor turn (no-op while one is pending).
    public func requestRender() {
        guard !isStopped, !isPending else { return }
        isPending = true
        Task { @MainActor [weak self] in
            guard let self, self.isPending else { return }
            self.isPending = false
            self.renderIfChanged()
        }
    }

    /// Renders immediately (used for the first render) and supersedes any pending request.
    public func renderNow() {
        guard !isStopped else { return }
        isPending = false
        renderIfChanged()
    }

    /// Ends the session: pending and future requests do nothing.
    public func stop() {
        isStopped = true
        isPending = false
        lastApplied = nil
    }

    private func renderIfChanged() {
        let layout = makeLayout()
        guard layout != lastApplied else { return }
        lastApplied = layout
        apply(layout)
    }
}
