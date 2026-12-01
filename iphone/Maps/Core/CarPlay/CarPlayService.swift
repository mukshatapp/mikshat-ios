import CarPlay
import CoreLocation
import Contacts

private enum RoutingOwner {
  case device
  case carPlay
}

private struct CarPlaySpeedState {
  var currentSpeedMps: Double = -1
  var speedLimitMps: Double?
  var isCameraOnRoute = false
  var cameraSpeedLimitMps: Double?
}

// Retiring templates can finish their lifecycle after leaving the controller's stack.
final class CarPlayTemplateSession {
  private let templates = NSHashTable<CPTemplate>(options: [.weakMemory, .objectPointerPersonality])

  func register(_ template: CPTemplate) {
    templates.add(template)
  }

  func contains(_ template: CPTemplate) -> Bool {
    templates.contains(template)
  }

  func invalidate() {
    templates.removeAllObjects()
  }
}

/// The system cancellation callback identifies only a map template, not a trip.
/// Give each guidance session its own real template so an old callback cannot
/// acquire authority over a replacement destination on the same screen.
final class CarPlayGuidanceTemplateSession {
  private weak var template: CPMapTemplate?
  private var identity: CarPlayGuidanceIdentity?
  private(set) var generation: UInt64 = 0

  func makeTemplate(for identity: CarPlayGuidanceIdentity, positionMode: MWMMyPositionMode) -> CPMapTemplate {
    let template = MapTemplateBuilder.buildNavigationTemplate(positionMode: positionMode)
    generation &+= 1
    self.template = template
    self.identity = identity
    return template
  }

  func matches(_ template: CPMapTemplate, identity: CarPlayGuidanceIdentity) -> Bool {
    self.template === template && self.identity == identity
  }

  func invalidate() {
    generation &+= 1
    template = nil
    identity = nil
  }
}

@objc(MWMCarPlayService)
final class CarPlayService: NSObject {
  private enum Constants {
    static let openCarPlayURL = URL(string: "om://carplay")
    /// Fraction of the viewport the map is moved by, repeated while a pan button is held.
    static let panStep: CGFloat = 0.1
    /// Fraction of the viewport the map is moved by once, when a pan button is released.
    static let panEndedStep: CGFloat = 0.25
  }

  @objc static let shared = CarPlayService()

  @objc var isCarplayActivated: Bool {
    effectiveDisplay != .device
  }

  private var searchService: CarPlaySearchService?
  private var bookmarkListObserver: CarPlayBookmarkListObserver?
  private var router: CarPlayRouter?
  private var window: CPWindow?
  private var dashboardWindow: UIWindow?
  private weak var dashboardScene: CPTemplateApplicationDashboardScene?
  private var dashboardController: CPDashboardController?
  private var interfaceController: CPInterfaceController?
  private var sessionConfiguration: CPSessionConfiguration?
  private var mapState = CarPlayMapOwnershipState()
  // Layout can run while the shared map is moving, before attachedDisplay is updated.
  private var transitioningTo: CarPlayMapDisplay?
  private var routingOwner: RoutingOwner?
  private var isCarPlayRouterSubscribed = false
  private var needsCarPlayRoutingRestore = false
  private var isPhoneSceneConnected = false
  private var activeCarPlayDisplay: CarPlayMapDisplay?
  private var phoneModeAlert: CPAlertTemplate?
  private var isTemplateOperationInProgress = false
  private weak var visibleCarPlayTemplate: CPTemplate?
  private let templateSession = CarPlayTemplateSession()
  private let guidanceTemplateSession = CarPlayGuidanceTemplateSession()
  private var currentViewPortState: CPViewPortState = .default
  private var speedState = CarPlaySpeedState()
  private var sharedGuidance = CarPlaySharedGuidanceState()
  private var tripMetrics = CarPlayTripMetrics()
  private var tripSnapshot = CarPlayTripMetrics.Snapshot.empty
  private var guidanceTimer: Timer?
  private var directGuidanceObserver: NSObjectProtocol?
  private weak var tripInformationTemplate: CPInformationTemplate?
  private var pendingNorthUp: Bool?
  private var needsGuidanceRootPresentation = false
  private var isSavingLocation = false
  private var destinationSelection = CarPlayDestinationSelectionState()
  private weak var destinationModeTemplate: CPGridTemplate?
  private var presentationGeneration: UInt64 = 0
  private var guidanceStartup: (mode: String, startedAt: TimeInterval,
                                identity: CarPlayGuidanceIdentity?, selectionToken: UInt64?)?

  var isNorthUp: Bool {
    UserDefaults.standard.object(forKey: "mikshat_carplay_north_up") as? Bool ?? true
  }

  private var currentPositionMode: MWMMyPositionMode {
    MapViewController.shared()?.currentPositionMode ?? .pendingPosition
  }

  var mapPositionMode: MWMMyPositionMode { currentPositionMode }

  var isSpeedCamActivated: Bool {
    set {
      router?.updateSpeedCameraMode(newValue ? .always : .never)
    }
    get {
      let mode: SpeedCameraManagerMode = router?.speedCameraMode ?? .never
      return mode == .always ? true : false
    }
  }

  var isKeyboardLimited: Bool {
    sessionConfiguration?.limitedUserInterfaces.contains(.keyboard) ?? false
  }

  private var carplayVC: CarPlayMapViewController? {
    window?.rootViewController as? CarPlayMapViewController
  }

  private var dashboardVC: CarPlayDashboardMapViewController? {
    dashboardWindow?.rootViewController as? CarPlayDashboardMapViewController
  }

  private var rootMapTemplate: CPMapTemplate? {
    interfaceController?.rootTemplate as? CPMapTemplate
  }

  private var isOnRoute: Bool {
    MWMRouter.isOnRoute() || MWMRouter.isMikshatDirectActive()
  }

  private func ownsMapTemplate(_ template: CPMapTemplate) -> Bool {
    window != nil && routingOwner == .carPlay && effectiveDisplay != .device &&
      templateSession.contains(template) &&
      interfaceController?.templates.contains(where: { $0 === template }) == true
  }

  @objc var carplayLayoutMargins: UIEdgeInsets {
    switch effectiveDisplay {
    case .device:
      return .zero
    case .mainCarPlay:
      carplayVC?.view.layoutIfNeeded()
      return carplayVC?.mapWidgetLayoutMargins ?? .zero
    case .dashboardCarPlay:
      dashboardVC?.view.layoutIfNeeded()
      return dashboardVC?.mapWidgetLayoutMargins ?? .zero
    }
  }

  var preparedToPreviewTrips: [CPTrip] = []
  private var searchText = ""

  func setup(window: CPWindow, interfaceController: CPInterfaceController) {
    let isNewSession = self.window !== window || self.interfaceController !== interfaceController
    let replacesConnectedSession = isNewSession && self.interfaceController != nil

    if isNewSession {
      presentationGeneration &+= 1
      guidanceTemplateSession.invalidate()
      destinationSelection.invalidate()
      destinationModeTemplate = nil
      carplayVC?.hideTripInformation()
      templateSession.invalidate()
      phoneModeAlert = nil
      isTemplateOperationInProgress = false
      visibleCarPlayTemplate = nil
      preparedToPreviewTrips = []
    }
    if self.interfaceController !== interfaceController {
      self.interfaceController?.delegate = nil
    }
    if replacesConnectedSession {
      router?.cancelNavigationSession()
    }
    if self.window !== window {
      carplayVC?.removeMapView()
    }
    self.window = window
    self.interfaceController = interfaceController
    self.interfaceController?.delegate = self
    if isNewSession {
      bookmarkListObserver?.invalidate()
      bookmarkListObserver = CarPlayBookmarkListObserver(
        templates: { [weak self] in self?.interfaceController?.templates ?? [] },
        popTo: { [weak self] template in
          guard let self, let interfaceController = self.interfaceController else { return }
          interfaceController.pop(to: template, animated: false, completion: templateCompletion)
        }
      )
    }

    let configuration = CPSessionConfiguration(delegate: self)
    sessionConfiguration = configuration
    searchService = searchService ?? CarPlaySearchService()
    let router = ensureRouter()

    applyRootViewController()
    // Attach the one shared map even when CarPlay connects before the phone scene creates a window.
    updateMapPlacement()

    updateContentStyle(configuration.contentStyle)
    if isNewSession || rootMapTemplate == nil {
      configureRootTemplate(using: router)
    } else {
      // Reusing a connected CarPlay session does not run setRootTemplate again, so refresh its UI.
      restoreCarPlayTemplateUI()
    }
    updatePhoneModeAlert()
    synchronizeSharedGuidance()
  }

  func setupDashboard(scene: CPTemplateApplicationDashboardScene,
                      window: UIWindow,
                      dashboardController: CPDashboardController) {
    if dashboardWindow !== window {
      dashboardVC?.removeMapView()
    }
    dashboardScene = scene
    dashboardWindow = window
    if !(window.rootViewController is CarPlayDashboardMapViewController) {
      window.rootViewController = CarPlayDashboardMapViewController()
    }
    _ = ensureRouter()
    self.dashboardController = dashboardController
    updateMapPlacement()
    updateMapPlaceholders()
    refreshSpeedStateFromRoutingManager()
    renderSpeedState()
  }

  private func updateDashboardButtons() {
    guard let dashboardController else { return }
    dashboardController.shortcutButtons = DashboardBuilder.buildShortcutButtons(
      isMapOnPhone: mapState.isPhoneSelected,
      openCarPlay: { [weak self] in
        self?.openMainCarPlay()
      }
    )
  }

  private func updateMapPlaceholders() {
    dashboardVC?.setPhoneModePlaceholderVisible(mapState.isPhoneSelected)
    updateDashboardButtons()
  }

  func showOnPhone() {
    mapState.selectPhone()
    updateMapPlacement()
  }

  func openMainCarPlay() {
    activateMainCarPlay()
    guard let dashboardScene, let url = Constants.openCarPlayURL else { return }
    dashboardScene.open(url, options: nil)
  }

  func handleOpenCarPlayURL(_ url: URL) -> Bool {
    guard let openCarPlayURL = Constants.openCarPlayURL, url == openCarPlayURL else { return false }
    activateMainCarPlay()
    return true
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    handleCarPlaySceneActivation(scene)
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    handleCarPlaySceneActivation(scene)
  }

  private func handleCarPlaySceneActivation(_ scene: UIScene) {
    if scene is CPTemplateApplicationDashboardScene {
      activeCarPlayDisplay = .dashboardCarPlay
    } else if scene is CPTemplateApplicationScene {
      // CarPlay opens Main when the Dashboard map widget is tapped without invoking our Dashboard controls.
      // Treat that scene activation as an explicit request to move the shared map back to the car.
      activateMainCarPlay()
      return
    } else {
      return
    }
    updateMapPlacement()
  }

  func phoneSceneDidConnect() {
    isPhoneSceneConnected = true
    updateMapPlacement()
  }

  func phoneSceneDidDisconnect() {
    isPhoneSceneConnected = false
    mapState.phoneDidDisconnect()
    updateMapPlacement()
  }

