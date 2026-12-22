import Foundation

struct MikshatWeatherRegionBounds: Codable, Equatable, Sendable {
  let south: Double
  let north: Double
  let west: Double
  let east: Double

  var isValid: Bool {
    [south, north, west, east].allSatisfy(\.isFinite) && south < north && west < east &&
      south >= -85 && north <= 85 && west >= -180 && east <= 180
  }
  var center: MikshatWeatherCoordinate {
    MikshatWeatherCoordinate(latitude: (south + north) / 2, longitude: (west + east) / 2)
  }
  var widthMeters: Double {
    MikshatWeatherCoordinate(latitude: center.latitude, longitude: west)
      .distance(to: MikshatWeatherCoordinate(latitude: center.latitude, longitude: east))
  }
  var heightMeters: Double {
    MikshatWeatherCoordinate(latitude: south, longitude: center.longitude)
      .distance(to: MikshatWeatherCoordinate(latitude: north, longitude: center.longitude))
  }
  func contains(_ coordinate: MikshatWeatherCoordinate) -> Bool {
    isValid && coordinate.isValid && (south...north).contains(coordinate.latitude) && (west...east).contains(coordinate.longitude)
  }

  /// A bounded sample grid, not a claim of street-level weather resolution.
  /// The rectangle is limited to 100 km per side and at most 25 provider requests.
  func grid() throws -> [MikshatWeatherCoordinate] {
    guard isValid else { throw MikshatOfflineWeatherError.invalidRegion }
    guard widthMeters <= 100_000, heightMeters <= 100_000 else { throw MikshatOfflineWeatherError.regionTooLarge }
    let columns = min(5, max(2, Int(ceil(widthMeters / 10_000)) + 1))
    let rows = min(5, max(2, Int(ceil(heightMeters / 10_000)) + 1))
    return (0..<rows).flatMap { row in
      (0..<columns).map { column in
        MikshatWeatherCoordinate(latitude: south + (north - south) * Double(row) / Double(rows - 1),
                                 longitude: west + (east - west) * Double(column) / Double(columns - 1))
      }
    }
  }
}

enum MikshatOfflineWeatherError: Error, Equatable {
  case invalidRegion
  case regionTooLarge
  case invalidName
  case invalidPack
  case storageLimit
  case downloadInProgress
  case packNotFound
}

struct MikshatOfflineWeatherEstimate: Equatable, Sendable {
  let requestCount: Int
  let estimatedBytes: Int
  let forecastDays: Int
  let maximumGridSpacingMeters: Double

  init(bounds: MikshatWeatherRegionBounds) throws {
    let grid = try bounds.grid()
    requestCount = grid.count
    estimatedBytes = grid.count * 128 * 1024
    forecastDays = 5
    let rows = Set(grid.map(\.latitude)).count
    let columns = Set(grid.map(\.longitude)).count
    maximumGridSpacingMeters = max(bounds.heightMeters / Double(rows - 1), bounds.widthMeters / Double(columns - 1))
  }
}

struct MikshatOfflineWeatherPack: Codable, Equatable, Sendable, Identifiable {
  let version: Int
  let id: UUID
  let name: String
  let bounds: MikshatWeatherRegionBounds
  let createdAt: Date
  let updatedAt: Date
  let nodes: [MikshatWeatherForecast]

  var coverageStart: Date? { nodes.compactMap(\.coverageStart).max() }
  var coverageEnd: Date? { nodes.compactMap(\.coverageEnd).min() }
  var source: String { "Open-Meteo" }
  var isValid: Bool {
    guard version == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 80,
          MikshatWeatherTime.isValid(createdAt.timeIntervalSince1970),
          MikshatWeatherTime.isValid(updatedAt.timeIntervalSince1970), updatedAt >= createdAt,
          let grid = try? bounds.grid(), grid.count == nodes.count,
          nodes.allSatisfy(\.isValid), let start = coverageStart, let end = coverageEnd, end > start else { return false }
    // Reject a corrupt or partial grid rather than silently covering an unsampled rectangle.
    return zip(grid, nodes).allSatisfy { $0.distance(to: $1.coordinate) < 1 }
  }
  func isExpired(at date: Date = Date()) -> Bool { coverageEnd.map { $0 <= date } ?? true }
  func hasCoverage(at date: Date) -> Bool {
    guard let start = coverageStart, let end = coverageEnd else { return false }
    return date >= start && date < end
  }
}

struct MikshatOfflineWeatherMatch: Sendable {
  let pack: MikshatOfflineWeatherPack
  let gridCoordinate: MikshatWeatherCoordinate
  let distanceToGridMeters: Double
  let forecast: MikshatWeatherForecast
  let snapshot: MikshatWeatherSnapshot
}

struct MikshatOfflineWeatherProgress: Sendable {
  let completed: Int
  let total: Int
}

