/// Window geometry, not hardware identity, determines the layout.
public enum StationLayout {
    /// Unified Listen card. Below this available width the play control is
    /// centred on top with the current show beneath it, full width. At or above it
    /// the show identity sits left and play sits right.
    public static let listenCardStackThreshold = 560.0

    public static func stacksListenCard(availableWidth: Double, accessibilityText: Bool = false) -> Bool {
        accessibilityText || availableWidth < listenCardStackThreshold
    }

    /// Width (pt) at or above which a phone-idiom window adopts the iPad shell.
    /// Width is the only signal; no hardware identity.
    ///
    /// Simulator reference widths: the Duo inner display is 2007x2853 px at scale 3, a
    /// nominal 669 pt wide; the outer display is 1398x2034 px at scale 3, 466 pt.
    /// Ordinary portrait iPhones are at most ~440 pt. 600 keeps the outer display
    /// and portrait iPhones on the phone shell, and leaves ~69 pt of allowance
    /// below the inner display's nominal width for safe-area insets or a measured
    /// width slightly under nominal.
    ///
    /// Note: landscape iPhones (roughly 660–930 pt wide) also meet this cutoff and
    /// will adopt the wide shell, as they did at the previous 700 pt value for the
    /// largest models. Distinguishing them would need a second signal and is out of scope.
    public static let wideShellThreshold = 600.0

    /// iPad always uses the wide shell. Phones use it only when the window is wide enough.
    /// A zero/unknown width (before first layout) keeps the phone shell.
    public static func usesWideShell(isPadIdiom: Bool, windowWidth: Double) -> Bool {
        isPadIdiom || windowWidth >= wideShellThreshold
    }

    /// What the system reported about vertical bar presentation (SwiftUI
    /// `toolbarVerticalEdge`) at the scene root. A presentation trait, not model
    /// identity, and it may legitimately be absent, so it is never assumed present.
    public enum VerticalBarSignal: String, Sendable, Equatable {
        /// The running OS predates the API; nothing can be read.
        case unavailable
        /// The API exists but the root environment reports nil.
        case absent
        /// The system reports a vertical bar on the leading or trailing edge.
        case present
    }

    public enum Shell: String, Sendable, Equatable {
        /// iPad-style sidebar-adaptable TabView (iPad, or a wide phone window).
        case wide
        /// Compact phone window where the system says the bar is vertical: standard TabView.
        case compactSystemTabs
        /// Standard narrow phone: the custom floating bar.
        case compactCustom
    }

    /// Wide always wins. Otherwise the standard system TabView is used only when the
    /// system positively reports a vertical bar; `.absent` and `.unavailable` keep the custom shell.
    public static func shell(isPadIdiom: Bool, windowWidth: Double, verticalBar: VerticalBarSignal) -> Shell {
        if usesWideShell(isPadIdiom: isPadIdiom, windowWidth: windowWidth) { return .wide }
        return verticalBar == .present ? .compactSystemTabs : .compactCustom
    }

    /// About: "Visit KXSF.FM" and "Support KXSF" share a row only when both labels read comfortably.
    public static let aboutActionsSideBySideThreshold = 440.0

    public static func aboutActionsSideBySide(availableWidth: Double, accessibilityText: Bool = false) -> Bool {
        !accessibilityText && availableWidth >= aboutActionsSideBySideThreshold
    }
}
