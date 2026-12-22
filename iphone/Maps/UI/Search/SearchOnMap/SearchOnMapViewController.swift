protocol SearchOnMapView: AnyObject {
  func render(_ viewModel: SearchOnMap.ViewModel)
  func show()
  func close()
  func showMapPointPicker(title: String)
}

@objc
protocol ModallyPresentedViewController: AnyObject {
  @objc func presentationFrameDidChange(_ frame: CGRect)
}

final class SearchOnMapViewController: UIViewController {
  typealias ViewModel = SearchOnMap.ViewModel
  typealias Content = SearchOnMap.ViewModel.Content
  typealias StepsController = ModalPresentationStepsController<SearchOnMapModalPresentationStep>

  fileprivate enum Constants {
    static let estimatedRowHeight: CGFloat = 80
    static let panGestureThreshold: CGFloat = 5
    static let dimAlpha: CGFloat = 0.3
    static let dimViewThreshold: CGFloat = 50
  }

  private var isUpdatingFrame = false
  private var presentationContainerSize = CGSize.zero
  private var isClosing = false
  private var lastRenderedModel: ViewModel?
  private var keyboardFrameInScreen: CGRect?
  var interactor: SearchOnMapInteractor?

  @objc let availableAreaView = SearchOnMapAreaView()
  private let contentView = UIView()
  private let headerView = SearchOnMapHeaderView()
  private let searchResultsView = UIView()
  private let resultsTableView = UITableView()
  private let historyViewController = SearchTabViewController()
  private var searchingActivityView = PlaceholderView(hasActivityIndicator: true)
  private var searchNoResultsView = PlaceholderView(title: L("search_not_found"),
                                                    subtitle: L("search_not_found_query"))
  private var dimView: UIView?

  private var internalScrollViewContentOffset: CGFloat = .zero
  private var presentationStepsController: StepsController!
  private var searchResults = SearchOnMap.SearchResults([])
  private weak var mapPointPickerViewController: MapPointPickerViewController?

  // MARK: - Init

  init() {
    super.init(nibName: nil, bundle: nil)
    configureModalPresentation()
  }

