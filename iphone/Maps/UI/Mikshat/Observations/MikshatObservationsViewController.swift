import CoreLocation
import UIKit

/// Embedded by the existing search tabs; selection is forwarded to the existing place page and map.
@MainActor
final class MikshatObservationsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  var onResultsChanged: (([MikshatObservation]) -> Void)?
  var onSourcesChanged: (([String]) -> Void)?
  private let kind: MikshatObservationKind
  private let locationProvider: () -> CLLocation?
  private let onSelect: (MikshatObservation) -> Void
  private let store: MikshatObservationsStore
  private let status = MikshatObservationPresentation.label(.footnote)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let table = UITableView(frame: .zero, style: .plain)
  private let refreshControl = UIRefreshControl()
  private var hits: [MikshatObservationSearchHit] = []
  private var query = ""
  private var task: Task<Void, Never>?
  private var displayTimer: Timer?
  private var requestID = UUID()
  private var lastCoordinate: MikshatObservationCoordinate?
  private var networkLoading = false

  init(kind: MikshatObservationKind, locationProvider: @escaping () -> CLLocation?,
       store: MikshatObservationsStore = .shared, onSelect: @escaping (MikshatObservation) -> Void) {
    self.kind = kind
    self.locationProvider = locationProvider
    self.store = store
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    task?.cancel()
    displayTimer?.invalidate()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = L(kind == .spring ? "mikshat_observation_spring" : "mikshat_observation_water")
    view.backgroundColor = .systemBackground
    view.tintColor = MikshatStyle.green
    status.accessibilityIdentifier = "observations.status"
    status.textColor = .secondaryLabel
    let header = UIStackView(arrangedSubviews: [status, spinner])
    header.spacing = 8
    header.alignment = .center
    header.isLayoutMarginsRelativeArrangement = true
    header.directionalLayoutMargins = .init(top: 12, leading: 16, bottom: 12, trailing: 16)
    table.dataSource = self
    table.delegate = self
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 240
    table.keyboardDismissMode = .onDrag
    table.register(ObservationCell.self, forCellReuseIdentifier: "observation")
    table.accessibilityIdentifier = "observations.results"
    table.refreshControl = refreshControl
    refreshControl.addTarget(self, action: #selector(refreshResults), for: .valueChanged)
    let column = UIStackView(arrangedSubviews: [header, table])
    column.axis = .vertical
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      column.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    reload(allowNetwork: true)
    displayTimer?.invalidate()
    displayTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in self?.updateLocation() }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    task?.cancel()
    displayTimer?.invalidate()
    displayTimer = nil
    spinner.stopAnimating()
    networkLoading = false
    refreshControl.endRefreshing()
  }

  func updateQuery(_ text: String) {
    query = text
    guard isViewLoaded, !networkLoading else { return }
    reload(allowNetwork: false)
  }

  @objc private func refreshResults() { reload(allowNetwork: true, forceRefresh: true) }

  private func currentCoordinate() -> MikshatObservationCoordinate? {
    guard let location = locationProvider(), location.horizontalAccuracy >= 0,
          abs(location.timestamp.timeIntervalSinceNow) <= 300 else { return nil }
    let coordinate = MikshatObservationCoordinate(latitude: location.coordinate.latitude,
      longitude: location.coordinate.longitude)
    return coordinate.isValid ? coordinate : nil
  }

  private func updateLocation() {
    guard !networkLoading else { return }
    guard let coordinate = currentCoordinate() else {
      if lastCoordinate != nil { reload(allowNetwork: false) }
      return
    }
    if lastCoordinate == nil || (lastCoordinate?.distance(to: coordinate) ?? 0) > 10 {
      reload(allowNetwork: lastCoordinate == nil)
    } else {
      // Relative dates and the existing heading indicators stay accurate while stationary.
      table.visibleCells.compactMap { $0 as? ObservationCell }.forEach { $0.refreshDateLabels() }
    }
  }

  private func reload(allowNetwork: Bool, forceRefresh: Bool = false) {
    task?.cancel()
    requestID = UUID()
    let id = requestID
    guard let coordinate = currentCoordinate() else {
      lastCoordinate = nil
      hits = []
      status.text = L("mikshat_observation_location_needed")
      onResultsChanged?([])
      table.reloadData()
      spinner.stopAnimating()
      networkLoading = false
      refreshControl.endRefreshing()
      return
    }
    lastCoordinate = coordinate
    spinner.startAnimating()
    networkLoading = allowNetwork
    status.text = L("mikshat_observation_loading")
    let query = query
    task = Task { [weak self] in
      guard let self else { return }
      defer {
        if requestID == id {
          networkLoading = false
          spinner.stopAnimating()
          refreshControl.endRefreshing()
        }
      }
      do {
        let results = try await store.search(kind: kind, near: coordinate, query: query,
          allowNetwork: allowNetwork, forceRefresh: forceRefresh)
        guard !Task.isCancelled, requestID == id else { return }
        if self.query != query {
          networkLoading = false
          reload(allowNetwork: false)
          return
        }
        hits = results.hits
        var lines: [String] = []
        if let updated = results.sourceUpdatedAt {
          lines.append(MikshatObservationPresentation.field("mikshat_observation_updated", value:
            MikshatObservationPresentation.date(updated)))
        }
        switch results.origin {
        case .online: break
        case .cached: lines.append(L("mikshat_observation_cached"))
        case .downloaded: lines.append(L("mikshat_observation_saved_coverage"))
        }
        if results.refreshFailed { lines.append(L("mikshat_observation_refresh_failed")) }
        if hits.isEmpty { lines.append(L("mikshat_observation_no_results")) }
        status.text = lines.joined(separator: "\n")
        onSourcesChanged?(Array(Set(hits.map { $0.source.name })).sorted())
        onResultsChanged?(hits.map(\.observation))
        table.reloadData()
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled, requestID == id else { return }
        hits = []
        status.text = MikshatObservationPresentation.error(error)
        onResultsChanged?([])
        table.reloadData()
      }
    }
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { hits.count }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "observation", for: indexPath) as! ObservationCell
    cell.configure(hits[indexPath.row])
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    onSelect(hits[indexPath.row].observation)
  }
}

