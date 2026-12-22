# Opt-in live Google app verification

The manual Codemagic workflow ID is **`mikshat-ios-live-google-simulator`**. It imports only
the dedicated **`mikshat-live-imagery`** group containing `MIKSHAT_GOOGLE_IOS_API_KEY`.
Provision this group through the authorized secret-management path; never put its value in YAML,
commands, source, artifacts or a message. This workflow has no signing, TestFlight or publishing step.

The workflow builds the normal **Release** app for an isolated iPhone16 / iOS27.0 simulator.
Its actual identity remains `com.mikshat.maps`; it does not impersonate this identity from a Debug host.
The separate standalone UI-test target leaves the ordinary36-class/392-case suites unchanged.
The build selects arm64 for its M2 host. Metal preparation requires both SDK compiler probes and
the real `shaders_metal` target through Xcode, including a fresh compiled library. Recovery outcomes
are retained without exporting the component tool's raw commands or streams.
Mobile configuration uses an exact declared staging file before atomic replacement into the app.
Bounded diagnostics retain their stage and known configuration filenames, hiding random paths and credentials.

The app launches normally, with Drape/Metal enabled. The runner grants location on its owned simulator
and responds to one test marker by opening the registered `om://map` link for a fixed Riyadh viewport,
after the UI test confirms that the map renderer, window and layers control are ready.
Within the existing camera wait, it accepts the normal iOS opening confirmation once only when
the complete question names Mikshat and the alert has exactly the Open/Cancel actions.
The single-point URL's native zoom is17. The UI test closes optional subscription/place-page UI,
requires the active renderer and stable baseline pixels, uses the real layers menu to enable Google,
requires actual viewport attribution coverage and the unmodified Google Maps logo, then disables Google.
The same UI case checks that the actual logo and nonempty provider copyright sit above all five home
navigation buttons, including the raised search circle, and that those buttons remain hittable. Credits
follow the real navigation anchors as layout changes; the enabled capture is taken after these checks
and must independently satisfy the existing pixel-change gate.

Three **WindowServer screenshots** are collected: before, enabled and disabled. A bounded PNG checker
requires meaningful textured changes in the central map crop and restoration after disabling imagery.
The manifest also requires an unchanged actual camera, normal renderer mode, real production identity,
matching source SHA/locale/runtime and exact XCTest case completion without skips or failures.
HTTP success, a nonblank PNG, or renderer readiness alone cannot pass this gate.

Only the three whitelisted verification screenshots and schema-validated nonsecret JSON enter
`build/live-google-evidence` on success. An incomplete UI case can also export one real failure screenshot
and a closed diagnostic record containing the phase and optional nonsecret renderer state. This optional
evidence cannot pass the native/pixel gates or replace the original failure. Raw Xcode output is consumed in memory. The owned temporary app,
DerivedData, result bundles and simulator are removed after collection. No authenticated tile files,
session strings, app bundles, raw logs or result bundles are artifacts.

The resulting screenshots still require **visual inspection** before claiming satellite content is
correct. Automated checks establish fixed-camera image change/reversal through the actual app and
renderer; they do not identify the imagery vendor from pixels or prove a physical iPhone.

Spring/water observations are deliberately outside this run: they need a ready real feed and eligible
evaluated data. This workflow does not substitute fixtures, activate providers, or upgrade confidence.
It also does not verify Google restriction enforcement; check that separately with correct/incorrect
and missing identities after confirming the actual key's console configuration.

Pure local harness checks (no provider, Xcode, simulator or secret calls):

```sh
python3 -m unittest discover -s mikshat/tests/live-google -p 'test_*.py'
```