  private func activateMainCarPlay() {
    mapState.selectCar()
    activeCarPlayDisplay = .mainCarPlay
    updateMapPlacement()
  }

  private func updateMapPlacement() {
    guard let destination = mapState.desiredDisplay(for: mapAvailability), mapState.attachedDisplay != destination || !isMapAttached(to: destination) else { return }
    moveMap(to: destination)
  }

  private func moveMap(to destination: CarPlayMapDisplay) {
    guard let mapVC = MapViewController.shared() else {
      return
    }
    mapVC.loadViewIfNeeded()
    guard isAvailable(destination) else {
      return
    }

    let mapWasOnPhone = mapVC.mapView.superview === mapVC.view
    transitioningTo = destination
    defer { transitioningTo = nil }

    // Detach from both CarPlay containers first. Phone detachment is handled by
    // enableCarPlayRepresentation because it also installs the existing phone placeholder.
    carplayVC?.removeMapView()
    dashboardVC?.removeMapView()
    mapVC.remove(self)

    switch destination {
    case .device:
      guidanceStartup = nil
      guidanceTemplateSession.invalidate()
      if !mapWasOnPhone {
        mapVC.disableCarPlayRepresentation()
      }
    case .mainCarPlay:
      guard let window, let carplayVC else {
        return
      }
      if mapWasOnPhone {
        mapVC.enableCarPlayRepresentation()
      }
      carplayVC.addMapView(mapVC.mapView, mapButtonSafeAreaLayoutGuide: window.mapButtonSafeAreaLayoutGuide)
      mapVC.add(self)
    case .dashboardCarPlay:
      guard let dashboardVC else {
        return
      }
      if mapWasOnPhone {
        mapVC.enableCarPlayRepresentation()
      }
      dashboardVC.addMapView(mapVC.mapView)
      mapVC.add(self)
    }

    mapState.didAttach(to: destination)
    updateMapPlaceholders()
    updatePresentation(for: destination)
    assertSingleMapOwner(mapVC)
  }

  private func updatePresentation(for destination: CarPlayMapDisplay) {
    updateRoutingPresentation(for: destination)

    let toDevice = destination == .device
    FrameworkHelper.updatePositionArrowOffset(toDevice, offset: toDevice ? 0 : 5)
    if toDevice {
      CarPlayWindowScaleAdjuster.restorePhoneScale()
    } else if let destinationWindow = window(for: destination) {
      CarPlayWindowScaleAdjuster.applyCarPlayScale(destinationWindow)
    }

    switch destination {
    case .device:
      break
    case .mainCarPlay:
      carplayVC?.view.layoutIfNeeded()
      // CPInterfaceController owns the template stack. Moving the shared map must not rebuild it:
      // doing so while Main CarPlay appears can race the transition and drop its buttons.
      updateVisibleViewPortState(currentViewPortState)
    case .dashboardCarPlay:
      dashboardVC?.view.layoutIfNeeded()
      dashboardVC?.updateVisibleViewport()
    }

    if destination != .device {
      refreshSpeedStateFromRoutingManager()
      if currentPositionMode == .follow || currentPositionMode == .followAndRotate {
        pendingNorthUp = isNorthUp
        reconcileMapOrientation(currentPositionMode)
      }
    }
    renderSpeedState()
    MWMMapWidgetsHelper.updateLayoutForAvailableArea()
    ThemeManager.invalidate()
    updatePhoneModeAlert()
  }

  private func updateRoutingPresentation(for display: CarPlayMapDisplay) {
    let destination: RoutingOwner = display == .device ? .device : .carPlay
    guard routingOwner != destination, let router else { return }
    presentationGeneration &+= 1

    switch destination {
    case .device:
      destinationSelection.invalidate()
      destinationModeTemplate = nil
      carplayVC?.hideTripInformation()
      router.removeListener(self)
      router.restorePhoneRoutingPresentation()
      needsCarPlayRoutingRestore = false
      pendingNorthUp = nil
      preparedToPreviewTrips = []
    case .carPlay:
      if !isCarPlayRouterSubscribed {
        router.subscribeToEvents()
        isCarPlayRouterSubscribed = true
      }
      router.addListener(self)
      router.setRoutingPresentationActive(true)
      router.setupCarPlaySpeedCameraMode()
      MWMRouter.unsubscribeFromEvents()
      MWMRouter.hideNavigationMapControls()
      needsCarPlayRoutingRestore = routingOwner == .device
    }

    routingOwner = destination
  }

  private func restoreCarPlayTemplateUI() {
    guard let mapTemplate = rootMapTemplate else {
      return
    }

    mapTemplate.mapDelegate = self
    mapTemplate.tripEstimateStyle = rootTemplateStyle
    if MapTemplateBuilder.isPanning(mapTemplate) {
      MapTemplateBuilder.configurePanUI(mapTemplate)
      return
    }
    if let info = mapTemplate.userInfo as? MapInfo {
      switch info.type {
      case CPConstants.TemplateType.navigation:
        configureNavigationUI(mapTemplate)
      case CPConstants.TemplateType.main:
        MapTemplateBuilder.configureBaseUI(
          mapTemplate,
          positionMode: currentPositionMode,
          isOnRoute: isOnRoute
        )
      default:
        break
      }
    }
    processMyPositionStateModeEvent(currentPositionMode)
  }

