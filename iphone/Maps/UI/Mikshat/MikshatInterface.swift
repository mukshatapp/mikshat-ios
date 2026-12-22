import UIKit
import CoreLocation

// Shared visual language for the phone UI; all distances are computed from live locations.
enum MikshatStyle {
  static let green = UIColor(red: 22 / 255, green: 78 / 255, blue: 63 / 255, alpha: 1)
  static let cream = UIColor(red: 251 / 255, green: 250 / 255, blue: 243 / 255, alpha: 1)
  static let gold = UIColor(red: 209 / 255, green: 181 / 255, blue: 105 / 255, alpha: 1)
  static let cyan = UIColor(red: 30 / 255, green: 194 / 255, blue: 208 / 255, alpha: 1)
  static let night = UIColor(red: 3 / 255, green: 24 / 255, blue: 34 / 255, alpha: 1)

  static func label(_ text: String = "", size: CGFloat = 18, color: UIColor = .label) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = UIFontMetrics.default.scaledFont(for: MikshatFont.font(ofSize: size))
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .center
    label.textColor = color
    return label
  }

  static func button(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.title = title
    config.image = MikshatSymbols.image(named: symbol)
    config.imagePlacement = .top
    config.imagePadding = 7
    config.baseForegroundColor = green
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 25, weight: .regular)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var result = incoming
      result.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      return result
    }
    button.configuration = config
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    button.accessibilityLabel = title
    return button
  }
}

final class MikshatKaabaView: UIView {
  override func draw(_ rect: CGRect) {
    let unit = min(rect.width, rect.height)
    let box = CGRect(x: (rect.width - unit * 0.65) / 2, y: unit * 0.12, width: unit * 0.65, height: unit * 0.75)
    UIColor.black.setFill()
    UIBezierPath(rect: box).fill()
    MikshatStyle.gold.setFill()
    UIBezierPath(rect: CGRect(x: box.minX, y: box.minY + unit * 0.12, width: box.width, height: unit * 0.09)).fill()
    MikshatStyle.gold.setFill()
    UIBezierPath(rect: CGRect(x: box.midX + unit * 0.08, y: box.maxY - unit * 0.29, width: unit * 0.13, height: unit * 0.29)).fill()
  }
}

@objc(MikshatHomeControls)
final class MikshatHomeControls: UIStackView, MWMLocationObserver {
  private let speed = MikshatStyle.label("0", size: 32, color: MikshatStyle.green)
  private let units = MikshatStyle.label(L("mikshat_kmh"), size: 17, color: MikshatStyle.green)
  private var widthConstraint: NSLayoutConstraint?
  private var topConstraint: NSLayoutConstraint?
  private var rightConstraint: NSLayoutConstraint?
  private var qiblaHeightConstraint: NSLayoutConstraint?
  private var compassHeightConstraint: NSLayoutConstraint?
  private var speedHeightConstraint: NSLayoutConstraint?
  private var speedMinimumHeightConstraint: NSLayoutConstraint?
  private var unitMinimumHeightConstraint: NSLayoutConstraint?
  private var horizontalControlConstraints: [NSLayoutConstraint] = []
  private var viewportObserver: UIView?
  private var layoutMode = 0
  private var nativeButtonSize: CGFloat = 52
  private var nativeHorizontal = false
  private var lastControlStyle: (mode: Int, landscape: Bool, buttonSize: CGFloat, category: UIContentSizeCategory)?
  private var timer: Timer?

  private static weak var installedControls: MikshatHomeControls?
  private static weak var mapControls: UIView?
  private static weak var navigationObstruction: UIView?
  private static var navigationObstructionFrame = CGRect.zero
  private static var obstructionViewport: (bounds: CGRect, safeInsets: UIEdgeInsets, frame: CGRect)?
  private static weak var navigationInformationCard: UIView?
  private static var informationCardFrame = CGRect.zero
  private static var mapControlConstraints: [NSLayoutConstraint] = []

  @objc static var mapControlButtonSize: CGFloat { installedControls?.nativeButtonSize ?? 52 }
  @objc static var mapControlsHorizontal: Bool { installedControls?.nativeHorizontal ?? false }

  // A centered card can move on rotation without changing its own bounds. Observe
  // the container so placement does not depend on UIKit laying out that card again.
  private final class ViewportObserver: UIView {
    private let onChange: () -> Void
    private var lastBounds = CGRect.null
    private var lastSafeArea = UIEdgeInsets.zero

    init(in parent: UIView, onChange: @escaping () -> Void) {
      self.onChange = onChange
      super.init(frame: .zero)
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      translatesAutoresizingMaskIntoConstraints = false
      parent.addSubview(self)
      NSLayoutConstraint.activate([
        leadingAnchor.constraint(equalTo: parent.leadingAnchor), trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        topAnchor.constraint(equalTo: parent.topAnchor), bottomAnchor.constraint(equalTo: parent.bottomAnchor),
      ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let parent = superview,
            lastBounds != parent.bounds || lastSafeArea != parent.safeAreaInsets else { return }
      lastBounds = parent.bounds
      lastSafeArea = parent.safeAreaInsets
      onChange()
    }
    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      setNeedsLayout()
    }
  }

  static func observeViewport(in parent: UIView, onChange: @escaping () -> Void) -> UIView {
    ViewportObserver(in: parent, onChange: onChange)
  }

  static func homeNavigationObstructions(in view: UIView) -> [UIView] {
    guard let bar = BottomTabBarViewController.controller?.viewIfLoaded,
          bar.isDescendant(of: view), !bar.bounds.isEmpty else { return [] }
    let identifiers: Set<String> = ["home.bottomBar.content", "home.settings", "home.saveShare",
                                    "home.search", "home.record", "home.bookmarks"]
    func controls(in root: UIView) -> [UIView] {
      let matching = root.accessibilityIdentifier.map { identifiers.contains($0) } == true ? [root] : []
      return matching + root.subviews.flatMap { controls(in: $0) }
    }
    // Use the actual button anchors: the search circle extends above its
    // container, and its diameter/offset change in the compact phone layout.
    return controls(in: bar)
  }

  @objc(updateNavigationObstruction:frame:)
  static func updateNavigationObstruction(_ view: UIView, frame: CGRect) {
    let source: UIView? = frame.isEmpty ? nil : view
    let container = installedControls?.superview
    let viewportBounds = container?.bounds ?? .zero
    let safeInsets = container?.safeAreaInsets ?? .zero
    let occupied = source.map { $0.convert(frame, to: container) } ?? .zero
    guard navigationObstruction !== source || navigationObstructionFrame != frame ||
            obstructionViewport?.bounds != viewportBounds || obstructionViewport?.safeInsets != safeInsets ||
            obstructionViewport?.frame != occupied else { return }
    navigationObstruction = source
    navigationObstructionFrame = frame
    obstructionViewport = (viewportBounds, safeInsets, occupied)
    installedControls?.setNeedsLayout()
  }

  static func updateNavigationInformationCard(_ view: UIView, visible: Bool) {
    if visible {
      guard navigationInformationCard !== view || informationCardFrame != view.frame else { return }
      navigationInformationCard = view
      informationCardFrame = view.frame
    } else {
      guard navigationInformationCard === view else { return }
      navigationInformationCard = nil
      informationCardFrame = .zero
    }
    installedControls?.setNeedsLayout()
  }

  static func landscapeRailWidth(in view: UIView) -> CGFloat {
    // Reserve room on both sides of a centered card so the right rail remains reachable.
    guard let controls = installedControls, let container = controls.superview,
          view === container || view.isDescendant(of: container) else { return 0 }
    let nativeWidth = controls.nativeHorizontal ? 3 * controls.nativeButtonSize + 16 : controls.nativeButtonSize
    let customWidth: CGFloat = controls.layoutMode >= 2 ? 180 : 76
    return 14 + (controls.layoutMode == 1 ? customWidth + 8 + nativeWidth : max(customWidth, nativeWidth))
  }

  @objc(attachMapControls:)
  static func attachMapControls(_ view: UIView) {
    mapControls = view
    bindMapControls()
  }

  private static func bindMapControls() {
    NSLayoutConstraint.deactivate(mapControlConstraints)
    mapControlConstraints = []
    guard let controls = installedControls, let buttons = mapControls else { return }
    // Native buttons and this stack live in different containers under the map.
    // Cross-container anchors update after layout without sampling stale frames.
    var ancestor = buttons.superview
    while let candidate = ancestor, !controls.isDescendant(of: candidate) { ancestor = candidate.superview }
    guard ancestor != nil else { return }
    buttons.translatesAutoresizingMaskIntoConstraints = false
    if controls.layoutMode == 1 {
      mapControlConstraints = [
        buttons.topAnchor.constraint(equalTo: controls.topAnchor),
        buttons.leadingAnchor.constraint(equalTo: controls.trailingAnchor, constant: 8),
      ]
    } else if controls.layoutMode == 0 {
      mapControlConstraints = [
        buttons.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
        buttons.centerXAnchor.constraint(equalTo: controls.centerXAnchor),
      ]
    } else {
      mapControlConstraints = [
        buttons.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 8),
        buttons.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
      ]
    }
    NSLayoutConstraint.activate(mapControlConstraints)
  }

