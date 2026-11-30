import CarPlay
import CoreLocation
@testable import Organic_Maps__Debug_
import XCTest

final class CarPlayRouterSharedSessionTests: XCTestCase {
  private var previousRouterType: MWMRouterType!
  private var router: CarPlayRouter!

  override func setUpWithError() throws {
    try super.setUpWithError()
    let map = try XCTUnwrap(MapViewController.shared())
    map.loadViewIfNeeded()
    previousRouterType = MWMRouter.type()
    MWMRouter.stopRouting()
    MWMRouter.enableAutoAddLastLocation(false)
    MWMRouter.setType(.ruler)
    router = CarPlayRouter()
    router.setRoutingPresentationActive(true)
  }

  override func tearDown() {
    router?.cancelNavigationSession()
    MWMRouter.stopRouting()
    if let previousRouterType {
      MWMRouter.setType(previousRouterType)
    }
    MWMRouter.enableAutoAddLastLocation(true)
    router = nil
    super.tearDown()
  }

  func testRulerPreviewSurvivesConnectingCarPlay() {
    seedEndpoints()

    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: true)
    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: false)

    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMRouter.points().map(\.title), ["Origin", "Destination"])
    XCTAssertFalse(MWMRouter.isMikshatDirectActive())
    XCTAssertNil(router.previewTrip)
  }

  func testRulerDestinationWithoutOriginSurvivesConnectingCarPlay() {
    MWMRouter.addPoint(point(type: .finish, title: "Destination", coordinate: 13))

    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: true)

    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMRouter.points().map(\.title), ["Destination"])
    XCTAssertNil(MWMRouter.startPoint())
    XCTAssertNil(router.restoredDirectTrip())
  }

  func testActiveDirectTripRestoresWithoutBuildingAVehicleRoute() throws {
    try startCoreDirectTrip()
    let originalPoints = MWMRouter.points().map(\.title)

    let trip = try XCTUnwrap(router.restoredDirectTrip())
    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: false)

    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
    XCTAssertTrue(router.matchesCurrentDestination(trip, routeType: .ruler))
    XCTAssertFalse(router.matchesCurrentDestination(trip, routeType: .vehicle))
    XCTAssertNil(trip.routeChoices.first?.userInfo)
  }

  func testVehicleRestorationDoesNotConsumeActiveDirectGuidance() throws {
    try startCoreDirectTrip()

    XCTAssertNil(router.restoredNavigationSession())

    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMRouter.pointsCount(), 2)
    XCTAssertEqual(MWMRouter.finishPoint()?.title, "Destination")
  }

  func testDirectPresentationUsesNoSystemRoadManeuverSession() throws {
    try startCoreDirectTrip()
    let originalPoints = MWMRouter.points().map(\.title)
    let trip = try XCTUnwrap(router.restoredDirectTrip())
    let template = CPMapTemplate()

    router.startDirectNavigationSession(forTrip: trip, template: template)
    router.startDirectNavigationSession(forTrip: trip, template: template)

    XCTAssertTrue(router.isDirectNavigationSession)
    XCTAssertTrue(router.currentTrip === trip)
    XCTAssertFalse(router.hasSystemNavigationSession, "Direct guidance must not create an empty road maneuver card.")
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
  }

  func testReplacingDirectPresentationKeepsTheCoreRouteAndDropsTheOldTrip() throws {
    try startCoreDirectTrip()
    let trip = try XCTUnwrap(router.restoredDirectTrip())
    router.startDirectNavigationSession(forTrip: trip, template: CPMapTemplate())
    let originalPoints = MWMRouter.points().map(\.title)

    router.cancelNavigationSession()

    XCTAssertNil(router.currentTrip)
    XCTAssertFalse(router.isDirectNavigationSession)
    XCTAssertFalse(router.hasSystemNavigationSession)
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
    let restored = try XCTUnwrap(router.restoredDirectTrip())
    router.startDirectNavigationSession(forTrip: restored, template: CPMapTemplate())
    XCTAssertTrue(router.currentTrip === restored)
    XCTAssertFalse(router.hasSystemNavigationSession)
  }

  func testStoppingDirectPresentationReturnsTheCoreToAnIdleMap() throws {
    try startCoreDirectTrip()
    let trip = try XCTUnwrap(router.restoredDirectTrip())
    router.startDirectNavigationSession(forTrip: trip, template: CPMapTemplate())

    router.cancelTrip()

    XCTAssertFalse(MWMRouter.isMikshatDirectActive())
    XCTAssertNil(router.currentTrip)
    XCTAssertNil(router.previewTrip)
    XCTAssertFalse(router.hasSystemNavigationSession)
    XCTAssertEqual(MWMRouter.pointsCount(), 0)
    XCTAssertEqual(MWMRouter.type(), .ruler)
  }

  func testRetiredCarPlayControlsWithoutAnOwnerCannotStartOrCancelGuidance() throws {
    try startCoreDirectTrip()
    let originalPoints = MWMRouter.points().map(\.title)
    let key = "mikshat_carplay_north_up"
    let previous = UserDefaults.standard.object(forKey: key)
    defer {
      if let previous { UserDefaults.standard.set(previous, forKey: key) }
      else { UserDefaults.standard.removeObject(forKey: key) }
    }
    UserDefaults.standard.set(true, forKey: key)

    let service = CarPlayService()
    service.activateLocationOrientationControl()
    service.cancelCurrentTrip(from: CPMapTemplate())
    service.mapTemplateDidCancelNavigation(CPMapTemplate())

    XCTAssertTrue(UserDefaults.standard.bool(forKey: key))
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
    XCTAssertEqual(MWMRouter.type(), .ruler)
  }

  func testEndingRulerPreviewDoesNotChangeTheSelectedRouter() {
    seedEndpoints()

    router.completeRouteAndRemovePoints()

    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMRouter.pointsCount(), 0)
  }

  func testStaleVehicleRecoveryDoesNotReplaceDirectGuidance() throws {
    try startCoreDirectTrip()
    let trip = try XCTUnwrap(router.restoredDirectTrip())

    router.updateStartPointAndRebuild(trip: trip)
    router.startRoute()

    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertTrue(router.matchesCurrentDestination(trip, routeType: .ruler))
  }

  func testEndingRestoredDirectTripClearsCoreDirectStateWithoutAPhoneHUD() throws {
    try startCoreDirectTrip()
    XCTAssertNil(MikshatNavigationCoordinator.directView)

    router.cancelTrip()

    XCTAssertFalse(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMRouter.pointsCount(), 0)
    XCTAssertNil(router.previewTrip)
  }

  func testChangedPhoneDestinationDoesNotMatchThePreviousCarPlayTrip() throws {
    MWMRouter.setType(.vehicle)
    seedEndpoints()
    let trip = try XCTUnwrap(currentTrip())
    XCTAssertTrue(router.matchesCurrentDestination(trip, routeType: .vehicle))

    MWMRouter.addPoint(point(type: .finish, title: "New destination", coordinate: 14))

    XCTAssertFalse(router.matchesCurrentDestination(trip, routeType: .vehicle))
  }

  func testOldTripDoesNotReceiveBuildErrorsForTheNewPhoneDestination() throws {
    MWMRouter.setType(.vehicle)
    seedEndpoints()
    router.previewTrip = try XCTUnwrap(currentTrip())
    let listener = SharedSessionRouterListener()
    router.addListener(listener)
    router.setRoutingPresentationActive(true)
    MWMRouter.addPoint(point(type: .finish, title: "New destination", coordinate: 14))

    router.processRouteBuilderEvent(with: .internalError, countries: [])
    router.didLocationUpdate([])

    XCTAssertEqual(listener.eventCount, 0)
  }

  func testDirectGuidanceDoesNotReceiveVehicleBuildErrors() throws {
    try startCoreDirectTrip()
    router.previewTrip = try XCTUnwrap(router.restoredDirectTrip())
    let listener = SharedSessionRouterListener()
    router.addListener(listener)
    router.setRoutingPresentationActive(true)

    router.processRouteBuilderEvent(with: .internalError, countries: [])
    router.didLocationUpdate([])

    XCTAssertEqual(listener.eventCount, 0)
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
    XCTAssertEqual(MWMRouter.type(), .ruler)
  }

  func testDisconnectDiscardsStaleTripWithoutReopeningPhonePreview() throws {
    MWMRouter.setType(.vehicle)
    seedEndpoints()
    router.previewTrip = try XCTUnwrap(currentTrip())
    router.setRoutingPresentationActive(true)
    MWMRouter.stopRouting()

    router.restorePhoneRoutingPresentation()
    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: false)

    XCTAssertNil(router.previewTrip)
    XCTAssertFalse(MWMRouter.isRoutingActive())
    XCTAssertFalse(MWMRouter.isOnRoute())
    XCTAssertEqual(MWMRouter.pointsCount(), 0)
    XCTAssertEqual(MWMNavigationDashboardManager.shared().state, .closed)
  }

  func testDisconnectPreservesActiveDirectGuidanceAndClosesPhonePreview() throws {
    try startCoreDirectTrip()
    router.previewTrip = try XCTUnwrap(router.restoredDirectTrip())
    router.setRoutingPresentationActive(true)
    let originalPoints = MWMRouter.points().map(\.title)

    for _ in 0..<3 {
      router.restorePhoneRoutingPresentation()
      router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: false)
      XCTAssertTrue(MWMRouter.isMikshatDirectActive())
      XCTAssertEqual(MWMRouter.type(), .ruler)
      XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
      XCTAssertEqual(MWMNavigationDashboardManager.shared().state, .closed)
      XCTAssertNil(router.previewTrip)
      router.setRoutingPresentationActive(true)
    }
  }

  func testDisconnectRestoresDestinationOnlyPreviewWithoutAddingAnOrigin() {
    MWMRouter.addPoint(point(type: .finish, title: "Destination", coordinate: 13))
    router.setRoutingPresentationActive(true)
    MWMRouter.hideNavigationMapControls()

    router.restorePhoneRoutingPresentation()

    XCTAssertNil(MWMRouter.startPoint())
    XCTAssertEqual(MWMRouter.points().map(\.title), ["Destination"])
    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertFalse(MWMRouter.isRoutingActive())
    XCTAssertEqual(MWMNavigationDashboardManager.shared().state, .prepare)
  }

  func testDisconnectRestoresBuiltPreviewWithoutRebuildingTheCoreRoute() {
    seedEndpoints()
    MWMRouter.rebuild(withBestRouter: false)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      MWMNavigationDashboardManager.shared().state == .ready
    }, object: nil)
    wait(for: [ready], timeout: 5)
    XCTAssertTrue(MWMRouter.isRouteValid())
    router.setRoutingPresentationActive(true)
    MWMRouter.hideNavigationMapControls()

    router.restorePhoneRoutingPresentation()

    XCTAssertTrue(MWMRouter.isRouteValid(), "Returning the map must not start another route build.")
    XCTAssertFalse(MWMRouter.isOnRoute())
    XCTAssertEqual(MWMRouter.points().map(\.title), ["Origin", "Destination"])
    XCTAssertEqual(MWMRouter.type(), .ruler)
    XCTAssertEqual(MWMNavigationDashboardManager.shared().state, .ready)
  }

  func testCarPlayDirectEntryWithoutPreparedDestinationKeepsThePhoneSelectionAndCoreIdle() async {
    await MainActor.run {
      let previousChoice = MikshatNavigationCoordinator.compassSelected
      defer { MikshatNavigationCoordinator.compassSelected = previousChoice }
      MikshatNavigationCoordinator.compassSelected = true
      let controller = MapViewController.shared()
      let presented = controller?.presentedViewController

      let started = MikshatNavigationCoordinator.startCarPlayDirectNavigation(
        to: point(type: .finish, title: "Unprepared destination", coordinate: 15)
      )

      XCTAssertFalse(started)
      XCTAssertEqual(MWMRouter.pointsCount(), 0)
      XCTAssertFalse(MWMRouter.isMikshatDirectActive())
      XCTAssertFalse(MikshatNavigationCoordinator.isDirectActive)
      XCTAssertTrue(MikshatNavigationCoordinator.compassSelected)
      XCTAssertTrue(controller?.presentedViewController === presented)
    }
  }

  func testCarPlayDirectEntryDoesNotReplaceAnAlreadyActiveCoreJourney() async throws {
    try await MainActor.run {
      try startCoreDirectTrip()
      let originalPoints = MWMRouter.points().map(\.title)
      let originalFinish = try XCTUnwrap(MWMRouter.finishPoint())

      let started = MikshatNavigationCoordinator.startCarPlayDirectNavigation(
        to: point(type: .finish, title: "Delayed replacement", coordinate: 15)
      )

      XCTAssertFalse(started)
      XCTAssertTrue(MWMRouter.isMikshatDirectActive())
      XCTAssertEqual(MWMRouter.type(), .ruler)
      XCTAssertEqual(MWMRouter.points().map(\.title), originalPoints)
      XCTAssertEqual(MWMRouter.finishPoint()?.latitude, originalFinish.latitude)
      XCTAssertEqual(MWMRouter.finishPoint()?.longitude, originalFinish.longitude)
      XCTAssertFalse(MikshatNavigationCoordinator.isDirectActive)
    }
  }

  private func seedEndpoints() {
    MWMRouter.addPoint(point(type: .start, title: "Origin", coordinate: 10))
    MWMRouter.addPoint(point(type: .finish, title: "Destination", coordinate: 13))
  }

  private func startCoreDirectTrip() throws {
    seedEndpoints()
    let start = try XCTUnwrap(MWMRouter.startPoint())
    let end = try XCTUnwrap(MWMRouter.finishPoint())
    MWMRouter.beginMikshatDirect(from: CLLocationCoordinate2D(latitude: start.latitude, longitude: start.longitude),
                                to: CLLocationCoordinate2D(latitude: end.latitude, longitude: end.longitude))
    XCTAssertTrue(MWMRouter.isMikshatDirectActive())
  }

  private func currentTrip() -> CPTrip? {
    guard let start = MWMRouter.startPoint(), let end = MWMRouter.finishPoint() else { return nil }
    return router.createTrip(startPoint: start, endPoint: end)
  }

  private func point(type: MWMRoutePointType, title: String, coordinate: Double) -> MWMRoutePoint {
    MWMRoutePoint(cgPoint: CGPoint(x: coordinate, y: coordinate), title: title,
                  subtitle: nil, type: type, intermediateIndex: 0)
  }
}

private final class SharedSessionRouterListener: CarPlayRouterListener {
  private(set) var eventCount = 0

  func didCreateRoute(routeInfo: RouteInfo, trip: CPTrip) { eventCount += 1 }
  func didUpdateRouteInfo(_ routeInfo: RouteInfo, forTrip trip: CPTrip) { eventCount += 1 }
  func didFailureBuildRoute(forTrip trip: CPTrip, code: RouterResultCode, countries: [String]) { eventCount += 1 }
  func routeDidFinish(_ trip: CPTrip) { eventCount += 1 }
}
