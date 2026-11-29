import CarPlay
@testable import Organic_Maps__Debug_
import XCTest

final class MapTemplateBuilderTests: XCTestCase {
  func testZoomAndCombinedLocationRemainAvailableAcrossPositionModes() {
    for mode in positionModes {
      let template = MapTemplateBuilder.buildBaseTemplate(positionMode: mode, isOnRoute: false)
      assertPersistentMapButtons(template, mode: mode)
      for button in template.mapButtons {
        XCTAssertNotNil(button.image)
        XCTAssertNotNil(button.focusedImage)
      }
    }
  }

  func testLocationControlRecentersBeforeChangingOrientation() {
    for mode in [MWMMyPositionMode.notFollowNoPosition, .pendingPosition, .notFollow] {
      XCTAssertEqual(CarPlayLocationButtonState(positionMode: mode).action, .recenter)
    }
    XCTAssertEqual(CarPlayLocationButtonState(positionMode: .follow).action, .followHeading)
    XCTAssertEqual(CarPlayLocationButtonState(positionMode: .followAndRotate).action, .followNorth)
  }

  func testNorthUpAcknowledgementResetsManualBearingWithoutChangingOtherModes() {
    XCTAssertEqual(CarPlayLocationButtonState.northUp.bearingForAcknowledgedRequest(northUp: true), 0)
    XCTAssertNil(CarPlayLocationButtonState.northUp.bearingForAcknowledgedRequest(northUp: false))
    for state in [CarPlayLocationButtonState.browsing, .noPosition, .pending, .headingUp] {
      XCTAssertNil(state.bearingForAcknowledgedRequest(northUp: true))
      XCTAssertNil(state.bearingForAcknowledgedRequest(northUp: false))
    }
  }

  func testLocationControlArtworkReflectsActualTrackingAndOrientation() {
    let traits = UITraitCollection(userInterfaceStyle: .light)
    let free = MapTemplateBuilder.locationButtonImage(state: .browsing, focused: false, traits: traits)
    let north = MapTemplateBuilder.locationButtonImage(state: .northUp, focused: false, traits: traits)
    let heading = MapTemplateBuilder.locationButtonImage(state: .headingUp, focused: false, traits: traits)
    XCTAssertNotEqual(free.pngData(), north.pngData())
    XCTAssertNotEqual(north.pngData(), heading.pngData())
    XCTAssertEqual(north.renderingMode, .alwaysOriginal)
    XCTAssertEqual(heading.renderingMode, .alwaysOriginal)
  }