  private func restoreCarPlayRoutingStateIfNeeded() {
    guard needsCarPlayRoutingRestore,
          mapState.attachedDisplay != .device,
          let router,
          let mapTemplate = rootMapTemplate
    else {
      return
    }

    needsCarPlayRoutingRestore = false
    mapTemplate.mapDelegate = self
    mapTemplate.tripEstimateStyle = rootTemplateStyle

    if currentGuidanceIdentity() != nil {
      synchronizeSharedGuidance()
      return
    }

    if let (trip, routeInfo) = router.restoredNavigationSession() {
      configureNavigationUI(mapTemplate)
      router.startNavigationSession(forTrip: trip, template: mapTemplate, isRestoring: true)
      mapTemplate.updateEstimates(routeInfo.tripTravelEstimates, for: trip)
      updateSpeedState(routeInfo: routeInfo)
      updateVisibleViewPortState(.navigation)
      return
    }

    MapTemplateBuilder.configureBaseUI(
      mapTemplate,
      positionMode: currentPositionMode,
      isOnRoute: isOnRoute
    )
    resetRouteSpeedState()
    updateVisibleViewPortState(.default)
    FrameworkHelper.rotateMap(0.0, animated: false)
    router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: false)
  }

  private func configureRootTemplate(using router: CarPlayRouter) {
    // This path restores the routing UI itself; do not repeat it from the root-template completion.
    needsCarPlayRoutingRestore = false
    guard mapState.attachedDisplay != .device else {
      applyBaseRootTemplate()
      return
    }

    if MWMRouter.isMikshatDirectActive() {
      applyBaseRootTemplate()
      return
    }

    if let sessionData = router.restoredNavigationSession() {
      applyNavigationRootTemplate(trip: sessionData.0, routeInfo: sessionData.1)
    } else {
      applyBaseRootTemplate()
      router.restoreTripPreviewOnCarplay(beforeRootTemplateDidAppear: true)
    }
  }

  private func ensureRouter() -> CarPlayRouter {
    if let router {
      return router
    }

    let router = CarPlayRouter()
    // Camera show/clear callbacks keep the cached CarPlay UI state exact while the phone owns routing.
    // Other route and TTS processing remains disabled until routingOwner switches to CarPlay.
    router.subscribeToEvents()
    isCarPlayRouterSubscribed = true
    self.router = router
    startGuidanceObservation()
    return router
  }

  private func updatePhoneModeAlert() {
    guard let interfaceController else { return }
    let shouldPresent = mapState.isPhoneSelected

    if shouldPresent, rootMapTemplate == nil {
      return
    }

    if isTemplateOperationInProgress {
      return
    }

    if shouldPresent {
      if let phoneModeAlert, interfaceController.presentedTemplate === phoneModeAlert {
        return
      }
      if interfaceController.presentedTemplate != nil {
        dismissPresentedTemplate(on: interfaceController)
        return
      }
      presentPhoneModeAlert(on: interfaceController)
      return
    }

    guard let phoneModeAlert,
          interfaceController.presentedTemplate === phoneModeAlert
    else {
      phoneModeAlert = nil
      restoreCarPlayRoutingStateIfNeeded()
      return
    }
    dismissPresentedTemplate(on: interfaceController)
  }

  private func presentPhoneModeAlert(on interfaceController: CPInterfaceController) {
    let switchToCarAction = CPAlertAction(
      title: L("car_continue_in_the_car"),
      style: .default,
      handler: { [weak self] _ in
        self?.activateMainCarPlay()
      }
    )
    let alert = CPAlertTemplate(
      titleVariants: [L("car_used_on_the_phone_screen")],
      actions: [switchToCarAction]
    )
    phoneModeAlert = alert
    isTemplateOperationInProgress = true
    templateSession.register(alert)

    interfaceController.presentTemplate(alert, animated: false) { [weak self, weak interfaceController] success, error in
      guard let self, self.interfaceController === interfaceController,
            templateSession.contains(alert) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      if !success {
        phoneModeAlert = nil
        return
      }
      updatePhoneModeAlert()
    }
  }

  private func dismissPresentedTemplate(on interfaceController: CPInterfaceController) {
    guard let dismissedTemplate = interfaceController.presentedTemplate else { return }
    isTemplateOperationInProgress = true
    interfaceController.dismissTemplate(animated: false) { [weak self, weak interfaceController] success, error in
      guard let self, self.interfaceController === interfaceController,
            templateSession.contains(dismissedTemplate) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      guard success else { return }
      phoneModeAlert = nil
      updatePhoneModeAlert()
    }
  }

  func destroyDashboard(window disconnectedWindow: UIWindow) {
    guard dashboardWindow === disconnectedWindow else {
      return
    }

    dashboardVC?.removeMapView()
    dashboardScene = nil
    dashboardController = nil
    dashboardWindow = nil
    if activeCarPlayDisplay == .dashboardCarPlay {
      activeCarPlayDisplay = nil
    }
    updateMapPlacement()
    teardownRouterIfCarPlayDisconnected()
  }

  func destroy(window disconnectedWindow: CPWindow) {
    guard window === disconnectedWindow else {
      return
    }

    presentationGeneration &+= 1
    guidanceTemplateSession.invalidate()
    destinationSelection.invalidate()
    destinationModeTemplate = nil
    carplayVC?.hideTripInformation()
    carplayVC?.removeMapView()
    bookmarkListObserver?.invalidate()
    bookmarkListObserver = nil
    templateSession.invalidate()
    interfaceController?.delegate = nil
    window = nil
    interfaceController = nil
    sessionConfiguration = nil
    searchService = nil
    phoneModeAlert = nil
    isTemplateOperationInProgress = false
    visibleCarPlayTemplate = nil
    if activeCarPlayDisplay == .mainCarPlay {
      activeCarPlayDisplay = nil
    }

    updateMapPlacement()

    if dashboardWindow != nil {
      router?.cancelNavigationSession()
    }
    teardownRouterIfCarPlayDisconnected()
  }

  func destroy() {
    guard let window else { return }
    destroy(window: window)
  }

  private func teardownRouterIfCarPlayDisconnected() {
    guard window == nil, dashboardWindow == nil, let router else { return }
    // moveMap() may not run on disconnect, so hand routing back here too. No-op if already phone-owned.
    updateRoutingPresentation(for: .device)
    if isCarPlayRouterSubscribed {
      router.removeListener(self)
      router.unsubscribeFromEvents()
      isCarPlayRouterSubscribed = false
    }
    router.cancelNavigationSession()
    stopGuidanceObservation()
    self.router = nil
    routingOwner = .device
    needsCarPlayRoutingRestore = false
    preparedToPreviewTrips = []
    mapState.reset()
    speedState = CarPlaySpeedState()
  }

  private var mapAvailability: CarPlayMapAvailability {
    CarPlayMapAvailability(
      isDeviceConnected: isPhoneSceneConnected && MapViewController.shared() != nil,
      isMainCarPlayConnected: window != nil && interfaceController != nil && carplayVC != nil,
      isDashboardConnected: dashboardWindow != nil && dashboardVC != nil,
      isMainCarPlayVisible: visibleCarPlayTemplate != nil,
      activeCarPlayDisplay: activeCarPlayDisplay
    )
  }

  private func isAvailable(_ display: CarPlayMapDisplay) -> Bool {
    mapAvailability.contains(display)
  }

  private func isMapAttached(to display: CarPlayMapDisplay) -> Bool {
    guard let mapVC = MapViewController.shared() else { return false }
    switch display {
    case .device:
      return mapVC.mapView.superview === mapVC.view
    case .mainCarPlay:
      return carplayVC?.mapView === mapVC.mapView
    case .dashboardCarPlay:
      return dashboardVC?.mapView === mapVC.mapView
    }
  }

  private func window(for display: CarPlayMapDisplay) -> UIWindow? {
    switch display {
    case .device:
      return MapsAppDelegate.theApp().window
    case .mainCarPlay:
      return window
    case .dashboardCarPlay:
      return dashboardWindow
    }
  }

  private var effectiveDisplay: CarPlayMapDisplay {
    transitioningTo ?? mapState.attachedDisplay
  }

  private func applyRootViewController() {
    guard let window else { return }
    if !(window.rootViewController is CarPlayMapViewController) {
      window.rootViewController = UIStoryboard.instance(.carPlay).instantiateInitialViewController()
    }
  }

  private func assertSingleMapOwner(_ mapVC: MapViewController) {
    let owners = [
      mapVC.mapView.superview === mapVC.view,
      carplayVC?.mapView === mapVC.mapView,
      dashboardVC?.mapView === mapVC.mapView,
    ].filter { $0 }.count
    assert(owners == 1, "The shared map must have exactly one owner, got \(owners)")
  }

  @objc func interfaceStyle() -> UIUserInterfaceStyle {
    if effectiveDisplay == .dashboardCarPlay,
       dashboardWindow?.traitCollection.userInterfaceIdiom == .carPlay {
      return dashboardWindow?.traitCollection.userInterfaceStyle ?? .unspecified
    }
    if let window = window,
       window.traitCollection.userInterfaceIdiom == .carPlay {
      return rootTemplateStyle == .dark ? .dark : .light
    }
    return .unspecified
  }

  /// Template controls, such as map buttons, follow the car's appearance and screen, which the window traits carry.
  /// The map follows contentStyle instead: the car's map style, which "Always Show Dark Maps" keeps dark.
  var templateTraitCollection: UITraitCollection {
    window?.traitCollection ?? .current
  }

  /// Rebuilds the map buttons, whose focused images are resolved for the car's appearance.
  func updateMapButtonsAppearance() {
    // The trip finished alert hides all the buttons.
    for template in interfaceController?.templates.compactMap({ $0 as? CPMapTemplate }) ?? [] {
      guard !template.mapButtons.isEmpty else { continue }
      if MapTemplateBuilder.isPanning(template) {
        MapTemplateBuilder.configurePanUI(template)
      } else {
        MapTemplateBuilder.setupMapButtons(template)
      }
    }
  }

  private func updateContentStyle(_ contentStyle: CPContentStyle) {
    rootTemplateStyle = contentStyle == .dark ? .dark : .light
    // Update the current map style in accordance with the CarPlay content theme.
    ThemeManager.invalidate()
  }

  private var rootTemplateStyle: CPTripEstimateStyle = .light {
    didSet {
      (interfaceController?.rootTemplate as? CPMapTemplate)?.tripEstimateStyle = rootTemplateStyle
    }
  }

  private func applyBaseRootTemplate() {
    guidanceTemplateSession.invalidate()
    let mapTemplate = MapTemplateBuilder.buildBaseTemplate(positionMode: currentPositionMode, isOnRoute: isOnRoute)
    mapTemplate.mapDelegate = self
    mapTemplate.tripEstimateStyle = rootTemplateStyle
    guard let interfaceController else { return }
    isTemplateOperationInProgress = true
    templateSession.register(mapTemplate)
    interfaceController.setRootTemplate(mapTemplate, animated: true) { [weak self, weak interfaceController] success, error in
      guard let self, self.interfaceController === interfaceController,
            templateSession.contains(mapTemplate) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      if success {
        restoreCarPlayTemplateUI()
        updatePhoneModeAlert()
        synchronizeSharedGuidance()
      }
    }
    restoreAcknowledgedNorthBearing(animated: false)
  }

  private func applyNavigationRootTemplate(trip: CPTrip, routeInfo: RouteInfo) {
    guard let identity = currentGuidanceIdentity() else {
      applyBaseRootTemplate()
      return
    }
    let mapTemplate = guidanceTemplateSession.makeTemplate(for: identity, positionMode: currentPositionMode)
    mapTemplate.mapDelegate = self
    guard let interfaceController else { return }
    carplayVC?.hideTripInformation()
    router?.cancelNavigationSession()
    isTemplateOperationInProgress = true
    templateSession.register(mapTemplate)
    interfaceController.setRootTemplate(mapTemplate, animated: true) { [weak self, weak interfaceController] success, error in
      guard let self, self.interfaceController === interfaceController,
            templateSession.contains(mapTemplate) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      if success, guidanceTemplateSession.matches(mapTemplate, identity: identity), currentGuidanceIdentity() == identity {
        restoreCarPlayTemplateUI()
        updatePhoneModeAlert()
        router?.startNavigationSession(forTrip: trip, template: mapTemplate, isRestoring: true)
        synchronizeSharedGuidance()
      } else if success {
        reconcileAfterStaleGuidanceRoot()
      } else if error == nil {
        LOG(.warning, "CarPlay failed to install the navigation root template")
      }
    }
    mapTemplate.tripEstimateStyle = rootTemplateStyle
    mapTemplate.updateEstimates(routeInfo.tripTravelEstimates, for: trip)

    updateSpeedState(routeInfo: routeInfo)
  }

  func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) {
    if let interfaceController = interfaceController, !isTemplateOperationInProgress {
      switch templateToPush {
      case let search as CPSearchTemplate:
        search.delegate = self
        searchText = ""
      case let map as CPMapTemplate:
        map.mapDelegate = self
      default:
        break
      }
      templateSession.register(templateToPush)
      isTemplateOperationInProgress = true
      interfaceController.pushTemplate(templateToPush, animated: animated) { [weak self, weak interfaceController] success, error in
        guard let self, self.interfaceController === interfaceController,
              templateSession.contains(templateToPush) else { return }
        isTemplateOperationInProgress = false
        templateCompletion(success, error)
        updatePhoneModeAlert()
      }
    }
  }

  func popTemplate(animated: Bool) {
    interfaceController?.popTemplate(animated: animated, completion: templateCompletion)
  }

  func performMapActionAfterDismissingOptions(for mapTemplate: CPMapTemplate,
                                             action: @escaping (CPMapTemplate) -> Void) {
    guard !isTemplateOperationInProgress, effectiveDisplay != .device,
          let interfaceController, interfaceController.topTemplate is CPGridTemplate,
          templateSession.contains(mapTemplate),
          interfaceController.templates.dropLast().last === mapTemplate else { return }
    let guidance = currentGuidanceIdentity()
    isTemplateOperationInProgress = true
    interfaceController.popTemplate(animated: false) { [weak self, weak interfaceController, weak mapTemplate] success, error in
      guard let self, let interfaceController, let mapTemplate,
            self.interfaceController === interfaceController, templateSession.contains(mapTemplate) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      guard success, effectiveDisplay != .device,
            interfaceController.topTemplate === mapTemplate,
            currentGuidanceIdentity() == guidance else { return }
      action(mapTemplate)
    }
  }

  func presentAlert(_ template: CPAlertTemplate, animated: Bool) {
    guard let interfaceController else { return }
    templateSession.register(template)
    let present = { [weak self, weak interfaceController] in
      guard let self, let interfaceController,
            self.interfaceController === interfaceController, templateSession.contains(template)
      else {
        return
      }
      interfaceController.presentTemplate(template, animated: animated, completion: templateCompletion)
    }
    guard interfaceController.presentedTemplate != nil else {
      present()
      return
    }
    interfaceController.dismissTemplate(animated: false) { [weak self] success, error in
      self?.templateCompletion(success, error)
      guard success else { return }
      present()
    }
  }

  func cancelCurrentTrip() {
    LOG(.info, "Cancel current trip")
    guidanceStartup = nil
    guidanceTemplateSession.invalidate()
    destinationSelection.invalidate()
    destinationModeTemplate = nil
    carplayVC?.hideTripInformation()
    router?.cancelTrip()
    sharedGuidance.reset()
    tripMetrics.reset()
    tripSnapshot = .empty
    resetRouteSpeedState()
    updateMapTemplateUIToBase()
  }

  func cancelCurrentTrip(from template: CPMapTemplate) {
    guard ownsMapTemplate(template), let identity = currentGuidanceIdentity(),
          guidanceTemplateSession.matches(template, identity: identity) else { return }
    cancelCurrentTrip()
  }

  func updateCameraUI(isCameraOnRoute: Bool, speedLimitMps limit: Double?) {
    let showCamera = isCameraOnRoute && isOnRoute && !MWMRouter.isMikshatDirectActive()
    speedState.isCameraOnRoute = showCamera
    speedState.cameraSpeedLimitMps = showCamera ? limit : nil
    renderSpeedState()
  }

  private func updateSpeedState(routeInfo: RouteInfo) {
    speedState.currentSpeedMps = latestValidSpeed() ?? -1
    speedState.speedLimitMps = routeInfo.speedLimitMps
    renderSpeedState()
  }

  private func resetRouteSpeedState() {
    speedState.currentSpeedMps = latestValidSpeed() ?? -1
    speedState.speedLimitMps = nil
    speedState.isCameraOnRoute = false
    speedState.cameraSpeedLimitMps = nil
    renderSpeedState()
  }

  private func refreshSpeedStateFromRoutingManager() {
    speedState.currentSpeedMps = latestValidSpeed() ?? -1
    guard isOnRoute, let routeInfo = RoutingManager.routingManager.routeInfo else {
      speedState.speedLimitMps = nil
      speedState.isCameraOnRoute = false
      speedState.cameraSpeedLimitMps = nil
      return
    }
    speedState.speedLimitMps = routeInfo.speedLimitMps
  }

  private func latestValidSpeed() -> Double? {
    var metrics = CarPlayTripMetrics()
    return metrics.update(location: LocationManager.isLocationProhibited() ? nil : LocationManager.lastLocation(),
                          directDestination: nil, routeDistance: nil, routeDuration: nil).speedMetersPerSecond
  }

  private func configureNavigationUI(_ template: CPMapTemplate) {
    MapTemplateBuilder.configureNavigationUI(template, positionMode: currentPositionMode)
  }

  private func renderSpeedState() {
    carplayVC?.updateCurrentSpeed(
      speedState.currentSpeedMps,
      speedLimitMps: speedState.speedLimitMps
    )
    carplayVC?.updateCameraInfo(
      isCameraOnRoute: speedState.isCameraOnRoute,
      speedLimitMps: speedState.cameraSpeedLimitMps
    )
    dashboardVC?.updateCurrentSpeed(
      speedState.currentSpeedMps,
      speedLimitMps: speedState.speedLimitMps
    )
    dashboardVC?.updateCameraInfo(
      isCameraOnRoute: speedState.isCameraOnRoute,
      speedLimitMps: speedState.cameraSpeedLimitMps
    )

    let showOnMainCarPlay = mapState.attachedDisplay == .mainCarPlay
    let showOnDashboard = mapState.attachedDisplay == .dashboardCarPlay
    if showOnMainCarPlay {
      carplayVC?.showSpeedControl()
    } else {
      carplayVC?.hideSpeedControl()
    }
    if showOnDashboard {
      dashboardVC?.showSpeedControl()
    } else {
      dashboardVC?.hideSpeedControl()
    }
  }

  func updateMapTemplateUIToBase() {
    guidanceTemplateSession.invalidate()
    guard let mapTemplate = rootMapTemplate else {
      return
    }
    MapTemplateBuilder.configureBaseUI(mapTemplate, positionMode: currentPositionMode, isOnRoute: isOnRoute)
    updateVisibleViewPortState(.default)
    restoreAcknowledgedNorthBearing(animated: true)
  }

  func updateMapTemplateUIToTripFinished(_ trip: CPTrip) {
    guard let mapTemplate = rootMapTemplate else {
      return
    }
    mapTemplate.leadingNavigationBarButtons = []
    mapTemplate.trailingNavigationBarButtons = []
    mapTemplate.mapButtons = []
    let doneAction = CPAlertAction(title: L("done"), style: .cancel) { [unowned self] _ in
      updateMapTemplateUIToBase()
    }
    var subtitle = ""
    if let locationName = trip.destination.name {
      subtitle = locationName
    }
    if let address = trip.destination.placemark.postalAddress?.street {
      subtitle = subtitle + "\n" + address
    }

    let alert = CPNavigationAlert(titleVariants: [L("trip_finished")],
                                  subtitleVariants: [subtitle],
                                  image: nil,
                                  primaryAction: doneAction,
                                  secondaryAction: nil,
                                  duration: 0)
    mapTemplate.present(navigationAlert: alert, animated: true)
  }

  func updateVisibleViewPortState(_ state: CPViewPortState) {
    currentViewPortState = state
    if mapState.attachedDisplay == .dashboardCarPlay {
      dashboardVC?.updateVisibleViewport()
    } else if mapState.attachedDisplay == .mainCarPlay {
      carplayVC?.updateVisibleViewPortState(state)
    }
  }

  func updateRouteAfterChangingSettings() {
    router?.rebuildRoute()
  }

  @objc func showNoMapAlert() {
    guard let mapTemplate = interfaceController?.topTemplate as? CPMapTemplate,
          let info = mapTemplate.userInfo as? MapInfo,
          info.type == CPConstants.TemplateType.main
    else {
      return
    }
    let alert = CPAlertTemplate(titleVariants: [L("download_map_carplay")], actions: [])
    alert.userInfo = [CPConstants.TemplateKey.alert: CPConstants.TemplateType.downloadMap]
    presentAlert(alert, animated: true)
  }

  @objc func hideNoMapAlert() {
    if let presentedTemplate = interfaceController?.presentedTemplate,
       let info = presentedTemplate.userInfo as? [String: String],
       let alertType = info[CPConstants.TemplateKey.alert],
       alertType == CPConstants.TemplateType.downloadMap {
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    }
  }

  private func templateCompletion(_: Bool, _ error: Error?) {
    guard let error else { return }
    LOG(.warning, "CarPlay template operation failed with error: \(error.localizedDescription)")
  }
}

