# Mikshat outdoor tools

Implementation branch: `feature/mikshat-outdoor-tools`, based on `3c7474126af1e8248938dcea829fb69bd442bc0b`.
The app and widget version remain **4.6.25**. These source changes do not start a release or upload.

## App integration

* The existing map's globe button is now three horizontal lines. Its menu contains spring areas, temporary water, rain, distance measurement and Google satellite imagery.
* The existing search sheet contains History, Spring Areas and Temporary Water tabs. Observation cards retain provenance, observation/update/rain dates, quality, estimated area, current-location distance and bearing. Selecting one opens the native place page, keeping its save and directions actions.
* Spring/water boundaries and rain samples are projected through the native map renderer, including rotation and perspective. Display geometry may be simplified; saved geometry is retained. Observation layers show their estimated nature and capture date.
* The Qibla screen has locally calculated prayer times, next prayer, a countdown and an expandable five-prayer table. Umm al-Qura is the default, with selectable alternatives. The displayed timezone is the device timezone; local timezone changes and date boundaries recalculate the timetable. These are calculated times, not mosque iqama times.
* The top weather strip contains temperature, wind speed and the wind-origin arrow. It uses true-north/map-camera rotation, preserves valid saved forecasts, and has a persistent Settings switch. It is hidden in CarPlay and suspended in the background.
* Distance measurement uses multiple draggable points, segment distances, undo and a geodesic total. Saving creates a new manual track in the existing track store, without starting GPS recording or adding invented speed, elevation or ETA data.
* Settings contains managers for offline weather and offline spring/water packages. Users choose a named rectangle on the existing map, review estimates, download/update or delete their packages. Packages live separately from transient caches and saved favorites/tracks. Updates are atomic and cancellation retains the previous complete package.
* Zain, the font already used by map labels, is registered for app text with licensed weights and system fallback for unsupported characters. iOS map text receives a single 1.10 multiplier in addition to existing accessibility/large-font behavior.

## Services requiring configuration

### Spring and temporary water

The bounded [Copernicus worker and API](../services/observations/README.md) implement real acquisition and processing. No live dataset, masks or deployed endpoint are supplied. The app displays an explicit unavailable state until an eligible real feed is configured; it never substitutes demonstration locations. Default experimental detections remain low quality and are intentionally excluded from native map/search eligibility until scoped evaluation supports a calibrated profile.

Set build variable `MIKSHAT_OBSERVATION_FEED_URL` to an authorized HTTPS service implementing [the observation feed contract](MIKSHAT_OBSERVATION_FEED.md). The app build packages it as `MikshatObservationFeedURL` in `MikshatServiceConfiguration.plist`; the legacy Info.plist field remains a fallback. The service must perform real imagery analysis and Saudi/urban/farm/permanent-water/irrigation masking. The client verifies the feed schema, provenance, exclusion attestation, quality, coordinate rings and date relationships. Client validation cannot independently prove that a provider performed the satellite analysis correctly.

The shared decoder also supports importing genuine collections for validation and local tests. `mikshat/tools/observations/ValidateObservationFeed.swift` validates the same contract used by the app. No synthetic collection is bundled as production data.

### Rainfall forecasts

The owner chose future precipitation forecasts only. The past 24-hour selector, observed archive client and `MikshatRainManifestURL` requirement are removed; no NCM or NASA activation is required for this feature.

The existing Open-Meteo provider supplies a bounded request for 122 hourly slots. Playback selects the next 120 complete future source-hour intervals, beginning at the next available full-hour boundary. It keeps original timestamps and hourly amounts in mm, never prorates an hour, fills missing rain, or extends a gap to complete the horizon. Mixed source-hour phases are rejected. Actual local dates drive the selector, so a 120-hour window can span six calendar dates or a DST boundary.

Saved weather packs remain compatible and are preferred when they cover the selected location and time; older or partial packs may provide a shorter forecast. The live layer still uses bounded local samples rather than detailed national radar imagery. Confirm that the existing provider agreement and quotas cover commercial regional downloads before production rollout.

### Google imagery

The app build packages the explicit `MIKSHAT_GOOGLE_IOS_API_KEY` variable in `MikshatServiceConfiguration.plist`. Only a dedicated restricted mobile key belongs there: the app bundle is public and extractable. A general `GOOGLE_API_KEY` is never packaged automatically; its runtime fallback is limited to DEBUG builds. No key is written to the repository or UserDefaults. See [installation and service setup](MIKSHAT_SERVICE_SETUP_AR.md).

Session, viewport and tile requests include `X-Ios-Bundle-Identifier` from the installed app's own Info.plist. Tile identity headers are restricted to the official HTTPS tile path and ephemeral transport. Configure the key for Map Tiles API and the actual release bundle ID `com.mikshat.maps`. Live verification must confirm that correct identity succeeds and missing/wrong identities are rejected by each endpoint before relying on this mobile restriction; otherwise use an authenticated proxy. That endpoint enforcement has not been verified in this environment.

