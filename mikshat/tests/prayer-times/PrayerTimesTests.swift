import Foundation

private enum Failure: Error { case assertion(String) }

@main
private enum PrayerTimesTests {
  static func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure.assertion(message) }
  }

  static func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

  static func main() throws {
    let riyadh = TimeZone(identifier: "Asia/Riyadh")!
    let midday = date("2026-01-15T09:00:00Z")
    let day = MikshatPrayerCalculator.day(containing: midday, latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)!
    try expect(day.times.map(\.prayer) == MikshatPrayer.allCases, "Five prayers, in chronological order; sunrise is not a sixth prayer")
    try expect(zip(day.times, day.times.dropFirst()).allSatisfy { $0.date < $1.date }, "Daily events must increase")
    // Independent reference: AlAdhan v1 timings, method=4 (Umm al-Qura),
    // school=0, Riyadh, 15 January 2026. Allow 3 min for rounding/conventions.
    let reference = ["2026-01-15T02:17:00Z", "2026-01-15T09:03:00Z", "2026-01-15T12:05:00Z", "2026-01-15T14:26:00Z", "2026-01-15T15:56:00Z"].map(date)
    for (event, expected) in zip(day.times, reference) {
      try expect(abs(event.date.timeIntervalSince(expected)) < 180, "Independent Riyadh timetable: \(event.prayer)")
    }
    try expect(day.times[4].date.timeIntervalSince(day.times[3].date) == 90 * 60, "Umm al-Qura normal Isha interval")
    let ramadan = MikshatPrayerCalculator.day(containing: date("2026-02-20T09:00:00Z"), latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)!
    try expect(ramadan.times[4].date.timeIntervalSince(ramadan.times[3].date) == 120 * 60, "Umm al-Qura Ramadan Isha interval")
    let afterIsha = day.times[4].date.addingTimeInterval(1)
    let next = MikshatPrayerCalculator.next(after: afterIsha, latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)!
    try expect(next.prayer == .fajr && next.date > afterIsha, "Tomorrow Fajr follows Isha")
    try expect(MikshatPrayerCalculator.next(after: day.times[0].date.addingTimeInterval(-1), latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)?.prayer == .fajr, "Next prayer while stationary before Fajr")
    try expect(MikshatPrayerCalculator.next(after: day.times[0].date, latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)?.prayer == .dhuhr, "Prayer boundary switches without negative countdown")
    try expect(MikshatPrayerCalculator.day(containing: midday, latitude: .nan, longitude: 46, timeZone: riyadh) == nil, "Reject nonfinite coordinates")
    try expect(MikshatPrayerCalculator.day(containing: midday, latitude: 91, longitude: 46, timeZone: riyadh) == nil, "Reject invalid latitude")
    let polar = MikshatPrayerCalculator.day(containing: date("2026-06-21T12:00:00Z"), latitude: 78, longitude: 15, timeZone: TimeZone(identifier: "Arctic/Longyearbyen")!)!
    try expect(!polar.times.contains { $0.prayer == .fajr || $0.prayer == .maghrib || $0.prayer == .isha }, "No invented polar sunrise or twilight")
    let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    let beforeDST = MikshatPrayerCalculator.day(containing: date("2026-03-07T20:00:00Z"), latitude: 34.05, longitude: -118.24, timeZone: losAngeles, method: .northAmerica)!
    let afterDST = MikshatPrayerCalculator.day(containing: date("2026-03-08T20:00:00Z"), latitude: 34.05, longitude: -118.24, timeZone: losAngeles, method: .northAmerica)!
    let noon0 = beforeDST.times.first { $0.prayer == .dhuhr }!.date
    let noon1 = afterDST.times.first { $0.prayer == .dhuhr }!.date
    try expect(losAngeles.secondsFromGMT(for: noon1) - losAngeles.secondsFromGMT(for: noon0) == 3_600, "Timezone uses the event's daylight-saving offset")
    try expect(abs(noon1.timeIntervalSince(noon0) - 86_400) < 120, "Solar noon remains absolute through DST")
    let midnight = date("2026-01-15T21:01:00Z")
    let nextDay = MikshatPrayerCalculator.day(containing: midnight, latitude: 24.7136, longitude: 46.6753, timeZone: riyadh)!
    try expect(nextDay.times.first!.date > midnight, "Local midnight changes day before UTC midnight")
    try expect(abs(MikshatWeatherStripPolicy.rotationRadians(windFromDegrees: 90, cameraBearingDegrees: 0)! - .pi / 2) < 0.00001, "East-origin wind points east, not west")
    try expect(abs(MikshatWeatherStripPolicy.rotationRadians(windFromDegrees: 90, cameraBearingDegrees: 90)!) < 0.00001, "Map rotation preserves true wind origin")
    try expect(MikshatWeatherStripPolicy.rotationRadians(windFromDegrees: .nan, cameraBearingDegrees: 0) == nil, "Invalid arrow bearing remains unavailable")
    try weatherHourCoverage()
    print("PASS: independent Umm al-Qura reference, five prayers, Ramadan, tomorrow Fajr, stationary boundary, invalid/polar locations, timezone/DST/midnight, true wind origin and saved forecast-hour bounds")
  }

  static func weatherHourCoverage() throws {
    let now = date("2026-01-15T09:30:00Z")
    let hour = MikshatWeatherSample(time: date("2026-01-15T09:00:00Z"), temperatureC: 20, windSpeedKmh: 10, windDirectionDegrees: 90, windGustsKmh: nil, weatherCode: nil, isDay: nil)
    let old = MikshatWeatherSample(time: date("2026-01-14T09:00:00Z"), temperatureC: 45, windSpeedKmh: 1, windDirectionDegrees: 0, windGustsKmh: nil, weatherCode: nil, isDay: nil)
    let snapshot = MikshatWeatherSnapshot(coordinate: MikshatWeatherCoordinate(latitude: 24.7, longitude: 46.7), fetchedAt: old.time, timeZoneIdentifier: "Asia/Riyadh", current: old, hourly: [hour])
    try expect(MikshatWeatherStripPolicy.sample(in: snapshot, at: now) == hour, "Offline strip selects covered forecast hour instead of stale current")
    try expect(MikshatWeatherStripPolicy.sample(in: snapshot, at: date("2026-01-15T10:00:00Z")) == nil, "Forecast hour expiry clears values")
    try expect(MikshatWeatherStripPolicy.sample(in: snapshot, at: date("2026-01-15T08:59:59Z")) == nil, "Future forecast hour is not current")
  }
}
