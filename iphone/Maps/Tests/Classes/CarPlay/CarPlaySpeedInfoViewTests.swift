@testable import Organic_Maps__Debug_
import UIKit
import XCTest

final class CarPlaySpeedInfoViewTests: XCTestCase {
  func testThreeDigitSpeedsKeepTheSameReadableLayoutInBothUnits() throws {
    let previousUnits = Settings.measurementUnits()
    defer { Settings.setMeasurementUnits(previousUnits) }

    for units in [Units.metric, .imperial] {
      Settings.setMeasurementUnits(units)
      for availableSize in [CGSize(width: 800, height: 480), CGSize(width: 360, height: 216)] {
        let view = CarPlaySpeedInfoView()
        view.updateAvailableSize(availableSize)
        let cardSize = view.intrinsicContentSize
        view.frame = CGRect(origin: .zero, size: cardSize)
        let speedLabel = try label("carplay.current-speed", in: view)
        let unit = try label("carplay.speed-unit", in: view)
        var previousLabelFrame: CGRect?
        for speed in [99.0, 100.0, 120.0, 180.0] {
          let metersPerSecond = units == .metric ? speed / 3.6 : speed * 1609.344 / 3600
          view.updateCurrentSpeed(metersPerSecond, speedLimitMps: nil)
          view.layoutIfNeeded()

          XCTAssertEqual(speedLabel.text, Measure(asSpeed: metersPerSecond).valueAsString)
          XCTAssertEqual(unit.text, Measure(asSpeed: metersPerSecond).unit)
          XCTAssertEqual(view.intrinsicContentSize, cardSize)
          XCTAssertGreaterThanOrEqual(speedLabel.font.pointSize, 30)
          let textWidth = (speedLabel.text! as NSString).size(withAttributes: [.font: speedLabel.font!]).width
          XCTAssertLessThanOrEqual(textWidth, speedLabel.bounds.width, "Three digits must fit without shrinking.")
          XCTAssertGreaterThanOrEqual(unit.frame.minY, speedLabel.frame.maxY)
          if let previousLabelFrame {
            XCTAssertEqual(speedLabel.frame, previousLabelFrame)
          }
          previousLabelFrame = speedLabel.frame
        }
      }
    }
  }

  func testSpeedDigitsUseEqualAdvances() throws {
    let view = CarPlaySpeedInfoView()
    let speedLabel = try label("carplay.current-speed", in: view)
    let widths = ["0", "1", "8", "9"].map { ($0 as NSString).size(withAttributes: [.font: speedLabel.font!]).width }
    for width in widths.dropFirst() {
      XCTAssertEqual(width, widths[0], accuracy: 0.01)
    }
  }

  func testDashboardUsesACompactCardAndCanReturnToFullSize() throws {
    let view = CarPlaySpeedInfoView()
    let mainSize = view.intrinsicContentSize
    let speedLabel = try label("carplay.current-speed", in: view)
    let mainFontSize = speedLabel.font.pointSize

    let dashboardSize = CGSize(width: 360, height: 216)
    view.updateAvailableSize(dashboardSize)
    XCTAssertLessThan(view.intrinsicContentSize.width, mainSize.width)
    XCTAssertLessThan(view.intrinsicContentSize.height, mainSize.height)
    XCTAssertLessThanOrEqual(view.intrinsicContentSize.height + 28, dashboardSize.height)
    XCTAssertLessThan(speedLabel.font.pointSize, mainFontSize)

    view.updateAvailableSize(CGSize(width: 800, height: 480))
    XCTAssertEqual(view.intrinsicContentSize, mainSize)
    XCTAssertEqual(speedLabel.font.pointSize, mainFontSize)
  }

  func testUnknownSpeedsKeepTheUnitAndUseAnUnknownValue() throws {
    let view = CarPlaySpeedInfoView()
    let speedLabel = try label("carplay.current-speed", in: view)
    let speedUnit = try label("carplay.speed-unit", in: view)
    for speed in [-1.0, .infinity, .nan] {
      view.updateCurrentSpeed(speed, speedLimitMps: nil)
      XCTAssertEqual(speedLabel.text, "—")
      XCTAssertEqual(speedUnit.text, Measure(asSpeed: 0).unit)
    }
  }

