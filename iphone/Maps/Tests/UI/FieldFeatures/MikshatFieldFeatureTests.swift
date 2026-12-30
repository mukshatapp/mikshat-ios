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
  func testExistingQiblaAndPendingSourceProduceRealUIKitImages() async throws {
    let cases: [(String, () -> UIViewController)] = [
      ("qibla-prayers", { MikshatCompassViewController(target: nil, name: L("mikshat_qibla_prayers")) }),
      ("spring-source-pending", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .source)) }),
      ("spring-downloads-pending", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .downloads)) }),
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
  private func capture(_ view: UIView, name: String) throws {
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
    let metadata: [String: Any] = ["schema": "mikshat-field-uikit-capture-v2", "file": filename,
                                  "language": language, "pointWidth": image.size.width,
                                  "pointHeight": image.size.height, "scale": image.scale,
                                  "interfaceStyle": view.traitCollection.userInterfaceStyle == .dark ? "dark" : "light",
                                  "pixelWidth": pixels.width, "pixelHeight": pixels.height]
    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
      .write(to: root.appendingPathComponent(filename + ".json"), options: [.atomic])
    let attachment = XCTAttachment(image: image)
    attachment.name = language + "-" + name + "-actual-uikit"
    attachment.lifetime = .keepAlways; add(attachment)
  }
}
