@testable import Organic_Maps__Debug_
import XCTest

final class MikshatRainImageryTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let bundleIdentifier = "app.mikshat.fixture"

  func testGoogleConfigurationUsesPackagedKeyBeforeDevelopmentEnvironment() throws {
    let client = try XCTUnwrap(MikshatGoogleTileClient.configured(
      serviceConfiguration: ["MikshatGoogleMapsAPIKey": " fixture-packaged ", "CFBundleIdentifier": "app.untrusted.fixture"],
      infoDictionary: ["CFBundleIdentifier": bundleIdentifier],
      environment: ["GOOGLE_API_KEY": "fixture-environment"]))
    let request = try client.sessionRequest()
    let components = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.queryItems?.first(where: { $0.name == "key" })?.value, "fixture-packaged")
    XCTAssertEqual(client.bundleIdentifier, bundleIdentifier)
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), bundleIdentifier)
  }

  func testGoogleConfigurationRejectsMissingBlankUnresolvedAndWrongTypeValues() throws {
    XCTAssertNil(MikshatGoogleTileClient.configured(serviceConfiguration: [:],
                                                   infoDictionary: ["CFBundleIdentifier": bundleIdentifier],
                                                   environment: [:]))
    let invalidKeys: [Any] = ["", " \n", "$(GOOGLE_API_KEY)", "${GOOGLE_API_KEY}", "fixture key", 123, ["fixture"]]
    for key in invalidKeys {
      XCTAssertNil(MikshatGoogleTileClient.configured(
        serviceConfiguration: ["MikshatGoogleMapsAPIKey": key],
        infoDictionary: ["CFBundleIdentifier": bundleIdentifier], environment: [:]))
    }
    for identifier in ["", "app", ".app.mikshat", "app..mikshat", "app.mikshat.", "app.*", "$(PRODUCT_BUNDLE_IDENTIFIER)",
                       "app.mikshat\nInjected: value", "app.mikshat\n"] {
      XCTAssertNil(MikshatGoogleTileClient.configured(
        serviceConfiguration: ["MikshatGoogleMapsAPIKey": "fixture"],
        infoDictionary: ["CFBundleIdentifier": identifier], environment: [:]))
      XCTAssertThrowsError(try MikshatGoogleTileClient(apiKey: "fixture", bundleIdentifier: identifier).sessionRequest())
    }
    XCTAssertNil(MikshatGoogleTileClient.configured(
      serviceConfiguration: ["MikshatGoogleMapsAPIKey": "fixture", "CFBundleIdentifier": bundleIdentifier],
      infoDictionary: [:], environment: [:]))
    XCTAssertNil(MikshatGoogleTileClient.configured(serviceConfiguration: [:],
      infoDictionary: ["MikshatGoogleMapsAPIKey": "fixture", "CFBundleIdentifier": bundleIdentifier], environment: [:]))
    XCTAssertNil(MikshatGoogleTileClient.configured(serviceConfiguration: ["MikshatGoogleMapsAPIKey": "fixture"],
      infoDictionary: ["CFBundleIdentifier": 123], environment: [:]))
    for key in ["", " \n", "$(GOOGLE_API_KEY)", "${GOOGLE_API_KEY}", "fixture key"] {
      XCTAssertThrowsError(try MikshatGoogleTileClient(apiKey: key, bundleIdentifier: bundleIdentifier).sessionRequest())
    }
  }

  func testGoogleEnvironmentFallbackIsLimitedToDevelopment() throws {
    let client = MikshatGoogleTileClient.configured(serviceConfiguration: [:],
                                                   infoDictionary: ["CFBundleIdentifier": bundleIdentifier],
                                                   environment: ["GOOGLE_API_KEY": "fixture-environment"])
    #if DEBUG
    XCTAssertNotNil(client)
    XCTAssertEqual(try client?.sessionRequest().value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), bundleIdentifier)
    #else
    XCTAssertNil(client)
    #endif
    for key in ["", " \n", "$(GOOGLE_API_KEY)", "${GOOGLE_API_KEY}", "fixture key"] {
      XCTAssertNil(MikshatGoogleTileClient.configured(serviceConfiguration: [:],
        infoDictionary: ["CFBundleIdentifier": bundleIdentifier], environment: ["GOOGLE_API_KEY": key]))
    }
  }

  func testGoogleRequestUsesOfficialSatelliteSessionAndNeverRequestsOfflineTiles() throws {
    let client = MikshatGoogleTileClient(apiKey: "fixture-only", bundleIdentifier: bundleIdentifier)
    let request = try client.sessionRequest()
    XCTAssertEqual(request.url?.host, "tile.googleapis.com")
    XCTAssertEqual(request.url?.path, "/v1/createSession")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.url?.scheme, "https")
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), bundleIdentifier)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
    XCTAssertEqual(body, ["mapType": "satellite", "language": "ar", "region": "SA"])
    XCTAssertThrowsError(try MikshatGoogleTileClient(apiKey: " ", bundleIdentifier: bundleIdentifier).sessionRequest())
  }

  func testGoogleSessionRejectsExpiredOrMalformedTokensAndRedactsDescription() throws {
    let valid = Data("""
    {"session":"fixture-session","expiry":"1900000000","tileWidth":256,"tileHeight":256,"imageFormat":"jpeg"}
    """.utf8)
    let session = try MikshatGoogleTileClient.decodeSession(valid, key: "fixture-key", now: now)
    XCTAssertFalse(session.description.contains("fixture-session"))
    XCTAssertFalse(session.description.contains("fixture-key"))
    let template = try session.tileTemplate(now: now)
    XCTAssertTrue(template.hasPrefix("https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?"))
    XCTAssertThrowsError(try session.tileTemplate(now: Date(timeIntervalSince1970: 1_900_000_001)))
    XCTAssertThrowsError(try MikshatGoogleTileClient.decodeSession(Data("{}".utf8), key: "fixture", now: now))
    XCTAssertThrowsError(try MikshatGoogleTileClient.decodeSession(valid, key: "fixture",
                                                                  now: Date(timeIntervalSince1970: 1_900_000_001)))
  }

  func testViewportRejectsInvalidRangesAndWraparoundInsteadOfInventingCredits() throws {
    let viewport = MikshatImageryViewport(south: 23, west: 45, north: 25, east: 47, zoom: 10)
    XCTAssertTrue(viewport.isValid)
    XCTAssertTrue(viewport.expanded(margin: 1).contains(viewport))
    XCTAssertFalse(viewport.contains(viewport.expanded(margin: 1)))
    let session = MikshatGoogleTileSession(token: "fixture", key: "fixture", expiresAt: now.addingTimeInterval(3600),
                                            tileWidth: 256, tileHeight: 256)
    let request = try MikshatGoogleTileClient(apiKey: "fixture", bundleIdentifier: bundleIdentifier)
      .attributionRequest(for: viewport, session: session)
    XCTAssertEqual(request.url?.path, "/tile/v1/viewport")
    XCTAssertEqual(request.url?.scheme, "https")
    XCTAssertEqual(request.url?.host, "tile.googleapis.com")
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier"), bundleIdentifier)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
    XCTAssertFalse(MikshatImageryViewport(south: 25, west: 45, north: 23, east: 47, zoom: 10).isValid)
    XCTAssertFalse(MikshatImageryViewport(south: 23, west: 179, north: 25, east: -179, zoom: 10).isValid)
    XCTAssertFalse(MikshatImageryViewport(south: .nan, west: 45, north: 25, east: 47, zoom: 10).isValid)
    for copyright in ["", "  Fixture imagery attribution  "] {
      let data = try JSONSerialization.data(withJSONObject: ["copyright": copyright])
      XCTAssertEqual(try MikshatGoogleTileClient.decodeAttribution(data), copyright)
    }
    let invalidCopyrights: [[String: Any]] = [[:], ["copyright": NSNull()], ["copyright": 123]]
    for object in invalidCopyrights {
      let data = try JSONSerialization.data(withJSONObject: object)
      XCTAssertThrowsError(try MikshatGoogleTileClient.decodeAttribution(data))
    }
    XCTAssertThrowsError(try MikshatGoogleTileClient.decodeAttribution(Data("[]".utf8)))
    XCTAssertThrowsError(try MikshatGoogleTileClient.decodeAttribution(Data("not JSON".utf8)))
  }

  func testForecastKeepsOnly120CompleteFutureHoursWithoutFillingGaps() {
    let source = forecast(firstEnd: now, count: 144) { $0 == 4 ? nil : Double($0) }
    let requestedAt = now.addingTimeInterval(900)
    let frames = MikshatRainTimeline.forecast([source], now: requestedAt).frames
    XCTAssertEqual(frames.count, 119, "One missing amount must remain a gap inside the fixed 120-hour window")
    XCTAssertEqual(frames.first?.intervalStart, now.addingTimeInterval(3600))
    XCTAssertEqual(frames.last?.intervalEnd, now.addingTimeInterval(121 * 3600))
    XCTAssertTrue(frames.allSatisfy { $0.intervalStart >= requestedAt && $0.intervalEnd <= now.addingTimeInterval(121 * 3600) })
    XCTAssertFalse(frames.contains { $0.intervalEnd == now.addingTimeInterval(4 * 3600) })
    XCTAssertEqual(Set(frames.map(\.id)).count, frames.count)
    let atBoundary = MikshatRainTimeline.forecast([source], now: now).frames
    XCTAssertEqual(atBoundary.first?.intervalStart, now)
    XCTAssertEqual(atBoundary.last?.intervalEnd, now.addingTimeInterval(120 * 3600))
    XCTAssertEqual(atBoundary.count, 119, "A gap must not pull an extra future interval into the horizon")
    let nodeA = forecast(firstEnd: now, count: 144)
    let nodeB = forecast(firstEnd: now.addingTimeInterval(3600), count: 143,
                         coordinate: .init(latitude: 24.8, longitude: 46.7))
    let aligned = MikshatRainTimeline.forecast([nodeA, nodeB], now: requestedAt).frames
    XCTAssertEqual(aligned.count, 120)
    XCTAssertTrue(aligned.allSatisfy { $0.cells.count == 2 })
    XCTAssertEqual(aligned.first?.intervalStart, now.addingTimeInterval(3600))
    XCTAssertEqual(aligned.last?.intervalEnd, now.addingTimeInterval(121 * 3600))
    let shifted = forecast(firstEnd: now.addingTimeInterval(1800), count: 144,
                            coordinate: .init(latitude: 24.8, longitude: 46.7))
    XCTAssertTrue(shifted.isValid)
    XCTAssertTrue(MikshatRainTimeline.forecast([nodeA, shifted], now: requestedAt).frames.isEmpty,
                  "Mixed phases must not turn 120 overlapping frames into only about 60 hours")
    XCTAssertTrue(MikshatRainTimeline.forecast([self.forecast(firstEnd: now.addingTimeInterval(-200 * 3600), count: 120)],
                                              now: now).frames.isEmpty)
    XCTAssertTrue(MikshatRainTimeline.forecast([self.forecast(firstEnd: now.addingTimeInterval(200 * 3600), count: 12)],
                                              now: now).frames.isEmpty, "Data beyond the upcoming window must not shift that window")
  }

  func testForecastKeepsSavedCoveragePartialAndRejectsInvalidCells() throws {
    let legacy = forecast(firstEnd: now.addingTimeInterval(-5 * 3600), count: 12)
    let restored = try JSONDecoder().decode(MikshatWeatherForecast.self, from: JSONEncoder().encode(legacy))
    XCTAssertTrue(restored.isValid)
    let saved = MikshatRainTimeline.forecast([restored], now: now).frames
    XCTAssertEqual(saved.count, 6, "Shorter saved weather must not be extended to 120 hours")
    XCTAssertEqual(saved.first?.intervalStart, now)
    XCTAssertEqual(saved.last?.intervalEnd, now.addingTimeInterval(6 * 3600))
    let outlier = forecast(firstEnd: now.addingTimeInterval(3600), count: 3) { $0 == 1 ? 2500 : Double($0 + 1) }
    let frames = MikshatRainTimeline.forecast([outlier], now: now).frames
    XCTAssertEqual(frames.count, 2)
    XCTAssertTrue(frames.allSatisfy(\.isValid))
    XCTAssertTrue(frames.allSatisfy { $0.product == .forecastHourlyAmount && $0.product.unit == "mm" })
    for size in [0.0, Double.infinity] {
      XCTAssertTrue(MikshatRainTimeline.forecast([legacy], now: now, halfSizeMeters: size).frames.isEmpty)
    }
    XCTAssertTrue(MikshatRainTimeline.forecast([legacy], now: Date(timeIntervalSince1970: .nan)).frames.isEmpty)
  }

  func testForecastPreservesPreviousHourAmountAndDoesNotCreateMissingRainValues() {
    let sample = MikshatWeatherSample(time: now.addingTimeInterval(3600), temperatureC: 22, windSpeedKmh: 10,
                                       windDirectionDegrees: 0, windGustsKmh: 15, weatherCode: 0, isDay: true)
    let missing = MikshatWeatherSample(time: now.addingTimeInterval(7200), temperatureC: 23, windSpeedKmh: 11,
                                        windDirectionDegrees: 0, windGustsKmh: 15, weatherCode: 0, isDay: true)
    let forecast = MikshatWeatherForecast(coordinate: .init(latitude: 24.7, longitude: 46.7), fetchedAt: now,
                                          timeZoneIdentifier: "Asia/Riyadh", hours: [
      .init(sample: sample, precipitationMm: 2.5, precipitationProbabilityPercent: 80),
      .init(sample: missing, precipitationMm: nil, precipitationProbabilityPercent: nil)
    ])
    let frames = MikshatRainTimeline.forecast([forecast], now: now).frames
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(frames.first?.intervalStart, now)
    XCTAssertEqual(frames.first?.intervalEnd, now.addingTimeInterval(3600))
    XCTAssertEqual(frames.first?.product.unit, "mm")
    XCTAssertEqual(frames.first?.cells.first?.value, 2.5)
    XCTAssertEqual(frames.first?.cells.first?.probabilityPercent, 80)
  }

  func testForecastDaySelectionUsesIntervalStartInLocalTime() throws {
    let midnightUTC = Date(timeIntervalSince1970: 1_798_502_400)
    let frame = MikshatRainFrame(id: "one", intervalStart: midnightUTC.addingTimeInterval(-3600),
                                 intervalEnd: midnightUTC, source: "fixture", product: .forecastHourlyAmount,
                                 cells: [.init(coordinate: .init(latitude: 24, longitude: 46), value: 1,
                                               probabilityPercent: nil, halfSizeMeters: 5000)])
    let timeline = MikshatRainTimeline(frames: [frame])
    let zone = TimeZone(secondsFromGMT: 3 * 3600)!
    XCTAssertEqual(timeline.frames(on: frame.intervalStart, timeZone: zone), [frame])
    XCTAssertTrue(timeline.frames(on: frame.intervalStart.addingTimeInterval(86_400), timeZone: zone).isEmpty)
    let transition = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-31T04:00:00Z"))
    let fallBack = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T04:00:00Z"))
    let daylightZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    let future = MikshatRainTimeline.forecast([forecast(firstEnd: transition, count: 144)], now: transition)
    XCTAssertEqual(future.frames.count, 120)
    XCTAssertEqual(future.frames(on: fallBack, timeZone: daylightZone).count, 25,
                   "The repeated local hour remains two distinct absolute source intervals")
    XCTAssertEqual(future.frames.last?.intervalEnd.timeIntervalSince(transition), 120 * 3600)
    XCTAssertEqual(Set(future.frames.map(\.id)).count, 120)
  }

  private func forecast(firstEnd: Date, count: Int,
                        coordinate: MikshatWeatherCoordinate = .init(latitude: 24.7, longitude: 46.7),
                        amount: (Int) -> Double? = { _ in 1 }) -> MikshatWeatherForecast {
    let hours = (0..<count).map { index -> MikshatForecastHour in
      let sample = MikshatWeatherSample(time: firstEnd.addingTimeInterval(Double(index) * 3600), temperatureC: 22,
        windSpeedKmh: 10, windDirectionDegrees: 0, windGustsKmh: 15, weatherCode: 3, isDay: true)
      return .init(sample: sample, precipitationMm: amount(index), precipitationProbabilityPercent: 80)
    }
    return .init(coordinate: coordinate, fetchedAt: firstEnd,
                 timeZoneIdentifier: "Asia/Riyadh", hours: hours)
  }
}
