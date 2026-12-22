import UIKit

final class CarPlaySpeedInfoView: UIView {
  private let currentSpeedView = UIView()
  private let currentSpeedLabel = UILabel()
  private let speedUnitLabel = UILabel()
  private let speedCamLimitContainer = UIView()
  private let speedCamImageView = UIImageView(image: .icCarplayCamera)
  private let speedCamLimitLabel = UILabel()

  private var currentSpeedMps: Double = .nan
  private var speedLimitMps: Double?
  private var speedCamLimitMps: Double?
  private var isCameraOnRoute = false
  private var isSpeedCamBlinking = false
  private var isCompact = false
  private var cameraDiameterConstraint: NSLayoutConstraint!
  private var cameraHeightConstraint: NSLayoutConstraint!
  private var cameraSpacingConstraint: NSLayoutConstraint!
  private var speedLabelHeightConstraint: NSLayoutConstraint!
  private var unitLabelHeightConstraint: NSLayoutConstraint!
  private var cardWidthConstraint: NSLayoutConstraint!
  private var cardHeightConstraint: NSLayoutConstraint!
  private var speedLabelWidthConstraint: NSLayoutConstraint!
  private var unitLabelWidthConstraint: NSLayoutConstraint!

  override var isHidden: Bool {
    didSet {
      updateBlinkingState()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupLayout()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
  }

  override func awakeFromNib() {
    super.awakeFromNib()
    setupLayout()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateBlinkingState()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
      updateAppearance()
    }
  }

  override var intrinsicContentSize: CGSize {
    let warningHeight: CGFloat = showsCameraOrLimit ? cameraDiameter + cameraSpacing : 0
    return CGSize(width: preferredCardWidth, height: cardHeight + warningHeight)
  }

  /// The dashboard has less space than the main map, independently of the screen's size class.
  func updateAvailableSize(_ size: CGSize) {
    let needsCompactLayout = size.width < 480 || size.height < 320
    guard needsCompactLayout != isCompact else { return }
    isCompact = needsCompactLayout
    updateLayoutMetrics()
    invalidateIntrinsicContentSize()
  }

  func updateCurrentSpeed(_ speedMps: Double, speedLimitMps: Double?) {
    currentSpeedMps = speedMps
    self.speedLimitMps = speedLimitMps
    updateAppearance()
  }

  func updateCameraInfo(isCameraOnRoute: Bool, speedLimitMps: Double?) {
    self.isCameraOnRoute = isCameraOnRoute
    speedCamLimitMps = speedLimitMps
    updateAppearance()
  }

  func updateAppearance() {
    let hasCurrentSpeed = currentSpeedMps.isFinite && currentSpeedMps >= 0
    let speedMeasure = Measure(asSpeed: hasCurrentSpeed ? currentSpeedMps : 0)
    currentSpeedLabel.text = hasCurrentSpeed ? speedMeasure.valueAsString : "—"
    speedUnitLabel.text = Settings.measurementUnits() == .metric ? L("mikshat_kmh") : speedMeasure.unit
    currentSpeedView.accessibilityValue = "\(currentSpeedLabel.text ?? "—") \(speedUnitLabel.text ?? "")"
    currentSpeedView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    currentSpeedView.backgroundColor = .secondarySystemBackground
    currentSpeedLabel.textColor = .label
    speedUnitLabel.textColor = .label
    speedCamLimitLabel.textColor = .speedLimitDarkGray

    if isCameraOnRoute {
      speedCamLimitContainer.layer.borderColor = UIColor.speedLimitRed.cgColor
      speedCamImageView.tintColor = .speedLimitRed

      // Prefer the camera-specific limit and fall back to the current road limit when it is unknown.
      if let cameraSpeedLimitMps = speedCamLimitMps ?? speedLimitMps {
        speedCamLimitLabel.text = Measure(asSpeed: cameraSpeedLimitMps).valueAsString
        currentSpeedLabel.textColor = .white
        speedUnitLabel.textColor = .white
        currentSpeedView.backgroundColor = !hasCurrentSpeed || cameraSpeedLimitMps >= currentSpeedMps ? .speedLimitGreen : .speedLimitRed
      }
    } else if let speedLimitMps {
      let speedLimitMeasure = Measure(asSpeed: speedLimitMps)
      // A zero road limit is the routing engine's representation of an unlimited road.
      speedCamLimitLabel.text = speedLimitMeasure.value == 0 ? "🚀" : speedLimitMeasure.valueAsString
      speedCamLimitContainer.layer.borderColor = UIColor.speedLimitRed.cgColor
      if hasCurrentSpeed && speedLimitMps > 0 && currentSpeedMps > speedLimitMps {
        currentSpeedLabel.textColor = .systemRed
      }
    } else {
      speedCamImageView.tintColor = .speedLimitLightGray
      speedCamLimitContainer.layer.borderColor = UIColor.speedLimitLightGray.cgColor
    }
    updateLayoutMetrics()
    invalidateIntrinsicContentSize()
    updateBlinkingState()
    if !isSpeedCamBlinking {
      updateStaticCameraVisibility()
    }
  }

