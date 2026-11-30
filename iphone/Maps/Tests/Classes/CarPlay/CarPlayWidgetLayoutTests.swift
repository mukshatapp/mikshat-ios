import UIKit
@testable import Organic_Maps__Debug_
import XCTest

final class CarPlayWidgetLayoutTests: XCTestCase {
  func testCarPlayCompassAndItsHitAreaStayOutsideBothScreenSizes() {
    for size in [CGSize(width: 800, height: 480), CGSize(width: 1920, height: 1080), CGSize(width: 480, height: 800)] {
      let pivot = MWMMapWidgetsHelper.compassPosition(CGPoint(x: size.width - 40, y: 40),
                                                     surfaceSize: size, carPlayActive: true)
      let compassBounds = CGRect(x: pivot.x - 128, y: pivot.y - 128, width: 256, height: 256)
      XCTAssertFalse(CGRect(origin: .zero, size: size).intersects(compassBounds))
    }
  }

  func testPhoneCompassPositionIsRestoredAfterCarPlayWithoutChangingItsLayout() {
    for position in [CGPoint(x: 40, y: 60), CGPoint(x: 350, y: 110)] {
      let size = CGSize(width: 390, height: 844)
      XCTAssertNotEqual(MWMMapWidgetsHelper.compassPosition(position, surfaceSize: size, carPlayActive: true), position)
      XCTAssertEqual(MWMMapWidgetsHelper.compassPosition(position, surfaceSize: size, carPlayActive: false), position)
    }
  }

  func testCompassIsOutsideTheSurfaceBeforeFirstCarPlayResize() {
    let pivot = MWMMapWidgetsHelper.compassPosition(.zero, surfaceSize: .zero, carPlayActive: true)
    XCTAssertLessThan(pivot.x + 128, 0)
    XCTAssertLessThan(pivot.y + 128, 0)
  }

  func testDirectTripHUDUsesShortArrivalAndDistanceLabelsAndLiveValues() throws {
    let view = CarPlayTripInfoView()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    view.update(.init(speedMetersPerSecond: 15, distanceMeters: 12_345, remainingTime: 600, arrivalDate: date))
    XCTAssertEqual(try label("arrival-title", in: view).text, L("mikshat_carplay_arrival_short"))
    XCTAssertEqual(try label("distance-title", in: view).text, L("mikshat_carplay_distance_short"))
    XCTAssertEqual(try label("arrival-value", in: view).text,
                   DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short))
    XCTAssertEqual(try label("distance-value", in: view).text, DistanceFormatter.distanceString(fromMeters: 12_345))
  }

  func testDirectTripHUDDoesNotInventArrivalWhenOnlyDistanceIsAvailable() throws {
    let view = CarPlayTripInfoView()
    view.update(.init(speedMetersPerSecond: 0, distanceMeters: 500, remainingTime: nil, arrivalDate: nil))
    XCTAssertEqual(try label("arrival-value", in: view).text, "—")
    XCTAssertEqual(try label("distance-value", in: view).text, DistanceFormatter.distanceString(fromMeters: 500))
    for distance in [Double.nan, .infinity, -1] {
      view.update(.init(speedMetersPerSecond: nil, distanceMeters: distance, remainingTime: nil, arrivalDate: nil))
      XCTAssertEqual(try label("distance-value", in: view).text, "—")
    }
  }

  func testDirectTripHUDKeepsBothFieldsInsideTheSameCompactHeight() throws {
    for direction in [UISemanticContentAttribute.forceLeftToRight, .forceRightToLeft] {
      let view = CarPlayTripInfoView()
      view.semanticContentAttribute = direction
      for size in [CGSize(width: 800, height: 480), CGSize(width: 360, height: 216)] {
        view.updateAvailableSize(size)
        view.frame = CGRect(origin: .zero, size: view.intrinsicContentSize)
        view.update(.init(speedMetersPerSecond: 15, distanceMeters: 343_532,
                          remainingTime: 600, arrivalDate: Date(timeIntervalSince1970: 1_800_000_000)))
        view.layoutIfNeeded()
        XCTAssertEqual(view.bounds.height, 56)
        XCTAssertGreaterThan(view.bounds.width, view.bounds.height * 4)
        for identifier in ["arrival-title", "arrival-value", "distance-title", "distance-value"] {
          let value = try label(identifier, in: view)
          XCTAssertTrue(view.bounds.contains(value.convert(value.bounds, to: view)), identifier)
          let width = (value.text! as NSString).size(withAttributes: [.font: value.font!]).width
          XCTAssertLessThanOrEqual(width * value.minimumScaleFactor, value.bounds.width + 1, identifier)
        }
      }
    }
  }

  func testDirectTripHUDContainsNoInoperativeEndButton() {
    let view = CarPlayTripInfoView()
    XCTAssertFalse(view.isUserInteractionEnabled)
    XCTAssertNil(descendant(in: view) { $0 is UIControl || $0.accessibilityTraits.contains(.button) })
  }

  func testDirectTripHUDHidesAndReservesTheRulerSpaceOnlyWhileVisible() throws {
    let controller = try XCTUnwrap(UIStoryboard(name: "CarPlay", bundle: nil)
      .instantiateInitialViewController() as? CarPlayMapViewController)
    controller.loadViewIfNeeded()
    controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 480)
    controller.view.layoutIfNeeded()
    let view = try XCTUnwrap(descendant(in: controller.view) { $0 is CarPlayTripInfoView })
    let originalMargins = controller.mapWidgetLayoutMargins
    XCTAssertTrue(view.isHidden)
    controller.updateTripInformation(.empty)
    XCTAssertFalse(view.isHidden)
    XCTAssertGreaterThan(controller.mapWidgetLayoutMargins.bottom, originalMargins.bottom)
    XCTAssertGreaterThanOrEqual(controller.mapWidgetLayoutMargins.bottom,
                                controller.view.bounds.maxY - view.frame.minY + 8)
    controller.hideTripInformation()
    XCTAssertTrue(view.isHidden)
    XCTAssertEqual(controller.mapWidgetLayoutMargins, originalMargins)
    XCTAssertEqual(try label("arrival-value", in: view).text, "—")
    XCTAssertEqual(try label("distance-value", in: view).text, "—")
  }

  func testNativeDirectTripSnapshotsKeepTheSameSizeWhenArrivalIsUnavailable() throws {
    for (sizeName, size) in [("main", CGSize(width: 800, height: 480)), ("compact", CGSize(width: 360, height: 216))] {
      for (styleName, style) in [("light", UIUserInterfaceStyle.light), ("dark", UIUserInterfaceStyle.dark)] {
        let view = CarPlayTripInfoView()
        view.overrideUserInterfaceStyle = style
        view.updateAvailableSize(size)
        view.frame = CGRect(origin: .zero, size: view.intrinsicContentSize)
        let originalSize = view.intrinsicContentSize
        for (valueName, arrival) in [("moving", Date(timeIntervalSince1970: 1_800_000_000)), ("waiting", nil)] {
          view.update(.init(speedMetersPerSecond: arrival == nil ? 0 : 15, distanceMeters: 12_345,
                            remainingTime: arrival == nil ? nil : 600, arrivalDate: arrival))
          view.layoutIfNeeded()
          XCTAssertEqual(view.bounds.size, originalSize)
          XCTAssertEqual(try label("arrival-value", in: view).text == "—", arrival == nil)
          try CarPlayVisualFixture.write(view, name: "direct-trip-\(sizeName)-\(styleName)-\(valueName)", test: self)
        }
      }
    }
  }

  private func label(_ identifier: String, in view: UIView) throws -> UILabel {
    try XCTUnwrap(descendant(in: view) { $0.accessibilityIdentifier == "carplay.trip-\(identifier)" } as? UILabel)
  }

  private func descendant(in view: UIView, matching predicate: (UIView) -> Bool) -> UIView? {
    if predicate(view) { return view }
    for subview in view.subviews {
      if let result = descendant(in: subview, matching: predicate) { return result }
    }
    return nil
  }
}

