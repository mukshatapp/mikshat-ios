import UIKit

private final class MikshatRainPanelView: UIView {
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    subviews.contains { !$0.isHidden && $0.alpha > 0 && $0.point(inside: convert(point, to: $0), with: event) }
  }
}

/// A compact control panel over the real map. It never substitutes a decorative or synthetic map.
@MainActor
final class MikshatRainViewController: UIViewController {
  var onClose: (() -> Void)?
  private let onFrame: (MikshatRainFrame?) -> Void
  private let forecastClient: any MikshatWeatherForecastClient
  private let offlineStore: MikshatOfflineWeatherStore
  private let coordinate: () -> MikshatWeatherCoordinate?
  private let now: () -> Date
  private var work: Task<Void, Never>?
  private var playback: Timer?
  private var forecast = MikshatRainTimeline(frames: [])
  private var visibleFrames: [MikshatRainFrame] = []
  private var index = 0
  private var days: [Date] = []
  private var selectedDay = 0
  private var timeZone = TimeZone.current
  private var forecastSourceText = "Open-Meteo"
  private let dayStack = UIStackView()
  private let dayScroll = UIScrollView()
  private let status = UILabel()
  private let timestamp = UILabel()
  private let legend = UILabel()
  private let source = UILabel()
  private let slider = UISlider()
  private let play = UIButton(type: .system)