  private func configureModalPresentation() {
    guard let mapViewController = MapViewController.shared() else {
      fatalError("MapViewController is not available")
    }
    let stepsController = StepsController(presentedView: availableAreaView,
                                          containerViewController: self,
                                          stepStrategy: SearchOnMapModalPresentationStepStrategy(),
                                          currentStep: .hidden,
                                          didUpdateHandler: presentationUpdateHandler)
    presentationStepsController = stepsController
    mapViewController.addChild(self)
    view.frame = mapViewController.searchContainer.bounds
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    mapViewController.searchContainer.addSubview(view)
    didMove(toParent: mapViewController)
    // Attachment lets UIKit supply the safe area used to position the landscape sheet.
    updateFrameOfPresentedViewInContainerView()
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // MARK: - Lifecycle

  override func loadView() {
    view = TouchTransparentView()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    setupViews()
    layoutViews()
    presentationStepsController.setInitialState()
    NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameWillChange(_:)),
                                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameWillChange(_:)),
                                           name: UIResponder.keyboardWillHideNotification, object: nil)
  }

  deinit { NotificationCenter.default.removeObserver(self) }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    headerView.setIsSearching(false)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // iPad rotation and window resizing can keep both size classes and insets.
    if presentationContainerSize != view.bounds.size {
      updateFrameOfPresentedViewInContainerView()
    }
    updateCoordinateViewport()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    guard availableAreaView.superview != nil else { return }
    updateFrameOfPresentedViewInContainerView()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    updateFrameOfPresentedViewInContainerView()
    updateDimView(for: availableAreaView.frame)
  }

  override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
    super.viewWillTransition(to: size, with: coordinator)
    if ProcessInfo.processInfo.isiOSAppOnMac {
      updateFrameOfPresentedViewInContainerView()
    }
  }

  // MARK: - Private methods

  @objc private func keyboardFrameWillChange(_ notification: Notification) {
    keyboardFrameInScreen = notification.name == UIResponder.keyboardWillHideNotification ? nil
      : notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    updateCoordinateViewport()
  }

  private func updateCoordinateViewport(sheetFrame: CGRect? = nil) {
    let phoneLandscape = traitCollection.userInterfaceIdiom == .phone && view.bounds.width > view.bounds.height
    let frame = sheetFrame ?? availableAreaView.frame
    var visibleBottom = view.safeAreaLayoutGuide.layoutFrame.maxY
    if phoneLandscape, let screenFrame = keyboardFrameInScreen, let window = view.window {
      let windowFrame = window.screen.coordinateSpace.convert(screenFrame, to: window)
      let keyboardFrame = view.convert(windowFrame, from: window)
      if keyboardFrame.height > 0, keyboardFrame.intersects(frame) {
        visibleBottom = min(visibleBottom, keyboardFrame.minY)
      }
    }
    headerView.updateCoordinateViewport(availableHeight: max(0, visibleBottom - frame.minY),
                                        phoneLandscape: phoneLandscape)
  }

  private func setupViews() {
    availableAreaView.accessibilityIdentifier = "search.sheet"
    if isiPad {
      availableAreaView.setStyleAndApply(.sideMenuBackground)
      contentView.setStyleAndApply(.sideMenuContent)
    } else {
      availableAreaView.setStyleAndApply(.modalSheetBackground)
      contentView.setStyleAndApply(.modalSheetContent)
    }

    setupGestureRecognizers()
    setupDimView()
    setupHeaderView()
    setupSearchResultsView()
    setupResultsTableView()
    setupHistoryView()
  }

  private func setupDimView() {
    iPhoneSpecific {
      dimView = UIView()
      dimView?.backgroundColor = .black
      dimView?.frame = view.bounds
    }
  }

  private func setupGestureRecognizers() {
    let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTapOutside))
    tapGesture.cancelsTouchesInView = false
    contentView.addGestureRecognizer(tapGesture)

    iPhoneSpecific {
      let panGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
      panGestureRecognizer.delegate = self
      contentView.addGestureRecognizer(panGestureRecognizer)
    }
  }

  private func setupHeaderView() {
    headerView.delegate = self
    headerView.coordinateDidSubmit = { [weak self] coordinate in
      self?.view.endEditing(true)
      let pair = String(format: "%.8f,%.8f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude, coordinate.longitude)
      let query = SearchQuery(pair, source: .typedText)
      Search.save(query)
      MikshatSearchLocations.remember(coordinate, query: pair)
      guard let url = URL(string: "om://map?ll=\(pair)") else { return }
      self?.close()
      _ = DeepLinkHandler.shared.applicationDidOpenUrl(url)
    }
  }

  private func setupSearchResultsView() {
    searchResultsView.setStyle(.background)
  }

  private func setupResultsTableView() {
    resultsTableView.setStyle(.background)
    resultsTableView.estimatedRowHeight = Constants.estimatedRowHeight
    resultsTableView.rowHeight = UITableView.automaticDimension
    resultsTableView.registerNib(cellClass: SearchSuggestionCell.self)
    resultsTableView.registerNib(cellClass: SearchCommonCell.self)
    resultsTableView.dataSource = self
    resultsTableView.delegate = self
    resultsTableView.keyboardDismissMode = .onDrag
  }

  private func setupHistoryView() {
    historyViewController.delegate = self
    historyViewController.onSelectedTabChanged = { [weak self] in
      // Outdoor queries do not change the presenter's last rendered search text.
      self?.headerView.setSearchText("")
      self?.interactor?.handle(.clearButtonDidTap)
      self?.setContent(.historyAndCategory)
    }
  }

  private func layoutViews() {
    if let dimView {
      view.addSubview(dimView)
      dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    view.addSubview(availableAreaView)
    availableAreaView.addSubview(contentView)
    contentView.addSubview(searchResultsView)
    contentView.addSubview(headerView)

    contentView.translatesAutoresizingMaskIntoConstraints = false
    headerView.translatesAutoresizingMaskIntoConstraints = false
    searchResultsView.translatesAutoresizingMaskIntoConstraints = false

    NSLayoutConstraint.activate([
      contentView.topAnchor.constraint(equalTo: availableAreaView.topAnchor),
      contentView.leadingAnchor.constraint(equalTo: availableAreaView.leadingAnchor),
      contentView.trailingAnchor.constraint(equalTo: availableAreaView.trailingAnchor),
      contentView.bottomAnchor.constraint(equalTo: availableAreaView.bottomAnchor),

      headerView.topAnchor.constraint(equalTo: contentView.topAnchor),
      headerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      headerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

      searchResultsView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      searchResultsView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      searchResultsView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      searchResultsView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])

    layoutResultsView()
    layoutHistoryView()
    layoutSearchNoResultsView()
    layoutSearchingView()
    updateFrameOfPresentedViewInContainerView()
  }

  private func layoutResultsView() {
    searchResultsView.addSubview(resultsTableView)
    resultsTableView.translatesAutoresizingMaskIntoConstraints = false

    NSLayoutConstraint.activate([
      resultsTableView.topAnchor.constraint(equalTo: searchResultsView.topAnchor),
      resultsTableView.leadingAnchor.constraint(equalTo: searchResultsView.leadingAnchor),
      resultsTableView.trailingAnchor.constraint(equalTo: searchResultsView.trailingAnchor),
      resultsTableView.bottomAnchor.constraint(equalTo: searchResultsView.bottomAnchor),
    ])
  }

  private func layoutHistoryView() {
    addChild(historyViewController)
    searchResultsView.addSubview(historyViewController.view)
    historyViewController.view.translatesAutoresizingMaskIntoConstraints = false

    NSLayoutConstraint.activate([
      historyViewController.view.topAnchor.constraint(equalTo: searchResultsView.topAnchor),
      historyViewController.view.leadingAnchor.constraint(equalTo: searchResultsView.leadingAnchor),
      historyViewController.view.trailingAnchor.constraint(equalTo: searchResultsView.trailingAnchor),
      historyViewController.view.bottomAnchor.constraint(equalTo: searchResultsView.bottomAnchor),
    ])
    historyViewController.didMove(toParent: self)
  }

  private func layoutSearchNoResultsView() {
    searchNoResultsView.translatesAutoresizingMaskIntoConstraints = false
    searchResultsView.addSubview(searchNoResultsView)
    NSLayoutConstraint.activate([
      searchNoResultsView.topAnchor.constraint(equalTo: searchResultsView.topAnchor),
      searchNoResultsView.leadingAnchor.constraint(equalTo: searchResultsView.leadingAnchor),
      searchNoResultsView.trailingAnchor.constraint(equalTo: searchResultsView.trailingAnchor),
      searchNoResultsView.bottomAnchor.constraint(equalTo: searchResultsView.bottomAnchor),
    ])
  }

  private func layoutSearchingView() {
    searchResultsView.insertSubview(searchingActivityView, at: 0)
    searchingActivityView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      searchingActivityView.leadingAnchor.constraint(equalTo: searchResultsView.leadingAnchor),
      searchingActivityView.trailingAnchor.constraint(equalTo: searchResultsView.trailingAnchor),
      searchingActivityView.topAnchor.constraint(equalTo: searchResultsView.topAnchor),
      searchingActivityView.bottomAnchor.constraint(equalTo: searchResultsView.bottomAnchor),
    ])
  }

  // MARK: - Handle Presentation Steps

  private func updateFrameOfPresentedViewInContainerView() {
    guard !isUpdatingFrame, !isClosing else { return }
    isUpdatingFrame = true
    defer { isUpdatingFrame = false }
    presentationContainerSize = view.bounds.size
    presentationStepsController.updateFrame()
    view.setNeedsLayout()
  }

  @objc
  private func handleTapOutside(_ gesture: UITapGestureRecognizer) {
    let location = gesture.location(in: view)
    if resultsTableView.frame.contains(location), searchResults.isEmpty {
      headerView.setIsSearching(false)
    }
  }

  @objc
  private func handlePan(_ gesture: UIPanGestureRecognizer) {
    interactor?.handle(.didStartDraggingSearch)
    presentationStepsController.handlePan(gesture)
  }

  private var presentationUpdateHandler: (ModalPresentationStepsController<SearchOnMapModalPresentationStep>.StepUpdate) -> Void {
    { [weak self] update in
      guard let self else { return }
      switch update {
      case .didClose:
        self.interactor?.handle(.closeSearch)
      case .didUpdateFrame(let frame):
        self.presentationFrameDidChange(frame)
        self.interactor?.handle(.updateVisibleAreaInsets(visibleAreaInsets(for: frame)))
        self.updateDimView(for: frame)
      case .didUpdateStep(let step):
        self.interactor?.handle(.didUpdatePresentationStep(step))
      }
    }
  }

  private func visibleAreaInsets(for frame: CGRect) -> UIEdgeInsets {
    let isCompact = traitCollection.verticalSizeClass == .compact
    let bottom = (isCompact || isiPad) ? 0 : frame.height - frame.origin.y
    // A centered search overlay has no left-edge occlusion to subtract from the map.
    return UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
  }

  private func updateDimView(for frame: CGRect) {
    guard let dimView else { return }
    let currentTop = frame.origin.y
    let maxTop = presentationStepsController.maxAvailableFrame.origin.y
    let alpha = (1 - (currentTop - maxTop) / Constants.dimViewThreshold) * Constants.dimAlpha
    let isCloseToTop = currentTop - maxTop < Constants.dimViewThreshold
    let isPortrait = view.window?.windowScene?.interfaceOrientation.isPortrait ?? true
    let shouldDim = isCloseToTop && isPortrait
    UIView.animate(withDuration: AppConstants.fastAnimationDuration) {
      dimView.alpha = shouldDim ? alpha : 0
      dimView.isHidden = !shouldDim
    }
  }

  // MARK: - Handle Content Updates

  private func setContent(_ content: Content) {
    switch content {
    case .historyAndCategory:
      historyViewController.reloadSearchHistory()
    case .results(let results):
      if searchResults != results {
        searchResults = results
        resultsTableView.reloadData()
      }
    case .noResults:
      searchResults = .empty
      resultsTableView.reloadData()
    case .searching:
      break
    }
    headerView.setSeparatorHidden(content == .historyAndCategory)
    showView(viewToShow(for: content))
  }

  private func viewToShow(for content: Content) -> UIView {
    switch content {
    case .historyAndCategory:
      return historyViewController.view
    case .results:
      return resultsTableView
    case .noResults:
      return searchNoResultsView
    case .searching:
      return searchingActivityView
    }
  }

  private func showView(_ view: UIView) {
    let viewsToHide: [UIView] = [resultsTableView,
                                 historyViewController.view,
                                 searchNoResultsView,
                                 searchingActivityView].filter { $0 != view }
    viewsToHide.forEach { $0.isHidden = true; $0.alpha = 0 }
    view.isHidden = false
    view.alpha = 1
  }

  private func setIsSearching(_ isSearching: Bool) {
    headerView.setIsSearching(isSearching)
  }

  private func setSearchText(_ text: String?) {
    if let text {
      headerView.setSearchText(text)
    }
  }
}

