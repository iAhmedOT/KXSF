# KXSF.FM (San Francisco Community Radio app)

Listen to KXSF 102.5 FM, see what's on, and explore the station's programming from your iPhone, iPad, Apple Watch, or car. The current release is version 2.3.

[View on the App Store](https://apps.apple.com/us/app/kxsf-fm/id1635505876) · [Read the case study](https://iahmedot.com/case-studies/kxsf/) · [Visit KXSF](https://kxsf.fm/)

## Why the app exists

The first KXSF app gave listeners a way to open the live stream. After launch, the station shared feedback that people wanted more context: which show was playing, who was hosting, and what else was on the schedule.

Version 2 brings that information into the listening experience. It gives listeners one place to tune in, discover shows, browse station videos, and find ways to support San Francisco Community Radio.

## The listening experience

- **Listen:** Play the live broadcast and see current-show information when the station provides it. Audio can continue in the background, and the background colors are drawn from the current show's artwork.
- **Shows:** Browse the weekly schedule, read available host information, and open official show pages.
- **KXSF Video:** Browse recent videos from the station's official YouTube channel.
- **About:** Find station information, social links, the KXSF website, and its donation page.
- **Widgets and Live Activities:** Keep playback and show information close at hand outside the app.

<p>
  <img src="docs/screenshots/readme-2.3/listen.png" alt="KXSF Listen screen on iPhone showing the current show, its artwork, artwork-colored background, and play button" width="280">
</p>

## New surfaces and layouts

### Adaptive layouts, including Duo

The interface follows the size of its window. The narrower outer display of iPhone Duo uses a compact layout, while the inner display and iPad use a wide layout that brings Listen and the weekly schedule together.

<p>
  <img src="docs/screenshots/readme-2.3/duo.png" alt="KXSF on iPhone Duo, with the wide Listen and schedule layout on the inner display and the compact Listen layout on the outer display" width="720">
</p>

### Apple Watch

The Watch app plays the live stream with its own player and shows the current show when it can be identified. It also includes a watch face complication based on the station's schedule. The system decides when the complication reloads.

<p>
  <img src="docs/screenshots/readme-2.3/watch.png" alt="KXSF Apple Watch app on two watches, showing the current show's artwork, title, host, and play button" width="360">
</p>

### CarPlay

CarPlay shows a station row for starting or pausing the stream, with the current show when known, followed by upcoming shows from the schedule.

<p>
  <img src="docs/screenshots/readme-2.3/carplay.png" alt="KXSF in CarPlay showing the live show and the Up Next list" width="560">
</p>

## Schedule gaps and recovery

**KXSF Rewind.** When a recently loaded schedule clearly shows that no listed show is on, the Listen view can show “KXSF Rewind,” described in the app as prerecorded shows previously aired on KXSF 102.5. It labels the live stream during that gap. It is not an on-demand archive, and there is nothing to pick or play back. Loading errors, a saved or stale schedule, and uncertain listings do not qualify, so the app keeps its “KXSF Live” fallback.

**Schedule recovery.** The iPhone and iPad app saves the last successfully loaded schedule. If the website is unreachable at launch, a saved copy up to seven days old can still be browsed, without claiming that any show from it is on air. While the app is in use, playing audio, or connected to CarPlay, it refreshes around show changes and retries failed loads with increasing delays.

## How the app was built

KXSF V2 is a native SwiftUI rebuild of the earlier iOS app. `AVPlayer` handles the radio stream, WidgetKit and ActivityKit bring playback and show information to system surfaces, and the CarPlay framework provides the in-car list.

The station's show information was available on its website, but not through a clean content API. The app retrieves official pages and parses the schedule, show details, and available artwork. YouTube page parsing supplies the video list. Parsing, schedule rules, and other shared logic live in the `KXSFCore` Swift package, separate from the screens and players.

Working with that content meant accounting for missing information. Host credits appear only when supplied by the station. If show artwork is missing or invalid, the app falls back to station branding. Retries and last-known-good caches for the schedule and video list help handle temporary content failures.

Ahmed AlOtaibi built KXSF V2 using Xcode, Swift, SwiftUI, and an AI assistant. Station feedback informed the work, and testing combined automated core and UI tests with checks on his iPhone. Comparing Simulator results with the physical device helped distinguish app defects from Simulator discrepancies.

The [full case study, “Making KXSF Easier to Tune In,”](https://iahmedot.com/case-studies/kxsf/) covers the listener feedback, source-data challenges, artwork fallback, and real-device testing behind the app.

## Explore the source

- `App/Sources/`: SwiftUI screens, playback, content loading, CarPlay, and app coordination.
- `App/Shared/`: Shared playback state and artwork handling.
- `App/LiveActivity/` and `App/LiveActivitySupport/`: Widgets, Live Activities, and their playback control.
- `App/Watch/` and `App/WatchComplication/`: Apple Watch app and complication.
- `App/Mac/`: macOS target.
- `Sources/KXSFCore/`: Parsers, models, layout and schedule rules, retry behavior, and cache policies.
- `Tests/` and `App/UITests/`, `App/WatchUITests/`: Core and interface regression tests.

To explore locally, use macOS, Xcode with compatible iOS and watchOS Simulators, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The iOS app requires iOS 18.0 or later, and the Watch app requires watchOS 10.0 or later.

```bash
xcodegen generate
open KXSF.xcodeproj
```

Run the core tests with:

```bash
swift test
```

Running on a physical device requires your own signing setup. The project includes the CarPlay audio entitlement, which Apple must grant to your developer account.

## License and station content

The application code is available under the [MIT License](LICENSE). KXSF's name, artwork, broadcasts, schedule information, and videos belong to their respective owners. Station content is retrieved from official sources.
