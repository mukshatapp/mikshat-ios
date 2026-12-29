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
regression cases, adds four field-feature XCTest cases and requires eight genuine
UIKit component captures per profile. The runner checks image dimensions and writes
a manifest; it fails if images are missing. Component resize captures do not prove
physical iPhone rotation, heading sensors, Metal pixels or live seasonal observations.

The supplied illustrations are never used as test output. Signed distribution and
TestFlight/App Store publishing are outside this validation workflow.
