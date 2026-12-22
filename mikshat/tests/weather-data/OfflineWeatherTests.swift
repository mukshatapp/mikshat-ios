import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private enum Failure: Error { case assertion(String) }
private func expect(_ value: Bool, _ reason: String) throws {
  guard value else { throw Failure.assertion(reason) }
}

private actor ForecastFixtureClient: MikshatWeatherForecastClient {
  enum Mode: Equatable { case success, failure, delayed, rateLimited, wrongCoordinate }
  private(set) var count = 0
  private var mode = Mode.success
  func set(_ mode: Mode) { self.mode = mode }
  func fetch(for coordinate: MikshatWeatherCoordinate, now: Date) async throws -> MikshatWeatherForecast {
    count += 1
    switch mode {
    case .failure: throw URLError(.notConnectedToInternet)
    case .delayed: try await Task.sleep(nanoseconds: 1_000_000_000)
    case .rateLimited: throw MikshatWeatherError.rateLimited(until: now.addingTimeInterval(120))
    case .success, .wrongCoordinate: break
    }
    return OfflineWeatherTests.forecast(coordinate: mode == .wrongCoordinate
      ? .init(latitude: 0, longitude: 0) : coordinate, now: now)
  }
}

@main
private enum OfflineWeatherTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_600)
  static let coordinate = MikshatWeatherCoordinate(latitude: 24.7, longitude: 46.6)
  static let bounds = MikshatWeatherRegionBounds(south: 24.69, north: 24.71, west: 46.59, east: 46.61)

  static func forecast(coordinate: MikshatWeatherCoordinate, now: Date) -> MikshatWeatherForecast {
    let first = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600)
    let hours = (0..<120).map { index -> MikshatForecastHour in
      let sample = MikshatWeatherSample(time: first.addingTimeInterval(Double(index) * 3600), temperatureC: 20,
        windSpeedKmh: 12, windDirectionDegrees: 90, windGustsKmh: 15, weatherCode: 3, isDay: true)
      return MikshatForecastHour(sample: sample, precipitationMm: 0.5, precipitationProbabilityPercent: 25)
    }
    return MikshatWeatherForecast(coordinate: coordinate, fetchedAt: now, timeZoneIdentifier: "Asia/Riyadh", hours: hours)
  }

  static func main() async throws {
    try parserAndRequestTests()
    try geometryAndCoverageTests()
    try await persistenceTests()
    try await cancellationAndRetryTests()
    print("PASS: five-day hourly forecasts, precipitation units/intervals, bounded region grid, persistent manual packs, offline coverage/expiry, atomic failed updates, cancellation, safe deletion and retry limits")
  }

  static func fixture(hourCount: Int = 120) throws -> Data {
    let sample = forecast(coordinate: coordinate, now: now)
    let count = hourCount
    let object: [String: Any] = ["timezone": "Asia/Riyadh", "hourly_units": [
      "time": "unixtime", "temperature_2m": "°C", "wind_speed_10m": "km/h", "wind_direction_10m": "°",
      "wind_gusts_10m": "km/h", "weather_code": "wmo code", "is_day": "", "precipitation": "mm", "precipitation_probability": "%"],
      "hourly": ["time": (0..<count).map { sample.hours[0].time.addingTimeInterval(Double($0) * 3600).timeIntervalSince1970 },
        "temperature_2m": Array(repeating: 20, count: count),
        "wind_speed_10m": Array(repeating: 10, count: count), "wind_direction_10m": Array(repeating: 90, count: count),
        "wind_gusts_10m": Array(repeating: 15, count: count), "weather_code": Array(repeating: 3, count: count),
        "is_day": Array(repeating: 1, count: count), "precipitation": Array(repeating: 0.5, count: count),
        "precipitation_probability": Array(repeating: 25, count: count)]]
    return try JSONSerialization.data(withJSONObject: object)
  }

  static func parserAndRequestTests() throws {
    let data = try fixture()
    let parsed = try MikshatWeatherForecastParser.parse(data, coordinate: coordinate, fetchedAt: now)
    try expect(parsed.hours.count == 120, "Keep previously saved 120-slot forecasts compatible")
    let upcoming = try MikshatWeatherForecastParser.parse(fixture(hourCount: 122), coordinate: coordinate, fetchedAt: now)
    try expect(upcoming.isValid && upcoming.hours.count == 122, "Accept all requested current/upcoming source slots")
    let maximum = try MikshatWeatherForecastParser.parse(fixture(hourCount: 144), coordinate: coordinate, fetchedAt: now)
    try expect(maximum.isValid && maximum.hours.count == 144, "Keep the existing saved-data slot limit")
    do {
      _ = try MikshatWeatherForecastParser.parse(fixture(hourCount: 145), coordinate: coordinate, fetchedAt: now)
      throw Failure.assertion("Excessive forecast slot count accepted")
    } catch MikshatWeatherError.inconsistentHours { }
    try expect(parsed.hours[0].precipitationMm == 0.5 && parsed.hours[0].precipitationProbabilityPercent == 25, "Rain values")
    try expect(parsed.hours[0].precipitationInterval.end == parsed.hours[0].time &&
      parsed.hours[0].precipitationInterval.duration == 3600, "Rain is the previous hour, not instantaneous radar")
    let request = try MikshatOpenMeteoForecastClient().request(for: coordinate)
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
    try expect(query.first { $0.name == "forecast_hours" }?.value == "122", "Current source hour plus 120 complete upcoming rain intervals")
    try expect(query.first { $0.name == "forecast_days" } == nil, "Do not shorten the upcoming horizon to five calendar dates")
    try expect(query.first { $0.name == "hourly" }?.value?.split(separator: ",").count == 8, "Eight hourly fields")
    let legacy = try MikshatOpenMeteoClient().request(for: coordinate)
    try expect(URLComponents(url: legacy.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "forecast_days" }?.value == "3", "Legacy request unchanged")

    var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    var hours = object["hourly"] as! [String: Any]
    hours["precipitation_probability"] = Array(repeating: 101, count: 120)
    hours["precipitation"] = Array(repeating: -1, count: 120)
    object["hourly"] = hours
    let missing = try MikshatWeatherForecastParser.parse(JSONSerialization.data(withJSONObject: object), coordinate: coordinate, fetchedAt: now)
    try expect(missing.hours.allSatisfy { $0.precipitationMm == nil && $0.precipitationProbabilityPercent == nil }, "Invalid quantities stay missing")
    var units = object["hourly_units"] as! [String: String]
    units["precipitation"] = "inch"
    object["hourly_units"] = units
    do {
      _ = try MikshatWeatherForecastParser.parse(JSONSerialization.data(withJSONObject: object), coordinate: coordinate, fetchedAt: now)
      throw Failure.assertion("Wrong precipitation units accepted")
    } catch MikshatWeatherError.incompatibleUnits { }
    units["precipitation"] = "mm"
    object["hourly_units"] = units
    hours["time"] = [now.timeIntervalSince1970, now.timeIntervalSince1970 + 7200]
    object["hourly"] = hours
    do {
      _ = try MikshatWeatherForecastParser.parse(JSONSerialization.data(withJSONObject: object), coordinate: coordinate, fetchedAt: now)
      throw Failure.assertion("Non-hourly times accepted")
    } catch MikshatWeatherError.inconsistentHours { }
  }

  static func geometryAndCoverageTests() throws {
    let large = MikshatWeatherRegionBounds(south: 24.3, north: 25.1, west: 46.2, east: 47)
    let grid = try large.grid()
    try expect(grid.count <= 25 && grid.allSatisfy(large.contains), "Bounded request grid within selected rectangle")
    try expect(grid.contains { $0.latitude == large.south && $0.longitude == large.west }, "Cover rectangle corners")
    do {
      _ = try MikshatWeatherRegionBounds(south: 20, north: 30, west: 40, east: 50).grid()
      throw Failure.assertion("Unbounded download region accepted")
    } catch MikshatOfflineWeatherError.regionTooLarge { }
    do {
      _ = try MikshatWeatherRegionBounds(south: 24, north: 25, west: 179, east: -179).grid()
      throw Failure.assertion("Invalid/dateline rectangle accepted")
    } catch MikshatOfflineWeatherError.invalidRegion { }
    let f = forecast(coordinate: coordinate, now: now)
    try expect(f.hour(at: f.coverageStart!.addingTimeInterval(-1)) == nil, "No pre-forecast extrapolation")
    try expect(f.hour(at: f.coverageEnd!) == nil, "Exact expiry excluded")
    try expect(f.snapshot(at: now)?.hourly.count == 96, "Legacy display remains bounded")
  }

  static func persistenceTests() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = ForecastFixtureClient()
    let store = MikshatOfflineWeatherStore(directory: directory, client: client, now: { now })
    let pack = try await store.download(name: "  Riyadh test  ", bounds: bounds)
    try expect(pack.name == "Riyadh test" && pack.nodes.count == 4, "Named complete pack")
    let afterDownload = await client.count
    let lookup = await store.lookup(at: coordinate, time: now)
    try expect(lookup?.snapshot.coordinate == coordinate && lookup?.pack.id == pack.id, "Requested coordinate with explicit nearby grid source")
    try expect(await client.count == afterDownload, "Offline lookup never fetches")
    try expect(await store.lookup(at: .init(latitude: 24.72, longitude: 46.6), time: now) == nil, "Never cover outside selected rectangle")
    try expect(await store.lookup(at: coordinate, time: pack.coverageEnd!) == nil, "Expired packs unavailable as current weather")
    let restored = MikshatOfflineWeatherStore(directory: directory, client: client, now: { now })
    try expect(await restored.list() == [pack], "Application Support pack reload")
    let original = try Data(contentsOf: directory.appendingPathComponent(pack.id.uuidString).appendingPathExtension("json"))
    await client.set(.failure)
    do {
      _ = try await store.download(name: "Replacement", bounds: bounds, replacingID: pack.id)
      throw Failure.assertion("Offline replacement succeeded")
    } catch is URLError { }
    try expect(await store.list() == [pack], "Failed update retains prior in-memory pack")
    try expect(try Data(contentsOf: directory.appendingPathComponent(pack.id.uuidString).appendingPathExtension("json")) == original,
      "Failed update retains exact prior disk bytes")
    await client.set(.wrongCoordinate)
    do {
      _ = try await store.download(name: "Replacement", bounds: bounds, replacingID: pack.id)
      throw Failure.assertion("Wrong source coordinate accepted")
    } catch MikshatOfflineWeatherError.invalidPack { }
    try await store.delete(id: pack.id)
    try expect(await store.list().isEmpty, "Delete metadata")
    let afterDelete = MikshatOfflineWeatherStore(directory: directory, client: client, now: { now })
    try expect(await afterDelete.list().isEmpty, "Delete survives restart")
    try Data("corrupt".utf8).write(to: directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("json"))
    let corrupt = MikshatOfflineWeatherStore(directory: directory, client: client, now: { now })
    try expect(await corrupt.list().isEmpty, "Corrupt pack safely ignored")
  }

  static func cancellationAndRetryTests() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = ForecastFixtureClient()
    let store = MikshatOfflineWeatherStore(directory: directory, client: client, now: { now })
    let pack = try await store.download(name: "Original", bounds: bounds)
    await client.set(.delayed)
    let before = await client.count
    let update = Task { try await store.download(name: "Cancelled", bounds: bounds, replacingID: pack.id) }
    try await waitForRequest(client, count: before + 1)
    update.cancel()
    do { _ = try await update.value; throw Failure.assertion("Cancelled replacement succeeded") }
    catch is CancellationError { }
    try expect(await store.list() == [pack], "Cancel retains old pack")
    let deleteUpdate = Task { try await store.download(name: "Deleted", bounds: bounds, replacingID: pack.id) }
    try await waitForRequest(client, count: before + 2)
    try await store.delete(id: pack.id)
    await store.cancelDownload()
    deleteUpdate.cancel()
    do { _ = try await deleteUpdate.value; throw Failure.assertion("Deleted pack resurrected") }
    catch is CancellationError { }
    try expect(await store.list().isEmpty, "Deleted pack cannot resurrect after awaiting provider")
    await client.set(.rateLimited)
    do { _ = try await store.download(name: "Limited", bounds: bounds); throw Failure.assertion("Expected rate limit") }
    catch MikshatWeatherError.rateLimited { }
    let count = await client.count
    do { _ = try await store.download(name: "Limited again", bounds: bounds); throw Failure.assertion("Expected cooldown") }
    catch MikshatWeatherError.rateLimited { }
    try expect(await client.count == count, "Provider cooldown blocks all region requests")
  }

  static func waitForRequest(_ client: ForecastFixtureClient, count: Int) async throws {
    for _ in 0..<200 {
      if await client.count >= count { return }
      try await Task.sleep(nanoseconds: 5_000_000)
    }
    throw Failure.assertion("Timed out waiting for controlled fixture request")
  }
}
