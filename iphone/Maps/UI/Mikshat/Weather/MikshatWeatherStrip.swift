import UIKit
import CoreLocation

final class MikshatWeatherStrip: UIStackView, MWMLocationObserver {
  static let visibilityPreference = "mikshat_show_weather_strip"
  private static weak var installedStrip: MikshatWeatherStrip?

  private let temperature = UILabel()
  private let wind = UILabel()
  private let windArrow = UIImageView(image: UIImage(systemName: "arrow.up"))
  private let directionPlaceholder = UILabel()
  private var timer: Timer?
  private var refreshTask: Task<Void, Never>?
  private var requestGeneration = 0
  private var nextRequestDate = Date.distantPast
  private var requestedCoordinate: MikshatWeatherCoordinate?
  private var snapshot: MikshatWeatherSnapshot?
  private var saved = false
  private var locationIsCached = true
  private var topConstraint: NSLayoutConstraint?
  private var viewportObserver: UIView?

  static func install(in parent: UIView) {
    if let existing = parent.subviews.compactMap({ $0 as? MikshatWeatherStrip }).first {
      installedStrip = existing
      existing.tick()
      return
    }
    let strip = MikshatWeatherStrip()
    strip.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(strip)
    installedStrip = strip
    let top = strip.topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor, constant: 8)
    strip.topConstraint = top
    NSLayoutConstraint.activate([
      top,
      strip.centerXAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.centerXAnchor),
      strip.widthAnchor.constraint(lessThanOrEqualTo: parent.safeAreaLayoutGuide.widthAnchor, constant: -120),
      strip.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
      strip.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
    ])
    strip.viewportObserver = MikshatHomeControls.observeViewport(in: parent) { [weak strip] in strip?.setNeedsLayout() }
  }

  static func updateLayout(in parent: UIView, avoiding obstruction: CGRect) {
    guard let strip = installedStrip, strip.superview === parent else { return }
    let top = parent.safeAreaInsets.top + 8
    let width = min(280, max(0, parent.bounds.inset(by: parent.safeAreaInsets).width - 120))
    let candidate = CGRect(x: parent.bounds.midX - width / 2, y: top, width: width, height: strip.bounds.height)
    strip.topConstraint?.constant = !obstruction.isEmpty && candidate.intersects(obstruction.insetBy(dx: -6, dy: -6)) ?
      max(8, obstruction.maxY - parent.safeAreaInsets.top + 6) : 8
    strip.tick()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    axis = .horizontal
    alignment = .center
    spacing = 10
    semanticContentAttribute = .forceLeftToRight
    isLayoutMarginsRelativeArrangement = true
    layoutMargins = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.secondarySystemBackground.withAlphaComponent(0.94) : UIColor.white.withAlphaComponent(0.94) }
    layer.cornerRadius = 12
    accessibilityIdentifier = "mikshat.weatherStrip"
    isAccessibilityElement = true
    for label in [temperature, wind, directionPlaceholder] {
      label.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 1
      label.adjustsFontSizeToFitWidth = true
      label.minimumScaleFactor = 0.7
      label.textColor = .label
    }
    temperature.accessibilityIdentifier = "mikshat.weatherStrip.temperature"
    wind.accessibilityIdentifier = "mikshat.weatherStrip.wind"
    let direction = UIView()
    direction.translatesAutoresizingMaskIntoConstraints = false
    direction.widthAnchor.constraint(equalToConstant: 22).isActive = true
    direction.heightAnchor.constraint(equalToConstant: 22).isActive = true
    windArrow.tintColor = UIColor { $0.userInterfaceStyle == .dark ? .white : MikshatStyle.green }
    windArrow.contentMode = .scaleAspectFit
    directionPlaceholder.text = "—"
    for child in [windArrow, directionPlaceholder] {
      child.translatesAutoresizingMaskIntoConstraints = false
      direction.addSubview(child)
      NSLayoutConstraint.activate([
        child.centerXAnchor.constraint(equalTo: direction.centerXAnchor),
        child.centerYAnchor.constraint(equalTo: direction.centerYAnchor),
        child.widthAnchor.constraint(equalToConstant: 18), child.heightAnchor.constraint(equalToConstant: 18),
      ])
    }
    addArrangedSubview(temperature)
    addArrangedSubview(wind)
    addArrangedSubview(direction)
    NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: UserDefaults.didChangeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(suspend), name: UIApplication.willResignActiveNotification, object: nil)
    render(now: Date())
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    timer?.invalidate()
    if window != nil {
      LocationManager.add(observer: self)
      timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
      tick()
    } else {
      LocationManager.remove(observer: self)
      suspend()
    }
  }

  func onLocationUpdate(_ location: CLLocation) { tick() }

  @objc private func preferencesChanged() {
    // Defaults notifications can arrive on a StoreKit worker queue.
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in self?.tick() }
      return
    }
    tick()
  }

  @objc private func suspend() {
    requestGeneration += 1
    refreshTask?.cancel()
    refreshTask = nil
  }

  private var enabled: Bool {
    UserDefaults.standard.object(forKey: Self.visibilityPreference) == nil || UserDefaults.standard.bool(forKey: Self.visibilityPreference)
  }

  private func tick() {
    isHidden = !enabled || CarPlayService.shared.isCarplayActivated
    guard !isHidden, window != nil, UIApplication.shared.applicationState == .active else {
      suspend()
      return
    }
    let now = Date()
    let currentLocation = MikshatHeading.currentLocation
    if locationIsCached && currentLocation != nil { nextRequestDate = .distantPast }
    locationIsCached = currentLocation == nil
    render(now: now)
    guard let location = currentLocation ?? MikshatHeading.locationForSaving,
          CLLocationCoordinate2DIsValid(location.coordinate) else { return }
    let coordinate = MikshatWeatherCoordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    // Weather is regional. Do not issue one request for every moving GPS fix.
    let moved = requestedCoordinate.map { $0.distance(to: coordinate) >= 1_000 } ?? true
    guard refreshTask == nil, now >= nextRequestDate, moved || snapshot == nil || !(snapshot?.isFresh(at: now) ?? false) else { return }
    requestedCoordinate = coordinate
    nextRequestDate = now.addingTimeInterval(60)
    requestGeneration += 1
    let generation = requestGeneration
    refreshTask = Task { @MainActor [weak self] in
      let cached = await MikshatWeatherRepository.shared.cached(for: coordinate)
      let offline = await MikshatOfflineWeatherStore.shared.lookup(at: coordinate, time: now)
      guard let self, !Task.isCancelled, generation == self.requestGeneration else { return }
      if let cached, MikshatWeatherStripPolicy.sample(in: cached, at: now) != nil {
        self.snapshot = cached
        self.saved = !cached.isFresh(at: now)
      } else if let offline {
        self.snapshot = offline.snapshot
        self.saved = true
      } else if (self.snapshot?.coordinate.distance(to: coordinate) ?? .infinity) >= 1_000 {
        self.snapshot = nil
      }
      self.render(now: Date())
      // A retained position may read an already saved forecast, but must not
      // initiate a request presented as weather for a fresh GPS position.
      guard currentLocation != nil else {
        self.refreshTask = nil
        return
      }
      do {
        let fresh = try await MikshatWeatherRepository.shared.refresh(for: coordinate)
        guard !Task.isCancelled, generation == self.requestGeneration else { return }
        self.snapshot = fresh
        self.saved = false
      } catch {
        // Valid saved forecast remains visible; missing data stays unavailable.
      }
      guard generation == self.requestGeneration else { return }
      self.refreshTask = nil
      self.render(now: Date())
    }
  }

  private func render(now: Date) {
    let sample = snapshot.flatMap { MikshatWeatherStripPolicy.sample(in: $0, at: now) }
    let formatter = NumberFormatter()
    formatter.maximumFractionDigits = 0
    formatter.minimumFractionDigits = 0
    func number(_ value: Double?) -> String {
      guard let value, value.isFinite else { return "—" }
      return formatter.string(from: NSNumber(value: value)) ?? "—"
    }
    temperature.text = number(sample?.temperatureC) + "°"
    wind.text = number(sample?.windSpeedKmh) + " " + L("mikshat_kmh")
    let bearing = MikshatMapToolsBridge.currentBearingDegrees?.doubleValue
    let rotation = sample?.windDirectionDegrees.flatMap { direction in
      bearing.flatMap { MikshatWeatherStripPolicy.rotationRadians(windFromDegrees: direction, cameraBearingDegrees: $0) }
    }
    let canShowDirection = rotation != nil && (sample?.windSpeedKmh ?? 0) > 0
    windArrow.isHidden = !canShowDirection
    directionPlaceholder.isHidden = canShowDirection
    windArrow.transform = CGAffineTransform(rotationAngle: CGFloat(rotation ?? 0))
    let directionText = canShowDirection ? String(format: L("mikshat_weather_wind_origin_format"), sample?.windDirectionDegrees ?? 0) : L("mikshat_weather_direction_unavailable")
    var sourceText = saved || !(snapshot?.isFresh(at: now) ?? false) ? L("mikshat_weather_saved_forecast") : L("mikshat_weather_current")
    if locationIsCached { sourceText += " • " + L("mikshat_cached_location") }
    accessibilityLabel = String(format: L("mikshat_weather_strip_accessibility"), temperature.text ?? "—", wind.text ?? "—", directionText, sourceText)
    if let snapshot {
      let date = DateFormatter()
      date.dateStyle = .short
      date.timeStyle = .short
      accessibilityValue = String(format: L("mikshat_weather_updated_format"), date.string(from: snapshot.fetchedAt))
    } else { accessibilityValue = L("mikshat_weather_unavailable") }
  }

  deinit {
    timer?.invalidate()
    refreshTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }
}
