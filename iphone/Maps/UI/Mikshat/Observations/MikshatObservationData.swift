import Foundation

struct MikshatObservationCoordinate: Codable, Equatable, Sendable {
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
    let d = (other.longitude - longitude) * radians
    let h = pow(sin((b - a) / 2), 2) + cos(a) * cos(b) * pow(sin(d / 2), 2)
    return 6_371_008.8 * 2 * atan2(sqrt(min(1, max(0, h))), sqrt(max(0, 1 - h)))
  }

  func bearing(to other: Self) -> Double? {
    guard isValid, other.isValid, distance(to: other) > 1 else { return nil }
    let radians = Double.pi / 180
    let a = latitude * radians
    let b = other.latitude * radians
    let d = (other.longitude - longitude) * radians
    let angle = atan2(sin(d) * cos(b), cos(a) * sin(b) - sin(a) * cos(b) * cos(d)) / radians
    return (angle + 360).truncatingRemainder(dividingBy: 360)
  }
}

struct MikshatObservationRegion: Codable, Equatable, Sendable {
  // This envelope limits the first release; the provider must apply the actual Saudi border mask.
  static let saudiEnvelope = Self(south: 16, west: 34, north: 33, east: 56)
  let south: Double
  let west: Double
  let north: Double
  let east: Double

  var isValid: Bool {
    [south, west, north, east].allSatisfy(\.isFinite) && south >= -85 && north <= 85 &&
      west >= -180 && east <= 180 && south < north && west < east
  }

  var center: MikshatObservationCoordinate {
    .init(latitude: (south + north) / 2, longitude: (west + east) / 2)
  }

  var approximateAreaSquareKilometers: Double {
    guard isValid else { return .nan }
    let width = MikshatObservationCoordinate(latitude: center.latitude, longitude: west)
      .distance(to: .init(latitude: center.latitude, longitude: east))
    let height = MikshatObservationCoordinate(latitude: south, longitude: center.longitude)
      .distance(to: .init(latitude: north, longitude: center.longitude))
    return width * height / 1_000_000
  }

  func contains(_ point: MikshatObservationCoordinate) -> Bool {
    point.isValid && point.latitude >= south && point.latitude <= north &&
      point.longitude >= west && point.longitude <= east
  }

  func intersects(_ other: Self) -> Bool {
    isValid && other.isValid && south <= other.north && north >= other.south && west <= other.east && east >= other.west
  }

  static func around(_ point: MikshatObservationCoordinate, radiusKilometers: Double = 50) -> Self? {
    guard point.isValid, radiusKilometers.isFinite, radiusKilometers > 0, abs(point.latitude) < 85 else { return nil }
    let latitudeDelta = radiusKilometers / 111.195
    let longitudeDelta = latitudeDelta / max(0.08, cos(point.latitude * .pi / 180))
    let region = Self(south: max(-85, point.latitude - latitudeDelta),
                      west: max(-180, point.longitude - longitudeDelta),
                      north: min(85, point.latitude + latitudeDelta),
                      east: min(180, point.longitude + longitudeDelta))
    return region.isValid ? region : nil
  }
}

enum MikshatObservationKind: String, Codable, CaseIterable, Hashable, Sendable {
  case spring
  case water
}

enum MikshatObservationDensity: String, Codable, Sendable {
  case light, moderate, dense, unknown
}

enum MikshatObservationTrend: String, Codable, Sendable {
  case increasing, stable, decreasing, unknown
}

enum MikshatObservationQuality: String, Codable, Sendable {
  case good, moderate, low, unknown

  var isAcceptedForSearch: Bool { self == .good || self == .moderate }
}

enum MikshatObservationLandUse: String, Codable, Sendable {
  case natural, urban, farm, permanentWater = "permanent_water", irrigation, unknown
}

/// GeoJSON polygon rings use WGS84 longitude/latitude positions. The first ring is the exterior.
struct MikshatObservationGeometry: Codable, Equatable, Sendable {
  typealias Ring = [MikshatObservationCoordinate]
  typealias Polygon = [Ring]
  let polygons: [Polygon]

  private enum CodingKeys: String, CodingKey { case type, coordinates }