// MARK: - Public methods

extension SearchOnMapViewController: SearchOnMapView {
  func selectOutdoorSearch(_ kind: MikshatObservationKind) {
    headerView.setSearchText("")
    interactor?.handle(.clearButtonDidTap)
    historyViewController.selectOutdoor(kind)
    setContent(.historyAndCategory)
    presentationStepsController.setStep(.expanded)
  }

  func render(_ viewModel: ViewModel) {
    guard !isClosing, lastRenderedModel != viewModel else { return }
    lastRenderedModel = viewModel
    headerView.setRoutePointActions(viewModel.routePointActions)
    historyViewController.setOutdoorTabsEnabled(viewModel.routePointActions == nil)
    setContent(viewModel.contentState)
    setIsSearching(viewModel.isTyping)
    setSearchText(viewModel.searchingText)
    presentationStepsController.setStep(viewModel.presentationStep)
  }

  func show() {
    interactor?.handle(.openSearch)
  }

  func close() {
    guard !isClosing else { return }
    isClosing = true
    mapPointPickerViewController?.close()
    mapPointPickerViewController = nil
    headerView.setIsSearching(false)
    updateDimView(for: presentationStepsController.hiddenFrame)
    willMove(toParent: nil)
    presentationStepsController.close { [weak self] in
      self?.view.removeFromSuperview()
      self?.removeFromParent()
    }
  }

