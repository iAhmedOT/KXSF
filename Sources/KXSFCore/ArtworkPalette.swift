import Combine
import Foundation

/// A display-ready colour (components 0...1) taken from real artwork pixels.
public struct ArtworkRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    var maxComponent: Double { max(red, green, blue) }
    var minComponent: Double { min(red, green, blue) }
    var saturation: Double { maxComponent > 0 ? (maxComponent - minComponent) / maxComponent : 0 }

    func distance(to other: ArtworkRGB) -> Double {
        let dr = red - other.red, dg = green - other.green, db = blue - other.blue
        return (dr * dr + dg * dg + db * db).squareRoot()
    }
}

/// Pure, deterministic palette extraction from a small RGBA8 bitmap (4 bytes per pixel,
/// row-major, alpha last). Callers downsample first; this is O(pixels) and runs off-main.
///
/// Returns at most `maxColors` distinct colours, most prominent first, dimmed into a range that
/// keeps white text readable on top. Transparent and near-black pixels are ignored, so an
/// all-black or empty image yields `[]` (the caller shows its honest dark fallback).
///
/// Design:
/// 1. Coloured pixels (HSV saturation >= `chromaticSaturation`) are histogrammed on a circular
///    24-bin hue wheel (15 degrees per bin). A pixel only counts if a neighbouring pixel has the
///    same hue (+-1 bin), so isolated noise never forms a colour but small real regions do.
/// 2. Hue groups are formed circularly: repeatedly take the strongest unclaimed bin as a peak,
///    claim it plus its two neighbours (wrapping 345 -> 0 degrees, so reds are never split), and
///    average the real pixels inside. No hue or saturation is invented.
/// 3. A group needs at least `minChromaticShare` of visible pixels (and `minChromaticPixels`).
///    Groups rank by saturation-weighted mass, so a small vivid accent can outrank a large dull one.
/// 4. Selection is hue-aware: two coloured picks must differ by `minHueSeparation` degrees, so
///    shades of one hue at different brightness cannot crowd out other hues. Neutrals (greys) only
///    fill leftover slots, so monochrome art keeps its neutral palette.
public enum ArtworkPalette {
    public static let maxColors = 3
    /// Brightest component allowed after adjustment; keeps white text legible.
    static let maxBrightness = 0.62
    static let minBrightness = 0.28
    static let minDistinctDistance = 0.28

    /// Pixels at or above this HSV saturation count as genuinely coloured.
    static let chromaticSaturation = 0.25
    /// A hue group must cover this share of visible pixels to be considered (ignores noise).
    static let minChromaticShare = 0.008
    /// ...and at least this many pixels, so it is always a real multi-pixel region.
    static let minChromaticPixels = 3.0
    static let hueBinCount = 24
    /// Minimum hue difference (degrees) between two coloured picks.
    static let minHueSeparation = 25.0

    private struct Bucket {
        var count = 0.0, score = 0.0, r = 0.0, g = 0.0, b = 0.0
        var colour: ArtworkRGB { ArtworkRGB(red: r / count, green: g / count, blue: b / count) }
        mutating func add(r: Double, g: Double, b: Double, score: Double) {
            count += 1; self.score += score; self.r += r; self.g += g; self.b += b
        }
        mutating func merge(_ o: Bucket) {
            count += o.count; score += o.score; r += o.r; g += o.g; b += o.b
        }
    }

    private struct Candidate {
        let raw: ArtworkRGB
        let chromatic: Bool
    }

    public static func extract(rgba: [UInt8], width: Int, height: Int, maxColors: Int = ArtworkPalette.maxColors) -> [ArtworkRGB] {
        guard width > 0, height > 0, maxColors > 0, rgba.count >= width * height * 4 else { return [] }
        let total = width * height

        // Pass 1: classify. hue[p] is the coloured pixel's hue bin, or -1 (neutral / not visible).
        var hue = [Int](repeating: -1, count: total)
        var visible = [Bool](repeating: false, count: total)
        var counted = 0.0
        for p in 0..<total {
            let i = p * 4
            guard rgba[i + 3] >= 128 else { continue }
            let c = ArtworkRGB(red: Double(rgba[i]) / 255, green: Double(rgba[i + 1]) / 255, blue: Double(rgba[i + 2]) / 255)
            guard c.maxComponent >= 0.12 else { continue } // near-black carries no colour
            visible[p] = true
            counted += 1
            if c.saturation >= chromaticSaturation, c.maxComponent >= 0.2 { hue[p] = hueBin(c) }
        }
        guard counted > 0 else { return [] }

        // Pass 2: accumulate. Coloured pixels need a same-hue neighbour (coherence); coloured
        // pixels without one are dropped as noise. The rest are neutrals in 4-bit RGB buckets.
        var wheel = [Bucket](repeating: Bucket(), count: hueBinCount)
        var neutral = [Int: Bucket]()
        for p in 0..<total where visible[p] {
            let i = p * 4
            let r = Double(rgba[i]) / 255, g = Double(rgba[i + 1]) / 255, b = Double(rgba[i + 2]) / 255
            if hue[p] >= 0 {
                guard hasCoherentNeighbour(p, hue: hue, width: width, height: height) else { continue }
                let sat = ArtworkRGB(red: r, green: g, blue: b).saturation
                wheel[hue[p]].add(r: r, g: g, b: b, score: sat)
            } else {
                let key = Int(rgba[i] >> 4) << 8 | Int(rgba[i + 1] >> 4) << 4 | Int(rgba[i + 2] >> 4)
                neutral[key, default: Bucket()].add(r: r, g: g, b: b, score: 0)
            }
        }

        // Circular grouping: the strongest unclaimed single bin is a peak; it claims itself and
        // its two circular neighbours (so 345..360 and 0..15 degrees join, but peaks two bins
        // apart, e.g. turquoise and blue, stay separate). Strict > keeps ties deterministic.
        var claimed = [Bool](repeating: false, count: hueBinCount)
        var groups: [Bucket] = []
        while true {
            var best = -1, bestScore = 0.0
            for i in 0..<hueBinCount where !claimed[i] && wheel[i].score > bestScore {
                best = i; bestScore = wheel[i].score
            }
            guard best >= 0 else { break }
            var merged = Bucket()
            for d in -1...1 {
                let j = (best + d + hueBinCount) % hueBinCount
                if !claimed[j] { claimed[j] = true; merged.merge(wheel[j]) }
            }
            groups.append(merged) // appended in descending-score-at-claim order
        }

        let minPixels = max(minChromaticPixels, counted * minChromaticShare)
        let chromatic = groups.enumerated().filter { $0.element.count >= minPixels }
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .map { Candidate(raw: $0.element.colour, chromatic: true) }
        // Neutrals only fill remaining slots, so genuinely grey art keeps its neutral palette
        // and colourful art is never diluted by a large grey background.
        let neutrals = neutral.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .map { Candidate(raw: $0.value.colour, chromatic: false) }

        var picked: [Candidate] = []
        for candidate in chromatic + neutrals {
            guard picked.count < maxColors else { break }
            if picked.allSatisfy({ isDistinct(candidate, from: $0) }) { picked.append(candidate) }
        }
        return picked.map { adjusted($0.raw) }
    }

