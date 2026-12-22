import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Open-Meteo precipitation is the amount during the preceding hour, ending at `time`.
/// It is a model forecast, never a radar observation or a real-time rainfall measurement.
struct MikshatForecastHour: Codable, Equatable, Sendable {
  let sample: MikshatWeatherSample
  let precipitationMm: Double?
  let precipitationProbabilityPercent: Double?

  var time: Date { sample.time }
  var precipitationInterval: DateInterval { DateInterval(start: time.addingTimeInterval(-3600), end: time) }
  var isValid: Bool {
    sample.isValid && (precipitationMm.map { $0.isFinite && $0 >= 0 } ?? true) &&
      (precipitationProbabilityPercent.map { $0.isFinite && (0...100).contains($0) } ?? true)
  }
}

struct MikshatWeatherForecast: Codable, Equatable, Sendable {
  let coordinate: MikshatWeatherCoordinate
  let fetchedAt: Date
  let timeZoneIdentifier: String
  let hours: [MikshatForecastHour]

  var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)! }
  var coverageStart: Date? { hours.first?.time }
  var coverageEnd: Date? { hours.last?.time.addingTimeInterval(3600) }
  var isValid: Bool {
    coordinate.isValid && MikshatWeatherTime.isValid(fetchedAt.timeIntervalSince1970) &&
      TimeZone(identifier: timeZoneIdentifier) != nil && !hours.isEmpty && hours.count <= 144 &&
      hours.allSatisfy(\.isValid) &&
      zip(hours, hours.dropFirst()).allSatisfy { abs($1.time.timeIntervalSince($0.time) - 3600) < 0.01 }
  }

  /// A saved hour is only usable within that hour, without extrapolating expired forecasts.
  func hour(at date: Date) -> MikshatForecastHour? {
    guard MikshatWeatherTime.isValid(date.timeIntervalSince1970) else { return nil }
    return hours.last { $0.time <= date && date.timeIntervalSince($0.time) < 3600 }
  }

  func snapshot(at date: Date, for requestedCoordinate: MikshatWeatherCoordinate? = nil) -> MikshatWeatherSnapshot? {
    guard let current = hour(at: date) else { return nil }
    return MikshatWeatherSnapshot(coordinate: requestedCoordinate ?? coordinate, fetchedAt: fetchedAt,
                                  timeZoneIdentifier: timeZoneIdentifier, current: current.sample,
                                  hourly: Array(hours.lazy.filter { $0.time >= current.time }.prefix(96).map(\.sample)))
  }
}

protocol MikshatWeatherForecastClient: Sendable {
  func fetch(for coordinate: MikshatWeatherCoordinate, now: Date) async throws -> MikshatWeatherForecast
}

/// Uses the same provider as the existing point weather screen. The existing three-day request
/// stays unchanged; manual downloads and rainfall forecasts use this separate hourly request.
/// Open-Meteo anchors forecast_hours to the current hour. 122 source timestamps
/// retain current weather plus the next 120 complete future precipitation intervals,
/// including when the request is made between hour boundaries. Existing saved
/// forecasts of up to 144 slots remain compatible and may cover a shorter horizon.
/// Production commercial use requires the appropriate Open-Meteo subscription/configuration.
struct MikshatOpenMeteoForecastClient: MikshatWeatherForecastClient {
  let configuration: MikshatWeatherConfiguration

  init(configuration: MikshatWeatherConfiguration = .init()) { self.configuration = configuration }

  func request(for coordinate: MikshatWeatherCoordinate) throws -> URLRequest {
    guard coordinate.isValid else { throw MikshatWeatherError.invalidCoordinate }
    var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
    url.queryItems = [
      URLQueryItem(name: "latitude", value: String(coordinate.latitude)),
      URLQueryItem(name: "longitude", value: String(coordinate.longitude)),
      URLQueryItem(name: "hourly", value: "temperature_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,weather_code,is_day,precipitation,precipitation_probability"),
      URLQueryItem(name: "temperature_unit", value: "celsius"),
      URLQueryItem(name: "wind_speed_unit", value: "kmh"),
      URLQueryItem(name: "precipitation_unit", value: "mm"),
      URLQueryItem(name: "timeformat", value: "unixtime"),
      URLQueryItem(name: "timezone", value: "auto"),
      URLQueryItem(name: "forecast_hours", value: "122")
    ]
    var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: configuration.requestTimeout)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    return request
  }

  func fetch(for coordinate: MikshatWeatherCoordinate, now: Date) async throws -> MikshatWeatherForecast {
    let start = ProcessInfo.processInfo.systemUptime
    let (data, response) = try await MikshatWeatherBoundedRequest.load(
      request: request(for: coordinate), maximumBytes: configuration.maximumResponseBytes)
    let receivedAt = now.addingTimeInterval(max(0, ProcessInfo.processInfo.systemUptime - start))
    guard (200...299).contains(response.statusCode) else {
      if let until = MikshatOpenMeteoClient.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: receivedAt) {
        throw MikshatWeatherError.rateLimited(until: until)
      }
      if response.statusCode == 429 { throw MikshatWeatherError.rateLimited(until: receivedAt.addingTimeInterval(60)) }
      throw MikshatWeatherError.httpStatus(response.statusCode)
    }
    return try MikshatWeatherForecastParser.parse(data, coordinate: coordinate, fetchedAt: receivedAt,
                                                  maximumBytes: configuration.maximumResponseBytes)
  }
}

