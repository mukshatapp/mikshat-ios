import CoreLocation
import UIKit

/// A temporary drawing over the existing offline-capable map. The native map keeps handling pan and zoom.
@objc(MikshatMeasurementController)
final class MikshatMeasurementController: UIViewController, UIGestureRecognizerDelegate {
  private static weak var active: MikshatMeasurementController?
  private weak var mapView: UIView?
  private var measurement = MikshatMeasurement()
  private var handles: [UIButton] = []
  private var segmentLabels: [UILabel] = []
  private let line = CAShapeLayer()
  private let total = UILabel()
  private let undo = UIButton(type: .system)
  private let save = UIButton(type: .system)
  private let panel = UIStackView()
  private let panelScroll = UIScrollView()
  private let heading = UIStackView()
  private let actions = UIStackView()
  private var displayLink: CADisplayLink?
  private var dragOffset = CGPoint.zero
  private var previousScreenPoints: [CGPoint] = []
  private lazy var mapTap = UITapGestureRecognizer(target: self, action: #selector(addPoint(_:)))

  @objc static func start(on controller: UIViewController) {
    if let active {
      active.view.superview?.bringSubviewToFront(active.view)
      return
    }
    guard let mapController = (controller as? MapViewController) ?? MapViewController.shared(),
          mapController.view.window != nil else { return }
    mapController.dismissPlacePage()
    let tool = MikshatMeasurementController()
    tool.mapView = mapController.mapView
    mapController.addChild(tool)
    tool.view.translatesAutoresizingMaskIntoConstraints = false
    mapController.view.addSubview(tool.view)
    NSLayoutConstraint.activate([
      tool.view.leadingAnchor.constraint(equalTo: mapController.view.leadingAnchor),
      tool.view.trailingAnchor.constraint(equalTo: mapController.view.trailingAnchor),
      tool.view.topAnchor.constraint(equalTo: mapController.view.topAnchor),
      tool.view.bottomAnchor.constraint(equalTo: mapController.view.bottomAnchor),
    ])
    tool.didMove(toParent: mapController)
    active = tool
  }

  @objc static func stop() { active?.finish() }

  override func loadView() { view = MikshatMeasurementOverlayView() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.accessibilityIdentifier = "measurement.overlay"
    view.tintColor = MikshatStyle.green
    line.strokeColor = MikshatStyle.green.cgColor
    line.fillColor = UIColor.clear.cgColor
    line.lineWidth = 3
    line.lineJoin = .round
    line.lineCap = .round
    view.layer.addSublayer(line)

    let title = label(L("mikshat_measure_distance"), style: .headline)
    let close = UIButton(type: .system)
    close.setImage(UIImage(systemName: "xmark"), for: .normal)
    close.accessibilityLabel = L("close")
    close.accessibilityIdentifier = "measurement.close"
    close.addTarget(self, action: #selector(finish), for: .touchUpInside)
    [title, close].forEach(heading.addArrangedSubview)
    heading.alignment = .center
    heading.spacing = 12
    heading.backgroundColor = .secondarySystemBackground
    heading.layer.cornerRadius = 16
    heading.isLayoutMarginsRelativeArrangement = true
    heading.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 8)
    heading.translatesAutoresizingMaskIntoConstraints = false
    close.widthAnchor.constraint(equalToConstant: 44).isActive = true
    close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    view.addSubview(heading)

    panel.axis = .vertical
    panel.spacing = 8
    panel.backgroundColor = .secondarySystemBackground
    panel.layer.cornerRadius = 18
    panel.isLayoutMarginsRelativeArrangement = true
    panel.layoutMargins = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
    panel.translatesAutoresizingMaskIntoConstraints = false
    let hint = label(L("mikshat_measure_hint"), style: .subheadline)
    let disclaimer = label(L("mikshat_measure_straight_line"), style: .caption1)
    disclaimer.textColor = .secondaryLabel
    total.font = MikshatFont.preferredFont(forTextStyle: .title2)
    total.adjustsFontForContentSizeCategory = true
    total.numberOfLines = 0
    total.setContentCompressionResistancePriority(.required, for: .vertical)
    total.accessibilityIdentifier = "measurement.total"
    total.accessibilityTraits = .updatesFrequently
    configure(undo, title: L("mikshat_measure_undo"), symbol: "arrow.uturn.backward")
    configure(save, title: L("mikshat_measure_save"), symbol: "bookmark")
    undo.accessibilityIdentifier = "measurement.undo"
    save.accessibilityIdentifier = "measurement.save"
    undo.addTarget(self, action: #selector(undoPoint), for: .touchUpInside)
    save.addTarget(self, action: #selector(presentSave), for: .touchUpInside)
    [undo, save].forEach(actions.addArrangedSubview)
    actions.axis = .vertical
    actions.spacing = 4
    [hint, total, disclaimer, actions].forEach(panel.addArrangedSubview)
    panelScroll.translatesAutoresizingMaskIntoConstraints = false
    panelScroll.backgroundColor = .secondarySystemBackground
    panelScroll.layer.cornerRadius = 18
    panelScroll.clipsToBounds = true
    panelScroll.addSubview(panel)
    view.addSubview(panelScroll)
    let naturalHeight = panelScroll.heightAnchor.constraint(equalTo: panel.heightAnchor)
    naturalHeight.priority = .defaultHigh
    let preferredWidth = panelScroll.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
    preferredWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      heading.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      heading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      heading.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
      heading.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      heading.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      panelScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
      panelScroll.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      panelScroll.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
      panelScroll.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      panelScroll.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      panelScroll.topAnchor.constraint(greaterThanOrEqualTo: heading.bottomAnchor, constant: 12),
      panelScroll.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.55),
      naturalHeight,
      preferredWidth,
      panel.topAnchor.constraint(equalTo: panelScroll.contentLayoutGuide.topAnchor),
      panel.bottomAnchor.constraint(equalTo: panelScroll.contentLayoutGuide.bottomAnchor),
      panel.leadingAnchor.constraint(equalTo: panelScroll.contentLayoutGuide.leadingAnchor),
      panel.trailingAnchor.constraint(equalTo: panelScroll.contentLayoutGuide.trailingAnchor),
      panel.widthAnchor.constraint(equalTo: panelScroll.frameLayoutGuide.widthAnchor),
    ])
    mapTap.delegate = self
    mapTap.cancelsTouchesInView = true
    mapView?.addGestureRecognizer(mapTap)
    updateMeasurement()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    FrameworkHelper.stopLocationFollow()
    let proxy = MikshatMeasurementDisplayTarget { [weak self] in self?.refreshGeometry() }
    let link = CADisplayLink(target: proxy, selector: #selector(MikshatMeasurementDisplayTarget.refresh))
    link.preferredFramesPerSecond = 30
    link.add(to: .main, forMode: .common)
    displayLink = link
    UIAccessibility.post(notification: .screenChanged, argument: panel)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    displayLink?.invalidate()
    displayLink = nil
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    actions.axis = view.bounds.width > 550 ? .horizontal : .vertical
    refreshGeometry(force: true)
  }

  deinit { displayLink?.invalidate() }

  private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = MikshatFont.preferredFont(forTextStyle: style)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    return label
  }

