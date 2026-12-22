import UIKit

final class MikshatPrayerTimesView: UIStackView {
  static let methodPreference = "mikshat_prayer_calculation_method"
  var presentMethodPicker: ((UIAlertController) -> Void)?

  private let nextLabel = MikshatStyle.label(size: 16, color: .white)
  private let countdown = MikshatStyle.label(size: 24, color: MikshatStyle.gold)
  private let source = MikshatStyle.label(size: 12, color: .white)
  private let methodButton = UIButton(type: .system)
  private let todayButton = UIButton(type: .system)
  private let table = UIStackView()
  private var rows: [(MikshatPrayer, UILabel)] = []
  private var method: MikshatPrayerMethod {
    MikshatPrayerMethod(rawValue: UserDefaults.standard.string(forKey: Self.methodPreference) ?? "") ?? .ummAlQura
  }
  private var expanded = false
  private var calculationKey = ""
  private var calculatedDay: MikshatPrayerDay?
  private var tomorrowFajr: MikshatPrayerTime?
  private var lastPosition: (latitude: Double, longitude: Double, cached: Bool)?
  private var lastRenderedSecond: Int?

  init() {
    super.init(frame: .zero)
    axis = .vertical
    spacing = 6
    isLayoutMarginsRelativeArrangement = true
    layoutMargins = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    layer.cornerRadius = 16
    layer.borderWidth = 1
    layer.borderColor = MikshatStyle.gold.withAlphaComponent(0.7).cgColor
    backgroundColor = UIColor.white.withAlphaComponent(0.06)
    accessibilityIdentifier = "mikshat.qibla.prayers"
    nextLabel.accessibilityIdentifier = "mikshat.qibla.nextPrayer"
    countdown.accessibilityIdentifier = "mikshat.qibla.prayerCountdown"
    countdown.semanticContentAttribute = .forceLeftToRight
    countdown.font = UIFontMetrics.default.scaledFont(for: MikshatFont.monospacedDigits(ofSize: 24, weight: .medium))
    source.accessibilityIdentifier = "mikshat.qibla.prayerSource"
    source.textColor = UIColor.white.withAlphaComponent(0.8)
    addArrangedSubview(nextLabel)
    addArrangedSubview(countdown)
    configure(todayButton, title: L("mikshat_prayer_today"), symbol: "chevron.down")
    todayButton.accessibilityIdentifier = "mikshat.qibla.prayerToday"
    todayButton.addAction(UIAction { [weak self] _ in self?.toggleTable() }, for: .touchUpInside)
    addArrangedSubview(todayButton)
    table.axis = .vertical
    table.spacing = 6
    table.isHidden = true
    table.accessibilityIdentifier = "mikshat.qibla.prayerTable"
    for prayer in MikshatPrayer.allCases {
      let label = MikshatStyle.label(size: 15, color: .white)
      label.accessibilityIdentifier = "mikshat.qibla.prayer." + prayer.rawValue
      rows.append((prayer, label))
      table.addArrangedSubview(label)
    }
    addArrangedSubview(table)
    configure(methodButton, title: L(method.localizationKey), symbol: "slider.horizontal.3")
    methodButton.accessibilityIdentifier = "mikshat.qibla.prayerMethod"
    methodButton.addAction(UIAction { [weak self] _ in self?.chooseMethod() }, for: .touchUpInside)
    addArrangedSubview(methodButton)
    addArrangedSubview(source)
    update(latitude: nil, longitude: nil, isCached: false)
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func update(latitude: Double?, longitude: Double?, isCached: Bool, now: Date = Date()) {
    lastPosition = latitude.flatMap { lat in longitude.map { (lat, $0, isCached) } }
    guard let position = lastPosition else {
      calculatedDay = nil
      tomorrowFajr = nil
      calculationKey = ""
      nextLabel.text = L("mikshat_prayer_location_required")
      countdown.text = "—"
      source.text = L("mikshat_prayer_calculated_notice")
      rows.forEach { prayer, label in label.text = L(prayer.localizationKey) + "  —" }
      return
    }
    let zone = TimeZone.autoupdatingCurrent
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let day = calendar.dateComponents([.year, .month, .day], from: now)
    // Five decimal places are below the accuracy of a normal GPS fix. Cache the
    // astronomical calculation, but always derive countdown from the real clock.
    let key = String(format: "%.5f,%.5f", position.latitude, position.longitude) + "|\(day)|\(zone.identifier)|\(zone.secondsFromGMT(for: now))|\(method.rawValue)"
    if key != calculationKey {
      calculationKey = key
      calculatedDay = MikshatPrayerCalculator.day(containing: now, latitude: position.latitude,
                                                longitude: position.longitude, timeZone: zone, method: method)
      tomorrowFajr = calendar.date(byAdding: .day, value: 1, to: now).flatMap {
        MikshatPrayerCalculator.day(containing: $0, latitude: position.latitude,
                                   longitude: position.longitude, timeZone: zone, method: method)?.times.first { $0.prayer == .fajr }
      }
      lastRenderedSecond = nil
    }
    let second = Int(now.timeIntervalSince1970)
    guard lastRenderedSecond != second else { return }
    lastRenderedSecond = second
    let formatter = DateFormatter()
    formatter.timeZone = zone
    formatter.timeStyle = .short
    let upcoming = calculatedDay?.times.first { $0.date > now } ?? tomorrowFajr.flatMap { $0.date > now ? $0 : nil }
    if let upcoming {
      nextLabel.text = String(format: L("mikshat_prayer_next_format"), L(upcoming.prayer.localizationKey), formatter.string(from: upcoming.date))
      let seconds = max(0, Int(ceil(upcoming.date.timeIntervalSince(now))))
      countdown.text = String(format: "%02d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
      countdown.accessibilityLabel = String(format: L("mikshat_prayer_countdown_format"), L(upcoming.prayer.localizationKey), seconds / 3_600, seconds / 60 % 60)
    } else {
      nextLabel.text = L("mikshat_prayer_solar_unavailable")
      countdown.text = "—"
      countdown.accessibilityLabel = L("mikshat_prayer_solar_unavailable")
    }
    for (prayer, label) in rows {
      let time = calculatedDay?.times.first { $0.prayer == prayer }
      label.text = L(prayer.localizationKey) + "  " + (time.map { formatter.string(from: $0.date) } ?? "—")
      label.textColor = prayer == upcoming?.prayer && time?.date == upcoming?.date ? MikshatStyle.gold : .white
    }
    source.text = L("mikshat_prayer_calculated_notice") + " • " + zone.identifier +
      (isCached ? "\n" + L("mikshat_cached_location") : "")
    methodButton.configuration?.title = L(method.localizationKey)
  }

  private func configure(_ button: UIButton, title: String, symbol: String) {
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.image = UIImage(systemName: symbol)
    configuration.imagePadding = 8
    configuration.baseForegroundColor = MikshatStyle.gold
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var attributes = incoming
      attributes.font = MikshatFont.preferredFont(forTextStyle: .caption1)
      return attributes
    }
    button.configuration = configuration
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    button.titleLabel?.numberOfLines = 0
  }

  private func toggleTable() {
    expanded.toggle()
    table.isHidden = !expanded
    todayButton.configuration?.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
    todayButton.accessibilityValue = L(expanded ? "mikshat_prayer_expanded" : "mikshat_prayer_collapsed")
    UIAccessibility.post(notification: .layoutChanged, argument: todayButton)
  }

  private func chooseMethod() {
    let picker = UIAlertController(title: L("mikshat_prayer_method_title"), message: L("mikshat_prayer_calculated_notice"), preferredStyle: .actionSheet)
    for choice in MikshatPrayerMethod.allCases {
      picker.addAction(UIAlertAction(title: L(choice.localizationKey), style: .default) { [weak self] _ in
        UserDefaults.standard.set(choice.rawValue, forKey: Self.methodPreference)
        guard let self else { return }
        self.lastRenderedSecond = nil
        self.calculationKey = ""
        self.update(latitude: self.lastPosition?.latitude, longitude: self.lastPosition?.longitude, isCached: self.lastPosition?.cached ?? false)
      })
    }
    picker.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    picker.popoverPresentationController?.sourceView = methodButton
    picker.popoverPresentationController?.sourceRect = methodButton.bounds
    presentMethodPicker?(picker)
  }
}