  func showMapPointPicker(title: String) {
    guard mapPointPickerViewController == nil else { return }
    guard let mapViewController = parent else {
      fatalError("SearchOnMapViewController is detached from its map controller")
    }

    let picker = MapPointPickerViewController(title: title,
                                              hint: L("choose_point_on_map_hint"),
                                              enableBounds: false,
                                              initialMercatorPosition: nil,
                                              shouldChangeViewport: false)
    picker.doneHandler = { [weak self] point in
      self?.mapPointPickerViewController = nil
      self?.interactor?.handle(.didSelectMapPoint(point))
    }
    picker.cancelHandler = { [weak self] in
      self?.mapPointPickerViewController = nil
      self?.interactor?.handle(.didCancelMapPoint)
    }
    mapPointPickerViewController = picker
    picker.present(in: mapViewController)
  }
}

// MARK: - ModallyPresentedViewController

extension SearchOnMapViewController: ModallyPresentedViewController {
  func presentationFrameDidChange(_ frame: CGRect) {
    // Content callbacks use the amount below the viewport. A bounded centered
    // sheet has no overflow even when its safe-area origin is greater than zero.
    var contentFrame = frame
    contentFrame.origin.y = max(0, frame.maxY - view.bounds.maxY)
    resultsTableView.contentInset.bottom = contentFrame.origin.y
    historyViewController.presentationFrameDidChange(contentFrame)
    searchNoResultsView.presentationFrameDidChange(contentFrame)
    searchingActivityView.presentationFrameDidChange(contentFrame)
    updateCoordinateViewport(sheetFrame: frame)
  }
}