  private func configure(_ button: UIButton, title: String, symbol: String) {
    var configuration = UIButton.Configuration.tinted()
    configuration.title = title
    configuration.image = UIImage(systemName: symbol)
    configuration.imagePadding = 8
    configuration.baseForegroundColor = MikshatStyle.green
    configuration.titleLineBreakMode = .byWordWrapping
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = MikshatFont.preferredFont(forTextStyle: .body)
      return result
    }
    button.configuration = configuration
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
  }

  @objc private func addPoint(_ gesture: UITapGestureRecognizer) {
    guard let mapView, gesture.state == .ended else { return }
    let coordinate = MikshatMapToolsBridge.coordinate(at: gesture.location(in: mapView), contentScale: mapView.contentScaleFactor)
    if measurement.append(.init(latitude: coordinate.latitude, longitude: coordinate.longitude)) {
      UISelectionFeedbackGenerator().selectionChanged()
      updateMeasurement()
    }
  }

  @objc private func dragPoint(_ gesture: UIPanGestureRecognizer) {
    guard let mapView, let handle = gesture.view,
          gesture.state == .began || gesture.state == .changed || gesture.state == .ended else { return }
    let location = gesture.location(in: mapView)
    if gesture.state == .began {
      let center = mapView.convert(handle.center, from: view)
      dragOffset = CGPoint(x: center.x - location.x, y: center.y - location.y)
    }
    let coordinate = MikshatMapToolsBridge.coordinate(at: CGPoint(x: location.x + dragOffset.x, y: location.y + dragOffset.y),
                                                     contentScale: mapView.contentScaleFactor)
    if measurement.movePoint(at: handle.tag, to: .init(latitude: coordinate.latitude, longitude: coordinate.longitude)) {
      updateValues()
      refreshGeometry(force: true)
    }
  }

  @objc private func undoPoint() {
    measurement.undo()
    updateMeasurement()
  }

  private func updateValues() {
    total.text = L("mikshat_measure_total") + ": " + DistanceFormatter.distanceString(fromMeters: measurement.totalDistance)
    undo.isEnabled = !measurement.points.isEmpty
    save.isEnabled = measurement.canSave
  }

  private func updateMeasurement() {
    updateValues()
    handles.forEach { $0.removeFromSuperview() }
    segmentLabels.forEach { $0.removeFromSuperview() }
    handles = measurement.points.indices.map { index in
      let handle = UIButton(type: .custom)
      handle.frame.size = CGSize(width: 44, height: 44)
      handle.tag = index
      handle.setTitle(NumberFormatter.localizedString(from: NSNumber(value: index + 1), number: .none), for: .normal)
      handle.setTitleColor(.white, for: .normal)
      handle.titleLabel?.font = MikshatFont.preferredFont(forTextStyle: .headline)
      handle.backgroundColor = MikshatStyle.green
      handle.layer.cornerRadius = 22
      handle.layer.borderWidth = 3
      handle.layer.borderColor = UIColor.white.cgColor
      handle.accessibilityIdentifier = "measurement.point.\(index)"
      handle.accessibilityLabel = L("mikshat_measure_point") + " \(index + 1)"
      handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragPoint(_:))))
      view.insertSubview(handle, belowSubview: panelScroll)
      return handle
    }
    segmentLabels = measurement.segmentDistances.map { distance in
      let label = label(DistanceFormatter.distanceString(fromMeters: distance), style: .caption1)
      label.textAlignment = .center
      label.backgroundColor = .secondarySystemBackground
      label.layer.cornerRadius = 5
      label.clipsToBounds = true
      label.isUserInteractionEnabled = false
      view.insertSubview(label, belowSubview: panelScroll)
      return label
    }
    view.bringSubviewToFront(heading)
    view.bringSubviewToFront(panelScroll)
    refreshGeometry(force: true)
  }

  private func screenPoint(_ point: MikshatMeasurementPoint) -> CGPoint {
    guard let mapView else { return CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
    let projected = MikshatMapToolsBridge.screenPoint(for: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                                                    contentScale: mapView.contentScaleFactor)
    return view.convert(projected, from: mapView)
  }

  private func refreshGeometry(force: Bool = false) {
    guard isViewLoaded else { return }
    let projected = measurement.points.map(screenPoint)
    guard force || projected != previousScreenPoints else { return }
    previousScreenPoints = projected
    let path = UIBezierPath()
    for (index, point) in projected.enumerated() {
      handles[index].isHidden = !point.x.isFinite || !point.y.isFinite || !view.bounds.insetBy(dx: -44, dy: -44).contains(point)
      if !handles[index].isHidden { handles[index].center = point }
      guard index > 0 else { continue }
      let start = measurement.points[index - 1]
      let end = measurement.points[index]
      let distance = start.distance(to: end)
      let count = min(128, max(1, Int(ceil(distance / 10_000))))
      var previous: CGPoint?
      for step in 0...count {
        let sample = screenPoint(start.interpolated(to: end, fraction: Double(step) / Double(count)))
        guard sample.x.isFinite, sample.y.isFinite else { previous = nil; continue }
        if let previous {
          // Detect world-wrap jumps without dropping valid long segments when zoomed in.
          let midpoint = screenPoint(start.interpolated(to: end, fraction: (Double(step) - 0.5) / Double(count)))
          let chord = hypot(sample.x - previous.x, sample.y - previous.y)
          let error = hypot(midpoint.x - (sample.x + previous.x) / 2, midpoint.y - (sample.y + previous.y) / 2)
          if midpoint.x.isFinite, midpoint.y.isFinite, error <= max(1, chord * 0.4) {
            path.addLine(to: sample)
          } else { path.move(to: sample) }
        } else { path.move(to: sample) }
        previous = sample
      }
      let label = segmentLabels[index - 1]
      label.text = DistanceFormatter.distanceString(fromMeters: distance)
      label.sizeToFit()
      label.bounds.size.width += 12
      label.bounds.size.height += 6
      let center = screenPoint(start.interpolated(to: end, fraction: 0.5))
      label.isHidden = !center.x.isFinite || !center.y.isFinite || !view.bounds.contains(center)
      if !label.isHidden { label.center = center }
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    line.path = path.cgPath
    CATransaction.commit()
  }

  @objc private func presentSave() {
    guard measurement.canSave, presentedViewController == nil else { return }
    let sheet = MikshatMeasurementSaveController(distance: measurement.totalDistance)
    sheet.onSave = { [weak self, weak sheet] name in
      guard let self, self.measurement.canSave else { return false }
      let points = self.measurement.points.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
      guard MikshatMapToolsBridge.saveMeasuredTrack(points: points, name: name) != nil else {
        let error = UIAlertController(title: L("mikshat_measure_save_failed"), message: nil, preferredStyle: .alert)
        error.addAction(UIAlertAction(title: L("ok"), style: .default))
        sheet?.present(error, animated: true)
        return false
      }
      sheet?.dismiss(animated: true) {
        self.finish()
        Toast.show(withText: L("mikshat_measure_saved"))
      }
      return true
    }
    let navigation = UINavigationController(rootViewController: sheet)
    navigation.modalPresentationStyle = .pageSheet
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    present(navigation, animated: true)
  }

  @objc private func finish() {
    displayLink?.invalidate()
    displayLink = nil
    mapView?.removeGestureRecognizer(mapTap)
    willMove(toParent: nil)
    view.removeFromSuperview()
    removeFromParent()
    if Self.active === self { Self.active = nil }
  }
}

private final class MikshatMeasurementOverlayView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let result = super.hitTest(point, with: event)
    return result === self ? nil : result
  }

  // Map touches go through to the rendering view. Card touches must not bubble to MapViewController.
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