  private func setupLayout() {
    backgroundColor = .clear
    isUserInteractionEnabled = false
    setContentCompressionResistancePriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .vertical)
    currentSpeedView.translatesAutoresizingMaskIntoConstraints = false
    currentSpeedView.layer.cornerRadius = 12
    currentSpeedView.layer.borderWidth = 1
    currentSpeedView.isAccessibilityElement = true
    currentSpeedView.accessibilityLabel = L("mikshat_speed")
    currentSpeedView.accessibilityIdentifier = "carplay.speed"
    addSubview(currentSpeedView)

    setupLabel(currentSpeedLabel, identifier: "carplay.current-speed")
    currentSpeedLabel.adjustsFontSizeToFitWidth = true
    currentSpeedLabel.minimumScaleFactor = 1
    currentSpeedView.addSubview(currentSpeedLabel)

    setupLabel(speedUnitLabel, identifier: "carplay.speed-unit")
    speedUnitLabel.adjustsFontSizeToFitWidth = true
    speedUnitLabel.minimumScaleFactor = 1
    currentSpeedView.addSubview(speedUnitLabel)

    speedCamLimitContainer.translatesAutoresizingMaskIntoConstraints = false
    speedCamLimitContainer.clipsToBounds = true
    speedCamLimitContainer.backgroundColor = .white
    speedCamLimitContainer.layer.borderWidth = 2
    addSubview(speedCamLimitContainer)

    speedCamImageView.translatesAutoresizingMaskIntoConstraints = false
    speedCamImageView.contentMode = .scaleAspectFit
    speedCamLimitContainer.addSubview(speedCamImageView)

    setupLabel(speedCamLimitLabel, identifier: "carplay.speed-limit")
    speedCamLimitLabel.adjustsFontSizeToFitWidth = true
    speedCamLimitLabel.minimumScaleFactor = 0.75
    speedCamLimitContainer.addSubview(speedCamLimitLabel)