// MARK: - Shared phone guidance and CarPlay controls

extension CarPlayService: MWMLocationObserver {
  private func startGuidanceObservation() {
    guard guidanceTimer == nil else { return }
    LocationManager.add(observer: self)
    TrackRecordingManager.shared.addObserver(self) { [weak self] _, _, _ in
      DispatchQueue.main.async { self?.refreshTrackRecordingButtons() }
    }
    directGuidanceObserver = NotificationCenter.default.addObserver(
      forName: MikshatNavigationCoordinator.visibilityChanged, object: nil, queue: .main
    ) { [weak self] _ in
      // Direct guidance posts before its phone dismissal finishes changing route points.
      DispatchQueue.main.async { self?.synchronizeSharedGuidance() }
    }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      self?.synchronizeSharedGuidance()
    }
    guidanceTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func stopGuidanceObservation() {
    guidanceStartup = nil
    guidanceTemplateSession.invalidate()
    destinationSelection.invalidate()
    destinationModeTemplate = nil
    carplayVC?.hideTripInformation()
    guidanceTimer?.invalidate()
    guidanceTimer = nil
    LocationManager.remove(observer: self)
    TrackRecordingManager.shared.removeObserver(self)
    if let directGuidanceObserver {
      NotificationCenter.default.removeObserver(directGuidanceObserver)
    }
    directGuidanceObserver = nil
    tripInformationTemplate = nil
    sharedGuidance.reset()
    tripMetrics.reset()
    tripSnapshot = .empty
    pendingNorthUp = nil
    needsGuidanceRootPresentation = false
  }

  func onLocationUpdate(_ location: CLLocation) {
    synchronizeSharedGuidance()
  }

  func onLocationError(_ error: MWMLocationStatus) {
    synchronizeSharedGuidance()
  }

  private func currentGuidanceIdentity() -> CarPlayGuidanceIdentity? {
    let manager = RoutingManager.routingManager
    guard let end = manager.endPoint else { return nil }
    let coordinate = CLLocationCoordinate2D(latitude: end.latitude, longitude: end.longitude)
    if MWMRouter.isMikshatDirectActive(), manager.type == .ruler {
      return CarPlayGuidanceIdentity(kind: .direct, coordinate: coordinate)
    }
    // A vehicle reroute can temporarily leave following mode while retaining its route.
    let previous = sharedGuidance.current
    let isSameDestination = previous?.latitude == coordinate.latitude && previous?.longitude == coordinate.longitude
    let isContinuingVehicleTrip = previous?.kind == .vehicle && isSameDestination &&
      router?.isRebuildingForCarPlay == true && manager.isRoutingActive
    if manager.type == .vehicle, manager.isOnRoute || isContinuingVehicleTrip {
      return CarPlayGuidanceIdentity(kind: .vehicle, coordinate: coordinate)
    }
    return nil
  }

  private func synchronizeSharedGuidance() {
    guard window != nil || dashboardWindow != nil, let router else { return }
    let identity = currentGuidanceIdentity()
    let change = sharedGuidance.update(identity)
    if change != .unchanged {
      tripMetrics.reset()
      if change == .started || change == .changed {
        needsGuidanceRootPresentation = true
        preparedToPreviewTrips = []
        pendingNorthUp = isNorthUp
        // Starting a new trip on the phone is the handoff; browsing an existing trip is not.
        activateMainCarPlay()
      }
    }

    guard let identity else {
      carplayVC?.hideTripInformation()
      needsGuidanceRootPresentation = false
      if change == .ended {
        guidanceTemplateSession.invalidate()
        router.cancelNavigationSession()
        router.previewTrip = nil
        resetRouteSpeedState()
        updateMapTemplateUIToBase()
      }
      tripSnapshot = .empty
      refreshSpeedStateFromRoutingManager()
      renderSpeedState()
      refreshTripInformation(updateActions: change != .unchanged)
      return
    }

    guard prepareRootForSharedGuidance(identity) else { return }

    if mapState.attachedDisplay != .device, !isTemplateOperationInProgress {
      let type: MWMRouterType = identity.kind == .direct ? .ruler : .vehicle
      if let currentTrip = router.currentTrip,
         router.isDirectNavigationSession != (identity.kind == .direct) || !router.matchesCurrentDestination(currentTrip, routeType: type) {
        router.cancelNavigationSession()
      }
      if router.currentTrip == nil {
        if identity.kind == .direct, let trip = router.restoredDirectTrip() {
          router.previewTrip = trip
          if let template = rootMapTemplate {
            router.startDirectNavigationSession(forTrip: trip, template: template)
            updateVisibleViewPortState(.navigation)
          }
        } else if let (trip, _) = router.restoredNavigationSession() {
          router.previewTrip = trip
          if let template = rootMapTemplate {
            router.startNavigationSession(forTrip: trip, template: template, isRestoring: true)
            updateVisibleViewPortState(.navigation)
          }
        }
      }
    }

    let locationAllowed = !LocationManager.isLocationProhibited()
    let routeInfo = identity.kind == .vehicle && locationAllowed ? RoutingManager.routingManager.routeInfo : nil
    let directDestination = identity.kind == .direct
      ? CLLocationCoordinate2D(latitude: identity.latitude, longitude: identity.longitude) : nil
    let routeDistance = routeInfo.map { Measurement(value: $0.targetDistance, unit: $0.targetUnits).converted(to: .meters).value }
    tripSnapshot = tripMetrics.update(
      location: locationAllowed ? LocationManager.lastLocation() : nil,
      lastKnownLocation: locationAllowed ? LocationManager.lastKnownLocation() : nil,
      directDestination: directDestination,
      routeDistance: routeDistance,
      routeDuration: routeInfo?.timeToTarget
    )
    speedState.currentSpeedMps = tripSnapshot.speedMetersPerSecond ?? -1
    speedState.speedLimitMps = routeInfo?.speedLimitMps
    if identity.kind == .direct {
      speedState.isCameraOnRoute = false
      speedState.cameraSpeedLimitMps = nil
    }
    renderSpeedState()
    if pendingNorthUp != nil {
      reconcileMapOrientation(currentPositionMode)
    }
    if router.hasSystemNavigationSession,
       identity.kind == .vehicle, let trip = router.currentTrip, let template = rootMapTemplate {
      let estimates = CPTravelEstimates(
        distanceRemaining: Measurement(value: tripSnapshot.distanceMeters ?? -1, unit: UnitLength.meters),
        timeRemaining: tripSnapshot.remainingTime ?? -1
      )
      template.updateEstimates(estimates, for: trip)
    }
    if identity.kind == .direct, !isTemplateOperationInProgress, mapState.attachedDisplay == .mainCarPlay,
       let template = rootMapTemplate, interfaceController?.topTemplate === template {
      carplayVC?.updateTripInformation(tripSnapshot)
    } else {
      carplayVC?.hideTripInformation()
    }
    refreshTripInformation(updateActions: change != .unchanged)
    if router.currentTrip != nil, !isTemplateOperationInProgress, mapState.attachedDisplay == .mainCarPlay,
       interfaceController?.topTemplate === rootMapTemplate, guidanceStartup?.identity == identity {
      recordGuidanceStartup("guidance-visible", finished: true)
    }
  }

