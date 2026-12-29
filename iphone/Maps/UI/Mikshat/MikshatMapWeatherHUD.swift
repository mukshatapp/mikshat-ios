import CoreLocation
import UIKit

enum MikshatFieldAppearance {
  static let accent = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(red: 149 / 255, green: 219 / 255, blue: 182 / 255, alpha: 1)
      : MikshatStyle.green
  }
}

@MainActor
@objc(MikshatMapFeatures)
final class MikshatMapFeatures: NSObject, MWMLocationObserver {
  static let shared = MikshatMapFeatures()
  private weak var map: MapViewController?
  private weak var hud: MikshatMapWeatherHUD?
  private var timer: Timer?
  private var task: Task<Void, Never>?
  private var snapshot: MikshatWeatherSnapshot?
  private var requestedCoordinate: MikshatWeatherCoordinate?
  private var lastAttempt = Date.distantPast
  private var requestGeneration = UUID()
  private var visible = false

  static var weatherEnabled: Bool {
    UserDefaults.standard.object(forKey: "mikshat_map_weather_hud_v1") as? Bool ?? true
  }

  static func install(in view: UIView) {
    let owner = shared
    guard owner.hud == nil else { return }
    let hud = MikshatMapWeatherHUD()
    hud.addAction(UIAction { [weak owner] _ in owner?.openWeather() }, for: .touchUpInside)
    view.addSubview(hud)
    NSLayoutConstraint.activate([
      hud.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      hud.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 74),
      hud.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -92),
      hud.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor, constant: -9),
      hud.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    owner.hud = hud
    MikshatFieldLayers.shared.install(in: view)
    hud.isHidden = true
    NotificationCenter.default.addObserver(owner, selector: #selector(foreground),
                                           name: UIApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(owner, selector: #selector(background),
                                           name: UIApplication.willResignActiveNotification, object: nil)
  }

  @objc static func resume() {
    shared.map = MapViewController.shared()
    shared.visible = true
    shared.startIfNeeded()
    MikshatFieldLayers.shared.resume()
  }

  @objc static func pause() {
    shared.visible = false
    shared.stop()
    MikshatFieldLayers.shared.pause()
  }

  static func weatherPreferenceChanged() { shared.startIfNeeded() }
  @objc private func foreground() { if visible { startIfNeeded(); MikshatFieldLayers.shared.resume() } }
  @objc private func background() { stop(); MikshatFieldLayers.shared.pause() }

  private func startIfNeeded() {
    stop()
    guard visible, Self.weatherEnabled, UIApplication.shared.applicationState == .active else { return }
    LocationManager.add(observer: self)
    // Reuse the map's location owner; never stop its GPS service when this HUD stops.
    LocationManager.start()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    tick()
  }

  private func stop() {
    timer?.invalidate(); timer = nil
    task?.cancel(); task = nil
    requestGeneration = UUID()
    LocationManager.remove(observer: self)
    hud?.isHidden = true
  }

  func onLocationUpdate(_ location: CLLocation) { tick() }
  func onLocationError(_ locationError: MWMLocationStatus) { tick() }

