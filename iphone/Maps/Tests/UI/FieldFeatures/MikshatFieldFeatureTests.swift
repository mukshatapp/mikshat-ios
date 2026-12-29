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
  func testExistingQiblaAndPendingSourceProduceRealUIKitImages() throws {
    let cases: [(String, () -> UIViewController)] = [
      ("qibla-prayers", { MikshatCompassViewController(target: nil, name: L("mikshat_qibla_prayers")) }),
      ("spring-source-pending", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .source)) }),
      ("spring-downloads-pending", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .downloads)) }),
      ("field-search", { UINavigationController(rootViewController: MikshatFieldViewController(mode: .search)) }),
    ]
    for (name, make) in cases {
      for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
        let controller = make()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.view.hasAmbiguousLayout)
        let suffix = size.width > size.height ? "landscape" : "portrait"
        try capture(controller.view, name: name + "-" + suffix)
        if let compass = controller as? MikshatCompassViewController {
          XCTAssertNotNil(descendants(compass.view).first { $0.accessibilityIdentifier == "mikshat.qibla.prayers" })
        }
      }
    }
  }

  @MainActor
  private func descendants(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(descendants) }

  @MainActor
  private func capture(_ view: UIView, name: String) throws {
    let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
    let image = renderer.image { context in view.layer.render(in: context.cgContext) }
    let data = try XCTUnwrap(image.pngData())
    XCTAssertGreaterThan(data.count, 5000)
    let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("field-native-images", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let language = Bundle.main.preferredLocalizations.first ?? "unknown"
    try data.write(to: root.appendingPathComponent(language + "-" + name + ".png"), options: [.atomic])
    let attachment = XCTAttachment(image: image)
    attachment.name = language + "-" + name + "-actual-uikit"
    attachment.lifetime = .keepAlways; add(attachment)
  }
}
