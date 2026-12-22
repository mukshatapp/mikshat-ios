import UIKit

@MainActor
final class MikshatOfflineWeatherViewController: MWMTableViewController {
  typealias RegionSelector = (UIViewController, @escaping (MikshatWeatherRegionBounds, String) -> Void) -> Void

  private let store: MikshatOfflineWeatherStore
  private let selectRegion: RegionSelector?
  private var packs = [MikshatOfflineWeatherPack]()
  private var sizes = [UUID: Int]()
  private var work: Task<Void, Never>?
  private var downloadID: UUID?
  private var progressAlert: UIAlertController?

  init(store: MikshatOfflineWeatherStore = .shared, selectRegion: RegionSelector? = nil) {
    self.store = store
    self.selectRegion = selectRegion
    super.init(style: .insetGrouped)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { work?.cancel() }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = L("mikshat_offline_weather_title")
    view.tintColor = UIColor(red: 0.08, green: 0.32, blue: 0.26, alpha: 1)
    tableView.accessibilityIdentifier = "offlineWeather.packs"
    tableView.sectionFooterHeight = UITableView.automaticDimension
    tableView.estimatedSectionFooterHeight = 160
    navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addRegion))
    navigationItem.rightBarButtonItem?.accessibilityLabel = L("mikshat_offline_weather_add")
    navigationItem.rightBarButtonItem?.isEnabled = selectRegion != nil
    reloadPacks()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    reloadPacks()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
      if downloadID != nil { cancelDownload() }
    }
  }

  override func numberOfSections(in tableView: UITableView) -> Int { 1 }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { max(1, packs.count) }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    cell.textLabel?.font = MikshatFont.preferredFont(forTextStyle: .headline)
    cell.detailTextLabel?.font = MikshatFont.preferredFont(forTextStyle: .caption1)
    cell.textLabel?.adjustsFontForContentSizeCategory = true
    cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
    cell.detailTextLabel?.numberOfLines = 0
    guard !packs.isEmpty else {
      cell.textLabel?.text = L("mikshat_offline_weather_empty")
      cell.detailTextLabel?.text = L("mikshat_offline_weather_empty_detail")
      cell.selectionStyle = .none
      return cell
    }
    let pack = packs[indexPath.row]
    cell.textLabel?.text = pack.name
    let bytes = ByteCountFormatter.string(fromByteCount: Int64(sizes[pack.id] ?? 0), countStyle: .file)
    let end = pack.coverageEnd.map { dateText($0, zone: pack.nodes.first?.timeZone) } ?? "—"
    let update = dateText(pack.updatedAt, zone: pack.nodes.first?.timeZone)
    cell.detailTextLabel?.text = String(format: L("mikshat_offline_weather_pack_summary"), bytes, update, end) +
      (pack.isExpired() ? "\n" + L("mikshat_offline_weather_expired") : "")
    cell.accessoryType = .disclosureIndicator
    cell.accessibilityIdentifier = "offlineWeather.pack.\(pack.id.uuidString)"
    return cell
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    offlineWeatherSectionText(L("mikshat_offline_weather_footer") + "\nOpen-Meteo · CC BY 4.0")
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard packs.indices.contains(indexPath.row) else { return }
    let pack = packs[indexPath.row]
    let alert = UIAlertController(title: pack.name, message: L("mikshat_offline_weather_saved_forecast"), preferredStyle: .actionSheet)
    alert.addAction(UIAlertAction(title: L("mikshat_offline_weather_view"), style: .default) { [weak self] _ in
      self?.navigationController?.pushViewController(MikshatOfflineWeatherDetailViewController(pack: pack), animated: true)
    })
    alert.addAction(UIAlertAction(title: L("mikshat_offline_weather_update"), style: .default) { [weak self] _ in
      self?.confirmDownload(bounds: pack.bounds, name: pack.name, replacing: pack.id)
    })
    alert.addAction(UIAlertAction(title: L("mikshat_offline_weather_delete"), style: .destructive) { [weak self] _ in
      self?.confirmDelete(pack)
    })
    alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    if let popover = alert.popoverPresentationController {
      popover.sourceView = tableView
      popover.sourceRect = tableView.rectForRow(at: indexPath)
    }
    present(alert, animated: true)
  }

  @objc private func addRegion() {
    selectRegion?(self) { [weak self] bounds, name in self?.confirmDownload(bounds: bounds, name: name, replacing: nil) }
  }

  private func confirmDownload(bounds: MikshatWeatherRegionBounds, name: String, replacing: UUID?) {
    do {
      let estimate = try MikshatOfflineWeatherEstimate(bounds: bounds)
      let bytes = ByteCountFormatter.string(fromByteCount: Int64(estimate.estimatedBytes), countStyle: .file)
      let spacing = NumberFormatter.localizedString(from: NSNumber(value: estimate.maximumGridSpacingMeters / 1000), number: .decimal)
      let message = String(format: L("mikshat_offline_weather_estimate"), bytes, spacing)
      let alert = UIAlertController(title: L("mikshat_offline_weather_add"), message: message, preferredStyle: .alert)
      alert.addTextField { field in
        field.text = name
        field.placeholder = L("mikshat_offline_weather_region_name")
        field.font = MikshatFont.preferredFont(forTextStyle: .body)
        field.accessibilityIdentifier = "offlineWeather.regionName"
      }
      alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
      alert.addAction(UIAlertAction(title: L(replacing == nil ? "mikshat_offline_weather_download" : "mikshat_offline_weather_update"), style: .default) { [weak self, weak alert] _ in
        self?.startDownload(name: alert?.textFields?.first?.text ?? name, bounds: bounds, replacing: replacing)
      })
      present(alert, animated: true)
    } catch { showError(error) }
  }

  private func startDownload(name: String, bounds: MikshatWeatherRegionBounds, replacing: UUID?) {
    guard downloadID == nil else { return }
    let id = UUID()
    downloadID = id
    navigationItem.rightBarButtonItem?.isEnabled = false
    let alert = UIAlertController(title: L("mikshat_offline_weather_downloading"), message: "\n", preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel) { [weak self] _ in self?.cancelDownload() })
    progressAlert = alert
    present(alert, animated: true)
    work = Task { [weak self] in
      guard let self else { return }
      do {
        _ = try await self.store.download(name: name, bounds: bounds, replacingID: replacing) { [weak self] progress in
          Task { @MainActor [weak self] in
            guard let self, self.downloadID == id else { return }
            self.progressAlert?.message = String(format: L("mikshat_offline_weather_progress"), progress.completed, progress.total)
          }
        }
        guard self.downloadID == id else { return }
        self.finishDownload()
      } catch {
        guard self.downloadID == id else { return }
        self.finishDownload { [weak self] in if !(error is CancellationError) { self?.showError(error) } }
      }
    }
  }

  private func cancelDownload() {
    work?.cancel()
    downloadID = nil
    progressAlert = nil
    navigationItem.rightBarButtonItem?.isEnabled = selectRegion != nil
    reloadPacks()
  }

  private func finishDownload(completion: (() -> Void)? = nil) {
    downloadID = nil
    navigationItem.rightBarButtonItem?.isEnabled = selectRegion != nil
    let alert = progressAlert
    progressAlert = nil
    reloadPacks()
    if let alert, alert.presentingViewController != nil { alert.dismiss(animated: true, completion: completion) }
    else { completion?() }
  }

  private func confirmDelete(_ pack: MikshatOfflineWeatherPack) {
    let alert = UIAlertController(title: L("mikshat_offline_weather_delete"), message: pack.name, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    alert.addAction(UIAlertAction(title: L("mikshat_offline_weather_delete"), style: .destructive) { [weak self] _ in
      guard let self else { return }
      Task {
        do { try await self.store.delete(id: pack.id); self.reloadPacks() }
        catch { self.showError(error) }
      }
    })
    present(alert, animated: true)
  }

  private func reloadPacks() {
    Task { [weak self] in
      guard let self else { return }
      let packs = await self.store.list()
      var sizes = [UUID: Int]()
      for pack in packs { sizes[pack.id] = await self.store.storedBytes(for: pack.id) }
      self.packs = packs
      self.sizes = sizes
      self.tableView.reloadData()
    }
  }

  private func showError(_ error: Error) {
    let key: String
    switch error {
    case MikshatOfflineWeatherError.invalidRegion: key = "mikshat_offline_weather_invalid_region"
    case MikshatOfflineWeatherError.regionTooLarge: key = "mikshat_offline_weather_region_limit"
    case MikshatOfflineWeatherError.invalidName: key = "mikshat_offline_weather_invalid_name"
    case MikshatOfflineWeatherError.storageLimit: key = "mikshat_offline_weather_storage_limit"
    case MikshatOfflineWeatherError.downloadInProgress: key = "mikshat_offline_weather_busy"
    case MikshatWeatherError.rateLimited: key = "mikshat_offline_weather_rate_limit"
    default: key = "mikshat_offline_weather_failed"
    }
    let alert = UIAlertController(title: L("mikshat_offline_weather_title"), message: L(key), preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: L("ok"), style: .default))
    present(alert, animated: true)
  }

  private func dateText(_ date: Date, zone: TimeZone?) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.timeZone = zone
    return formatter.string(from: date)
  }
}