  private func tick() {
    guard visible, Self.weatherEnabled, UIApplication.shared.applicationState == .active,
          let map, map.isMapFullyVisible(), let hud else { hud?.isHidden = true; return }
    hud.isHidden = false
    guard let fix = MikshatHeading.currentLocation else {
      requestGeneration = UUID(); task?.cancel(); task = nil
      hud.render(snapshot: nil, mapBearing: nil, cached: false, locationUnavailable: true)
      return
    }
    let coordinate = MikshatWeatherCoordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    let usable = snapshot.flatMap { MikshatWeatherHUDPolicy.usable($0, at: coordinate, now: Date()) ? $0 : nil }
    hud.render(snapshot: usable, mapBearing: FrameworkHelper.mikshatMapBearing?.doubleValue,
               cached: usable.map { !$0.isFresh() } ?? false, locationUnavailable: false)
    let moved = requestedCoordinate.map { $0.distance(to: coordinate) >= MikshatWeatherHUDPolicy.movementForRefresh } ?? true
    if moved {
      task?.cancel(); task = nil; requestGeneration = UUID(); requestedCoordinate = coordinate
      lastAttempt = .distantPast
    }
    let due = snapshot.map { Date().timeIntervalSince($0.fetchedAt) >= MikshatWeatherHUDPolicy.refreshInterval } ?? true
    guard task == nil, moved || due, Date().timeIntervalSince(lastAttempt) >= 60 else { return }
    lastAttempt = Date()
    let generation = UUID(); requestGeneration = generation
    task = Task { [weak self] in
      let repository = MikshatWeatherRepository.shared
      if let cached = await repository.cached(for: coordinate), !Task.isCancelled,
         let self, self.requestGeneration == generation {
        self.snapshot = cached
      }
      let value = try? await repository.refresh(for: coordinate)
      guard !Task.isCancelled, let self, self.requestGeneration == generation else { return }
      if let value { self.snapshot = value }
      self.task = nil
      self.tick()
    }
  }

  private func openWeather() {
    guard let map, let fix = MikshatHeading.currentLocation, map.presentedViewController == nil else { return }
    map.present(MikshatWeatherViewController(name: L("mikshat_current_location"),
                                            latitude: fix.coordinate.latitude,
                                            longitude: fix.coordinate.longitude), animated: true)
  }
}

final class MikshatMapWeatherHUD: UIButton {
  private let reading = MikshatStyle.label(size: 15, color: MikshatFieldAppearance.accent)
  private let arrow = UIImageView(image: UIImage(systemName: "arrow.up"))
  private let note = MikshatStyle.label(size: 11, color: .secondaryLabel)

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = .secondarySystemBackground
    layer.cornerRadius = 17
    layer.borderWidth = 1
    layer.borderColor = MikshatStyle.green.withAlphaComponent(0.2).cgColor
    accessibilityIdentifier = "map.weatherHUD"
    accessibilityLabel = L("mikshat_weather_hud")
    isAccessibilityElement = true
    arrow.tintColor = MikshatFieldAppearance.accent
    arrow.contentMode = .scaleAspectFit
    let row = UIStackView(arrangedSubviews: [arrow, reading])
    row.spacing = 5; row.alignment = .center
    let stack = UIStackView(arrangedSubviews: [row, note])
    stack.axis = .vertical; stack.spacing = 3; stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      arrow.widthAnchor.constraint(equalToConstant: 20), arrow.heightAnchor.constraint(equalToConstant: 20),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
    ])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func render(snapshot: MikshatWeatherSnapshot?, mapBearing: Double?, cached: Bool, locationUnavailable: Bool) {
    func value(_ x: Double?) -> String {
      guard let x, x.isFinite else { return "—" }
      let f = NumberFormatter(); f.maximumFractionDigits = 0; f.locale = .current
      return f.string(from: NSNumber(value: x)) ?? "—"
    }
    reading.text = "\(value(snapshot?.current.temperatureC))° • \(value(snapshot?.current.windSpeedKmh)) \(L("mikshat_kmh"))"
    let angle = MikshatFieldMath.windAngle(from: snapshot?.current.windDirectionDegrees, mapBearing: mapBearing)
    arrow.isHidden = angle == nil
    arrow.transform = CGAffineTransform(rotationAngle: CGFloat((angle ?? 0) * .pi / 180))
    note.text = L(locationUnavailable ? "mikshat_location_unavailable" : (cached ? "mikshat_field_cached" : "mikshat_current_location"))
    accessibilityValue = [reading.text, note.text, snapshot.map { DateFormatter.localizedString(from: $0.current.time, dateStyle: .short, timeStyle: .short) }]
      .compactMap { $0 }.joined(separator: ", ")
  }
}
