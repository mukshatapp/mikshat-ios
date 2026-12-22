import Foundation

enum MikshatRainProduct: String, Codable, Sendable {
  case forecastHourlyAmount

  var unit: String { "mm" }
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
  var isValid: Bool {
    !id.isEmpty && id.count <= 128 && !source.isEmpty && source.count <= 256 && intervalEnd > intervalStart &&
      intervalEnd.timeIntervalSince(intervalStart) <= 3600 && !cells.isEmpty && cells.count <= 4096 &&
      cells.allSatisfy(\.isValid)
  }
}

enum MikshatRainError: Error, Equatable {
  case locationUnavailable, unavailable
}

struct MikshatRainTimeline {
  let frames: [MikshatRainFrame]

  func frames(on day: Date, timeZone: TimeZone) -> [MikshatRainFrame] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return frames.filter { calendar.isDate($0.intervalStart, inSameDayAs: day) }
  }

  /// Keep source-hour amounts intact. The window starts at the next complete
  /// source hour (or now at an exact boundary), lasts 120 absolute hours, and
  /// never extends to compensate for missing precipitation or shorter saved data.
  static func forecast(_ forecasts: [MikshatWeatherForecast], now: Date,
                       halfSizeMeters: Double = 5000) -> MikshatRainTimeline {
    guard MikshatWeatherTime.isValid(now.timeIntervalSince1970), halfSizeMeters.isFinite,
          (1...100_000).contains(halfSizeMeters) else { return .init(frames: []) }
    let valid = forecasts.filter(\.isValid)
    let times = Set(valid.flatMap { $0.hours.map(\.time) }).sorted()
    guard let referenceEnd = times.first,
          times.allSatisfy({ $0.timeIntervalSince(referenceEnd).truncatingRemainder(dividingBy: 3600) == 0 }) else {
      // Mixed source phases would overlap hourly amounts and exhaust 120 frames
      // before 120 hours. Refuse them rather than shifting or rebinning data.
      return .init(frames: [])
    }
    let referenceStart = referenceEnd.addingTimeInterval(-3600)
    let start = referenceStart.addingTimeInterval(ceil(now.timeIntervalSince(referenceStart) / 3600) * 3600)
    let limit = start.addingTimeInterval(120 * 3600)
    let future = times.filter { $0.addingTimeInterval(-3600) >= now && $0 > start && $0 <= limit }.prefix(120)
    let frames = future.compactMap { end -> MikshatRainFrame? in
      let cells = valid.compactMap { forecast -> MikshatRainCell? in
        guard let hour = forecast.hours.first(where: { $0.time == end }), let amount = hour.precipitationMm else { return nil }
        let cell = MikshatRainCell(coordinate: forecast.coordinate, value: amount,
                                  probabilityPercent: hour.precipitationProbabilityPercent, halfSizeMeters: halfSizeMeters)
        return cell.isValid ? cell : nil
      }
      guard !cells.isEmpty, cells.count <= 4096 else { return nil }
      return MikshatRainFrame(id: "forecast-\(Int(end.timeIntervalSince1970))", intervalStart: end.addingTimeInterval(-3600),
                              intervalEnd: end, source: "Open-Meteo", product: .forecastHourlyAmount, cells: cells)
    }
    return MikshatRainTimeline(frames: frames)
  }
}
