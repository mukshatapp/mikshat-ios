import CarPlay
@testable import Organic_Maps__Debug_
import XCTest

final class MapTemplateBuilderTests: XCTestCase {
  func testZoomAndGPSRemainAvailableAcrossPositionModes() {
    let modes: [MWMMyPositionMode] = [.follow, .followAndRotate, .notFollow, .pendingPosition, .notFollowNoPosition]
    for mode in modes {
      let template = MapTemplateBuilder.buildBaseTemplate(positionMode: mode, isOnRoute: false)

      assertPersistentMapButtons(template)
      for button in template.mapButtons {
        XCTAssertNotNil(button.image)
        XCTAssertNotNil(button.focusedImage)
      }
    }
  }

  func testMapOptionsReflectNorthAndHeadingModes() throws {
    let mapTemplate = CPMapTemplate()
    let northOptions = SettingsTemplateBuilder.buildMapOptionsTemplate(for: mapTemplate, northUp: true)
    let headingButton = try XCTUnwrap(northOptions.gridButtons.first)
    XCTAssertEqual(headingButton.titleVariants, [L("mikshat_carplay_heading_up")])

    let headingOptions = SettingsTemplateBuilder.buildMapOptionsTemplate(for: mapTemplate, northUp: false)
    let northButton = try XCTUnwrap(headingOptions.gridButtons.first)
    XCTAssertEqual(northButton.titleVariants, [L("mikshat_carplay_north_up")])
    XCTAssertNotEqual(northButton.image.pngData(), headingButton.image.pngData())
    XCTAssertEqual(northOptions.title, L("mikshat_carplay_map_options"))
    XCTAssertEqual(northOptions.gridButtons.count, 4)
  }

  func testPanningRetainsZoomAndGPSControls() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)

    assertPersistentMapButtons(template)
    XCTAssertTrue(template.leadingNavigationBarButtons.isEmpty)
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title), [L("done")])
  }

  func testTripPreviewKeepsZoomAndGPSWithoutReplacingItsPreviewState() {
    let template = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: [])
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
    assertPersistentMapButtons(template)
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title), [L("mikshat_carplay_map_options")])

    MapTemplateBuilder.setupMapButtons(template)

    assertPersistentMapButtons(template)
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
  }

  func testPreviewMapOptionsKeepOrientationAndSettingsWithoutPanning() {
    let mapTemplate = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: [])
    let options = SettingsTemplateBuilder.buildMapOptionsTemplate(for: mapTemplate, allowsPanning: false, northUp: true)

    XCTAssertEqual(options.gridButtons.map(\.titleVariants), [[L("mikshat_carplay_heading_up")],
                                                           [L("mikshat_carplay_trip_info")],
                                                           [L("settings")]])
    XCTAssertEqual((mapTemplate.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
  }

  func testNavigationKeepsMuteSaveOptionsAndStopWithinButtonLimits() {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .followAndRotate)

    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertNotNil(template.leadingNavigationBarButtons.first?.image)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title),
                   [L("mikshat_carplay_map_options"), L("navigation_stop_button").capitalized])
    assertPersistentMapButtons(template)

    let options = SettingsTemplateBuilder.buildMapOptionsTemplate(for: template, northUp: false)
    XCTAssertEqual(options.gridButtons.map(\.titleVariants), [[L("mikshat_carplay_north_up")],
                                                           [L("mikshat_carplay_pan")],
                                                           [L("mikshat_carplay_trip_info")],
                                                           [L("settings")]])
  }

  func testLeavingPanningRestoresDestinationAndSaving() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .follow, isOnRoute: false)

    XCTAssertEqual(template.leadingNavigationBarButtons.map(\.title),
                   [L("pick_destination"), L("mikshat_carplay_save_location")])
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title),
                   [L("mikshat_carplay_map_options"), L("mikshat_carplay_trip_info")])
    assertPersistentMapButtons(template)
  }

  func testLeavingPanningRestoresActiveTripActions() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .notFollow)

    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertEqual(template.trailingNavigationBarButtons.map(\.title),
                   [L("mikshat_carplay_map_options"), L("navigation_stop_button").capitalized])
    assertPersistentMapButtons(template)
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

  func testMapOptionsDoNotRetainTheirMapTemplate() {
    weak var releasedTemplate: CPMapTemplate?
    var options: CPGridTemplate?
    autoreleasepool {
      let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .follow)
      releasedTemplate = template
      options = SettingsTemplateBuilder.buildMapOptionsTemplate(for: template)
    }

    XCTAssertNotNil(options)
    XCTAssertNil(releasedTemplate)
  }

  private func assertPersistentMapButtons(_ template: CPMapTemplate, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(template.mapButtons.map(\.accessibilityLabel),
                   [L("zoom_in"), L("zoom_out"), L("mikshat_carplay_gps")], file: file, line: line)
    XCTAssertFalse(template.hidesButtonsWithNavigationBar, file: file, line: line)
  }
}
