import Foundation

/// Bounded, main-actor-owned loader for upcoming-show artwork on CarPlay.
///
/// Deliberately separate from the single-entry current-show artwork cache
/// (`ArtworkDownloadCoordinator` / `KXSFArtworkRepository`), which must only ever hold the
/// on-air show. Images here live in memory only, keyed by URL.
///
/// - `update(wanted:)` declares what the visible list needs. In-flight work for URLs no
///   longer wanted is cancelled; at most `maxConcurrent` downloads run; at most
///   `maxCachedImages` images are kept.
/// - A URL that failed is not retried until `reset()`, so a bad image can't cause a retry loop.
/// - Completions never trigger a re-render: `onImageLoaded` fires once per successful URL and
///   the owner patches the existing list items.
/// - Nothing is requested for URLs that fail `CarPlayArtworkPolicy`.
@MainActor
public final class CarPlayShowArtworkLoader<Image: Sendable> {
    private let fetch: @Sendable (URL) async throws -> Image?
    private let onImageLoaded: @MainActor (URL, Image) -> Void
    private let maxConcurrent: Int
    private let maxCachedImages: Int

    private var cache: [URL: Image] = [:]
    private var cacheOrder: [URL] = []
    private var failed = Set<URL>()
    private var inFlight: [URL: (token: Int, task: Task<Void, Never>)] = [:]
    private var wanted: [URL] = []
    private var nextToken = 0

    public init(
        maxConcurrent: Int = 2,
        maxCachedImages: Int = 32,
        fetch: @escaping @Sendable (URL) async throws -> Image?,
        onImageLoaded: @escaping @MainActor (URL, Image) -> Void
    ) {
        self.maxConcurrent = max(1, maxConcurrent)
        self.maxCachedImages = max(1, maxCachedImages)
        self.fetch = fetch
        self.onImageLoaded = onImageLoaded
    }

    public var inFlightCount: Int { inFlight.count }

    /// Image already in memory for `url`, if any. Never starts work.
    public func image(for url: URL?) -> Image? {
        guard let url else { return nil }
        return cache[url]
    }

    /// Declares the URLs the visible list needs, in priority order. Returns immediately.
    public func update(wanted urls: [URL]) {
        var seen = Set<URL>()
        wanted = urls.compactMap { CarPlayArtworkPolicy.verified($0) }.filter { seen.insert($0).inserted }
        let wantedSet = Set(wanted)
        for (url, entry) in inFlight where !wantedSet.contains(url) {
            entry.task.cancel()
            inFlight[url] = nil
        }
        pump()
    }

    /// Cancels everything and drops all images (CarPlay disconnected).
    public func reset() {
        for entry in inFlight.values { entry.task.cancel() }
        inFlight = [:]
        wanted = []
        cache = [:]
        cacheOrder = []
        failed = []
    }

    /// Await in-flight downloads (tests / shutdown).
    public func waitForIdle() async {
        while let entry = inFlight.values.first {
            await entry.task.value
            if let current = inFlight.values.first, current.token == entry.token { break }
        }
    }

    private func pump() {
        for url in wanted {
            guard inFlight.count < maxConcurrent else { return }
            guard cache[url] == nil, !failed.contains(url), inFlight[url] == nil else { continue }
            nextToken += 1
            let token = nextToken
            let task = Task { [weak self, fetch] in
                let image: Image?
                do { image = try await fetch(url) } catch { image = nil }
                self?.finish(url: url, token: token, image: image)
            }
            inFlight[url] = (token, task)
        }
    }

    private func finish(url: URL, token: Int, image: Image?) {
        // Only the current request for this URL may act; anything cancelled, replaced or
        // reset is ignored without touching newer state.
        guard inFlight[url]?.token == token else { return }
        inFlight[url] = nil
        defer { pump() }
        guard !Task.isCancelled, wanted.contains(url) else { return }
        guard let image else {
            failed.insert(url)
            return
        }
        store(image, for: url)
        onImageLoaded(url, image)
    }

    private func store(_ image: Image, for url: URL) {
        if cache[url] == nil { cacheOrder.append(url) }
        cache[url] = image
        // Evict oldest entries that the visible list no longer wants.
        var index = 0
        while cacheOrder.count > maxCachedImages, index < cacheOrder.count {
            let candidate = cacheOrder[index]
            if wanted.contains(candidate) {
                index += 1
            } else {
                cacheOrder.remove(at: index)
                cache[candidate] = nil
            }
        }
    }
}
