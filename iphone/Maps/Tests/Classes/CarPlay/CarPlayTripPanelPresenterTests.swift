import CarPlay
import CoreLocation
@testable import Organic_Maps__Debug_
import XCTest

final class CarPlayTripPanelPresenterTests: XCTestCase {
  func testFallbackRemainsUntilTheNativePanelActuallyAppears() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    var availability = [Bool]()
    presenter.onEndControlAvailabilityChanged = { availability.append($0) }
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: {})
    XCTAssertFalse(presenter.hasIntegratedEndControl)
    XCTAssertTrue(availability.isEmpty)
    display.completeShow(true)
    XCTAssertTrue(presenter.hasIntegratedEndControl)
    XCTAssertEqual(availability, [true])
  }

  func testLocationUpdatesReuseThePanelAndApplyTheNewestMetrics() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    presenter.update(on: template, identity: identity(), snapshot: snapshot(distance: 900), endGuidance: {})
    presenter.update(on: template, identity: identity(), snapshot: snapshot(distance: 800), endGuidance: {})
    XCTAssertEqual(display.shows.count, 1)
    display.completeShow(true)
    XCTAssertEqual(display.updates.last?.distanceMeters, 800)
    presenter.update(on: template, identity: identity(), snapshot: snapshot(distance: 700), endGuidance: {})
    XCTAssertEqual(display.shows.count, 1)
    XCTAssertEqual(display.updates.last?.distanceMeters, 700)
  }

  func testEndingAnOldTripCannotStopItsReplacement() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    var oldStops = 0
    var newStops = 0
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: { oldStops += 1 })
    display.completeShow(true)
    let oldEnd = display.shows[0].endGuidance
    presenter.update(on: template, identity: identity(latitude: 26), snapshot: snapshot(), endGuidance: { newStops += 1 })
    oldEnd()
    XCTAssertEqual(oldStops, 0)
    XCTAssertEqual(newStops, 0)
    XCTAssertEqual(display.hideCount, 1)
    XCTAssertEqual(display.shows.count, 1, "The new panel waits for the old panel's dismissal.")
    display.completeHide()
    display.completeShow(true)
    display.shows[1].endGuidance()
    XCTAssertEqual(oldStops, 0)
    XCTAssertEqual(newStops, 1)
  }

  func testDisconnectInvalidatesAPendingShowAndItsEndButton() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    var stops = 0
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: { stops += 1 })
    let lateShow = display.shows[0].completion
    let lateEnd = display.shows[0].endGuidance
    presenter.hide()
    lateShow(true)
    lateEnd()
    display.completeHide()
    XCTAssertFalse(presenter.hasIntegratedEndControl)
    XCTAssertEqual(stops, 0)
    XCTAssertEqual(display.shows.count, 1)
  }

  func testReplacementWaitsForPendingShowThenHideAcknowledgements() {
    for oldShowSucceeded in [true, false] {
      let display = Display()
      let presenter = CarPlayTripPanelPresenter(display: display)
      let oldTemplate = CPMapTemplate()
      let replacement = CPMapTemplate()
      var oldStops = 0
      var newStops = 0
      presenter.update(on: oldTemplate, identity: identity(), snapshot: snapshot(), endGuidance: { oldStops += 1 })
      let oldShow = display.shows[0]
      presenter.hide()
      presenter.update(on: replacement, identity: identity(latitude: 26), snapshot: snapshot(),
                        endGuidance: { newStops += 1 })
      oldShow.endGuidance()
      XCTAssertEqual(oldStops, 0)
      XCTAssertEqual(display.hideCount, 0, "Do not hide while the old native show is still pending.")
      XCTAssertEqual(display.shows.count, 1)
      XCTAssertFalse(presenter.hasIntegratedEndControl)
      oldShow.completion(oldShowSucceeded)
      XCTAssertEqual(display.hideCount, 1)
      XCTAssertEqual(display.shows.count, 1, "The replacement waits for acknowledgement that the old panel is hidden.")
      display.completeHide()
      XCTAssertEqual(display.shows.count, 2)
      display.completeShow(true)
      oldShow.endGuidance()
      display.shows[1].endGuidance()
      XCTAssertEqual(oldStops, 0)
      XCTAssertEqual(newStops, 1)
    }
  }

  func testMapReplacementWaitsForDismissalAndUsesOnlyTheLatestRequest() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let oldTemplate = CPMapTemplate()
    let replacement = CPMapTemplate()
    presenter.update(on: oldTemplate, identity: identity(), snapshot: snapshot(), endGuidance: {})
    display.completeShow(true)
    presenter.update(on: replacement, identity: identity(), snapshot: snapshot(distance: 800), endGuidance: {})
    presenter.update(on: replacement, identity: identity(), snapshot: snapshot(distance: 600), endGuidance: {})
    XCTAssertEqual(display.shows.count, 1)
    display.completeHide()
    XCTAssertEqual(display.shows.count, 2)
    XCTAssertTrue(display.shows[1].template === replacement)
    XCTAssertEqual(display.shows[1].snapshot.distanceMeters, 600)
  }

  func testFailedPresentationKeepsFallbackAndCanRetry() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: {})
    display.completeShow(false)
    XCTAssertFalse(presenter.hasIntegratedEndControl)
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: {})
    XCTAssertEqual(display.shows.count, 2)
    display.completeShow(true)
    XCTAssertTrue(presenter.hasIntegratedEndControl)
  }

  func testSystemHidingThePanelRestoresFallbackUntilItIsShownAgain() {
    let display = Display()
    let presenter = CarPlayTripPanelPresenter(display: display)
    let template = CPMapTemplate()
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: {})
    display.completeShow(true)
    display.visibilityChanged?(false)
    XCTAssertFalse(presenter.hasIntegratedEndControl)
    presenter.update(on: template, identity: identity(), snapshot: snapshot(), endGuidance: {})
    XCTAssertEqual(display.shows.count, 2)
    display.completeShow(true)
    XCTAssertTrue(presenter.hasIntegratedEndControl)
  }

  func testNativePanelHasOnlyTheLiveFooterAndRealEndAction() throws {
    guard #available(iOS 27.0, *) else { return }
    let values = snapshot(distance: 1_200, duration: 90)
    let panel = CarPlayNativeTripPanelDisplay.makePanel(snapshot: values, endGuidance: {})
    let configuration = try XCTUnwrap(panel.buttonConfiguration)
    let end = try XCTUnwrap(configuration.primaryAction)
    XCTAssertNil(panel.title)
    XCTAssertTrue(panel.sections.isEmpty)
    XCTAssertFalse(panel.showsCloseButton)
    XCTAssertEqual(end.title, "×")
    XCTAssertEqual(end.textStyle, .cancel)
    XCTAssertNil(configuration.secondaryButton)
    let estimates = try XCTUnwrap(configuration.travelEstimates)
    XCTAssertEqual(estimates.distanceRemaining.converted(to: .meters).value, 1_200)
    XCTAssertEqual(estimates.timeRemaining, 90)
    configuration.travelEstimates = CarPlayNativeTripPanelDisplay.estimates(for: .empty)
    XCTAssertNil(configuration.travelEstimates)
  }

  func testPartialOrUnknownMetricsDoNotPublishInventedTravelEstimates() throws {
    guard #available(iOS 27.0, *) else { return }
    let partial = CarPlayTripMetrics.Snapshot(speedMetersPerSecond: 10, distanceMeters: 1_200,
                                             remainingTime: nil, arrivalDate: nil)
    let partialPanel = CarPlayNativeTripPanelDisplay.makePanel(snapshot: partial, endGuidance: {})
    XCTAssertNil(partialPanel.buttonConfiguration?.travelEstimates)
    XCTAssertEqual(partialPanel.sections.count, 1)
    XCTAssertEqual(partialPanel.sections.first?.items.count, 1)
    let details = CarPlayNativeTripPanelDisplay.unavailableDetails(for: partial)
    XCTAssertTrue(details.title.contains(DistanceFormatter.distanceString(fromMeters: 1_200)))
    XCTAssertTrue(details.detail.contains("—"))
    let unknownPanel = CarPlayNativeTripPanelDisplay.makePanel(snapshot: .empty, endGuidance: {})
    XCTAssertNil(unknownPanel.buttonConfiguration?.travelEstimates)
    XCTAssertEqual(unknownPanel.sections.count, 1)
    XCTAssertTrue(CarPlayNativeTripPanelDisplay.unavailableDetails(for: .empty).title.contains("—"))
    for invalid in [-1.0, .infinity, .nan] {
      for values in [(invalid, 60.0), (1_200.0, invalid)] {
        let malformed = CarPlayTripMetrics.Snapshot(speedMetersPerSecond: nil, distanceMeters: values.0,
                                                   remainingTime: values.1, arrivalDate: nil)
        let panel = CarPlayNativeTripPanelDisplay.makePanel(snapshot: malformed, endGuidance: {})
        XCTAssertNil(panel.buttonConfiguration?.travelEstimates)
        XCTAssertEqual(panel.sections.count, 1)
      }
    }
  }

  private func identity(latitude: Double = 25) -> CarPlayGuidanceIdentity {
    CarPlayGuidanceIdentity(kind: .direct, coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 45))!
  }

  private func snapshot(distance: Double = 1_000, duration: TimeInterval = 60) -> CarPlayTripMetrics.Snapshot {
    CarPlayTripMetrics.Snapshot(speedMetersPerSecond: 10, distanceMeters: distance,
                              remainingTime: duration, arrivalDate: Date().addingTimeInterval(duration))
  }

  private final class Display: CarPlayTripPanelDisplaying {
    struct Show {
      let template: CPMapTemplate
      let snapshot: CarPlayTripMetrics.Snapshot
      let endGuidance: () -> Void
      let completion: (Bool) -> Void
    }

    var visibilityChanged: ((Bool) -> Void)?
    var shows = [Show]()
    var updates = [CarPlayTripMetrics.Snapshot]()
    var hideCount = 0
    private var hideCompletion: (() -> Void)?

    func show(on template: CPMapTemplate, snapshot: CarPlayTripMetrics.Snapshot,
              endGuidance: @escaping () -> Void, completion: @escaping (Bool) -> Void) {
      shows.append(Show(template: template, snapshot: snapshot, endGuidance: endGuidance, completion: completion))
    }

    func update(snapshot: CarPlayTripMetrics.Snapshot) {
      updates.append(snapshot)
    }

    func hide(completion: @escaping () -> Void) {
      hideCount += 1
      hideCompletion = completion
    }

    func completeShow(_ success: Bool) {
      shows.last?.completion(success)
    }

    func completeHide() {
      let completion = hideCompletion
      hideCompletion = nil
      completion?()
    }
  }
}