  @objc(installInView:)
  static func install(in view: UIView) {
    MikshatSatelliteController.shared.install(in: view)
    MikshatOutdoorCoordinator.shared.install(in: view)
    MikshatWeatherStrip.install(in: view)
    if let existing = view.subviews.compactMap({ $0 as? MikshatHomeControls }).first {
      installedControls = existing
      bindMapControls()
      return
    }
    let controls = MikshatHomeControls()
    controls.accessibilityIdentifier = "map.rightControls"
    controls.semanticContentAttribute = .forceLeftToRight
    controls.axis = .vertical
    controls.spacing = 10
    controls.translatesAutoresizingMaskIntoConstraints = false
    let speedCard = UIStackView(arrangedSubviews: [controls.speed, controls.units])
    speedCard.accessibilityIdentifier = "map.speedCard"
    controls.speed.accessibilityIdentifier = "map.speedValue"
    controls.units.accessibilityIdentifier = "map.speedUnit"
    controls.speed.numberOfLines = 1
    controls.speed.adjustsFontSizeToFitWidth = true
    controls.speed.minimumScaleFactor = 0.6
    controls.units.numberOfLines = 1
    controls.units.adjustsFontSizeToFitWidth = true
    speedCard.axis = .vertical
    speedCard.alignment = .center
    speedCard.backgroundColor = .white
    speedCard.layer.cornerRadius = 20
    speedCard.isLayoutMarginsRelativeArrangement = true
    speedCard.layoutMargins = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
    controls.speed.widthAnchor.constraint(lessThanOrEqualTo: speedCard.layoutMarginsGuide.widthAnchor).isActive = true
    controls.units.widthAnchor.constraint(lessThanOrEqualTo: speedCard.layoutMarginsGuide.widthAnchor).isActive = true
    let qibla = UIButton(type: .custom)
    qibla.backgroundColor = .white
    qibla.layer.cornerRadius = 20
    qibla.accessibilityLabel = L("mikshat_qibla")
    qibla.accessibilityIdentifier = "map.qibla"
    qibla.addAction(UIAction { _ in
      guard let map = MapViewController.shared() else { return }
      let controller = MikshatCompassViewController(target: nil, name: L("mikshat_qibla"))
      controller.modalPresentationStyle = .fullScreen
      map.present(controller, animated: true)
    }, for: .touchUpInside)
    let kaaba = MikshatKaabaView()
    kaaba.backgroundColor = .clear
    kaaba.isUserInteractionEnabled = false
    kaaba.translatesAutoresizingMaskIntoConstraints = false
    qibla.addSubview(kaaba)
    controls.addArrangedSubview(speedCard)
    let compass = UIButton(type: .system)
    compass.backgroundColor = .white
    compass.layer.cornerRadius = 20
    compass.tintColor = MikshatStyle.green
    compass.setImage(MikshatSymbols.image(named: "safari"), for: .normal)
    compass.accessibilityLabel = L("mikshat_heading")
    compass.accessibilityIdentifier = "map.compass"
    compass.addAction(UIAction { _ in
      guard let map = MapViewController.shared() else { return }
      let controller = MikshatCompassViewController(target: nil, name: L("mikshat_heading"), general: true)
      controller.modalPresentationStyle = .overFullScreen
      map.present(controller, animated: true)
    }, for: .touchUpInside)
    controls.addArrangedSubview(compass)
    controls.addArrangedSubview(qibla)
    view.addSubview(controls)
    installedControls = controls
    controls.widthConstraint = controls.widthAnchor.constraint(equalToConstant: 88)
    controls.topConstraint = controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64)
    controls.rightConstraint = controls.rightAnchor.constraint(equalTo: view.safeAreaLayoutGuide.rightAnchor, constant: -14)
    controls.qiblaHeightConstraint = qibla.heightAnchor.constraint(equalToConstant: 64)
    controls.compassHeightConstraint = compass.heightAnchor.constraint(equalToConstant: 64)
    controls.speedHeightConstraint = speedCard.heightAnchor.constraint(equalToConstant: 76)
    controls.speedMinimumHeightConstraint = controls.speed.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    controls.unitMinimumHeightConstraint = controls.units.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    controls.horizontalControlConstraints = [
      speedCard.widthAnchor.constraint(equalToConstant: 76),
      compass.widthAnchor.constraint(equalToConstant: 44), qibla.widthAnchor.constraint(equalToConstant: 44),
    ]
    speedCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
    compass.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    qibla.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    NSLayoutConstraint.activate([
      controls.rightConstraint!, controls.topConstraint!, controls.widthConstraint!, controls.qiblaHeightConstraint!, controls.compassHeightConstraint!, controls.speedHeightConstraint!,
      controls.speedMinimumHeightConstraint!, controls.unitMinimumHeightConstraint!,
      kaaba.centerXAnchor.constraint(equalTo: qibla.centerXAnchor), kaaba.centerYAnchor.constraint(equalTo: qibla.centerYAnchor),
      kaaba.widthAnchor.constraint(equalToConstant: 36), kaaba.heightAnchor.constraint(equalTo: kaaba.widthAnchor),
    ])
    controls.viewportObserver = observeViewport(in: view) { [weak controls] in controls?.setNeedsLayout() }
    bindMapControls()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let parent = superview else { return }
    let landscape = parent.bounds.width > parent.bounds.height
    let safe = parent.bounds.inset(by: parent.safeAreaInsets)
    let obstruction = Self.navigationObstruction.map { $0.convert(Self.navigationObstructionFrame, to: parent) } ?? .zero
    MikshatWeatherStrip.updateLayout(in: parent, avoiding: obstruction)
    let top = obstruction.isEmpty ? safe.minY + (landscape ? 4 : 64) : max(safe.minY + 4, obstruction.maxY + 12)
    let cardTop = Self.navigationInformationCard.flatMap { card -> CGFloat? in
      guard !landscape, card.isDescendant(of: parent) else { return nil }
      return card.convert(card.bounds, to: parent).minY - 8
    }
    let cardSpace = min(safe.maxY, cardTop ?? safe.maxY) - top - 8
    // An expanded card already dims the map; keep its covered tools below the maneuver until it collapses.
    let availableHeight = max(0, cardSpace >= 96 ? cardSpace : safe.maxY - top - 8)
    let buttonSize: CGFloat = landscape || availableHeight < 420 ? 44 : 52
    var speedHeight: CGFloat = landscape ? 64 : 76
    let customButtonHeight: CGFloat = landscape || availableHeight < 420 ? 44 : 64
    let customHeight = speedHeight + 2 * customButtonHeight + 16
    let nativeHeight = 3 * buttonSize + 16
    let mode: Int
    if customHeight + 12 + nativeHeight <= availableHeight { mode = 0 }
    else if max(customHeight, nativeHeight) <= availableHeight { mode = 1 }
    else if speedHeight + 8 + buttonSize <= availableHeight { mode = 2 }
    else {
      mode = 3
      speedHeight = 44
    }
    let topInset = top - safe.minY
    if topConstraint?.constant != topInset { topConstraint?.constant = topInset }
    MikshatSatelliteController.shared.updateLayout(in: parent)
    let category = traitCollection.preferredContentSizeCategory
    if let previous = lastControlStyle, previous.mode == mode, previous.landscape == landscape,
       previous.buttonSize == buttonSize, previous.category == category { return }
    lastControlStyle = (mode, landscape, buttonSize, category)
    let previousMode = layoutMode
    layoutMode = mode
    nativeButtonSize = buttonSize
    nativeHorizontal = mode >= 2
    axis = mode >= 2 ? .horizontal : .vertical
    if mode >= 2 { NSLayoutConstraint.activate(horizontalControlConstraints) }
    else { NSLayoutConstraint.deactivate(horizontalControlConstraints) }
    alignment = mode >= 2 ? .center : .fill
    spacing = 8
    distribution = .fill
    widthConstraint?.constant = mode >= 2 ? 76 + 2 * 44 + 16 : (landscape ? 76 : 88)
    let nativeWidth = nativeHorizontal ? 3 * buttonSize + 16 : buttonSize
    rightConstraint?.constant = -14 - (mode == 1 ? nativeWidth + 8 : 0)
    qiblaHeightConstraint?.constant = customButtonHeight
    compassHeightConstraint?.constant = customButtonHeight
    speedHeightConstraint?.constant = speedHeight
    units.isHidden = false
    speed.adjustsFontForContentSizeCategory = false
    units.adjustsFontForContentSizeCategory = false
    speed.font = mode == 3 ? MikshatFont.font(ofSize: 18) : UIFontMetrics.default.scaledFont(for: MikshatFont.font(ofSize: landscape ? 28 : 32), maximumPointSize: 32, compatibleWith: traitCollection)
    units.font = mode == 3 ? MikshatFont.font(ofSize: 10) : UIFontMetrics.default.scaledFont(for: MikshatFont.font(ofSize: landscape ? 14 : 17), maximumPointSize: 17, compatibleWith: traitCollection)
    // Reserve the speed's permitted minimum line box and the full unit line before
    // distributing the fixed card height. Compact cards use the remaining padding.
    let minimumSpeedHeight = ceil(speed.font.withSize(speed.font.pointSize * speed.minimumScaleFactor).lineHeight)
    let minimumUnitHeight = ceil(units.font.lineHeight)
    speedMinimumHeightConstraint?.constant = minimumSpeedHeight
    unitMinimumHeightConstraint?.constant = minimumUnitHeight
    let verticalInset = min(6, max(0, (speedHeight - minimumSpeedHeight - minimumUnitHeight) / 2))
    (speed.superview as? UIStackView)?.layoutMargins = UIEdgeInsets(top: verticalInset, left: 6, bottom: verticalInset, right: 6)
    if previousMode != mode { Self.bindMapControls() }
    Self.navigationInformationCard?.setNeedsLayout()
    Self.mapControls?.setNeedsLayout()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    setNeedsLayout()
    timer?.invalidate()
    if window != nil {
      LocationManager.add(observer: self)
      timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
      refresh()
    } else { LocationManager.remove(observer: self) }
  }
  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory { setNeedsLayout() }
  }
  func onLocationUpdate(_ location: CLLocation) { refresh() }
  private func refresh() {
    guard let fix = LocationManager.lastLocation(), fix.horizontalAccuracy >= 0,
          abs(fix.timestamp.timeIntervalSinceNow) < 15, fix.speed.isFinite, fix.speed >= 0,
          fix.speed * 3.6 < Double(Int.max) else { speed.text = "—"; return }
    speed.text = String(Int((fix.speed * 3.6).rounded()))
  }
}

