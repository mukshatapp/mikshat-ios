# Verified TestFlight builds

Full verification runs on GitHub Actions for every push to
`feature/carplay-controls`. For another branch, manually run **Mikshat CarPlay
native validation** and **Mikshat outdoor native OpenGL rendering** at that commit.

The required checks are listed in `verify_tested_commit.py`. They include the
existing Arabic and English CarPlay/application suites, SDK/weather/map/GPU
checks, and **Pre-upload iOS phone/tablet and vehicle regressions**. The latter
builds the simulator application once, runs 37 Arabic-phone, 37 English-phone,
36 Arabic-tablet and 36 English-tablet executions, then the 3 active-Metal
vehicle cases. Each phase is a separate Actions step. Every profile is still
required, including when an earlier profile fails.

After all checks succeed, start Codemagic workflow
`mikshat-ios-testflight`, displayed as **Mikshat iOS - TestFlight (verified
commit)**, selecting the same immutable commit. Its first step queries GitHub:
it requires all seven successful checks from the expected Actions workflows and
the exact checked-out SHA. Missing, running, failed, cancelled or skipped checks,
an API error, or an older successful run superseded by a new run block upload.
Wait for validation and restart the same commit; do not bypass the gate.
`GITHUB_READ_TOKEN` is an optional secret for read access/API quota. It is never
written into the receipt or timing artifacts.

Codemagic no longer repeats the simulator tests. It still prepares resources,
checks signing profiles, sets synchronized app/widget versions and the next
build number, archives a fresh Release IPA, and verifies its versions and
CarPlay signature/entitlements before its existing TestFlight publisher runs.
This change does not publish to the public App Store.

## Cache and diagnostics

Debug simulator objects and Release device objects use separate cache paths.
The timestamp helper checks Xcode, SDK, architecture, configuration and workspace
compatibility, then restores timestamps only for unchanged content. Missing or
incompatible metadata causes a rebuild. Cached objects and local JSON receipts
never certify test success. Xcode still builds the current sources; no built app
is substituted for a build command.

Native runners keep test logs and result bundles. Automatic Xcode test diagnostic
collection is disabled; the rotation runner collects additional heavy diagnostics
only after a failure. Assertions and case inventories are unchanged.

Simulator startup waits up to 300 seconds and permits one recovery attempt using
a new isolated device. Only devices created by that startup attempt are cleaned
up. No global simulator shutdown or service restart is performed. Each output
root retains `simulator-boot/` command logs and startup results, including failed
attempts; exhausting both attempts blocks native tests and distribution.

## Comparing elapsed time

Use the same machine class and compare a later small app change after the first
cache-populating run. Record the commit, Codemagic build ID, cache restore result,
first gate duration, archive duration, and total build duration. Codemagic exports
`build/ci-timings/steps.jsonl` and `build/tested-commit/receipt.json`; the native
Actions artifact `mikshat-pre-upload-native-ios27` includes per-profile timings.
Keep full verification elapsed time separate from the signed build/dispatch
time. Queueing, an empty/evicted cache, Xcode changes and Apple processing can
change the result. No fixed time saving is claimed before this comparison.
