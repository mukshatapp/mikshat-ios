import CoreApi
import CoreLocation
import UIKit

/// Connects outdoor tools to the existing map, search sheet and native place page.
@MainActor
final class MikshatOutdoorCoordinator {
  static let shared = MikshatOutdoorCoordinator()
  private weak var overlay: MikshatOutdoorMapOverlay?
  private weak var rainController: MikshatRainViewController?
  private var enabledKinds = Set<MikshatObservationKind>()
  private var observations: [MikshatObservationKind: [MikshatObservation]] = [:]
  private var sourceNames: [MikshatObservationKind: [String]] = [:]
  private var rainFrame: MikshatRainFrame?
  private var requests: [MikshatObservationKind: Task<Void, Never>] = [:]

  func prepareForRegionSelection() {
    closeRain()
    MikshatMeasurementController.stop()
    MapViewController.shared()?.searchManager.close()
    MapViewController.shared()?.dismissPlacePage()
  }

  func install(in parent: UIView) {
    if overlay == nil, let mapView = MapViewController.shared()?.mapView, mapView.superview === parent {
      let drawing = MikshatOutdoorMapOverlay(frame: parent.bounds)
      drawing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      drawing.mapView = mapView
      parent.insertSubview(drawing, aboveSubview: mapView)
      overlay = drawing
    }
    MikshatSatelliteController.shared.outdoorMenuProvider = { [weak self] in self?.menu() ?? [] }
    redraw()
  }

  private func menu() -> [UIMenuElement] {
    let layers = MikshatObservationKind.allCases.map { kind in
      UIAction(title: L(kind == .spring ? "mikshat_observation_spring" : "mikshat_observation_water"),
               image: UIImage(systemName: kind == .spring ? "leaf" : "drop"),
               state: enabledKinds.contains(kind) ? .on : .off) { [weak self] _ in
        guard let self else { return }
        let enabled = !self.enabledKinds.contains(kind)
        self.setObservationLayerEnabled(kind, enabled: enabled)
        if enabled { self.openSearch(kind) }
      }
    }
    let rain = UIAction(title: L("mikshat_rain_title"), image: UIImage(systemName: "cloud.rain")) { [weak self] _ in
      self?.showRain()
    }
    let measure = UIAction(title: L("mikshat_measure_distance"), image: UIImage(systemName: "ruler")) { [weak self] _ in
      guard let map = MapViewController.shared() else { return }
      self?.closeRain()
      map.searchManager.close()
      MikshatMeasurementController.start(on: map)
    }
    return layers + [rain, measure]
  }

  func setObservationLayerEnabled(_ kind: MikshatObservationKind, enabled: Bool) {
    if enabled { enabledKinds.insert(kind) } else { enabledKinds.remove(kind) }
    requests[kind]?.cancel()
    if enabled, let location = MikshatHeading.currentLocation {
      requests[kind] = Task { [weak self] in
        let coordinate = MikshatObservationCoordinate(latitude: location.coordinate.latitude,
                                                     longitude: location.coordinate.longitude)
        guard let result = try? await MikshatObservationsStore.shared.search(kind: kind, near: coordinate),
              !Task.isCancelled else { return }
        self?.sourceNames[kind] = Array(Set(result.hits.map { $0.source.name })).sorted()
        self?.updateObservations(result.hits.map(\.observation), kind: kind)
      }
    }
    MikshatSatelliteController.shared.refreshMenu()
    redraw()
  }

  func updateObservations(_ values: [MikshatObservation], kind: MikshatObservationKind) {
    // A filtered search result wins over an older unfiltered layer request.
    requests[kind]?.cancel()
    requests[kind] = nil
    observations[kind] = values.filter { $0.kind == kind && $0.isSearchEligible }
    redraw()
  }

  func updateObservationSources(_ names: [String], kind: MikshatObservationKind) {
    sourceNames[kind] = names
  }

