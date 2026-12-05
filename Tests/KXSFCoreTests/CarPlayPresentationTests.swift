import Foundation
import Testing
@testable import KXSFCore

private func makeShow(_ name: String, _ day: KXSFWeekday, _ range: String, host: String? = nil, flagged: Bool = false) -> KXSFShow {
    KXSFShow(
        day: day,
        name: name,
        timeRange: range,
        detailURL: URL(string: "https://kxsf.fm/shows/\(name.lowercased())/")!,
        artworkURL: nil,
        hostName: host,
        isNowPlaying: flagged
    )
}

private func makeSchedule(_ shows: [KXSFShow]) -> KXSFSchedule {
    let grouped = Dictionary(grouping: shows, by: \.day)
    return KXSFSchedule(sections: KXSFWeekday.allCases.compactMap { day in
        grouped[day].map { KXSFScheduleSection(day: day, shows: $0) }
    })
}

/// Monday 2026-11-16 (PST), station time.
private func monday(_ hour: Int, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: hour, minute: minute))!
}

// Test-clock overload: pinned to Monday 11:00 station time (inside the fixtures' windows).
extension CarPlayNowPlayingMetadata {
    fileprivate init(state: PlaybackState, schedule: KXSFSchedule) {
        self.init(state: state, schedule: schedule, now: monday(11))
    }
}

private let week = makeSchedule([
    makeShow("Alpha", .monday, "10:00 am - 12:00 pm", host: "Ann", flagged: true),
    makeShow("Bravo", .monday, "12:00 pm - 2:00 pm"),
    makeShow("Charlie", .monday, "2:00 pm - 4:00 pm"),
    makeShow("Delta", .monday, "4:00 pm - 6:00 pm"),
    makeShow("Echo", .monday, "6:00 pm - 8:00 pm"),
    makeShow("Foxtrot", .monday, "8:00 pm - 9:00 pm"),
    makeShow("Golf", .monday, "9:00 pm - 10:00 pm"),
])

private func present(
    _ state: PlaybackState,
    schedule: KXSFSchedule = week,
    loading: Bool = false,
    failed: Bool = false,
    limit: Int = CarPlayPresentation.unboundedUpcomingLimit
) -> CarPlayPresentation {
    CarPlayPresentation(
        state: state, schedule: schedule, isScheduleLoading: loading,
        scheduleFailed: failed, now: monday(10, 30), upcomingLimit: limit
    )
}

