@testable import Organic_Maps__Debug_
import CoreLocation
import UIKit
import XCTest

/// Actual app-hosted UIKit interactions. Data providers and files below are
/// explicit test fixtures; these tests do not establish active Metal rendering,
/// physical rotation, live observation accuracy or a real download licence.
final class MikshatOutdoorIntegrationTests: XCTestCase {
  @MainActor
  func testSettingsOutdoorRowsNavigateAndWeatherStripSwitchPersists() async throws {
    let key = MikshatWeatherStrip.visibilityPreference
    let previous = UserDefaults.standard.object(forKey: key)
    defer { restorePreference(previous, key: key) }
    let settings = try XCTUnwrap(SettingsBuilder.buildRoot() as? RootSettingsViewController)
    let navigation = MWMNavigationController(rootViewController: settings)
    let host = try OutdoorUIKitHost(navigation)
    defer { host.close() }
    let source = try await settingsSource(settings)
    for item in [RootSettings.offlineWeather, .offlineObservations, .offlineImagery, .weatherStrip] {
      XCTAssertNotNil(source.indexPath(for: item), "The new tool must be reachable from real Settings")
    }
    let toggle = try settingsSwitch(settings, source: source, item: .weatherStrip)
    // Hiding is deterministic and cannot start the live weather provider.
    let requested = false
    toggle.isOn = requested
    toggle.sendActions(for: .valueChanged)
    XCTAssertEqual(UserDefaults.standard.bool(forKey: key), requested)
    let reloaded = try XCTUnwrap(SettingsBuilder.buildRoot() as? RootSettingsViewController)
    navigation.setViewControllers([reloaded], animated: false)
    let reloadedSource = try await settingsSource(reloaded)
    XCTAssertEqual(try settingsSwitch(reloaded, source: reloadedSource, item: .weatherStrip).isOn, requested)
    navigation.setViewControllers([settings], animated: false)
    try capture(host.window, name: "outdoor-settings")

    for (item, expectedType) in [(RootSettings.offlineWeather, MikshatOfflineWeatherViewController.self as UIViewController.Type),
                                 (.offlineObservations, MikshatOfflineObservationsViewController.self),
                                 (.offlineImagery, MikshatOfflineMapsViewController.self)] {
      navigation.setViewControllers([settings], animated: false)
      let path = try XCTUnwrap(source.indexPath(for: item))
      settings.tableView(settings.tableView, didSelectRowAt: path)
      try await waitFor("The real Settings row must push its matching manager") {
        navigation.topViewController.map { type(of: $0) == expectedType } == true &&
          navigation.topViewController?.viewIfLoaded?.window === host.window
      }
      XCTAssertFalse(navigation.isNavigationBarHidden, "Offline managers must satisfy the app navigation contract")
      if let weather = navigation.topViewController as? MikshatOfflineWeatherViewController {
        XCTAssertTrue(weather.navigationItem.rightBarButtonItem?.isEnabled == true,
                      "Settings must supply the actual map region selector")
      }
      if let imagery = navigation.topViewController as? MikshatOfflineMapsViewController {
        let text = descendants(imagery.view).compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(text.contains(L("mikshat_google_offline_not_available")))
        XCTAssertFalse(descendants(imagery.view).contains { $0 is UIButton },
                       "The licence explanation must not offer an unsupported Google download")
      }
    }
  }

