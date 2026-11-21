import Foundation

/// Pure rules for the watch card's show-title marquee (no UI). The watch view measures the
/// title's real one-line width and the real width available to it, and asks this type how to
/// lay it out and whether / how far / how fast to scroll it.
///
/// Motion: one seamless right-to-left loop. Two copies sit `gap` apart; the strip travels
/// `textWidth + gap` at `speed`, which lands the second copy exactly where the first started,
/// so the reset to offset 0 is pixel-identical (no jump). Each cycle begins with `startPause`
/// at rest (that rest is also the end-of-cycle pause, since start and end look the same).
public enum WatchTitleMarquee {
    /// Scroll speed in points per second.
    public static let speed: Double = 30
    /// Rest at the start position before every scroll, in seconds.
    public static let startPause: Double = 1.5
    /// Extra wait after the scroll animation's nominal end before resetting, so the reset
    /// always happens after the animation has finished (no visible jump), in seconds.
    public static let settle: Double = 0.1
    /// Space between the two copies of the title, in points.
    public static let gap: Double = 32
    /// A title must be wider than the available width by more than this (layout rounding)
    /// to count as overflowing.
    public static let overflowTolerance: Double = 0.5

    public enum Layout: Equatable, Sendable {
        /// Reduce Motion or accessibility text sizes: full title wrapped over as many lines
        /// as it needs, never scaled down, never moving.
        case wrapped
        /// One line. `overflows` is true when the measured title is wider than its space.
        case singleLine(overflows: Bool)
    }

    /// One scroll cycle for an overflowing title.
    public struct Plan: Equatable, Sendable {
        /// Distance the strip moves left, in points (title width + gap).
        public let travel: Double
        /// Duration of the linear scroll, in seconds (`travel / speed`).
        public let duration: Double
    }

    /// Everything the motion depends on (title, measured widths, motion allowed, app active).
    /// The watch view derives the plan from this key on every frame. It restarts the cycle
    /// from offset 0 on a new title, Dynamic Type size or motion mode (a fresh view) and on
    /// every active/inactive change. Widths are rounded to half points so sub-pixel
    /// re-measurement cannot change the plan.
    public struct RunKey: Hashable, Sendable {
        public let text: String
        public let textWidth: Double
        public let availableWidth: Double
        public let allowsMotion: Bool
        public let isActive: Bool

        public init(text: String, textWidth: Double, availableWidth: Double, allowsMotion: Bool, isActive: Bool) {
            self.text = text
            self.textWidth = (textWidth * 2).rounded() / 2
            self.availableWidth = (availableWidth * 2).rounded() / 2
            self.allowsMotion = allowsMotion
            self.isActive = isActive
        }

        public var plan: Plan? {
            WatchTitleMarquee.plan(textWidth: textWidth, availableWidth: availableWidth, allowsMotion: allowsMotion, isActive: isActive)
        }
    }

    /// `textWidth` is the title's measured single-line width; `availableWidth` the measured
    /// width of the title's slot. Unmeasured (zero) widths never count as overflowing.
    public static func layout(textWidth: Double, availableWidth: Double, allowsMotion: Bool) -> Layout {
        guard allowsMotion else { return .wrapped }
        guard textWidth > 0, availableWidth > 0 else { return .singleLine(overflows: false) }
        return .singleLine(overflows: textWidth > availableWidth + overflowTolerance)
    }

    /// The scroll plan, or nil when the title must stay still: it fits, motion is not
    /// allowed, or the app is not active in the foreground.
    public static func plan(textWidth: Double, availableWidth: Double, allowsMotion: Bool, isActive: Bool) -> Plan? {
        guard isActive,
              layout(textWidth: textWidth, availableWidth: availableWidth, allowsMotion: allowsMotion)
                == .singleLine(overflows: true)
        else { return nil }
        let travel = textWidth + gap
        return Plan(travel: travel, duration: travel / speed)
    }

    /// Horizontal offset (points, <= 0) of the first copy `elapsed` seconds after the cycle
    /// started: rest at 0 for `startPause`, then move left at `speed` to `-travel`, hold there
    /// for `settle` (which looks exactly like 0, because the second copy sits `travel` to the
    /// right), then repeat. Negative or non-finite elapsed time rests at 0.
    public static func offset(elapsed: Double, plan: Plan) -> Double {
        let cycle = startPause + plan.duration + settle
        guard elapsed.isFinite, elapsed > startPause, cycle > 0, plan.travel > 0 else { return 0 }
        let phase = elapsed.truncatingRemainder(dividingBy: cycle)
        guard phase > startPause else { return 0 }
        return -min(plan.travel, (phase - startPause) * speed)
    }
}