/// Actual UIKit component captures, not a connected CarPlay display assertion.
enum CarPlayVisualFixture {
  static func write(_ view: UIView, name: String, test: XCTestCase) throws {
    let directory = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
      .appendingPathComponent("MikshatCarPlayTestImages", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter {
      $0.session.role == .windowApplication &&
        ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
    }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window: UIWindow
    if let scene {
      window = UIWindow(windowScene: scene)
    } else {
      window = UIWindow(frame: UIScreen.main.bounds)
    }
    window.overrideUserInterfaceStyle = view.overrideUserInterfaceStyle
    let controller = UIViewController()
    window.rootViewController = controller
    let originalFrame = view.frame
    controller.view.addSubview(view)
    window.isHidden = false
    defer {
      view.removeFromSuperview()
      view.frame = originalFrame
      window.isHidden = true
      window.rootViewController = nil
    }
    window.layoutIfNeeded()
    view.setNeedsLayout()
    view.layoutIfNeeded()
    XCTAssertEqual(view.traitCollection.userInterfaceStyle, view.overrideUserInterfaceStyle)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    var image: UIImage!
    // Detached layer rendering resolves dynamic colors using the caller's traits.
    view.traitCollection.performAsCurrent {
      image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image {
        view.layer.render(in: $0.cgContext)
      }
    }
    let pngData = try XCTUnwrap(image.pngData())
    if name.contains("-dark-") {
      let lightName = name.replacingOccurrences(of: "-dark-", with: "-light-")
      let lightData = try Data(contentsOf: directory.appendingPathComponent(lightName + ".png"))
      XCTAssertNotEqual(pngData, lightData, "Dark fixtures must render a distinct appearance from the matching light fixture.")
    }
    try pngData.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    let attachment = XCTAttachment(image: image)
    attachment.name = "CarPlay UIKit component - " + name
    attachment.lifetime = .keepAlways
    test.add(attachment)
  }
}