  @MainActor
  func testRegionPickerCancelRestoresRealNavigationWithoutCompleting() async throws {
    let map = try XCTUnwrap(MapViewController.shared())
    let navigation = try XCTUnwrap(map.navigationController)
    let originalStack = navigation.viewControllers
    let originalChildren = map.children
    let settings = SettingsBuilder.buildRoot()
    var selectionCount = 0
    var picker: UIViewController?
    defer {
      if let picker, picker.parent != nil {
        // Failure cleanup only; all success assertions precede this fallback.
        picker.willMove(toParent: nil)
        picker.view.removeFromSuperview()
        picker.removeFromParent()
      }
      navigation.setViewControllers(originalStack, animated: false)
    }
    navigation.setViewControllers([map, settings], animated: false)
    settings.loadViewIfNeeded()
    let expectedStack = navigation.viewControllers
    MikshatRegionPicker.present(from: settings, title: L("mikshat_offline_weather_title")) { _ in selectionCount += 1 }
    picker = try XCTUnwrap(map.children.first { child in !originalChildren.contains { $0 === child } })
    let controller = try XCTUnwrap(picker)
    XCTAssertEqual(navigation.viewControllers.count, 1)
    XCTAssertTrue(navigation.topViewController === map)
    XCTAssertTrue(controller.view.window === map.view.window)
    XCTAssertFalse(controller.view.window == nil)
    controller.view.setNeedsLayout()
    controller.view.layoutIfNeeded()
    let corners = descendants(controller.view).compactMap { $0 as? UIButton }
      .filter { $0.accessibilityLabel?.hasPrefix(L("mikshat_region_corner")) == true }
    XCTAssertEqual(corners.count, 4)
    for corner in corners {
      XCTAssertGreaterThanOrEqual(corner.bounds.width, 44)
      XCTAssertGreaterThanOrEqual(corner.bounds.height, 44)
      XCTAssertTrue(controller.view.bounds.contains(corner.center))
    }
    let cancel = try button(titled: L("cancel"), in: controller.view)
    XCTAssertGreaterThanOrEqual(cancel.bounds.height, 44)
    XCTAssertFalse(controller.view.hasAmbiguousLayout)
    try capture(controller.view, name: "outdoor-region-selection")
    cancel.sendActions(for: .touchUpInside)
    XCTAssertNil(controller.parent)
    XCTAssertNil(controller.view.window)
    XCTAssertEqual(selectionCount, 0, "Cancellation must not start a package download")
    XCTAssertEqual(navigation.viewControllers.count, expectedStack.count)
    XCTAssertTrue(zip(navigation.viewControllers, expectedStack).allSatisfy { $0 === $1 })
  }

  @MainActor
  func testOutdoorSearchTabsKeepTypedQueryInTheirObservationPageAndReturnToHistory() async throws {
    let map = try XCTUnwrap(MapViewController.shared())
    map.loadViewIfNeeded()
    let manager = map.searchManager
    manager.close()
    try await waitFor("Any previous search must close before this interaction") { !manager.isSearching }
    manager.startSearching(isRouting: false)
    let search = try XCTUnwrap(manager.viewController)
    defer { manager.close() }
    search.selectOutdoorSearch(.spring)
    let tabs = try XCTUnwrap(search.children.compactMap { $0 as? SearchTabViewController }.first)
    let segmented = try XCTUnwrap(find("search.outdoorTabs", in: tabs.view) as? UISegmentedControl)
    let bar = try XCTUnwrap(descendants(search.view).compactMap { $0 as? UISearchBar }.first)
    XCTAssertEqual(segmented.numberOfSegments, 3)
    XCTAssertEqual(segmented.selectedSegmentIndex, 1)
    let observation = try XCTUnwrap(tabs.children.compactMap { $0 as? MikshatObservationsViewController }.first)
    bar.text = "explicit test query"
    bar.delegate?.searchBar?(bar, textDidChange: "explicit test query")
    bar.delegate?.searchBarSearchButtonClicked?(bar)
    XCTAssertEqual(segmented.selectedSegmentIndex, 1)
    XCTAssertTrue(tabs.children.first === observation,
                  "Submitting an outdoor query must retain its actual observation page")
    segmented.selectedSegmentIndex = 2
    segmented.sendActions(for: .valueChanged)
    XCTAssertNotNil(tabs.children.compactMap { $0 as? MikshatObservationsViewController }.first)
    XCTAssertEqual(bar.text, "", "Changing tabs must clear the old query through the real search interactor")
    segmented.selectedSegmentIndex = 0
    segmented.sendActions(for: .valueChanged)
    XCTAssertEqual(tabs.children.count, 1)
    XCTAssertTrue(tabs.children[0] is SearchHistoryViewController)
    XCTAssertNil(observation.parent)
    manager.close()
    try await waitFor("The actual search child must detach after closing") { search.parent == nil }
  }

