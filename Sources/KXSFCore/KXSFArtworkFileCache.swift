import Foundation

public struct KXSFArtworkFileCache: Sendable {
    private let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    public func store(_ data: Data, revision: String) throws {
        guard !data.isEmpty, !revision.isEmpty else { throw CacheError.invalidPayload }
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try data.write(to: artworkURL, options: .atomic)
        try Data(revision.utf8).write(to: revisionURL, options: .atomic)
    }

    public func data(matching revision: String?) -> Data? {
        guard
            let revision,
            let storedRevisionData = try? Data(contentsOf: revisionURL),
            String(decoding: storedRevisionData, as: UTF8.self) == revision
        else { return nil }
        return try? Data(contentsOf: artworkURL)
    }

    /// Cheap "is there usable cached art" check that avoids loading the whole image.
    ///
    /// It is deliberately NOT a proof the image decodes. What it does verify, by really
    /// opening the file each call: the revision file matches, and the artwork is a readable,
    /// non-empty regular file (a real read of its first bytes succeeds, so permission errors,
    /// directories and empty files all answer `false`, and the caller re-fetches).
    /// Unlike `data(matching:)`, an empty file is "not cached" (the old read returned empty
    /// `Data`, which callers treated as cached).
    ///
    /// With `requiringCompleteJPEG`, the first two bytes must be the JPEG start marker
    /// (FF D8) and the last two the end marker (FF D9), so a truncated or non-JPEG file is
    /// treated as missing and re-fetched. Damage in the middle of an otherwise framed file is
    /// not detectable without decoding and is not caught here.
    ///
    /// Nothing is remembered between calls, so a store, delete or replacement by another
    /// process (app, widget, extension) is seen immediately.
    public func hasData(matching revision: String?, requiringCompleteJPEG: Bool = false) -> Bool {
        guard
            let revision,
            let storedRevisionData = try? Data(contentsOf: revisionURL),
            String(decoding: storedRevisionData, as: UTF8.self) == revision,
            let handle = try? FileHandle(forReadingFrom: artworkURL)
        else { return false }
        defer { try? handle.close() }

        guard let head = try? handle.read(upToCount: 2), !head.isEmpty else { return false }
        guard requiringCompleteJPEG else { return true }

        guard head == Data([0xFF, 0xD8]),
              let end = try? handle.seekToEnd(), end >= 4,
              (try? handle.seek(toOffset: end - 2)) != nil,
              let tail = try? handle.read(upToCount: 2)
        else { return false }
        return tail == Data([0xFF, 0xD9])
    }

    private var artworkURL: URL {
        directoryURL.appendingPathComponent("current-show-artwork.data")
    }

    private var revisionURL: URL {
        directoryURL.appendingPathComponent("current-show-artwork.revision")
    }

    private enum CacheError: Error {
        case invalidPayload
    }
}