// MARK: - UITableViewDataSource

extension SearchOnMapViewController: UITableViewDataSource {
  func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
    searchResults.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let result = searchResults[indexPath.row]
    switch result.itemType {
    case .regular:
      let cell = tableView.dequeueReusableCell(cell: SearchCommonCell.self, indexPath: indexPath)
      cell.configure(with: result, isPartialMatching: searchResults.hasPartialMatch)
      return cell
    case .suggestion:
      let cell = tableView.dequeueReusableCell(cell: SearchSuggestionCell.self, indexPath: indexPath)
      cell.configure(with: result, isPartialMatching: true)
      cell.isLastCell = indexPath.row == searchResults.suggestionsCount - 1
      return cell
    @unknown default:
      fatalError("Unknown item type")
    }
  }
}

// MARK: - UITableViewDelegate

extension SearchOnMapViewController: UITableViewDelegate {
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let result = searchResults[indexPath.row]
    interactor?.handle(.didSelectResult(result, withQuery: headerView.searchQuery))
    tableView.deselectRow(at: indexPath, animated: true)
  }

  func scrollViewWillBeginDragging(_: UIScrollView) {
    interactor?.handle(.didStartDraggingSearch)
  }
}

// MARK: - SearchOnMapHeaderViewDelegate

extension SearchOnMapViewController: SearchOnMapHeaderViewDelegate {
  func searchBarTextDidBeginEditing(_: UISearchBar) {
    interactor?.handle(.didStartTyping)
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    if historyViewController.updateOutdoorQuery(searchText) {
      setContent(.historyAndCategory)
      return
    }
    guard !searchText.isEmpty else {
      interactor?.handle(.clearButtonDidTap)
      return
    }
    interactor?.handle(.didType(SearchQuery(searchText, locale: searchBar.textInputMode?.primaryLanguage, source: .typedText)))
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    if historyViewController.updateOutdoorQuery(searchBar.text ?? "") {
      headerView.setIsSearching(false)
      return
    }
    guard let searchText = searchBar.text, !searchText.isEmpty else { return }
    interactor?.handle(.searchButtonDidTap(SearchQuery(searchText, locale: searchBar.textInputMode?.primaryLanguage, source: .typedText)))
  }

  func cancelButtonDidTap() {
    interactor?.handle(.closeSearch)
  }

  func grabberDidTap() {
    interactor?.handle(.didUpdatePresentationStep(.expanded))
  }

  func currentLocationButtonDidTap() {
    interactor?.handle(.currentLocationButtonDidTap)
  }

  func chooseOnMapButtonDidTap() {
    interactor?.handle(.chooseOnMapButtonDidTap)
  }
}

// MARK: - SearchTabViewControllerDelegate

extension SearchOnMapViewController: SearchTabViewControllerDelegate {
  func searchTabController(_: SearchTabViewController, didSearch query: SearchQuery) {
    interactor?.handle(.didSelect(query))
  }
}

// MARK: - UIGestureRecognizerDelegate

extension SearchOnMapViewController: UIGestureRecognizerDelegate {
  func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
    true
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
    if gestureRecognizer is UIPanGestureRecognizer, otherGestureRecognizer is UIPanGestureRecognizer {
      // threshold is used to soften transition from the internal scroll zero content offset
      return internalScrollViewContentOffset < Constants.panGestureThreshold
    }
    return false
  }
}

// MARK: - ScrollViewDelegate

extension SearchOnMapViewController: UIScrollViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    let hasContainerReachedTheTop = Int(availableAreaView.frame.origin.y) > Int(presentationStepsController.maxAvailableFrame.origin.y)
    let scrollViewHasZeroContentOffset = internalScrollViewContentOffset == 0
    let shouldLockScrollView = hasContainerReachedTheTop && scrollViewHasZeroContentOffset
    if shouldLockScrollView {
      scrollView.contentOffset.y = 0
    }
    internalScrollViewContentOffset = scrollView.contentOffset.y
  }

  func scrollViewWillEndDragging(_: UIScrollView, withVelocity _: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
    // lock internal scroll view when the user fast scrolls screen to the top
    if internalScrollViewContentOffset == 0 {
      targetContentOffset.pointee = .zero
    }
  }
}