final class MikshatCompassDial: UIView {
  var heading: Double = 0 { didSet { setNeedsDisplay() } }
  var bearing: Double? { didSet { setNeedsDisplay() } }
  var qibla = false
  var general = false
  var ink: UIColor { qibla ? MikshatStyle.gold : MikshatStyle.green }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    let center = CGPoint(x: rect.midX, y: rect.midY)
    let radius = min(rect.width, rect.height) / 2 - 12
    context.saveGState()
    context.translateBy(x: center.x, y: center.y)
    ink.setStroke()
    let circle = UIBezierPath(arcCenter: .zero, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
    circle.lineWidth = 2
    circle.stroke()
    for degree in stride(from: 0, to: 360, by: 5) {
      let angle = CGFloat((Double(degree) - heading - 90) * .pi / 180)
      let major = degree % 30 == 0
      let inner = radius - (major ? 15 : 7)
      let tick = UIBezierPath()
      tick.move(to: CGPoint(x: cos(angle) * inner, y: sin(angle) * inner))
      tick.addLine(to: CGPoint(x: cos(angle) * (radius - 4), y: sin(angle) * (radius - 4)))
      tick.lineWidth = major ? 2 : 1
      tick.stroke()
      if major {
        let direction = [0: "mikshat_north", 90: "mikshat_east", 180: "mikshat_south", 270: "mikshat_west"][degree]
        let text = qibla ? direction.map { L($0) } : String(degree) + (direction.map { "\n" + L($0) } ?? "")
        if let text {
          let paragraph = NSMutableParagraphStyle()
          paragraph.alignment = .center
          let position = CGPoint(x: cos(angle) * (radius - 38), y: sin(angle) * (radius - 38))
          (text as NSString).draw(in: CGRect(x: position.x - 30, y: position.y - 20, width: 60, height: 45),
                                 withAttributes: [.font: MikshatFont.font(ofSize: 13), .foregroundColor: ink, .paragraphStyle: paragraph])
        }
      }
    }
    if !qibla {
      let marker = UIBezierPath()
      marker.move(to: CGPoint(x: -7, y: -radius - 4))
      marker.addLine(to: CGPoint(x: 7, y: -radius - 4))
      marker.addLine(to: CGPoint(x: 0, y: -radius + 14))
      marker.close()
      ink.setFill()
      marker.fill()
    }
    if let bearing {
      context.rotate(by: general ? 0 : CGFloat(MikshatNavigationMath.relativeBearing(bearing: bearing, heading: heading) * .pi / 180))
      let arrow = UIBezierPath()
      if general {
        arrow.move(to: CGPoint(x: 0, y: -radius * 0.55))
        arrow.addLine(to: CGPoint(x: radius * 0.32, y: radius * 0.25))
        arrow.addLine(to: CGPoint(x: 0, y: radius * 0.08))
        arrow.addLine(to: CGPoint(x: -radius * 0.32, y: radius * 0.25))
      } else {
      arrow.move(to: CGPoint(x: 0, y: -radius * 0.75))
      arrow.addLine(to: CGPoint(x: -radius * 0.25, y: -radius * 0.33))
      arrow.addLine(to: CGPoint(x: -radius * 0.075, y: -radius * 0.33))
      arrow.addLine(to: CGPoint(x: -radius * 0.075, y: radius * 0.55))
      arrow.addLine(to: CGPoint(x: radius * 0.075, y: radius * 0.55))
      arrow.addLine(to: CGPoint(x: radius * 0.075, y: -radius * 0.33))
      arrow.addLine(to: CGPoint(x: radius * 0.25, y: -radius * 0.33))
      }
      arrow.close()
      ink.setFill()
      arrow.fill()
    }
    context.restoreGState()
  }
}

final class MikshatCompassViewController: UIViewController, MWMLocationObserver {
  private let target: CLLocationCoordinate2D?
  private let destinationName: String
  private let general: Bool
  private let previewOnly: Bool
  private let onClose: (() -> Void)?
  private var isQibla: Bool { target == nil && !general }
  private let coordinates = MikshatStyle.label("—", size: 24, color: MikshatStyle.green)
  private weak var copyButton: UIButton?
  private weak var saveButton: UIButton?
  private let dial = MikshatCompassDial()
  private let status = MikshatStyle.label(size: 17, color: .white)
  private let speedValue = MikshatStyle.label("—", size: 30, color: MikshatStyle.cyan)
  private let distanceValue = MikshatStyle.label("—", size: 30, color: MikshatStyle.cyan)
  private let durationValue = MikshatStyle.label(L("mikshat_waiting"), size: 22, color: MikshatStyle.cyan)
  private let arrivalValue = MikshatStyle.label("—", size: 25, color: MikshatStyle.cyan)
  private var timer: Timer?
  private var estimate = MikshatTravelEstimate()
  private var lastCompassRefresh: TimeInterval = 0
  private var usesHeadingSensor = false
  private let scroll = UIScrollView()
  private let content = UIStackView()
  private let body = UIStackView()
  private let details = UIStackView()
  private let dialContainer = UIView()
  private var header: UIStackView!
  private var titleLabel: UILabel!
  private var destinationCoordinates: UILabel?
  private var cardTitles: [UILabel] = []
  private var cards: [UIStackView] = []
  private var metricRows: [UIStackView] = []
  private var coordinateActions: UIStackView?
  private var coordinateMinimumHeight: NSLayoutConstraint?
  private var qiblaHint: UILabel?
  private var prayerTimes: MikshatPrayerTimesView?
  private var viewportHeight: NSLayoutConstraint!
  private var minimumContentHeight: NSLayoutConstraint!
  private var minimumDialHeight: NSLayoutConstraint!
  private var wideDetailsWidth: NSLayoutConstraint!
  private var wideDialHeight: NSLayoutConstraint!
  private var lastLayout: (wide: Bool, compact: Bool, scrolling: Bool, category: UIContentSizeCategory)?
  private var renderedLocation: CLLocation?
  private var preferredCoordinateFont = MikshatFont.font(ofSize: 20)

