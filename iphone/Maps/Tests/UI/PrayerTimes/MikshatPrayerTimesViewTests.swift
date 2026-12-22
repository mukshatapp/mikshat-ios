@testable import Organic_Maps__Debug_
import XCTest
import UIKit
import CoreLocation

final class MikshatPrayerTimesViewTests: XCTestCase {
  @MainActor
  func testPrayerPanelIsConfinedToQiblaAndDoesNotChangeOtherCompasses() throws {
    let qibla = MikshatCompassViewController(target: nil, name: L("mikshat_qibla"))
    qibla.loadViewIfNeeded()
    XCTAssertNotNil(find("mikshat.qibla.prayers", in: qibla.view))
    let general = MikshatCompassViewController(target: nil, name: L("mikshat_heading"), general: true)
    general.loadViewIfNeeded()
    XCTAssertNil(find("mikshat.qibla.prayers", in: general.view))
    let preview = MikshatCompassViewController(target: CLLocationCoordinate2D(latitude: 25, longitude: 46), name: "Test", previewOnly: true)
    preview.loadViewIfNeeded()
    XCTAssertNil(find("mikshat.qibla.prayers", in: preview.view))
  }

  @MainActor
  func testStationaryFixImmediatelyRendersNextPrayerWithoutHeading() throws {
    let qibla = MikshatCompassViewController(target: nil, name: L("mikshat_qibla"))
    qibla.loadViewIfNeeded()
    let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753),
                              altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                              course: -1, speed: 0, timestamp: Date())
    qibla.updateReadings(position: location, reading: (nil, false))
    let countdown = try XCTUnwrap(find("mikshat.qibla.prayerCountdown", in: qibla.view) as? UILabel)
    XCTAssertNotEqual(countdown.text, "—")
    XCTAssertEqual(countdown.text?.components(separatedBy: ":").count, 3)
    let title = try XCTUnwrap(find("mikshat.qibla.nextPrayer", in: qibla.view) as? UILabel)
    XCTAssertFalse(title.text?.isEmpty ?? true)
  }

  @MainActor
  func testTodayExpandsIntoExactlyFivePrayersAndFoldsAgain() throws {
    let panel = MikshatPrayerTimesView()
    panel.update(latitude: 24.7136, longitude: 46.6753, isCached: false)
    let button = try XCTUnwrap(find("mikshat.qibla.prayerToday", in: panel) as? UIButton)
    let table = try XCTUnwrap(find("mikshat.qibla.prayerTable", in: panel) as? UIStackView)
    XCTAssertTrue(table.isHidden)
    button.sendActions(for: .touchUpInside)
    XCTAssertFalse(table.isHidden)
    XCTAssertEqual(table.arrangedSubviews.count, 5)
    XCTAssertEqual(table.arrangedSubviews.map(\.accessibilityIdentifier), MikshatPrayer.allCases.map { "mikshat.qibla.prayer." + $0.rawValue })
    button.sendActions(for: .touchUpInside)
    XCTAssertTrue(table.isHidden)
  }

  @MainActor
  func testMissingAndCachedLocationsAreExplicitAndMethodPreferenceIsRead() throws {
    let key = MikshatPrayerTimesView.methodPreference
    let previous = UserDefaults.standard.object(forKey: key)
    defer {
      if let previous { UserDefaults.standard.set(previous, forKey: key) }
      else { UserDefaults.standard.removeObject(forKey: key) }
    }
    let panel = MikshatPrayerTimesView()
    let title = try XCTUnwrap(find("mikshat.qibla.nextPrayer", in: panel) as? UILabel)
    XCTAssertEqual(title.text, L("mikshat_prayer_location_required"))
    UserDefaults.standard.set(MikshatPrayerMethod.karachi.rawValue, forKey: key)
    panel.update(latitude: 24.7136, longitude: 46.6753, isCached: true)
    let source = try XCTUnwrap(find("mikshat.qibla.prayerSource", in: panel) as? UILabel)
    XCTAssertTrue(source.text?.contains(L("mikshat_cached_location")) == true)
    let method = try XCTUnwrap(find("mikshat.qibla.prayerMethod", in: panel) as? UIButton)
    XCTAssertEqual(method.configuration?.title, L(MikshatPrayerMethod.karachi.localizationKey))
    panel.update(latitude: nil, longitude: nil, isCached: false)
    XCTAssertEqual(title.text, L("mikshat_prayer_location_required"))
    XCTAssertEqual((find("mikshat.qibla.prayerCountdown", in: panel) as? UILabel)?.text, "—")
  }

  @MainActor
  func testExpandedQiblaRemainsScrollableInCompactAndLandscapeViewports() throws {
    for size in [CGSize(width: 320, height: 568), CGSize(width: 568, height: 320), CGSize(width: 768, height: 1024)] {
      let qibla = MikshatCompassViewController(target: nil, name: L("mikshat_qibla"))
      qibla.loadViewIfNeeded()
      qibla.view.frame = CGRect(origin: .zero, size: size)
      qibla.view.layoutIfNeeded()
      let button = try XCTUnwrap(find("mikshat.qibla.prayerToday", in: qibla.view) as? UIButton)
      button.sendActions(for: .touchUpInside)
      qibla.view.layoutIfNeeded()
      let scroll = try XCTUnwrap(find("mikshat.compass.scroll", in: qibla.view) as? UIScrollView)
      let panel = try XCTUnwrap(find("mikshat.qibla.prayers", in: qibla.view))
      XCTAssertTrue(scroll.isScrollEnabled)
      XCTAssertGreaterThan(panel.bounds.width, 0)
      XCTAssertGreaterThanOrEqual(scroll.contentSize.height, scroll.bounds.height - 1)
      XCTAssertFalse(panel.hasAmbiguousLayout)
    }
  }

  @MainActor
  func testWeatherStripPreferencePersistsAndPhysicalArrowDoesNotMirrorInRTL() async throws {
    let key = MikshatWeatherStrip.visibilityPreference
    let previous = UserDefaults.standard.object(forKey: key)
    defer {
      if let previous { UserDefaults.standard.set(previous, forKey: key) }
      else { UserDefaults.standard.removeObject(forKey: key) }
    }
    let parent = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    parent.semanticContentAttribute = .forceRightToLeft
    UserDefaults.standard.set(false, forKey: key)
    MikshatWeatherStrip.install(in: parent)
    MikshatWeatherStrip.install(in: parent)
    let strip = try XCTUnwrap(find("mikshat.weatherStrip", in: parent) as? UIStackView)
    XCTAssertTrue(strip.isHidden)
    UserDefaults.standard.set(true, forKey: key)
    MikshatWeatherStrip.install(in: parent)
    XCTAssertFalse(strip.isHidden)
    XCTAssertEqual(strip.effectiveUserInterfaceLayoutDirection, .leftToRight)
    XCTAssertEqual(strip.arrangedSubviews.count, 3, "Only temperature, wind speed, and direction belong in the thin strip")
    XCTAssertEqual(parent.subviews.filter { $0 is MikshatWeatherStrip }.count, 1, "Reinstallation must not duplicate the strip")

    let map = try XCTUnwrap(MapViewController.shared())
    map.loadViewIfNeeded()
    let window = try XCTUnwrap(MapsAppDelegate.theApp().window)
    window.makeKeyAndVisible()
    let attachedStrip = try XCTUnwrap(find("mikshat.weatherStrip", in: map.view))
    // Making the window visible can precede UIKit's foreground activation.
    let foreground = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      UIApplication.shared.applicationState == .active && window.isKeyWindow && !window.isHidden
        && attachedStrip.window === window
    }, object: nil)
    let activation = await XCTWaiter.fulfillment(of: [foreground], timeout: 20)
    if activation != .completed {
      let state: [String: Any] = [
        "applicationState": UIApplication.shared.applicationState.rawValue,
        "locationAuthorization": CLLocationManager().authorizationStatus.rawValue,
        "windowKey": window.isKeyWindow, "windowHidden": window.isHidden,
        "stripAttached": attachedStrip.window === window,
        "sceneStates": UIApplication.shared.connectedScenes.map { $0.activationState.rawValue }.sorted(),
      ]
      if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]),
         let text = String(data: data, encoding: .utf8) {
        print("MIKSHAT_WEATHER_STRIP_HOST " + text)
      }
    }
    XCTAssertEqual(activation, .completed, "The real map window must become active before testing its weather strip")
    XCTAssertTrue(attachedStrip.window === window)
    XCTAssertEqual(UIApplication.shared.applicationState, .active)
    UserDefaults.standard.set(false, forKey: key)
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
    XCTAssertTrue(attachedStrip.isHidden, "Main-thread preferences must still apply synchronously")
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        XCTAssertFalse(Thread.isMainThread)
        UserDefaults.standard.set(true, forKey: key)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        // Run after the notification's main-queue update without blocking UIKit.
        DispatchQueue.main.async { continuation.resume() }
      }
    }
    XCTAssertFalse(attachedStrip.isHidden, "Background defaults changes must update the real map strip")
    XCTAssertTrue(attachedStrip.window === window)
  }

  @MainActor
  private func find(_ identifier: String, in view: UIView) -> UIView? {
    if view.accessibilityIdentifier == identifier { return view }
    return view.subviews.lazy.compactMap { self.find(identifier, in: $0) }.first
  }
}