    private static func isDistinct(_ a: Candidate, from b: Candidate) -> Bool {
        switch (a.chromatic, b.chromatic) {
        case (true, true):
            // Hue-aware: brightness differences of the same hue never count as distinct.
            return hueDistance(hueDegrees(a.raw), hueDegrees(b.raw)) >= minHueSeparation
        case (false, false):
            return a.raw.distance(to: b.raw) >= minDistinctDistance
        default:
            // Compare after brightness normalisation, as the output will be displayed.
            return adjusted(a.raw).distance(to: adjusted(b.raw)) >= minDistinctDistance
        }
    }

    private static func hasCoherentNeighbour(_ p: Int, hue: [Int], width: Int, height: Int) -> Bool {
        let x = p % width, y = p / width
        for dy in -1...1 {
            for dx in -1...1 where dx != 0 || dy != 0 {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                let other = hue[ny * width + nx]
                guard other >= 0 else { continue }
                let d = abs(other - hue[p])
                if min(d, hueBinCount - d) <= 1 { return true }
            }
        }
        return false
    }

    /// Hue in degrees [0, 360); 0 for greys.
    static func hueDegrees(_ c: ArtworkRGB) -> Double {
        let delta = c.maxComponent - c.minComponent
        guard delta > 0 else { return 0 }
        var h: Double
        if c.maxComponent == c.red { h = (c.green - c.blue) / delta }
        else if c.maxComponent == c.green { h = 2 + (c.blue - c.red) / delta }
        else { h = 4 + (c.red - c.green) / delta }
        h = (h * 60).truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        return h
    }

    /// Shortest angular distance on the hue wheel, 0...180.
    static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    static func hueBin(_ c: ArtworkRGB) -> Int {
        min(hueBinCount - 1, Int(hueDegrees(c) / 360 * Double(hueBinCount)))
    }

    /// Scales brightness into [minBrightness, maxBrightness] without changing hue/saturation.
    static func adjusted(_ c: ArtworkRGB) -> ArtworkRGB {
        let peak = c.maxComponent
        guard peak > 0 else { return c }
        let target = min(maxBrightness, max(minBrightness, peak))
        let k = target / peak
        return ArtworkRGB(red: min(1, c.red * k), green: min(1, c.green * k), blue: min(1, c.blue * k))
    }
}

/// Owns the palette for ONE artwork URL at a time on the main actor.
///
/// - Sampling runs only when the URL changes (not per animation frame).
/// - A URL change immediately clears the palette (no stale colours from the previous show) and
///   cancels the old work; a late result for an outdated URL is discarded via a generation token.
/// - Failure or no artwork leaves `colors` empty (honest fallback). A failed URL is retried on
///   the next `setArtwork` call for it (appear/refresh), never in a loop.
/// - Only HTTPS URLs accepted by `CarPlayArtworkPolicy` are fetched.
@MainActor
public final class ArtworkPaletteModel: ObservableObject {
    @Published public private(set) var colors: [ArtworkRGB] = []

    private let fetch: @Sendable (URL) async -> [ArtworkRGB]
    private var requestedURL: URL?
    private var generation = 0
    private var task: Task<Void, Never>?

    public init(fetch: @escaping @Sendable (URL) async -> [ArtworkRGB]) {
        self.fetch = fetch
    }

    public func setArtwork(_ url: URL?) {
        let verified = CarPlayArtworkPolicy.verified(url)
        guard verified != requestedURL else { return }
        task?.cancel()
        task = nil
        generation += 1
        requestedURL = verified
        if !colors.isEmpty { colors = [] }
        guard let verified else { return }
        let token = generation
        task = Task { [weak self, fetch] in
            let result = await fetch(verified)
            guard let self, !Task.isCancelled, token == self.generation else { return }
            self.task = nil
            if result.isEmpty {
                self.requestedURL = nil // allow a later retry of this URL
            } else {
                self.colors = result
            }
        }
    }

    /// Test/shutdown hook: waits for the in-flight request, if any.
    public func waitForIdle() async {
        await task?.value
    }
}
