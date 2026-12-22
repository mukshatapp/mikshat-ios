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
validity and attribution coverage reuse, observed history cutoff and missing periods, invalid/duplicate feed
frames, refusal to present model data as observed radar, and forecast amount/interval/day semantics.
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

Observed radar is unavailable until a provider with the required Saudi coverage/archive is configured.
Set the optional `MikshatRainManifestURL` configuration to an HTTPS version-1 feed. The feed has an
`attribution` string and `frames`; each frame contains `id`, ISO-8601 `intervalStart`/`intervalEnd`, `source`,
`product: "observedRate"`, and actual `cells`. Each cell supplies `coordinate` (`latitude`, `longitude`),
`value` in mm/h, optional `probabilityPercent`, and `halfSizeMeters`. No missing frame is synthesized.
The current renderer supports actual cells, not an unconfigured third-party raster-tile feed.

The five-day forecast uses Open-Meteo hourly model amounts, in mm over the preceding hour ending at the
timestamp. It prefers valid manually saved weather-region forecasts when available; live mode samples a
small local grid. These points do not claim detailed radar coverage between them.

Google offline-region downloading remains unavailable: an online Map Tiles session does not grant an
offline download licence. The four bundled offline MWM resources and legacy source resource are preserved.
