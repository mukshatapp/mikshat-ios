@testable import Organic_Maps__Debug_
import XCTest
import UIKit

final class MikshatOfflineWeatherTests: XCTestCase {
  func testForecastNeverExtrapolatesPastSavedCoverage() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let coordinate = MikshatWeatherCoordinate(latitude: 24.7, longitude: 46.6)
    let sample = MikshatWeatherSample(time: now, temperatureC: 21, windSpeedKmh: 10,
                                    windDirectionDegrees: 90, windGustsKmh: 12, weatherCode: 0, isDay: true)
    let hour = MikshatForecastHour(sample: sample, precipitationMm: 0.5, precipitationProbabilityPercent: 30)
    let forecast = MikshatWeatherForecast(coordinate: coordinate, fetchedAt: now,
                                         timeZoneIdentifier: "Asia/Riyadh", hours: [hour])
    XCTAssertEqual(forecast.hour(at: now.addingTimeInterval(3599)), hour)
    XCTAssertNil(forecast.hour(at: now.addingTimeInterval(3600)))
    XCTAssertNil(forecast.hour(at: now.addingTimeInterval(-1)))
    XCTAssertEqual(hour.precipitationInterval.start, now.addingTimeInterval(-3600))
    XCTAssertEqual(hour.precipitationInterval.end, now)
  }

  func testRegionDownloadHasBoundedGridAndRejectsOversizedSelection() throws {
    let bounds = MikshatWeatherRegionBounds(south: 24.3, north: 25.1, west: 46.2, east: 47)
    let grid = try bounds.grid()
    XCTAssertLessThanOrEqual(grid.count, 25)
    XCTAssertTrue(grid.allSatisfy(bounds.contains))
    XCTAssertEqual(try MikshatOfflineWeatherEstimate(bounds: bounds).requestCount, grid.count)
    XCTAssertThrowsError(try MikshatWeatherRegionBounds(south: 20, north: 30, west: 40, east: 50).grid()) {
      XCTAssertEqual($0 as? MikshatOfflineWeatherError, .regionTooLarge)
    }
  }

  @MainActor
  func testManagementScreenDoesNotStartDownloadsWhenLoaded() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = NoRequestForecastClient()
    let store = MikshatOfflineWeatherStore(directory: directory, client: client)
    let controller = MikshatOfflineWeatherViewController(store: store)
    controller.loadViewIfNeeded()
    XCTAssertEqual(controller.title, L("mikshat_offline_weather_title"))
    XCTAssertEqual(controller.tableView.accessibilityIdentifier, "offlineWeather.packs")
    XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.isEnabled, false)
    let calls = await client.count
    XCTAssertEqual(calls, 0)
  }
}

private actor NoRequestForecastClient: MikshatWeatherForecastClient {
  private(set) var count = 0
  func fetch(for coordinate: MikshatWeatherCoordinate, now: Date) async throws -> MikshatWeatherForecast {
    count += 1
    throw URLError(.notConnectedToInternet)
  }
}