struct CarPlayPresentationTests {
    @Test func upcomingMatchesKXSFUpNextChronologicallyWithoutFiveShowCap() {
        let expected = KXSFUpNext.upcoming(in: week, at: monday(10, 30), limit: 100).map(\.show.name)
        let result = present(.idle)
        #expect(result.upcoming.map(\.title) == expected)
        // Rest of today, then the schedule recurs next Monday (KXSFUpNext models ~a week).
        #expect(result.upcoming.map(\.title) == [
            "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf",
            "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf",
        ])
        // Today's shows carry no weekday; recurring ones do, so they cannot read as today.
        #expect(result.upcoming[0].detail == "12:00 pm - 2:00 pm")
        #expect(result.upcoming[6] == .init(title: "Alpha", detail: "Monday · with Ann · 10:00 am - 12:00 pm"))
        #expect(result.upcomingEmptyText == nil)
        #expect(present(.idle, limit: 5).upcoming.count == 5)
    }

    @Test func currentShowComesFromScheduleFlagWithHost() {
        let result = present(.playing)
        #expect(result.currentShow == .init(title: "Alpha", detail: "with Ann · 10:00 am - 12:00 pm"))
    }

    @Test func noFlaggedShowMeansNoCurrentShowClaim() {
        let unflagged = makeSchedule([makeShow("Alpha", .monday, "10:00 am - 12:00 pm")])
        #expect(present(.playing, schedule: unflagged).currentShow == nil)
    }

    @Test func stateMapsToTruthfulActions() {
        #expect(present(.idle).action == .play)
        #expect(present(.loading).action == .cancelConnection)
        #expect(present(.playing).action == .pause)
        let failed = present(.failed(.streamUnavailable))
        #expect(failed.action == .play)
        #expect(failed.errorMessage == "Stream unavailable. Try again.")
        #expect(present(.idle).errorMessage == nil)
        #expect(present(.loading).errorMessage == nil)
    }

    @Test func emptyUpcomingExplainsWhyWithoutInventingShows() {
        let empty = KXSFSchedule(sections: [])
        #expect(present(.idle, schedule: empty, loading: true).upcomingEmptyText == "Loading schedule…")
        #expect(present(.idle, schedule: empty, failed: true).upcomingEmptyText == "Schedule unavailable.")
        #expect(present(.idle, schedule: empty).upcomingEmptyText == "Up next is unavailable right now.")
        #expect(present(.idle, schedule: empty).upcoming.isEmpty)
    }

    @Test func zeroOrNegativeLimitYieldsNoUpcoming() {
        #expect(present(.idle, limit: 0).upcoming.isEmpty)
        #expect(present(.idle, limit: -3).upcoming.isEmpty)
    }

    @Test func nowPlayingMetadataIsLiveWithNoFabricatedFields() {
        let playing = CarPlayNowPlayingMetadata(state: .playing, schedule: week)
        #expect(playing.title == "Alpha")
        #expect(playing.artist == "Ann")
        #expect(playing.isLiveStream)
        #expect(playing.playbackRate == 1)

        for state in [PlaybackState.idle, .loading, .failed(.streamUnavailable)] {
            #expect(CarPlayNowPlayingMetadata(state: state, schedule: week).playbackRate == 0)
        }
        let fallback = CarPlayNowPlayingMetadata(state: .playing, schedule: KXSFSchedule(sections: []))
        #expect(fallback.title == "KXSF Live")
        #expect(fallback.artist == "KXSF 102.5 FM")
        // Live stream: no duration/elapsed/seek fields exist on the metadata at all.
        let fields = Mirror(reflecting: playing).children.compactMap(\.label)
        #expect(Set(fields) == ["title", "artist", "isLiveStream", "playbackRate"])
    }

    @Test func missingOrBlankHostFallsBackToStationNameNotAFakeHost() {
        for host in [nil, "", "   "] as [String?] {
            let schedule = makeSchedule([makeShow("Zed", .monday, "10:00 am - 12:00 pm", host: host, flagged: true)])
            let metadata = CarPlayNowPlayingMetadata(state: .playing, schedule: schedule)
            #expect(metadata.title == "Zed")
            #expect(metadata.artist == "KXSF 102.5 FM")
        }
    }
}

private func layout(
    _ presentation: CarPlayPresentation,
    items: Int = 12,
    sections: Int = 4
) -> CarPlayListenLayout {
    CarPlayListenLayout(
        presentation: presentation,
        maximumItemCount: items, maximumSectionCount: sections
    )
}

private func stationRow(_ layout: CarPlayListenLayout) -> CarPlayListenLayout.Station {
    for section in layout.sections {
        for case let .station(station) in section.rows { return station }
    }
    preconditionFailure("no station row")
}

struct CarPlayListenLayoutTests {
    @Test func liveHeaderThenOneCurrentShowRowForEveryState() {
        // Byline is host/time only in every non-failure state; no "Live · Pause", "Connecting…".
        let expected: [(PlaybackState, String, CarPlayPresentation.Action, Bool)] = [
            (.idle, "with Ann · 10:00 am - 12:00 pm", .play, false),
            (.loading, "with Ann · 10:00 am - 12:00 pm", .cancelConnection, false),
            (.playing, "with Ann · 10:00 am - 12:00 pm", .pause, false),
            (.failed(.streamUnavailable), "Stream unavailable. Try again.", .play, true),
        ]
        for (state, detail, action, isFailure) in expected {
            let result = layout(present(state), items: 100)
            #expect(result.sections.count == 2)
            #expect(result.sections[0].header == "Live")
            #expect(result.sections[0].rows.count == 1)
            let station = stationRow(result)
            #expect(station.title == "Alpha")
            #expect(station.detail == detail)
            #expect(station.action == action)
            #expect(station.isFailure == isFailure)
            #expect(result.sections[1].header == "Up Next")
            #expect(result.sections[1].rows.count == 13)
            #expect(result.upcomingShown == 13)
        }
    }