  func testLocationControlRemainsDistinctWhenFocusedAndInDarkAppearance() {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = UITraitCollection(userInterfaceStyle: style)
      for state in [CarPlayLocationButtonState.noPosition, .pending, .browsing, .northUp, .headingUp] {
        let regular = MapTemplateBuilder.locationButtonImage(state: state, focused: false, traits: traits)
        let focused = MapTemplateBuilder.locationButtonImage(state: state, focused: true, traits: traits)
        XCTAssertEqual(regular.size, CGSize(width: 56, height: 56))
        XCTAssertEqual(focused.size, regular.size)
        XCTAssertNotEqual(regular.pngData(), focused.pngData())
      }
    }
  }

  func testLocationAccessibilityDescribesTheCurrentOrientation() {
    XCTAssertTrue(CarPlayLocationButtonState.northUp.accessibilityLabel.contains(L("mikshat_carplay_north_up")))
    XCTAssertTrue(CarPlayLocationButtonState.headingUp.accessibilityLabel.contains(L("mikshat_carplay_heading_up")))
    XCTAssertTrue(CarPlayLocationButtonState.noPosition.accessibilityLabel.contains(L("mikshat_location_unavailable")))
  }

  func testIdleMapShowsOnlySavingInTheNavigationBar() {
    for mode in positionModes {
      let template = MapTemplateBuilder.buildBaseTemplate(positionMode: mode, isOnRoute: false)
      XCTAssertEqual(template.leadingNavigationBarButtons.map(\.title), [L("mikshat_carplay_save_location")])
      XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    }
  }

  func testPanningRetainsZoomAndCombinedLocationControls() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    assertPersistentMapButtons(template, mode: CarPlayService.shared.mapPositionMode)
    XCTAssertTrue(template.leadingNavigationBarButtons.isEmpty)
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title), [L("done")])
  }

  func testTripPreviewKeepsControlsWithoutMapOptionsOrChangingPreviewState() {
    let template = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: [])
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
    assertPersistentMapButtons(template, mode: CarPlayService.shared.mapPositionMode)
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    MapTemplateBuilder.setupMapButtons(template, positionMode: .notFollow)
    assertPersistentMapButtons(template, mode: .notFollow)
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
  }

  func testNavigationKeepsAFunctionalSystemStopUntilTheBottomControlExists() {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .followAndRotate)
    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertNotNil(template.leadingNavigationBarButtons.first?.image)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
    XCTAssertNotNil(template.trailingNavigationBarButtons.first?.image)
    assertPersistentMapButtons(template, mode: .followAndRotate)
  }

  func testConfirmedBottomEndControlRemovesTheTopStopFallback() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow,
                                             hasIntegratedEndControl: true)
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    assertPersistentMapButtons(template, mode: .follow)
  }

  func testPendingOrFailedModernPanelKeepsInformationAndStopReachable() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow,
                                             hasIntegratedEndControl: false, showsInformationFallback: true)
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 2)
    XCTAssertTrue(template.trailingNavigationBarButtons.allSatisfy { $0.image != nil })
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow,
                                             hasIntegratedEndControl: true, showsInformationFallback: true)
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
  }

  func testDirectFallbackProvidesOfficialInformationAndStopWithoutMapOptions() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow,
                                             hasIntegratedEndControl: false, isDirectGuidance: true)
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 2)
    XCTAssertTrue(template.trailingNavigationBarButtons.allSatisfy { $0.image != nil })
    assertPersistentMapButtons(template, mode: .follow)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow,
                                             hasIntegratedEndControl: true, isDirectGuidance: true)
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
  }

  func testLeavingPanningRestoresTheIdleSavingControl() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .notFollow, isOnRoute: false)
    XCTAssertEqual(template.leadingNavigationBarButtons.map(\.title), [L("mikshat_carplay_save_location")])
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    assertPersistentMapButtons(template, mode: .notFollow)
  }

  func testLeavingPanningRestoresActiveGuidanceWithoutASecondEndControl() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .notFollow,
                                             hasIntegratedEndControl: true)
    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    assertPersistentMapButtons(template, mode: .notFollow)
  }

  func testReconfiguredTemplateIsNotRetainedByItsButtonHandlers() {
    weak var releasedTemplate: CPMapTemplate?
    autoreleasepool {
      let template = MapTemplateBuilder.buildBaseTemplate(positionMode: .follow, isOnRoute: false)
      MapTemplateBuilder.configurePanUI(template)
      MapTemplateBuilder.configureNavigationUI(template, positionMode: .followAndRotate)
      releasedTemplate = template
    }
    XCTAssertNil(releasedTemplate)
  }

  private var positionModes: [MWMMyPositionMode] {
    [.follow, .followAndRotate, .notFollow, .pendingPosition, .notFollowNoPosition]
  }

  private func assertPersistentMapButtons(_ template: CPMapTemplate, mode: MWMMyPositionMode,
                                          file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(template.mapButtons.map(\.accessibilityLabel),
                   [L("zoom_in"), L("zoom_out"), CarPlayLocationButtonState(positionMode: mode).accessibilityLabel],
                   file: file, line: line)
    XCTAssertFalse(template.hidesButtonsWithNavigationBar, file: file, line: line)
  }
}