  @MainActor
  func testSavedObservationCardsFilterAndSelectTheirOriginalGeometry() async throws {
    let fixture = try await observationFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    var selections: [MikshatObservation] = []
    let controller = MikshatObservationsViewController(kind: .spring, locationProvider: { Self.location },
                                                       store: fixture.store) { selections.append($0) }
    let host = try OutdoorUIKitHost(controller)
    defer { host.close() }
    let table = try XCTUnwrap(find("observations.results", in: controller.view) as? UITableView)
    try await waitFor("The actual observation table must load the two saved fixture cards") {
      table.numberOfRows(inSection: 0) == 2
    }
    controller.updateQuery("Fixture Spring B")
    try await waitFor("Typing must filter the saved cards without a network provider") {
      table.numberOfRows(inSection: 0) == 1
    }
    table.layoutIfNeeded()
    let cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)))
    let text = descendants(cell).compactMap { ($0 as? UILabel)?.text }.joined(separator: "\n")
    XCTAssertTrue(text.contains("Fixture Spring B"))
    XCTAssertTrue(text.contains("Synthetic UI fixture provider"), "Provenance must remain visible")
    try capture(host.window, name: "outdoor-observation-cards-fixture")
    table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 0, section: 0))
    XCTAssertEqual(selections.map(\.id), ["ui-spring-b"])
    XCTAssertEqual(selections.first?.geometry, fixture.collection.features[1].geometry)
    XCTAssertEqual(selections.first?.observedAt, fixture.collection.features[1].observedAt)
    let calls = await fixture.client.count
    XCTAssertEqual(calls, 0)
  }

  @MainActor
  func testObservationScreenExplainsMissingLocationAndProvider() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = OutdoorUnavailableObservationClient()
    let store = MikshatObservationsStore(directory: directory, client: client)
    var location: CLLocation?
    let controller = MikshatObservationsViewController(kind: .water, locationProvider: { location }, store: store) { _ in
      XCTFail("An unavailable feed must not invent a selectable point")
    }
    let host = try OutdoorUIKitHost(controller)
    defer { host.close() }
    let status = try XCTUnwrap(find("observations.status", in: controller.view) as? UILabel)
    let table = try XCTUnwrap(find("observations.results", in: controller.view) as? UITableView)
    try await waitFor("A missing location must have its own explanation") {
      status.text == L("mikshat_observation_location_needed")
    }
    location = Self.location
    controller.updateQuery("")
    try await waitFor("An absent provider must remain explicit after a valid position arrives") {
      status.text == L("mikshat_observation_provider_unavailable")
    }
    XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
    let calls = await client.count
    XCTAssertEqual(calls, 0)
  }

  @MainActor
  func testOfflineObservationsRetainSavedPackagesWithoutAProvider() async throws {
    let fixture = try await observationFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    var selections = 0
    let controller = MikshatOfflineObservationsViewController(store: fixture.store) { _, _ in selections += 1 }
    let host = try OutdoorUIKitHost(controller)
    defer { host.close() }
    let table = try XCTUnwrap(find("observations.offline.packages", in: controller.view) as? UITableView)
    let add = try XCTUnwrap(find("observations.offline.add", in: controller.view) as? UIButton)
    let status = try XCTUnwrap(find("observations.offline.status", in: controller.view) as? UILabel)
    try await waitFor("Saved packages must remain listed when the online provider is absent") {
      table.numberOfRows(inSection: 0) == 1 && status.text == L("mikshat_observation_provider_unavailable")
    }
    XCTAssertFalse(add.isEnabled)
    XCTAssertEqual(selections, 0)
    table.layoutIfNeeded()
    let cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)))
    XCTAssertEqual(cell.textLabel?.text, "Synthetic UI saved region")
    XCTAssertTrue(cell.detailTextLabel?.text?.contains("Synthetic UI fixture provider") == true)
    XCTAssertTrue(cell.accessibilityIdentifier?.hasPrefix("observations.offline.region.") == true)
    try capture(host.window, name: "outdoor-offline-observations-fixture")
    let calls = await fixture.client.count
    XCTAssertEqual(calls, 0)
  }

  @MainActor
  func testOfflineWeatherRegionSelectionShowsEstimateBeforeAnyRequest() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = OutdoorNoForecastClient()
    let store = MikshatOfflineWeatherStore(directory: directory, client: client)
    let bounds = MikshatWeatherRegionBounds(south: 24.70, north: 24.72, west: 46.60, east: 46.62)
    var selectors = 0
    let controller = MikshatOfflineWeatherViewController(store: store) { _, done in
      selectors += 1
      done(bounds, "Synthetic UI weather region")
    }
    let host = try OutdoorUIKitHost(UINavigationController(rootViewController: controller))
    defer { host.close() }
    let item = try XCTUnwrap(controller.navigationItem.rightBarButtonItem)
    XCTAssertTrue(item.isEnabled)
    let action = try XCTUnwrap(item.action)
    XCTAssertTrue(UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil))
    try await waitFor("A region choice must first present the real estimate confirmation") {
      controller.presentedViewController is UIAlertController && controller.presentedViewController?.isBeingPresented == false
    }
    let alert = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
    XCTAssertEqual(selectors, 1)
    XCTAssertEqual(alert.title, L("mikshat_offline_weather_add"))
    XCTAssertEqual(alert.textFields?.first?.text, "Synthetic UI weather region")
    XCTAssertFalse(alert.message?.isEmpty ?? true)
    XCTAssertEqual(Set(alert.actions.compactMap(\.title)), Set([L("cancel"), L("mikshat_offline_weather_download")]))
    let calls = await client.count
    XCTAssertEqual(calls, 0, "Region selection and reviewing estimates must not start a download")
    let packs = await store.list()
    XCTAssertTrue(packs.isEmpty)
    try capture(host.window, name: "outdoor-offline-weather-confirm-fixture")
  }

  @MainActor
  func testRainPanelUnavailableStateDisablesPlaybackAndCloses() async throws {
    let client = OutdoorNoForecastClient()
    var frames: [MikshatRainFrame?] = []
    var closes = 0
    let controller = MikshatRainViewController(
      archiveClient: MikshatRainArchiveClient(endpoint: URL(string: "http://invalid.example/ui-fixture")),
      forecastClient: client) { frames.append($0) }
    controller.onClose = { closes += 1 }
    let host = try OutdoorUIKitHost(controller)
    defer { host.close() }
    let status = try XCTUnwrap(find("mikshat.rain.status", in: controller.view) as? UILabel)
    try await waitFor("An unconfigured/invalid archive must render the actual unavailable state") {
      status.text == L("mikshat_rain_history_unavailable")
    }
    XCTAssertFalse(try XCTUnwrap(find("mikshat.rain.timeline", in: controller.view) as? UISlider).isEnabled)
    XCTAssertFalse(try XCTUnwrap(find("mikshat.rain.play", in: controller.view) as? UIButton).isEnabled)
    XCTAssertTrue(frames.allSatisfy { $0 == nil }, "An unavailable archive must not manufacture rain frames")
    try capture(host.window, name: "outdoor-rain-unavailable")
    let close = try XCTUnwrap(find("mikshat.rain.close", in: controller.view) as? UIButton)
    close.sendActions(for: .touchUpInside)
    XCTAssertEqual(closes, 1)
    let calls = await client.count
    XCTAssertEqual(calls, 0, "Opening observed history must not request forecast data")
  }

  private static var location: CLLocation {
    CLLocation(coordinate: .init(latitude: 24.8, longitude: 46.7), altitude: 0,
               horizontalAccuracy: 5, verticalAccuracy: -1, timestamp: Date())
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("outdoor-ui-fixture-" + UUID().uuidString)
  }

  private func observationFixture() async throws -> (directory: URL, store: MikshatObservationsStore,
    client: OutdoorUnavailableObservationClient, collection: MikshatObservationCollection) {
    let directory = temporaryDirectory()
    let client = OutdoorUnavailableObservationClient()
    let date = Date(timeIntervalSince1970: 1_770_890_400)
    let store = MikshatObservationsStore(directory: directory, client: client, now: { date })
    let features: [[String: Any]] = [("a", "Fixture Spring A", 46.60), ("b", "Fixture Spring B", 46.72)].map { item in
      let (id, name, west) = item
      let ring: [[Double]] = [[west, 24.7], [west + 0.04, 24.7], [west + 0.04, 24.9], [west, 24.9], [west, 24.7]]
      return ["type": "Feature", "id": "ui-spring-" + id,
       "geometry": ["type": "Polygon", "coordinates": [ring]],
       "properties": ["kind": "spring", "name": name, "countryCode": "SA", "observedAt": "2026-02-11T09:00:00Z",
                      "areaSquareMeters": 2_000_000, "density": "moderate", "trend": "unknown", "quality": "good", "landUse": "natural"]]
    }
    let data = try JSONSerialization.data(withJSONObject: [
      "type": "FeatureCollection", "schemaVersion": 1, "generatedAt": "2026-02-12T10:00:00Z",
      "source": ["identifier": "ui-test-only", "name": "Synthetic UI fixture provider", "license": "test-only",
                 "landUseMaskVersion": "fixture-1"],
      "exclusions": ["urban": true, "farms": true, "permanentWater": true, "irrigation": true], "features": features
    ])
    let package = try await store.importGeoJSON(data, name: "Synthetic UI saved region",
      region: .init(south: 24.6, west: 46.5, north: 25, east: 46.9))
    return (directory, store, client, package.collection)
  }

  @MainActor
  private func settingsSource(_ controller: RootSettingsViewController) async throws
    -> UITableViewDiffableDataSource<RootSettingsSection, RootSettings> {
    controller.loadViewIfNeeded()
    try await waitFor("The actual Settings snapshot must load") { controller.tableView.numberOfSections > 0 }
    return try XCTUnwrap(controller.tableView.dataSource as? UITableViewDiffableDataSource<RootSettingsSection, RootSettings>)
  }

  @MainActor
  private func settingsSwitch(_ controller: RootSettingsViewController,
    source: UITableViewDiffableDataSource<RootSettingsSection, RootSettings>, item: RootSettings) throws -> UISwitch {
    let path = try XCTUnwrap(source.indexPath(for: item))
    controller.tableView.scrollToRow(at: path, at: .middle, animated: false)
    controller.tableView.layoutIfNeeded()
    let cell = try XCTUnwrap(controller.tableView.cellForRow(at: path))
    return try XCTUnwrap(descendants(cell).compactMap { $0 as? UISwitch }.first)
  }

  @MainActor
  private func waitFor(_ message: String, condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(6)
    while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
    guard condition() else {
      XCTFail(message)
      throw NSError(domain: "MikshatOutdoorIntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
  }

  @MainActor
  private func button(titled title: String, in view: UIView) throws -> UIButton {
    try XCTUnwrap(descendants(view).compactMap { $0 as? UIButton }.first { $0.title(for: .normal) == title })
  }

  @MainActor
  private func find(_ identifier: String, in view: UIView) -> UIView? {
    descendants(view).first { $0.accessibilityIdentifier == identifier }
  }

  @MainActor
  private func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }

  @MainActor
  private func capture(_ view: UIView, name: String) throws {
    view.layoutIfNeeded()
    XCTAssertFalse(view.bounds.isEmpty)
    var rendered = false
    let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
      rendered = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
    }
    XCTAssertTrue(rendered, "Capture must come from the real UIKit hierarchy")
    let data = try XCTUnwrap(image.pngData())
    let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MikshatOutdoorTestImages", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    let paths = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    let images = try paths.map { ["name": $0.lastPathComponent, "bytes": try Data(contentsOf: $0).count] as [String: Any] }
    let manifest: [String: Any] = ["images": images,
      "scope": "Actual app-hosted UIKit; observation/weather data are explicit fixtures; no active Metal or physical rotation claim"]
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
      .write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    add(XCTAttachment(image: image))
  }

  private func restorePreference(_ value: Any?, key: String) {
    if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
  }
}

