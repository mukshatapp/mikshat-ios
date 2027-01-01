@testable import Organic_Maps__Debug_
import XCTest
import UIKit

final class MikshatFieldFeatureTests: XCTestCase {
  @MainActor
  func testWindHUDPreservesZeroAndUnknownDirection() throws {
    let hud = MikshatMapWeatherHUD()
    let now = Date()
    let sample = MikshatWeatherSample(time: now, temperatureC: 0, windSpeedKmh: 0,
                                      windDirectionDegrees: 0, windGustsKmh: nil, weatherCode: nil, isDay: nil)
    let snapshot = MikshatWeatherSnapshot(coordinate: .init(latitude: 24.7, longitude: 46.7),
                                         fetchedAt: now, timeZoneIdentifier: "Asia/Riyadh", current: sample, hourly: [sample])
    hud.render(snapshot: snapshot, mapBearing: 90, cached: false, locationUnavailable: false)
    XCTAssertFalse(hud.accessibilityValue?.contains("—") ?? true)
    XCTAssertEqual(hud.subviews.flatMap(descendants).compactMap { $0 as? UIImageView }.filter(\.isHidden).count, 0)
    hud.render(snapshot: nil, mapBearing: nil, cached: false, locationUnavailable: true)
    XCTAssertTrue(hud.accessibilityValue?.contains("—") ?? false)
    XCTAssertTrue(hud.accessibilityValue?.contains(L("mikshat_location_unavailable")) ?? false)
  }

  @MainActor
  func testWeatherCacheCannotMasqueradeAsCurrentOrAnotherLocation() {
    let now = Date(), location = MikshatWeatherCoordinate(latitude: 24.7, longitude: 46.7)
    let sample = MikshatWeatherSample(time: now, temperatureC: 21, windSpeedKmh: 16,
                                      windDirectionDegrees: 0, windGustsKmh: nil, weatherCode: nil, isDay: nil)
    let snapshot = MikshatWeatherSnapshot(coordinate: location, fetchedAt: now,
                                         timeZoneIdentifier: "Asia/Riyadh", current: sample, hourly: [sample])
    XCTAssertTrue(MikshatWeatherHUDPolicy.usable(snapshot, at: location, now: now))
    XCTAssertFalse(MikshatWeatherHUDPolicy.usable(snapshot, at: location, now: now.addingTimeInterval(5401)))
    XCTAssertFalse(MikshatWeatherHUDPolicy.usable(snapshot, at: .init(latitude: 25.7, longitude: 46.7), now: now))
    XCTAssertNil(MikshatFieldMath.windAngle(from: 0, mapBearing: nil))
  }

  func testFloodClassificationDoesNotTreatBlueWaterAsFlood() {
    XCTAssertTrue(MikshatWaterSearch.observedFlood(red: 255, green: 255, blue: 0, alpha: 255))
    XCTAssertTrue(MikshatWaterSearch.observedFlood(red: 250, green: 30, blue: 36, alpha: 255))
    XCTAssertFalse(MikshatWaterSearch.observedFlood(red: 0, green: 0, blue: 255, alpha: 255))
    XCTAssertFalse(MikshatWaterSearch.observedFlood(red: 250, green: 30, blue: 36, alpha: 0))
  }

