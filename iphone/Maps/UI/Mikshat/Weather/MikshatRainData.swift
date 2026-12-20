import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MikshatRainProduct: String, Codable, Sendable {
  case observedRate
  case forecastHourlyAmount

  var unit: String { self == .observedRate ? "mm/h" : "mm" }
}

struct MikshatRainCell: Codable, Equatable, Sendable {
  let coordinate: MikshatWeatherCoordinate
  let value: Double
  let probabilityPercent: Double?
  let halfSizeMeters: Double

  var isValid: Bool {
    coordinate.isValid && value.isFinite && (0...2000).contains(value) && halfSizeMeters.isFinite &&
      (1...100_000).contains(halfSizeMeters) &&
      (probabilityPercent.map { $0.isFinite && (0...100).contains($0) } ?? true)
  }
}

struct MikshatRainFrame: Codable, Equatable, Sendable {
  let id: String
  let intervalStart: Date
  let intervalEnd: Date
  let source: String
  let product: MikshatRainProduct
  let cells: [MikshatRainCell]
  var tileTemplate: URL? { nil }

  var isValid: Bool {
    !id.isEmpty && id.count <= 128 && !source.isEmpty && source.count <= 256 && intervalEnd > intervalStart &&
      intervalEnd.timeIntervalSince(intervalStart) <= 3600 && !cells.isEmpty && cells.count <= 4096 &&
      cells.allSatisfy(\.isValid)
  }
}

enum MikshatRainError: Error, Equatable {
  case notConfigured, invalidFeed, locationUnavailable, unavailable
}

struct MikshatRainArchive: Decodable {
  let version: Int
  let attribution: String
  let frames: [MikshatRainFrame]

  /// An incomplete archive stays incomplete: no fabricated frames or extrapolation to the current time.
  static func parse(_ data: Data, now: Date) throws -> MikshatRainArchive {
    guard data.count <= 4 * 1024 * 1024 else { throw MikshatRainError.invalidFeed }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let archive = try? decoder.decode(MikshatRainArchive.self, from: data), archive.version == 1,
          !archive.attribution.isEmpty, archive.attribution.count <= 1024, archive.frames.count <= 1500,
          archive.frames.allSatisfy({ $0.isValid && $0.product == .observedRate }),
          Set(archive.frames.map(\.id)).count == archive.frames.count else { throw MikshatRainError.invalidFeed }
    let cutoff = now.addingTimeInterval(-24 * 3600)
    let frames = archive.frames.filter { $0.intervalEnd > cutoff && $0.intervalEnd <= now }
      .sorted { $0.intervalEnd < $1.intervalEnd }
    guard !frames.isEmpty else { throw MikshatRainError.unavailable }
    return MikshatRainArchive(version: 1, attribution: archive.attribution, frames: frames)
  }
}

struct MikshatRainTimeline {
  let frames: [MikshatRainFrame]

  func frames(on day: Date, timeZone: TimeZone) -> [MikshatRainFrame] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return frames.filter { calendar.isDate($0.intervalStart, inSameDayAs: day) }
  }

  static func forecast(_ forecasts: [MikshatWeatherForecast], halfSizeMeters: Double = 5000) -> MikshatRainTimeline {
    let valid = forecasts.filter(\.isValid)
    let times = Set(valid.flatMap { $0.hours.map(\.time) }).sorted()
    let frames = times.compactMap { end -> MikshatRainFrame? in
      let cells = valid.compactMap { forecast -> MikshatRainCell? in
        guard let hour = forecast.hours.first(where: { $0.time == end }), let amount = hour.precipitationMm else { return nil }
        return MikshatRainCell(coordinate: forecast.coordinate, value: amount,
                               probabilityPercent: hour.precipitationProbabilityPercent, halfSizeMeters: halfSizeMeters)
      }
      guard !cells.isEmpty else { return nil }
      return MikshatRainFrame(id: "forecast-\(Int(end.timeIntervalSince1970))", intervalStart: end.addingTimeInterval(-3600),
                              intervalEnd: end, source: "Open-Meteo", product: .forecastHourlyAmount, cells: cells)
    }
    return MikshatRainTimeline(frames: frames)
  }
}

struct MikshatRainArchiveClient {
  let endpoint: URL?

  init(endpoint: URL? = nil) {
    self.endpoint = endpoint ?? (Bundle.main.object(forInfoDictionaryKey: "MikshatRainManifestURL") as? String)
      .flatMap(URL.init(string:))
  }

  func fetch(now: Date = Date()) async throws -> MikshatRainArchive {
    guard let endpoint else { throw MikshatRainError.notConfigured }
    guard endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil, endpoint.password == nil,
          endpoint.fragment == nil else { throw MikshatRainError.invalidFeed }
    do {
      let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
      let (data, response) = try await MikshatWeatherBoundedRequest.load(request: request, maximumBytes: 4 * 1024 * 1024)
      guard response.statusCode == 200,
            response.url?.scheme == "https", response.url?.host == endpoint.host else { throw MikshatRainError.unavailable }
      return try MikshatRainArchive.parse(data, now: now)
    } catch let error as MikshatRainError { throw error }
    catch is CancellationError { throw CancellationError() }
    catch { throw MikshatRainError.unavailable }
  }
}
