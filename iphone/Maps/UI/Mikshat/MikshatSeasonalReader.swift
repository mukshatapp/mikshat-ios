import Foundation
import SQLite3

extension MikshatSeasonalSource {
  func online(force: Bool = false) async throws -> MikshatSpringProfile {
    if !force, let profile, Date().timeIntervalSince(profileCheckedAt) < 30 * 60 { return profile }
    let catalogue = try await refresh(force: force)
    do {
      let descriptor = try MikshatSpringObject.descriptor(catalogue)
      let zipped = try await object(descriptor, mime: ["application/gzip", "application/octet-stream", "application/x-gzip"])
      let next = try MikshatSpringProfile.decode(zipped, descriptor: descriptor, catalogue: catalogue)
      try Task.checkCancellation()
      profile = next; profileCheckedAt = Date()
      if let bytes = catalogueBytes {
        try bytes.write(to: Self.storageDirectory().appendingPathComponent("catalogue.json"), options: [.atomic])
      }
      return next
    } catch {
      try Task.checkCancellation()
      if let profile {
        profileCheckedAt = Date().addingTimeInterval(-25 * 60)
        return profile
      }
      throw error
    }
  }

  func object(_ object: MikshatSpringObject, mime: Set<String>) async throws -> Data {
    let root = try Self.cacheDirectory()
    let file = root.appendingPathComponent(object.sha256)
    if let data = try? Data(contentsOf: file) {
      try object.validate(data)
      return data
    }
    let data = try await MikshatFieldRequest.load(object.url, maximum: object.bytes, mimeTypes: mime)
    try object.validate(data); try Task.checkCancellation()
    try data.write(to: file, options: [.atomic])
    let fm = FileManager.default
    let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
    var total = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    for old in files.sorted(by: {
      ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <
        ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
    }) where total > 64 * 1_048_576 && old != file {
      let size = (try? old.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
      try fm.removeItem(at: old); total -= size
    }
    return data
  }

  func tile(z: Int, x: Int, y: Int, today: Int, useNetwork: Bool = true) async throws -> [Data] {
    guard (0...11).contains(z), x >= 0, y >= 0, x < 1 << z, y < 1 << z else { throw MikshatFieldError.invalidData }
    var bodies: [Data] = [], supplied: Set<String> = []
    let current: MikshatSpringProfile?
    if useNetwork { current = try? await online() } else { current = nil }
    var failures = 0
    if let current {
      for item in current.tiles["\(z)/\(x)/\(y)"] ?? [] where item.first <= today && today <= item.last {
        do {
          bodies.append(try await object(item.object, mime: ["image/png"])); supplied.insert(item.region)
        } catch { try Task.checkCancellation(); failures += 1 }
      }
    }
    for id in MikshatSeasonalPolicy.regionIDs.sorted() where !supplied.contains(id) {
      guard let db = try installedDatabase(id: id) else { continue }
      if let data = try db.tile(z: z, x: x, y: y, today: today) { bodies.append(data) }
    }
    if bodies.isEmpty, current == nil || failures > 0 { throw MikshatFieldError.unavailable }
    return bodies
  }

  struct SearchReport {
    let hits: [MikshatSpringHit]
    let failedChunks: Int
    let offlineRegions: Int
    let asOf: String?
  }

  func search(near origin: MikshatWeatherCoordinate, radius: Double, strength: Int, areaLimit: Int,
              today: Int = Int(floor(Date().timeIntervalSince1970 / 86_400)), useNetwork: Bool = true) async throws -> SearchReport {
    guard origin.isValid, (15...34).contains(origin.latitude), (33...57).contains(origin.longitude),
          radius > 0, radius <= 50_000 else { throw MikshatFieldError.invalidData }
    let dy = radius / 110_000, dx = dy / cos(origin.latitude * .pi / 180)
    let south = origin.latitude - dy, north = origin.latitude + dy, west = origin.longitude - dx, east = origin.longitude + dx
    var hits: [MikshatSpringHit] = [], seen: Set<String> = [], failed = 0, offline: Set<String> = []
    let current: MikshatSpringProfile?
    if useNetwork { current = try? await online() } else { current = nil }
    if let current {
      for chunk in current.chunks where Double(chunk.gy) / 2 - 90 <= north &&
        Double(chunk.gy + 1) / 2 - 90 >= south && Double(chunk.gx) / 2 - 180 <= east &&
        Double(chunk.gx + 1) / 2 - 180 >= west {
        try Task.checkCancellation()
        guard let metadata = current.regions[chunk.region] else { throw MikshatFieldError.invalidData }
        do {
          let zipped = try await object(chunk.object, mime: ["application/gzip", "application/octet-stream", "application/x-gzip"])
          let raw = try MikshatSpringCompression.inflate(zipped, maximum: 16 * 1_048_576, exact: chunk.object.rawBytes)
          guard let body = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                body["schema"] as? String == "mukshat-spring100-search-v1",
                body["generation"] as? String == current.generation, body["region"] as? String == chunk.region,
                body["cell"] as? [Int] == [chunk.gy, chunk.gx], body["columns"] as? [String] == Self.searchColumns,
                let rows = body["features"] as? [[Any]], rows.count == chunk.count else { throw MikshatFieldError.invalidData }
          for row in rows {
            try Task.checkCancellation()
            guard row.count == 21, let id = row[0] as? Int, id > 0,
                  let lat = row[1] as? Double, let lon = row[2] as? Double,
                  let s = row[3] as? Double, let w = row[4] as? Double,
                  let n = row[5] as? Double, let e = row[6] as? Double,
                  (15...34).contains(lat), (33...57).contains(lon), s <= lat, lat <= n, w <= lon, lon <= e,
                  let pixels = row[7] as? Int, pixels > 0, pixels <= 2_000_000,
                  let parts = row[20] as? [Any], parts.count <= 65_536 else { throw MikshatFieldError.invalidData }
            if s > north || n < south || w > east || e < west { continue }
            guard seen.count < 100_000, hits.count < 100_000 else { throw MikshatFieldError.tooLarge }
            let key = metadata.namespace + ":\(id)"
            if seen.contains(key) { continue }
            var members: [MikshatSpringMember] = []
            for (block, value) in parts.enumerated() {
              let data: Data
              if let text = value as? String, text.utf8.count <= 700_000, let decoded = Data(base64Encoded: text) {
                data = decoded
              } else if let d = value as? [String: Any], let path = d["path"] as? String,
                        path == "online/\(current.generation)/members/\(metadata.namespace)/\(id)/\(block).bin",
                        let size = d["bytes"] as? Int, let sha = d["sha256"] as? String {
                let entry = try MikshatSpringObject(path: path, bytes: size, sha256: sha, maximum: 524_288)
                data = try await object(entry, mime: ["application/octet-stream"])
              } else { throw MikshatFieldError.invalidData }
              let next = try MikshatSpringMember.decode(data, grid: metadata.grid)
              guard members.count + next.count <= 2_000_000,
                    members.last == nil || next.first == nil || members.last!.index < next.first!.index else {
                throw MikshatFieldError.invalidData
              }
              members += next
            }
            guard members.count == pixels else { throw MikshatFieldError.invalidData }
            hits += try MikshatSpringSearch.hits(members: members, metadata: metadata, id: id, origin: origin, radius: radius,
                                               strength: strength, areaLimit: areaLimit, today: today)
            seen.insert(key)
          }
        } catch { try Task.checkCancellation(); failed += 1 }
      }
    }
    // Installed generations remain available without the catalogue or network.
    for regionID in MikshatSeasonalPolicy.regionIDs.sorted() {
      try Task.checkCancellation()
      guard let db = try installedDatabase(id: regionID) else { continue }
      let metadata = try db.metadata()
      offline.insert(regionID)
      var ids: [Int] = []
      try db.query("SELECT id FROM features WHERE south<=? AND north>=? AND west<=? AND east>=?",
                   numbers: [north, south, east, west]) { statement in
        guard ids.count < 100_000 else { throw MikshatFieldError.tooLarge }
        ids.append(Int(sqlite3_column_int64(statement, 0)))
      }
      for id in ids {
        let key = metadata.namespace + ":\(id)"
        if seen.contains(key) { continue }
        let members = try db.members(id: id, grid: metadata.grid)
        hits += try MikshatSpringSearch.hits(members: members, metadata: metadata, id: id, origin: origin, radius: radius,
                                           strength: strength, areaLimit: areaLimit, today: today)
        seen.insert(key)
      }
    }
    guard current != nil || !offline.isEmpty else { throw MikshatFieldError.unavailable }
    return .init(hits: MikshatSpringSearch.select(hits), failedChunks: failed, offlineRegions: offline.count, asOf: current?.asOf)
  }

  func markers(today: Int) async -> [MikshatSpringProfile.Marker] {
    if let p = try? await online() {
      return p.markers.filter { today >= $0.asOf && today - $0.oldest <= 14 }
    }
    var results: [MikshatSpringProfile.Marker] = [], seen: Set<String> = []
    for id in MikshatSeasonalPolicy.regionIDs.sorted() {
      guard let db = try? installedDatabase(id: id), let metadata = try? db.metadata() else { continue }
      try? db.query("SELECT id,lat,lon,pixels,day,oldest FROM features WHERE pixels>60 AND oldest>=? AND day<=?",
                    numbers: [Double(today - 14), Double(today)]) { s in
        let key = metadata.namespace + ":\(sqlite3_column_int64(s, 0))"
        if seen.insert(key).inserted {
          results.append(.init(key: key, coordinate: .init(latitude: sqlite3_column_double(s, 1), longitude: sqlite3_column_double(s, 2)),
                               oldest: Int(sqlite3_column_int(s, 5)), day: Int(sqlite3_column_int(s, 4)),
                               asOf: metadata.day, pixels: Int(sqlite3_column_int(s, 3))))
        }
      }
    }
    return results
  }

  func hasSavedRegions() -> Bool {
    MikshatSeasonalPolicy.regionIDs.contains { (try? installedDatabase(id: $0)) != nil }
  }

  func updateSaved() async throws {
    let catalogue = try await refresh(force: true)
    for region in catalogue.regions {
      try Task.checkCancellation()
      guard (try? Self.receipt(region.id)) != nil, !installed(region) else { continue }
      try await install(region, asOf: catalogue.asOf)
    }
  }

  func savedState(_ region: MikshatSpringRegion, today: Int) -> String {
    guard let db = try? installedDatabase(id: region.id), let metadata = try? db.metadata(),
          let receipt = try? Self.receipt(region.id) else { return "mikshat_field_not_downloaded" }
    if today - metadata.sourceTo > 14 { return "mikshat_field_saved_stale" }
    return receipt["generation"] as? String == region.generation ? "mikshat_field_saved_current" : "mikshat_field_update_available"
  }

  static let searchColumns = ["id", "lat", "lon", "south", "west", "north", "east", "pixels", "ndvi", "level",
                             "day", "oldest", "newest", "edge", "left_px", "top_px", "right_px", "bottom_px", "anchor", "footprint", "parts"]

  private func installedDatabase(id: String) throws -> MikshatSpringDatabase? {
    guard let receipt = try? Self.receipt(id), receipt["policy"] as? String == MikshatSeasonalPolicy.policy,
          let generation = receipt["generation"] as? String,
          generation.range(of: #"^[0-9a-f]{24}$"#, options: .regularExpression) != nil else { return nil }
    let file = try Self.storageDirectory().appendingPathComponent("\(id)-\(generation).db")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try .init(file: file)
  }

  private static func receipt(_ id: String) throws -> [String: Any] {
    guard MikshatSeasonalPolicy.regionIDs.contains(id),
          let value = try JSONSerialization.jsonObject(with: Data(contentsOf: storageDirectory().appendingPathComponent(id + ".json"))) as? [String: Any] else {
      throw MikshatFieldError.invalidData
    }
    return value
  }

  private static func cacheDirectory() throws -> URL {
    let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MikshatSeasonalUrbanV3", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }
}