  init(polygons: [Polygon]) { self.polygons = polygons }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "Polygon":
      let value = try container.decode([[[Double]]].self, forKey: .coordinates)
      polygons = [try Self.polygon(value)]
    case "MultiPolygon":
      let value = try container.decode([[[[Double]]]].self, forKey: .coordinates)
      polygons = try value.map(Self.polygon)
    default:
      throw MikshatObservationError.invalidGeometry
    }
    guard isValid else { throw MikshatObservationError.invalidGeometry }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode("MultiPolygon", forKey: .type)
    let coordinates: [[[[Double]]]] = polygons.map { polygon in
      polygon.map { ring in ring.map { point in [point.longitude, point.latitude] } }
    }
    try container.encode(coordinates, forKey: .coordinates)
  }

  private static func polygon(_ rings: [[[Double]]]) throws -> Polygon {
    try rings.map { ring in
      try ring.map { point in
        guard point.count == 2 || point.count == 3 else { throw MikshatObservationError.invalidGeometry }
        let coordinate = MikshatObservationCoordinate(latitude: point[1], longitude: point[0])
        guard coordinate.isValid else { throw MikshatObservationError.invalidGeometry }
        return coordinate
      }
    }
  }

  var vertexCount: Int { polygons.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } } }

  var isValid: Bool {
    !polygons.isEmpty && polygons.count <= 256 && vertexCount <= 50_000 && polygons.allSatisfy { polygon in
      !polygon.isEmpty && polygon.count <= 128 && polygon.allSatisfy {
        $0.count >= 4 && $0.first == $0.last && $0.allSatisfy(\.isValid)
      }
    }
  }

  var region: MikshatObservationRegion? {
    let coordinates: [MikshatObservationCoordinate] = polygons.flatMap { polygon in polygon.flatMap { $0 } }
    guard let south = coordinates.map(\.latitude).min(), let north = coordinates.map(\.latitude).max(),
          let west = coordinates.map(\.longitude).min(), let east = coordinates.map(\.longitude).max() else { return nil }
    let value = MikshatObservationRegion(south: south, west: west, north: north, east: east)
    return value.isValid ? value : nil
  }

  func contains(_ point: MikshatObservationCoordinate) -> Bool {
    polygons.contains { polygon in
      guard let exterior = polygon.first, Self.contains(point, in: exterior) else { return false }
      return !polygon.dropFirst().contains { Self.contains(point, in: $0) }
    }
  }

  var referenceCoordinate: MikshatObservationCoordinate? {
    guard isValid else { return nil }
    if let center = region?.center, contains(center) { return center }
    // A boundary vertex is preferable to a bounding-box center outside a concave polygon.
    return polygons.first?.first?.first
  }

  private static func contains(_ point: MikshatObservationCoordinate, in ring: Ring) -> Bool {
    guard point.isValid, ring.count >= 4 else { return false }
    var inside = false
    for index in 1..<ring.count {
      let a = ring[index - 1]
      let b = ring[index]
      let cross = (point.longitude - a.longitude) * (b.latitude - a.latitude) -
        (point.latitude - a.latitude) * (b.longitude - a.longitude)
      if abs(cross) < 1e-10 && point.longitude >= min(a.longitude, b.longitude) &&
          point.longitude <= max(a.longitude, b.longitude) && point.latitude >= min(a.latitude, b.latitude) &&
          point.latitude <= max(a.latitude, b.latitude) { return true }
      if (a.latitude > point.latitude) != (b.latitude > point.latitude) {
        let longitude = (b.longitude - a.longitude) * (point.latitude - a.latitude) /
          (b.latitude - a.latitude) + a.longitude
        if point.longitude < longitude { inside.toggle() }
      }
    }
    return inside
  }
}

struct MikshatObservationSource: Codable, Equatable, Sendable {
  let identifier: String
  let name: String
  let license: String
  let attributionURL: URL?
  let landUseMaskVersion: String

  var isValid: Bool {
    !identifier.isEmpty && identifier.count <= 128 && !name.isEmpty && name.count <= 256 &&
      !license.isEmpty && license.count <= 512 && !landUseMaskVersion.isEmpty && landUseMaskVersion.count <= 128 &&
      (attributionURL == nil || (attributionURL?.scheme == "https" && attributionURL?.host != nil))
  }
}

struct MikshatObservationExclusions: Codable, Equatable, Sendable {
  let urban: Bool
  let farms: Bool
  let permanentWater: Bool
  let irrigation: Bool

  var isComplete: Bool { urban && farms && permanentWater && irrigation }
}

