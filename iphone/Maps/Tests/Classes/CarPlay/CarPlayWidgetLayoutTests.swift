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
}
