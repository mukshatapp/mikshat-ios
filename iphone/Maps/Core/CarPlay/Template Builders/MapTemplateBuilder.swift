import CarPlay

enum CarPlayLocationButtonState: Equatable {
  case noPosition
  case pending
  case browsing
  case northUp
  case headingUp

  enum Action: Equatable {
    case recenter
    case followNorth
    case followHeading
  }

  init(positionMode: MWMMyPositionMode) {
    switch positionMode {
    case .notFollowNoPosition: self = .noPosition
    case .pendingPosition: self = .pending
    case .notFollow: self = .browsing
    case .follow: self = .northUp
    case .followAndRotate: self = .headingUp
    }
  }

  var action: Action {
    switch self {
    case .noPosition, .pending, .browsing: .recenter
    case .northUp: .followHeading
    case .headingUp: .followNorth
    }
  }

  var accessibilityLabel: String {
    let gps = L("mikshat_carplay_gps")
    switch self {
    case .northUp: return "\(gps), \(L("mikshat_carplay_north_up"))"
    case .headingUp: return "\(gps), \(L("mikshat_carplay_heading_up"))"
    case .noPosition: return "\(gps), \(L("mikshat_location_unavailable"))"
    case .pending, .browsing: return gps
    }
  }

  var symbolName: String {
    switch self {
    case .noPosition: "location.slash"
    case .pending, .browsing: "location"
    case .northUp: "location.north.line.fill"
    case .headingUp: "location.north.fill"
    }
  }

  var isFollowing: Bool { self == .northUp || self == .headingUp }

  func bearingForAcknowledgedRequest(northUp: Bool) -> Double? {
    northUp && self == .northUp ? 0 : nil
  }
}

final class MapTemplateBuilder {
  enum MapButtonType {
    case zoomIn
    case zoomOut
    case recenter
  }

  enum BarButtonType {
    case dismissPaning
    case destination
    case settings
    case mapOptions
    case mute
    case unmute
    case redirectRoute
    case endRoute
    case saveLocation
    case tripInformation
  }

  private enum Constants {
    static let carPlayGuidanceBackgroundColor = UIColor(46, 100, 51, 1.0)
  }

  // MARK: - CPMapTemplate builders

  class func buildBaseTemplate(positionMode: MWMMyPositionMode, isOnRoute: Bool) -> CPMapTemplate {
    let mapTemplate = CPMapTemplate()
    mapTemplate.hidesButtonsWithNavigationBar = false
    configureBaseUI(mapTemplate, positionMode: positionMode, isOnRoute: isOnRoute)
    return mapTemplate
  }

  class func buildNavigationTemplate(positionMode: MWMMyPositionMode) -> CPMapTemplate {
    let mapTemplate = CPMapTemplate()
    mapTemplate.hidesButtonsWithNavigationBar = false
    configureNavigationUI(mapTemplate, positionMode: positionMode)
    return mapTemplate
  }

  class func buildTripPreviewTemplate(forTrips trips: [CPTrip]) -> CPMapTemplate {
    let mapTemplate = CPMapTemplate()
    mapTemplate.userInfo = MapInfo(type: CPConstants.TemplateType.preview, trips: trips)
    setupMapButtons(mapTemplate)
    mapTemplate.leadingNavigationBarButtons = []
    mapTemplate.trailingNavigationBarButtons = []
    return mapTemplate
  }

  // MARK: - MapTemplate UI configs

  class func configureBaseUI(_ mapTemplate: CPMapTemplate, positionMode: MWMMyPositionMode, isOnRoute: Bool) {
    mapTemplate.userInfo = MapInfo(type: CPConstants.TemplateType.main)
    setupMapButtons(mapTemplate, positionMode: positionMode)
    mapTemplate.trailingNavigationBarButtons = []
    setupLeadingNavigationBarButtons(mapTemplate, positionMode: positionMode, isOnRoute: isOnRoute)
  }

  class func configurePanUI(_ mapTemplate: CPMapTemplate) {
    setPanning(true, on: mapTemplate)
    mapTemplate.hidesButtonsWithNavigationBar = false
    mapTemplate.mapButtons = buildPersistentMapButtons(on: mapTemplate, positionMode: CarPlayService.shared.mapPositionMode)

    let doneButton = buildBarButton(type: .dismissPaning) { [weak mapTemplate] _ in
      mapTemplate?.dismissPanningInterface(animated: true)
    }
    mapTemplate.leadingNavigationBarButtons = []
    mapTemplate.trailingNavigationBarButtons = [doneButton]
  }

  class func configureNavigationUI(_ mapTemplate: CPMapTemplate, positionMode: MWMMyPositionMode) {
    mapTemplate.userInfo = MapInfo(type: CPConstants.TemplateType.navigation)
    setupMapButtons(mapTemplate, positionMode: positionMode)
    setupLeadingNavigationBarButtons(mapTemplate, positionMode: positionMode, isOnRoute: true)
    let endButton = buildBarButton(type: .endRoute) { [weak mapTemplate] _ in
      guard let mapTemplate else { return }
      CarPlayService.shared.cancelCurrentTrip(from: mapTemplate)
    }
    mapTemplate.trailingNavigationBarButtons = [endButton]
    mapTemplate.guidanceBackgroundColor = Constants.carPlayGuidanceBackgroundColor
  }

