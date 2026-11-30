import UIKit

final class CarPlayMapViewController: MWMViewController {
  private(set) var mapView: EAGLView?
  private var speedInfoTrailingConstraint: NSLayoutConstraint?
  @IBOutlet private var speedInfoView: CarPlaySpeedInfoView!
  private let tripInfoView = CarPlayTripInfoView()
  private var viewPortState: CPViewPortState = .default

  var mapWidgetLayoutMargins: UIEdgeInsets {
    var margins = view.layoutMargins
    if !tripInfoView.isHidden {
      margins.bottom = max(margins.bottom, view.bounds.maxY - tripInfoView.frame.minY + 8)
    }
    return margins
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    tripInfoView.isHidden = true
    tripInfoView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tripInfoView)
    NSLayoutConstraint.activate([
      tripInfoView.leftAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leftAnchor, constant: 14),
      tripInfoView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
      tripInfoView.rightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.rightAnchor, constant: -14),
    ])
    restoreSpeedInfoTrailingConstraint()
  }

  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    let size = view.bounds.inset(by: view.safeAreaInsets).size
    speedInfoView.updateAvailableSize(size)
    tripInfoView.updateAvailableSize(size)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if mapView?.drapeEngineCreated == false, !MapsAppDelegate.isTestsEnvironment() {
      mapView?.createDrapeEngine()
    }
    updateVisibleViewPortState(viewPortState)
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
    speedInfoTrailingConstraint?.isActive = false
    speedInfoTrailingConstraint = speedInfoView.trailingAnchor.constraint(equalTo: mapButtonSafeAreaLayoutGuide.trailingAnchor)
    speedInfoTrailingConstraint?.isActive = true
  }

  func removeMapView() {
    speedInfoTrailingConstraint?.isActive = false
    speedInfoTrailingConstraint = nil
    hideTripInformation()
    if let mapView = mapView {
      mapView.removeFromSuperview()
      self.mapView = nil
    }
    if isViewLoaded {
      restoreSpeedInfoTrailingConstraint()
    }
  }

  private func restoreSpeedInfoTrailingConstraint() {
    speedInfoTrailingConstraint?.isActive = false
    speedInfoTrailingConstraint = speedInfoView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                                                                         constant: -14)
    speedInfoTrailingConstraint?.isActive = true
  }

  func hideSpeedControl() {
    if !speedInfoView.isHidden {
      speedInfoView.isHidden = true
    }
  }

  func showSpeedControl() {
    if speedInfoView.isHidden {
      speedInfoView.isHidden = false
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
    if !tripInfoView.isHidden {
      visibleFrame = frame.intersection(CGRect(x: view.bounds.minX, y: view.bounds.minY,
                                               width: view.bounds.width, height: max(0, tripInfoView.frame.minY - 8)))
    } else {
      visibleFrame = frame
    }
    guard !visibleFrame.isNull, !visibleFrame.isEmpty else { return }
    FrameworkHelper.setVisibleViewport(visibleFrame, scaleFactor: mapView.contentScaleFactor)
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

  override var intrinsicContentSize: CGSize {
    CGSize(width: isCompact ? 232 : 264, height: 56)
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

  func updateAvailableSize(_ size: CGSize) {
    let compact = size.width < 480 || size.height < 320
    guard compact != isCompact else { return }
    isCompact = compact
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
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
    ])
    update(.empty)
    updateAppearance()
  }

  private func field(title: UILabel, value: UILabel, identifier: String) -> UIStackView {
    title.font = .systemFont(ofSize: 11, weight: .semibold)
    value.font = .monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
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