    @Test func bylineNeverCarriesPlaybackStateText() {
        for state in [PlaybackState.idle, .loading, .playing] {
            let detail = stationRow(layout(present(state))).detail ?? ""
            for word in ["Live", "Pause", "Connecting", "Ready", "Cancel", "Listen"] {
                #expect(!detail.contains(word), "\(state) \(word)")
            }
        }
    }

    @Test func accessibilityLabelNamesStateWithoutClaimingPlayingEarly() {
        #expect(stationRow(layout(present(.idle))).accessibilityLabel == "KXSF live. Not playing. Play")
        #expect(stationRow(layout(present(.loading))).accessibilityLabel == "Connecting to KXSF. Cancel")
        #expect(stationRow(layout(present(.playing))).accessibilityLabel == "KXSF is playing live. Pause")
        #expect(stationRow(layout(present(.failed(.streamUnavailable)))).accessibilityLabel
                == "KXSF stream unavailable. Try again")
        for state in [PlaybackState.idle, .loading] {
            #expect(!stationRow(layout(present(state))).accessibilityLabel.contains("is playing"))
        }
    }

    @Test func missingHostOrTimeIsOmittedNotInvented() {
        let noHost = makeSchedule([makeShow("Solo", .monday, "10:00 am - 12:00 pm", flagged: true)])
        #expect(stationRow(layout(present(.idle, schedule: noHost))).detail == "10:00 am - 12:00 pm")
        let noTime = makeSchedule([makeShow("Solo", .monday, "", host: "Ann", flagged: true)])
        #expect(stationRow(layout(present(.idle, schedule: noTime))).detail == "with Ann")
        let neither = makeSchedule([makeShow("Solo", .monday, "  ", flagged: true)])
        let bare = stationRow(layout(present(.idle, schedule: neither)))
        #expect(bare.title == "Solo")
        #expect(bare.detail == nil)
    }

    @Test func noVerifiedCurrentShowFallsBackToStationWithNoInventedHostOrTime() {
        let unflagged = makeSchedule([makeShow("Alpha", .monday, "10:00 am - 12:00 pm", host: "Ann")])
        for state in [PlaybackState.idle, .loading, .playing] {
            let station = stationRow(layout(present(state, schedule: unflagged)))
            #expect(station.title == "KXSF 102.5 FM")
            #expect(station.detail == nil)
            #expect(station.artworkURL == nil) // the app draws the station logo
        }
        // A failure still reports honestly.
        #expect(stationRow(layout(present(.failed(.streamUnavailable), schedule: unflagged))).detail
                == "Stream unavailable. Try again.")
    }

    @Test func stationRowKeepsItsActionWithoutAnyGlyph() {
        for state in [PlaybackState.idle, .loading, .playing, .failed(.streamUnavailable)] {
            let built = layout(present(state))
            let row = built.sections[0].rows[0]
            #expect(row.isEnabled && row.hasAction) // whole-row action stays
            // No accessory glyph: the station model carries no symbol/image/accessory property.
            let labels = Mirror(reflecting: stationRow(built)).children.compactMap(\.label)
            #expect(!labels.contains { $0.lowercased().contains("symbol") || $0.lowercased().contains("accessory") })
        }
        #expect(stationRow(layout(present(.idle))).action == .play)
        #expect(!stationRow(layout(present(.idle))).accessibilityLabel.contains("is playing"))
    }

    @Test func liveRowIsPlayableAndUpcomingRowsAreDisabledInformational() {
        let rows = layout(present(.idle), items: 100).sections[1].rows
        #expect(!rows.isEmpty)
        for row in rows {
            #expect(!row.isEnabled) // disabled: dimmed, and no tap spinner
            #expect(!row.hasAction) // no handler (and no no-op handler)
        }
        for state in [PlaybackState.idle, .loading, .playing, .failed(.streamUnavailable)] {
            let station = layout(present(state)).sections[0].rows[0]
            #expect(station.isEnabled && station.hasAction) // always a start/stop path
        }
        let placeholder = CarPlayListenLayout.Row.upcomingPlaceholder("Loading schedule…")
        #expect(!placeholder.isEnabled)
        #expect(!placeholder.hasAction)
    }

    @Test func noRedundantNowPlayingOrControlRowsExist() {
        for state in [PlaybackState.idle, .loading, .playing, .failed(.streamUnavailable)] {
            let rows = layout(present(state)).sections.flatMap(\.rows)
            let stations = rows.filter { if case .station = $0 { true } else { false } }
            #expect(stations.count == 1)
            let text = rows.map { "\($0)" }.joined().lowercased()
            #expect(!text.contains("now playing"))
            #expect(!text.contains("nowplaying"))
            #expect(!text.contains("primaryaction"))
        }
    }

    @Test func showsFollowStationRowImmediatelyAndStayWithinCaps() {
        // Item 0 is the station, item 1 is the first show: listings begin right after one row.
        let result = layout(present(.playing), items: 12)
        #expect(result.itemCount == 12)
        #expect(result.sections[1].rows.count == 11)
        #expect(result.upcomingShown == 11)
        #expect(result.isUpcomingTruncated)
    }

    @Test func orderIsStationThenUpcoming() {
        let result = layout(present(.idle), items: 100)
        #expect(result.sections[1].header == "Up Next")
        #expect(result.sections[1].rows.count == 13)
        #expect(!result.isUpcomingTruncated)
        #expect(result.upcomingShown == 13)
        #expect(result.sections[1].rows.first == .upcoming(.init(title: "Bravo", detail: "12:00 pm - 2:00 pm")))
    }

    @Test func itemCapTruncatesUpcomingFirstAndKeepsStationRow() {
        let result = layout(present(.playing), items: 3)
        #expect(result.itemCount == 3)
        #expect(stationRow(result).title == "Alpha")
        #expect(stationRow(result).action == .pause)
        #expect(result.sections[1].rows.count == 2)

        let tiny = layout(present(.playing), items: 1)
        #expect(tiny.itemCount == 1)
        #expect(tiny.sections.count == 1)
        #expect(tiny.upcomingShown == 0)
        #expect(stationRow(tiny).title == "Alpha")
        #expect(stationRow(tiny).action == .pause)
    }

    @Test func truncationIsReportedSoListIsNeverPresentedAsComplete() {
        let capped = layout(present(.idle), items: 3)
        #expect(capped.upcomingShown == 2)
        #expect(capped.isUpcomingTruncated)
        // Chronological prefix, nothing skipped or invented.
        #expect(capped.sections[1].rows == [
            .upcoming(.init(title: "Bravo", detail: "12:00 pm - 2:00 pm")),
            .upcoming(.init(title: "Charlie", detail: "2:00 pm - 4:00 pm")),
        ])
        #expect(layout(present(.idle), items: 12).isUpcomingTruncated)
        #expect(layout(present(.idle), items: 12).upcomingShown == 11)
        #expect(!layout(present(.idle), items: 100).isUpcomingTruncated)
        // Placeholder rows are not shows and are never "truncated".
        let empty = layout(present(.idle, schedule: KXSFSchedule(sections: [])))
        #expect(empty.upcomingShown == 0)
        #expect(!empty.isUpcomingTruncated)
    }

    @Test func rootIsOneListWithNoAboutContent() {
        for state in [PlaybackState.idle, .loading, .playing, .failed(.streamUnavailable)] {
            let result = layout(present(state))
            #expect(result.sections.compactMap(\.header) == ["Live", "Up Next"])
            let text = result.sections.flatMap(\.rows).map { "\($0)" }.joined()
            #expect(!text.localizedCaseInsensitiveContains("about"))
            #expect(!text.contains("San Francisco Community Radio"))
        }
    }

    @Test func listRespectsLargeScheduleAgainstCaps() {
        let many = makeSchedule((0..<40).map { index in
            let hour = index % 12 + 1
            return makeShow("S\(index)", .monday, "\(hour):00 pm - \(hour):30 pm", flagged: index == 0)
        })
        for items in [1, 2, 4, 8, 12, 24, 100] {
            let result = layout(present(.playing, schedule: many), items: items)
            #expect(result.itemCount <= items)
            #expect(result.upcomingShown <= items)
        }
    }

    @Test func sectionCapDropsLowestPrioritySections() {
        let result = layout(present(.playing), sections: 1)
        #expect(result.sections.count == 1)
        #expect(result.sections[0].rows.count == 1)
        #expect(result.upcomingShown == 0)
        #expect(layout(present(.idle), sections: 2).sections.count == 2)
        #expect(layout(present(.idle), sections: 0).sections.isEmpty)
        #expect(layout(present(.idle), items: 0).sections.isEmpty)
    }

    @Test func neverExceedsCapsAcrossManyLimits() {
        for items in 0...12 {
            for sections in 0...4 {
                let result = layout(present(.playing), items: items, sections: sections)
                #expect(result.itemCount <= items)
                #expect(result.sections.count <= sections)
                #expect(result.sections.allSatisfy { !$0.rows.isEmpty })
            }
        }
    }

    @Test func emptyScheduleShowsStatusPlaceholderNotShows() {
        let empty = KXSFSchedule(sections: [])
        for (loading, failed, text) in [
            (true, false, "Loading schedule…"),
            (false, true, "Schedule unavailable."),
            (false, false, "Up next is unavailable right now."),
        ] {
            let result = layout(present(.idle, schedule: empty, loading: loading, failed: failed))
            #expect(result.sections.last?.rows == [.upcomingPlaceholder(text)])
            let hasShow = result.sections.flatMap(\.rows).contains {
                if case .upcoming = $0 { return true } else { return false }
            }
            #expect(!hasShow)
            // Empty schedule: no verified current show, so the honest station fallback.
            #expect(stationRow(result).title == "KXSF 102.5 FM")
            #expect(stationRow(result).detail == nil)
            #expect(stationRow(result).action == .play)
        }
    }

    @Test func layoutFollowsPlayerAndScheduleChanges() {
        let idle = layout(present(.idle))
        let playing = layout(present(.playing))
        #expect(idle != playing)
        #expect(stationRow(playing).action == .pause)
        #expect(stationRow(idle).action == .play)
        let loaded = layout(present(.idle, schedule: KXSFSchedule(sections: []), loading: true))
        #expect(loaded != idle)
    }
}