  init(target: CLLocationCoordinate2D?, name: String, general: Bool = false, previewOnly: Bool = false,
       onClose: (() -> Void)? = nil) {
    self.general = general
    self.previewOnly = previewOnly
    self.target = target
    self.onClose = onClose
    destinationName = name
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    let qibla = isQibla
    view.backgroundColor = qibla ? UIColor(red: 0.02, green: 0.16, blue: 0.13, alpha: 1) : .white
    view.overrideUserInterfaceStyle = .light
    view.isOpaque = false
    NotificationCenter.default.addObserver(self, selector: #selector(updateTransparency), name: MikshatCompassAppearance.changed, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: MikshatHeadingSensor.changed, object: nil)
    updateTransparency()
    if !qibla {
      [status, speedValue, distanceValue, durationValue, arrivalValue].forEach { $0.textColor = MikshatStyle.green }
    }
    let close = MikshatStyle.button("", symbol: "xmark") { [weak self] in self?.closeCompass() }
    close.configuration?.baseForegroundColor = qibla ? MikshatStyle.gold : MikshatStyle.green
    close.accessibilityLabel = L("close")
    close.accessibilityIdentifier = "mikshat.compass.close"
    close.heightAnchor.constraint(equalToConstant: 44).isActive = true
    close.widthAnchor.constraint(equalToConstant: 44).isActive = true
    titleLabel = MikshatStyle.label(qibla ? L("mikshat_qibla_title") : destinationName, size: 25, color: qibla ? MikshatStyle.gold : MikshatStyle.green)
    titleLabel.accessibilityIdentifier = "mikshat.compass.title"
    titleLabel.numberOfLines = 2
    titleLabel.adjustsFontSizeToFitWidth = true
    titleLabel.minimumScaleFactor = 0.75
    let titleBlock = UIStackView(arrangedSubviews: [titleLabel!])
    titleBlock.axis = .vertical
    titleBlock.spacing = 3
    if let target {
      let value = String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), target.latitude, target.longitude)
      let subtitle = MikshatStyle.label(value, size: 17, color: MikshatStyle.green)
      subtitle.semanticContentAttribute = .forceLeftToRight
      subtitle.numberOfLines = 1
      subtitle.adjustsFontSizeToFitWidth = true
      subtitle.minimumScaleFactor = 0.7
      destinationCoordinates = subtitle
      titleBlock.addArrangedSubview(subtitle)
    }
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    header = UIStackView(arrangedSubviews: [close, titleBlock, balance])
    header.alignment = .center
    header.spacing = 6
    header.semanticContentAttribute = .forceLeftToRight
    header.setContentHuggingPriority(.required, for: .vertical)
    header.setContentCompressionResistancePriority(.required, for: .vertical)
    if !qibla {
      header.backgroundColor = UIColor.white.withAlphaComponent(0.92)
      header.layer.cornerRadius = 18
      header.layer.borderWidth = 1
      header.layer.borderColor = MikshatStyle.green.cgColor
      header.isLayoutMarginsRelativeArrangement = true
      header.layoutMargins = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    }
    scroll.accessibilityIdentifier = "mikshat.compass.scroll"
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = false
    scroll.showsVerticalScrollIndicator = false
    scroll.contentInsetAdjustmentBehavior = .never
    view.addSubview(scroll)
    content.accessibilityIdentifier = "mikshat.compass.content"
    content.axis = .vertical
    content.spacing = 10
    content.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(content)
    content.addArrangedSubview(header)
    content.addArrangedSubview(body)
    body.axis = .vertical
    body.spacing = 10
    body.addArrangedSubview(dialContainer)
    body.addArrangedSubview(details)
    details.axis = .vertical
    details.spacing = 8
    details.setContentHuggingPriority(.required, for: .vertical)
    details.setContentCompressionResistancePriority(.required, for: .vertical)
    dialContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
    dial.backgroundColor = .clear
    dial.qibla = qibla
    dial.general = general
    dial.translatesAutoresizingMaskIntoConstraints = false
    dialContainer.addSubview(dial)
    let preferredDialWidth = dial.widthAnchor.constraint(equalTo: dialContainer.widthAnchor)
    preferredDialWidth.priority = .defaultHigh
    let preferredDialHeight = dial.heightAnchor.constraint(equalTo: dialContainer.heightAnchor)
    preferredDialHeight.priority = UILayoutPriority(749)
    NSLayoutConstraint.activate([
      dial.centerXAnchor.constraint(equalTo: dialContainer.centerXAnchor),
      dial.centerYAnchor.constraint(equalTo: dialContainer.centerYAnchor),
      dial.widthAnchor.constraint(equalTo: dial.heightAnchor),
      dial.widthAnchor.constraint(lessThanOrEqualTo: dialContainer.widthAnchor),
      dial.heightAnchor.constraint(lessThanOrEqualTo: dialContainer.heightAnchor),
      dial.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
      preferredDialWidth, preferredDialHeight,
    ])
    dial.isAccessibilityElement = true
    dial.accessibilityLabel = L(qibla ? "mikshat_qibla" : "mikshat_heading")
    dial.accessibilityIdentifier = "mikshat.compass.dial"
    status.accessibilityIdentifier = "mikshat.compass.status"
    status.setContentCompressionResistancePriority(UILayoutPriority(751), for: .vertical)
    speedValue.accessibilityIdentifier = "mikshat.compass.speed"
    speedValue.numberOfLines = 1
    speedValue.adjustsFontSizeToFitWidth = true
    speedValue.minimumScaleFactor = 0.7
    distanceValue.accessibilityIdentifier = "mikshat.compass.distance"
    durationValue.accessibilityIdentifier = "mikshat.compass.duration"
    arrivalValue.accessibilityIdentifier = "mikshat.compass.arrival"
    if qibla {
      let kaaba = MikshatKaabaView()
      kaaba.backgroundColor = .clear
      kaaba.translatesAutoresizingMaskIntoConstraints = false
      dial.addSubview(kaaba)
      NSLayoutConstraint.activate([kaaba.centerXAnchor.constraint(equalTo: dial.centerXAnchor), kaaba.centerYAnchor.constraint(equalTo: dial.centerYAnchor), kaaba.widthAnchor.constraint(equalToConstant: 40), kaaba.heightAnchor.constraint(equalToConstant: 44)])
      details.addArrangedSubview(status)
      let prayers = MikshatPrayerTimesView()
      prayers.presentMethodPicker = { [weak self] picker in self?.present(picker, animated: true) }
      prayerTimes = prayers
      details.addArrangedSubview(prayers)
      let hint = MikshatStyle.label(L("mikshat_qibla_hint"), size: 18, color: .white)
      qiblaHint = hint
      details.addArrangedSubview(hint)
      let settings = MikshatStyle.button(L("mikshat_location_settings"), symbol: "location") {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
      }
      settings.configuration?.baseForegroundColor = MikshatStyle.gold
      settings.accessibilityIdentifier = "mikshat.compass.settings"
      details.addArrangedSubview(settings)
    } else {
      func card(_ key: String, _ value: UILabel) -> UIView {
        let label = MikshatStyle.label(L(key), size: 14, color: MikshatStyle.green)
        cardTitles.append(label)
        let box = UIStackView(arrangedSubviews: [label, value])
        box.axis = .vertical
        box.spacing = 3
        styleCard(box)
        return box
      }
      if !general {
      for pair in [[card("mikshat_speed", speedValue), card("mikshat_remaining_distance", distanceValue)],
                   [card("mikshat_remaining_time", durationValue), card("mikshat_arrival", arrivalValue)]] {
        let row = UIStackView(arrangedSubviews: pair)
        row.spacing = 8
        row.distribution = .fillEqually
        metricRows.append(row)
        details.addArrangedSubview(row)
      }
      }
      else { details.addArrangedSubview(card("mikshat_speed", speedValue)) }
      coordinates.semanticContentAttribute = .forceLeftToRight
      coordinates.accessibilityIdentifier = "mikshat.compass.coordinates"
      coordinates.numberOfLines = 2
      coordinates.adjustsFontForContentSizeCategory = false
      coordinates.lineBreakMode = .byClipping
      coordinates.textAlignment = .left
      let minimumHeight = coordinates.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
      minimumHeight.priority = UILayoutPriority(751)
      minimumHeight.isActive = true
      coordinateMinimumHeight = minimumHeight
      let locationTitle = MikshatStyle.label(L("mikshat_current_location"), size: 14, color: MikshatStyle.green)
      cardTitles.append(locationTitle)
      let locationHeading = UIStackView(arrangedSubviews: [locationTitle])
      locationHeading.alignment = .center
      locationHeading.spacing = 8
      let locationCard = UIStackView(arrangedSubviews: [locationHeading])
      locationCard.axis = .vertical
      locationCard.spacing = 6
      styleCard(locationCard)
      let copy = compactAction(L("mikshat_copy"), filled: true) { [weak self] in
        guard let self, let fix = self.positionForActions else { return }
        UIPasteboard.general.string = MikshatNavigationMath.coordinatePairs(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)[1]
        Toast.show(withText: L("copied_to_clipboard"))
      }
      copy.accessibilityIdentifier = "mikshat.compass.copy"
      copyButton = copy
      let coordinateRow = UIStackView(arrangedSubviews: [coordinates, copy])
      coordinateRow.semanticContentAttribute = .forceLeftToRight
      coordinateRow.alignment = .center
      coordinateRow.spacing = 10
      coordinateActions = coordinateRow
      locationCard.addArrangedSubview(coordinateRow)
      if general {
        let save = compactAction(L("save"), filled: false) { [weak self] in
          guard let self, let fix = self.positionForActions else { return }
          MikshatLocationActions.save(fix.coordinate, from: self)
        }
        save.accessibilityIdentifier = "mikshat.compass.save"
        saveButton = save
        locationHeading.addArrangedSubview(save)
      }
      details.addArrangedSubview(locationCard)
      details.addArrangedSubview(status)
    }
    let preferredWidth = content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -28)
    preferredWidth.priority = UILayoutPriority(999)
    viewportHeight = content.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -24)
    minimumContentHeight = content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -24)
    minimumDialHeight = dialContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 220)
    wideDetailsWidth = details.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.48)
    wideDialHeight = dialContainer.heightAnchor.constraint(equalTo: body.heightAnchor)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor), scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12), content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
      content.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
      content.widthAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -28),
      content.widthAnchor.constraint(lessThanOrEqualToConstant: 1080), preferredWidth, viewportHeight,
      scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
    ])
    updateResponsiveLayout()
  }

  private func styleCard(_ card: UIStackView) {
    card.backgroundColor = UIColor.white.withAlphaComponent(0.92)
    card.layer.cornerRadius = 16
    card.layer.borderWidth = 1
    card.layer.borderColor = MikshatStyle.green.cgColor
    card.isLayoutMarginsRelativeArrangement = true
    card.layoutMargins = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
    cards.append(card)
  }

  private func compactAction(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
    let button = UIButton(type: .system)
    var configuration = filled ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
    configuration.title = title
    configuration.baseForegroundColor = filled ? .white : MikshatStyle.green
    configuration.baseBackgroundColor = filled ? MikshatStyle.green : .clear
    configuration.cornerStyle = .medium
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var result = incoming
      result.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      return result
    }
    button.configuration = configuration
    if !filled {
      button.layer.cornerRadius = 8
      button.layer.borderWidth = 1
      button.layer.borderColor = MikshatStyle.green.cgColor
    }
    button.accessibilityLabel = title
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    return button
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updateResponsiveLayout()
    fitCoordinateText()
  }

  private func fitCoordinateText() {
    guard !isQibla, coordinates.bounds.width > 1, let text = coordinates.text, !text.isEmpty else { return }
    let lines = text.components(separatedBy: "\n")
    func width(_ font: UIFont) -> CGFloat {
      lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    }
    let longestLine = width(preferredCoordinateFont)
    guard longestLine > 0 else { return }
    // Coordinates have two deliberate LTR lines. Fit both together rather than
    // allowing a multiline label to wrap or truncate one of the components.
    let availableWidth = coordinates.bounds.width - 1
    let scale = min(1, availableWidth / longestLine)
    var font = preferredCoordinateFont.withSize(preferredCoordinateFont.pointSize * scale)
    // Recheck the chosen size because the system font's optical metrics can
    // change as its point size changes.
    for _ in 0..<3 {
      let measuredWidth = width(font)
      guard measuredWidth > availableWidth else { break }
      font = font.withSize(font.pointSize * availableWidth / measuredWidth * 0.99)
    }
    if abs(coordinates.font.pointSize - font.pointSize) > 0.01 { coordinates.font = font }
    // The coordinate pair has explicit lines; reserve their full fitted font boxes
    // before the flexible dial receives the remaining viewport height.
    let height = ceil(coordinates.font.lineHeight * CGFloat(max(1, lines.count)))
    if let minimumHeight = coordinateMinimumHeight, abs(minimumHeight.constant - height) > 0.01 {
      minimumHeight.constant = height
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    view.setNeedsLayout()
  }

  private func updateResponsiveLayout() {
    let size = view.safeAreaLayoutGuide.layoutFrame.size
    guard size.width > 0, size.height > 0 else { return }
    let category = traitCollection.preferredContentSizeCategory
    // Large accessibility text keeps every reading and action reachable. Normal
    // phone/iPad layouts use the viewport itself as the height budget.
    // The Qibla timetable may expand; keep it reachable without shrinking or
    // changing the destination and general-compass layouts.
    let scrolling = category.isAccessibilityCategory || isQibla
    let wide = !category.isAccessibilityCategory && size.width >= 500 && size.width > size.height
    let compact = !category.isAccessibilityCategory && (size.height < 650 || (wide && size.height < 700))
    if let previous = lastLayout, previous.wide == wide, previous.compact == compact,
       previous.scrolling == scrolling, previous.category == category { return }
    lastLayout = (wide, compact, scrolling, category)
    wideDetailsWidth.isActive = false
    wideDialHeight.isActive = false
    body.axis = wide ? .horizontal : .vertical
    body.alignment = wide ? .center : .fill
    body.spacing = compact ? 8 : 12
    wideDetailsWidth.isActive = wide
    wideDialHeight.isActive = wide
    viewportHeight.isActive = !scrolling
    minimumContentHeight.isActive = scrolling
    minimumDialHeight.isActive = scrolling
    scroll.isScrollEnabled = scrolling
    scroll.showsVerticalScrollIndicator = scrolling
    if !scrolling { scroll.setContentOffset(.zero, animated: false) }
    // Keep copy adjacent to the complete pair at every text size. A vertical
    // fill stack would inherit the button's required intrinsic width and make
    // the coordinates only as wide as its title, even on a tablet.
    coordinateActions?.axis = .horizontal
    coordinateActions?.alignment = .center
    content.spacing = compact ? 6 : 10
    details.spacing = compact ? 6 : 8
    header.layoutMargins = UIEdgeInsets(top: compact ? 4 : 8, left: 8, bottom: compact ? 4 : 8, right: 8)
    titleLabel.numberOfLines = scrolling ? 0 : (compact ? 1 : 2)
    func font(_ label: UILabel, _ size: CGFloat) {
      label.font = UIFontMetrics.default.scaledFont(for: MikshatFont.font(ofSize: size), compatibleWith: traitCollection)
    }
    font(titleLabel, compact ? 20 : 25)
    if let subtitle = destinationCoordinates { font(subtitle, compact ? 13 : 15) }
    font(speedValue, compact ? 20 : 28)
    font(distanceValue, compact ? 20 : 28)
    font(durationValue, compact ? 17 : 21)
    font(arrivalValue, compact ? 20 : 25)
    preferredCoordinateFont = UIFontMetrics.default.scaledFont(for: MikshatFont.font(ofSize: compact ? 17 : 20), compatibleWith: traitCollection)
    coordinates.font = preferredCoordinateFont
    font(status, compact ? 12 : 15)
    if let hint = qiblaHint { font(hint, compact ? 14 : 18) }
    cardTitles.forEach { font($0, compact ? 12 : 14) }
    cards.forEach {
      $0.spacing = compact ? 2 : 4
      $0.layoutMargins = UIEdgeInsets(top: compact ? 5 : 8, left: 10, bottom: compact ? 5 : 8, right: 10)
    }
    metricRows.forEach { $0.spacing = compact ? 6 : 8 }
  }

  private func closeCompass() {
    if previewOnly {
      dismiss(animated: true)
      return
    }
    let destination = target
    let title = destinationName
    let completion = onClose
    dismiss(animated: true) {
      guard let destination else { return }
      if let completion { completion() }
      else { MikshatNavigationCoordinator.restoreDestinationSelection(coordinate: destination, title: title) }
    }
  }

  @objc private func updateTransparency() {
    guard isViewLoaded, !isQibla else { return }
    let alpha = MikshatCompassAppearance.enabled ? 1 - CGFloat(MikshatCompassAppearance.percentage) / 100 : 1
    view.backgroundColor = UIColor.white.withAlphaComponent(alpha)
  }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    updateTransparency()
    timer?.invalidate()
    if !usesHeadingSensor {
      usesHeadingSensor = true
      MikshatHeadingSensor.shared.begin()
    }
    LocationManager.add(observer: self)
    LocationManager.start()
    MapsAppDelegate.theApp().disableStandby()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    refresh()
  }
  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    timer?.invalidate()
    if usesHeadingSensor {
      usesHeadingSensor = false
      MikshatHeadingSensor.shared.end()
    }
    LocationManager.remove(observer: self)
    MapsAppDelegate.theApp().enableStandby()
  }
  func onLocationUpdate(_ location: CLLocation) { refresh() }
  func onHeadingUpdate(_ heading: CLHeading) { refresh() }
  deinit {
    timer?.invalidate()
    if usesHeadingSensor { MikshatHeadingSensor.shared.end() }
  }

  @objc private func refresh() {
    guard isViewLoaded else { return }
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastCompassRefresh >= 0.1 else { return }
    lastCompassRefresh = now
    if previewOnly {
      updateReadings(position: MikshatHeading.locationForSaving,
                     reading: MikshatHeading.reading(forceSensor: true))
    } else {
      let fallback: CLLocation?
      if isQibla {
        fallback = MikshatHeading.locationForSaving ?? MikshatHeading.navigationLocation
      } else {
        fallback = general ? MikshatHeading.knownLocation ?? MikshatHeading.navigationLocation : MikshatHeading.navigationLocation
      }
      updateReadings(position: MikshatHeading.currentLocation ?? fallback,
                     reading: MikshatHeading.reading(forceSensor: isQibla))
    }
  }

  private var positionForActions: CLLocation? {
    guard let fix = MikshatHeading.positionForAction(renderedLocation,
                                                    locationProhibited: LocationManager.isLocationProhibited()) else { return nil }
    // General-compass actions use exactly the displayed position, including a retained fix.
    // Destination-compass actions retain their existing current-position policy.
    return general || (MikshatHeading.isFresh(fix) && MikshatHeading.currentLocation != nil) ? fix : nil
  }

  func updateReadings(position: CLLocation?, reading: (degrees: Double?, gps: Bool)) {
    guard isViewLoaded else { return }
    let heading = reading.degrees.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    let valid = heading != nil
    let fresh = position.map { MikshatHeading.isFresh($0) } ?? false
    if isQibla {
      let prayerLocation = position.flatMap { CLLocationCoordinate2DIsValid($0.coordinate) ? $0.coordinate : nil }
      prayerTimes?.update(latitude: prayerLocation?.latitude, longitude: prayerLocation?.longitude, isCached: !fresh)
    }
    let headingStatus: String
    if valid {
      headingStatus = L(reading.gps ? "mikshat_heading_gps" : "mikshat_heading_sensor")
    } else if reading.gps {
      headingStatus = L(general && position != nil || fresh ? "mikshat_waiting" : "mikshat_location_unavailable")
    } else {
      headingStatus = L("mikshat_heading_unavailable")
    }

    // A general compass needs a heading, even when no position is available.
    // Bearings toward a destination still require a real map position.
    dial.heading = heading ?? 0
    dial.bearing = general ? heading : nil
    dial.alpha = general && valid ? 1 : 0.35
    dial.accessibilityValue = valid && general ? String(format: "%.0f°", dial.heading) : headingStatus
    guard let fix = position, CLLocationCoordinate2DIsValid(fix.coordinate) else {
      renderedLocation = nil
      coordinates.text = "—"
      distanceValue.text = "—"
      copyButton?.isEnabled = false; saveButton?.isEnabled = false
      speedValue.text = "—"; durationValue.text = L("mikshat_waiting"); arrivalValue.text = "—"
      estimate = MikshatTravelEstimate()
      status.text = general ? headingStatus : (valid ? headingStatus + "\n" + L("mikshat_location_unavailable") : headingStatus)
      return
    }
    renderedLocation = fix
    let locationStatus = fresh ? "" : "\n" + L("mikshat_cached_location")
    coordinates.text = MikshatNavigationMath.coordinatePairs(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)[1]
    let canUseDisplayedPosition = positionForActions != nil
    copyButton?.isEnabled = canUseDisplayedPosition; saveButton?.isEnabled = canUseDisplayedPosition
    if general {
      speedValue.text = speedText(for: fresh ? fix : nil, multiline: false)
      status.text = headingStatus + (valid ? " • " + L("mikshat_fixed_arrow") : "")
      return
    }
    let destination = target ?? CLLocationCoordinate2D(latitude: 21.422487, longitude: 39.826206)
    let bearing = MikshatNavigationMath.bearing(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, targetLatitude: destination.latitude, targetLongitude: destination.longitude)
    dial.alpha = valid ? 1 : 0.35
    dial.bearing = valid ? bearing : nil
    dial.accessibilityValue = valid ? String(format: "%.0f°", bearing) : headingStatus
    if isQibla {
      status.text = String(format: L("mikshat_qibla_bearing"), bearing) + (valid ? "" : "\n" + headingStatus) + locationStatus
    } else {
      let distance = fix.distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
      distanceValue.text = DistanceFormatter.distanceString(fromMeters: distance)
      speedValue.text = speedText(for: fresh ? fix : nil, multiline: false)
      if !fresh { estimate = MikshatTravelEstimate() }
      let seconds = fresh ? estimate.update(distance: distance, speed: fix.speed, timestamp: fix.timestamp.timeIntervalSince1970, now: Date().timeIntervalSince1970) : nil
      if let seconds {
        durationValue.text = DurationFormatter.routingDurationString(from: seconds)
        let formatter = DateFormatter(); formatter.timeStyle = .short
        arrivalValue.text = formatter.string(from: Date().addingTimeInterval(seconds))
      } else { durationValue.text = L("mikshat_waiting"); arrivalValue.text = "—" }
      status.text = headingStatus + (valid ? " • " + L("mikshat_arrow_to_point") : "") + locationStatus
    }
  }

  private func speedText(for fix: CLLocation?, multiline: Bool) -> String {
    guard let fix, fix.speed.isFinite, fix.speed >= 0 else { return "—" }
    let kph = (fix.speed * 3.6).rounded()
    guard kph.isFinite, kph >= 0, kph < Double(Int.max) else { return "—" }
    return "\(Int(kph))" + (multiline ? "\n" : " ") + L("mikshat_kmh")
  }
}

