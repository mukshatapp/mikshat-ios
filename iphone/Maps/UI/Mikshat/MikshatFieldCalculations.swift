import Foundation

enum MikshatFieldMath {
  static func normalized(_ degrees: Double) -> Double {
    (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
  }

  // Providers report FROM; the arrow points TO, relative to the engine's screen-up bearing.
  static func windAngle(from: Double?, mapBearing: Double?) -> Double? {
    guard let from, let mapBearing, from.isFinite, mapBearing.isFinite,
          from >= 0, from <= 360 else { return nil }
    return normalized(from + 180 - mapBearing)
  }

  static func validCoordinate(latitude: Double, longitude: Double) -> Bool {
    latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
  }

  static func qibla(latitude: Double, longitude: Double) -> Double? {
    guard validCoordinate(latitude: latitude, longitude: longitude) else { return nil }
    let a = latitude * .pi / 180, b = 21.422487 * .pi / 180
    let delta = (39.826206 - longitude) * .pi / 180
    let x = sin(delta) * cos(b)
    let y = cos(a) * sin(b) - sin(a) * cos(b) * cos(delta)
    guard abs(x) + abs(y) > 1e-14 else { return nil }
    return normalized(atan2(x, y) * 180 / .pi)
  }

  static func usableCourse(age: TimeInterval, accuracy: Double, speed: Double,
                           speedAccuracy: Double?, courseAccuracy: Double?, course: Double) -> Bool {
    age.isFinite && age >= 0 && age < 15 && accuracy.isFinite && accuracy >= 0 && accuracy <= 100 &&
      speed.isFinite && speed >= 0.5 && speed < 400 && course.isFinite && course >= 0 && course < 360 &&
      (speedAccuracy.map { $0.isFinite && $0 >= 0 && speed - $0 > 0.2 } ?? true) &&
      (courseAccuracy.map { $0.isFinite && $0 >= 0 && $0 <= 45 } ?? true)
  }
}

struct MikshatWeatherHUDPolicy {
  static let refreshInterval: TimeInterval = 60 * 60
  static let maximumAge: TimeInterval = 90 * 60
  static let movementForRefresh = 3_000.0
  static let maximumDistance = 10_000.0

  static func usable(_ snapshot: MikshatWeatherSnapshot, at location: MikshatWeatherCoordinate,
                     now: Date) -> Bool {
    let age = now.timeIntervalSince(snapshot.fetchedAt)
    let sampleAge = now.timeIntervalSince(snapshot.current.time)
    return location.isValid && age >= 0 && age <= maximumAge &&
      sampleAge >= -15 * 60 && sampleAge <= maximumAge &&
      snapshot.coordinate.distance(to: location) <= maximumDistance
  }
}

struct MikshatHijriDate: Equatable, Codable {
  let year: Int
  let month: Int
  let day: Int
  var isValid: Bool { (1356...1500).contains(year) && (1...12).contains(month) && (1...30).contains(day) }
}

enum MikshatFieldError: Error {
  case invalidData, unavailable, untrustedSource, tooLarge, checksum, cancelled
  case httpStatus(Int)
  case rateLimited(until: Date)
}

struct MikshatUmmAlQuraCalendar {
  struct Month {
    let year: Int
    let month: Int
    let epochDay: Int
  }
  let months: [Month]

  init(csv: String) throws {
    var rows: [Month] = []
    for line in csv.split(whereSeparator: \.isNewline) {
      let fields = line.split(separator: ",", omittingEmptySubsequences: false)
      guard fields.count == 3, let year = Int(fields[0]), let month = Int(fields[1]),
            let day = Int(fields[2]), (1356...1501).contains(year), (1...12).contains(month),
            rows.count <= 1800 else { throw MikshatFieldError.invalidData }
      if let last = rows.last {
        guard [29, 30].contains(day - last.epochDay),
              month == (last.month == 12 ? 1 : last.month + 1),
              year == last.year + (last.month == 12 ? 1 : 0) else { throw MikshatFieldError.invalidData }
      }
      rows.append(Month(year: year, month: month, epochDay: day))
    }
    guard rows.count >= 2 else { throw MikshatFieldError.invalidData }
    months = rows
  }