@MainActor
struct CarPlaySessionTests {
    @Test func connectAndDisconnectNeverTouchPlayback() {
        let transport = RecordingTransport()
        let session = CarPlaySession(transport: transport)
        session.connect()
        session.disconnect()
        #expect(transport.playCalls == 0)
        #expect(transport.pauseCalls == 0)
    }

    @Test func disconnectDoesNotStopPlayingStream() {
        let transport = RecordingTransport()
        transport.state = .playing
        let session = CarPlaySession(transport: transport)
        session.connect()
        session.disconnect()
        session.connect()
        #expect(transport.state == .playing)
        #expect(transport.pauseCalls == 0)
        #expect(transport.playCalls == 0)
    }

    @Test func repeatedConnectIsIdempotent() {
        let session = CarPlaySession(transport: RecordingTransport())
        session.connect()
        session.connect()
        session.disconnect()
        session.disconnect()
        #expect(session.connectCount == 1)
        #expect(session.disconnectCount == 1)
        #expect(!session.isConnected)
    }

    @Test func primaryActionPlaysThenCancelsThenRetriesAfterFailure() {
        let transport = RecordingTransport()
        let session = CarPlaySession(transport: transport)
        session.performPrimaryAction()
        #expect(transport.playCalls == 1)
        session.performPrimaryAction()
        #expect(transport.pauseCalls == 1)
        transport.state = .failed(.streamUnavailable)
        session.performPrimaryAction()
        #expect(transport.playCalls == 2)
    }

    @Test func remotePlayDoesNotRestartActiveStream() {
        let transport = RecordingTransport()
        let session = CarPlaySession(transport: transport)
        for state in [PlaybackState.loading, .playing] {
            transport.state = state
            session.handleRemotePlay()
        }
        #expect(transport.playCalls == 0)
        transport.state = .idle
        session.handleRemotePlay()
        #expect(transport.playCalls == 1)
    }

    @Test func remotePauseIsNoOpWhenNotActive() {
        let transport = RecordingTransport()
        let session = CarPlaySession(transport: transport)
        session.handleRemotePause()
        transport.state = .failed(.streamUnavailable)
        session.handleRemotePause()
        #expect(transport.pauseCalls == 0)
        transport.state = .playing
        session.handleRemotePause()
        #expect(transport.pauseCalls == 1)
    }
}

@MainActor
private final class RecordingTransport: RadioTransport {
    var state: PlaybackState = .idle
    var playCalls = 0
    var pauseCalls = 0
    func play() { playCalls += 1; state = .loading }
    func pause() { pauseCalls += 1; state = .idle }
}