@objc(MikshatSymbols)
final class MikshatSymbols: NSObject {
  @objc(imageNamed:)
  static func image(named name: String) -> UIImage? {
    let supported = ["gearshape", "mappin.circle", "magnifyingglass", "record.circle", "bookmark", "safari", "arrow.up"]
    guard supported.contains(name) else { return UIImage(systemName: name) }
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 42, height: 42))
    return renderer.image { context in
      context.cgContext.translateBy(x: 21, y: 21)
      UIColor.black.setStroke(); UIColor.black.setFill()
      func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, fill: Bool = false) {
        let path = UIBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        path.lineWidth = 2.3
        fill ? path.fill() : path.stroke()
      }
      let path = UIBezierPath()
      path.lineWidth = 2.3
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      switch name {
      case "gearshape":
        circle(0, 0, 9); circle(0, 0, 3.5)
        for index in 0..<8 {
          let angle = CGFloat(index) * .pi / 4
          path.move(to: CGPoint(x: cos(angle) * 10, y: sin(angle) * 10))
          path.addLine(to: CGPoint(x: cos(angle) * 14, y: sin(angle) * 14))
        }
        path.stroke()
      case "mappin.circle":
        path.move(to: CGPoint(x: 0, y: 14))
        path.addCurve(to: CGPoint(x: 0, y: -17), controlPoint1: CGPoint(x: -19, y: -3), controlPoint2: CGPoint(x: -9, y: -17))
        path.addCurve(to: CGPoint(x: 0, y: 14), controlPoint1: CGPoint(x: 9, y: -17), controlPoint2: CGPoint(x: 19, y: -3))
        path.stroke(); circle(0, -5, 4)
      case "magnifyingglass":
        circle(-3, -3, 10)
        path.move(to: CGPoint(x: 4, y: 4)); path.addLine(to: CGPoint(x: 13, y: 13)); path.stroke()
      case "record.circle":
        circle(0, 0, 13); circle(0, 0, 8, fill: true)
      case "bookmark":
        path.move(to: CGPoint(x: -9, y: -13)); path.addLine(to: CGPoint(x: 9, y: -13))
        path.addLine(to: CGPoint(x: 9, y: 13)); path.addLine(to: CGPoint(x: 0, y: 6))
        path.addLine(to: CGPoint(x: -9, y: 13)); path.close(); path.stroke()
      case "safari":
        circle(0, 0, 14)
        path.move(to: CGPoint(x: -8, y: 8)); path.addLine(to: CGPoint(x: -3, y: -3))
        path.addLine(to: CGPoint(x: 8, y: -8)); path.addLine(to: CGPoint(x: 3, y: 3)); path.close(); path.fill()
      default:
        path.move(to: CGPoint(x: 0, y: -16)); path.addLine(to: CGPoint(x: 12, y: -3))
        path.addLine(to: CGPoint(x: 5, y: -3)); path.addLine(to: CGPoint(x: 5, y: 16))
        path.addLine(to: CGPoint(x: -5, y: 16)); path.addLine(to: CGPoint(x: -5, y: -3))
        path.addLine(to: CGPoint(x: -12, y: -3)); path.close(); path.fill()
      }
    }.withRenderingMode(.alwaysTemplate)
  }
}