  static func epochDay(year: Int, month: Int, day: Int) -> Int? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let parts = DateComponents(year: year, month: month, day: day)
    guard (1...12).contains(month), (1...31).contains(day), let date = calendar.date(from: parts),
          calendar.dateComponents([.year, .month, .day], from: date) == parts else { return nil }
    return Int(floor(date.timeIntervalSince1970 / 86_400))
  }

  func date(year: Int, month: Int, day: Int) -> MikshatHijriDate? {
    guard let epoch = Self.epochDay(year: year, month: month, day: day),
          let first = months.first, let last = months.last,
          epoch >= first.epochDay, epoch < last.epochDay else { return nil }
    var low = 0, high = months.count - 1
    while low + 1 < high {
      let middle = (low + high) / 2
      if months[middle].epochDay <= epoch { low = middle } else { high = middle }
    }
    let value = MikshatHijriDate(year: months[low].year, month: months[low].month,
                                day: epoch - months[low].epochDay + 1)
    return value.isValid ? value : nil
  }
}

struct MikshatLocalPrayers {
  let times: [Date]
  let hijri: MikshatHijriDate

  init(year: Int, month: Int, day: Int, latitude: Double, longitude: Double,
       calendar: MikshatUmmAlQuraCalendar) throws {
    guard MikshatFieldMath.validCoordinate(latitude: latitude, longitude: longitude), abs(latitude) <= 60,
          let epoch = MikshatUmmAlQuraCalendar.epochDay(year: year, month: month, day: day),
          let hijri = calendar.date(year: year, month: month, day: day) else { throw MikshatFieldError.unavailable }
    self.hijri = hijri
    let jd = Double(epoch) + 2440587.5 - longitude / 360
    let position = Self.sun(jd + 0.5)
    let asr = atan(1 / (1 + tan(abs(latitude - position.declination) * .pi / 180))) * 180 / .pi
    let noon = 12 - position.equation
    let maghrib = Self.hour(jd, latitude, -0.833, 18, morning: false)
    let hours = [Self.hour(jd, latitude, -18.5, 5, morning: true), noon,
                 Self.hour(jd, latitude, asr, 15, morning: false), maghrib,
                 maghrib + (hijri.month == 9 ? 2 : 1.5)]
    guard hours.allSatisfy(\.isFinite) else { throw MikshatFieldError.unavailable }
    times = hours.map {
      Date(timeIntervalSince1970: Double(epoch) * 86_400 + floor(($0 - longitude / 15) * 60 + 0.5) * 60)
    }
    guard zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }) else { throw MikshatFieldError.invalidData }
  }

  static func next(in dates: [Date], now: Date) -> Int? { dates.firstIndex { $0 > now } }

  private static func sinD(_ d: Double) -> Double { sin(d * .pi / 180) }
  private static func cosD(_ d: Double) -> Double { cos(d * .pi / 180) }
  private static func wrap(_ x: Double, _ span: Double) -> Double {
    (x.truncatingRemainder(dividingBy: span) + span).truncatingRemainder(dividingBy: span)
  }
  private static func sun(_ jd: Double) -> (declination: Double, equation: Double) {
    let d = jd - 2451545
    let m = wrap(357.529 + 0.98560028 * d, 360), l = wrap(280.459 + 0.98564736 * d, 360)
    let lambda = wrap(l + 1.915 * sinD(m) + 0.020 * sinD(2 * m), 360)
    let e = 23.439 - 0.00000036 * d
    let ra = wrap(atan2(cosD(e) * sinD(lambda), cosD(lambda)) * 180 / .pi / 15, 24)
    return (asin(sinD(e) * sinD(lambda)) * 180 / .pi, wrap(l / 15 - ra + 12, 24) - 12)
  }
  private static func hour(_ jd: Double, _ latitude: Double, _ angle: Double,
                           _ seed: Double, morning: Bool) -> Double {
    let s = sun(jd + seed / 24)
    let h = acos((sinD(angle) - sinD(latitude) * sinD(s.declination)) /
                 (cosD(latitude) * cosD(s.declination))) * 180 / .pi / 15
    return 12 - s.equation + (morning ? -h : h)
  }
}
