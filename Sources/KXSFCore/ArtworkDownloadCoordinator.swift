import Foundation

/// Downloads the current show's artwork into the shared single-entry cache without letting a
/// stale download clobber it.
///
/// The cache holds one revision (the artwork URL string) at a time, so storing bytes for a show
/// that is no longer current would replace the current show's art with a mismatched image
/// (widgets, Live Activity and Now Playing all read it). Therefore, immediately before
/// `store`, this verifies on the main actor that the work was not cancelled, is still the
/// newest request, and that the current schedule's artwork URL is still the one downloaded.
/// There is no suspension point between that check and the synchronous `store`, so the
/// current show cannot change in between.
@MainActor
public final class ArtworkDownloadCoordinator {
    public enum PrepareResult: Equatable, Sendable {
        /// No artwork URL: any in-flight download was cancelled.
        case noArtwork
        /// Bytes for this URL's revision are already cached.
        case cached
        /// A download for this URL is already in flight or was just attempted.
        case alreadyRequested
        /// A new download was started (any previous one was cancelled).
        case started
    }

    private let currentArtworkURL: @MainActor () -> URL?
    private let isCached: @MainActor (String) -> Bool
    private let fetch: @Sendable (URL) async throws -> Data
    /// Runs off the main actor between fetch and the main-actor verification (decode, crop,
    /// JPEG encode). It must be pure: it never touches the cache, so a stale or cancelled run
    /// can only produce bytes that are then discarded by the checks in `finish`.
    private let transform: @Sendable (Data) async throws -> Data
    private let store: @MainActor (Data, String) throws -> Void
    private let didStore: @MainActor (String) async -> Void

    private var task: Task<Void, Never>?
    private var requestedURL: URL?
    /// Identifies the newest request so an older task can never clear or act for a newer one.
    private var generation = 0

    public init(
        currentArtworkURL: @escaping @MainActor () -> URL?,
        isCached: @escaping @MainActor (String) -> Bool,
        fetch: @escaping @Sendable (URL) async throws -> Data,
        transform: @escaping @Sendable (Data) async throws -> Data = { $0 },
        store: @escaping @MainActor (Data, String) throws -> Void,
        didStore: @escaping @MainActor (String) async -> Void
    ) {
        self.currentArtworkURL = currentArtworkURL
        self.isCached = isCached
        self.fetch = fetch
        self.transform = transform
        self.store = store
        self.didStore = didStore
    }

    /// Await the in-flight download, if any (used by tests and shutdown paths).
    public func waitForIdle() async {
        await task?.value
    }

    @discardableResult
    public func prepare(for url: URL?) -> PrepareResult {
        guard let url else {
            cancelInFlight()
            requestedURL = nil
            return .noArtwork
        }
        let revision = url.absoluteString
        if isCached(revision) {
            // The cache already serves this show, so anything still downloading is stale.
            cancelInFlight()
            requestedURL = url
            return .cached
        }
        if requestedURL == url { return .alreadyRequested }

        cancelInFlight()
        requestedURL = url
        generation += 1
        let token = generation
        task = Task { [weak self, fetch, transform] in
            let data: Data?
            do { data = try await transform(try await fetch(url)) } catch { data = nil }
            await self?.finish(url: url, revision: revision, token: token, data: data)
        }
        return .started
    }

    private func cancelInFlight() {
        task?.cancel()
        task = nil
        generation += 1
    }

    private func finish(url: URL, revision: String, token: Int, data: Data?) async {
        // Newer work owns the state now; touch nothing (no nil-ing its task or requested URL).
        guard token == generation else { return }
        defer { if token == generation { task = nil } }

        guard
            let data, !data.isEmpty,
            !Task.isCancelled,
            currentArtworkURL() == url
        else {
            // Failed or no longer relevant: allow a later retry for this URL.
            if requestedURL == url { requestedURL = nil }
            return
        }
        // Verified above with no suspension before the synchronous store.
        do { try store(data, revision) } catch {
            if requestedURL == url { requestedURL = nil }
            return
        }
        await didStore(revision)
    }
}