Satellite display requires a successful official session, logo and viewport attribution. An explicit copyright string is preserved exactly, including an empty string returned at overview zooms; missing/nonstring fields still fail. Empty current credits clear the previous text while retaining the Google Maps logo and viewport coverage gate. Credentials and authenticated tiles use memory-only transport/cache paths, with no persisted sessions, no tile disk cache and no redirect forwarding.

Live Google requests verified a valid session and a decodable tile matching its dimensions. Viewport copyright was empty at zoom 12 and nonempty at zoom 17. After the owner saved the iOS/API restrictions, the bounded matrix passed: correct identity returned 200 for session, viewport and tile; wrong and missing identities returned 403 on all three endpoints. On source `7b31d153`, the actual Release app passed its native and pixel gates on an iPhone 16 / iOS 27.0 Simulator. The three reviewed screenshots show satellite imagery with the official logo and copyright, followed by restoration of the ordinary map at the same camera. That run also exposed attribution overlapping bottom-navigation labels. Credits now anchor above the actual navigation content and all five controls, including the raised search circle; the existing live UI case checks their geometry and hit targets. [PR #8](https://github.com/mukshatapp/mikshat-ios/pull/8) records verification outcomes for each exact source. Simulator evidence does not prove a physical iPhone.

Google area downloading remains unavailable. An online Map Tiles session is not an offline-download license. The Settings screen explains this and retains the existing native offline-map functionality; it does not scrape or bulk-download Google tiles.

## Validation

Executed locally with the official Swift 6.0.3 Linux toolchain in Swift 5 compatibility mode:

* Existing weather decisions plus new five-day parser, units/intervals, sample grid, persistent packs, expiry, failed atomic updates, cancellation, deletion and retry behavior.
* Prayer calculations against an independent Riyadh reference, Ramadan Isha rules, tomorrow Fajr, midnight/DST, invalid/polar positions, wind origin/map rotation and saved-hour coverage.
* Measurement geodesic sums, invalid/duplicate points, dragging, undo, closed paths and antimeridian/antipodal cases.
* Fourteen observation XCTest cases for GeoJSON rings/holes, masks, dates, quality/country exclusions, persistent local search, overlap deduplication, deletion, atomic refresh failure and absent providers.
* Ten rain/imagery XCTest cases cover sessions, expiry, redaction, viewport/configuration validation and the forecast-only future window, gaps, source-hour phases, units and local dates. The earlier ten-case source passed Release and Debug on Codemagic; the forecast-only changes require a fresh Swift run.

Also checked: actual font metadata/licensing and numeric glyph features; weather-probe Python tests; exact native-test inventory and runner validation; project references/target memberships/public bridge headers; Arabic/English localization generation; Swift syntax and C++ raster syntax.

Reproducible portable checks (with `swiftc` on PATH, or `SWIFTC` set for runners that support it):

```sh
bash mikshat/tests/prayer-times/run.sh
bash mikshat/tests/run-measurement.sh
bash mikshat/tests/weather-data/run.sh
bash mikshat/tests/weather-data/run-offline.sh
python3 mikshat/tests/observations/run.py
python3 mikshat/tests/rain-imagery/run.py
python3 -m unittest discover -s mikshat/tests/fonts
python3 tools/python/generate_ios_localizations.py --check
```

The first PR validation built iOS Debug and Release successfully, but used `xcodebuild build`, not XCTest execution. The follow-up enables the real app-hosted simulator gate on this branch. Its current registered inventory is **36 classes / 392 cases per language**, including eight outdoor UIKit interaction tests and six required, nonblank native captures. A successful simulator run does not establish active Metal rendering, physical rotation, live provider accuracy or physical-device acceptance. Earlier TestFlight uploads do not verify the newer source changes.

The follow-up also updates Android/Qt callers to the current synchronous route-restore and combined map/terrain progress APIs, and fixes translation-key extraction for finite enum values and known helpers. Missing keys and incorrect platform tags remain strict failures. Full cross-platform catalogs are regenerated separately from source changes.

## Native acceptance checks

1. Build the branch with the repository's existing Xcode toolchain and execute the full Arabic/English suites. Confirm generated catalogs and the expected inventory.
2. Exercise the three search tabs, type while switching between them, and enter/leave route-point search. Confirm no stale native search replaces observation results.
3. On a real map, pan/zoom/rotate/tilt while measuring, editing and saving. Confirm the new track remains after relaunch and existing recordings, tracks and bookmarks are unchanged.
4. Select a download area in portrait, landscape, iPad and large Dynamic Type. Cancel, complete, update, interrupt and delete packs; relaunch offline, cross coverage bounds and advance past forecast expiry.
5. Check prayer countdown across midnight and timezone changes, and check the wind arrow with a rotated map. Test denied location permission and retained/stale location.
6. With licensed real feeds configured, verify source/date/quality disclosures, exclusions, independent rain dates and observation layers. Verify future precipitation intervals and missing samples without inferred movement or historical frames.
7. With an authorized Google configuration, verify online tiles and all attribution across pans/session expiry/backgrounding; confirm no credentials or tile images are persisted. Do not enable offline Google downloading without an approved capability.
