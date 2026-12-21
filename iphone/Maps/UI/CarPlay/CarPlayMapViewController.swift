import UIKit

final class CarPlayMapViewController: MWMViewController {
  private(set) var mapView: EAGLView?
  @IBOutlet private var speedInfoView: CarPlaySpeedInfoView!
  private let tripInfoView = CarPlayTripInfoView()
  private var viewPortState: CPViewPortState = .default
  private var previousWidgetLayoutMargins: UIEdgeInsets?

  var mapWidgetLayoutMargins: UIEdgeInsets {
    var margins = view.layoutMargins
    if let top = bottomInformationTop {
      margins.bottom = max(margins.bottom, view.bounds.maxY - top + 8)
    }
    return margins
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // Replace the storyboard's former top/right placement using physical left/right anchors.
    NSLayoutConstraint.deactivate(view.constraints.filter {
      ($0.firstItem as? UIView) === speedInfoView || ($0.secondItem as? UIView) === speedInfoView
    })
    tripInfoView.isHidden = true
    tripInfoView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tripInfoView)
    NSLayoutConstraint.activate([
      speedInfoView.leftAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leftAnchor, constant: 14),
      speedInfoView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
      speedInfoView.rightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.rightAnchor, constant: -14),
      tripInfoView.leftAnchor.constraint(equalTo: speedInfoView.rightAnchor, constant: 12),
      tripInfoView.bottomAnchor.constraint(equalTo: speedInfoView.bottomAnchor),
      tripInfoView.rightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.rightAnchor, constant: -14),
    ])
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    let size = view.bounds.inset(by: view.safeAreaInsets).size
    speedInfoView.updateAvailableSize(size)
    tripInfoView.updateAvailableSize(size, maximumWidth: size.width - speedInfoView.intrinsicContentSize.width - 40)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if mapView?.drapeEngineCreated == false, !MapsAppDelegate.isTestsEnvironment() {
      mapView?.createDrapeEngine()
    }
    updateVisibleViewPortState(viewPortState)
    let margins = mapWidgetLayoutMargins
    if previousWidgetLayoutMargins != margins {
      previousWidgetLayoutMargins = margins
      MWMMapWidgetsHelper.updateLayoutForAvailableArea()
    }
  }

  func addMapView(_ mapView: EAGLView, mapButtonSafeAreaLayoutGuide: UILayoutGuide) {
    mapView.translatesAutoresizingMaskIntoConstraints = false
    removeMapView()

    self.mapView = mapView
    mapView.frame = view.bounds
    view.insertSubview(mapView, at: 0)
    NSLayoutConstraint.activate([
      mapView.topAnchor.constraint(equalTo: view.topAnchor),
      mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
  }

  func removeMapView() {
    hideTripInformation()
    if let mapView = mapView {
      mapView.removeFromSuperview()
      self.mapView = nil
    }
  }

  func hideSpeedControl() {
    if !speedInfoView.isHidden {
      speedInfoView.isHidden = true
      view.setNeedsLayout()
      view.layoutIfNeeded()
    }
  }

  func showSpeedControl() {
    if speedInfoView.isHidden {
      speedInfoView.isHidden = false
      view.setNeedsLayout()
      view.layoutIfNeeded()
    }
  }

  func updateCurrentSpeed(_ speedMps: Double, speedLimitMps: Double?) {
    speedInfoView.updateCurrentSpeed(speedMps, speedLimitMps: speedLimitMps)
  }

  func updateCameraInfo(isCameraOnRoute: Bool, speedLimitMps: Double?) {
    speedInfoView.updateCameraInfo(isCameraOnRoute: isCameraOnRoute, speedLimitMps: speedLimitMps)
  }

  /// Read-only direct-guidance data. CarPlay owns the interactive end button.
  func updateTripInformation(_ snapshot: CarPlayTripMetrics.Snapshot) {
    loadViewIfNeeded()
    tripInfoView.update(snapshot)
    let wasHidden = tripInfoView.isHidden
    tripInfoView.isHidden = false
    view.layoutIfNeeded()
    if wasHidden {
      MWMMapWidgetsHelper.updateLayoutForAvailableArea()
    }
  }

  func hideTripInformation() {
    guard isViewLoaded, !tripInfoView.isHidden else { return }
    tripInfoView.isHidden = true
    tripInfoView.update(.empty)
    view.layoutIfNeeded()
    MWMMapWidgetsHelper.updateLayoutForAvailableArea()
  }

  func updateVisibleViewPortState(_ state: CPViewPortState) {
    viewPortState = state
    switch viewPortState {
    case .default:
      updateVisibleViewPort(frame: view.bounds)
    case .preview, .navigation:
      updateVisibleViewPort(frame: view.bounds.inset(by: view.safeAreaInsets))
    }
  }

  private func updateVisibleViewPort(frame: CGRect) {
    guard CarPlayService.shared.isCarplayActivated, let mapView else { return }
    let visibleFrame: CGRect
    if let top = bottomInformationTop {
      visibleFrame = frame.intersection(CGRect(x: view.bounds.minX, y: view.bounds.minY,
                                               width: view.bounds.width, height: max(0, top - 8)))
    } else {
      visibleFrame = frame
    }
    guard !visibleFrame.isNull, !visibleFrame.isEmpty else { return }
    FrameworkHelper.setVisibleViewport(visibleFrame, scaleFactor: mapView.contentScaleFactor)
  }

  private var bottomInformationTop: CGFloat? {
    let overlays: [UIView?] = [speedInfoView, tripInfoView]
    return overlays.compactMap { item -> CGFloat? in
      guard let item, !item.isHidden else { return nil }
      return item.frame.minY
    }.min()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    // Triggers the map style updating when CarPlay's 'Appearance' setting is changed.
    ThemeManager.invalidate()
    if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle {
      CarPlayService.shared.updateMapButtonsAppearance()
    }
  }

  override func applyTheme() {
    super.applyTheme()
    speedInfoView.updateAppearance()
    tripInfoView.updateAppearance()
  }
}

/// The base map view can display information but must not contain touch controls.
final class CarPlayTripInfoView: UIView {
  private let arrivalTitleLabel = UILabel()
  private let arrivalValueLabel = UILabel()
  private let distanceTitleLabel = UILabel()
  private let distanceValueLabel = UILabel()
  private var isCompact = false
  private var availableWidth: CGFloat?

  override var intrinsicContentSize: CGSize {
    CGSize(width: min(isCompact ? 232 : 264, availableWidth ?? .greatestFiniteMagnitude), height: 56)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupLayout()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    setupLayout()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
      updateAppearance()
    }
  }

  func updateAvailableSize(_ size: CGSize, maximumWidth: CGFloat? = nil) {
    let compact = size.width < 480 || size.height < 320
    let width = maximumWidth.map { max(0, $0) }
    guard compact != isCompact || width != availableWidth else { return }
    isCompact = compact
    availableWidth = width
    let valueFont = MikshatFont.monospacedDigits(ofSize: (width ?? 264) < 180 ? 16 : 18, weight: .semibold)
    arrivalValueLabel.font = valueFont
    distanceValueLabel.font = valueFont
    invalidateIntrinsicContentSize()
  }

  func update(_ snapshot: CarPlayTripMetrics.Snapshot) {
    arrivalValueLabel.text = snapshot.arrivalDate.flatMap { date in
      date.timeIntervalSinceReferenceDate.isFinite
        ? DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short) : nil
    } ?? "—"
    distanceValueLabel.text = snapshot.distanceMeters.flatMap { distance in
      distance.isFinite && distance >= 0 ? DistanceFormatter.distanceString(fromMeters: distance) : nil
    } ?? "—"
    accessibilityValue = "\(arrivalTitleLabel.text ?? ""): \(arrivalValueLabel.text ?? "—"). " +
      "\(distanceTitleLabel.text ?? ""): \(distanceValueLabel.text ?? "—")"
  }

  func updateAppearance() {
    backgroundColor = .secondarySystemBackground
    layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    arrivalTitleLabel.textColor = .secondaryLabel
    distanceTitleLabel.textColor = .secondaryLabel
    arrivalValueLabel.textColor = .label
    distanceValueLabel.textColor = .label
  }

  private func setupLayout() {
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityIdentifier = "carplay.trip-information"
    layer.cornerRadius = 12
    layer.borderWidth = 1
    setContentCompressionResistancePriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .vertical)
    arrivalTitleLabel.text = L("mikshat_carplay_arrival_short")
    distanceTitleLabel.text = L("mikshat_carplay_distance_short")
    let fields = [field(title: arrivalTitleLabel, value: arrivalValueLabel, identifier: "arrival"),
                  field(title: distanceTitleLabel, value: distanceValueLabel, identifier: "distance")]
    let stack = UIStackView(arrangedSubviews: fields)
    stack.axis = .horizontal
    stack.distribution = .fillEqually
    // Keep localized arrival times within their existing minimum text scale
    // when the adjacent speed card leaves the smallest available HUD width.
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      // Center natural font heights inside the compact HUD instead of adding
      // fixed vertical padding that can make the 56-point card grow.
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
    ])
    update(.empty)
    updateAppearance()
  }

  private func field(title: UILabel, value: UILabel, identifier: String) -> UIStackView {
    title.font = MikshatFont.font(ofSize: 11, weight: .semibold)
    value.font = MikshatFont.monospacedDigits(ofSize: 18, weight: .semibold)
    for label in [title, value] {
      label.textAlignment = .center
      label.numberOfLines = 1
      label.adjustsFontSizeToFitWidth = true
      label.minimumScaleFactor = 0.85
      label.isAccessibilityElement = false
    }
    title.accessibilityIdentifier = "carplay.trip-\(identifier)-title"
    value.accessibilityIdentifier = "carplay.trip-\(identifier)-value"
    let stack = UIStackView(arrangedSubviews: [title, value])
    stack.axis = .vertical
    stack.spacing = 2
    stack.alignment = .fill
    return stack
  }
}