// One heading policy for the two compasses and direction indicators. Qibla explicitly uses the sensor.
enum MikshatHeading {
  static func isFresh(_ fix: CLLocation) -> Bool {
    fix.horizontalAccuracy.isFinite && fix.horizontalAccuracy >= 0
      && CLLocationCoordinate2DIsValid(fix.coordinate)
      && fix.timestamp.timeIntervalSince1970.isFinite
      && abs(fix.timestamp.timeIntervalSinceNow) <= 15
  }

  // Speed and course estimates still require a fresh fix.
  static var currentLocation: CLLocation? {
    guard !LocationManager.isLocationProhibited(), let fix = LocationManager.lastLocation(), isFresh(fix) else { return nil }
    return fix
  }

  static var knownLocation: CLLocation? {
    guard !LocationManager.isLocationProhibited() else { return nil }
    return LocationManager.lastKnownLocation()
  }

  // Saving a stationary position does not require a new speed/course reading.
  // Keep this policy separate from the freshness gate used by navigation.
  static var locationForSaving: CLLocation? {
    latestValidLocationForSaving(current: LocationManager.lastLocation(),
                                 lastKnown: LocationManager.lastKnownLocation(),
                                 locationProhibited: LocationManager.isLocationProhibited())
  }

  static func latestValidLocationForSaving(current: CLLocation?, lastKnown: CLLocation?,
                                          locationProhibited: Bool) -> CLLocation? {
    guard !locationProhibited else { return nil }
    return [current, lastKnown].compactMap { $0 }.filter {
      CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy.isFinite && $0.horizontalAccuracy >= 0
        && $0.timestamp.timeIntervalSince1970.isFinite
    }.max { $0.timestamp < $1.timestamp }
  }

