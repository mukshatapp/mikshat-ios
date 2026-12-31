import CoreLocation
import UIKit

@MainActor
enum MikshatFieldMenu {
  struct Entry {
    let key: String
    let title: String
    let symbol: String
    var toggle: Bool { ["spring", "water", "recent", "historical", "weather"].contains(key) }
  }
  static let entries: [Entry] = [
    .init(key: "compass", title: "mikshat_heading", symbol: "safari"),
    .init(key: "qibla", title: "mikshat_qibla_prayers", symbol: "location.north.circle"),
    .init(key: "spring", title: "mikshat_spring_places", symbol: "leaf"),
    .init(key: "source", title: "mikshat_spring_source", symbol: "info.circle"),
    .init(key: "downloads", title: "mikshat_spring_downloads", symbol: "arrow.down.circle"),
    .init(key: "water", title: "mikshat_water_layers", symbol: "drop"),
    .init(key: "recent", title: "mikshat_water_recent", symbol: "water.waves"),
    .init(key: "historical", title: "mikshat_water_historical", symbol: "clock.arrow.circlepath"),
    .init(key: "satellite", title: "mikshat_field_satellite", symbol: "globe"),
    .init(key: "search", title: "mikshat_field_search", symbol: "magnifyingglass"),
    .init(key: "weather", title: "mikshat_weather_hud", symbol: "wind"),
  ]

  static func open(_ key: String) {
    guard let map = MapViewController.shared() else { return }
    let present = {
      guard map.presentedViewController == nil else { return }
      if key == "satellite" { MikshatSatelliteController.shared.toggleFromMenu(); return }
      if key == "compass" || key == "qibla" {
        let vc = MikshatCompassViewController(target: nil,
                                              name: L(key == "qibla" ? "mikshat_qibla_prayers" : "mikshat_heading"),
                                              general: key == "compass")
        vc.modalPresentationStyle = .fullScreen; map.present(vc, animated: true)
      } else {
        let mode: MikshatFieldViewController.Mode = key == "downloads" ? .downloads : (key == "search" ? .search : .source)
        let vc = MikshatFieldViewController(mode: mode)
        map.present(UINavigationController(rootViewController: vc), animated: true)
      }
    }
    if let shown = map.presentedViewController {
      if shown.isBeingDismissed, let transition = shown.transitionCoordinator {
        transition.animate(alongsideTransition: nil) { _ in present() }
      } else if shown is BottomMenuViewController { shown.dismiss(animated: true, completion: present) }
    } else { present() }
  }
}