struct MikshatObservation: Codable, Equatable, Sendable, Identifiable {
  struct Properties: Codable, Equatable, Sendable {
    let kind: MikshatObservationKind
    let name: String
    let countryCode: String
    let observedAt: Date
    let previousObservedAt: Date?
    let lastRainAt: Date?
    let lastRainSource: String?
    let lastRainSourceUpdatedAt: Date?
    let areaSquareMeters: Double
    let density: MikshatObservationDensity?
    let trend: MikshatObservationTrend
    let quality: MikshatObservationQuality
    let landUse: MikshatObservationLandUse
    let referenceCoordinate: MikshatObservationCoordinate?
  }

  let type: String
  let id: String
  let geometry: MikshatObservationGeometry
  let properties: Properties

  var kind: MikshatObservationKind { properties.kind }
  var name: String { properties.name }
  var observedAt: Date { properties.observedAt }
  var referenceCoordinate: MikshatObservationCoordinate? {
    if let point = properties.referenceCoordinate, point.isValid, geometry.contains(point) { return point }
    return geometry.referenceCoordinate
  }

  var isSearchEligible: Bool {
    properties.countryCode == "SA" && properties.landUse == .natural && properties.quality.isAcceptedForSearch
  }

  func validate(generatedAt: Date) throws {
    guard type == "Feature", !id.isEmpty, id.count <= 256, !name.isEmpty, name.count <= 256,
          geometry.isValid, geometry.region != nil, referenceCoordinate != nil,
          properties.areaSquareMeters.isFinite, properties.areaSquareMeters > 0,
          properties.observedAt.timeIntervalSince1970.isFinite,
          properties.observedAt <= generatedAt.addingTimeInterval(300) else {
      throw MikshatObservationError.invalidFeature
    }
    if let lastRain = properties.lastRainAt {
      guard lastRain <= generatedAt.addingTimeInterval(300),
            let rainSource = properties.lastRainSource, !rainSource.isEmpty, rainSource.count <= 256,
            let rainUpdate = properties.lastRainSourceUpdatedAt, rainUpdate >= lastRain,
            rainUpdate <= generatedAt.addingTimeInterval(300) else { throw MikshatObservationError.invalidFeature }
    }
    if properties.trend != .unknown {
      guard let previous = properties.previousObservedAt, previous < observedAt else {
        throw MikshatObservationError.missingComparison
      }
    }
    if let point = properties.referenceCoordinate, (!point.isValid || !geometry.contains(point)) {
      throw MikshatObservationError.invalidFeature
    }
  }
}

struct MikshatObservationCollection: Codable, Equatable, Sendable {
  let type: String
  let schemaVersion: Int
  let generatedAt: Date
  let source: MikshatObservationSource
  let exclusions: MikshatObservationExclusions
  let features: [MikshatObservation]

  static func decode(_ data: Data, maximumBytes: Int = 32 * 1024 * 1024) throws -> Self {
    guard !data.isEmpty, data.count <= maximumBytes else { throw MikshatObservationError.responseTooLarge }
    let value = try MikshatObservationCoding.decoder().decode(Self.self, from: data)
    guard value.type == "FeatureCollection", value.schemaVersion == 1, value.source.isValid,
          value.exclusions.isComplete, value.generatedAt.timeIntervalSince1970.isFinite,
          value.features.count <= 10_000 else { throw MikshatObservationError.invalidCollection }
    var ids = Set<String>()
    var vertices = 0
    for feature in value.features {
      try feature.validate(generatedAt: value.generatedAt)
      guard ids.insert(feature.id).inserted else { throw MikshatObservationError.duplicateFeature }
      vertices += feature.geometry.vertexCount
      guard vertices <= 500_000 else { throw MikshatObservationError.responseTooLarge }
    }
    return value
  }
}

enum MikshatObservationError: Error, Equatable {
  case providerNotConfigured
  case invalidRegion
  case regionTooLarge
  case invalidGeometry
  case invalidFeature
  case invalidCollection
  case missingComparison
  case duplicateFeature
  case responseTooLarge
  case httpStatus(Int)
  case invalidResponse
  case storageLimit
  case packageNotFound
  case invalidName
}

enum MikshatObservationCoding {
  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = formatter.date(from: text) { return date }
      formatter.formatOptions = [.withInternetDateTime]
      guard let date = formatter.date(from: text) else {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected ISO 8601 date"))
      }
      return date
    }
    return decoder
  }

  static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }
}
