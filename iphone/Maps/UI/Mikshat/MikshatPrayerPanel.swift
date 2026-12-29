import CoreLocation
import UIKit

final class MikshatPrayerPanel: UIStackView {
  private let dateLabel = MikshatStyle.label(size: 16, color: MikshatFieldAppearance.accent)
  private let nextLabel = MikshatStyle.label(size: 18, color: MikshatFieldAppearance.accent)
  private let sourceLabel = MikshatStyle.label(size: 12, color: .secondaryLabel)
  private var times: [UILabel] = []
  private var calendar: MikshatUmmAlQuraCalendar?
  private var calendarTask: Task<Void, Never>?
  private var syncTask: Task<Void, Never>?
  private var requestID = UUID()
  private var scheduleKey = ""
  private var today: MikshatLocalPrayers?
  private var tomorrow: MikshatLocalPrayers?
  private var lastLocation: CLLocation?
  private var override: (date: String, value: MikshatHijriDate)?
  private let prayerKeys = ["mikshat_prayer_fajr", "mikshat_prayer_dhuhr", "mikshat_prayer_asr", "mikshat_prayer_maghrib", "mikshat_prayer_isha"]

  init() {
    super.init(frame: .zero)
    axis = .vertical; spacing = 8
    backgroundColor = .secondarySystemBackground
    layer.cornerRadius = 18
    isLayoutMarginsRelativeArrangement = true
    layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    accessibilityIdentifier = "mikshat.qibla.prayers"
    dateLabel.accessibilityIdentifier = "mikshat.qibla.date"
    nextLabel.accessibilityIdentifier = "mikshat.qibla.nextPrayer"
    addArrangedSubview(dateLabel)
    addArrangedSubview(nextLabel)
    for key in prayerKeys {
      let name = MikshatStyle.label(L(key), size: 17, color: MikshatFieldAppearance.accent)
      let time = MikshatStyle.label("—", size: 17, color: MikshatFieldAppearance.accent)
      time.accessibilityIdentifier = key + ".time"
      time.semanticContentAttribute = .forceLeftToRight
      let row = UIStackView(arrangedSubviews: [name, time])
      row.distribution = .fillEqually; row.spacing = 10
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      addArrangedSubview(row); times.append(time)
    }
    let sync = MikshatStyle.button(L("mikshat_hijri_refresh"), symbol: "arrow.clockwise") { [weak self] in self?.synchronize() }
    sync.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    sync.accessibilityIdentifier = "mikshat.qibla.hijriRefresh"
    addArrangedSubview(sync)
    sourceLabel.text = L("mikshat_prayer_local_notice")
    addArrangedSubview(sourceLabel)
    calendarTask = Task { [weak self] in
      let value = await Task.detached(priority: .utility) { () -> MikshatUmmAlQuraCalendar? in
        guard let url = Bundle.main.url(forResource: "umalqura-months", withExtension: "csv", subdirectory: "Prayer"),
              let csv = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return try? MikshatUmmAlQuraCalendar(csv: csv)
      }.value
      guard !Task.isCancelled, let self else { return }
      self.calendar = value
      self.update(location: self.lastLocation)
    }
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  deinit { calendarTask?.cancel(); syncTask?.cancel() }
  func stop() { requestID = UUID(); syncTask?.cancel(); syncTask = nil }

  private func civilKey(_ now: Date = Date()) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian); f.timeZone = .current; f.dateFormat = "dd-MM-yyyy"
    return f.string(from: now)
  }

  func update(location: CLLocation?, now: Date = Date()) {
    lastLocation = location
    var civil = Calendar(identifier: .gregorian); civil.timeZone = .current
    let components = civil.dateComponents([.year, .month, .day], from: now)
    let date = civilKey(now)
    let formatter = DateFormatter(); formatter.calendar = civil; formatter.timeZone = .current
    formatter.dateStyle = .medium; formatter.timeStyle = .none
    let gregorian = formatter.string(from: now)
    let hijri = override.flatMap { $0.date == date ? $0.value : nil } ?? calendar.flatMap {
      $0.date(year: components.year!, month: components.month!, day: components.day!)
    }
    let hijriText = hijri.map { String(format: L("mikshat_hijri_format"), $0.day, L("mikshat_hijri_month_\($0.month)"), $0.year) }
      ?? L("mikshat_field_unavailable")
    dateLabel.text = gregorian + "\n" + hijriText
    guard let location, MikshatHeading.isFresh(location), let calendar else {
      today = nil; tomorrow = nil; scheduleKey = ""
      nextLabel.text = L("mikshat_location_unavailable")
      times.forEach { $0.text = "—" }
      return
    }
    let key = "\(date)|\(TimeZone.current.identifier)|\(location.coordinate.latitude)|\(location.coordinate.longitude)"
    if scheduleKey != key {
      scheduleKey = key
      today = try? MikshatLocalPrayers(year: components.year!, month: components.month!, day: components.day!,
                                      latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, calendar: calendar)
      if let nextDate = civil.date(byAdding: .day, value: 1, to: now) {
        let c = civil.dateComponents([.year, .month, .day], from: nextDate)
        tomorrow = try? MikshatLocalPrayers(year: c.year!, month: c.month!, day: c.day!,
                                           latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, calendar: calendar)
      } else { tomorrow = nil }
    }
    guard let today else {
      nextLabel.text = L("mikshat_field_unavailable"); times.forEach { $0.text = "—" }; return
    }
    let timeFormatter = DateFormatter(); timeFormatter.timeZone = .current; timeFormatter.timeStyle = .short
    for (label, time) in zip(times, today.times) { label.text = timeFormatter.string(from: time) }
    let index = MikshatLocalPrayers.next(in: today.times, now: now)
    let nextTime = index.map { today.times[$0] } ?? tomorrow?.times.first
    guard let nextTime, nextTime > now else { nextLabel.text = L("mikshat_field_unavailable"); return }
    let remaining = Int(ceil(nextTime.timeIntervalSince(now)))
    let countdown = String(format: "%02d:%02d:%02d", remaining / 3600, remaining / 60 % 60, remaining % 60)
    let prayer = index.map { L(prayerKeys[$0]) } ?? L("mikshat_prayer_fajr_tomorrow")
    nextLabel.text = prayer + " • " + timeFormatter.string(from: nextTime) + "\n" + countdown
  }

  private func synchronize() {
    syncTask?.cancel()
    let date = civilKey(), id = UUID(); requestID = id
    syncTask = Task { [weak self] in
      do {
        let value = try await MikshatHijriSynchronization.fetch(date: date)
        guard !Task.isCancelled, let self, self.requestID == id, self.civilKey() == date else { return }
        self.override = (date, value)
        self.sourceLabel.text = L("mikshat_hijri_synced") + "\n" + L("mikshat_prayer_local_notice")
        self.update(location: self.lastLocation)
      } catch {
        guard !Task.isCancelled, let self, self.requestID == id else { return }
        self.sourceLabel.text = L("mikshat_hijri_sync_failed") + "\n" + L("mikshat_prayer_local_notice")
      }
    }
  }
}