  private func beginGuidanceStartup(_ mode: String, kind: CarPlayGuidanceIdentity.Kind,
                                    destination: MWMRoutePoint?, selectionToken: UInt64? = nil) {
    let identity = destination.flatMap {
      CarPlayGuidanceIdentity(kind: kind, coordinate: CLLocationCoordinate2D(latitude: $0.latitude,
                                                                          longitude: $0.longitude))
    }
    guidanceStartup = (mode, ProcessInfo.processInfo.systemUptime, identity, selectionToken)
    recordGuidanceStartup("requested")
  }

  private func recordGuidanceStartup(_ stage: String, selectionToken: UInt64? = nil,
                                     destination: MWMRoutePoint? = nil, finished: Bool = false) {
    guard let trace = guidanceStartup,
          selectionToken == nil || trace.selectionToken == selectionToken else { return }
    if let destination {
      guard trace.identity?.latitude == destination.latitude,
            trace.identity?.longitude == destination.longitude else { return }
    }
    let milliseconds = Int((ProcessInfo.processInfo.systemUptime - trace.startedAt) * 1000)
    LOG(.info, "CarPlay startup \(trace.mode) \(stage): \(milliseconds) ms")
    if finished { guidanceStartup = nil }
  }

  private func prepareRootForSharedGuidance(_ identity: CarPlayGuidanceIdentity) -> Bool {
    guard mapState.attachedDisplay != .device, let controller = interfaceController else { return true }
    let currentRootMatches = rootMapTemplate.map { guidanceTemplateSession.matches($0, identity: identity) } ?? false
    guard needsGuidanceRootPresentation || !currentRootMatches else { return true }
    guard !isTemplateOperationInProgress else { return false }
    if let presentedTemplate = controller.presentedTemplate {
      isTemplateOperationInProgress = true
      controller.dismissTemplate(animated: false) { [weak self, weak controller] success, error in
        guard let self, interfaceController === controller else { return }
        isTemplateOperationInProgress = false
        templateCompletion(success, error)
        if success {
          if phoneModeAlert === presentedTemplate { phoneModeAlert = nil }
          synchronizeSharedGuidance()
        }
      }
      return false
    }
    if controller.templates.count > 1 {
      isTemplateOperationInProgress = true
      controller.popToRootTemplate(animated: false) { [weak self, weak controller] success, error in
        guard let self, interfaceController === controller else { return }
        isTemplateOperationInProgress = false
        templateCompletion(success, error)
        if success { synchronizeSharedGuidance() }
      }
      return false
    }
    if currentRootMatches {
      needsGuidanceRootPresentation = false
      return true
    }

    // Allocate and bind a different actual CPMapTemplate before retiring the
    // previous system session. Its late cancellation cannot match the new trip.
    let template = guidanceTemplateSession.makeTemplate(for: identity, positionMode: currentPositionMode)
    rootMapTemplate?.mapDelegate = nil
    carplayVC?.hideTripInformation()
    router?.cancelNavigationSession()
    template.mapDelegate = self
    template.tripEstimateStyle = rootTemplateStyle
    templateSession.register(template)
    isTemplateOperationInProgress = true
    controller.setRootTemplate(template, animated: false) { [weak self, weak controller] success, error in
      guard let self, let controller, interfaceController === controller,
            templateSession.contains(template) else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      guard success else {
        guidanceTemplateSession.invalidate()
        needsGuidanceRootPresentation = true
        return
      }
      guard guidanceTemplateSession.matches(template, identity: identity), currentGuidanceIdentity() == identity else {
        reconcileAfterStaleGuidanceRoot()
        return
      }
      needsGuidanceRootPresentation = false
      restoreCarPlayTemplateUI()
      updatePhoneModeAlert()
      synchronizeSharedGuidance()
    }
    return false
  }

  private func reconcileAfterStaleGuidanceRoot() {
    needsGuidanceRootPresentation = currentGuidanceIdentity() != nil
    if !needsGuidanceRootPresentation { updateMapTemplateUIToBase() }
    synchronizeSharedGuidance()
  }

  func recenterMap() {
    guard window != nil || dashboardWindow != nil else { return }
    guard !LocationManager.isLocationProhibited() else {
      pendingNorthUp = nil
      showGuidanceMessage(L("mikshat_location_unavailable"))
      return
    }
    activateMainCarPlay()
    LocationManager.start()
    pendingNorthUp = isNorthUp
    if let template = rootMapTemplate, MapTemplateBuilder.isPanning(template) {
      template.dismissPanningInterface(animated: true)
      return
    }
    reconcileMapOrientation(currentPositionMode)
  }

  func activateLocationOrientationControl() {
    guard window != nil || dashboardWindow != nil else { return }
    guard !LocationManager.isLocationProhibited() else {
      recenterMap()
      return
    }
    switch CarPlayLocationButtonState(positionMode: currentPositionMode).action {
    case .recenter:
      break
    case .followNorth:
      UserDefaults.standard.set(true, forKey: "mikshat_carplay_north_up")
    case .followHeading:
      UserDefaults.standard.set(false, forKey: "mikshat_carplay_north_up")
    }
    recenterMap()
    updateMapButtonsAppearance()
  }

  func activatePanningControl(from template: CPMapTemplate) {
    guard ownsMapTemplate(template), interfaceController?.topTemplate === template else { return }
    if MapTemplateBuilder.isPanning(template) {
      template.dismissPanningInterface(animated: true)
    } else {
      template.showPanningInterface(animated: true)
    }
  }

  func toggleMapOrientation() {
    UserDefaults.standard.set(!isNorthUp, forKey: "mikshat_carplay_north_up")
    recenterMap()
    updateMapButtonsAppearance()
  }

  private func reconcileMapOrientation(_ mode: MWMMyPositionMode) {
    guard !LocationManager.isLocationProhibited() else {
      pendingNorthUp = nil
      return
    }
    guard mapState.attachedDisplay != .device, let northUp = pendingNorthUp else { return }
    switch mode {
    case .follow where northUp:
      // NotFollow -> Follow recentres but preserves a manually rotated bearing.
      if let bearing = CarPlayLocationButtonState(positionMode: mode).bearingForAcknowledgedRequest(northUp: northUp) {
        FrameworkHelper.rotateMap(bearing, animated: true)
      }
      pendingNorthUp = nil
    case .followAndRotate where !northUp:
      pendingNorthUp = nil
    case .pendingPosition:
      break
    case .notFollowNoPosition, .notFollow, .follow, .followAndRotate:
      // The renderer changes mode asynchronously; its next callback completes the requested mode.
      FrameworkHelper.switchMyPositionMode()
    }
  }

  private func restoreAcknowledgedNorthBearing(animated: Bool) {
    guard effectiveDisplay != .device,
          let bearing = CarPlayLocationButtonState(positionMode: currentPositionMode)
            .bearingForAcknowledgedRequest(northUp: isNorthUp) else { return }
    FrameworkHelper.rotateMap(bearing, animated: animated)
  }

  func showTripInformation() {
    let information = CPInformationTemplate(
      title: L("mikshat_carplay_trip_info"), layout: .twoColumn,
      items: tripInformationItems(), actions: tripInformationActions()
    )
    tripInformationTemplate = information
    pushTemplate(information, animated: true)
  }

  private func tripInformationActions() -> [CPTextButton] {
    let identity = currentGuidanceIdentity()
    let sourceRoot = rootMapTemplate
    let done = CPTextButton(title: L("done"), textStyle: .normal) { [weak self] _ in
      self?.popTemplate(animated: true)
    }
    let changeDestination = CPTextButton(title: L("change_destination"), textStyle: .normal) { [weak self] _ in
      self?.pushTemplate(ListTemplateBuilder.buildListTemplate(for: .history), animated: true)
    }
    let stop = CPTextButton(title: L("navigation_stop_button"), textStyle: .cancel) { [weak self, weak sourceRoot] _ in
      guard let self, let identity, let sourceRoot, currentGuidanceIdentity() == identity,
            effectiveDisplay != .device, ownsMapTemplate(sourceRoot),
            guidanceTemplateSession.matches(sourceRoot, identity: identity) else { return }
      cancelCurrentTrip()
      interfaceController?.popToRootTemplate(animated: true, completion: templateCompletion)
    }
    return isOnRoute ? [changeDestination, stop, done] : [changeDestination, done]
  }

  private func refreshTripInformation(updateActions: Bool = false) {
    tripInformationTemplate?.items = tripInformationItems()
    if updateActions {
      tripInformationTemplate?.actions = tripInformationActions()
    }
  }