  // The caller supplies a position already rendered from Core Location or the real map arrow.
  // Actions must not silently substitute a newer/different coordinate after the user taps.
  static func positionForAction(_ rendered: CLLocation?, locationProhibited: Bool) -> CLLocation? {
    guard !locationProhibited, let rendered,
          CLLocationCoordinate2DIsValid(rendered.coordinate),
          rendered.timestamp.timeIntervalSince1970.isFinite,
          rendered.horizontalAccuracy.isFinite else { return nil }
    return rendered
  }

  // The map arrow owns navigation coordinates; neither the viewport nor a
  // previously selected route start is a substitute for the user's position.
  static var navigationLocation: CLLocation? {
    guard let arrow = MWMRouter.mikshatUserPosition() else { return nil }
    let coordinate = CLLocationCoordinate2D(latitude: arrow.latitude, longitude: arrow.longitude)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
    let point = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    // An arrow without matching GPS metadata is usable but explicitly stale.
    guard let fix = LocationManager.lastLocation(), CLLocationCoordinate2DIsValid(fix.coordinate),
          fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy >= 0,
          point.distance(from: fix) <= max(5, fix.horizontalAccuracy) else {
      return CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: -1,
                        verticalAccuracy: -1, timestamp: .distantPast)
    }
    return CLLocation(coordinate: coordinate, altitude: fix.altitude,
                      horizontalAccuracy: fix.horizontalAccuracy, verticalAccuracy: fix.verticalAccuracy,
                      course: fix.course, speed: fix.speed, timestamp: fix.timestamp)
  }

  static func reading(forceSensor: Bool = false) -> (degrees: Double?, gps: Bool) {
    let fix = currentLocation
    let mode = forceSensor ? 0 : UserDefaults.standard.integer(forKey: "mikshat_heading_mode")
    let course = fix.flatMap {
      MikshatNavigationMath.courseHeading(course: $0.course, speed: $0.speed,
                                         accuracy: $0.courseAccuracy, age: $0.timestamp.timeIntervalSinceNow)
    }
    func degrees(_ heading: CLHeading?, activeSensor: Bool) -> Double? {
      guard let heading else { return nil }
      return MikshatNavigationMath.sensorHeading(trueHeading: heading.trueHeading, magneticHeading: heading.magneticHeading,
                                                accuracy: heading.headingAccuracy, age: heading.timestamp.timeIntervalSinceNow,
                                                activeSensor: activeSensor)
    }
    // Reading a history/coordinate row must not create a compass CLLocationManager.
    // Only a visible compass's begin() call needs to initialize the sensor owner.
    let sensor = degrees(MikshatHeadingSensor.cachedHeading, activeSensor: true)
      ?? degrees(LocationManager.lastHeading(), activeSensor: false)
    return MikshatNavigationMath.selectHeading(mode: mode, speed: fix?.speed ?? -1, sensor: sensor, course: course)
  }
}

// A compass sensor does not require GPS authorization or location updates.
// Scope it to visible compass screens and leave the native GPS owner unchanged.
final class MikshatHeadingSensor: NSObject, CLLocationManagerDelegate {
  static let shared = MikshatHeadingSensor()
  static let changed = Notification.Name("MikshatHeadingSensorChanged")
  private final class HeadingCache {
    private let lock = NSLock()
    private var value: CLHeading?
    var heading: CLHeading? {
      get {
        lock.lock()
        defer { lock.unlock() }
        return value
      }
      set {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
      }
    }
  }
  private static let headingCache = HeadingCache()
  // This accessor initializes only the small cache, never shared or its manager.
  static var cachedHeading: CLHeading? { headingCache.heading }
  private let manager = CLLocationManager()
  private var clients = 0
  private var suspended = false
  private(set) var lastHeading: CLHeading? {
    get { Self.cachedHeading }
    set { Self.headingCache.heading = newValue }
  }

  private override init() {
    super.init()
    manager.delegate = self
    manager.headingFilter = 3
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(orientationChanged), name: UIDevice.orientationDidChangeNotification, object: nil)
    center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
  }

  func begin() {
    clients += 1
    suspended = UIApplication.shared.applicationState == .background
    startIfNeeded()
  }
  func end() {
    clients = max(0, clients - 1)
    if clients == 0 { manager.stopUpdatingHeading(); lastHeading = nil }
  }
  private func startIfNeeded() {
    guard clients > 0, !suspended, CLLocationManager.headingAvailable() else { return }
    orientationChanged()
    manager.startUpdatingHeading()
  }
  @objc private func orientationChanged() {
    switch UIDevice.current.orientation {
    case .portrait: manager.headingOrientation = .portrait
    case .portraitUpsideDown: manager.headingOrientation = .portraitUpsideDown
    case .landscapeLeft: manager.headingOrientation = .landscapeLeft
    case .landscapeRight: manager.headingOrientation = .landscapeRight
    default: break
    }
  }
  @objc private func resume() { suspended = false; startIfNeeded() }
  @objc private func pause() { suspended = true; manager.stopUpdatingHeading(); lastHeading = nil }
  func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
    guard clients > 0, !suspended else { return }
    lastHeading = newHeading
    NotificationCenter.default.post(name: Self.changed, object: nil)
  }
  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    lastHeading = nil
    NotificationCenter.default.post(name: Self.changed, object: nil)
  }
  func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { true }
}

enum MikshatLocationActions {
  static func presentMenu(from controller: UIViewController) {
    LocationManager.start()
    let menu = MikshatSaveShareViewController()
    menu.modalPresentationStyle = .overFullScreen
    menu.modalTransitionStyle = .crossDissolve
    controller.present(menu, animated: true)
  }

  static func saveCurrent(from controller: UIViewController) {
    guard let fix = MikshatHeading.locationForSaving else { showLocationError(from: controller); return }
    save(fix.coordinate, from: controller)
  }

  static func save(_ coordinate: CLLocationCoordinate2D, from controller: UIViewController) {
    guard !LocationManager.isLocationProhibited(), CLLocationCoordinate2DIsValid(coordinate) else { return }
    Task { @MainActor [weak controller] in
      guard let controller else { return }
      MikshatPremiumAccess.require(from: controller) { [weak controller] in
        guard let controller, controller.viewIfLoaded?.window != nil else { return }
        presentSaveAlert(coordinate, from: controller)
      }
    }
  }

  private static func presentSaveAlert(_ coordinate: CLLocationCoordinate2D, from controller: UIViewController) {
    guard !LocationManager.isLocationProhibited(), CLLocationCoordinate2DIsValid(coordinate) else { return }
    let alert = UIAlertController(title: L("mikshat_save_location"), message: nil, preferredStyle: .alert)
    alert.addTextField { $0.text = L("mikshat_current_location"); $0.clearButtonMode = .whileEditing }
    alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    alert.addAction(UIAlertAction(title: L("save"), style: .default) { [weak alert, weak controller] _ in
      let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let name = text.isEmpty ? L("mikshat_current_location") : text
      Task { @MainActor [weak controller, weak alert] in
        guard let controller, !LocationManager.isLocationProhibited(),
              controller.viewIfLoaded?.window != nil else { return }
        let save = {
          guard !LocationManager.isLocationProhibited(), controller.viewIfLoaded?.window != nil else { return }
          _ = BookmarksManager.shared().saveLocation(coordinate, name: name)
          Toast.show(withText: L("mikshat_location_saved"))
        }
        // Entitlement may expire while the name-entry dialog is open.
        if MikshatSubscriptionStore.shared.hasActiveSubscription { save() }
        else {
          let resume = { MikshatPremiumAccess.require(from: controller, onUnlock: save) }
          if let alert, alert.presentingViewController != nil {
            if alert.isBeingDismissed, let transition = alert.transitionCoordinator {
              transition.animate(alongsideTransition: nil) { _ in resume() }
            } else { alert.dismiss(animated: true, completion: resume) }
          } else { resume() }
        }
      }
    })
    controller.present(alert, animated: true)
  }

  static func shareCurrent(from controller: UIViewController) {
    guard let fix = MikshatHeading.currentLocation else { showLocationError(from: controller); return }
    let share = ActivityViewController.share(forMyPosition: fix.coordinate)
    share.present(inParentViewController: controller, anchorView: controller.view)
  }

  private static func showLocationError(from controller: UIViewController) {
    let alert = UIAlertController(title: L("mikshat_location_unavailable"), message: nil, preferredStyle: .alert)
    if LocationManager.isLocationProhibited() {
      alert.addAction(UIAlertAction(title: L("mikshat_location_settings"), style: .default) { _ in
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
      })
    } else { LocationManager.start() }
    alert.addAction(UIAlertAction(title: L("close"), style: .cancel))
    controller.present(alert, animated: true)
  }
}

