import CarPlay
@testable import Organic_Maps__Debug_
import UIKit
import XCTest

final class CarPlayActionTemplatesTests: XCTestCase {
  func testBrowseActionsUseExactlyTwoNativeButtonsOnEachSide() {
    for recording in [false, true] {
      let actions = buttons(recording: recording)
      let map = CPMapTemplate()
      map.leadingNavigationBarButtons = actions.leading
      map.trailingNavigationBarButtons = actions.trailing
      XCTAssertEqual(map.leadingNavigationBarButtons.count, 2)
      XCTAssertEqual(map.trailingNavigationBarButtons.count, 2)
      XCTAssertEqual(map.leadingNavigationBarButtons.map(\.title), [L("search"), L("bookmarks")])
      XCTAssertEqual(map.trailingNavigationBarButtons.first?.title, L("mikshat_carplay_save_location"))
      XCTAssertNotNil(map.trailingNavigationBarButtons.last?.image)
    }
  }

  func testCreatingBrowseButtonsNeverExecutesTheirActions() {
    var invoked = [String]()
    _ = CarPlayActionTemplates.browseButtons(isRecording: false,
                                             search: { invoked.append("search") },
                                             bookmarks: { invoked.append("bookmarks") },
                                             save: { invoked.append("save") },
                                             toggleRecording: { invoked.append("record") })
    XCTAssertTrue(invoked.isEmpty)
  }

  func testBrowseAccessibilityIdentifiesEveryAction() {
    let actions = buttons(recording: false)
    XCTAssertEqual((actions.leading + actions.trailing).map(\.accessibilityLabel),
                   [L("search"), L("bookmarks"), L("mikshat_carplay_save_location"), L("mikshat_record_track")])
  }

  func testRecordingStateChangesTheRealButtonImageAndAccessibleAction() throws {
    let start = CarPlayActionTemplates.recordingButton(isRecording: false, handler: {})
    let stop = CarPlayActionTemplates.recordingButton(isRecording: true, handler: {})
    XCTAssertEqual(start.accessibilityLabel, L("mikshat_record_track"))
    XCTAssertEqual(stop.accessibilityLabel, L("stop_track_recording"))
    let startImage = try imageData(XCTUnwrap(start.image))
    let stopImage = try imageData(XCTUnwrap(stop.image))
    XCTAssertNotEqual(startImage, stopImage)
  }

  func testRecordingStateRebuildDoesNotMutateThePreviousTemplate() {
    let old = buttons(recording: false)
    let new = buttons(recording: true)
    XCTAssertEqual(old.trailing.last?.accessibilityLabel, L("mikshat_record_track"))
    XCTAssertEqual(new.trailing.last?.accessibilityLabel, L("stop_track_recording"))
    XCTAssertFalse(old.trailing.last === new.trailing.last)
  }

  func testEndingGuidanceUsesANativeImageButtonWithAnAccessibleLabel() {
    var invoked = false
    let end = CarPlayActionTemplates.endButton { _ in invoked = true }
    let map = CPMapTemplate()
    map.trailingNavigationBarButtons = [end]
    XCTAssertTrue(map.trailingNavigationBarButtons.first === end)
    XCTAssertNotNil(end.image)
    XCTAssertEqual(end.accessibilityLabel, L("navigation_stop_button"))
    XCTAssertTrue(end.isEnabled)
    XCTAssertFalse(invoked)
  }

  func testDestinationChoicesRetainTheSelectedPlaceAndBothLocalizedModes() {
    let template = CarPlayActionTemplates.destinationModes(title: "وادي حنيفة") { _ in }
    XCTAssertEqual(template.title, "وادي حنيفة")
    XCTAssertEqual(template.gridButtons.count, 2)
    XCTAssertEqual(template.gridButtons.map(\.titleVariants), [[L("mikshat_car")], [L("mikshat_direct")]])
    XCTAssertTrue(template.gridButtons.allSatisfy(\.isEnabled))
  }

  func testDestinationChoicesUseDifferentRealCarAndArrowImages() throws {
    let template = CarPlayActionTemplates.destinationModes(title: "Destination") { _ in }
    XCTAssertEqual(template.gridButtons.count, 2)
    let car = try imageData(XCTUnwrap(template.gridButtons.first?.image))
    let direct = try imageData(XCTUnwrap(template.gridButtons.last?.image))
    XCTAssertNotEqual(car, direct)
  }

  func testDestinationConstructionDoesNotChooseOrStartARoutingMode() {
    var selected = [CarPlayDestinationMode]()
    _ = CarPlayActionTemplates.destinationModes(title: "Destination") { selected.append($0) }
    XCTAssertTrue(selected.isEmpty)
  }

  func testDestinationChoicesExposeAccessibleModeNames() {
    let template = CarPlayActionTemplates.destinationModes(title: "Destination") { _ in }
    XCTAssertEqual(template.gridButtons.map(\.accessibilityLabel), [L("mikshat_car"), L("mikshat_direct")])
  }

  func testSeparateDestinationsHaveIndependentTemplatesAndControls() {
    let first = CarPlayActionTemplates.destinationModes(title: "First") { _ in }
    let second = CarPlayActionTemplates.destinationModes(title: "Second") { _ in }
    XCTAssertEqual(first.title, "First")
    XCTAssertEqual(second.title, "Second")
    XCTAssertFalse(first === second)
    XCTAssertFalse(first.gridButtons.first === second.gridButtons.first)
    XCTAssertFalse(first.gridButtons.last === second.gridButtons.last)
  }

  func testNativeTemplateActionsReleaseTheirCapturedOwnerWhenTheTemplateIsReleased() {
    final class Owner {}
    weak var releasedOwner: Owner?
    autoreleasepool {
      let owner = Owner()
      releasedOwner = owner
      let template = CarPlayActionTemplates.destinationModes(title: "Destination") { _ in _ = owner }
      XCTAssertEqual(template.gridButtons.count, 2)
      XCTAssertNotNil(releasedOwner)
    }
    XCTAssertNil(releasedOwner)
  }

  private func buttons(recording: Bool) -> (leading: [CPBarButton], trailing: [CPBarButton]) {
    CarPlayActionTemplates.browseButtons(isRecording: recording, search: {}, bookmarks: {}, save: {}, toggleRecording: {})
  }

  private func imageData(_ image: UIImage) throws -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let rendered = UIGraphicsImageRenderer(size: CGSize(width: 56, height: 56), format: format).image { _ in
      image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 4, y: 4, width: 48, height: 48))
    }
    return try XCTUnwrap(rendered.pngData())
  }
}