  private func tripInformationItems() -> [CPInformationItem] {
    let unknown = "—"
    let speed = tripSnapshot.speedMetersPerSecond.map { Measure(asSpeed: $0) }
    let speedText = speed.map { "\($0.valueAsString) \($0.unit)" } ?? unknown
    let distance = tripSnapshot.distanceMeters.map { DistanceFormatter.distanceString(fromMeters: $0) } ?? unknown
    let duration = tripSnapshot.remainingTime.map { DurationFormatter.routingDurationString(from: $0) } ?? unknown
    let arrival = tripSnapshot.arrivalDate.map {
      DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short)
    } ?? unknown
    return [
      CPInformationItem(title: L("mikshat_speed"), detail: speedText),
      CPInformationItem(title: L("mikshat_remaining_distance"), detail: distance),
      CPInformationItem(title: L("mikshat_remaining_time"), detail: duration),
      CPInformationItem(title: L(sharedGuidance.current?.kind == .direct ? "mikshat_carplay_estimated_arrival" : "mikshat_arrival"), detail: arrival),
    ]
  }

  func saveCurrentLocation() {
    guard !isSavingLocation, routingOwner == .carPlay, effectiveDisplay != .device else { return }
    guard let location = MikshatHeading.locationForSaving, let controller = interfaceController else {
      showGuidanceMessage(L("mikshat_location_unavailable"))
      return
    }
    let generation = presentationGeneration
    isSavingLocation = true
    Task { @MainActor [weak self, weak controller] in
      guard let self else { return }
      defer { isSavingLocation = false }
      let store = MikshatSubscriptionStore.shared
      store.start()
      await store.refreshEntitlements()
      guard let controller, interfaceController === controller, presentationGeneration == generation,
            routingOwner == .carPlay, effectiveDisplay != .device else { return }
      guard store.hasActiveSubscription else {
        showGuidanceMessage(L("mikshat_carplay_subscription_on_phone"))
        return
      }
      guard !LocationManager.isLocationProhibited() else {
        showGuidanceMessage(L("mikshat_location_unavailable"))
        return
      }
      let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short)
      let name = "\(L("mikshat_current_location")) • \(stamp)"
      let bookmark = BookmarksManager.shared().saveLocation(location.coordinate, name: name)
      showGuidanceMessage(L(bookmark == FrameworkHelper.invalidBookmarkId() ? "mikshat_carplay_save_failed" : "mikshat_location_saved"))
    }
  }

  var isTrackRecording: Bool { TrackRecordingManager.shared.recordingState == .active }

  func performMapControlAction(from template: CPMapTemplate, action: () -> Void) {
    guard ownsMapTemplate(template), interfaceController?.topTemplate === template,
          rootMapTemplate === template, interfaceController?.presentedTemplate == nil,
          !isTemplateOperationInProgress else { return }
    action()
  }

  func showSearch() {
    guard routingOwner == .carPlay, effectiveDisplay != .device else { return }
    pushTemplate(SearchTemplateBuilder.buildSearchTemplate(), animated: true)
  }

  func showBookmarks() {
    guard routingOwner == .carPlay, effectiveDisplay != .device else { return }
    pushTemplate(ListTemplateBuilder.buildListTemplate(for: .bookmarkLists), animated: true)
  }

  func toggleTrackRecording() {
    guard routingOwner == .carPlay, effectiveDisplay != .device,
          let controller = interfaceController, let template = rootMapTemplate,
          controller.topTemplate === template, !isTemplateOperationInProgress else { return }
    let recorder = TrackRecordingManager.shared
    if recorder.recordingState == .active {
      recorder.stopAndSave { [weak self, weak controller] result in
        guard let self, let controller, interfaceController === controller else { return }
        refreshTrackRecordingButtons()
        if case .trackIsEmpty = result {
          showGuidanceMessage(L("track_recording_toast_nothing_to_save"))
        }
      }
    } else {
      recorder.start { [weak self, weak controller] result in
        guard let self, let controller, interfaceController === controller else { return }
        refreshTrackRecordingButtons()
        if case .failure = result { showGuidanceMessage(L("mikshat_location_unavailable")) }
      }
    }
  }

  private func refreshTrackRecordingButtons() {
    for template in interfaceController?.templates.compactMap({ $0 as? CPMapTemplate }) ?? [] {
      MapTemplateBuilder.updateTrackRecordingButton(on: template, isRecording: isTrackRecording)
    }
  }

  private func showGuidanceMessage(_ message: String) {
    let done = CPAlertAction(title: L("ok"), style: .cancel) { [weak self] _ in
      guard let self else { return }
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    }
    presentAlert(CPAlertTemplate(titleVariants: [message], actions: [done]), animated: true)
  }
}

// MARK: - CPInterfaceControllerDelegate

extension CarPlayService: CPInterfaceControllerDelegate {
  func templateWillAppear(_ aTemplate: CPTemplate, animated _: Bool) {
    guard window != nil, interfaceController != nil, templateSession.contains(aTemplate) else { return }
    visibleCarPlayTemplate = aTemplate
    updateMapPlacement()
    guard let info = aTemplate.userInfo as? MapInfo else {
      return
    }
    switch info.type {
    case CPConstants.TemplateType.main:
      updateVisibleViewPortState(.default)
    case CPConstants.TemplateType.preview:
      updateVisibleViewPortState(.preview)
    case CPConstants.TemplateType.navigation:
      updateVisibleViewPortState(.navigation)
    case CPConstants.TemplateType.previewSettings:
      aTemplate.userInfo = MapInfo(type: CPConstants.TemplateType.preview, trips: info.trips)
    default:
      break
    }
  }

  func templateDidAppear(_ aTemplate: CPTemplate, animated _: Bool) {
    guard window != nil, interfaceController != nil, templateSession.contains(aTemplate) else { return }
    if ListTemplateBuilder.isDeletedBookmarkList(aTemplate) {
      bookmarkListObserver?.refresh()
      return
    }
    guard let mapTemplate = aTemplate as? CPMapTemplate,
          let info = aTemplate.userInfo as? MapInfo
    else {
      return
    }
    if !preparedToPreviewTrips.isEmpty, info.type == CPConstants.TemplateType.main {
      preparePreview(trips: preparedToPreviewTrips)
      preparedToPreviewTrips = []
      return
    }

    if info.type == CPConstants.TemplateType.preview, let trips = info.trips {
      showPreview(mapTemplate: mapTemplate, trips: trips)
    }
  }

  func templateWillDisappear(_ aTemplate: CPTemplate, animated _: Bool) {
    guard templateSession.contains(aTemplate) else { return }
    guard let info = aTemplate.userInfo as? MapInfo else {
      return
    }
    if info.type == CPConstants.TemplateType.preview {
      // The alert only covers the preview: the route now belongs to the phone and must survive.
      guard window != nil, routingOwner == .carPlay, effectiveDisplay != .device,
            !mapState.isPhoneSelected, !MWMRouter.isMikshatDirectActive(),
            RoutingManager.routingManager.type == .vehicle,
            !RoutingManager.routingManager.isOnRoute,
            let trip = router?.previewTrip,
            info.trips?.contains(where: { $0 === trip }) == true,
            router?.matchesCurrentDestination(trip, routeType: .vehicle) == true else { return }
      router?.completeRouteAndRemovePoints()
    }
  }

  func templateDidDisappear(_ aTemplate: CPTemplate, animated _: Bool) {
    guard window != nil, interfaceController != nil, templateSession.contains(aTemplate) else { return }
    if visibleCarPlayTemplate === aTemplate {
      visibleCarPlayTemplate = nil
      // A replacement template normally starts appearing before the previous one finishes
      // disappearing. Defer one run-loop turn so an in-app template transition keeps the map on
      // MainCP. The template visibility callbacks drive automatic MainCP/Dashboard ownership; this
      // deferred reconciliation handles the case where the main template actually leaves the screen.
      DispatchQueue.main.async { [weak self] in
        self?.updateMapPlacement()
      }
    }
    guard !preparedToPreviewTrips.isEmpty,
          let info = aTemplate.userInfo as? [String: String],
          let alertType = info[CPConstants.TemplateKey.alert],
          alertType == CPConstants.TemplateType.redirectRoute ||
          alertType == CPConstants.TemplateType.restoreRoute
    else {
      return
    }
    preparePreview(trips: preparedToPreviewTrips)
    preparedToPreviewTrips = []
  }
}

// MARK: - CPSessionConfigurationDelegate

extension CarPlayService: CPSessionConfigurationDelegate {
  func sessionConfiguration(_: CPSessionConfiguration,
                            limitedUserInterfacesChanged _: CPLimitableUserInterface) {}

  func sessionConfiguration(_: CPSessionConfiguration,
                            contentStyleChanged contentStyle: CPContentStyle) {
    // Handle the CarPlay content style changing triggered by the 'Always Show Dark Maps' toggle.
    updateContentStyle(contentStyle)
  }
}

// MARK: - CPMapTemplateDelegate

extension CarPlayService: CPMapTemplateDelegate {
  func mapTemplateWillShowPanningInterface(_ mapTemplate: CPMapTemplate) {
    guard ownsMapTemplate(mapTemplate) else { return }
    MapTemplateBuilder.setPanning(true, on: mapTemplate)
  }

  func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
    guard ownsMapTemplate(mapTemplate) else { return }
    MapTemplateBuilder.configurePanUI(mapTemplate)
    FrameworkHelper.stopLocationFollow()
  }

  func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
    guard ownsMapTemplate(mapTemplate) else { return }
    MapTemplateBuilder.setPanning(false, on: mapTemplate)
    if let info = mapTemplate.userInfo as? MapInfo,
       info.type == CPConstants.TemplateType.navigation {
      configureNavigationUI(mapTemplate)
    } else {
      MapTemplateBuilder.configureBaseUI(mapTemplate, positionMode: currentPositionMode, isOnRoute: isOnRoute)
    }
    recenterMap()
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, panEndedWith direction: CPMapTemplate.PanDirection) {
    guard ownsMapTemplate(mapTemplate) else { return }
    FrameworkHelper.moveMap(direction.offset(step: Constants.panEndedStep))
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
    guard ownsMapTemplate(mapTemplate) else { return }
    FrameworkHelper.moveMap(direction.offset(step: Constants.panStep))
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity _: CGPoint) {
    guard ownsMapTemplate(mapTemplate) else { return }
    if currentPositionMode == .follow || currentPositionMode == .followAndRotate {
      FrameworkHelper.stopLocationFollow()
    }
    let scaleFactor = carplayVC?.mapView?.contentScaleFactor ?? 1
    mapTemplate.hidesButtonsWithNavigationBar = false
    FrameworkHelper.scrollMap(toDistanceX: -scaleFactor * translation.x, andY: -scaleFactor * translation.y)
  }

  func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
    guard ownsMapTemplate(mapTemplate),
          (mapTemplate.userInfo as? MapInfo)?.type == CPConstants.TemplateType.navigation,
          let identity = currentGuidanceIdentity(), identity.kind == .vehicle,
          identity == sharedGuidance.current,
          guidanceTemplateSession.matches(mapTemplate, identity: identity),
          let router, router.hasSystemNavigationSession, let trip = router.currentTrip,
          router.matchesCurrentDestination(trip, routeType: .vehicle) else { return }
    cancelCurrentTrip()
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
    guard routingOwner == .carPlay, effectiveDisplay != .device,
          interfaceController?.topTemplate === mapTemplate else { return }
    guard !MWMRouter.isMikshatDirectActive(), !RoutingManager.routingManager.isOnRoute,
          router?.matchesCurrentDestination(trip, routeType: .vehicle) == true else {
      synchronizeSharedGuidance()
      return
    }
    guard let info = routeChoice.userInfo as? RouteInfo else {
      if let info = routeChoice.userInfo as? [String: Any],
         let code = info[CPConstants.Trip.errorCode] as? RouterResultCode,
         let countries = info[CPConstants.Trip.missedCountries] as? [String] {
        showErrorAlert(code: code, countries: countries)
      }
      return
    }
    beginGuidanceStartup("vehicle-guidance", kind: .vehicle,
                         destination: (trip.userInfo as? [String: MWMRoutePoint])?[CPConstants.Trip.end])
    mapTemplate.userInfo = MapInfo(type: CPConstants.TemplateType.previewAccepted)
    mapTemplate.hideTripPreviews()

    guard let router = router,
          let interfaceController = interfaceController,
          let rootMapTemplate = rootMapTemplate
    else {
      return
    }

    configureNavigationUI(rootMapTemplate)

    if interfaceController.templates.count > 1 {
      interfaceController.popToRootTemplate(animated: false, completion: templateCompletion)
    }
    router.startNavigationSession(forTrip: trip, template: rootMapTemplate)
    router.startRoute()
    rootMapTemplate.updateEstimates(info.tripTravelEstimates, for: trip)

    updateSpeedState(routeInfo: info)
    updateVisibleViewPortState(.navigation)
  }

  func mapTemplate(_: CPMapTemplate, displayStyleFor maneuver: CPManeuver) -> CPManeuverDisplayStyle {
    if let type = maneuver.userInfo as? String,
       type == CPConstants.Maneuvers.secondary {
      return .trailingSymbol
    }
    return .leadingSymbol
  }

  @available(iOS 17.4, *)
  func mapTemplateShouldProvideNavigationMetadata(_: CPMapTemplate) -> Bool {
    // Enables semantic maneuver metadata for the vehicle's instrument cluster and HUD.
    true
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate,
                   selectedPreviewFor trip: CPTrip,
                   using routeChoice: CPRouteChoice) {
    guard routingOwner == .carPlay, effectiveDisplay != .device,
          interfaceController?.topTemplate === mapTemplate else { return }
    guard !MWMRouter.isMikshatDirectActive(), !RoutingManager.routingManager.isOnRoute else {
      synchronizeSharedGuidance()
      return
    }
    guard let previewTrip = router?.previewTrip, previewTrip == trip else {
      applyUndefinedEstimates(template: mapTemplate, trip: trip)
      router?.buildRoute(trip: trip)
      return
    }
    guard let info = routeChoice.userInfo as? RouteInfo else {
      applyUndefinedEstimates(template: mapTemplate, trip: trip)
      router?.rebuildRoute()
      return
    }
    mapTemplate.updateEstimates(info.tripTravelEstimates, for: trip)
    routeChoice.userInfo = nil
    router?.rebuildRoute()
  }
}

