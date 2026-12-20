import Foundation

struct MikshatMeasurementPoint: Equatable {
  let latitude: Double
  let longitude: Double

  var isValid: Bool {
    latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
  }

  func distance(to other: Self) -> Double {
    guard isValid, other.isValid else { return .nan }
    let radians = Double.pi / 180
    let a = latitude * radians
    let b = other.latitude * radians
    let dLat = (other.latitude - latitude) * radians
    let dLon = (other.longitude - longitude) * radians
    let h = pow(sin(dLat / 2), 2) + cos(a) * cos(b) * pow(sin(dLon / 2), 2)
    // Match the core's ms::kEarthRadiusMeters so saved tracks and the measurement agree.
    return 2 * 6_378_000 * asin(sqrt(min(1, max(0, h))))
  }

  func interpolated(to other: Self, fraction: Double) -> Self {
    if fraction <= 0 { return self }
    if fraction >= 1 { return other }
    let radians = Double.pi / 180
    let a = latitude * radians
    let b = other.latitude * radians
    let delta = (other.longitude - longitude) * radians
    let bearing = atan2(sin(delta) * cos(b), cos(a) * sin(b) - sin(a) * cos(b) * cos(delta))
    let angle = distance(to: other) / 6_378_000 * min(1, max(0, fraction))
    let lat = asin(min(1, max(-1, sin(a) * cos(angle) + cos(a) * sin(angle) * cos(bearing))))
    let lon = longitude * radians + atan2(sin(bearing) * sin(angle) * cos(a), cos(angle) - sin(a) * sin(lat))
    return Self(latitude: lat / radians, longitude: (lon / radians + 540).truncatingRemainder(dividingBy: 360) - 180)
  }
}

/// A manually drawn line, independent of GPS recording and road routing.
struct MikshatMeasurement {
  private(set) var points: [MikshatMeasurementPoint] = []

  var segmentDistances: [Double] {
    zip(points, points.dropFirst()).map { $0.distance(to: $1) }
  }

  var totalDistance: Double { segmentDistances.reduce(0, +) }
  var canSave: Bool { points.count >= 2 && totalDistance > 0.01 }

  @discardableResult
  mutating func append(_ point: MikshatMeasurementPoint) -> Bool {
    guard point.isValid, points.last.map({ $0.distance(to: point) > 0.01 }) ?? true else { return false }
    points.append(point)
    return true
  }

  @discardableResult
  mutating func movePoint(at index: Int, to point: MikshatMeasurementPoint) -> Bool {
    guard points.indices.contains(index), point.isValid,
          index == 0 || points[index - 1].distance(to: point) > 0.01,
          index == points.count - 1 || points[index + 1].distance(to: point) > 0.01 else { return false }
    points[index] = point
    return true
  }

  mutating func undo() { _ = points.popLast() }
}
