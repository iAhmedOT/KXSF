import Foundation

/// Pure, deterministic motion and styling for the outer Duo artwork gradient: normalised
/// (0...1 of the view size) centres of four soft colour fields as a function of time, plus how
/// each field is toned from the artwork palette.
///
/// Each field drifts along a Lissajous-style path (9.5-16 s per sweep): quick enough to read as
/// flowing, smooth enough (no jumps, no pulsing) to keep text legible. Fields start in
/// different regions, so with a single-colour or grey palette they are told apart by luminance
/// and size, never by an invented hue.
public enum GradientMotion {
    public static let blobCount = 4

    private static let anchors: [(x: Double, y: Double, px: Double, py: Double, phase: Double)] = [
        (0.24, 0.34, 11.0, 14.0, 0.0),
        (0.80, 0.50, 14.0, 10.5, 1.9),
        (0.42, 0.84, 16.0, 12.5, 3.4),
        (0.78, 0.80, 9.5, 15.0, 4.8),
    ]

    /// Fundamental x-sweep period of each field in seconds (exposed for tests).
    public static func period(index: Int) -> Double { anchors[wrapped(index)].px }

    public static func center(index: Int, time: Double) -> (x: Double, y: Double) {
        let a = anchors[wrapped(index)]
        let tau = 2 * Double.pi
        let x = a.x + 0.18 * sin(tau * time / a.px + a.phase)
        let y = a.y + 0.12 * cos(tau * time / a.py + a.phase * 0.7)
                    + 0.03 * sin(tau * time / (a.px * 0.5) + a.phase)
        return (x, y)
    }

    /// Gentle size swell (about +-10 %) so the fields breathe as they flow.
    public static func swell(index: Int, time: Double) -> Double {
        let i = Double(wrapped(index))
        return 1 + 0.10 * sin(time * 2 * .pi / (10 + i * 1.5) + i)
    }

    /// How one field is drawn. `tone` scales the real palette colour's components (so hue and
    /// saturation are untouched and grey stays grey); `opacity` is the field's peak alpha.
    public struct Style: Equatable, Sendable {
        public let colorIndex: Int
        public let tone: Double
        public let opacity: Double
        /// Multiplier on the base field radius.
        public let radiusScale: Double
    }

    private static let tones = [1.0, 0.60, 0.82, 0.42]
    private static let opacities = [0.92, 0.80, 0.86, 0.72]
    private static let radii = [1.0, 0.86, 0.96, 0.78]

    /// Style of field `index` for a palette of `paletteCount` real colours (0 means nothing is
    /// drawn). Colours are assigned round-robin; fields that share a colour differ in tone.
    public static func style(index: Int, paletteCount: Int) -> Style? {
        guard paletteCount > 0 else { return nil }
        let i = wrapped(index)
        return Style(colorIndex: i % paletteCount, tone: tones[i], opacity: opacities[i], radiusScale: radii[i])
    }

    /// Feathered falloff of a field from its centre (0) to its edge (1), as (location, alpha
    /// multiplier). Strictly decreasing and ending at exactly 0, so there is no visible circle edge.
    public static let falloff: [(location: Double, alpha: Double)] = [
        (0.00, 1.00), (0.20, 0.80), (0.45, 0.46), (0.70, 0.18), (0.88, 0.05), (1.00, 0.00),
    ]

    private static func wrapped(_ index: Int) -> Int {
        ((index % blobCount) + blobCount) % blobCount
    }
}