  init(forecastClient: any MikshatWeatherForecastClient = MikshatOpenMeteoForecastClient(),
       offlineStore: MikshatOfflineWeatherStore = .shared,
       coordinate: @escaping () -> MikshatWeatherCoordinate? = {
         guard let position = MikshatHeading.locationForSaving else { return nil }
         return .init(latitude: position.coordinate.latitude, longitude: position.coordinate.longitude)
       },
       now: @escaping () -> Date = { Date() },
       onFrame: @escaping (MikshatRainFrame?) -> Void) {
    self.forecastClient = forecastClient
    self.offlineStore = offlineStore
    self.coordinate = coordinate
    self.now = now
    self.onFrame = onFrame
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() { view = MikshatRainPanelView() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    view.accessibilityIdentifier = "mikshat.rain"
    let panel = UIScrollView()
    panel.backgroundColor = .secondarySystemBackground
    panel.layer.cornerRadius = 20
    panel.alwaysBounceVertical = true
    panel.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(panel)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    panel.addSubview(stack)
    let title = label("mikshat_rain_title", style: .headline)
    let close = UIButton(type: .system)
    close.setImage(UIImage(systemName: "xmark"), for: .normal)
    close.accessibilityLabel = L("close")
    close.accessibilityIdentifier = "mikshat.rain.close"
    close.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
    close.widthAnchor.constraint(equalToConstant: 44).isActive = true
    close.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let header = UIStackView(arrangedSubviews: [title, close])
    header.axis = .horizontal
    header.alignment = .center
    stack.addArrangedSubview(header)
    dayStack.axis = .horizontal
    dayStack.spacing = 8
    dayStack.translatesAutoresizingMaskIntoConstraints = false
    dayScroll.addSubview(dayStack)
    dayScroll.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let preferredHeight = panel.heightAnchor.constraint(equalTo: view.safeAreaLayoutGuide.heightAnchor, multiplier: 0.49)
    preferredHeight.priority = .defaultHigh
    NSLayoutConstraint.activate([
      dayStack.leadingAnchor.constraint(equalTo: dayScroll.contentLayoutGuide.leadingAnchor),
      dayStack.trailingAnchor.constraint(equalTo: dayScroll.contentLayoutGuide.trailingAnchor),
      dayStack.topAnchor.constraint(equalTo: dayScroll.contentLayoutGuide.topAnchor),
      dayStack.bottomAnchor.constraint(equalTo: dayScroll.contentLayoutGuide.bottomAnchor),
      dayStack.heightAnchor.constraint(equalTo: dayScroll.frameLayoutGuide.heightAnchor),
    ])
    dayScroll.isHidden = true
    stack.addArrangedSubview(dayScroll)
    for label in [status, timestamp, legend, source] {
      label.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      label.textColor = .label
      stack.addArrangedSubview(label)
    }
    status.accessibilityIdentifier = "mikshat.rain.status"
    timestamp.accessibilityIdentifier = "mikshat.rain.timestamp"
    legend.accessibilityIdentifier = "mikshat.rain.legend"
    source.accessibilityIdentifier = "mikshat.rain.source"
    slider.minimumValue = 0
    slider.maximumValue = 1
    slider.accessibilityIdentifier = "mikshat.rain.timeline"
    slider.accessibilityLabel = L("mikshat_rain_timeline")
    slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    slider.addTarget(self, action: #selector(scrubbed), for: .valueChanged)
    play.setImage(UIImage(systemName: "play.fill"), for: .normal)
    play.accessibilityIdentifier = "mikshat.rain.play"
    play.accessibilityLabel = L("mikshat_rain_play")
    play.widthAnchor.constraint(equalToConstant: 44).isActive = true
    play.heightAnchor.constraint(equalToConstant: 44).isActive = true
    play.addAction(UIAction { [weak self] _ in self?.togglePlayback() }, for: .touchUpInside)
    let controls = UIStackView(arrangedSubviews: [play, slider])
    controls.axis = .horizontal
    controls.alignment = .center
    controls.spacing = 8
    stack.addArrangedSubview(controls)
    NSLayoutConstraint.activate([
      panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      preferredHeight,
      panel.heightAnchor.constraint(lessThanOrEqualToConstant: 390),
      stack.leadingAnchor.constraint(equalTo: panel.contentLayoutGuide.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: panel.contentLayoutGuide.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: panel.contentLayoutGuide.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: panel.contentLayoutGuide.bottomAnchor, constant: -12),
      stack.widthAnchor.constraint(equalTo: panel.frameLayoutGuide.widthAnchor, constant: -28),
    ])
    loadFrames()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    work?.cancel()
    stopPlayback()
    onFrame(nil)
  }

  private func label(_ key: String, style: UIFont.TextStyle) -> UILabel {
    let label = UILabel()
    label.text = L(key)
    label.font = MikshatFont.preferredFont(forTextStyle: style)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    return label
  }

  private func loadFrames() {
    work?.cancel()
    stopPlayback()
    visibleFrames = []
    slider.isEnabled = false
    play.isEnabled = false
    status.text = L("mikshat_rain_loading")
    timestamp.text = nil
    legend.text = nil
    source.text = nil
    dayScroll.isHidden = true
    onFrame(nil)
    let requestedAt = now()
    work = Task { [weak self] in
      guard let self else { return }
      do {
        guard let coordinate = self.coordinate(), coordinate.isValid else {
          throw MikshatRainError.locationUnavailable
        }
        var forecasts: [MikshatWeatherForecast] = []
        if let saved = await self.offlineStore.lookup(at: coordinate, time: requestedAt) {
          forecasts = saved.pack.nodes
          let formatter = DateFormatter()
          formatter.dateStyle = .medium
          formatter.timeStyle = .short
          self.forecastSourceText = "Open-Meteo · \(L("mikshat_rain_saved")) \(formatter.string(from: saved.pack.updatedAt))"
        } else {
          self.forecastSourceText = "Open-Meteo"
          let longitudeStep = 0.09 / max(0.2, cos(coordinate.latitude * .pi / 180))
          let nodes = (-1...1).flatMap { row in (-1...1).map { column in
            MikshatWeatherCoordinate(latitude: coordinate.latitude + Double(row) * 0.09,
                                      longitude: coordinate.longitude + Double(column) * longitudeStep)
          } }.filter(\.isValid)
          // A bounded local forecast grid, not national radar coverage.
          for node in nodes {
            try Task.checkCancellation()
            forecasts.append(try await self.forecastClient.fetch(for: node, now: self.now()))
          }
        }
        try Task.checkCancellation()
        self.timeZone = forecasts.first?.timeZone ?? .current
        self.forecast = MikshatRainTimeline.forecast(forecasts, now: self.now())
        guard !self.forecast.frames.isEmpty else { throw MikshatRainError.unavailable }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = self.timeZone
        self.days = Array(Set(self.forecast.frames.map { calendar.startOfDay(for: $0.intervalStart) })).sorted()
        self.selectedDay = 0
        self.buildDayButtons()
        self.dayScroll.isHidden = false
        self.selectDay(0)
      } catch is CancellationError { }
      catch {
        if Task.isCancelled { return }
        self.visibleFrames = []
        self.status.text = L(error as? MikshatRainError == .locationUnavailable ? "mikshat_rain_location_needed" :
                               "mikshat_rain_forecast_unavailable")
        self.slider.isEnabled = false
        self.play.isEnabled = false
        self.onFrame(nil)
      }
    }
  }

  private func buildDayButtons() {
    dayStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let formatter = DateFormatter()
    formatter.timeZone = timeZone
    formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
    for (index, date) in days.enumerated() {
      let button = UIButton(type: .system)
      button.setTitle(formatter.string(from: date), for: .normal)
      button.titleLabel?.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      button.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
      button.layer.cornerRadius = 8
      button.accessibilityIdentifier = "mikshat.rain.day.\(index)"
      button.addAction(UIAction { [weak self] _ in self?.selectDay(index) }, for: .touchUpInside)
      dayStack.addArrangedSubview(button)
    }
  }

  private func selectDay(_ index: Int) {
    guard days.indices.contains(index) else { return }
    stopPlayback()
    selectedDay = index
    visibleFrames = forecast.frames(on: days[index], timeZone: timeZone)
    self.index = 0
    for (position, view) in dayStack.arrangedSubviews.enumerated() {
      view.backgroundColor = position == index ? MikshatStyle.green.withAlphaComponent(0.15) : .clear
      view.accessibilityTraits = position == index ? [.button, .selected] : .button
    }
    status.text = L(visibleFrames.isEmpty ? "mikshat_rain_forecast_unavailable" : "mikshat_rain_forecast_note")
    source.text = forecastSourceText
    showFrame()
  }

  @objc private func scrubbed() {
    stopPlayback()
    index = Int(slider.value.rounded())
    showFrame()
  }

  private func showFrame() {
    guard visibleFrames.indices.contains(index) else {
      timestamp.text = nil
      legend.text = nil
      slider.isEnabled = false
      play.isEnabled = false
      onFrame(nil)
      return
    }
    let frame = visibleFrames[index]
    slider.maximumValue = Float(max(1, visibleFrames.count - 1))
    slider.value = Float(index)
    slider.isEnabled = visibleFrames.count > 1
    play.isEnabled = visibleFrames.count > 1
    let formatter = DateFormatter()
    formatter.timeZone = timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    timestamp.text = "\(formatter.string(from: frame.intervalStart)) – \(formatter.string(from: frame.intervalEnd))"
    slider.accessibilityValue = timestamp.text
    legend.text = L("mikshat_rain_amount_legend")
    onFrame(frame)
  }

  private func togglePlayback() {
    guard visibleFrames.count > 1 else { return }
    if playback != nil { stopPlayback(); return }
    play.setImage(UIImage(systemName: "pause.fill"), for: .normal)
    play.accessibilityLabel = L("mikshat_rain_pause")
    playback = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
      guard let self, !self.visibleFrames.isEmpty else { return }
      self.index = (self.index + 1) % self.visibleFrames.count
      self.showFrame()
    }
  }

  private func stopPlayback() {
    playback?.invalidate()
    playback = nil
    play.setImage(UIImage(systemName: "play.fill"), for: .normal)
    play.accessibilityLabel = L("mikshat_rain_play")
  }

  private func close() {
    work?.cancel()
    stopPlayback()
    onFrame(nil)
    if let onClose { onClose() } else { dismiss(animated: true) }
  }
}