// MARK: - CPSearchTemplateDelegate

extension CarPlayService: CPSearchTemplateDelegate {
  private var inputLocale: String { window?.textInputMode?.primaryLanguage ?? "en" }

  /// Searches and pushes the results list. A superseded request reports nil and pushes nothing.
  private func pushSearchResults(for text: String, completion: (() -> Void)? = nil) {
    guard let searchService else {
      completion?()
      return
    }
    let guidance = currentGuidanceIdentity()
    searchService.searchText(text, forInputLocale: inputLocale) { [weak self] results in
      completion?()
      guard let self, let results, currentGuidanceIdentity() == guidance else { return }
      self.pushTemplate(ListTemplateBuilder.buildListTemplate(for: .searchResults(results: results)), animated: true)
    }
  }

  func searchTemplate(_: CPSearchTemplate, updatedSearchText searchText: String, completionHandler: @escaping ([CPListItem]) -> Void) {
    self.searchText = searchText
    guard let searchService else {
      completionHandler([])
      return
    }
    // A superseded request reports nil, but CarPlay expects an answer to every text update.
    searchService.searchText(searchText, forInputLocale: inputLocale) { results in
      completionHandler((results ?? []).map(ListTemplateBuilder.buildSearchResultItem))
    }
  }

  func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                      completionHandler: @escaping () -> Void) {
    guard templateSession.contains(searchTemplate), interfaceController?.topTemplate === searchTemplate,
          routingOwner == .carPlay, effectiveDisplay != .device else {
      completionHandler()
      return
    }
    searchService?.saveLastQuery()
    if let info = item.userInfo as? ListItemInfo,
       let metadata = info.metadata as? SearchResultInfo {
      preparePreviewForSearchResults(selected: metadata.result)
    }
    completionHandler()
  }

  func searchTemplateSearchButtonPressed(_: CPSearchTemplate) {
    guard !searchText.isEmpty else { return }
    pushSearchResults(for: searchText)
  }
}

// MARK: - CarPlayRouterListener

extension CarPlayService: CarPlayRouterListener {
  func didCreateRoute(routeInfo: RouteInfo, trip: CPTrip) {
    guard let currentTemplate = interfaceController?.topTemplate as? CPMapTemplate,
          let info = currentTemplate.userInfo as? MapInfo,
          info.type == CPConstants.TemplateType.preview,
          info.trips?.contains(where: { $0 === trip }) == true
    else {
      return
    }
    recordGuidanceStartup("road-route-built",
                          destination: (trip.userInfo as? [String: MWMRoutePoint])?[CPConstants.Trip.end])
    currentTemplate.updateEstimates(routeInfo.tripTravelEstimates, for: trip)
  }

  func didUpdateRouteInfo(_ routeInfo: RouteInfo, forTrip trip: CPTrip) {
    guard !MWMRouter.isMikshatDirectActive() else { return }
    updateSpeedState(routeInfo: routeInfo)
    guard let router = router,
          let template = rootMapTemplate
    else {
      return
    }
    router.updateEstimates(routeInfo)
    template.updateEstimates(routeInfo.tripTravelEstimates, for: trip)
    trip.routeChoices.first?.userInfo = routeInfo
    synchronizeSharedGuidance()
  }

  func didFailureBuildRoute(forTrip trip: CPTrip, code: RouterResultCode, countries: [String]) {
    guard let template = interfaceController?.topTemplate as? CPMapTemplate else { return }
    trip.routeChoices.first?.userInfo = [CPConstants.Trip.errorCode: code, CPConstants.Trip.missedCountries: countries]
    applyUndefinedEstimates(template: template, trip: trip)
  }

  func routeDidFinish(_ trip: CPTrip) {
    guard let router, router.currentTrip != nil else { return }
    guidanceTemplateSession.invalidate()
    router.finishTrip()
    resetRouteSpeedState()
    updateMapTemplateUIToTripFinished(trip)
  }
}

// MARK: - LocationModeListener implementation

extension CarPlayService: LocationModeListener {
  func processMyPositionStateModeEvent(_ mode: MWMMyPositionMode) {
    if sharedGuidance.current != nil, mode == .follow || mode == .followAndRotate {
      pendingNorthUp = isNorthUp
    }
    reconcileMapOrientation(mode)
    guard let rootMapTemplate else { return }
    MapTemplateBuilder.setupMapButtons(rootMapTemplate)
    MapTemplateBuilder.setupLeadingNavigationBarButtons(rootMapTemplate, positionMode: mode, isOnRoute: isOnRoute)
    updateMapButtonsAppearance()
  }
}

// MARK: - Alerts and Trip Previews

extension CarPlayService {
  func preparePreviewForSearchResults(selected: MWMCarPlaySearchResultObject) {
    let endPoint = MWMRoutePoint(cgPoint: selected.mercatorPoint, title: selected.title,
                                 subtitle: selected.address, type: .finish, intermediateIndex: 0)
    showDestinationModes(endPoint: endPoint)
  }

  func preparePreview(forBookmark bookmark: MWMCarPlayBookmarkObject) {
    let endPoint = MWMRoutePoint(cgPoint: bookmark.mercatorPoint, title: bookmark.prefferedName,
                                 subtitle: bookmark.address, type: .finish, intermediateIndex: 0)
    showDestinationModes(endPoint: endPoint, bookmarkId: bookmark.bookmarkId)
  }

