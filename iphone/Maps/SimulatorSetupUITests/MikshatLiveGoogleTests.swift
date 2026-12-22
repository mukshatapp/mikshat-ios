import XCTest
import UIKit
import Darwin

/// Explicit live-service verification, separate from the offline hosted suites.
/// Captures WindowServer pixels from the normal Release app, not a UIKit mock map.
final class MikshatLiveGoogleTests: XCTestCase {
  private let application = XCUIApplication(bundleIdentifier: "com.mikshat.maps")
  private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  private let metadataKeys: Set<String> = [
    "bundleIdentifier", "language", "testRendererDisabled", "rendererReady", "metalLayer", "windowAttached",
    "enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent", "copyrightEmpty",
    "viewport", "nativeZoom",
  ]
  private var phases: [[String: Any]] = []
  private var language = ""
  private var sourceHead = ""
  private var currentPhase = "application-foreground"
  private var verificationCompleted = false
  private var failureCaptured = false
  private var systemMapOpenConfirmed = false

  private enum VerificationError: Error { case waitDidNotComplete }

  @MainActor
  func testGoogleImageryChangesAndRestoresActualMetalMapPixels() throws {
    continueAfterFailure = false
    addTeardownBlock { [weak self] in
      await MainActor.run {
        guard let self else { return }
        // Assertion failures also reach this block. Capture while the real app
        // is still onscreen, then terminate even if writing evidence fails.
        defer { self.application.terminate() }
        if !self.verificationCompleted { try? self.captureFailure(phase: self.currentPhase) }
      }
    }
    #if !targetEnvironment(simulator)
    XCTFail("This opt-in test is limited to an isolated simulator")
    return
    #endif
    XCTAssertEqual(ProcessInfo.processInfo.environment["MIKSHAT_LIVE_GOOGLE_OPT_IN"], "1")
    language = ProcessInfo.processInfo.environment["MIKSHAT_LIVE_LANGUAGE"] ?? ""
    sourceHead = ProcessInfo.processInfo.environment["MIKSHAT_LIVE_SOURCE_HEAD"] ?? ""
    XCTAssertTrue(["ar", "en"].contains(language))
    XCTAssertNotNil(sourceHead.range(of: "^[a-f0-9]{40}$", options: .regularExpression))
    XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .phone)
    try writeManifest(completed: false)
    application.launchArguments = ["-MikshatLiveGoogleVerification", "-AppleLanguages", "(\(language))",
                                   "-AppleLocale", language == "ar" ? "ar_SA" : "en_US"]
    application.launch()
    try requireReady(application.wait(for: .runningForeground, timeout: 15), phase: "application-foreground")
    for identifier in ["subscription.close", "placePage.close"] {
      let close = application.buttons[identifier]
      if close.exists && close.isHittable { close.tap() }
    }
    let layers = application.buttons["map.layers"]
    currentPhase = "map-layers-ready"
    try requireReady(layers.waitForExistence(timeout: 30), phase: "map-layers-ready")
    XCTAssertTrue(layers.isHittable)
    let rendererMetadata = try waitForMetadata(phase: "map-renderer-ready") { values in
      values["rendererReady"] as? Bool == true && values["windowAttached"] as? Bool == true
    }
    try requireNormalRenderer(rendererMetadata)
    // SetViewportCenter requires an existing renderer. Once it is ready, the
    // runner responds once with simctl openurl through the ordinary map link.
    print("MIKSHAT_LIVE_GOOGLE_OPEN_MAP")
    fflush(nil)
    var baselineMetadata = try waitForMetadata(phase: "baseline-camera") { self.hasSaudiCamera($0) }
    let placeClose = application.buttons["placePage.close"]
    if placeClose.exists && placeClose.isHittable { placeClose.tap() }
    try requireNormalRenderer(baselineMetadata)
    XCTAssertEqual(baselineMetadata["enabled"] as? Bool, false)
    try requireSaudiCamera(baselineMetadata)
    let baseline = try stableBaseline()
    baselineMetadata = try metadata()
    try requireNormalRenderer(baselineMetadata)
    try requireSaudiCamera(baselineMetadata)
    let baselinePixels = try samples(baseline)
    try capture(baseline, phase: "before", metadata: baselineMetadata)