  func showObservation(_ observation: MikshatObservation) {
    enabledKinds.insert(observation.kind)
    var values = observations[observation.kind] ?? []
    values.removeAll { $0.id == observation.id }
    values.insert(observation, at: 0)
    observations[observation.kind] = values
    MikshatSatelliteController.shared.refreshMenu()
    redraw()
  }

  private func openSearch(_ kind: MikshatObservationKind) {
    closeRain()
    MikshatMeasurementController.stop()
    guard let manager = MapViewController.shared()?.searchManager else { return }
    manager.startSearching(isRouting: false)
    manager.viewController?.selectOutdoorSearch(kind)
  }

  private func showRain() {
    guard rainController == nil, let map = MapViewController.shared() else { return }
    MikshatMeasurementController.stop()
    map.searchManager.close()
    map.dismissPlacePage()
    let controller = MikshatRainViewController { [weak self] frame in
      self?.rainFrame = frame
      self?.redraw()
    }
    controller.onClose = { [weak self] in self?.closeRain() }
    map.addChild(controller)
    controller.view.frame = map.view.bounds
    controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    map.view.addSubview(controller.view)
    controller.didMove(toParent: map)
    rainController = controller
  }

  private func closeRain() {
    rainController?.willMove(toParent: nil)
    rainController?.view.removeFromSuperview()
    rainController?.removeFromParent()
    rainController = nil
    rainFrame = nil
    redraw()
  }

  private func redraw() {
    var shapes: [MikshatOutdoorShape] = []
    var credits: [String] = []
    for kind in MikshatObservationKind.allCases where enabledKinds.contains(kind) {
      for observation in (observations[kind] ?? []).prefix(200) {
        let color: UIColor = kind == .spring ? .systemGreen : .systemBlue
        shapes.append(.init(rings: observation.geometry.polygons.flatMap { polygon in
          polygon.map { ring in
            ring.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
          }
        }, color: color, opacity: 0.25))
      }
      if let latest = observations[kind]?.map(\.observedAt).max() {
        let date = DateFormatter.localizedString(from: latest, dateStyle: .short, timeStyle: .none)
        let title = L(kind == .spring ? "mikshat_observation_spring" : "mikshat_observation_water")
        credits.append(title + " · " + L("mikshat_outdoor_estimated") + " · " + date +
                       " · " + (sourceNames[kind] ?? []).joined(separator: ", "))
      }
    }
    if let frame = rainFrame {
      // These are source-provided cells or model sampling footprints, not an interpolated radar image.
      for cell in frame.cells where cell.value > 0 {
        let latitude = cell.coordinate.latitude
        let longitude = cell.coordinate.longitude
        let latDelta = cell.halfSizeMeters / 111_195
        let lonDelta = latDelta / max(0.08, cos(latitude * .pi / 180))
        let ring = [CLLocationCoordinate2D(latitude: latitude - latDelta, longitude: longitude - lonDelta),
                    .init(latitude: latitude - latDelta, longitude: longitude + lonDelta),
                    .init(latitude: latitude + latDelta, longitude: longitude + lonDelta),
                    .init(latitude: latitude + latDelta, longitude: longitude - lonDelta)]
        let color: UIColor = cell.value < 1 ? .systemTeal : cell.value < 5 ? .systemBlue :
          cell.value < 15 ? .systemYellow : .systemRed
        shapes.append(.init(rings: [ring], color: color, opacity: 0.38))
      }
    }
    overlay?.shapes = shapes
    overlay?.attribution = credits.joined(separator: "\n")
  }
}

private struct MikshatOutdoorShape {
  let rings: [[CLLocationCoordinate2D]]
  let color: UIColor
  let opacity: CGFloat
}

private final class MikshatOutdoorDisplayTarget: NSObject {
  weak var drawing: MikshatOutdoorMapOverlay?
  @objc func refresh() { drawing?.refreshGeometry() }
}