  private func showDestinationModes(endPoint: MWMRoutePoint, bookmarkId: MWMMarkID? = nil) {
    guard routingOwner == .carPlay, effectiveDisplay != .device,
          !isTemplateOperationInProgress, let controller = interfaceController,
          controller.presentedTemplate == nil,
          CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: endPoint.latitude,
                                                              longitude: endPoint.longitude)) else { return }
    let token = destinationSelection.begin()
    let guidance = currentGuidanceIdentity()
    let title = [endPoint.title, endPoint.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    let template = SearchTemplateBuilder.buildNavigationModeTemplate(title: title) { [weak self, weak controller] type in
      guard let self, let controller, destinationSelectionIsCurrent(token, controller: controller, guidance: guidance),
            destinationSelection.claim(token) else { return }
      if let bookmarkId, !BookmarksManager.shared().hasBookmark(bookmarkId) {
        rejectDeletedDestination(token: token, controller: controller)
        return
      }
      if type == .vehicle {
        beginGuidanceStartup("vehicle-preview", kind: .vehicle, destination: endPoint, selectionToken: token)
        guard !LocationManager.isLocationProhibited(), let router,
              let start = MWMRoutePoint(lastLocationAndType: .start, intermediateIndex: 0) else {
          destinationSelection.release(token)
          showGuidanceMessage(L("mikshat_location_unavailable"))
          return
        }
        let trip = router.createTrip(startPoint: start, endPoint: endPoint)
        if router.currentTrip == nil {
          destinationSelection.invalidate()
          destinationModeTemplate = nil
          preparePreview(trips: [trip])
        } else {
          destinationSelection.release(token)
          showRerouteAlert(trips: [trip])
        }
      } else if type == .ruler {
        startSelectedDirectDestination(endPoint, token: token, controller: controller,
                                       guidance: guidance, bookmarkId: bookmarkId)
      } else {
        destinationSelection.release(token)
      }
    }
    destinationModeTemplate = template
    pushTemplate(template, animated: true)
  }

  private func destinationSelectionIsCurrent(_ token: UInt64, controller: CPInterfaceController,
                                             guidance: CarPlayGuidanceIdentity?) -> Bool {
    guard interfaceController === controller, routingOwner == .carPlay, effectiveDisplay != .device,
          destinationSelection.matches(token), currentGuidanceIdentity() == guidance,
          let source = destinationModeTemplate, templateSession.contains(source),
          controller.topTemplate === source, controller.presentedTemplate == nil else { return false }
    return true
  }

  private func rejectDeletedDestination(token: UInt64, controller: CPInterfaceController) {
    guard destinationSelection.matches(token), let source = destinationModeTemplate else { return }
    destinationSelection.invalidate()
    destinationModeTemplate = nil
    bookmarkListObserver?.refresh()
    // Deleting a category may already have removed its chooser from the stack.
    guard interfaceController === controller, controller.topTemplate === source else { return }
    isTemplateOperationInProgress = true
    controller.popTemplate(animated: true) { [weak self, weak controller] success, error in
      guard let self, let controller, interfaceController === controller else { return }
      isTemplateOperationInProgress = false
      templateCompletion(success, error)
      guard success, routingOwner == .carPlay, effectiveDisplay != .device else { return }
      showGuidanceMessage(L("mikshat_carplay_destination_unavailable"))
    }
  }

  private func startSelectedDirectDestination(_ endPoint: MWMRoutePoint, token: UInt64,
                                              controller: CPInterfaceController,
                                              guidance: CarPlayGuidanceIdentity?, bookmarkId: MWMMarkID?) {
    beginGuidanceStartup("direct-guidance", kind: .direct, destination: endPoint, selectionToken: token)
    Task { @MainActor [weak self, weak controller] in
      guard let self else { return }
      let store = MikshatSubscriptionStore.shared
      store.start()
      // An already verified, unexpired snapshot needs no extra StoreKit scan per trip.
      // Await an in-flight scan so a pending entitlement update is never bypassed.
      if !store.hasActiveSubscription || store.isCheckingEntitlements {
        await store.refreshEntitlements()
      }
      guard let controller, destinationSelectionIsCurrent(token, controller: controller, guidance: guidance) else { return }
      recordGuidanceStartup("entitlement-resolved", selectionToken: token)
      guard store.hasActiveSubscription else {
        destinationSelection.release(token)
        showGuidanceMessage(L("mikshat_carplay_direct_subscription_on_phone"))
        return
      }
      guard !LocationManager.isLocationProhibited(), MikshatHeading.navigationLocation != nil else {
        destinationSelection.release(token)
        showGuidanceMessage(L("mikshat_location_unavailable"))
        return
      }
      if let bookmarkId, !BookmarksManager.shared().hasBookmark(bookmarkId) {
        rejectDeletedDestination(token: token, controller: controller)
        return
      }
      guard !isTemplateOperationInProgress else {
        destinationSelection.release(token)
        return
      }
      isTemplateOperationInProgress = true
      controller.popToRootTemplate(animated: false) { [weak self, weak controller] success, error in
        Task { @MainActor in
          guard let self, let controller, self.interfaceController === controller else { return }
          self.isTemplateOperationInProgress = false
          self.templateCompletion(success, error)
          guard success, self.destinationSelection.matches(token), self.currentGuidanceIdentity() == guidance,
                self.routingOwner == .carPlay, self.effectiveDisplay != .device,
                controller.topTemplate === self.rootMapTemplate else {
            self.destinationSelection.release(token)
            return
          }
          // Validate everything that may change during StoreKit or template transitions
          // before retiring the user's existing guidance.
          guard store.hasActiveSubscription, !LocationManager.isLocationProhibited(),
                MikshatHeading.navigationLocation != nil,
                bookmarkId.map({ BookmarksManager.shared().hasBookmark($0) }) ?? true else { return }
          let trace = self.guidanceStartup
          self.cancelCurrentTrip()
          self.guidanceStartup = trace
          self.recordGuidanceStartup("destination-prepared", selectionToken: token)
          MWMRouter.setType(.ruler)
          MWMRouter.build(to: endPoint, bestRouter: false)
          if !MikshatNavigationCoordinator.startCarPlayDirectNavigation(to: endPoint) {
            self.showGuidanceMessage(L("mikshat_location_unavailable"))
          }
          self.synchronizeSharedGuidance()
        }
      }
    }
  }

  func preparePreview(trips: [CPTrip]) {
    guard routingOwner == .carPlay, effectiveDisplay != .device else { return }
    let mapTemplate = MapTemplateBuilder.buildTripPreviewTemplate(forTrips: trips)
    guard let interfaceController else { return }
    let guidance = currentGuidanceIdentity()
    mapTemplate.mapDelegate = self
    templateSession.register(mapTemplate)

    guard interfaceController.templates.count > 1 else {
      pushTripPreview(mapTemplate, on: interfaceController)
      return
    }

    interfaceController.popToRootTemplate(animated: false) { [weak self, weak interfaceController] success, error in
      guard let self, let interfaceController else { return }
      templateCompletion(success, error)
      guard success, self.interfaceController === interfaceController,
            templateSession.contains(mapTemplate),
            currentGuidanceIdentity() == guidance else { return }
      pushTripPreview(mapTemplate, on: interfaceController)
    }
  }

  private func pushTripPreview(_ mapTemplate: CPMapTemplate, on interfaceController: CPInterfaceController) {
    guard self.interfaceController === interfaceController else { return }
    templateSession.register(mapTemplate)
    interfaceController.pushTemplate(mapTemplate, animated: false, completion: templateCompletion)
  }

  func showPreview(mapTemplate: CPMapTemplate, trips: [CPTrip]) {
    guard currentGuidanceIdentity() == nil else {
      needsGuidanceRootPresentation = true
      synchronizeSharedGuidance()
      return
    }
    let tripTextConfig = CPTripPreviewTextConfiguration(startButtonTitle: L("trip_start"),
                                                        additionalRoutesButtonTitle: nil,
                                                        overviewButtonTitle: nil)
    mapTemplate.showTripPreviews(trips, textConfiguration: tripTextConfig)
    recordGuidanceStartup("preview-visible",
                          destination: (trips.first?.userInfo as? [String: MWMRoutePoint])?[CPConstants.Trip.end],
                          finished: true)
  }

  func handleListItemSelection(_ selectableItem: CPSelectableListItem, completionHandler: @escaping () -> Void) {
    guard let item = selectableItem as? CPListItem,
          let userInfo = item.userInfo as? ListItemInfo else {
      completionHandler()
      return
    }

    if let controller = interfaceController {
      guard let list = controller.topTemplate as? CPListTemplate, templateSession.contains(list),
            list.sections.contains(where: { section in section.items.contains(where: { $0 === item }) }) else {
        completionHandler()
        return
      }
    }

    // Rows may outlive deleted or reloaded bookmark data. The main queue serializes these
    // membership checks and synchronous reads with bookmark mutations.
    switch userInfo.type {
    case CPConstants.ListItemType.history:
      pushSearchResults(for: item.text ?? "", completion: completionHandler)
    case CPConstants.ListItemType.bookmarkLists where userInfo.metadata is CategoryInfo:
      let metadata = userInfo.metadata as! CategoryInfo
      guard BookmarksManager.shared().hasCategory(metadata.category.categoryId) else {
        bookmarkListObserver?.refresh()
        completionHandler()
        return
      }
      let template = ListTemplateBuilder.buildListTemplate(for: .bookmarks(category: metadata.category))
      completionHandler()
      pushTemplate(template, animated: true)
    case CPConstants.ListItemType.bookmarks where userInfo.metadata is BookmarkInfo:
      defer { completionHandler() }
      let metadata = userInfo.metadata as! BookmarkInfo
      guard let bookmark = MWMCarPlayBookmarkObject(bookmarkId: metadata.bookmarkId) else {
        bookmarkListObserver?.refresh()
        return
      }
      preparePreview(forBookmark: bookmark)
    case CPConstants.ListItemType.searchResults where userInfo.metadata is SearchResultInfo:
      let metadata = userInfo.metadata as! SearchResultInfo
      preparePreviewForSearchResults(selected: metadata.result)
      completionHandler()
    default:
      completionHandler()
    }
  }

  func applyUndefinedEstimates(template: CPMapTemplate, trip: CPTrip) {
    let measurement = Measurement(value: -1,
                                  unit: UnitLength.meters)
    let estimates = CPTravelEstimates(distanceRemaining: measurement,
                                      timeRemaining: -1)
    template.updateEstimates(estimates, for: trip)
  }

  func showRerouteAlert(trips: [CPTrip]) {
    guard let controller = interfaceController else { return }
    let guidance = currentGuidanceIdentity()
    let yesAction = CPAlertAction(title: L("yes"), style: .default, handler: { [weak self, weak controller] _ in
      guard let self, let controller, interfaceController === controller,
            routingOwner == .carPlay, effectiveDisplay != .device else { return }
      guard currentGuidanceIdentity() == guidance else {
        interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
        return
      }
      router?.cancelTrip()
      updateMapTemplateUIToBase()
      preparedToPreviewTrips = trips
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let noAction = CPAlertAction(title: L("no"), style: .cancel, handler: { [unowned self] _ in
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let alert = CPAlertTemplate(titleVariants: [L("redirect_route_alert")], actions: [noAction, yesAction])
    alert.userInfo = [CPConstants.TemplateKey.alert: CPConstants.TemplateType.redirectRoute]
    presentAlert(alert, animated: true)
  }

  func showKeyboardAlert() {
    let okAction = CPAlertAction(title: L("ok"), style: .default, handler: { [unowned self] _ in
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let alert = CPAlertTemplate(titleVariants: [L("keyboard_availability_alert")], actions: [okAction])
    presentAlert(alert, animated: true)
  }

  func showErrorAlert(code: RouterResultCode, countries _: [String]) {
    var titleVariants = [String]()
    switch code {
    case .noCurrentPosition:
      titleVariants = ["\(L("dialog_routing_check_gps_carplay"))"]
    case .startPointNotFound:
      titleVariants = ["\(L("dialog_routing_change_start_carplay"))"]
    case .endPointNotFound:
      titleVariants = ["\(L("dialog_routing_change_end_carplay"))"]
    case .routeNotFoundRedressRouteError,
         .routeNotFound:
      titleVariants = ["\(L("dialog_routing_unable_locate_route_carplay"))"]
    case .fileTooOld,
         .needMoreMaps,
         .pointsInDifferentMWM:
      titleVariants = ["\(L("dialog_routing_download_files_carplay"))"]
    case .internalError,
         .intermediatePointNotFound:
      titleVariants = ["\(L("dialog_routing_system_error_carplay"))"]
    case .noError,
         .cancelled,
         .hasWarnings,
         .transitRouteNotFoundNoNetwork,
         .transitRouteNotFoundTooLongPedestrian:
      return
    }

    let okAction = CPAlertAction(title: L("ok"), style: .cancel, handler: { [unowned self] _ in
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let alert = CPAlertTemplate(titleVariants: titleVariants, actions: [okAction])
    presentAlert(alert, animated: true)
  }

  func showRecoverRouteAlert(trip: CPTrip, isTypeCorrect: Bool) {
    guard let controller = interfaceController else { return }
    let guidance = currentGuidanceIdentity()
    let yesAction = CPAlertAction(title: L("ok"), style: .default, handler: { [weak self, weak controller] _ in
      guard let self, let controller, interfaceController === controller,
            routingOwner == .carPlay, effectiveDisplay != .device else { return }
      guard currentGuidanceIdentity() == guidance,
            router?.matchesCurrentDestination(trip, routeType: RoutingManager.routingManager.type) == true else {
        interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
        return
      }
      var info = trip.userInfo as? [String: MWMRoutePoint]

      if let startPoint = MWMRoutePoint(lastLocationAndType: .start,
                                        intermediateIndex: 0) {
        info?[CPConstants.Trip.start] = startPoint
      }
      trip.userInfo = info
      preparedToPreviewTrips = [trip]
      router?.updateStartPointAndRebuild(trip: trip)
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let noAction = CPAlertAction(title: L("cancel"), style: .cancel, handler: { [weak self, weak controller] _ in
      guard let self, let controller, interfaceController === controller,
            routingOwner == .carPlay, effectiveDisplay != .device else { return }
      guard currentGuidanceIdentity() == guidance,
            router?.matchesCurrentDestination(trip, routeType: RoutingManager.routingManager.type) == true else {
        interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
        return
      }
      FrameworkHelper.rotateMap(0.0, animated: false)
      router?.completeRouteAndRemovePoints()
      interfaceController?.dismissTemplate(animated: true, completion: templateCompletion)
    })
    let title = isTypeCorrect ? L("dialog_routing_rebuild_from_current_location_carplay") : L("dialog_routing_rebuild_for_vehicle_carplay")
    let alert = CPAlertTemplate(titleVariants: [title], actions: [noAction, yesAction])
    alert.userInfo = [CPConstants.TemplateKey.alert: CPConstants.TemplateType.restoreRoute]
    presentAlert(alert, animated: true)
  }
}

// MARK: - Pan direction offset

extension CPMapTemplate.PanDirection {
  /// A pan button moves the viewport, so the map moves the opposite way.
  /// FrameworkHelper.moveMap shifts the map by a fraction of the viewport, with the vertical
  /// axis pointing up, unlike UIKit's.
  func offset(step: CGFloat) -> UIOffset {
    UIOffset(horizontal: (contains(.left) ? step : 0) - (contains(.right) ? step : 0),
             vertical: (contains(.down) ? step : 0) - (contains(.up) ? step : 0))
  }
}
