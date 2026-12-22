import Foundation

struct MikshatObservationPackage: Codable, Equatable, Sendable, Identifiable {
  let id: UUID
  let name: String
  let region: MikshatObservationRegion
  let kinds: Set<MikshatObservationKind>
  let downloadedAt: Date
  let collection: MikshatObservationCollection

  var sourceUpdatedAt: Date { collection.generatedAt }
  var observationCount: Int { collection.features.filter(\.isSearchEligible).count }
}

struct MikshatObservationPackageSummary: Sendable, Identifiable {
  let package: MikshatObservationPackage
  let byteCount: Int
  var id: UUID { package.id }
}

struct MikshatObservationSearchHit: Sendable, Identifiable {
  let observation: MikshatObservation
  let source: MikshatObservationSource
  let sourceUpdatedAt: Date
  let savedAt: Date?
  let distanceMeters: Double
  let bearingDegrees: Double?
  var id: String { "\(source.identifier.utf8.count):\(source.identifier)\(observation.id)" }
}

struct MikshatObservationSearchResults: Sendable {
  enum Origin: Sendable { case online, cached, downloaded }
  let hits: [MikshatObservationSearchHit]
  let sourceUpdatedAt: Date?
  let origin: Origin
  let refreshFailed: Bool
  let providerConfigured: Bool
}