/// User-requested packs are independent from the weather screen's automatic cache.
/// They live in Application Support and remain until explicitly deleted or replaced.
actor MikshatOfflineWeatherStore {
  static let shared = MikshatOfflineWeatherStore()
  static let maximumPacks = 20
  static let maximumPackBytes = 8 * 1024 * 1024
  static let maximumTotalBytes = 100 * 1024 * 1024

  private let directory: URL
  private let client: any MikshatWeatherForecastClient
  private let now: @Sendable () -> Date
  private var packs: [UUID: MikshatOfflineWeatherPack]
  private var sizes: [UUID: Int]
  private var operation: (token: UUID, packID: UUID)?
  private var retryAfter: Date?

  init(directory: URL? = nil, client: any MikshatWeatherForecastClient = MikshatOpenMeteoForecastClient(),
       now: @escaping @Sendable () -> Date = { Date() }) {
    let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
      .appendingPathComponent("Mikshat", isDirectory: true).appendingPathComponent("OfflineWeather", isDirectory: true)
    self.directory = root
    self.client = client
    self.now = now
    let loaded = Self.readPacks(in: root)
    packs = loaded.0
    sizes = loaded.1
  }

  func list() -> [MikshatOfflineWeatherPack] { packs.values.sorted { $0.updatedAt > $1.updatedAt } }
  func storedBytes(for id: UUID) -> Int { sizes[id] ?? 0 }
  func totalStoredBytes() -> Int { sizes.values.reduce(0, +) }
  func isDownloading() -> Bool { operation != nil }

  func lookup(at coordinate: MikshatWeatherCoordinate, time: Date = Date()) -> MikshatOfflineWeatherMatch? {
    guard coordinate.isValid else { return nil }
    for pack in list() where pack.bounds.contains(coordinate) && pack.hasCoverage(at: time) {
      guard let node = pack.nodes.min(by: { $0.coordinate.distance(to: coordinate) < $1.coordinate.distance(to: coordinate) }),
            let snapshot = node.snapshot(at: time, for: coordinate) else { continue }
      return MikshatOfflineWeatherMatch(pack: pack, gridCoordinate: node.coordinate,
                                       distanceToGridMeters: node.coordinate.distance(to: coordinate), forecast: node, snapshot: snapshot)
    }
    return nil
  }

  /// Cancellation or any failed sample leaves an existing pack untouched. No automatic retries
  /// multiply requests; a provider Retry-After applies to subsequent manual download attempts.
  func download(name: String, bounds: MikshatWeatherRegionBounds, replacingID: UUID? = nil,
                progress: @escaping @Sendable (MikshatOfflineWeatherProgress) -> Void = { _ in }) async throws -> MikshatOfflineWeatherPack {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 80 else { throw MikshatOfflineWeatherError.invalidName }
    let grid = try bounds.grid()
    guard operation == nil else { throw MikshatOfflineWeatherError.downloadInProgress }
    if let replacingID, packs[replacingID] == nil { throw MikshatOfflineWeatherError.packNotFound }
    guard replacingID != nil || packs.count < Self.maximumPacks else { throw MikshatOfflineWeatherError.storageLimit }
    if let retryAfter, now() < retryAfter { throw MikshatWeatherError.rateLimited(until: retryAfter) }
    let id = replacingID ?? UUID()
    let token = UUID()
    operation = (token, id)
    defer { if operation?.token == token { operation = nil } }
    var nodes = [MikshatWeatherForecast]()
    progress(.init(completed: 0, total: grid.count))
    for coordinate in grid {
      try checkOperation(token)
      do {
        let forecast = try await client.fetch(for: coordinate, now: now())
        try checkOperation(token)
        guard forecast.isValid, forecast.coordinate.distance(to: coordinate) < 25,
              let end = forecast.coverageEnd, end > now(), forecast.hour(at: now()) != nil else {
          throw MikshatOfflineWeatherError.invalidPack
        }
        nodes.append(forecast)
        progress(.init(completed: nodes.count, total: grid.count))
      } catch MikshatWeatherError.rateLimited(let until) {
        retryAfter = until
        throw MikshatWeatherError.rateLimited(until: until)
      }
    }
    try checkOperation(token)
    let updated = now()
    let pack = MikshatOfflineWeatherPack(version: 1, id: id, name: trimmed, bounds: bounds,
      createdAt: packs[id]?.createdAt ?? updated, updatedAt: updated, nodes: nodes)
    guard pack.isValid else { throw MikshatOfflineWeatherError.invalidPack }
    let data = try JSONEncoder().encode(pack)
    guard data.count <= Self.maximumPackBytes,
          totalStoredBytes() - (sizes[id] ?? 0) + data.count <= Self.maximumTotalBytes else {
      throw MikshatOfflineWeatherError.storageLimit
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try checkOperation(token)
    // Atomic rename is the commit point; all samples must succeed before replacing an old file.
    try data.write(to: fileURL(id), options: .atomic)
    var file = fileURL(id)
    var resources = URLResourceValues()
    resources.isExcludedFromBackup = true
    try? file.setResourceValues(resources)
    packs[id] = pack
    sizes[id] = data.count
    return pack
  }

  func cancelDownload() { operation = nil }

  func delete(id: UUID) throws {
    guard packs[id] != nil else { return }
    if operation?.packID == id { operation = nil }
    let file = fileURL(id)
    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    packs[id] = nil
    sizes[id] = nil
  }

  private func checkOperation(_ token: UUID) throws {
    try Task.checkCancellation()
    guard operation?.token == token else { throw CancellationError() }
  }
  private func fileURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("json") }

  private static func readPacks(in directory: URL) -> ([UUID: MikshatOfflineWeatherPack], [UUID: Int]) {
    var packs = [UUID: MikshatOfflineWeatherPack]()
    var sizes = [UUID: Int]()
    guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]) else { return (packs, sizes) }
    for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      guard packs.count < maximumPacks, file.pathExtension == "json",
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
            let attributes = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
            attributes.isRegularFile == true, attributes.isSymbolicLink != true,
            let size = attributes.fileSize, size > 0, size <= maximumPackBytes,
            sizes.values.reduce(0, +) + size <= maximumTotalBytes,
            let data = try? Data(contentsOf: file, options: .mappedIfSafe),
            let pack = try? JSONDecoder().decode(MikshatOfflineWeatherPack.self, from: data),
            pack.id == id, pack.isValid else { continue }
      packs[id] = pack
      sizes[id] = size
    }
    return (packs, sizes)
  }
}