private final class MikshatMeasurementDisplayTarget: NSObject {
  private let action: () -> Void
  init(action: @escaping () -> Void) { self.action = action; super.init() }
  @objc func refresh() { action() }
}

private final class MikshatMeasurementSaveController: UIViewController, UITextFieldDelegate {
  var onSave: ((String) -> Bool)?
  private let distance: Double
  private let name = UITextField()
  private let save = UIButton(type: .system)

  init(distance: Double) {
    self.distance = distance
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    view.tintColor = MikshatStyle.green
    title = L("mikshat_measure_save_title")
    navigationItem.leftBarButtonItem = UIBarButtonItem(title: L("cancel"), style: .plain, target: self, action: #selector(cancel))
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.keyboardDismissMode = .interactive
    view.addSubview(scroll)
    let label = UILabel()
    label.text = L("name")
    label.font = MikshatFont.preferredFont(forTextStyle: .headline)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    name.borderStyle = .roundedRect
    name.font = MikshatFont.preferredFont(forTextStyle: .body)
    name.adjustsFontForContentSizeCategory = true
    name.text = L("mikshat_measure_default_name")
    name.accessibilityLabel = L("name")
    name.accessibilityIdentifier = "measurement.trackName"
    name.returnKeyType = .done
    name.delegate = self
    name.addTarget(self, action: #selector(validateName), for: .editingChanged)
    let summary = UILabel()
    summary.text = L("mikshat_measure_total") + ": " + DistanceFormatter.distanceString(fromMeters: distance)
    summary.font = MikshatFont.preferredFont(forTextStyle: .body)
    summary.adjustsFontForContentSizeCategory = true
    summary.numberOfLines = 0
    var config = UIButton.Configuration.filled()
    config.title = L("save")
    config.baseBackgroundColor = MikshatStyle.green
    config.cornerStyle = .medium
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = MikshatFont.preferredFont(forTextStyle: .headline)
      return result
    }
    save.configuration = config
    save.accessibilityIdentifier = "measurement.confirmSave"
    save.addTarget(self, action: #selector(saveTrack), for: .touchUpInside)
    save.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    name.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    let stack = UIStackView(arrangedSubviews: [label, name, summary, save])
    stack.axis = .vertical
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    validateName()
  }

  @objc private func validateName() { save.isEnabled = !(name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  @objc private func cancel() { dismiss(animated: true) }
  @objc private func saveTrack() {
    let value = (name.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, save.isEnabled else { return }
    save.isEnabled = false
    name.resignFirstResponder()
    if onSave?(value) != true { validateName() }
  }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool { saveTrack(); return true }
}