    try toggleGoogle(phase: "google-enable-menu-action")
    let enabledMetadata = try waitForMetadata(phase: "google-enabled-metadata") { values in
      values["enabled"] as? Bool == true && values["tilesEnabled"] as? Bool == true &&
        values["attributionCoversViewport"] as? Bool == true && values["logoVisible"] as? Bool == true &&
        values["copyrightPresent"] as? Bool == true
    }
    try requireNormalRenderer(enabledMetadata)
    try requireSameCamera(baselineMetadata, enabledMetadata)
    XCTAssertTrue(application.images["map.google.logo"].exists)
    _ = try waitForPixels(baselinePixels, changed: true, phase: "google-enabled-pixels")
    let actualEnabledMetadata = try metadata()
    try requireNormalRenderer(actualEnabledMetadata)
    for key in ["enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent"] {
      XCTAssertEqual(actualEnabledMetadata[key] as? Bool, true, key)
    }
    try requireSameCamera(baselineMetadata, actualEnabledMetadata)
    try requireCreditsAboveHomeNavigation(actualEnabledMetadata)
    let enabled = application.screenshot()
    XCTAssertGreaterThanOrEqual(changedFraction(baselinePixels, try samples(enabled)), 0.45)
    try capture(enabled, phase: "enabled", metadata: actualEnabledMetadata)

