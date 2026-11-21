import Foundation

/// Result of one show-detail host lookup.
public enum KXSFHostLookupOutcome: Equatable, Sendable {
    /// Page fetched and parsed; this host was found.
    case host(String)
    /// Page fetched successfully (HTTP 200) and parsed, and it genuinely names no host.
    case noHost
    /// Network, HTTP-status or cancellation failure: nothing is known about the page.
    case failed
}

/// Remembers resolved hosts, and briefly remembers pages that were *confirmed* to have no host
/// so every schedule refresh does not re-download them.
///
/// Only `.noHost` is ever negative-cached, and only for `missingHostTTL`, after which the page
/// is looked up again so a station page that later gains a host recovers. `.failed` is never
/// cached, so transient errors retry on the next refresh. Found hosts are kept (the existing
/// behavior); entries for shows no longer in the schedule can be pruned.
public struct KXSFShowHostLookupCache: Sendable {
    public static let defaultMissingHostTTL: TimeInterval = 60 * 60

    public private(set) var hosts: [URL: String] = [:]
    private var missingSince: [URL: Date] = [:]
    private let missingHostTTL: TimeInterval

    public init(missingHostTTL: TimeInterval = KXSFShowHostLookupCache.defaultMissingHostTTL) {
        self.missingHostTTL = missingHostTTL
    }

    public func needsLookup(_ url: URL, now: Date) -> Bool {
        if hosts[url] != nil { return false }
        guard let since = missingSince[url] else { return true }
        return now.timeIntervalSince(since) >= missingHostTTL || now < since
    }

    public mutating func record(_ outcome: KXSFHostLookupOutcome, for url: URL, now: Date) {
        switch outcome {
        case let .host(name):
            hosts[url] = name
            missingSince[url] = nil
        case .noHost:
            guard hosts[url] == nil else { return }
            missingSince[url] = now
        case .failed:
            break
        }
    }

    /// Bounds the negative entries to shows still in the schedule. Found hosts are left alone
    /// (unchanged from the previous behavior).
    public mutating func prune(keeping urls: Set<URL>) {
        missingSince = missingSince.filter { urls.contains($0.key) }
    }
}