/// Opens saved data without requesting the network or silently replacing the selected package.
@MainActor
private final class MikshatOfflineWeatherDetailViewController: MWMTableViewController {
  private let pack: MikshatOfflineWeatherPack
  private let forecast: MikshatWeatherForecast?

  init(pack: MikshatOfflineWeatherPack) {
    self.pack = pack
    forecast = pack.nodes.min { $0.coordinate.distance(to: pack.bounds.center) < $1.coordinate.distance(to: pack.bounds.center) }
    super.init(style: .insetGrouped)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = pack.name
    tableView.accessibilityIdentifier = "offlineWeather.hours"
    tableView.sectionHeaderHeight = UITableView.automaticDimension
    tableView.sectionFooterHeight = UITableView.automaticDimension
    tableView.estimatedSectionHeaderHeight = 90
    tableView.estimatedSectionFooterHeight = 90
  }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { forecast?.hours.count ?? 0 }
  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    offlineWeatherSectionText(L("mikshat_offline_weather_detail_header") +
      (pack.isExpired() ? "\n" + L("mikshat_offline_weather_expired") : ""))
  }
  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    offlineWeatherSectionText(L("mikshat_offline_weather_rain_interval") + "\nOpen-Meteo · CC BY 4.0")
  }
  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    guard let forecast else { return cell }
    let hour = forecast.hours[indexPath.row]
    let date = DateFormatter()
    date.timeZone = forecast.timeZone
    date.dateStyle = .medium
    date.timeStyle = .short
    let condition = L(MikshatWeatherCondition(code: hour.sample.weatherCode, isDay: hour.sample.isDay).localizationKey)
    cell.textLabel?.text = date.string(from: hour.time) + " · " + condition
    cell.detailTextLabel?.text = String(format: L("mikshat_offline_weather_hour"), value(hour.sample.temperatureC),
      value(hour.sample.windSpeedKmh), value(hour.precipitationMm), value(hour.precipitationProbabilityPercent))
    cell.imageView?.image = UIImage(systemName: MikshatWeatherCondition(code: hour.sample.weatherCode, isDay: hour.sample.isDay).symbolName)
    cell.textLabel?.font = MikshatFont.preferredFont(forTextStyle: .body)
    cell.detailTextLabel?.font = MikshatFont.preferredFont(forTextStyle: .caption1)
    cell.textLabel?.numberOfLines = 0
    cell.detailTextLabel?.numberOfLines = 0
    cell.textLabel?.adjustsFontForContentSizeCategory = true
    cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
    cell.selectionStyle = .none
    return cell
  }
  private func value(_ value: Double?) -> String {
    guard let value else { return "—" }
    let formatter = NumberFormatter()
    formatter.maximumFractionDigits = 1
    return formatter.string(from: NSNumber(value: value)) ?? "—"
  }
}

@MainActor
private func offlineWeatherSectionText(_ text: String) -> UIView {
  let container = UIView()
  let label = UILabel()
  label.text = text
  label.font = MikshatFont.preferredFont(forTextStyle: .footnote)
  label.adjustsFontForContentSizeCategory = true
  label.textColor = .secondaryLabel
  label.numberOfLines = 0
  label.translatesAutoresizingMaskIntoConstraints = false
  container.addSubview(label)
  NSLayoutConstraint.activate([
    label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
    label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
    label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
    label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
  ])
  return container
}