  // MARK: - Conditional navigation buttons

  /// Follow native panning callbacks without a synchronous query to the car's UI process.
  class func isPanning(_ mapTemplate: CPMapTemplate) -> Bool {
    (mapTemplate.userInfo as? MapInfo)?.isPanning ?? false
  }

  class func setPanning(_ isVisible: Bool, on mapTemplate: CPMapTemplate) {
    var info = mapTemplate.userInfo as? MapInfo ?? MapInfo(type: CPConstants.TemplateType.main)
    info.isPanning = isVisible
    mapTemplate.userInfo = info
  }

  class func setupMapButtons(_ mapTemplate: CPMapTemplate, positionMode: MWMMyPositionMode? = nil) {
    mapTemplate.hidesButtonsWithNavigationBar = false
    guard !isPanning(mapTemplate) else { return }
    mapTemplate.mapButtons = buildPersistentMapButtons(on: mapTemplate,
                                                      positionMode: positionMode ?? CarPlayService.shared.mapPositionMode)
  }

  private class func buildPersistentMapButtons(on mapTemplate: CPMapTemplate,
                                               positionMode: MWMMyPositionMode) -> [CPMapButton] {
    let zoomInButton = buildMapButton(type: .zoomIn) { _ in
      FrameworkHelper.zoomMap(.in)
    }
    let zoomOutButton = buildMapButton(type: .zoomOut) { _ in
      FrameworkHelper.zoomMap(.out)
    }
    let state = CarPlayLocationButtonState(positionMode: positionMode)
    let recenterButton = CPMapButton { _ in CarPlayService.shared.activateLocationOrientationControl() }
    recenterButton.image = locationButtonImage(state: state, focused: false,
                                               traits: CarPlayService.shared.templateTraitCollection)
    recenterButton.focusedImage = locationButtonImage(state: state, focused: true,
                                                      traits: CarPlayService.shared.templateTraitCollection)
    recenterButton.accessibilityLabel = state.accessibilityLabel
    let panButton = CPMapButton { [weak mapTemplate] _ in
      guard let mapTemplate else { return }
      CarPlayService.shared.activatePanningControl(from: mapTemplate)
    }
    panButton.image = UIImage.btnCarplayPan.withRenderingMode(.alwaysOriginal)
    panButton.focusedImage = resolveFocusedImage(.btnCarplayPanFocused,
                                                 for: CarPlayService.shared.templateTraitCollection)
    panButton.accessibilityLabel = L("mikshat_carplay_pan")
    return [zoomInButton, zoomOutButton, recenterButton, panButton]
  }

  class func setupLeadingNavigationBarButtons(_ mapTemplate: CPMapTemplate, positionMode: MWMMyPositionMode, isOnRoute: Bool) {
    guard !isPanning(mapTemplate) else { return }
    guard isOnRoute else {
      let buttons = CarPlayActionTemplates.browseButtons(
        isRecording: CarPlayService.shared.isTrackRecording,
        search: guardedMapAction(from: mapTemplate) { CarPlayService.shared.showSearch() },
        bookmarks: guardedMapAction(from: mapTemplate) { CarPlayService.shared.showBookmarks() },
        save: guardedMapAction(from: mapTemplate) { CarPlayService.shared.saveCurrentLocation() },
        toggleRecording: guardedMapAction(from: mapTemplate) { CarPlayService.shared.toggleTrackRecording() }
      )
      mapTemplate.leadingNavigationBarButtons = buttons.leading
      mapTemplate.trailingNavigationBarButtons = buttons.trailing
      return
    }
    let isTTSEnabled = MWMTextToSpeech.isTTSEnabled()
    let muteButton = buildBarButton(type: isTTSEnabled ? .mute : .unmute) { [weak mapTemplate] _ in
      guard let mapTemplate else { return }
      CarPlayService.shared.performMapControlAction(from: mapTemplate) {
        MWMTextToSpeech.setTTSEnabled(!MWMTextToSpeech.isTTSEnabled())
        setupLeadingNavigationBarButtons(mapTemplate, positionMode: positionMode, isOnRoute: isOnRoute)
      }
    }
    let save = guardedMapAction(from: mapTemplate) {
      CarPlayService.shared.saveCurrentLocation()
    }
    let saveButton = buildBarButton(type: .saveLocation) { _ in save() }
    mapTemplate.leadingNavigationBarButtons = [muteButton, saveButton]
  }

  /// A recorder callback must not overwrite panning or an active trip's stop control.
  class func updateTrackRecordingButton(on mapTemplate: CPMapTemplate, isRecording: Bool) {
    guard (mapTemplate.userInfo as? MapInfo)?.type == CPConstants.TemplateType.main,
          !isPanning(mapTemplate) else { return }
    let save = guardedMapAction(from: mapTemplate) { CarPlayService.shared.saveCurrentLocation() }
    let saveButton = buildBarButton(type: .saveLocation) { _ in save() }
    let toggleRecording = guardedMapAction(from: mapTemplate) {
      CarPlayService.shared.toggleTrackRecording()
    }
    let recordButton = CarPlayActionTemplates.recordingButton(isRecording: isRecording, handler: toggleRecording)
    mapTemplate.trailingNavigationBarButtons = [saveButton, recordButton]
  }

