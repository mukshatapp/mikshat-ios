import XCTest
import UIKit
import Darwin

/// Explicit live-service verification, separate from the offline hosted suites.
/// Captures WindowServer pixels from the normal Release app, not a UIKit mock map.
final class MikshatLiveGoogleTests: XCTestCase {
  private let application = XCUIApplication(bundleIdentifier: "com.mikshat.maps")
  private let metadataKeys: Set<String> = [
    "bundleIdentifier", "language", "testRendererDisabled", "rendererReady", "metalLayer", "windowAttached",
    "enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent", "copyrightEmpty",
    "viewport", "nativeZoom",
  ]
  private var phases: [[String: Any]] = []
  private var language = ""
  private var sourceHead = ""

  @MainActor
  func testGoogleImageryChangesAndRestoresActualMetalMapPixels() throws {
    continueAfterFailure = false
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
    defer { application.terminate() }
    XCTAssertTrue(application.wait(for: .runningForeground, timeout: 15))
    // The runner responds once with simctl openurl using the ordinary registered map link.
    print("MIKSHAT_LIVE_GOOGLE_OPEN_MAP")
    fflush(nil)
    for identifier in ["subscription.close", "placePage.close"] {
      let close = application.buttons[identifier]
      if close.exists && close.isHittable { close.tap() }
    }
    let layers = application.buttons["map.layers"]
    XCTAssertTrue(layers.waitForExistence(timeout: 30))
    XCTAssertTrue(layers.isHittable)
    var baselineMetadata = try waitForMetadata { values in
      values["rendererReady"] as? Bool == true && values["windowAttached"] as? Bool == true &&
        self.hasSaudiCamera(values)
    }
    let placeClose = application.buttons["placePage.close"]
    if placeClose.exists && placeClose.isHittable { placeClose.tap() }
    baselineMetadata = try waitForMetadata { self.hasSaudiCamera($0) }
    try requireNormalRenderer(baselineMetadata)
    XCTAssertEqual(baselineMetadata["enabled"] as? Bool, false)
    try requireSaudiCamera(baselineMetadata)
    let baseline = try stableBaseline()
    baselineMetadata = try metadata()
    try requireNormalRenderer(baselineMetadata)
    try requireSaudiCamera(baselineMetadata)
    let baselinePixels = try samples(baseline)
    try capture(baseline, phase: "before", metadata: baselineMetadata)

    try toggleGoogle()
    let enabledMetadata = try waitForMetadata { values in
      values["enabled"] as? Bool == true && values["tilesEnabled"] as? Bool == true &&
        values["attributionCoversViewport"] as? Bool == true && values["logoVisible"] as? Bool == true &&
        values["copyrightPresent"] as? Bool == true
    }
    try requireNormalRenderer(enabledMetadata)
    try requireSameCamera(baselineMetadata, enabledMetadata)
    XCTAssertTrue(application.images["map.google.logo"].exists)
    let enabled = try waitForPixels(baselinePixels, changed: true)
    let actualEnabledMetadata = try metadata()
    try requireNormalRenderer(actualEnabledMetadata)
    for key in ["enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent"] {
      XCTAssertEqual(actualEnabledMetadata[key] as? Bool, true, key)
    }
    try requireSameCamera(baselineMetadata, actualEnabledMetadata)
    try capture(enabled, phase: "enabled", metadata: actualEnabledMetadata)

    try toggleGoogle()
    let disabledMetadata = try waitForMetadata { values in
      values["enabled"] as? Bool == false && values["tilesEnabled"] as? Bool == false &&
        values["logoVisible"] as? Bool == false
    }
    try requireNormalRenderer(disabledMetadata)
    try requireSameCamera(baselineMetadata, disabledMetadata)
    let disabled = try waitForPixels(baselinePixels, changed: false)
    let actualDisabledMetadata = try metadata()
    try requireNormalRenderer(actualDisabledMetadata)
    XCTAssertEqual(actualDisabledMetadata["enabled"] as? Bool, false)
    XCTAssertEqual(actualDisabledMetadata["tilesEnabled"] as? Bool, false)
    XCTAssertEqual(actualDisabledMetadata["logoVisible"] as? Bool, false)
    try requireSameCamera(baselineMetadata, actualDisabledMetadata)
    try capture(disabled, phase: "disabled", metadata: actualDisabledMetadata)
    try writeManifest(completed: true)
  }

  @MainActor
  private func metadata() throws -> [String: Any] {
    let value = try XCTUnwrap(application.buttons["map.layers"].value as? String)
    XCTAssertLessThanOrEqual(value.utf8.count, 4096)
    let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    XCTAssertEqual(Set(result.keys), metadataKeys)
    return result
  }

  @MainActor
  private func waitForMetadata(_ predicate: @escaping ([String: Any]) -> Bool) throws -> [String: Any] {
    let condition = NSPredicate { [weak self] _, _ in
      guard let self, let values = try? self.metadata() else { return false }
      return predicate(values)
    }
    let expectation = XCTNSPredicateExpectation(predicate: condition, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 45), .completed,
                   "The real renderer or live Google controller did not reach the required state")
    return try metadata()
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
  private func toggleGoogle() throws {
    let layers = application.buttons["map.layers"]
    XCTAssertTrue(layers.isHittable)
    layers.tap()
    let title = language == "ar" ? "جوجل إيرث" : "Google Earth"
    let action = application.buttons.matching(NSPredicate(
      format: "identifier == %@ OR label == %@", "map.google.satellite", title)).firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 5))
    XCTAssertTrue(action.isHittable)
    action.tap()
  }

  @MainActor
  private func stableBaseline() throws -> XCUIScreenshot {
    var previous: [UInt8]?
    var previousCamera: [Double]?
    var stableFrames = 0
    var candidate: XCUIScreenshot?
    let condition = NSPredicate { [weak self] _, _ in
      guard let self, let state = try? self.metadata(), self.hasSaudiCamera(state),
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
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 20), .completed,
                   "The fixed-camera native map did not stabilize across consecutive screen captures")
    return try XCTUnwrap(candidate)
  }

  @MainActor
  private func waitForPixels(_ baseline: [UInt8], changed: Bool) throws -> XCUIScreenshot {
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
    XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 45), .completed,
                   "Actual map pixels did not change, or did not restore after disabling Google")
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
