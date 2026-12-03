# iOS validation and TestFlight builds

The GitHub and Codemagic configuration follows the previously working
`44b1d8c882a16ea11a494aa51ea7445d2595aa13` workflow, with application and widget
version 4.6.24 retained. Application code, the selected-place compass preview,
CarPlay changes, simulator startup recovery, and canonical-path test fixes are
preserved.

## GitHub application checks

Every push to `feature/carplay-controls` runs **Mikshat CarPlay native
validation** and **Mikshat outdoor native OpenGL rendering**. The former checks
CarPlay SDK actions, weather UIKit, map-core regressions, and the Arabic and
English application suites. The latter checks native map rendering.

The application runner discovers the current test methods from source, including
all twelve responsive compass cases. The current inventory is 335 cases per
language. A configuration rollback does not replace these tests with older
application code or establish that their failures have been fixed.

Before starting a distribution build, check that the latest GitHub checks for
the intended commit have succeeded. Codemagic runs independently and does not
query GitHub check results or require a GitHub read token. Its native validation
is additional coverage; it does not execute the 335-case application suites.

## Codemagic distribution

Select branch `feature/carplay-controls` and the intended commit, then choose
`mikshat-ios-testflight`, displayed as **Mikshat iOS - signed IPA (manual
distribution)**. The simulator-only and selected-point diagnostics workflows
remain available for their original purposes.

The distribution workflow prepares the application resources, checks the CarPlay
provisioning profile and Metal toolchain, and runs the original **Verify Arabic
and English features before TestFlight upload** step. Its current runner builds
the phone/tablet products and requires all 146 executions: 37 Arabic phone,
37 English phone, 36 Arabic tablet and 36 English tablet. It then runs all three
vehicle-routing cases with active Metal. An incomplete or failed check stops the
workflow before signing and archive.

After validation, the workflow applies the same distribution profiles, allocates
a fresh build number, synchronizes application/widget versions, archives a fresh
Release IPA, and verifies its versions, signature and CarPlay entitlements. Only
a validated IPA is collected for the existing TestFlight publisher. Public App
Store submission remains disabled; version 4.6.23 already submitted to Apple is
not changed by this configuration.

The exact-commit API approval step and the alternative Codemagic-verification
workflow are no longer used. Their helper scripts remain available in the
repository but are not called by the restored distribution workflow.

## Evidence and simulator startup

Native summaries, rotation diagnostics, vehicle coverage, build logs, signing
reports and dSYMs remain workflow artifacts. Restored GitHub compiler objects
are build inputs, never a substitute for successful execution evidence.

The current startup helper retains bounded boot recovery, isolated device
cleanup, and per-attempt logs. The phone/tablet runner's default full-execution
mode remains compatible with the original Codemagic command. Native iOS builds,
UIKit execution, active Metal and connected physical CarPlay behavior require
the corresponding macOS or device environment; local Python checks alone do
not establish those results.
