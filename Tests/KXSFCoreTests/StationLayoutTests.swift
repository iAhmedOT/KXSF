import Testing
@testable import KXSFCore

struct StationLayoutTests {
    @Test(arguments: [StationLayout.VerticalBarSignal.unavailable, .absent])
    func compactPhoneKeepsCustomShellWithoutPositiveVerticalBarSignal(signal: StationLayout.VerticalBarSignal) {
        #expect(StationLayout.shell(isPadIdiom: false, windowWidth: 466, verticalBar: signal) == .compactCustom)
        #expect(StationLayout.shell(isPadIdiom: false, windowWidth: 0, verticalBar: signal) == .compactCustom)
    }

    @Test(arguments: [0.0, 393.0, 466.0, 599.0])
    func compactPhoneUsesSystemTabsWhenVerticalBarReported(width: Double) {
        #expect(StationLayout.shell(isPadIdiom: false, windowWidth: width, verticalBar: .present) == .compactSystemTabs)
    }

    @Test(arguments: [StationLayout.VerticalBarSignal.unavailable, .absent, .present])
    func wideAndPadAlwaysUseWideShell(signal: StationLayout.VerticalBarSignal) {
        #expect(StationLayout.shell(isPadIdiom: false, windowWidth: 669, verticalBar: signal) == .wide)
        #expect(StationLayout.shell(isPadIdiom: true, windowWidth: 0, verticalBar: signal) == .wide)
        #expect(StationLayout.shell(isPadIdiom: true, windowWidth: 466, verticalBar: signal) == .wide)
    }

    @Test(arguments: [320.0, 500.0, 559.0])
    func listenCardStacksWhenAvailableWidthIsCompact(width: Double) {
        #expect(StationLayout.stacksListenCard(availableWidth: width))
    }

    @Test(arguments: [560.0, 700.0, 772.0])
    func listenCardKeepsIdentityLeftAndPlayRightWhenWide(width: Double) {
        #expect(!StationLayout.stacksListenCard(availableWidth: width))
    }

    @Test func listenCardAlwaysStacksForAccessibilityText() {
        #expect(StationLayout.stacksListenCard(availableWidth: 1000, accessibilityText: true))
    }

    @Test(arguments: [440.0, 600.0, 772.0])
    func aboutActionsSitSideBySideWhenReadable(width: Double) {
        #expect(StationLayout.aboutActionsSideBySide(availableWidth: width))
    }

    @Test(arguments: [280.0, 360.0, 439.0])
    func aboutActionsStackWhenNarrow(width: Double) {
        #expect(!StationLayout.aboutActionsSideBySide(availableWidth: width))
    }

    // 0 = unmeasured; 320/430/440 = ordinary portrait iPhones; 466 = Duo outer display
    // (1398 px / 3); 599 = just under the cutoff.
    @Test(arguments: [0.0, 320.0, 430.0, 440.0, 466.0, 599.0])
    func phoneKeepsPhoneShellWhenNarrowOrUnmeasured(width: Double) {
        #expect(!StationLayout.usesWideShell(isPadIdiom: false, windowWidth: width))
    }

    // 600 = cutoff; 610 = inner display with ~59 pt of safe-area allowance;
    // 669 = Duo inner display nominal full width (2007 px / 3); 840 = wider window.
    @Test(arguments: [600.0, 610.0, 669.0, 840.0])
    func phoneAdoptsWideShellWhenWindowIsWide(width: Double) {
        #expect(StationLayout.usesWideShell(isPadIdiom: false, windowWidth: width))
    }

    @Test(arguments: [0.0, 320.0, 1000.0])
    func padAlwaysUsesWideShell(width: Double) {
        #expect(StationLayout.usesWideShell(isPadIdiom: true, windowWidth: width))
    }

    @Test func aboutActionsStackForAccessibilityText() {
        #expect(!StationLayout.aboutActionsSideBySide(availableWidth: 900, accessibilityText: true))
    }
}
