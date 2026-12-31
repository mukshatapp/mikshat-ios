# Field feature verification

Run `bash mikshat/tests/field-features/run.sh` with Swift available. The first
executable checks all 50 supplied Android prayer/calendar/Qibla vectors and 20 wind
vectors, plus seasonal metadata, exclusion thresholds, connected cells and recorded
NASA capabilities. The second executable checks streaming SHA-256, SQLite integrity,
policy metadata and preservation of the previous file after a bad download.

These SQLite fixtures are transport tests, not a production seasonal package or a
proof of compatibility with the unpublished server delivery.

macOS uses system SQLite and CryptoKit. Optional Linux execution uses the installed
SQLite library/development headers and OpenSSL EVP. `MIKSHAT_TEST_SQLITE_INCLUDE`
and `MIKSHAT_TEST_SQLITE_LIB` may select user-local header/linker directories.
The Linux shims do not add a dependency to the iPhone application.

Native verification is the manual Codemagic workflow `mikshat-ios-field-validation`.
It builds the actual OMaps app and retains the existing Arabic/English phone/tablet
regression cases, adds six field-feature XCTest cases and requires 28 genuine
UIKit component captures per profile. The runner checks image dimensions and writes
a manifest; it fails if images are missing. Component resize captures do not prove
physical iPhone rotation, heading sensors, Metal pixels or live seasonal observations.

The supplied illustrations are never used as test output. Signed distribution and
TestFlight/App Store publishing are outside this validation workflow.

The separate `mikshat-ios-testflight` distribution workflow now runs the same
calculation/package suite, capture-evidence tests and native extension before its
existing active-Metal vehicle checks, signing and archive. It requires 170 native
executions (43 per phone locale, 42 per tablet locale) and all 112 component images.
Its diagnostics ZIP includes the profile logs, manifests and captures. A successful
pending-source view does not establish live seasonal data or complete its reader,
map, search and offline integration. Public App Store submission remains disabled.


Published seasonal source acceptance (2026-12-31): the production reader now
validates the public V3 online descriptor,13 regional manifests, gzip/SHA256
bounds, global EPSG6933 membership, JSON-fragment SQLite metadata, capture-age
limits, mean density and connected area. The checked-in compressed index is a
dated protocol regression fixture; it is never shipped as a live observation.
Use MIKSHAT_SEASONAL_READBACK for optional validation of the actual downloaded
SA-09 package. Source observations are experimental, not field validated.

The signed native gate now adds two cases per profile: actual iOS URLSession
online tiles/search with four real UIKit search captures, and an optional
regional install followed by search/tile reads with network use disabled.
Expected inventory:45phoneAR/45phoneEN/44tabletAR/44tabletEN =178 invocations,
with32 component PNGs per profile (128 total), plus the existing three
active-Metal vehicle cases. Physical GPS, compass and map-overlay alignment
remain device acceptance checks; component captures alone do not prove them.