  func testSpeedCardContrastsWithItsBackgroundInLightAndDarkAppearances() throws {
    let view = CarPlaySpeedInfoView()
    view.updateCurrentSpeed(25, speedLimitMps: nil)
    let speedLabel = try label("carplay.current-speed", in: view)
    let unit = try label("carplay.speed-unit", in: view)
    let card = try XCTUnwrap(speedLabel.superview)
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = UITraitCollection(userInterfaceStyle: style)
      let background = try XCTUnwrap(card.backgroundColor).resolvedColor(with: traits)
      let foreground = try XCTUnwrap(speedLabel.textColor).resolvedColor(with: traits)
      let unitColor = try XCTUnwrap(unit.textColor).resolvedColor(with: traits)
      XCTAssertGreaterThan(contrast(foreground, background), 4.5)
      XCTAssertGreaterThan(contrast(unitColor, background), 4.5)
    }
  }

  func testCameraWarningColorsBothTheSpeedAndItsUnit() throws {
    let view = CarPlaySpeedInfoView()
    view.updateCurrentSpeed(35, speedLimitMps: 40)
    view.updateCameraInfo(isCameraOnRoute: true, speedLimitMps: 30)
    let speedLabel = try label("carplay.current-speed", in: view)
    let unit = try label("carplay.speed-unit", in: view)
    XCTAssertEqual(speedLabel.textColor, .white)
    XCTAssertEqual(unit.textColor, .white)
    XCTAssertEqual(speedLabel.superview?.backgroundColor, .speedLimitRed)

    view.updateCurrentSpeed(25, speedLimitMps: 40)
    XCTAssertEqual(speedLabel.superview?.backgroundColor, .speedLimitGreen)
    view.updateCameraInfo(isCameraOnRoute: false, speedLimitMps: nil)
    XCTAssertEqual(speedLabel.textColor, .label)
    XCTAssertEqual(unit.textColor, .label)
  }

  func testUnlimitedRoadDoesNotShowAnOverspeedWarning() throws {
    let view = CarPlaySpeedInfoView()
    view.updateCurrentSpeed(35, speedLimitMps: 0)
    let speedLabel = try label("carplay.current-speed", in: view)
    let limit = try label("carplay.speed-limit", in: view)
    XCTAssertEqual(speedLabel.textColor, .label)
    XCTAssertEqual(limit.text, "🚀")
  }

  func testStoryboardAndDashboardUseTheSameSpeedCardLayout() throws {
    let controller = try XCTUnwrap(UIStoryboard(name: "CarPlay", bundle: nil).instantiateInitialViewController() as? CarPlayMapViewController)
    controller.loadViewIfNeeded()
    let storyboardCard = try XCTUnwrap(descendant(in: controller.view) { $0 is CarPlaySpeedInfoView } as? CarPlaySpeedInfoView)
    let programmaticCard = CarPlaySpeedInfoView()
    XCTAssertEqual(storyboardCard.intrinsicContentSize, programmaticCard.intrinsicContentSize)
    XCTAssertNotNil(try label("carplay.current-speed", in: storyboardCard))
    XCTAssertNotNil(try label("carplay.speed-unit", in: storyboardCard))
    XCTAssertFalse(storyboardCard.constraints.contains { $0.firstAttribute == .width && $0.secondItem == nil })
    XCTAssertFalse(storyboardCard.constraints.contains { $0.firstAttribute == .height && $0.secondItem == nil })
  }

  private func label(_ identifier: String, in view: UIView) throws -> UILabel {
    try XCTUnwrap(descendant(in: view) { $0.accessibilityIdentifier == identifier } as? UILabel)
  }

  private func descendant(in view: UIView, matching predicate: (UIView) -> Bool) -> UIView? {
    if predicate(view) { return view }
    for subview in view.subviews {
      if let result = descendant(in: subview, matching: predicate) { return result }
    }
    return nil
  }

  private func contrast(_ first: UIColor, _ second: UIColor) -> CGFloat {
    func components(_ color: UIColor) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
      return (red, green, blue, alpha)
    }
    func luminance(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGFloat {
      func linear(_ component: CGFloat) -> CGFloat {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    let foreground = components(first)
    let background = components(second)
    let firstValue = luminance(red: foreground.red * foreground.alpha + background.red * (1 - foreground.alpha),
                               green: foreground.green * foreground.alpha + background.green * (1 - foreground.alpha),
                               blue: foreground.blue * foreground.alpha + background.blue * (1 - foreground.alpha))
    let secondValue = luminance(red: background.red, green: background.green, blue: background.blue)
    return (max(firstValue, secondValue) + 0.05) / (min(firstValue, secondValue) + 0.05)
  }
}
