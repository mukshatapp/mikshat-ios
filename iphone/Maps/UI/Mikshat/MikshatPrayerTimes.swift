import Foundation

/// Local solar calculations; no network or compass heading is required.
/// Times are estimates for sea level, standard (single-shadow) Asr, with no iqama adjustment.
enum MikshatPrayer: String, CaseIterable, Codable {
  case fajr, dhuhr, asr, maghrib, isha
  var localizationKey: String { "mikshat_prayer_" + rawValue }
}

enum MikshatPrayerMethod: String, CaseIterable, Codable {
  case ummAlQura, muslimWorldLeague, egyptian, karachi, northAmerica
  var localizationKey: String { "mikshat_prayer_method_" + rawValue }
  var fajrAngle: Double {
    switch self {
    case .ummAlQura: return 18.5
    case .muslimWorldLeague, .karachi: return 18
    case .egyptian: return 19.5
    case .northAmerica: return 15
    }
  }
  var ishaAngle: Double? {
    switch self {
    case .ummAlQura: return nil
    case .muslimWorldLeague: return 17
    case .egyptian: return 17.5
    case .karachi: return 18
    case .northAmerica: return 15
    }
  }
}

struct MikshatPrayerTime: Equatable {
  let prayer: MikshatPrayer
  let date: Date
}

struct MikshatPrayerDay {
  let date: Date
  let timeZone: TimeZone
  let method: MikshatPrayerMethod
  let times: [MikshatPrayerTime]
}

enum MikshatPrayerCalculator {
  /// A missing solar event at polar latitudes remains unavailable; it is never
  /// replaced with a fabricated clock time or a different day's timetable.
  static func day(containing date: Date, latitude: Double, longitude: Double,
                  timeZone: TimeZone, method: MikshatPrayerMethod = .ummAlQura) -> MikshatPrayerDay? {
    guard date.timeIntervalSince1970.isFinite, date.timeIntervalSince1970 >= 0,
          date.timeIntervalSince1970 <= 253_402_300_799, latitude.isFinite, longitude.isFinite,
          abs(latitude) < 90, abs(longitude) <= 180 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let midnightUTC = utc.date(from: components) else { return nil }
    let julianDay = midnightUTC.timeIntervalSince1970 / 86_400 + 2_440_587.5
    let noonGuess = 720 - longitude * 4

    func event(altitude: Double?, afterNoon: Bool, asr: Bool = false) -> Date? {
      var minute = noonGuess
      for _ in 0..<4 {
        let sun = solarPosition(julianDay: julianDay + minute / 1_440)
        let noon = 720 - longitude * 4 - sun.equationMinutes
        guard let altitude else { minute = noon; continue }
        let elevation = asr ? atan(1 / (1 + tan(abs(latitude - sun.declination) * .pi / 180))) * 180 / .pi : altitude
        let cosine = (sin(elevation * .pi / 180) - sin(latitude * .pi / 180) * sin(sun.declination * .pi / 180)) /
          (cos(latitude * .pi / 180) * cos(sun.declination * .pi / 180))
        guard cosine.isFinite, (-1...1).contains(cosine) else { return nil }
        let angleMinutes = acos(cosine) * 180 / .pi * 4
        minute = noon + (afterNoon ? angleMinutes : -angleMinutes)
      }
      guard minute.isFinite else { return nil }
      return midnightUTC.addingTimeInterval((minute * 60).rounded())
    }

    let fajr = event(altitude: -method.fajrAngle, afterNoon: false)
    let dhuhr = event(altitude: nil, afterNoon: true)
    let asr = event(altitude: 0, afterNoon: true, asr: true)
    let maghrib = event(altitude: -0.833, afterNoon: true)
    let isha: Date?
    if let angle = method.ishaAngle {
      isha = event(altitude: -angle, afterNoon: true)
    } else {
      var hijri = Calendar(identifier: .islamicUmmAlQura)
      hijri.timeZone = timeZone
      // The Umm al-Qura convention uses 120 minutes in Ramadan, 90 otherwise.
      let interval: TimeInterval = hijri.component(.month, from: date) == 9 ? 120 * 60 : 90 * 60
      isha = maghrib?.addingTimeInterval(interval)
    }
    let values: [(MikshatPrayer, Date?)] = [(.fajr, fajr), (.dhuhr, dhuhr), (.asr, asr), (.maghrib, maghrib), (.isha, isha)]
    let times = values.compactMap { prayer, time in time.map { MikshatPrayerTime(prayer: prayer, date: $0) } }
    return MikshatPrayerDay(date: calendar.startOfDay(for: date), timeZone: timeZone, method: method, times: times)
  }

  static func next(after now: Date, latitude: Double, longitude: Double, timeZone: TimeZone,
                   method: MikshatPrayerMethod = .ummAlQura) -> MikshatPrayerTime? {
    guard let today = day(containing: now, latitude: latitude, longitude: longitude, timeZone: timeZone, method: method) else { return nil }
    if let upcoming = today.times.first(where: { $0.date > now }) { return upcoming }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
          let day = day(containing: tomorrow, latitude: latitude, longitude: longitude, timeZone: timeZone, method: method) else { return nil }
    return day.times.first { $0.prayer == .fajr && $0.date > now }
  }

  private static func solarPosition(julianDay: Double) -> (declination: Double, equationMinutes: Double) {
    let century = (julianDay - 2_451_545) / 36_525
    let longitude = normalized(280.46646 + century * (36_000.76983 + century * 0.0003032))
    let anomaly = normalized(357.52911 + century * (35_999.05029 - 0.0001537 * century)) * .pi / 180
    let eccentricity = 0.016708634 - century * (0.000042037 + 0.0000001267 * century)
    let center1: Double = sin(anomaly) * (1.914602 - century * (0.004817 + 0.000014 * century))
    let center2: Double = sin(2 * anomaly) * (0.019993 - 0.000101 * century)
    let center3: Double = sin(3 * anomaly) * 0.000289
    let center = center1 + center2 + center3
    let omega = (125.04 - 1_934.136 * century) * .pi / 180
    let apparent = (longitude + center - 0.00569 - 0.00478 * sin(omega)) * .pi / 180
    let meanObliquity = 23 + (26 + (21.448 - century * (46.815 + century * (0.00059 - century * 0.001813))) / 60) / 60
    let obliquity = (meanObliquity + 0.00256 * cos(omega)) * .pi / 180
    let declination = asin(sin(obliquity) * sin(apparent)) * 180 / .pi
    let y = pow(tan(obliquity / 2), 2)
    let l = longitude * .pi / 180
    let term1: Double = y * sin(2 * l)
    let term2: Double = 2 * eccentricity * sin(anomaly)
    let term3: Double = 4 * eccentricity * y * sin(anomaly) * cos(2 * l)
    let term4: Double = 0.5 * y * y * sin(4 * l)
    let term5: Double = 1.25 * eccentricity * eccentricity * sin(2 * anomaly)
    let equation = term1 - term2 + term3 - term4 - term5
    return (declination, equation * 180 / .pi * 4)
  }

  private static func normalized(_ value: Double) -> Double {
    let wrapped = value.truncatingRemainder(dividingBy: 360)
    return wrapped < 0 ? wrapped + 360 : wrapped
  }
}
