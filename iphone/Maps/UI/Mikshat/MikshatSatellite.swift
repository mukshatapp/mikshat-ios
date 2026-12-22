import UIKit

final class MikshatSatelliteController {
  static let shared = MikshatSatelliteController()
  var outdoorMenuProvider: (() -> [UIMenuElement])? { didSet { refreshMenu() } }
  var googleClientProvider: () -> MikshatGoogleTileClient? = { MikshatGoogleTileClient.configured() }
  private weak var button: UIButton?
  private weak var mapView: UIView?
  private var topConstraint: NSLayoutConstraint?
  private var foregroundObserver: NSObjectProtocol?
  private var backgroundObserver: NSObjectProtocol?
  private weak var mapErrorAlert: UIAlertController?
  private var session: MikshatGoogleTileSession?
  private var client: MikshatGoogleTileClient?
  private var work: Task<Void, Never>?
  private var viewportTimer: Timer?
  private var requestedViewport: MikshatImageryViewport?
  private var creditedViewport: MikshatImageryViewport?
  private var tilesEnabled = false
  private var enabled = false
  private var credits: UIStackView?
  private var creditsObstructionConstraints: [NSLayoutConstraint] = []
  private var copyrightLabel: UILabel?
  private var googleLogo: UIImage?

  func install(in view: UIView) {
    guard button == nil else { return }
    mapView = view
    let button = MikshatSatelliteButton(type: .system)
    button.setImage(UIImage(systemName: "line.3.horizontal"), for: .normal)
    button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 27), forImageIn: .normal)
    button.tintColor = MikshatStyle.green
    button.backgroundColor = .clear
    button.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(button)
    topConstraint = button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 58)
    NSLayoutConstraint.activate([
      button.leftAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leftAnchor, constant: 14),
      topConstraint!, button.widthAnchor.constraint(equalToConstant: 48), button.heightAnchor.constraint(equalToConstant: 48),
    ])
    button.accessibilityIdentifier = "map.layers"
    button.accessibilityLabel = L("mikshat_map_layers")
    if ProcessInfo.processInfo.arguments.contains("-MikshatLiveGoogleVerification") {
      button.liveVerificationMetadata = { [weak self] in self?.liveVerificationMetadata() }
    }
    button.showsMenuAsPrimaryAction = true
    self.button = button
    foregroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.enableBundledMaps() }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.disableGoogle() }
    // Retain the legacy source configuration, but never silently use its unauthenticated Google route.
    UserDefaults.standard.set(false, forKey: "mikshat_satellite_enabled")
    Settings.setBackgroundTilesEnabled(false)
    enableBundledMaps()
    refreshMenu()
  }

  func updateLayout(in view: UIView) {
    let top: CGFloat = view.bounds.width > view.bounds.height ? 8 : 58
    if topConstraint?.constant != top { topConstraint?.constant = top }
    guard let credits else { return }
    let obstructions = MikshatHomeControls.homeNavigationObstructions(in: view)
    let previous = creditsObstructionConstraints.compactMap { $0.secondItem as? UIView }
    guard previous.count != obstructions.count || !zip(previous, obstructions).allSatisfy({ $0.0 === $0.1 }) else { return }
    NSLayoutConstraint.deactivate(creditsObstructionConstraints)
    creditsObstructionConstraints = obstructions.map {
      credits.bottomAnchor.constraint(lessThanOrEqualTo: $0.topAnchor, constant: -8)
    }
    NSLayoutConstraint.activate(creditsObstructionConstraints)
  }

  func buttonFrame(in view: UIView) -> CGRect? {
    guard let button, button.window != nil, !button.isHidden else { return nil }
    return button.convert(button.bounds, to: view)
  }

  func googleAction() -> UIAction {
    UIAction(title: L("mikshat_google_earth"), image: UIImage(systemName: "globe.europe.africa"),
             identifier: UIAction.Identifier("map.google.satellite"),
             state: enabled ? .on : .off) { [weak self] _ in
      guard let self else { return }
      if self.enabled { self.disableGoogle() } else { self.enableGoogle() }
    }
  }

  func refreshMenu() {
    button?.menu = UIMenu(children: (outdoorMenuProvider?() ?? []) + [googleAction()])
  }

  private func enableGoogle() {
    guard let client = googleClientProvider() else {
      showMessage(key: "mikshat_google_not_configured")
      return
    }
    self.client = client
    enabled = true
    refreshMenu()
    work?.cancel()
    work = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let session = try await client.createSession()
        let logo = try await self.loadGoogleLogo()
        try Task.checkCancellation()
        self.session = session
        self.googleLogo = logo
        self.installCredits()
        self.refreshViewport()
        self.viewportTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
          self?.refreshViewport()
        }
      } catch is CancellationError { }
      catch {
        if Task.isCancelled { return }
        self.disableGoogle()
        self.showMessage(key: "mikshat_google_unavailable")
      }
    }
  }

  private func refreshViewport() {
    guard enabled, let client, let session else { return }
    if let mapView { updateLayout(in: mapView) }
    guard session.expiresAt.timeIntervalSinceNow > 60 else { disableGoogle(); return }
    let bounds = MapImageryBridge.viewportBounds().map(\.doubleValue)
    guard bounds.count == 4 else { return }
    let viewport = MikshatImageryViewport(south: max(-85.051129, bounds[0]), west: max(-180, bounds[1]),
                                          north: min(85.051129, bounds[2]), east: min(180, bounds[3]),
                                          zoom: max(0, min(20, Int(FrameworkHelper.currentZoomLevel()) - 1)))
    if tilesEnabled && creditedViewport?.contains(viewport) != true {
      // Do not show imagery beyond the region for which actual provider credits are known.
      MapImageryBridge.clearEphemeralTiles()
      tilesEnabled = false
      credits?.isHidden = true
    }
    let prefetchRegion = viewport.expanded(margin: 0.5)
    if creditedViewport?.contains(prefetchRegion) == true || requestedViewport?.contains(prefetchRegion) == true { return }
    let attributionViewport = viewport.expanded(margin: 1)
    requestedViewport = attributionViewport
    work?.cancel()
    work = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let attribution = try await client.attribution(for: attributionViewport, session: session)
        try Task.checkCancellation()
        guard self.enabled, self.requestedViewport == attributionViewport else { return }
        self.copyrightLabel?.text = attribution
        self.creditedViewport = attributionViewport
        self.credits?.isHidden = false
        if !self.tilesEnabled {
          guard MapImageryBridge.setEphemeralTemplate(try session.tileTemplate(),
                                                       bundleIdentifier: client.bundleIdentifier) else {
            throw MikshatImageryError.invalidResponse
          }
          self.tilesEnabled = true
        }
      } catch is CancellationError { }
      catch {
        if Task.isCancelled { return }
        self.disableGoogle()
        self.showMessage(key: "mikshat_google_unavailable")
      }
    }
  }

  private func disableGoogle() {
    enabled = false
    work?.cancel()
    work = nil
    viewportTimer?.invalidate()
    viewportTimer = nil
    MapImageryBridge.clearEphemeralTiles()
    NSLayoutConstraint.deactivate(creditsObstructionConstraints)
    creditsObstructionConstraints = []
    credits?.removeFromSuperview()
    credits = nil
    copyrightLabel = nil
    requestedViewport = nil
    creditedViewport = nil
    tilesEnabled = false
    session = nil
    client = nil
    refreshMenu()
  }

  private func loadGoogleLogo() async throws -> UIImage {
    if let googleLogo { return googleLogo }
    // Official unmodified Google Maps attribution asset, included with its source provenance.
    guard let image = UIImage(named: "MikshatGoogleMapsLogo") else { throw MikshatImageryError.invalidResponse }
    return image
  }

  private func installCredits() {
    guard credits == nil, let mapView, let googleLogo else { return }
    let logo = UIImageView(image: googleLogo)
    logo.contentMode = .scaleAspectFit
    logo.isAccessibilityElement = true
    logo.accessibilityLabel = "Google Maps"
    logo.accessibilityIdentifier = "map.google.logo"
    logo.widthAnchor.constraint(equalToConstant: 98).isActive = true
    logo.heightAnchor.constraint(equalToConstant: 18).isActive = true
    let label = UILabel()
    label.font = MikshatFont.preferredFont(forTextStyle: .caption2)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textColor = .black
    label.accessibilityIdentifier = "map.google.copyright"
    let stack = UIStackView(arrangedSubviews: [logo, label])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 12
    stack.isLayoutMarginsRelativeArrangement = true
    stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 5, trailing: 10)
    stack.backgroundColor = .white
    stack.accessibilityIdentifier = "map.google.credits"
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.isHidden = true
    mapView.addSubview(stack)
    // Prefer the map's bottom edge when home navigation is absent. Required
    // constraints above every real home control take precedence when present.
    let preferredBottom = stack.bottomAnchor.constraint(equalTo: mapView.safeAreaLayoutGuide.bottomAnchor, constant: -8)
    preferredBottom.priority = .defaultHigh
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: mapView.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      preferredBottom,
      stack.bottomAnchor.constraint(lessThanOrEqualTo: mapView.safeAreaLayoutGuide.bottomAnchor, constant: -8),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: mapView.safeAreaLayoutGuide.trailingAnchor, constant: -10),
    ])
    credits = stack
    copyrightLabel = label
    updateLayout(in: mapView)
  }

  // Opt-in UI verification reads facts from the normal controller and renderer;
  // no credential, authenticated URL, or replacement map data is exposed.
  private func liveVerificationMetadata() -> String? {
    guard Thread.isMainThread, let map = MapViewController.shared() else { return nil }
    let ready = map.mapView.drapeEngineCreated && map.mapView.graphicContextInitialized
    let bounds = ready ? MapImageryBridge.viewportBounds().map(\.doubleValue) : []
    let zoom = ready ? Double(FrameworkHelper.currentZoomLevel()) : 0
    guard bounds.allSatisfy(\.isFinite), zoom.isFinite else { return nil }
    let viewport = bounds.count == 4 ? MikshatImageryViewport(
      south: bounds[0], west: bounds[1], north: bounds[2], east: bounds[3],
      zoom: max(0, min(20, Int(zoom) - 1))) : nil
    let values: [String: Any] = [
      "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
      "language": Bundle.main.preferredLocalizations.first ?? "",
      "testRendererDisabled": MapsAppDelegate.isTestsEnvironment(),
      "rendererReady": ready,
      "metalLayer": String(describing: type(of: map.mapView.layer)) == "CAMetalLayer",
      "windowAttached": map.view.window?.isKeyWindow == true && map.view.window?.isHidden == false,
      "enabled": enabled,
      "tilesEnabled": tilesEnabled,
      "attributionCoversViewport": viewport.map { creditedViewport?.contains($0) == true } ?? false,
      "logoVisible": googleLogo != nil && credits?.window != nil && credits?.isHidden == false,
      "copyrightPresent": copyrightLabel?.text != nil,
      "copyrightEmpty": copyrightLabel?.text?.isEmpty ?? true,
      "viewport": bounds,
      "nativeZoom": zoom,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private func showMessage(key: String) {
    guard var presenter = button?.window?.rootViewController else { return }
    while let presented = presenter.presentedViewController { presenter = presented }
    let alert = UIAlertController(title: L("mikshat_google_earth"), message: L(key), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("ok"), style: .default))
    presenter.present(alert, animated: true)
  }

  private func enableBundledMaps() {
    if !MikshatSupplementaryMaps.shared.enableAll() { showMapError() }
  }

  private func showMapError() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.mapErrorAlert == nil,
            var presenter = self.button?.window?.rootViewController else { return }
      while let presented = presenter.presentedViewController { presenter = presented }
      let alert = UIAlertController(title: L("mikshat_supplementary_maps"),
                                    message: L("mikshat_supplementary_map_unavailable"), preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: L("downloader_retry"), style: .default) { [weak self, weak alert] _ in
        alert?.dismiss(animated: true) {
          self?.mapErrorAlert = nil
          self?.enableBundledMaps()
        }
      })
      alert.addAction(UIAlertAction(title: L("ok"), style: .default))
      self.mapErrorAlert = alert
      presenter.present(alert, animated: true)
    }
  }
}

private final class MikshatSatelliteButton: UIButton {
  var liveVerificationMetadata: (() -> String?)?

  override var accessibilityValue: String? {
    get { liveVerificationMetadata?() ?? super.accessibilityValue }
    set { super.accessibilityValue = newValue }
  }
}