  private class func guardedMapAction(from mapTemplate: CPMapTemplate,
                                      action: @escaping () -> Void) -> () -> Void {
    { [weak mapTemplate] in
      guard let mapTemplate else { return }
      CarPlayService.shared.performMapControlAction(from: mapTemplate, action: action)
    }
  }

  /// Use the actual renderer mode for the arrow and ring, including while a mode change is pending.
  class func locationButtonImage(state: CarPlayLocationButtonState, focused: Bool,
                                traits: UITraitCollection) -> UIImage {
    let size = CGSize(width: 56, height: 56)
    let dark = traits.userInterfaceStyle == .dark
    let background: UIColor = focused ? .systemBlue : (dark ? UIColor(white: 0.16, alpha: 1) : .white)
    let foreground: UIColor = focused || dark ? .white : UIColor(red: 0.086, green: 0.31, blue: 0.263, alpha: 1)
    return UIGraphicsImageRenderer(size: size).image { _ in
      let disc = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
      background.setFill()
      disc.fill()
      let ring = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6))
      ring.lineWidth = state.isFollowing ? 2.5 : 1.5
      if state == .pending { ring.setLineDash([2, 3], count: 2, phase: 0) }
      foreground.withAlphaComponent(state.isFollowing || focused ? 1 : 0.5).setStroke()
      ring.stroke()
      let symbol = UIImage(systemName: state.symbolName,
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .semibold))?
        .withTintColor(foreground, renderingMode: .alwaysOriginal)
      if let symbol {
        let symbolSize = symbol.size
        symbol.draw(at: CGPoint(x: (size.width - symbolSize.width) / 2,
                                y: (size.height - symbolSize.height) / 2))
      }
    }.withRenderingMode(.alwaysOriginal)
  }

  // MARK: - CPMapButton builder

  private class func buildMapButton(type: MapButtonType, action: ((CPMapButton) -> Void)?) -> CPMapButton {
    let (image, focusedImage): (UIImage, UIImage) = switch type {
    case .zoomIn: (.btnZoomIn, .btnCarplayZoomInFocused)
    case .zoomOut: (.btnZoomOut, .btnCarplayZoomOutFocused)
    case .recenter: (.btnGetPosition, .btnCarplayGetPositionFocused)
    }
    let button = CPMapButton(handler: action)
    // Original rendering keeps the artwork's own contrast; CarPlay would otherwise tint both states.
    // The focused variants swap the disc and glyph colours so the button stands out when selected.
    button.image = image.withRenderingMode(.alwaysOriginal)
    button.focusedImage = resolveFocusedImage(focusedImage, for: CarPlayService.shared.templateTraitCollection)
    switch type {
    case .zoomIn: button.accessibilityLabel = L("zoom_in")
    case .zoomOut: button.accessibilityLabel = L("zoom_out")
    case .recenter: button.accessibilityLabel = L("mikshat_carplay_gps")
    }
    return button
  }

  /// CarPlay sends the image of a map button in both appearances, but the focused image only as given,
  /// so it must be resolved for the car: CarPlayService rebuilds the buttons when its appearance changes.
  class func resolveFocusedImage(_ image: UIImage, for traits: UITraitCollection) -> UIImage {
    (image.imageAsset?.image(with: traits) ?? image).withRenderingMode(.alwaysOriginal)
  }

  // MARK: - CPBarButton builder

  private class func buildBarButton(type: BarButtonType, action: ((CPBarButton) -> Void)?) -> CPBarButton {
    let button: CPBarButton = switch type {
    case .dismissPaning:
      CPBarButton(title: L("done"), handler: action)
    case .destination:
      CPBarButton(title: L("pick_destination"), handler: action)
    case .settings:
      CPBarButton(image: UIImage.icCarplaySettings, handler: action)
    case .mapOptions:
      CPBarButton(title: L("mikshat_carplay_map_options"), handler: action)
    case .mute:
      CPBarButton(image: UIImage.icCarplayUnmuted, handler: action)
    case .unmute:
      CPBarButton(image: UIImage.icCarplayMuted, handler: action)
    case .redirectRoute:
      CPBarButton(image: UIImage.icCarplayRedirectRoute, handler: action)
    case .endRoute:
      CarPlayActionTemplates.endButton(handler: action)
    case .saveLocation:
      CPBarButton(title: L("mikshat_carplay_save_location"), handler: action)
    case .tripInformation:
      CPBarButton(image: UIImage(systemName: "info.circle")!, handler: action)
    }
    switch type {
    case .endRoute: button.accessibilityLabel = L("navigation_stop_button")
    case .tripInformation: button.accessibilityLabel = L("mikshat_carplay_trip_info")
    default: break
    }
    return button
  }
}
