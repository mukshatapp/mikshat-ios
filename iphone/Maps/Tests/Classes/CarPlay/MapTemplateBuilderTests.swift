import CarPlay
import MapKit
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

  func testIdleMapShowsSearchFavoritesSavingAndRecordingAcrossBothNativeBarSides() {
    for mode in positionModes {
      let template = MapTemplateBuilder.buildBaseTemplate(positionMode: mode, isOnRoute: false)
      assertBrowseBarButtons(template)
    }
  }

  func testIdleRecordingButtonReflectsTheSharedRecorderState() {
    let template = MapTemplateBuilder.buildBaseTemplate(positionMode: .follow, isOnRoute: false)
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: false)
    let inactive = template.trailingNavigationBarButtons.last
    XCTAssertEqual(inactive?.accessibilityLabel, L("mikshat_record_track"))
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    let active = template.trailingNavigationBarButtons.last
    XCTAssertEqual(active?.accessibilityLabel, L("stop_track_recording"))
    XCTAssertNotEqual(active?.image?.pngData(), inactive?.image?.pngData())
    assertBrowseBarButtons(template)
  }

  func testRecorderRefreshPreservesTheActiveTripStopControl() {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .followAndRotate)
    let stop = template.trailingNavigationBarButtons.last
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
    XCTAssertTrue(template.trailingNavigationBarButtons.last === stop)
    XCTAssertEqual(stop?.accessibilityLabel, L("navigation_stop_button"))
  }

  func testRecorderRefreshDoesNotAddBrowseActionsToAPreview() {
    let template = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: [])
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    XCTAssertTrue(template.leadingNavigationBarButtons.isEmpty)
    XCTAssertTrue(template.trailingNavigationBarButtons.isEmpty)
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
  }

  func testDestinationOffersNativeCarAndDirectIconsWithoutStartingEitherMode() {
    var selections = [MWMRouterType]()
    let template = SearchTemplateBuilder.buildNavigationModeTemplate(title: "Selected destination") {
      selections.append($0)
    }
    XCTAssertEqual(template.title, "Selected destination")
    XCTAssertEqual(template.gridButtons.map(\.titleVariants), [[L("mikshat_car")], [L("mikshat_direct")]])
    XCTAssertEqual(template.gridButtons.count, 2)
    XCTAssertTrue(template.gridButtons.allSatisfy(\.isEnabled))
    XCTAssertNotEqual(template.gridButtons[0].image.pngData(), template.gridButtons[1].image.pngData())
    XCTAssertTrue(selections.isEmpty)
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

  func testNavigationKeepsOneFunctionalNativeStopAlongsideCompactTripInformation() {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .followAndRotate)
    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertNotNil(template.leadingNavigationBarButtons.first?.image)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
    XCTAssertNotNil(template.trailingNavigationBarButtons.first?.image)
    XCTAssertEqual(template.trailingNavigationBarButtons.first?.accessibilityLabel, L("navigation_stop_button"))
    assertPersistentMapButtons(template, mode: .followAndRotate)
  }

  func testNativeStopRemainsAvailableAcrossEveryLocationMode() {
    let template = CPMapTemplate()
    for mode in positionModes {
      MapTemplateBuilder.configureNavigationUI(template, positionMode: mode)
      XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
      XCTAssertEqual(template.trailingNavigationBarButtons.first?.accessibilityLabel, L("navigation_stop_button"))
      XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
      assertPersistentMapButtons(template, mode: mode)
    }
  }

  func testEnteringGuidanceReplacesBrowseRecordingWithOneNativeStop() {
    let template = MapTemplateBuilder.buildBaseTemplate(positionMode: .follow, isOnRoute: false)
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow)
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
    XCTAssertEqual(template.trailingNavigationBarButtons.first?.accessibilityLabel, L("navigation_stop_button"))
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.navigation)
  }

  func testReturningToBrowseRemovesTheNativeStopAndRestoresFourActions() {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: .follow)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .notFollow, isOnRoute: false)
    assertBrowseBarButtons(template)
    XCTAssertFalse(template.trailingNavigationBarButtons.contains {
      $0.accessibilityLabel == L("navigation_stop_button")
    })
    assertPersistentMapButtons(template, mode: .notFollow)
  }

  func testLeavingPanningRestoresAllFourIdleActions() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .notFollow, isOnRoute: false)
    assertBrowseBarButtons(template)
    assertPersistentMapButtons(template, mode: .notFollow)
  }

  func testLeavingPanningRestoresActiveGuidanceWithoutASecondEndControl() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .notFollow)
    XCTAssertEqual(template.leadingNavigationBarButtons.count, 2)
    XCTAssertEqual(template.leadingNavigationBarButtons.last?.title, L("mikshat_carplay_save_location"))
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 1)
    XCTAssertEqual(template.trailingNavigationBarButtons.first?.accessibilityLabel, L("navigation_stop_button"))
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

  func testRetainedBrowseActionsDoNotKeepTheRetiredMapTemplateAlive() {
    for isRecording in [false, true] {
      weak var releasedTemplate: CPMapTemplate?
      var retainedButtons = [CPBarButton]()
      autoreleasepool {
        let template = MapTemplateBuilder.buildBaseTemplate(positionMode: .follow, isOnRoute: false)
        MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: isRecording)
        retainedButtons = template.leadingNavigationBarButtons + template.trailingNavigationBarButtons
        releasedTemplate = template
      }
      withExtendedLifetime(retainedButtons) {
        XCTAssertEqual(retainedButtons.count, 4)
        XCTAssertNil(releasedTemplate)
      }
    }
  }

  func testNavigationAndBrowseConfigurationNeverQueryTheRemotePanningInterface() {
    let template = PanningQuerySpyMapTemplate()
    let started = ProcessInfo.processInfo.systemUptime
    MapTemplateBuilder.configureBaseUI(template, positionMode: .follow, isOnRoute: false)
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .followAndRotate)
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.setupMapButtons(template)
    MapTemplateBuilder.setupLeadingNavigationBarButtons(template, positionMode: .follow, isOnRoute: true)
    MapTemplateBuilder.setPanning(false, on: template)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .notFollow, isOnRoute: false)
    XCTAssertEqual(template.remotePanningQueries, 0)
    assertBrowseBarButtons(template)
    print("MIKSHAT_CARPLAY_LOCAL_PANNING_CONFIGURATION_SECONDS \(ProcessInfo.processInfo.systemUptime - started)")
  }

  func testNativePanningCallbacksPreserveThePreviewDestinationAndReturnItsControls() {
    let choice = CPRouteChoice(summaryVariants: ["Preview"], additionalInformationVariants: [], selectionSummaryVariants: [])
    let trip = CPTrip(origin: MKMapItem(), destination: MKMapItem(), routeChoices: [choice])
    let template = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: [trip])
    XCTAssertFalse(MapTemplateBuilder.isPanning(template))
    MapTemplateBuilder.configurePanUI(template)
    XCTAssertTrue(MapTemplateBuilder.isPanning(template))
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.preview)
    XCTAssertTrue((template.userInfo as? MapInfo)?.trips?.first === trip)
    let done = template.trailingNavigationBarButtons.first
    MapTemplateBuilder.setupLeadingNavigationBarButtons(template, positionMode: .follow, isOnRoute: false)
    MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: true)
    XCTAssertTrue(template.trailingNavigationBarButtons.first === done)
    MapTemplateBuilder.setPanning(false, on: template)
    MapTemplateBuilder.setupMapButtons(template, positionMode: .follow)
    XCTAssertFalse(MapTemplateBuilder.isPanning(template))
    XCTAssertTrue((template.userInfo as? MapInfo)?.trips?.first === trip)
    assertPersistentMapButtons(template, mode: .follow)
  }

  func testLeavingPanningForNavigationOrBrowseResetsItsLocalState() {
    let template = CPMapTemplate()
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureNavigationUI(template, positionMode: .follow)
    XCTAssertFalse(MapTemplateBuilder.isPanning(template))
    XCTAssertEqual((template.userInfo as? MapInfo)?.type, CPConstants.TemplateType.navigation)
    MapTemplateBuilder.configurePanUI(template)
    MapTemplateBuilder.configureBaseUI(template, positionMode: .notFollow, isOnRoute: false)
    XCTAssertFalse(MapTemplateBuilder.isPanning(template))
    assertBrowseBarButtons(template)
  }

  private var positionModes: [MWMMyPositionMode] {
    [.follow, .followAndRotate, .notFollow, .pendingPosition, .notFollowNoPosition]
  }

  private func assertBrowseBarButtons(_ template: CPMapTemplate,
                                      file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(template.leadingNavigationBarButtons.map(\.title), [L("search"), L("bookmarks")],
                   file: file, line: line)
    XCTAssertEqual(template.trailingNavigationBarButtons.count, 2, file: file, line: line)
    XCTAssertEqual(template.trailingNavigationBarButtons.first?.title, L("mikshat_carplay_save_location"),
                   file: file, line: line)
    XCTAssertNotNil(template.trailingNavigationBarButtons.last?.image, file: file, line: line)
  }

  private func assertPersistentMapButtons(_ template: CPMapTemplate, mode: MWMMyPositionMode,
                                          file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(template.mapButtons.map(\.accessibilityLabel),
                   [L("zoom_in"), L("zoom_out"), CarPlayLocationButtonState(positionMode: mode).accessibilityLabel,
                    L("mikshat_carplay_pan")],
                   file: file, line: line)
    XCTAssertEqual(template.mapButtons.count, 4, file: file, line: line)
    XCTAssertFalse(template.hidesButtonsWithNavigationBar, file: file, line: line)
  }
}

private final class PanningQuerySpyMapTemplate: CPMapTemplate {
  private(set) var remotePanningQueries = 0

  override var isPanningInterfaceVisible: Bool {
    remotePanningQueries += 1
    return false
  }
}