final class MikshatFieldViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  enum Mode { case source, downloads, search }
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let mode: Mode
  private var catalogue: MikshatSpringCatalogue?
  private var status = L("mikshat_seasonal_waiting")
  private var sourceTask: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  private var downloadTasks: [String: Task<Void, Never>] = [:]
  private var savedStates: [String: String] = [:]
  private var errorText: String?
  private var fromMap = false
  private var radius = 50
  private var strength = 1
  private var areaLimit = 0
  private var springResults: [MikshatSpringHit] = []
  private var showingSpring = false
  private var waterResults: [MikshatWaterSearch.Hit] = []
  private var searchStatus = ""

  init(mode: Mode) { self.mode = mode; super.init(nibName: nil, bundle: nil) }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = L(mode == .downloads ? "mikshat_spring_downloads" : (mode == .search ? "mikshat_field_search" : "mikshat_spring_source"))
    view.backgroundColor = .systemGroupedBackground; view.tintColor = MikshatFieldAppearance.accent
    tableView.dataSource = self; tableView.delegate = self
    tableView.backgroundColor = .systemGroupedBackground
    tableView.rowHeight = UITableView.automaticDimension; tableView.estimatedRowHeight = 70
    tableView.accessibilityIdentifier = "mikshat.field.\(mode)"
    let titleLabel = UILabel()
    titleLabel.text = title; titleLabel.font = .preferredFont(forTextStyle: .title2)
    titleLabel.adjustsFontForContentSizeCategory = true; titleLabel.numberOfLines = 0
    titleLabel.textAlignment = .center; titleLabel.accessibilityTraits.insert(.header)
    let header = UIStackView(arrangedSubviews: [
      headerButton(symbol: "xmark", label: "close", identifier: "close", action: #selector(close)),
      titleLabel,
      headerButton(symbol: "arrow.clockwise", label: "refresh", identifier: "refresh", action: #selector(refreshSource)),
    ])
    header.alignment = .center; header.spacing = 8
    header.translatesAutoresizingMaskIntoConstraints = false
    tableView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header); view.addSubview(tableView)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    navigationController?.setNavigationBarHidden(true, animated: false)
    readSource()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setNavigationBarHidden(true, animated: false)
  }

  private func headerButton(symbol: String, label: String, identifier: String, action: Selector) -> UIButton {
    let button = UIButton(type: .system)
    var configuration = UIButton.Configuration.plain()
    configuration.image = UIImage(systemName: symbol)
    configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    configuration.baseForegroundColor = MikshatFieldAppearance.accent
    button.configuration = configuration
    button.accessibilityLabel = L(label)
    button.accessibilityIdentifier = "mikshat.field." + identifier
    button.addTarget(self, action: action, for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: 44),
      button.heightAnchor.constraint(equalToConstant: 44),
    ])
    return button
  }
  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    sourceTask?.cancel(); searchTask?.cancel()
    for (id, task) in downloadTasks {
      task.cancel()
      Task { await MikshatSeasonalSource.shared.cancel(regionID: id) }
    }
    downloadTasks.removeAll()
  }
  deinit { sourceTask?.cancel(); searchTask?.cancel(); downloadTasks.values.forEach { $0.cancel() } }
  @objc private func close() { dismiss(animated: true) }
  @objc private func refreshSource() { readSource(force: true) }

  private func readSource(force: Bool = false) {
    sourceTask?.cancel(); status = L("mikshat_seasonal_waiting"); errorText = nil
    sourceTask = Task { [weak self] in
      do {
        let profile = try await MikshatSeasonalSource.shared.online(force: force)
        let catalogue = try await MikshatSeasonalSource.shared.refresh()
        guard !Task.isCancelled, let self else { return }
        self.catalogue = catalogue
        let today = Int(floor(Date().timeIntervalSince1970 / 86_400))
        self.status = L(today - profile.day > 14 ? "mikshat_field_saved_stale" : "mikshat_seasonal_active_experimental")
        for region in catalogue.regions {
          guard !Task.isCancelled else { return }
          self.savedStates[region.id] = await MikshatSeasonalSource.shared.savedState(region, today: today)
        }
        self.tableView.reloadData()
      } catch {
        guard !Task.isCancelled, let self else { return }
        if case MikshatFieldError.httpStatus(let code) = error { self.errorText = "HTTP \(code)" }
        else { self.errorText = L("mikshat_field_source_check_failed") }
        self.tableView.reloadData()
      }
    }
  }

  func numberOfSections(in tableView: UITableView) -> Int { mode == .search ? 4 : 3 }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    if section == 0 { return 1 }
    if mode == .search {
      if section == 1 { return 7 }
      if section == 2 { return 1 }
      return max(1, showingSpring ? springResults.count : waterResults.count)
    }
    if section == 1 { return mode == .downloads ? (catalogue?.regions.count ?? 0) + 1 : 3 }
    return section == 2 ? 2 : 1
  }
  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    if section == 0 { return "Sentinel-2 • 100 m" }
    if mode == .search { return L(section == 1 ? "mikshat_field_search_options" : (section == 2 ? "mikshat_water_recent" : "mikshat_field_results")) }
    return L(section == 1 ? "mikshat_spring_downloads" : "mikshat_field_update_policy")
  }

  func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    if mode == .search, section == 3, showingSpring, !springResults.isEmpty, !searchStatus.isEmpty { return searchStatus }
    return nil
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    cell.textLabel?.font = .preferredFont(forTextStyle: .body); cell.textLabel?.numberOfLines = 0
    cell.detailTextLabel?.font = .preferredFont(forTextStyle: .caption1); cell.detailTextLabel?.numberOfLines = 0
    cell.textLabel?.adjustsFontForContentSizeCategory = true; cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
    if indexPath.section == 0 {
      cell.textLabel?.text = status
      cell.detailTextLabel?.text = [L("mikshat_seasonal_policy_notice"), errorText,
                                   catalogue.map { L("mikshat_field_prepared_date") + ": " + $0.asOf }].compactMap { $0 }.joined(separator: "\n")
      cell.accessibilityIdentifier = "mikshat.field.sourceStatus"
      return cell
    }
    if mode == .search { configureSearch(cell, at: indexPath); return cell }
    if indexPath.section == 2 {
      if indexPath.row == 0 {
        cell.textLabel?.text = L("mikshat_field_weekly_schedule")
        cell.detailTextLabel?.text = L("mikshat_field_update_notice")
      } else {
        cell.textLabel?.text = L("mikshat_field_wifi_updates")
        cell.detailTextLabel?.text = L("mikshat_field_wifi_updates_notice")
        cell.accessoryType = MikshatFieldPreferences.enabled("spring_wifi_update") ? .checkmark : .none
      }
      return cell
    }
    if indexPath.row == 0 {
      cell.textLabel?.text = L("mikshat_field_optional_download")
      cell.detailTextLabel?.text = L("mikshat_field_download_requires_source")
    } else if mode == .downloads, let catalogue {
      let region = catalogue.regions[indexPath.row - 1]
      cell.textLabel?.text = L("mikshat_region_" + region.id)
      let state = downloadTasks[region.id] != nil ? L("cancel") : L(savedStates[region.id] ?? "mikshat_field_not_downloaded")
      cell.detailTextLabel?.text = state + " • " + ByteCountFormatter.string(fromByteCount: region.bytes, countStyle: .file) +
        "\n" + region.sourceFrom + " – " + region.sourceTo
      cell.accessoryType = .disclosureIndicator
    } else {
      cell.textLabel?.text = L(indexPath.row == 1 ? "mikshat_field_refresh_index" : "mikshat_field_refresh_installed")
    }
    return cell
  }

  private func configureSearch(_ cell: UITableViewCell, at path: IndexPath) {
    if path.section == 1 {
      let labels = ["mikshat_field_origin", "mikshat_field_radius", "mikshat_field_strength", "mikshat_field_area", "mikshat_spring_search", "mikshat_field_optional_download", "mikshat_water_layers"]
      cell.textLabel?.text = L(labels[path.row])
      switch path.row {
      case 0: cell.detailTextLabel?.text = L(fromMap ? "mikshat_field_map_origin" : "mikshat_current_location")
      case 1: cell.detailTextLabel?.text = "\(radius) km"
      case 2: cell.detailTextLabel?.text = L(["mikshat_field_strength_all", "mikshat_field_strength_medium", "mikshat_field_strength_dense"][strength - 1])
      case 3: cell.detailTextLabel?.text = L("mikshat_field_area_\(areaLimit)")
      case 4:
        cell.detailTextLabel?.text = L("mikshat_field_spring_search_notice")
        cell.accessibilityIdentifier = "mikshat.field.springSearch"
      case 5: cell.detailTextLabel?.text = L("mikshat_field_download_optional_notice")
      default: cell.detailTextLabel?.text = L("mikshat_water_historical_notice")
      }
      cell.accessoryType = .disclosureIndicator
    } else if path.section == 2 {
      cell.textLabel?.text = L("mikshat_water_search")
      cell.detailTextLabel?.text = L("mikshat_water_search_notice")
      cell.accessibilityIdentifier = "mikshat.field.waterSearch"
    } else if showingSpring, !springResults.isEmpty {
      let row = springResults[path.row]
      cell.textLabel?.text = L("mikshat_field_spring_observation") + " • " + String(format: "%.1f km", row.distance / 1000)
      let date = MikshatSeasonalPolicy.dateLabel(day: row.day)
      cell.detailTextLabel?.text = String(format: "%.2f km² • NDVI %.2f", Double(row.areaM2) / 1_000_000, row.ndvi) +
        " • " + date + "\n" + L("mikshat_field_spring_search_notice")
      cell.accessoryType = .disclosureIndicator
    } else if showingSpring || waterResults.isEmpty {
      cell.textLabel?.text = searchStatus.isEmpty ? L("mikshat_field_no_search_yet") : searchStatus
    } else {
      let row = waterResults[path.row]
      cell.textLabel?.text = L("mikshat_water_pixel_observation") + " • " + String(format: "%.1f km", row.distance / 1000)
      cell.detailTextLabel?.text = row.source.identifier + " • " + row.source.date + "\n" + L("mikshat_water_safety_notice")
      cell.accessoryType = .disclosureIndicator
    }
  }

  func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
    tableView.deselectRow(at: path, animated: true)
    if mode == .search {
      if path.section == 1 {
        switch path.row {
        case 0: fromMap.toggle()
        case 1: choose([10, 25, 50].map { ("\($0) km", $0) }, at: path) { self.radius = $0 }
        case 2: choose([1, 2, 3].map { (L(["mikshat_field_strength_all", "mikshat_field_strength_medium", "mikshat_field_strength_dense"][$0 - 1]), $0) }, at: path) { self.strength = $0 }
        case 3: choose(MikshatSeasonalPolicy.areaLimits.map { (L("mikshat_field_area_\($0)"), $0) }, at: path) { self.areaLimit = $0 }
        case 4: searchSpring()
        case 5: navigationController?.pushViewController(MikshatFieldViewController(mode: .downloads), animated: true)
        default: break
        }
        tableView.reloadData()
      } else if path.section == 2 { searchWater() }
      else if path.section == 3, showingSpring, !springResults.isEmpty {
        let point = springResults[path.row].coordinate
        dismiss(animated: true) {
          if !MikshatFieldPreferences.enabled("spring") { MikshatFieldPreferences.toggle("spring") }
          MapViewController.setViewport(point.latitude, lon: point.longitude, zoomLevel: 16)
        }
      } else if path.section == 3, !showingSpring, !waterResults.isEmpty {
        let point = waterResults[path.row].coordinate
        dismiss(animated: true) {
          if !MikshatFieldPreferences.enabled("water") { MikshatFieldPreferences.toggle("water") }
          if !MikshatFieldPreferences.enabled("recent") { MikshatFieldPreferences.toggle("recent") }
          MapViewController.setViewport(point.latitude, lon: point.longitude, zoomLevel: 9)
        }
      }
      return
    }
    if path.section == 2, path.row == 1 {
      MikshatFieldPreferences.toggle("spring_wifi_update"); tableView.reloadData(); return
    }
    guard path.section == 1 else { return }
    if mode == .downloads, path.row > 0, let catalogue {
      let region = catalogue.regions[path.row - 1]
      if let task = downloadTasks.removeValue(forKey: region.id) {
        task.cancel(); Task { await MikshatSeasonalSource.shared.cancel(regionID: region.id) }
      } else {
        downloadTasks[region.id] = Task { [weak self] in
          do {
            try await MikshatSeasonalSource.shared.install(region, asOf: catalogue.asOf)
            guard !Task.isCancelled else { return }
            self?.savedStates[region.id] = await MikshatSeasonalSource.shared.savedState(region, today: Int(Date().timeIntervalSince1970 / 86_400))
          } catch { if !Task.isCancelled { self?.errorText = L("mikshat_field_download_failed_preserved") } }
          self?.downloadTasks[region.id] = nil; self?.tableView.reloadData()
        }
      }
      tableView.reloadData()
    } else if mode == .source, path.row == 1 { readSource(force: true) }
    else if mode == .source, path.row == 2 {
      sourceTask?.cancel()
      sourceTask = Task { [weak self] in
        do { try await MikshatSeasonalSource.shared.updateSaved() }
        catch { self?.errorText = L("mikshat_field_download_failed_preserved") }
        guard !Task.isCancelled else { return }
        self?.readSource()
      }
    }
  }

  private func choose(_ values: [(String, Int)], at path: IndexPath, action: @escaping (Int) -> Void) {
    let menu = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
    for (title, value) in values { menu.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in action(value); self?.tableView.reloadData() }) }
    menu.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    if let popover = menu.popoverPresentationController, let cell = tableView.cellForRow(at: path) {
      popover.sourceView = cell; popover.sourceRect = cell.bounds
    }
    present(menu, animated: true)
  }

  private func searchOrigin() -> MikshatWeatherCoordinate? {
    if fromMap, let map = MapViewController.shared() {
      let view: UIView = map.mapView
      let c = FrameworkHelper.mikshatCoordinate(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY), contentScale: view.contentScaleFactor)
      return .init(latitude: c.latitude, longitude: c.longitude)
    }
    if let fix = MikshatHeading.currentLocation {
      return .init(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }
    return nil
  }

  func searchSpring(near point: MikshatWeatherCoordinate? = nil) {
    searchTask?.cancel(); showingSpring = true; springResults = []; waterResults = []
    guard let origin = point ?? searchOrigin() else { searchStatus = L("mikshat_location_unavailable"); tableView.reloadData(); return }
    searchStatus = L("mikshat_waiting"); tableView.reloadData()
    let radius = Double(self.radius * 1000), strength = self.strength, area = areaLimit
    searchTask = Task { [weak self] in
      do {
        let report = try await MikshatSeasonalSource.shared.search(near: origin, radius: radius, strength: strength, areaLimit: area)
        guard !Task.isCancelled, let self else { return }
        self.springResults = report.hits
        self.searchStatus = report.failedChunks > 0 ? L("mikshat_field_spring_incomplete") :
          (report.hits.isEmpty ? L("mikshat_field_spring_no_observation") : "")
      } catch {
        guard !Task.isCancelled else { return }
        self?.searchStatus = L("mikshat_field_source_check_failed")
      }
      self?.tableView.reloadData()
    }
  }

  private func searchWater() {
    searchTask?.cancel(); showingSpring = false; springResults = []
    guard let coordinate = searchOrigin() else { searchStatus = L("mikshat_location_unavailable"); waterResults = []; tableView.reloadData(); return }
    searchTask?.cancel(); waterResults = []; searchStatus = L("mikshat_waiting"); tableView.reloadData()
    let distance = radius * 1000
    searchTask = Task { [weak self] in
      do {
        let report = try await MikshatWaterSearch.search(near: coordinate, radius: Double(distance))
        guard !Task.isCancelled, let self else { return }
        self.waterResults = report.hits
        self.searchStatus = L(report.failedTiles > 0 ? "mikshat_water_search_incomplete" : "mikshat_water_no_observed_signal")
      } catch {
        guard !Task.isCancelled else { return }
        self?.searchStatus = L("mikshat_water_source_unavailable")
      }
      self?.tableView.reloadData()
    }
  }
}