enum MikshatWeatherForecastParser {
  private struct Hours: Decodable {
    let time: [Double]
    let temperature_2m: [Double?]?
    let wind_speed_10m: [Double?]?
    let wind_direction_10m: [Double?]?
    let wind_gusts_10m: [Double?]?
    let weather_code: [Double?]?
    let is_day: [Double?]?
    let precipitation: [Double?]?
    let precipitation_probability: [Double?]?
  }
  private struct Response: Decodable {
    let timezone: String
    let hourly_units: [String: String]
    let hourly: Hours
  }

  static func parse(_ data: Data, coordinate: MikshatWeatherCoordinate, fetchedAt: Date,
                    maximumBytes: Int = 512 * 1024) throws -> MikshatWeatherForecast {
    guard data.count <= maximumBytes else { throw MikshatWeatherError.responseTooLarge }
    guard coordinate.isValid else { throw MikshatWeatherError.invalidCoordinate }
    guard let response = try? JSONDecoder().decode(Response.self, from: data),
          TimeZone(identifier: response.timezone) != nil,
          MikshatWeatherTime.isValid(fetchedAt.timeIntervalSince1970) else { throw MikshatWeatherError.invalidResponse }
    let h = response.hourly
    let count = h.time.count
    guard count > 0, count <= 144, h.time.allSatisfy(MikshatWeatherTime.isValid),
          zip(h.time, h.time.dropFirst()).allSatisfy({ abs($1 - $0 - 3600) < 0.01 }) else {
      throw MikshatWeatherError.inconsistentHours
    }
    let values = [h.temperature_2m, h.wind_speed_10m, h.wind_direction_10m, h.wind_gusts_10m,
                  h.weather_code, h.is_day, h.precipitation, h.precipitation_probability]
    guard values.allSatisfy({ $0 == nil || $0?.count == count }) else { throw MikshatWeatherError.inconsistentHours }
    let expected = [("temperature_2m", "°C"), ("wind_speed_10m", "km/h"), ("wind_direction_10m", "°"),
                    ("wind_gusts_10m", "km/h"), ("weather_code", "wmo code"), ("is_day", ""),
                    ("precipitation", "mm"), ("precipitation_probability", "%")]
    guard response.hourly_units["time"] == "unixtime",
          zip(values, expected).allSatisfy({ values, item in values == nil || response.hourly_units[item.0] == item.1 }) else {
      throw MikshatWeatherError.incompatibleUnits
    }
    func number(_ array: [Double?]?, _ i: Int, nonnegative: Bool = false) -> Double? {
      guard let value = array?[i], value.isFinite, !nonnegative || value >= 0 else { return nil }
      return value
    }
    let hours = (0..<count).map { i -> MikshatForecastHour in
      let code = number(h.weather_code, i).flatMap { (0...999).contains($0) && $0.rounded() == $0 ? Int($0) : nil }
      let day = number(h.is_day, i).flatMap { $0 == 0 ? false : $0 == 1 ? true : nil }
      let probability = number(h.precipitation_probability, i).flatMap { (0...100).contains($0) ? $0 : nil }
      let sample = MikshatWeatherSample(time: Date(timeIntervalSince1970: h.time[i]),
        temperatureC: number(h.temperature_2m, i), windSpeedKmh: number(h.wind_speed_10m, i, nonnegative: true),
        windDirectionDegrees: number(h.wind_direction_10m, i), windGustsKmh: number(h.wind_gusts_10m, i, nonnegative: true),
        weatherCode: code, isDay: day)
      return MikshatForecastHour(sample: sample, precipitationMm: number(h.precipitation, i, nonnegative: true),
                                precipitationProbabilityPercent: probability)
    }
    let forecast = MikshatWeatherForecast(coordinate: coordinate, fetchedAt: fetchedAt,
                                         timeZoneIdentifier: response.timezone, hours: hours)
    guard forecast.isValid else { throw MikshatWeatherError.invalidResponse }
    return forecast
  }
}