@MainActor
private final class ObservationCell: UITableViewCell {
  private let titleLabel = MikshatObservationPresentation.label(.headline)
  private let detailLabel = MikshatObservationPresentation.label(.subheadline)
  private let direction = MikshatDirectionIndicator()
  private var hit: MikshatObservationSearchHit?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    let column = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
    column.axis = .vertical
    column.spacing = 8
    let row = UIStackView(arrangedSubviews: [column, direction])
    row.alignment = .top
    row.spacing = 12
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
      row.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
      row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      direction.widthAnchor.constraint(equalToConstant: 28), direction.heightAnchor.constraint(equalToConstant: 28)
    ])
    detailLabel.textColor = .secondaryLabel
    accessoryType = .disclosureIndicator
    isAccessibilityElement = true
    accessibilityTraits = .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ hit: MikshatObservationSearchHit) {
    self.hit = hit
    titleLabel.text = hit.observation.name
    if let coordinate = hit.observation.referenceCoordinate {
      direction.target = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
    } else { direction.target = nil }
    accessibilityIdentifier = "observations.result." + hit.id
    refreshDateLabels()
  }

  func refreshDateLabels() {
    guard let hit else { return }
    let feature = hit.observation
    let properties = feature.properties
    var lines = [DistanceFormatter.distanceString(fromMeters: hit.distanceMeters)]
    if feature.kind == .spring {
      lines.append(MikshatObservationPresentation.field("mikshat_observation_density", value:
        L("mikshat_observation_density_" + (properties.density ?? .unknown).rawValue)))
    }
    let trendKey = feature.kind == .water && properties.trend == .decreasing ? "receding" : properties.trend.rawValue
    lines.append(MikshatObservationPresentation.field("mikshat_observation_trend", value:
      L("mikshat_observation_trend_" + trendKey)))
    let area = Measurement(value: properties.areaSquareMeters / 1_000_000, unit: UnitArea.squareKilometers)
    let areaFormatter = MeasurementFormatter()
    areaFormatter.unitOptions = .providedUnit
    areaFormatter.numberFormatter.maximumFractionDigits = 2
    lines.append(MikshatObservationPresentation.field("mikshat_observation_area", value: areaFormatter.string(from: area)))
    lines.append(MikshatObservationPresentation.field("mikshat_observation_observed", value:
      MikshatObservationPresentation.date(feature.observedAt)))
    let relative = RelativeDateTimeFormatter()
    lines.append(relative.localizedString(for: feature.observedAt, relativeTo: Date()))
    let oldInterval: TimeInterval = feature.kind == .water ? 3 * 86_400 : 14 * 86_400
    if Date().timeIntervalSince(feature.observedAt) > oldInterval { lines.append(L("mikshat_observation_old")) }
    lines.append(MikshatObservationPresentation.field("mikshat_observation_rain", value:
      properties.lastRainAt.map(MikshatObservationPresentation.date) ?? L("mikshat_observation_unknown")))
    if let source = properties.lastRainSource {
      lines.append(MikshatObservationPresentation.field("mikshat_observation_rain_source", value: source))
    }
    lines.append(MikshatObservationPresentation.field("mikshat_observation_quality", value:
      L("mikshat_observation_quality_" + properties.quality.rawValue)))
    lines.append(hit.source.name + " · " + hit.source.license)
    if feature.kind == .water { lines.append(L("mikshat_observation_water_caution")) }
    detailLabel.text = lines.joined(separator: "\n")
    accessibilityLabel = ([feature.name] + lines).joined(separator: ". ")
  }
}

@MainActor
enum MikshatObservationPresentation {
  static func label(_ style: UIFont.TextStyle) -> UILabel {
    let label = UILabel()
    label.font = MikshatFont.preferredFont(forTextStyle: style)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .natural
    return label
  }

  static func field(_ key: String, value: String) -> String { String(format: L(key), value) }

  static func date(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
  }

  static func error(_ error: Error) -> String {
    if (error as NSError).domain == NSCocoaErrorDomain { return L("mikshat_observation_storage_error") }
    if let error = error as? MikshatObservationError {
      switch error {
      case .providerNotConfigured: return L("mikshat_observation_provider_unavailable")
      case .invalidRegion: return L("mikshat_observation_saudi_only")
      case .regionTooLarge: return L("mikshat_observation_region_large")
      case .invalidName: return L("mikshat_observation_name_invalid")
      case .storageLimit: return L("mikshat_observation_storage_limit")
      case .packageNotFound: return L("mikshat_observation_package_missing")
      case .httpStatus, .invalidResponse: return L("mikshat_observation_network_error")
      default: return L("mikshat_observation_invalid_data")
      }
    }
    return L("mikshat_observation_network_error")
  }
}
