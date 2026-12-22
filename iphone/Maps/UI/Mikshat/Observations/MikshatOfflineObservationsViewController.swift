import UIKit

@MainActor
final class MikshatOfflineObservationsViewController: MWMViewController, UITableViewDataSource, UITableViewDelegate {
  typealias RegionSelector = (UIViewController, @escaping (MikshatObservationRegion, String) -> Void) -> Void
  private let store: MikshatObservationsStore
  private let selectRegion: RegionSelector
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let status = MikshatObservationPresentation.label(.footnote)
  private let addButton = UIButton(type: .system)
  private let cancelButton = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private var packages: [MikshatObservationPackageSummary] = []
  private var task: Task<Void, Never>?
  private var busy = false

  init(store: MikshatObservationsStore = .shared, selectRegion: @escaping RegionSelector) {
    self.store = store
    self.selectRegion = selectRegion
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { task?.cancel() }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = L("mikshat_observation_offline_title")
    view.backgroundColor = .systemGroupedBackground
    view.tintColor = MikshatStyle.green
    table.dataSource = self
    table.delegate = self
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 150
    table.accessibilityIdentifier = "observations.offline.packages"
    addButton.setTitle(L("mikshat_observation_download_region"), for: .normal)
    addButton.titleLabel?.font = MikshatFont.preferredFont(forTextStyle: .headline)
    addButton.titleLabel?.adjustsFontForContentSizeCategory = true
    addButton.titleLabel?.numberOfLines = 0
    addButton.accessibilityIdentifier = "observations.offline.add"
    addButton.addTarget(self, action: #selector(addRegion), for: .touchUpInside)
    cancelButton.setTitle(L("cancel"), for: .normal)
    cancelButton.titleLabel?.font = MikshatFont.preferredFont(forTextStyle: .body)
    cancelButton.addTarget(self, action: #selector(cancelDownload), for: .touchUpInside)
    cancelButton.isHidden = true
    status.textColor = .secondaryLabel
    status.accessibilityIdentifier = "observations.offline.status"
    let actions = UIStackView(arrangedSubviews: [addButton, spinner, cancelButton])
    actions.spacing = 12
    actions.alignment = .center
    let header = UIStackView(arrangedSubviews: [status, actions])
    header.axis = .vertical
    header.spacing = 12
    header.isLayoutMarginsRelativeArrangement = true
    header.directionalLayoutMargins = .init(top: 12, leading: 20, bottom: 12, trailing: 20)
    let column = UIStackView(arrangedSubviews: [header, table])
    column.axis = .vertical
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      addButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    ])
    reloadPackages()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // Presenting the region picker temporarily hides this view and must not cancel its selection.
    if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true { task?.cancel() }
  }

  private func reloadPackages(message: String? = nil) {
    task = Task { [weak self] in
      guard let self else { return }
      do {
        packages = try await store.savedPackages()
        let configured = await store.providerConfigured
        guard !Task.isCancelled else { return }
        addButton.isEnabled = configured && !busy
        status.text = message ?? L(configured ? "mikshat_observation_offline_info" :
          "mikshat_observation_provider_unavailable")
        table.reloadData()
      } catch {
        status.text = MikshatObservationPresentation.error(error)
      }
    }
  }

  @objc private func addRegion() {
    guard !busy else { return }
    selectRegion(self) { [weak self] region, name in
      self?.download(region: region, name: name)
    }
  }

  private func download(region: MikshatObservationRegion, name: String) {
    perform {
      _ = try await self.store.download(name: name, region: region)
    }
  }

  @objc private func cancelDownload() {
    task?.cancel()
    status.text = L("mikshat_observation_cancelled")
  }

  private func setBusy(_ value: Bool) {
    busy = value
    table.isUserInteractionEnabled = !value
    addButton.isEnabled = !value
    cancelButton.isHidden = !value
    if value { spinner.startAnimating() } else { spinner.stopAnimating() }
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    guard !busy else { return }
    task?.cancel()
    setBusy(true)
    status.text = L("mikshat_observation_downloading")
    task = Task { [weak self] in
      guard let self else { return }
      var message: String?
      do {
        try await action()
        message = L("mikshat_observation_downloaded")
      } catch is CancellationError {
        message = L("mikshat_observation_cancelled")
      } catch {
        message = Task.isCancelled ? L("mikshat_observation_cancelled") : MikshatObservationPresentation.error(error)
      }
      setBusy(false)
      reloadPackages(message: message)
    }
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { packages.count }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "region") ??
      UITableViewCell(style: .subtitle, reuseIdentifier: "region")
    let summary = packages[indexPath.row]
    let package = summary.package
    cell.textLabel?.text = package.name
    cell.textLabel?.font = MikshatFont.preferredFont(forTextStyle: .headline)
    cell.textLabel?.numberOfLines = 0
    cell.textLabel?.adjustsFontForContentSizeCategory = true
    cell.detailTextLabel?.font = MikshatFont.preferredFont(forTextStyle: .footnote)
    cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
    cell.detailTextLabel?.numberOfLines = 0
    let size = ByteCountFormatter.string(fromByteCount: Int64(summary.byteCount), countStyle: .file)
    let lines = [size,
      MikshatObservationPresentation.field("mikshat_observation_pack_count", value:
        NumberFormatter.localizedString(from: NSNumber(value: package.observationCount), number: .decimal)),
      MikshatObservationPresentation.field("mikshat_observation_saved_at", value:
        MikshatObservationPresentation.date(package.downloadedAt)),
      MikshatObservationPresentation.field("mikshat_observation_updated", value:
        MikshatObservationPresentation.date(package.sourceUpdatedAt)),
      package.collection.source.name + " · " + package.collection.source.license]
    cell.detailTextLabel?.text = lines.joined(separator: "\n")
    cell.accessibilityIdentifier = "observations.offline.region." + package.id.uuidString
    cell.selectionStyle = .none
    return cell
  }

  func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    L("mikshat_observation_offline_footer")
  }

  func tableView(_ tableView: UITableView,
                 trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
    let package = packages[indexPath.row].package
    let delete = UIContextualAction(style: .destructive, title: L("delete")) { [weak self] _, _, done in
      guard let self else { done(false); return }
      perform { try await self.store.remove(id: package.id) }
      done(true)
    }
    let refresh = UIContextualAction(style: .normal, title: L("mikshat_observation_refresh")) { [weak self] _, _, done in
      guard let self else { done(false); return }
      perform { _ = try await self.store.refresh(id: package.id) }
      done(true)
    }
    refresh.backgroundColor = MikshatStyle.green
    let actions = UISwipeActionsConfiguration(actions: [delete, refresh])
    actions.performsFirstActionWithFullSwipe = false
    return actions
  }
}
