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

No marketing version, identity, signing, production cloud service, TestFlight or App Store deployment is changed.
