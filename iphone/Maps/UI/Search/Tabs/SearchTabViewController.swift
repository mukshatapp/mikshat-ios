@objc
protocol SearchTabViewControllerDelegate: UIScrollViewDelegate {
  func searchTabController(_ viewController: SearchTabViewController, didSearch: SearchQuery)
}

@objc
final class SearchTabViewController: MWMViewController {
  private static let selectedIndexKey = "SearchTabViewController_selectedIndexKey"
  private let frameworkHelper: MWMSearchFrameworkHelper.Type
  private let userDefaults: UserDefaults
  private lazy var historyViewController = SearchHistoryViewController(frameworkHelper: frameworkHelper,
                                                                       delegate: self)

  private let tabs = UISegmentedControl(items: [L("search_history_title"), L("mikshat_observation_spring"), L("mikshat_observation_water")])
  private let page = UIView()
  private var observationControllers: [MikshatObservationKind: MikshatObservationsViewController] = [:]
  private var selectedKind: MikshatObservationKind? {
    switch tabs.selectedSegmentIndex { case 1: return .spring; case 2: return .water; default: return nil }
  }

  @objc weak var delegate: SearchTabViewControllerDelegate?
  var onSelectedTabChanged: (() -> Void)?

  init(frameworkHelper: MWMSearchFrameworkHelper.Type = MWMSearchFrameworkHelper.self,
       userDefaults: UserDefaults = .standard) {
    self.frameworkHelper = frameworkHelper
    self.userDefaults = userDefaults
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    userDefaults.set(0, forKey: Self.selectedIndexKey)
    tabs.selectedSegmentIndex = 0
    tabs.accessibilityIdentifier = "search.outdoorTabs"
    tabs.setTitleTextAttributes([.font: MikshatFont.font(ofSize: 13, weight: .medium)], for: .normal)
    tabs.addTarget(self, action: #selector(selectTab), for: .valueChanged)
    tabs.translatesAutoresizingMaskIntoConstraints = false
    page.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tabs)
    view.addSubview(page)
    NSLayoutConstraint.activate([
      tabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      tabs.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      tabs.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      page.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
      page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    showChild(historyViewController)
  }

  func selectOutdoor(_ kind: MikshatObservationKind) {
    loadViewIfNeeded()
    tabs.selectedSegmentIndex = kind == .spring ? 1 : 2
    showSelectedTab()
  }

  @discardableResult
  func updateOutdoorQuery(_ query: String) -> Bool {
    guard let kind = selectedKind else { return false }
    observationController(kind).updateQuery(query)
    return true
  }

  func restrictToHistory() {
    setOutdoorTabsEnabled(false)
  }

  func setOutdoorTabsEnabled(_ enabled: Bool) {
    loadViewIfNeeded()
    tabs.setEnabled(enabled, forSegmentAt: 1)
    tabs.setEnabled(enabled, forSegmentAt: 2)
    if !enabled, tabs.selectedSegmentIndex != 0 {
      tabs.selectedSegmentIndex = 0
      showSelectedTab()
    }
  }

  @objc private func selectTab() {
    onSelectedTabChanged?()
    showSelectedTab()
  }

  private func showSelectedTab() {
    if let kind = selectedKind {
      MikshatOutdoorCoordinator.shared.setObservationLayerEnabled(kind, enabled: true)
      let controller = observationController(kind)
      controller.updateQuery("")
      showChild(controller)
    } else {
      showChild(historyViewController)
    }
  }

  private func observationController(_ kind: MikshatObservationKind) -> MikshatObservationsViewController {
    if let existing = observationControllers[kind] { return existing }
    let controller = MikshatObservationsViewController(kind: kind, locationProvider: { MikshatHeading.currentLocation }) { observation in
      guard let coordinate = observation.referenceCoordinate else { return }
      MapViewController.shared()?.searchManager.close()
      MWMSearchFrameworkHelper.showHistoryLocation(.init(latitude: coordinate.latitude, longitude: coordinate.longitude), title: observation.name)
      MikshatOutdoorCoordinator.shared.showObservation(observation)
    }
    controller.onResultsChanged = { observations in
      MikshatOutdoorCoordinator.shared.updateObservations(observations, kind: kind)
    }
    controller.onSourcesChanged = { names in
      MikshatOutdoorCoordinator.shared.updateObservationSources(names, kind: kind)
    }
    observationControllers[kind] = controller
    return controller
  }

  private func showChild(_ controller: UIViewController) {
    for child in children where child !== controller {
      child.willMove(toParent: nil)
      child.view.removeFromSuperview()
      child.removeFromParent()
    }
    guard controller.parent == nil else { return }
    addChild(controller)
    let childView = controller.view!
    childView.translatesAutoresizingMaskIntoConstraints = false
    page.addSubview(childView)
    NSLayoutConstraint.activate([
      childView.topAnchor.constraint(equalTo: page.topAnchor),
      childView.leadingAnchor.constraint(equalTo: page.leadingAnchor),
      childView.trailingAnchor.constraint(equalTo: page.trailingAnchor),
      childView.bottomAnchor.constraint(equalTo: page.bottomAnchor),
    ])
    controller.didMove(toParent: self)
  }

  func reloadSearchHistory() {
    historyViewController.reload()
  }
}

extension SearchTabViewController: ModallyPresentedViewController {
  func presentationFrameDidChange(_ frame: CGRect) {
    historyViewController.presentationFrameDidChange(frame)
  }
}

extension SearchTabViewController: UIScrollViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    delegate?.scrollViewDidScroll?(scrollView)
  }

  func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
    delegate?.scrollViewWillEndDragging?(scrollView, withVelocity: velocity, targetContentOffset: targetContentOffset)
  }
}

extension SearchTabViewController: SearchHistoryViewControllerDelegate {
  func searchHistoryViewController(_: SearchHistoryViewController,
                                   didSelect entry: MikshatSearchHistoryEntry) {
    let query: SearchQuery
    switch entry {
    case .location(let location):
      query = SearchQuery(historyLocation: location)
    case .unresolvedQuery(let text):
      query = SearchQuery(text.trimmingCharacters(in: .whitespacesAndNewlines) + " ", source: .history)
    }
    delegate?.searchTabController(self, didSearch: query)
  }
}