    cameraDiameterConstraint = speedCamLimitContainer.widthAnchor.constraint(equalToConstant: 44)
    cameraHeightConstraint = speedCamLimitContainer.heightAnchor.constraint(equalToConstant: 0)
    cameraSpacingConstraint = currentSpeedView.topAnchor.constraint(equalTo: speedCamLimitContainer.bottomAnchor, constant: 6)
    speedLabelHeightConstraint = currentSpeedLabel.heightAnchor.constraint(equalToConstant: 52)
    unitLabelHeightConstraint = speedUnitLabel.heightAnchor.constraint(equalToConstant: 20)
    cardWidthConstraint = currentSpeedView.widthAnchor.constraint(equalToConstant: preferredCardWidth)
    cardHeightConstraint = currentSpeedView.heightAnchor.constraint(equalToConstant: cardHeight)
    speedLabelWidthConstraint = currentSpeedLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
    unitLabelWidthConstraint = speedUnitLabel.widthAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      speedCamLimitContainer.topAnchor.constraint(equalTo: topAnchor),
      speedCamLimitContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
      cameraDiameterConstraint,
      cameraHeightConstraint,
      cameraSpacingConstraint,
      currentSpeedView.leadingAnchor.constraint(equalTo: leadingAnchor),
      currentSpeedView.trailingAnchor.constraint(equalTo: trailingAnchor),
      currentSpeedView.bottomAnchor.constraint(equalTo: bottomAnchor),
      cardWidthConstraint,
      cardHeightConstraint,
      currentSpeedLabel.leadingAnchor.constraint(equalTo: currentSpeedView.leadingAnchor, constant: 10),
      currentSpeedLabel.trailingAnchor.constraint(equalTo: speedUnitLabel.leadingAnchor, constant: -8),
      currentSpeedLabel.centerYAnchor.constraint(equalTo: currentSpeedView.centerYAnchor),
      speedLabelWidthConstraint,
      speedLabelHeightConstraint,
      speedUnitLabel.trailingAnchor.constraint(equalTo: currentSpeedView.trailingAnchor, constant: -10),
      speedUnitLabel.centerYAnchor.constraint(equalTo: currentSpeedView.centerYAnchor),
      unitLabelWidthConstraint,
      unitLabelHeightConstraint,
      speedCamImageView.centerXAnchor.constraint(equalTo: speedCamLimitContainer.centerXAnchor),
      speedCamImageView.centerYAnchor.constraint(equalTo: speedCamLimitContainer.centerYAnchor),
      speedCamImageView.widthAnchor.constraint(equalTo: speedCamLimitContainer.widthAnchor, multiplier: 0.5),
      speedCamImageView.heightAnchor.constraint(equalTo: speedCamImageView.widthAnchor),
      speedCamLimitLabel.leadingAnchor.constraint(equalTo: speedCamLimitContainer.leadingAnchor, constant: 4),
      speedCamLimitLabel.trailingAnchor.constraint(equalTo: speedCamLimitContainer.trailingAnchor, constant: -4),
      speedCamLimitLabel.topAnchor.constraint(equalTo: speedCamLimitContainer.topAnchor),
      speedCamLimitLabel.bottomAnchor.constraint(equalTo: speedCamLimitContainer.bottomAnchor),
    ])
    updateLayoutMetrics()
    updateAppearance()
  }

  private func updateLayoutMetrics() {
    cameraDiameterConstraint.constant = cameraDiameter
    cameraHeightConstraint.constant = showsCameraOrLimit ? cameraDiameter : 0
    speedCamLimitContainer.isHidden = !showsCameraOrLimit
    speedCamLimitContainer.layer.cornerRadius = cameraDiameter / 2
    cameraSpacingConstraint.constant = showsCameraOrLimit ? cameraSpacing : 0
    speedLabelHeightConstraint.constant = isCompact ? 40 : 48
    unitLabelHeightConstraint.constant = isCompact ? 18 : 20
    currentSpeedLabel.font = MikshatFont.monospacedDigits(ofSize: isCompact ? 32 : 38, weight: .bold)
    speedUnitLabel.font = MikshatFont.font(ofSize: isCompact ? 12 : 14, weight: .semibold)
    speedCamLimitLabel.font = MikshatFont.monospacedDigits(ofSize: isCompact ? 15 : 17, weight: .bold)
    speedLabelWidthConstraint.constant = threeDigitWidth
    unitLabelWidthConstraint.constant = unitWidth
    cardWidthConstraint.constant = preferredCardWidth
    cardHeightConstraint.constant = cardHeight
  }

  private var cardHeight: CGFloat { isCompact ? 56 : 64 }
  private var cameraDiameter: CGFloat { isCompact ? 36 : 44 }
  private var cameraSpacing: CGFloat { isCompact ? 4 : 6 }
  private var showsCameraOrLimit: Bool { isCameraOnRoute || hasDisplayedSpeedLimit }

  private var threeDigitWidth: CGFloat {
    ["888", "٨٨٨", "۸۸۸"].map {
      ceil(($0 as NSString).size(withAttributes: [.font: currentSpeedLabel.font!]).width)
    }.max() ?? 0
  }

  private var unitWidth: CGFloat {
    ceil(((speedUnitLabel.text ?? Measure(asSpeed: 0).unit) as NSString)
      .size(withAttributes: [.font: speedUnitLabel.font!]).width)
  }

  private var preferredCardWidth: CGFloat {
    max(isCompact ? 132 : 152, threeDigitWidth + unitWidth + 28)
  }

  private func setupLabel(_ label: UILabel, identifier: String) {
    label.translatesAutoresizingMaskIntoConstraints = false
    label.backgroundColor = .clear
    label.textAlignment = .center
    label.numberOfLines = 1
    label.isAccessibilityElement = false
    label.accessibilityIdentifier = identifier
  }

  private var hasDisplayedSpeedLimit: Bool {
    (isCameraOnRoute ? speedCamLimitMps ?? speedLimitMps : speedLimitMps) != nil
  }

  private func updateStaticCameraVisibility() {
    speedCamLimitLabel.alpha = hasDisplayedSpeedLimit ? 1 : 0
    speedCamImageView.alpha = hasDisplayedSpeedLimit ? 0 : 1
  }

  private func updateBlinkingState() {
    let hasCameraSpeedLimit = (speedCamLimitMps ?? speedLimitMps) != nil
    setSpeedCameraBlinking(isCameraOnRoute && hasCameraSpeedLimit && !isHidden && window != nil)
  }

  private func setSpeedCameraBlinking(_ isBlinking: Bool) {
    guard isBlinking != isSpeedCamBlinking else { return }

    if isBlinking {
      speedCamLimitLabel.alpha = 0
      speedCamImageView.alpha = 1
      UIView.animate(withDuration: 0.5,
                     delay: 0,
                     options: [.repeat, .autoreverse, .curveEaseOut],
                     animations: { [weak self] in
                       self?.speedCamImageView.alpha = 0
                       self?.speedCamLimitLabel.alpha = 1
                     })
    } else {
      speedCamLimitLabel.layer.removeAllAnimations()
      speedCamImageView.layer.removeAllAnimations()
      updateStaticCameraVisibility()
    }

    isSpeedCamBlinking = isBlinking
  }
}
