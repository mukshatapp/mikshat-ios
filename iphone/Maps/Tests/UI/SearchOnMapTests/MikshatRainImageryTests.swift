@testable import Organic_Maps__Debug_
import XCTest

final class MikshatRainImageryTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  func testGoogleRequestUsesOfficialSatelliteSessionAndNeverRequestsOfflineTiles() throws {
    let client = MikshatGoogleTileClient(apiKey: "fixture-only")
    let request = try client.sessionRequest()
    XCTAssertEqual(request.url?.host, "tile.googleapis.com")
    XCTAssertEqual(request.url?.path, "/v1/createSession")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
    XCTAssertEqual(body, ["mapType": "satellite", "language": "ar", "region": "SA"])
    XCTAssertThrowsError(try MikshatGoogleTileClient(apiKey: " ").sessionRequest())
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
    let request = try MikshatGoogleTileClient(apiKey: "fixture").attributionRequest(for: viewport, session: session)
    XCTAssertEqual(request.url?.path, "/tile/v1/viewport")
    XCTAssertFalse(MikshatImageryViewport(south: 25, west: 45, north: 23, east: 47, zoom: 10).isValid)
    XCTAssertFalse(MikshatImageryViewport(south: 23, west: 179, north: 25, east: -179, zoom: 10).isValid)
    XCTAssertFalse(MikshatImageryViewport(south: .nan, west: 45, north: 25, east: 47, zoom: 10).isValid)
  }

  func testArchiveKeepsOnlyRealPast24HourFramesAndDoesNotFillGaps() throws {
    let archive = try MikshatRainArchive.parse(archiveData([
      frame(id: "old", end: now.addingTimeInterval(-90_000)),
      frame(id: "recent", end: now.addingTimeInterval(-600)),
      frame(id: "future", end: now.addingTimeInterval(600)),
      frame(id: "earlier", end: now.addingTimeInterval(-7200))
    ]), now: now)
    XCTAssertEqual(archive.frames.map(\.id), ["earlier", "recent"])
    XCTAssertEqual(archive.frames.last?.intervalEnd, now.addingTimeInterval(-600))
    XCTAssertEqual(archive.frames.first?.product.unit, "mm/h")
  }

  func testArchiveRejectsDuplicateIDsForecastMasqueradingAsRadarAndInvalidValues() throws {
    let item = frame(id: "duplicate", end: now.addingTimeInterval(-600))
    XCTAssertThrowsError(try MikshatRainArchive.parse(archiveData([item, item]), now: now))
    var forecast = item
    forecast["product"] = "forecastHourlyAmount"
    XCTAssertThrowsError(try MikshatRainArchive.parse(archiveData([forecast]), now: now))
    var negative = item
    negative["cells"] = [["coordinate": ["latitude": 24.7, "longitude": 46.7], "value": -1, "halfSizeMeters": 5000]]
    XCTAssertThrowsError(try MikshatRainArchive.parse(archiveData([negative]), now: now))
    XCTAssertThrowsError(try MikshatRainArchive.parse(archiveData([]), now: now))
  }

  func testForecastPreservesPreviousHourAmountAndDoesNotCreateMissingRainValues() {
    let sample = MikshatWeatherSample(time: now, temperatureC: 22, windSpeedKmh: 10,
                                       windDirectionDegrees: 0, windGustsKmh: 15, weatherCode: 0, isDay: true)
    let missing = MikshatWeatherSample(time: now.addingTimeInterval(3600), temperatureC: 23, windSpeedKmh: 11,
                                        windDirectionDegrees: 0, windGustsKmh: 15, weatherCode: 0, isDay: true)
    let forecast = MikshatWeatherForecast(coordinate: .init(latitude: 24.7, longitude: 46.7), fetchedAt: now,
                                          timeZoneIdentifier: "Asia/Riyadh", hours: [
      .init(sample: sample, precipitationMm: 2.5, precipitationProbabilityPercent: 80),
      .init(sample: missing, precipitationMm: nil, precipitationProbabilityPercent: nil)
    ])
    let frames = MikshatRainTimeline.forecast([forecast]).frames
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(frames.first?.intervalStart, now.addingTimeInterval(-3600))
    XCTAssertEqual(frames.first?.intervalEnd, now)
    XCTAssertEqual(frames.first?.product.unit, "mm")
    XCTAssertEqual(frames.first?.cells.first?.value, 2.5)
    XCTAssertEqual(frames.first?.cells.first?.probabilityPercent, 80)
  }

  func testForecastDaySelectionUsesIntervalStartInLocalTime() {
    let midnightUTC = Date(timeIntervalSince1970: 1_798_502_400)
    let frame = MikshatRainFrame(id: "one", intervalStart: midnightUTC.addingTimeInterval(-3600),
                                 intervalEnd: midnightUTC, source: "fixture", product: .forecastHourlyAmount,
                                 cells: [.init(coordinate: .init(latitude: 24, longitude: 46), value: 1,
                                               probabilityPercent: nil, halfSizeMeters: 5000)])
    let timeline = MikshatRainTimeline(frames: [frame])
    let zone = TimeZone(secondsFromGMT: 3 * 3600)!
    XCTAssertEqual(timeline.frames(on: frame.intervalStart, timeZone: zone), [frame])
    XCTAssertTrue(timeline.frames(on: frame.intervalStart.addingTimeInterval(86_400), timeZone: zone).isEmpty)
  }

  private func archiveData(_ frames: [[String: Any]]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["version": 1, "attribution": "Fixture provider", "frames": frames])
  }

  private func frame(id: String, end: Date) -> [String: Any] {
    let formatter = ISO8601DateFormatter()
    return ["id": id, "intervalStart": formatter.string(from: end.addingTimeInterval(-300)),
            "intervalEnd": formatter.string(from: end), "source": "fixture", "product": "observedRate",
            "cells": [["coordinate": ["latitude": 24.7, "longitude": 46.7], "value": 2.5,
                         "probabilityPercent": NSNull(), "halfSizeMeters": 5000]]]
  }
}