private actor OutdoorUnavailableObservationClient: MikshatObservationClient {
  nonisolated let isConfigured = false
  private(set) var count = 0
  func fetch(region: MikshatObservationRegion, kinds: Set<MikshatObservationKind>) async throws -> MikshatObservationCollection {
    count += 1
    throw MikshatObservationError.providerNotConfigured
  }
}

private actor OutdoorNoForecastClient: MikshatWeatherForecastClient {
  private(set) var count = 0
  func fetch(for coordinate: MikshatWeatherCoordinate, now: Date) async throws -> MikshatWeatherForecast {
    count += 1
    throw URLError(.notConnectedToInternet)
  }
}

@MainActor
private final class OutdoorUIKitHost {
  let window: UIWindow
  private weak var previousKeyWindow: UIWindow?

  init(_ controller: UIViewController) throws {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .filter { $0.session.role == .windowApplication && $0.activationState != .unattached && $0.activationState != .background }
    let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
    previousKeyWindow = scene.windows.first { $0.isKeyWindow }
    window = UIWindow(windowScene: scene)
    window.frame = scene.coordinateSpace.bounds
    window.rootViewController = controller
    window.makeKeyAndVisible()
    window.layoutIfNeeded()
  }

  func close() {
    window.rootViewController?.dismiss(animated: false)
    window.isHidden = true
    window.rootViewController = nil
    previousKeyWindow?.makeKey()
  }
}