  @MainActor
  func testExistingQiblaAndSeasonalSourceProduceRealUIKitImages() async throws {
    _ = try await MikshatSeasonalSource.shared.online()
    let cases: [(String, () -> UIViewController)] = [
      ("qibla-prayers", { MikshatCompassViewController(target: nil, name: L("mikshat_qibla_prayers")) }),
      ("spring-source-seasonal", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .source)) }),
      ("spring-downloads-seasonal", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .downloads)) }),
      ("field-search", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .search)) }),
    ]
    for (name, make) in cases {
      for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
        for style in [UIUserInterfaceStyle.light, .dark] {
        let controller = make()
        let window = host(controller, size: size, style: style)
        defer {
          window.isHidden = true
          window.rootViewController = nil
        }
        if controller is MikshatCompassViewController {
          let date = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "mikshat.qibla.date" })
          let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let text = date.text, !text.isEmpty else { return false }
            return !text.contains(L("mikshat_field_unavailable"))
          }, object: nil)
          await fulfillment(of: [loaded], timeout: 5)
        }
        if let navigation = controller as? UINavigationController {
          let content = try XCTUnwrap(navigation.topViewController)
          let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.descendants(content.view).compactMap { $0 as? UILabel }.contains {
              $0.text == L("mikshat_seasonal_active_experimental")
            }
          }, object: nil)
          await fulfillment(of: [loaded], timeout: 10)
        }
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.view.hasAmbiguousLayout)
        if let navigation = controller as? UINavigationController {
          let content = try XCTUnwrap(navigation.topViewController)
          let background = try XCTUnwrap(content.view.backgroundColor).resolvedColor(with: content.traitCollection)
          XCTAssertTrue(navigation.isNavigationBarHidden)
          for identifier in ["mikshat.field.close", "mikshat.field.refresh"] {
            let control = try XCTUnwrap(descendants(content.view).compactMap { $0 as? UIButton }
              .first { $0.accessibilityIdentifier == identifier })
            XCTAssertGreaterThanOrEqual(control.bounds.width, 44)
            XCTAssertGreaterThanOrEqual(control.bounds.height, 44)
            XCTAssertFalse(control.accessibilityLabel?.isEmpty ?? true)
            try assertVisibleNavigationSymbol(control, in: content.view, background: background, name: name)
          }
        }
        let suffix = size.width > size.height ? "landscape" : "portrait"
        let appearance = style == .dark ? "dark" : "light"
        try capture(controller.view, name: name + "-" + suffix + "-" + appearance)
        if let compass = controller as? MikshatCompassViewController {
          XCTAssertNotNil(descendants(compass.view).first { $0.accessibilityIdentifier == "mikshat.qibla.prayers" })
        }
        }
      }
    }
  }

  @MainActor
  func testPublishedSpringSearchAndTilesProduceRealUIKitImages() async throws {
    let profile = try await MikshatSeasonalSource.shared.online(force: true)
    let today = Int(floor(Date().timeIntervalSince1970 / 86_400))
    XCTAssertEqual(profile.regions.count, 13)
    XCTAssertLessThanOrEqual(today - profile.day, 14, "The live release requires a recent source")
    let point = MikshatWeatherCoordinate(latitude: 25.35, longitude: 47.3)
    let tile = try XCTUnwrap(MikshatFieldTileGeometry.tile(latitude: point.latitude, longitude: point.longitude, zoom: 11))
    let pieces = try await MikshatSeasonalSource.shared.tile(z: 11, x: tile.x, y: tile.y, today: today)
    XCTAssertFalse(pieces.isEmpty)
    XCTAssertTrue(pieces.allSatisfy(MikshatFieldTileCache.validPNG))
    for style in [UIUserInterfaceStyle.light, .dark] {
      for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
        let content = MikshatFieldViewController(mode: .search)
        let navigation = UINavigationController(rootViewController: content)
        let window = host(navigation, size: size, style: style)
        defer { window.isHidden = true; window.rootViewController = nil }
        content.searchSpring(near: point)
        let table = try XCTUnwrap(descendants(content.view).compactMap { $0 as? UITableView }.first)
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
          let label = content.tableView(table, cellForRowAt: IndexPath(row: 0, section: 3)).textLabel?.text ?? ""
          return label.contains(L("mikshat_field_spring_observation"))
        }, object: nil)
        await fulfillment(of: [loaded], timeout: 90)
        table.scrollToRow(at: IndexPath(row: 0, section: 3), at: .middle, animated: false)
        content.view.layoutIfNeeded()
        try capture(navigation.view, name: "spring-live-search-" + (size.width > size.height ? "landscape" : "portrait") +
          (style == .dark ? "-dark" : "-light"))
      }
    }
  }

  func testPublishedOptionalRegionWorksWithNetworkDisabled() async throws {
    let catalogue = try await MikshatSeasonalSource.shared.refresh()
    let region = try XCTUnwrap(catalogue.regions.first { $0.id == "SA-09" })
    try await MikshatSeasonalSource.shared.install(region, asOf: catalogue.asOf)
    let today = Int(floor(Date().timeIntervalSince1970 / 86_400))
    let saved = await MikshatSeasonalSource.shared.savedState(region, today: today)
    XCTAssertEqual(saved, "mikshat_field_saved_current")
    let result = try await MikshatSeasonalSource.shared.search(near: .init(latitude: 18.292081614, longitude: 41.763968820),
                         radius: 10_000, strength: 1, areaLimit: 0, today: today, useNetwork: false)
    XCTAssertGreaterThan(result.offlineRegions, 0)
    XCTAssertFalse(result.hits.isEmpty)
    let tile = try await MikshatSeasonalSource.shared.tile(z: 0, x: 0, y: 0, today: today, useNetwork: false)
    XCTAssertFalse(tile.isEmpty)
    XCTAssertTrue(tile.allSatisfy(MikshatFieldTileCache.validPNG))
  }

  @MainActor
  func testMoreMenuAndMapHUDProduceNativeImages() throws {
    let map = try XCTUnwrap(MapViewController.shared())
    let delegate = try XCTUnwrap(map.controlsManager as? BottomMenuDelegate)
    for style in [UIUserInterfaceStyle.light, .dark] {
      for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
        let appearance = style == .dark ? "dark" : "light"
        let orientation = size.width > size.height ? "landscape" : "portrait"
        let menu = BottomMenuBuilder.buildMenu(mapViewController: map, controlsManager: map.controlsManager, delegate: delegate)
        let menuWindow = host(menu, size: size, style: style)
        defer { menuWindow.isHidden = true; menuWindow.rootViewController = nil }
        let table = try XCTUnwrap(descendants(menu.view).compactMap { $0 as? UITableView }.first)
        table.reloadData(); menu.view.layoutIfNeeded()
        XCTAssertNotNil(descendants(table).first { $0.accessibilityIdentifier == "mikshat.more.qibla" })
        try capture(menu.view, name: "more-top-\(orientation)-\(appearance)")
        table.setContentOffset(CGPoint(x: 0, y: max(0, table.contentSize.height - table.bounds.height)), animated: false)
        table.layoutIfNeeded()
        try capture(menu.view, name: "more-bottom-\(orientation)-\(appearance)")

        let controller = UIViewController()
        controller.loadViewIfNeeded(); controller.view.backgroundColor = .systemBackground
        let hudWindow = host(controller, size: size, style: style)
        defer { hudWindow.isHidden = true; hudWindow.rootViewController = nil }
        let hud = MikshatMapWeatherHUD()
        hud.render(snapshot: nil, mapBearing: nil, cached: false, locationUnavailable: true)
        controller.view.addSubview(hud)
        NSLayoutConstraint.activate([
          hud.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
          hud.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor, constant: 12),
          hud.widthAnchor.constraint(equalToConstant: min(260, size.width - 32)),
          hud.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        controller.view.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(hud.bounds.height, 44)
        try capture(controller.view, name: "weather-location-unavailable-\(orientation)-\(appearance)")
      }
    }
  }

  @MainActor
  func testVisibleMapMoreControlOpensSpringFromTheHomeScreen() async throws {
    let map = try XCTUnwrap(MapViewController.shared())
    map.loadViewIfNeeded()
    map.searchManager.close()
    map.dismissPlacePage()
    MWMNavigationDashboardManager.shared().onRouteStop()
    if map.presentedViewController != nil { map.dismiss(animated: false) }
    let window = try XCTUnwrap(MapsAppDelegate.theApp().window)
    let originalSpring = MikshatFieldPreferences.enabled("spring")
    defer {
      if MikshatFieldPreferences.enabled("spring") != originalSpring { MikshatFieldPreferences.toggle("spring") }
      map.controlsManager.menuState = .inactive
      map.dismiss(animated: false)
    }
    window.makeKeyAndVisible()
    let attached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      map.view.window === window && window.isKeyWindow && !window.isHidden && map.presentedViewController == nil
        && UIApplication.shared.applicationState == .active
    }, object: nil)
    await fulfillment(of: [attached], timeout: 12)
    map.controlsManager.hidden = false
    map.controlsManager.menuState = .inactive
    map.view.setNeedsLayout(); map.view.layoutIfNeeded(); window.layoutIfNeeded()
    let more = try XCTUnwrap(descendants(map.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "map.more" })
    XCTAssertEqual(more.accessibilityLabel, L("placepage_more_button"))
    XCTAssertGreaterThanOrEqual(more.bounds.width, 44)
    XCTAssertGreaterThanOrEqual(more.bounds.height, 44)
    let rect = more.convert(more.bounds, to: window)
    XCTAssertTrue(window.safeAreaLayoutGuide.layoutFrame.insetBy(dx: -1, dy: -1).contains(rect))
    let hit = window.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil)
    XCTAssertTrue(hit === more || hit?.isDescendant(of: more) == true,
                  "The visible map button must receive actual touches through the production view hierarchy")
    let appearance = window.traitCollection.userInterfaceStyle == .dark ? "dark" : "light"
    try capture(window, name: "map-more-entry-" + appearance, attachedScene: true)
    more.sendActions(for: .touchUpInside)
    let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      map.presentedViewController is BottomMenuViewController && map.presentedViewController?.viewIfLoaded?.window === window
        && map.presentedViewController?.isBeingPresented == false
    }, object: nil)
    await fulfillment(of: [opened], timeout: 12)
    let menu = try XCTUnwrap(map.presentedViewController as? BottomMenuViewController)
    menu.view.layoutIfNeeded()
    let table = try XCTUnwrap(menu.tableView)
    let spring = try XCTUnwrap(MikshatFieldMenu.entries.firstIndex { $0.key == "spring" })
    let springPath = IndexPath(row: spring, section: 1)
    table.scrollToRow(at: springPath, at: .middle, animated: false)
    table.layoutIfNeeded()
    let cell = try XCTUnwrap(table.cellForRow(at: springPath))
    XCTAssertEqual(cell.accessibilityIdentifier, "mikshat.more.spring")
    XCTAssertEqual(cell.textLabel?.text, L("mikshat_spring_places"))
    let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
    toggle.setOn(!originalSpring, animated: false)
    toggle.sendActions(for: .valueChanged)
    XCTAssertEqual(MikshatFieldPreferences.enabled("spring"), !originalSpring)
    try capture(window, name: "map-more-open-" + appearance, attachedScene: true)
    let source = try XCTUnwrap(MikshatFieldMenu.entries.firstIndex { $0.key == "source" })
    let sourcePath = IndexPath(row: source, section: 1)
    table.scrollToRow(at: sourcePath, at: .middle, animated: false)
    table.layoutIfNeeded()
    XCTAssertEqual(table.cellForRow(at: sourcePath)?.accessibilityIdentifier, "mikshat.more.source")
    table.delegate?.tableView?(table, didSelectRowAt: sourcePath)
    let sourceOpened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      guard let navigation = map.presentedViewController as? UINavigationController else { return false }
      return navigation.topViewController is MikshatFieldViewController && navigation.view.window === window
        && !navigation.isBeingPresented
    }, object: nil)
    await fulfillment(of: [sourceOpened], timeout: 12)
    let navigation = try XCTUnwrap(map.presentedViewController as? UINavigationController)
    let sourceController = try XCTUnwrap(navigation.topViewController as? MikshatFieldViewController)
    XCTAssertEqual(sourceController.title, L("mikshat_spring_source"))
    let close = try XCTUnwrap(descendants(sourceController.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "mikshat.field.close" })
    close.sendActions(for: .touchUpInside)
    let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in map.presentedViewController == nil }, object: nil)
    await fulfillment(of: [closed], timeout: 12)
    XCTAssertEqual(MikshatFieldPreferences.enabled("spring"), !originalSpring)
  }

  @MainActor
  func testFieldTextContrastInLightAndDarkAppearances() {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let traits = UITraitCollection(userInterfaceStyle: style)
      let foreground = MikshatFieldAppearance.accent.resolvedColor(with: traits)
      let background = UIColor.secondarySystemBackground.resolvedColor(with: traits)
      XCTAssertGreaterThanOrEqual(contrast(foreground, background), 4.5)
    }
  }

  @MainActor
  private func assertVisibleNavigationSymbol(_ button: UIButton, in root: UIView, background: UIColor, name: String) throws {
    let frame = button.convert(button.bounds, to: root)
    XCTAssertTrue(root.bounds.contains(frame), "The complete touch target must remain visible: \(name)")
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1; format.opaque = true
    let image = UIGraphicsImageRenderer(bounds: button.bounds, format: format).image { context in
      background.setFill(); context.fill(button.bounds)
      context.cgContext.translateBy(x: -frame.minX, y: -frame.minY)
      root.layer.render(in: context.cgContext)
    }
    let cgImage = try XCTUnwrap(image.cgImage)
    let width = cgImage.width, height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
      let bitmap = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
      bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    var visiblePixels = 0
    for offset in stride(from: 0, to: pixels.count, by: 4) {
      let color = UIColor(red: CGFloat(pixels[offset]) / 255, green: CGFloat(pixels[offset + 1]) / 255,
                          blue: CGFloat(pixels[offset + 2]) / 255, alpha: 1)
      if contrast(color, background) >= 4.5 { visiblePixels += 1 }
    }
    XCTAssertGreaterThanOrEqual(visiblePixels, 20, "Rendered navigation symbol must contrast with the background: \(name)")
  }

  @MainActor
  private func contrast(_ foreground: UIColor, _ background: UIColor) -> Double {
    func luminance(_ color: UIColor) -> Double {
      var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
      XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
      func channel(_ x: CGFloat) -> Double {
        let v = Double(x)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }
    let a = luminance(foreground), b = luminance(background)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  @MainActor
  private func descendants(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(descendants) }

  @MainActor
  private func host(_ controller: UIViewController, size: CGSize, style: UIUserInterfaceStyle) -> UIWindow {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter {
      $0.session.role == .windowApplication &&
        ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
    }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let frame = CGRect(origin: .zero, size: ResponsiveFixtureViewport.canvasSize(for: size))
    let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
    window.frame = frame
    window.overrideUserInterfaceStyle = style
    let canvas = UIViewController()
    canvas.loadViewIfNeeded()
    let rtl = (Bundle.main.preferredLocalizations.first ?? "").hasPrefix("ar")
    canvas.addChild(controller)
    canvas.setOverrideTraitCollection(UITraitCollection(traitsFrom: [
      UITraitCollection(userInterfaceStyle: style),
      UITraitCollection(layoutDirection: rtl ? .rightToLeft : .leftToRight),
      UITraitCollection(horizontalSizeClass: size.width >= 600 ? .regular : .compact),
      UITraitCollection(verticalSizeClass: size.height < 500 ? .compact : .regular),
    ]), forChild: controller)
    controller.loadViewIfNeeded()
    controller.view.autoresizingMask = []
    controller.view.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
    controller.view.frame = CGRect(origin: CGPoint(x: ResponsiveFixtureViewport.margin, y: ResponsiveFixtureViewport.margin),
                                   size: size)
    canvas.view.addSubview(controller.view)
    controller.didMove(toParent: canvas)
    window.rootViewController = canvas
    window.isHidden = false
    window.frame = frame
    canvas.view.frame = window.bounds
    controller.view.frame = CGRect(origin: CGPoint(x: ResponsiveFixtureViewport.margin, y: ResponsiveFixtureViewport.margin),
                                   size: size)
    canvas.view.layoutIfNeeded()
    controller.view.layoutIfNeeded()
    return window
  }

  @MainActor
  private func capture(_ view: UIView, name: String, attachedScene: Bool = false) throws {
    let expectedStyle: UIUserInterfaceStyle = name.hasSuffix("-dark") ? .dark : .light
    XCTAssertEqual(view.traitCollection.userInterfaceStyle, expectedStyle, name)
    for table in descendants(view).compactMap({ $0 as? UITableView }) {
      XCTAssertEqual(table.traitCollection.userInterfaceStyle, expectedStyle, name)
    }
    let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
    let image = renderer.image { context in view.layer.render(in: context.cgContext) }
    let data = try XCTUnwrap(image.pngData())
    XCTAssertGreaterThan(data.count, 5000)
    let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("field-native-images", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let language = Bundle.main.preferredLocalizations.first ?? "unknown"
    let filename = language + "-" + name + ".png"
    try data.write(to: root.appendingPathComponent(filename), options: [.atomic])
    let pixels = try XCTUnwrap(image.cgImage)
    var metadata: [String: Any] = ["schema": "mikshat-field-uikit-capture-v2", "file": filename,
                                  "language": language, "pointWidth": image.size.width,
                                  "pointHeight": image.size.height, "scale": image.scale,
                                  "interfaceStyle": view.traitCollection.userInterfaceStyle == .dark ? "dark" : "light",
                                  "pixelWidth": pixels.width, "pixelHeight": pixels.height]
    if attachedScene {
      let window = try XCTUnwrap(view as? UIWindow)
      XCTAssertTrue(window === MapsAppDelegate.theApp().window)
      XCTAssertTrue(window.isKeyWindow)
      metadata["captureScope"] = "attached-map-scene"
      metadata["deviceFamily"] = UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone"
      metadata["windowWidth"] = window.bounds.width
      metadata["windowHeight"] = window.bounds.height
    }
    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
      .write(to: root.appendingPathComponent(filename + ".json"), options: [.atomic])
    let attachment = XCTAttachment(image: image)
    attachment.name = language + "-" + name + "-actual-uikit"
    attachment.lifetime = .keepAlways; add(attachment)
  }
}