private final class MikshatSaveShareViewController: UIViewController {
  private weak var contentStack: UIStackView?
  private var preferredWidth: NSLayoutConstraint?
  private var compactLayout: Bool?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor.black.withAlphaComponent(0.3)
    let title = MikshatStyle.label(L("mikshat_save_share"), size: 26, color: MikshatStyle.green)
    func option(_ key: String, symbol: String, action: @escaping () -> Void) -> UIButton {
      let button = MikshatStyle.button(L(key), symbol: symbol, action: action)
      button.configuration?.imagePlacement = .trailing
      button.configuration?.imagePadding = 18
      button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var result = incoming
        result.font = MikshatFont.preferredFont(forTextStyle: .title3)
        return result
      }
      button.contentHorizontalAlignment = .trailing
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
      return button
    }
    let save = option("mikshat_save_location", symbol: "star.fill") { [weak self] in self?.perform(share: false) }
    let share = option("mikshat_share_location", symbol: "square.and.arrow.up") { [weak self] in self?.perform(share: true) }
    let cancel = option("cancel", symbol: "") { [weak self] in self?.dismiss(animated: true) }
    save.accessibilityIdentifier = "saveShare.save"
    share.accessibilityIdentifier = "saveShare.share"
    cancel.accessibilityIdentifier = "saveShare.cancel"
    cancel.contentHorizontalAlignment = .leading
    let stack = UIStackView(arrangedSubviews: [title, save, share, cancel])
    stack.accessibilityIdentifier = "saveShare.card"
    contentStack = stack
    stack.axis = .vertical
    stack.spacing = 22
    stack.backgroundColor = .white
    stack.layer.cornerRadius = 26
    stack.isLayoutMarginsRelativeArrangement = true
    stack.layoutMargins = UIEdgeInsets(top: 28, left: 24, bottom: 24, right: 24)
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.addSubview(stack)
    preferredWidth = scroll.widthAnchor.constraint(equalToConstant: 520)
    preferredWidth?.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      scroll.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      scroll.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      preferredWidth!,
      scroll.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
      scroll.heightAnchor.constraint(equalTo: stack.heightAnchor).withPriority(.defaultHigh),
      scroll.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
      scroll.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
    ])
    view.accessibilityViewIsModal = true
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let compact = traitCollection.userInterfaceIdiom == .phone && view.bounds.width > view.bounds.height
    if compactLayout != compact {
      compactLayout = compact
      contentStack?.spacing = compact ? 8 : 22
      contentStack?.layoutMargins = compact ? UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
                                           : UIEdgeInsets(top: 28, left: 24, bottom: 24, right: 24)
    }
    let availableWidth = max(0, view.safeAreaLayoutGuide.layoutFrame.width - 40)
    let width = compact ? min(520, availableWidth) : availableWidth
    if preferredWidth?.constant != width { preferredWidth?.constant = width }
  }

  private func perform(share: Bool) {
    guard let presenter = presentingViewController else { return }
    dismiss(animated: true) {
      if share { MikshatLocationActions.shareCurrent(from: presenter) }
      else { MikshatLocationActions.saveCurrent(from: presenter) }
    }
  }
}

final class MikshatDirectionIndicator: UIView {
  var target: CLLocationCoordinate2D? { didSet { updateDirection() } }
  private static let indicatorSize = CGSize(width: 28, height: 28)
  private let arrowImageView = UIImageView(image: UIImage(systemName: "location.north.fill"))
  private static let attachedIndicators = NSHashTable<MikshatDirectionIndicator>.weakObjects()
  private static var refreshTimer: Timer?

  init() {
    super.init(frame: CGRect(origin: .zero, size: Self.indicatorSize))
    tintColor = MikshatStyle.green
    isUserInteractionEnabled = false
    isAccessibilityElement = true
    accessibilityLabel = L("mikshat_arrow_to_point")
    arrowImageView.contentMode = .scaleAspectFit
    arrowImageView.isAccessibilityElement = false
    arrowImageView.bounds = CGRect(origin: .zero, size: Self.indicatorSize)
    arrowImageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
    addSubview(arrowImageView)
    widthAnchor.constraint(equalToConstant: Self.indicatorSize.width).isActive = true
    heightAnchor.constraint(equalToConstant: Self.indicatorSize.height).isActive = true
    resetDirection()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var intrinsicContentSize: CGSize { Self.indicatorSize }

  override func sizeThatFits(_ size: CGSize) -> CGSize { Self.indicatorSize }

  override func layoutSubviews() {
    super.layoutSubviews()
    // UIKit sizes the accessory using the untransformed container. Never set
    // the frame of the rotated symbol: its raster size must stay at 28 points.
    arrowImageView.bounds = CGRect(origin: .zero, size: Self.indicatorSize)
    arrowImageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      Self.attachedIndicators.add(self)
      Self.startRefreshingIfNeeded()
    } else {
      Self.attachedIndicators.remove(self)
      Self.stopRefreshingIfEmpty()
    }
    updateDirection()
  }

  private static func startRefreshingIfNeeded() {
    guard refreshTimer == nil else { return }
    // The map already owns GPS/heading updates. Registering every history row
    // as a native observer replays GPS into the routing engine for every row.
    let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
      let indicators = attachedIndicators.allObjects
      indicators.forEach { $0.updateDirection() }
      stopRefreshingIfEmpty()
    }
    refreshTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private static func stopRefreshingIfEmpty() {
    guard attachedIndicators.allObjects.isEmpty else { return }
    refreshTimer?.invalidate()
    refreshTimer = nil
  }

  private func updateDirection() {
    guard window != nil, let target, CLLocationCoordinate2DIsValid(target),
          let fix = MikshatHeading.currentLocation, let heading = MikshatHeading.reading().degrees,
          fix.distance(from: CLLocation(latitude: target.latitude, longitude: target.longitude)) > max(1, fix.horizontalAccuracy) else {
      resetDirection()
      return
    }
    let bearing = MikshatNavigationMath.bearing(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, targetLatitude: target.latitude, targetLongitude: target.longitude)
    renderDirection(bearing: bearing, heading: heading)
  }

  // Rendering is separate from sensor acquisition so all callers share the
  // same finite-angle check and fixed accessory geometry.
  func renderDirection(bearing: Double, heading: Double) {
    guard bearing.isFinite, heading.isFinite else {
      resetDirection()
      return
    }
    let angle = MikshatNavigationMath.relativeBearing(bearing: bearing, heading: heading) * .pi / 180
    guard angle.isFinite else {
      resetDirection()
      return
    }
    arrowImageView.transform = CGAffineTransform(rotationAngle: CGFloat(angle))
    alpha = 1
    accessibilityElementsHidden = false
    accessibilityValue = String(format: "%.0f°", bearing)
  }

  private func resetDirection() {
    arrowImageView.transform = .identity
    alpha = 0
    accessibilityElementsHidden = true
    accessibilityValue = nil
  }
}

final class MikshatCoordinateRow: UIStackView {
  init(text: String, format: String? = nil, copy: @escaping () -> Void) {
    super.init(frame: .zero)
    axis = .horizontal
    alignment = .center
    spacing = 10
    semanticContentAttribute = .forceLeftToRight
    isLayoutMarginsRelativeArrangement = true
    layoutMargins = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    let button = UIButton(type: .system)
    var configuration = UIButton.Configuration.filled()
    configuration.title = L("mikshat_copy")
    configuration.baseBackgroundColor = MikshatStyle.green
    configuration.baseForegroundColor = .white
    configuration.cornerStyle = .medium
    button.configuration = configuration
    button.widthAnchor.constraint(equalToConstant: 66).isActive = true
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.addAction(UIAction { _ in copy() }, for: .touchUpInside)
    addArrangedSubview(button)
    let values = UIStackView()
    values.axis = .vertical
    values.spacing = 3
    let components = text.components(separatedBy: "\n")
    for line in components {
      let label = MikshatStyle.label(line, size: 18, color: MikshatStyle.green)
      label.numberOfLines = 1
      label.textAlignment = .left
      label.semanticContentAttribute = .forceLeftToRight
      label.adjustsFontSizeToFitWidth = true
      label.minimumScaleFactor = 0.55
      values.addArrangedSubview(label)
    }
    addArrangedSubview(values)
    if let format {
      let title = MikshatStyle.label(format, size: 13, color: MikshatStyle.green)
      title.widthAnchor.constraint(equalToConstant: 38).isActive = true
      addArrangedSubview(title)
    }
    heightAnchor.constraint(equalToConstant: UIFontMetrics.default.scaledValue(for: 88)).withPriority(.required - 1).isActive = true
    setContentHuggingPriority(.required, for: .vertical)
    setContentCompressionResistancePriority(.required, for: .vertical)
  }
  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}


@objc(MikshatShareContent)
final class MikshatShareContent: NSObject {
  @objc(linkWithLatitude:longitude:name:)
  static func link(latitude: Double, longitude: Double, name: String) -> URL? {
    MikshatNavigationMath.shareLink(latitude: latitude, longitude: longitude, name: name)
  }
  @objc(messageWithLatitude:longitude:name:)
  static func message(latitude: Double, longitude: Double, name: String) -> String {
    guard let url = link(latitude: latitude, longitude: longitude, name: name) else { return "" }
    let title = name.isEmpty ? L("mikshat_map_point") : name
    let coordinates = MikshatNavigationMath.coordinatePairs(latitude: latitude, longitude: longitude)[1]
    return String(format: L("mikshat_share_message"), title, coordinates, url.absoluteString)
  }
}
