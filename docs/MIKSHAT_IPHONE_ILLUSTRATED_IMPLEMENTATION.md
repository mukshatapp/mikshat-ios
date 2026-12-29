# Illustrated iPhone changes

Baseline: App Store 4.6.24 (49), source `3c7474126af1e8248938dcea829fb69bd442bc0b`.
Work stays on `restart/ios-4.6.24-build-49`; the previous outdoor branch is preserved.
The supplied ZIP SHA-256 is `518b69dcf93921de7e2c1b33294091262044c150659344571216583829ad1fca`.
`PROMPT-IPHONE-AR.md` was read in full. Its five images are design references, not test evidence.

## Existing integration points

| Role | Existing implementation |
| --- | --- |
| Application / engine | `xcode/omim.xcworkspace`, `OMaps`, UIKit / Organic Maps MWM / Metal |
| Main map | `iphone/Maps/UI/Map/MapViewController.mm` |
| Phone map controls / Qibla | `iphone/Maps/UI/Mikshat/MikshatInterface.swift` |
| Weather client and bounded, coalescing cache | `iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift` |
| Existing weather page | `iphone/Maps/UI/Mikshat/Weather/MikshatWeatherViewController.swift` |
| Map projection / camera | `iphone/CoreApi/CoreApi/Framework/MWMFrameworkHelper.{h,mm}` |
| Existing satellite channel | `MikshatSatellite.swift`, `Settings.setBackgroundTiles`, `libs/map/raster_tile_provider.*` |
| More menu | `iphone/Maps/UI/BottomMenu/Menu/BottomMenu{Presenter,Interactor}.swift` |
| Location / heading | `LocationManager`, `MikshatHeadingSensor`, `MikshatNavigationMath.swift` |
| Storage | Existing map/bookmark stores remain owned by MWM; new prepared observations use a separate directory |

## Baseline evidence before editing

Codemagic build `6b16f299519fdb66d5c550c3` (index 42) produced app build 49 from
this exact commit. The original build and distribution tasks finished successfully.
This is historical native-build evidence, not a new Simulator or device run.
On this Linux computer the existing weather Swift suite passed, as did all 9
`tools/python/mikshat` tests. Xcode/UIKit and a physical iPhone are unavailable locally.

## Source checks

Both supplied R2 catalogue URLs returned HTTP 403 on the initial check. The seasonal
source therefore remains unavailable; V2 is never substituted or renamed seasonal.
The final server delivery/readback and a real seasonal SQLite package are not in
the supplied bundle. Activation requires their validation against the supplied contract.
NASA GIBS capabilities returned HTTP 200 and advertise the VIIRS and MODIS 2-day
flood layers, their actual dates, PNG templates and Level9 matrix sets.

## Stages

1. Reuse the weather repository and existing page for the map HUD; test camera-relative wind and lifecycle.
2. Add the pinned seasonal policy, prepared-source transport, pending status, search and optional download controls.
3. Add independent GIBS/JRC channels with attribution and source dates.
4. Extend the existing Qibla screen with local Umm al-Qura prayers/calendar and optional date synchronization.
5. Wire the existing More menu, run native build/UI checks where available, and record actual evidence and remaining limits.

The user subsequently requested a newer release. App and widget marketing versions
are now 4.6.26; the latest observed successful IPA is 4.6.25 (63). The signed workflow
selects a new increasing build number at archive time rather than assuming a number
is free. Bundle IDs, signing, production services and user data are preserved.
No TestFlight or App Store deployment has run.

## Current verification and remaining work

The existing weather suite and 9 localization-tool tests passed locally. The 83
Python tests of the existing native-test harness passed; their mocked Xcode output
is not native execution evidence. The new standalone Swift suite passed all 50
prayer/calendar/Qibla and 20 wind parity cases and the seasonal-policy, URL,
connectivity, area-boundary and recorded-GIBS cases. A second executable passed
streaming SHA-256, SQLite integrity/policy and bad-file preservation checks against
explicit test fixtures. No production seasonal package has been validated.

Real NASA and JRC tile requests both returned HTTP 200 and PNG data. These establish
source connectivity, not pixels rendered by the iPhone app. New Swift syntax and
generated localizations were checked. Xcode 27.0 subsequently built the unsigned
app successfully at `10c63322`. Its native run produced 64 UIKit component images
(16 per locale/device profile), but the More-menu case crashed in every profile
before its remaining captures. These are partial evidence, not a successful UI
verification. Overlay/label visibility, sensors and physical-device verification
remain unexecuted.

The seasonal source is deliberately a pending state. The live online profile/PNG
ingestion, complete component membership/search, real SQLite reader compatibility,
four download states and optional Wi-Fi updates still require the final server
delivery/readback. Existing V2 data is not activated as seasonal, and no spectral
processing or farm exclusion is performed on the phone. The package validation
fixture does not establish the real SQLite metadata schema. Do not claim the spring
layer or its offline map/search are complete from a catalogue or these fixtures.

The user explicitly approved pushing the restart branch and running the unsigned
Codemagic validation workflow. The branch has been pushed. Distribution to
TestFlight or the App Store remains outside this approval.

The first completed validation of `0ae0403c` passed macOS calculation/resource
checks and Metal toolchain preparation. Simulator startup completed in 78 seconds.
Compilation then failed because the new iOS projection bridge called an absent
`Framework::GtoP3d` method. The missing forward projection now composes the existing
cached screen's `GtoP` and `PtoP3d`, matching the inverse path in `P3dtoG`.
All nine existing `screen_test.cpp` cases passed locally using the real ScreenBase
and angle implementations with a test registration/assertion adapter. This Linux
check is not an iOS build or a full CMake test run.
UIKit tests and captures did not execute in that first failed build. The following
native compiler run exposed main-actor boundaries in the existing bottom menu;
its builder, presenter and protocol now share the main actor.

The compiled run at `10c63322` reached all four locale/device profiles. The More-menu
case asked for the viewport center while the UIKit-only test host intentionally
had no renderer. The nullable storage bridge now returns no country before renderer
startup, and editability is queried only when a country is available. The core
viewport assertion remains intact. The capture extension also revalidates its
images during final aggregation, so the saved result and the independently checked
native evidence contain the same fields. Nine capture/control-flow Python tests
and all 83 existing harness tests pass; these use mocks and are not new UIKit runs.
Visual review also found that some navigation-contained captures labelled dark
retained a light appearance in the unattached fixture. Captures now use a
scene-backed UIKit canvas with explicit appearance, direction and size-class traits.
The v2 capture metadata records the actual interface style, and both XCTest and the
image parser require it to match the capture name. The 170-case and 28-image-per-profile
requirements are unchanged. A new native run is required for these fixes. The seasonal
catalogue still returns HTTP 404 and has not been activated.

The v2 run at `254475ec` compiled and completed all 170 case invocations without
skips or repetitions. The More case and evidence aggregation passed. Four snapshot
case invocations failed because the existing Qibla view forced a light UIKit style;
the validator correctly rejected its eight dark-named images (104 accepted images
remain). Qibla now inherits the application's appearance while retaining its green
and gold palette; the ordinary white compass retains its existing light style.
The next native run must still establish the full 170-case and 112-image result.
