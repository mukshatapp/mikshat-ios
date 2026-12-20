import Foundation

enum MikshatWeatherStripPolicy {
  /// Meteorological wind direction names its origin, measured clockwise from
  /// true north. Subtract the map camera bearing; do not reverse it by 180°.
  static func rotationRadians(windFromDegrees: Double, cameraBearingDegrees: Double) -> Double? {
    guard windFromDegrees.isFinite, cameraBearingDegrees.isFinite else { return nil }
    let degrees = (windFromDegrees - cameraBearingDegrees).truncatingRemainder(dividingBy: 360)
    return degrees * .pi / 180
  }

  static func sample(in snapshot: MikshatWeatherSnapshot, at now: Date) -> MikshatWeatherSample? {
    let age = now.timeIntervalSince(snapshot.current.time)
    if snapshot.isFresh(at: now), age >= -300, age < 15 * 60 { return snapshot.current }
    // A downloaded forecast is valid only for its actual hour. An old current
    // reading must never be presented as current after connectivity is lost.
    return snapshot.hourly.last { $0.time <= now && now.timeIntervalSince($0.time) < 3_600 }
  }
}