/// Projects geographic boundaries through the native renderer so rotation and tilt stay aligned.
private final class MikshatOutdoorMapOverlay: UIView {
  weak var mapView: UIView?
  var shapes: [MikshatOutdoorShape] = [] { didSet { rebuild() } }
  private var layers: [CAShapeLayer] = []
  private var displayLink: CADisplayLink?
  private var previousSignature: [CGPoint] = []
  private var displayRings: [[[CLLocationCoordinate2D]]] = []
  private let displayTarget = MikshatOutdoorDisplayTarget()
  private let credits = UILabel()
  var attribution = "" { didSet { credits.text = attribution; credits.isHidden = attribution.isEmpty } }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    displayTarget.drawing = self
    credits.font = MikshatFont.preferredFont(forTextStyle: .caption2)
    credits.adjustsFontForContentSizeCategory = true
    credits.numberOfLines = 0
    credits.textColor = .label
    credits.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.9)
    credits.isHidden = true
    credits.translatesAutoresizingMaskIntoConstraints = false
    addSubview(credits)
    NSLayoutConstraint.activate([
      credits.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 72),
      credits.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -72),
      credits.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -60),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  deinit { displayLink?.invalidate() }

  override func layoutSubviews() {
    super.layoutSubviews()
    previousSignature = []
    refreshGeometry()
  }

  private func rebuild() {
    layers.forEach { $0.removeFromSuperlayer() }
    layers = shapes.map { shape in
      let drawing = CAShapeLayer()
      drawing.fillRule = .evenOdd
      drawing.fillColor = shape.color.withAlphaComponent(shape.opacity).cgColor
      drawing.strokeColor = shape.color.withAlphaComponent(0.85).cgColor
      drawing.lineWidth = 1
      layer.addSublayer(drawing)
      return drawing
    }
    bringSubviewToFront(credits)
    let vertexCount = shapes.reduce(0) { total, shape in total + shape.rings.reduce(0) { $0 + $1.count } }
    let samplingStep = max(1, Int(ceil(Double(vertexCount) / 20_000)))
    displayRings = shapes.map { shape in
      shape.rings.map { ring in
        let step = min(samplingStep, max(1, ring.count / 4))
        return stride(from: 0, to: ring.count, by: step).map { ring[$0] }
      }
    }
    previousSignature = []
    if shapes.isEmpty {
      displayLink?.invalidate()
      displayLink = nil
    } else if displayLink == nil {
      let link = CADisplayLink(target: displayTarget, selector: #selector(MikshatOutdoorDisplayTarget.refresh))
      link.preferredFramesPerSecond = 15
      link.add(to: .main, forMode: .common)
      displayLink = link
    }
    refreshGeometry()
  }

  fileprivate func refreshGeometry() {
    guard window != nil, let mapView, !shapes.isEmpty, !FrameworkHelper.isFrameworkDestroyed() else { return }
    let references = [CLLocationCoordinate2D(latitude: 24, longitude: 46),
                      CLLocationCoordinate2D(latitude: 25, longitude: 47),
                      CLLocationCoordinate2D(latitude: 20, longitude: 40)]
    let signature = references.map {
      MikshatMapToolsBridge.screenPoint(for: $0, contentScale: mapView.contentScaleFactor)
    }
    guard signature != previousSignature else { return }
    previousSignature = signature
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (rings, drawing) in zip(displayRings, layers) {
      let path = UIBezierPath()
      for ring in rings {
        var began = false
        for coordinate in ring {
          let projected = MikshatMapToolsBridge.screenPoint(for: coordinate, contentScale: mapView.contentScaleFactor)
          let point = mapView.convert(projected, to: self)
          guard point.x.isFinite, point.y.isFinite else { continue }
          if began { path.addLine(to: point) } else { path.move(to: point); began = true }
        }
        if began { path.close() }
      }
      drawing.path = path.cgPath
    }
    CATransaction.commit()
  }
}