/// User-requested packs live in Application Support, independently of base maps, tracks and favorites.
actor MikshatObservationsStore {
  static let shared = MikshatObservationsStore()
  private static let maximumPackageBytes = 32 * 1024 * 1024
  private static let maximumTotalBytes = 200 * 1024 * 1024
  private static let maximumPackages = 25
  private let directory: URL
  private let client: any MikshatObservationClient
  private let now: @Sendable () -> Date
  private var packages: [UUID: MikshatObservationPackage] = [:]
  private var sizes: [UUID: Int] = [:]
  private var loaded = false
  private var online: (region: MikshatObservationRegion, collection: MikshatObservationCollection, fetchedAt: Date)?

  init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("MikshatObservationRegions", isDirectory: true),
       client: any MikshatObservationClient = MikshatObservationHTTPClient(),
       now: @escaping @Sendable () -> Date = { Date() }) {
    self.directory = directory
    self.client = client
    self.now = now
  }

  var providerConfigured: Bool { client.isConfigured }

  func savedPackages() throws -> [MikshatObservationPackageSummary] {
    try loadPackages()
    return packages.values.sorted { $0.downloadedAt > $1.downloadedAt }.map {
      .init(package: $0, byteCount: sizes[$0.id] ?? 0)
    }
  }

  func search(kind: MikshatObservationKind, near coordinate: MikshatObservationCoordinate,
              query: String = "", radiusKilometers: Double = 50, allowNetwork: Bool = true,
              forceRefresh: Bool = false) async throws -> MikshatObservationSearchResults {
    try loadPackages()
    guard let region = MikshatObservationRegion.around(coordinate, radiusKilometers: radiusKilometers),
          region.intersects(.saudiEnvelope) else { throw MikshatObservationError.invalidRegion }
    guard region.approximateAreaSquareKilometers <= 25_000 else { throw MikshatObservationError.regionTooLarge }
    var refreshFailed = false
    var fetched = false
    let reusable = online.map { $0.region.contains(coordinate) &&
      $0.region.south <= region.south && $0.region.north >= region.north &&
      $0.region.west <= region.west && $0.region.east >= region.east &&
      now().timeIntervalSince($0.fetchedAt) < 600 } ?? false
    if allowNetwork && client.isConfigured && (forceRefresh || !reusable) {
      do {
        let collection = try await client.fetch(region: region, kinds: Set(MikshatObservationKind.allCases))
        try Task.checkCancellation()
        online = (region, collection, now())
        fetched = true
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        refreshFailed = true
        if !hasLocalCoverage(region), online?.region.intersects(region) != true { throw error }
      }
    }
    if !client.isConfigured && !hasLocalCoverage(region) && online == nil {
      throw MikshatObservationError.providerNotConfigured
    }
    let normalized = Self.normalize(query)
    let hits = indexedObservations(in: region, kinds: [kind]).compactMap { record -> MikshatObservationSearchHit? in
      let observation = record.observation
      guard normalized.isEmpty || Self.normalize(observation.name).contains(normalized),
            let point = observation.referenceCoordinate else { return nil }
      let distance = coordinate.distance(to: point)
      guard distance <= radiusKilometers * 1_000 else { return nil }
      return .init(observation: observation, source: record.source, sourceUpdatedAt: record.updatedAt,
                   savedAt: record.savedAt, distanceMeters: distance, bearingDegrees: coordinate.bearing(to: point))
    }.sorted {
      if abs($0.distanceMeters - $1.distanceMeters) > 1 { return $0.distanceMeters < $1.distanceMeters }
      return $0.id < $1.id
    }
    let hasOnline = online?.region.intersects(region) == true
    let updates = packages.values.filter { $0.region.intersects(region) }.map(\.sourceUpdatedAt) +
      (hasOnline ? [online!.collection.generatedAt] : [])
    return .init(hits: hits, sourceUpdatedAt: updates.max(),
                 origin: fetched || (reusable && !refreshFailed) ? .online : (hasOnline ? .cached : .downloaded),
                 refreshFailed: refreshFailed, providerConfigured: client.isConfigured)
  }

  /// Map integration reads the same deduplicated eligible polygons as the search results.
  func observations(in region: MikshatObservationRegion,
                    kinds: Set<MikshatObservationKind>) throws -> [MikshatObservation] {
    try loadPackages()
    guard region.isValid else { throw MikshatObservationError.invalidRegion }
    return indexedObservations(in: region, kinds: kinds).map(\.observation)
  }

  @discardableResult
  func download(name: String, region: MikshatObservationRegion,
                kinds: Set<MikshatObservationKind> = Set(MikshatObservationKind.allCases)) async throws
    -> MikshatObservationPackage {
    try validate(name: name, region: region, kinds: kinds)
    try loadPackages()
    guard packages.count < Self.maximumPackages else { throw MikshatObservationError.storageLimit }
    let collection = try await client.fetch(region: region, kinds: kinds)
    try Task.checkCancellation()
    return try save(id: UUID(), name: name, region: region, kinds: kinds, collection: collection)
  }

  @discardableResult
  func refresh(id: UUID) async throws -> MikshatObservationPackage {
    try loadPackages()
    guard let previous = packages[id] else { throw MikshatObservationError.packageNotFound }
    let collection = try await client.fetch(region: previous.region, kinds: previous.kinds)
    try Task.checkCancellation()
    // A concurrent delete/update must not resurrect or overwrite the user's newer package.
    guard packages[id] == previous else { throw MikshatObservationError.packageNotFound }
    return try save(id: id, name: previous.name, region: previous.region, kinds: previous.kinds, collection: collection)
  }

  /// Imports the same real provider contract as the HTTPS client; useful for approved regional data deliveries.
  @discardableResult
  func importGeoJSON(_ data: Data, name: String, region: MikshatObservationRegion,
                     kinds: Set<MikshatObservationKind> = Set(MikshatObservationKind.allCases)) throws
    -> MikshatObservationPackage {
    try validate(name: name, region: region, kinds: kinds)
    try loadPackages()
    let collection = try MikshatObservationCollection.decode(data)
    return try save(id: UUID(), name: name, region: region, kinds: kinds, collection: collection)
  }

  func remove(id: UUID) throws {
    try loadPackages()
    guard packages[id] != nil else { throw MikshatObservationError.packageNotFound }
    try FileManager.default.removeItem(at: packageURL(id))
    packages[id] = nil
    sizes[id] = nil
  }

  private func loadPackages() throws {
    guard !loaded else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var excludedDirectory = directory
    try excludedDirectory.setResourceValues(values)
    let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
    var decoded: [UUID: MikshatObservationPackage] = [:]
    var byteCounts: [UUID: Int] = [:]
    for url in urls where url.pathExtension == "json" {
      guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { continue }
      let data = try Data(contentsOf: url)
      let package = try MikshatObservationCoding.decoder().decode(MikshatObservationPackage.self, from: data)
      decoded[package.id] = package
      byteCounts[package.id] = data.count
    }
    packages = decoded
    sizes = byteCounts
    loaded = true
  }

  private func validate(name: String, region: MikshatObservationRegion,
                        kinds: Set<MikshatObservationKind>) throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 100 else { throw MikshatObservationError.invalidName }
    guard region.isValid, region.intersects(.saudiEnvelope), !kinds.isEmpty else {
      throw MikshatObservationError.invalidRegion
    }
    guard region.approximateAreaSquareKilometers <= 25_000 else { throw MikshatObservationError.regionTooLarge }
  }

  private func save(id: UUID, name: String, region: MikshatObservationRegion,
                    kinds: Set<MikshatObservationKind>, collection: MikshatObservationCollection) throws
    -> MikshatObservationPackage {
    guard collection.generatedAt <= now().addingTimeInterval(300) else {
      throw MikshatObservationError.invalidCollection
    }
    let filtered = collection.features.filter {
      kinds.contains($0.kind) && ($0.geometry.region.map(region.intersects) ?? false)
    }
    let regional = MikshatObservationCollection(type: collection.type, schemaVersion: collection.schemaVersion,
      generatedAt: collection.generatedAt, source: collection.source, exclusions: collection.exclusions, features: filtered)
    let package = MikshatObservationPackage(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      region: region, kinds: kinds, downloadedAt: now(), collection: regional)
    let data = try MikshatObservationCoding.encoder().encode(package)
    let totalBytes = sizes.values.reduce(0, +) - (sizes[id] ?? 0) + data.count
    guard data.count <= Self.maximumPackageBytes, totalBytes <= Self.maximumTotalBytes,
          packages[id] != nil || packages.count < Self.maximumPackages else {
      throw MikshatObservationError.storageLimit
    }
    try Task.checkCancellation()
    try data.write(to: packageURL(id), options: .atomic)
    packages[id] = package
    sizes[id] = data.count
    return package
  }

  private func packageURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

  private func hasLocalCoverage(_ region: MikshatObservationRegion) -> Bool {
    packages.values.contains { $0.region.intersects(region) }
  }

  private struct IndexedObservation {
    let observation: MikshatObservation
    let source: MikshatObservationSource
    let updatedAt: Date
    let savedAt: Date?
  }

  private struct ObservationIdentity: Hashable {
    let source: String
    let feature: String
  }

  private func indexedObservations(in region: MikshatObservationRegion,
                                   kinds: Set<MikshatObservationKind>) -> [IndexedObservation] {
    var index: [ObservationIdentity: IndexedObservation] = [:]
    func append(_ collection: MikshatObservationCollection, savedAt: Date?) {
      for feature in collection.features where feature.isSearchEligible && kinds.contains(feature.kind) {
        guard feature.geometry.region.map(region.intersects) == true else { continue }
        let key = ObservationIdentity(source: collection.source.identifier, feature: feature.id)
        let candidate = IndexedObservation(observation: feature, source: collection.source,
          updatedAt: collection.generatedAt, savedAt: savedAt)
        if let old = index[key] {
          if old.observation.observedAt > feature.observedAt { continue }
          if old.observation.observedAt == feature.observedAt && old.updatedAt > collection.generatedAt { continue }
        }
        index[key] = candidate
      }
    }
    for package in packages.values.sorted(by: { $0.downloadedAt < $1.downloadedAt }) where package.region.intersects(region) {
      append(package.collection, savedAt: package.downloadedAt)
    }
    if let online, online.region.intersects(region) { append(online.collection, savedAt: nil) }
    return index.values.sorted {
      if $0.source.identifier != $1.source.identifier { return $0.source.identifier < $1.source.identifier }
      return $0.observation.id < $1.observation.id
    }
  }

  private static func normalize(_ text: String) -> String {
    text.replacingOccurrences(of: "ـ", with: "")
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ar"))
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