    try toggleGoogle(phase: "google-disable-menu-action")
    let disabledMetadata = try waitForMetadata(phase: "google-disabled-metadata") { values in
      values["enabled"] as? Bool == false && values["tilesEnabled"] as? Bool == false &&
        values["logoVisible"] as? Bool == false
    }
    try requireNormalRenderer(disabledMetadata)
    try requireSameCamera(baselineMetadata, disabledMetadata)
    let disabled = try waitForPixels(baselinePixels, changed: false, phase: "google-disabled-pixels")
    let actualDisabledMetadata = try metadata()
    try requireNormalRenderer(actualDisabledMetadata)
    XCTAssertEqual(actualDisabledMetadata["enabled"] as? Bool, false)
    XCTAssertEqual(actualDisabledMetadata["tilesEnabled"] as? Bool, false)
    XCTAssertEqual(actualDisabledMetadata["logoVisible"] as? Bool, false)
    try requireSameCamera(baselineMetadata, actualDisabledMetadata)
    try capture(disabled, phase: "disabled", metadata: actualDisabledMetadata)
    try writeManifest(completed: true)
    verificationCompleted = true
  }

  @MainActor
  private func metadata() throws -> [String: Any] {
    try XCTUnwrap(readMetadata(), "Expected bounded nonsecret renderer/controller metadata")
  }

  @MainActor
  private func readMetadata() -> [String: Any]? {
    let element = application.buttons["map.layers"]
    guard element.exists, let value = element.value as? String, value.utf8.count <= 4096,
          let result = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
          Set(result.keys) == metadataKeys,
          result["bundleIdentifier"] as? String == "com.mikshat.maps",
          let locale = result["language"] as? String, ["", "ar", "en"].contains(locale),
          let bounds = result["viewport"] as? [Double], bounds.isEmpty || bounds.count == 4,
          bounds.allSatisfy({ $0.isFinite && (-180...180).contains($0) }),
          let zoom = result["nativeZoom"] as? Double, zoom.isFinite, (0...30).contains(zoom) else { return nil }
    let booleans = metadataKeys.subtracting(["bundleIdentifier", "language", "viewport", "nativeZoom"])
    guard booleans.allSatisfy({ result[$0] is Bool }) else { return nil }
    return result
  }

  @MainActor
  private func waitForMetadata(phase: String, _ predicate: @escaping ([String: Any]) -> Bool) throws -> [String: Any] {
    currentPhase = phase
    let condition = NSPredicate { [weak self] _, _ in
      guard let self else { return false }
      if phase == "baseline-camera" { self.confirmMapOpenIfPresented() }
      guard let values = self.readMetadata() else { return false }
      return predicate(values)
    }
    let expectation = XCTNSPredicateExpectation(predicate: condition, object: nil)
    try requireCompleted(XCTWaiter.wait(for: [expectation], timeout: 45), phase: phase,
                         message: "The real renderer or live Google controller did not reach the required state")
    return try metadata()
  }

  @MainActor
  private func confirmMapOpenIfPresented() {
    guard !systemMapOpenConfirmed else { return }
    // The captured iOS dialog was exactly `Open in “Mikshat”?`. Accept only
    // that target-specific opening question (including localized equivalents)
    // with the two Open/Cancel actions. Never accept an arbitrary system alert.
    let titles: Set<String> = ["Open in \"Mikshat\"?", "فتح في \"Mikshat\"؟",
                               "هل تريد الفتح في \"Mikshat\"؟"]
    let openLabels = ["Open", "فتح"]
    let cancelLabels = ["Cancel", "إلغاء"]
    for owner in [springboard, application] {
      for alert in owner.alerts.allElementsBoundByIndex where alert.exists {
        let labels = [alert.label] + alert.staticTexts.allElementsBoundByIndex.map(\.label)
        let isMapOpen = labels.contains { text in
          let normalized = text.replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "«", with: "\"")
            .replacingOccurrences(of: "»", with: "\"")
          return titles.contains(normalized)
        }
        guard isMapOpen, alert.buttons.count == 2 else { continue }
        let open = alert.buttons.matching(NSPredicate(format: "label IN %@", openLabels as NSArray)).firstMatch
        let cancel = alert.buttons.matching(NSPredicate(format: "label IN %@", cancelLabels as NSArray)).firstMatch
        guard open.exists, cancel.exists, open.isHittable else { continue }
        systemMapOpenConfirmed = true
        open.tap()
        return
      }
    }
  }

  private func requireNormalRenderer(_ values: [String: Any]) throws {
    XCTAssertEqual(values["bundleIdentifier"] as? String, "com.mikshat.maps")
    XCTAssertEqual(values["language"] as? String, language)
    XCTAssertEqual(values["testRendererDisabled"] as? Bool, false)
    for key in ["rendererReady", "metalLayer", "windowAttached"] {
      XCTAssertEqual(values[key] as? Bool, true, key)
    }
  }

  private func requireSaudiCamera(_ values: [String: Any]) throws {
    let bounds = try XCTUnwrap(values["viewport"] as? [Double])
    XCTAssertEqual(bounds.count, 4)
    XCTAssertTrue(bounds.allSatisfy(\.isFinite))
    XCTAssertLessThanOrEqual(bounds[0], 24.7136)
    XCTAssertGreaterThanOrEqual(bounds[2], 24.7136)
    XCTAssertLessThanOrEqual(bounds[1], 46.6753)
    XCTAssertGreaterThanOrEqual(bounds[3], 46.6753)
    XCTAssertEqual(try XCTUnwrap(values["nativeZoom"] as? Double), 17, accuracy: 0.05)
  }

  private func hasSaudiCamera(_ values: [String: Any]) -> Bool {
    guard let bounds = values["viewport"] as? [Double], bounds.count == 4,
          bounds.allSatisfy(\.isFinite), let zoom = values["nativeZoom"] as? Double else { return false }
    return bounds[0] <= 24.7136 && bounds[2] >= 24.7136 && bounds[1] <= 46.6753 && bounds[3] >= 46.6753 &&
      abs(zoom - 17) <= 0.05
  }

  private func requireSameCamera(_ expected: [String: Any], _ actual: [String: Any]) throws {
    let first = try XCTUnwrap(expected["viewport"] as? [Double])
    let second = try XCTUnwrap(actual["viewport"] as? [Double])
    XCTAssertEqual(first.count, 4)
    XCTAssertEqual(second.count, 4)
    for (left, right) in zip(first, second) { XCTAssertEqual(left, right, accuracy: 0.0000001) }
    XCTAssertEqual(try XCTUnwrap(expected["nativeZoom"] as? Double),
                   try XCTUnwrap(actual["nativeZoom"] as? Double), accuracy: 0.000001)
  }

  @MainActor
  private func requireCreditsAboveHomeNavigation(_ values: [String: Any]) throws {
    let logo = application.images["map.google.logo"]
    XCTAssertTrue(logo.exists)
    var creditElements = [logo]
    if values["copyrightEmpty"] as? Bool == false {
      let copyright = application.staticTexts["map.google.copyright"]
      XCTAssertTrue(copyright.exists, "The provider's actual copyright text must remain accessible")
      creditElements.append(copyright)
    }
    for identifier in ["home.settings", "home.saveShare", "home.search", "home.record", "home.bookmarks"] {
      let button = application.buttons[identifier]
      XCTAssertTrue(button.exists, identifier)
      XCTAssertTrue(button.isHittable, identifier)
      XCTAssertFalse(button.frame.isEmpty, identifier)
      for element in creditElements {
        XCTAssertFalse(element.frame.isEmpty)
        XCTAssertTrue(application.frame.contains(element.frame), "Provider credits must stay on the actual app screen")
        XCTAssertLessThanOrEqual(element.frame.maxY, button.frame.minY,
                                 "Provider credits must be above the complete home controls, including the raised search circle")
      }
    }
  }

  @MainActor
  private func toggleGoogle(phase: String) throws {
    currentPhase = phase
    let layers = application.buttons["map.layers"]
    XCTAssertTrue(layers.isHittable)
    layers.tap()
    let title = language == "ar" ? "جوجل إيرث" : "Google Earth"
    let action = application.buttons.matching(NSPredicate(
      format: "identifier == %@ OR label == %@", "map.google.satellite", title)).firstMatch
    try requireReady(action.waitForExistence(timeout: 5), phase: phase)
    XCTAssertTrue(action.isHittable)
    action.tap()
  }

  @MainActor
  private func stableBaseline() throws -> XCUIScreenshot {
    currentPhase = "baseline-pixels-stable"
    var previous: [UInt8]?
    var previousCamera: [Double]?
    var stableFrames = 0
    var candidate: XCUIScreenshot?
    let condition = NSPredicate { [weak self] _, _ in
      guard let self, let state = self.readMetadata(), self.hasSaudiCamera(state),
            state["rendererReady"] as? Bool == true,
            let camera = state["viewport"] as? [Double] else { return false }
      let screenshot = self.application.screenshot()
      guard let pixels = try? self.samples(screenshot) else { return false }
      if let previous, let previousCamera, self.changedFraction(previous, pixels) <= 0.01,
         zip(previousCamera, camera).allSatisfy({ abs($0.0 - $0.1) <= 0.0000001 }) {
        stableFrames += 1
      } else {
        stableFrames = 0
      }
      previous = pixels
      previousCamera = camera
      if stableFrames >= 3 {
        candidate = screenshot
        return true
      }
      return false
    }
    let expectation = XCTNSPredicateExpectation(predicate: condition, object: nil)
    try requireCompleted(XCTWaiter.wait(for: [expectation], timeout: 20), phase: "baseline-pixels-stable",
                         message: "The fixed-camera native map did not stabilize across consecutive screen captures")
    return try XCTUnwrap(candidate)
  }

  @MainActor
  private func waitForPixels(_ baseline: [UInt8], changed: Bool, phase: String) throws -> XCUIScreenshot {
    currentPhase = phase
    var candidate: XCUIScreenshot?
    let condition = NSPredicate { [weak self] _, _ in
      guard let self else { return false }
      let screenshot = self.application.screenshot()
      guard let current = try? self.samples(screenshot) else { return false }
      let fraction = self.changedFraction(baseline, current)
      if changed ? fraction >= 0.45 : fraction <= 0.08 {
        candidate = screenshot
        return true
      }
      return false
    }
    let expectation = XCTNSPredicateExpectation(predicate: condition, object: nil)
    try requireCompleted(XCTWaiter.wait(for: [expectation], timeout: 45), phase: phase,
                         message: "Actual map pixels did not change, or did not restore after disabling Google")
    return try XCTUnwrap(candidate)
  }

  private func samples(_ screenshot: XCUIScreenshot) throws -> [UInt8] {
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let crop = CGRect(x: CGFloat(image.width) * 0.2, y: CGFloat(image.height) * 0.3,
                      width: CGFloat(image.width) * 0.6, height: CGFloat(image.height) * 0.4)
    let region = try XCTUnwrap(image.cropping(to: crop))
    var result = [UInt8](repeating: 0, count: 32 * 32 * 4)
    try result.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 32, height: 32,
                                           bitsPerComponent: 8, bytesPerRow: 32 * 4,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.interpolationQuality = .none
      context.draw(region, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    return result
  }

  private func changedFraction(_ before: [UInt8], _ after: [UInt8]) -> Double {
    guard before.count == after.count, !before.isEmpty else { return 0 }
    var changed = 0
    for index in stride(from: 0, to: before.count, by: 4) {
      let difference = (0..<3).reduce(0) { $0 + abs(Int(before[index + $1]) - Int(after[index + $1])) }
      if difference >= 75 { changed += 1 }
    }
    return Double(changed) / Double(before.count / 4)
  }

  @MainActor
  private func requireReady(_ ready: Bool, phase: String) throws {
    // Diagnostic I/O must never replace the actual wait assertion below.
    if !ready { try? captureFailure(phase: phase) }
    XCTAssertTrue(ready, "Live Google UI wait did not complete [\(phase)]")
    guard ready else { throw VerificationError.waitDidNotComplete }
  }

  @MainActor
  private func requireCompleted(_ result: XCTWaiter.Result, phase: String, message: String) throws {
    if result != .completed { try? captureFailure(phase: phase) }
    XCTAssertEqual(result, .completed, message + " [" + phase + "]")
    guard result == .completed else { throw VerificationError.waitDidNotComplete }
  }

  @MainActor
  private func captureFailure(phase: String) throws {
    guard !failureCaptured else { return }
    // Failure evidence comes from the actual display and the same bounded facts
    // as the success gate. Never export the accessibility tree, text errors,
    // request URLs, credentials or session objects.
    let screenshot = XCUIScreen.main.screenshot()
    let state = readMetadata()
    let capturedAt = Date().timeIntervalSince1970
    let name = "google-failure.png"
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let destination = documents.appendingPathComponent("MikshatLiveGoogleEvidence", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try screenshot.pngRepresentation.write(to: destination.appendingPathComponent(name), options: .atomic)
    let result: [String: Any] = [
      "schemaVersion": 1,
      "sourceHead": sourceHead,
      "case": "MikshatLiveGoogleTests.testGoogleImageryChangesAndRestoresActualMetalMapPixels",
      "language": language,
      "runtimeVersion": UIDevice.current.systemVersion,
      "deviceModel": UIDevice.current.model,
      "completed": false,
      "phase": phase,
      "capturedAt": capturedAt,
      "file": name,
      "state": state.map { $0 as Any } ?? NSNull(),
    ]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
      .write(to: destination.appendingPathComponent("native-failure.json"), options: .atomic)
    failureCaptured = true
  }

  private func directory() throws -> URL {
    let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
    let result = documents.appendingPathComponent("MikshatLiveGoogleEvidence", isDirectory: true)
    try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
    return result
  }

  @MainActor
  private func capture(_ screenshot: XCUIScreenshot, phase: String, metadata: [String: Any]) throws {
    let name = "google-" + phase + ".png"
    try screenshot.pngRepresentation.write(to: directory().appendingPathComponent(name), options: .atomic)
    phases.append(["phase": phase, "file": name, "capturedAt": Date().timeIntervalSince1970, "state": metadata])
    try writeManifest(completed: false)
  }

  @MainActor
  private func writeManifest(completed: Bool) throws {
    let result: [String: Any] = [
      "schemaVersion": 1,
      "sourceHead": sourceHead,
      "case": "MikshatLiveGoogleTests.testGoogleImageryChangesAndRestoresActualMetalMapPixels",
      "completed": completed,
      "language": language,
      "runtimeVersion": UIDevice.current.systemVersion,
      "deviceModel": UIDevice.current.model,
      "phases": phases,
      "scope": "Actual Release app, live Google controller and active Metal simulator screen pixels; not a physical iPhone",
    ]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
      .write(to: directory().appendingPathComponent("manifest.json"), options: .atomic)
  }
}
