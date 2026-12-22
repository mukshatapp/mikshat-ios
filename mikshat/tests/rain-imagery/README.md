Run the ten actual Foundation XCTest cases against production models in both release and DEBUG
conditional builds, without UIKit or network requests:

```sh
SWIFTC=/path/to/swiftc python3 mikshat/tests/rain-imagery/run.py
```

The runner supports macOS and Linux Swift toolchains. On macOS it uses a temporary Swift package,
following the subscription test runner, so the selected Xcode supplies XCTest's framework and runtime
search paths. Exact copies of the production sources and unchanged test methods run in both Release
and Debug. Linux retains the direct compiler/XCTMain path and its temporary writable module cache;
set `SWIFT_MODULE_CACHE_PATH` to reuse a selected writable cache. Neither path substitutes model logic.

The cases cover official Google endpoint/request fields, session expiry and redacted descriptions, viewport
validity and attribution coverage reuse, the next 120 complete future source-hour intervals, missing
amounts, incompatible source-hour phases, saved partial coverage, and forecast units/local dates.
They also verify packaged mobile configuration, actual app identity headers, invalid configuration
rejection and the DEBUG-only runtime environment fallback. Codemagic's signed and native-validation
workflows run this portable check.

Viewport attribution tests preserve the provider's string exactly, including an explicit empty
overview-zoom value, and reject missing/nonstring fields, nonobject JSON and malformed JSON. The
controller still requires the official Google Maps logo and successfully credited viewport coverage.

Native raster cache tests live in `libs/map/map_tests/raster_tile_provider_tests.cpp`:

```sh
map_tests --filter='RasterTileProvider_.*(Ephemeral|Authenticated|Identity).*'
```

Those tests need the normal CMake-built `map_tests` target. UIKit presentation, renderer, CoreApi bridge,
rotation, and device integration require the iOS build/simulator and are not verified by the Foundation runner.

Google deployment configuration: `MikshatSatelliteController.googleClientProvider` supplies a runtime client.
The default reads the generated `MikshatServiceConfiguration.plist` app resource, built from the dedicated
`MIKSHAT_GOOGLE_IOS_API_KEY` variable. Only DEBUG builds can fall back to runtime `GOOGLE_API_KEY`.
The configured bundle identity always comes from the app's own Info.plist. Use a dedicated restricted
mobile key and verify the provider enforces the iOS restrictions for every endpoint. See
[service setup](../../../docs/MIKSHAT_SERVICE_SETUP_AR.md). Keys and session URLs must not be written
to UserDefaults or tracked source files.
The official session API is `/v1/createSession`; actual viewport attribution uses `/tile/v1/viewport`.
The unmodified bundled Google Maps logo's source is recorded alongside the resource.

The owner selected future rainfall forecasts only. There is no observed-history selector, archive client
or `MikshatRainManifestURL` requirement. Open-Meteo supplies 122 hourly slots; the timeline keeps the next
120 complete future source-hour intervals. Amounts remain in mm over the preceding hour ending at each
source timestamp. Missing amounts remain gaps, and mixed source-hour phases are rejected. Local dates
can span six calendar days or a DST boundary. Valid saved weather packs remain usable and may supply
shorter remaining coverage. Live mode samples a small local grid; these points do not claim detailed
national radar coverage between them.

Google offline-region downloading remains unavailable: an online Map Tiles session does not grant an
offline download licence. The four bundled offline MWM resources and legacy source resource are preserved.
