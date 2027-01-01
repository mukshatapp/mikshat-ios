import Foundation
import SQLite3
#if os(Linux)
import CFieldZlib
#else
import zlib
#endif

// The phone reads prepared products. No spectral classification or provider credentials.
enum MikshatSpringCompression {
  static func inflate(_ data: Data, maximum: Int, exact: Int? = nil) throws -> Data {
    guard !data.isEmpty, data.count <= 8 * 1_048_576, maximum > 0, maximum <= 32 * 1_048_576 else {
      throw MikshatFieldError.tooLarge
    }
    var stream = z_stream()
    guard inflateInit2_(&stream, 47, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
      throw MikshatFieldError.invalidData
    }
    defer { inflateEnd(&stream) }
    var output = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
    try data.withUnsafeBytes { input in
      stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
      stream.avail_in = UInt32(data.count)
      var status = Int32(Z_OK)
      repeat {
        try Task.checkCancellation()
        let produced = buffer.withUnsafeMutableBufferPointer { storage -> Int in
          stream.next_out = storage.baseAddress; stream.avail_out = UInt32(storage.count)
          #if os(Linux)
          status = CFieldZlib.inflate(&stream, Z_NO_FLUSH)
          #else
          status = zlib.inflate(&stream, Z_NO_FLUSH)
          #endif
          return storage.count - Int(stream.avail_out)
        }
        guard output.count <= maximum - produced else { throw MikshatFieldError.tooLarge }
        output.append(contentsOf: buffer.prefix(produced))
        guard status == Z_OK || status == Z_STREAM_END,
              status == Z_STREAM_END || produced > 0 else { throw MikshatFieldError.invalidData }
      } while status != Z_STREAM_END
      guard stream.avail_in == 0, exact == nil || output.count == exact else { throw MikshatFieldError.invalidData }
    }
    return output
  }
}

struct MikshatSpringObject {
  let path: String
  let bytes: Int
  let sha256: String
  let rawBytes: Int

  init(path: String, bytes: Int, sha256: String, rawBytes: Int = 0, maximum: Int = 8 * 1_048_576) throws {
    guard bytes > 0, bytes <= maximum, rawBytes >= 0, rawBytes <= 32 * 1_048_576,
          sha256.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
      throw MikshatFieldError.invalidData
    }
    _ = try MikshatSeasonalPolicy.allowedURL(MikshatSeasonalPolicy.origin + "/" + path)
    self.path = path; self.bytes = bytes; self.sha256 = sha256; self.rawBytes = rawBytes
  }

  var url: URL { URL(string: MikshatSeasonalPolicy.origin + "/" + path)! }

  func validate(_ data: Data) throws {
    guard data.count == bytes, try MikshatPreparedPackage.sha256(data: data) == sha256 else {
      throw MikshatFieldError.checksum
    }
  }

  static func descriptor(_ catalogue: MikshatSpringCatalogue) throws -> Self {
    let d = catalogue.online
    guard d["schema"] as? String == "mukshat-spring100-online-descriptor-v1",
          let generation = d["generation"] as? String,
          generation.range(of: #"^[0-9a-f]{24}$"#, options: .regularExpression) != nil,
          d["policy"] as? String == MikshatSeasonalPolicy.policy, d["as_of"] as? String == catalogue.asOf,
          let bytes = d["bytes"] as? Int, let raw = d["raw_bytes"] as? Int, raw > 0,
          let sha = d["sha256"] as? String else { throw MikshatFieldError.invalidData }
    let path = "online/\(generation)/index.json.gz"
    guard d["path"] as? String == path, d["url"] as? String == MikshatSeasonalPolicy.origin + "/" + path else {
      throw MikshatFieldError.untrustedSource
    }
    return try .init(path: path, bytes: bytes, sha256: sha, rawBytes: raw)
  }
}

struct MikshatSpringGrid: Equatable {
  let width: Int
  let height: Int
  let bounds: [Double]
  static let eccentricitySquared = 0.0066943799901413165
  static let a = 6_378_137.0
  static let k = cos(Double.pi / 6) / sqrt(1 - eccentricitySquared * 0.25)

  init(_ m: [String: Any]) throws {
    guard let w = m["width"] as? Int, let h = m["height"] as? Int, (1...30_000).contains(w), (1...30_000).contains(h),
          let b = m["bounds"] as? [Double], b.count == 4, b.allSatisfy(\.isFinite),
          b[0] >= 0, b[1] >= 0,
          abs(b[2] - b[0] - Double(w) * 100) < 0.001,
          abs(b[3] - b[1] - Double(h) * 100) < 0.001 else { throw MikshatFieldError.invalidData }
    width = w; height = h; bounds = b
  }

  static func equalArea(latitude: Double, longitude: Double) -> (x: Double, y: Double) {
    let s = sin(latitude * .pi / 180), e = sqrt(eccentricitySquared)
    let q = (1 - eccentricitySquared) * (s / (1 - eccentricitySquared * s * s) - log((1 - e * s) / (1 + e * s)) / (2 * e))
    return (a * k * longitude * .pi / 180, a * q / (2 * k))
  }

  func coordinate(column: Double, row: Double) -> MikshatWeatherCoordinate {
    let y = bounds[3] - row * 100, wanted = 2 * Self.k * y / Self.a, e = sqrt(Self.eccentricitySquared)
    var phi = asin(max(-1, min(1, wanted / 2)))
    for _ in 0..<6 {
      let s = sin(phi), den = 1 - Self.eccentricitySquared * s * s
      let q = (1 - Self.eccentricitySquared) * (s / den - log((1 - e * s) / (1 + e * s)) / (2 * e))
      phi -= (q - wanted) / (2 * (1 - Self.eccentricitySquared) * cos(phi) / (den * den))
    }
    return .init(latitude: phi * 180 / .pi, longitude: (bounds[0] + column * 100) / (Self.a * Self.k) * 180 / .pi)
  }

  func coordinate(index: Int) -> MikshatWeatherCoordinate {
    coordinate(column: Double(index % width) + 0.5, row: Double(index / width) + 0.5)
  }
}

struct MikshatSpringMetadata {
  let id: String
  let namespace: String
  let grid: MikshatSpringGrid
  let day: Int
  let sourceFrom: Int
  let sourceTo: Int
  let raw: [String: Any]

  init(_ m: [String: Any]) throws {
    try MikshatSeasonalPolicy.validate(m)
    guard let id = m["id"] as? String, MikshatSeasonalPolicy.regionIDs.contains(id),
          let ns = m["feature_namespace"] as? String, ns.range(of: #"^[0-9a-f]{24}$"#, options: .regularExpression) != nil,
          m["connected_components_global"] as? Bool == true, m["component_connectivity"] as? Int == 8,
          m["display_palette"] as? String == "SPRING_GREEN_LEVELS_V1",
          m["detection_min_ndvi"] as? Double == 0.2,
          m["calibration_id"] as? String == "CDSE_S2L2A_NDVI_REFLECTANCE_V1",
          m["native_red_nir_resolution_m"] as? Int == 10, m["source_resolution_m"] as? Int == 100,
          m["resampling"] as? String == "NEAREST", m["area_cutoff_m2"] as? Int == 0,
          m["reflectance_scale"] as? Double == 0.0001, m["reflectance_offset"] as? Double == 0,
          let grid = m["feature_grid"] as? [String: Any],
          let asOf = m["as_of"] as? String, let first = m["source_from"] as? String, let last = m["source_to"] as? String else {
      throw MikshatFieldError.invalidData
    }
    _ = try MikshatSpringGrid(m)
    self.grid = try .init(grid); self.id = id; namespace = ns; raw = m
    day = try MikshatSeasonalPolicy.day(asOf)
    sourceFrom = try MikshatSeasonalPolicy.day(first); sourceTo = try MikshatSeasonalPolicy.day(last)
    guard m["as_of_day"] as? Int == day, sourceFrom >= day - 14, sourceFrom <= sourceTo, sourceTo <= day else {
      throw MikshatFieldError.invalidData
    }
  }
}

struct MikshatSpringProfile {
  struct Tile {
    let region: String
    let z: Int
    let x: Int
    let y: Int
    let first: Int
    let last: Int
    let object: MikshatSpringObject
  }
  struct Chunk {
    let region: String
    let gy: Int
    let gx: Int
    let count: Int
    let object: MikshatSpringObject
  }
  struct Marker {
    let key: String
    let coordinate: MikshatWeatherCoordinate
    let oldest: Int
    let day: Int
    let asOf: Int
    let pixels: Int
    func fresh(today: Int) -> Bool { today >= asOf && today - oldest <= 14 }
  }
  let generation: String
  let asOf: String
  let day: Int
  let regions: [String: MikshatSpringMetadata]
  let tiles: [String: [Tile]]
  let chunks: [Chunk]
  let markers: [Marker]

  static func decode(_ data: Data, descriptor: MikshatSpringObject, catalogue: MikshatSpringCatalogue) throws -> Self {
    try descriptor.validate(data)
    let raw = try MikshatSpringCompression.inflate(data, maximum: 32 * 1_048_576, exact: descriptor.rawBytes)
    guard let m = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
          m["schema"] as? String == "mukshat-spring100-online-v1",
          m["policy"] as? String == MikshatSeasonalPolicy.policy, m["min_zoom"] as? Int == 0,
          m["max_zoom"] as? Int == 11, m["search_cell_degrees"] as? Double == 0.5,
          m["marker_min_zoom"] as? Int == 20, m["marker_area_strictly_greater_m2"] as? Int == 600_000,
          let gen = m["generation"] as? String, descriptor.path == "online/\(gen)/index.json.gz",
          m["as_of"] as? String == catalogue.asOf, let sourceRegions = m["regions"] as? [[String: Any]],
          sourceRegions.count == 13, let rows = m["tiles"] as? [[Any]], rows.count <= 100_000,
          let searches = m["search"] as? [[Any]], searches.count <= 5000,
          let points = m["markers"] as? [[Any]], points.count <= 100_000 else { throw MikshatFieldError.invalidData }
    let day = try MikshatSeasonalPolicy.day(catalogue.asOf)
    var regions: [String: MikshatSpringMetadata] = [:]
    for m in sourceRegions {
      let region = try MikshatSpringMetadata(m)
      guard region.day == day, regions.updateValue(region, forKey: region.id) == nil,
            let expected = catalogue.regions.first(where: { $0.id == region.id }),
            m["generation"] as? String == expected.generation,
            m["bounds"] as? [Double] == expected.bounds,
            m["source_from"] as? String == expected.sourceFrom, m["source_to"] as? String == expected.sourceTo else {
        throw MikshatFieldError.invalidData
      }
    }
    guard Set(regions.keys) == MikshatSeasonalPolicy.regionIDs else { throw MikshatFieldError.invalidData }
    var tiles: [String: [Tile]] = [:], ends: [String: Int] = [:]
    for r in rows {
      guard r.count == 8, let region = r[0] as? String, regions[region] != nil,
            let z = r[1] as? Int, (0...11).contains(z), let x = r[2] as? Int, let y = r[3] as? Int,
            x >= 0, y >= 0, x < 1 << z, y < 1 << z,
            let first = r[4] as? Int, let last = r[5] as? Int, first >= day, last >= first, last <= day + 14,
            let size = r[6] as? Int, let sha = r[7] as? String else { throw MikshatFieldError.invalidData }
      let key = "\(z)/\(x)/\(y)", unique = region + "/" + key
      if let end = ends[unique], end >= first { throw MikshatFieldError.invalidData }
      ends[unique] = last
      let object = try MikshatSpringObject(path: "online/\(gen)/tiles/\(unique)/\(first)-\(last).png",
                                         bytes: size, sha256: sha, maximum: 1_048_576)
      tiles[key, default: []].append(.init(region: region, z: z, x: x, y: y, first: first, last: last, object: object))
    }
    var chunks: [Chunk] = [], seen: Set<String> = []
    for r in searches {
      guard r.count == 7, let id = r[0] as? String, regions[id] != nil,
            let gy = r[1] as? Int, (0..<360).contains(gy), let gx = r[2] as? Int, (0..<720).contains(gx),
            let bytes = r[3] as? Int, let sha = r[4] as? String, let count = r[5] as? Int,
            (1...100_000).contains(count), let raw = r[6] as? Int, (1...16 * 1_048_576).contains(raw),
            seen.insert("\(id)/\(gy)/\(gx)").inserted else { throw MikshatFieldError.invalidData }
      let object = try MikshatSpringObject(path: "online/\(gen)/search/\(id)/\(gy)/\(gx).json.gz",
                                         bytes: bytes, sha256: sha, rawBytes: raw, maximum: 4 * 1_048_576)
      chunks.append(.init(region: id, gy: gy, gx: gx, count: count, object: object))
    }
    var markers: [Marker] = []; seen.removeAll()
    for p in points {
      guard p.count == 12, let id = p[0] as? String, let region = regions[id], let feature = p[1] as? Int, feature > 0,
            let lat = p[2] as? Double, let lon = p[3] as? Double,
            (15...34).contains(lat), (33...57).contains(lon),
            let pixels = p[4] as? Int, pixels <= region.grid.width * region.grid.height,
            MikshatSeasonalPolicy.marker(areaM2: pixels * 10_000, zoom: 20),
            let captured = p[5] as? Int, let oldest = p[6] as? Int, let newest = p[7] as? Int,
            oldest >= day - 14, oldest <= captured, captured <= newest, newest <= day,
            let south = p[8] as? Double, let west = p[9] as? Double, let north = p[10] as? Double, let east = p[11] as? Double,
            south <= lat, lat <= north, west <= lon, lon <= east else { throw MikshatFieldError.invalidData }
      let key = region.namespace + ":\(feature)"
      guard seen.insert(key).inserted else { throw MikshatFieldError.invalidData }
      markers.append(.init(key: key, coordinate: .init(latitude: lat, longitude: lon),
                           oldest: oldest, day: captured, asOf: day, pixels: pixels))
    }
    return .init(generation: gen, asOf: catalogue.asOf, day: day, regions: regions, tiles: tiles, chunks: chunks, markers: markers)
  }
}

struct MikshatSpringMember: Equatable {
  let index: Int
  let code: Int
  var q: Int { code & 1023 }
  var age: Int { (code >> 10) & 15 }
  var level: Int { code >> 14 }

  // Individual blocks are sorted, but separate prepared parts can interleave.
  // Match PreparedComponents: sort the complete membership, then reject duplicates.
  static func ordered(_ values: [Self]) throws -> [Self] {
    guard values.count <= 2_000_000 else { throw MikshatFieldError.tooLarge }
    if zip(values, values.dropFirst()).allSatisfy({ $0.index < $1.index }) { return values }
    let result = values.sorted { $0.index < $1.index }
    guard zip(result, result.dropFirst()).allSatisfy({ $0.index < $1.index }) else {
      throw MikshatFieldError.invalidData
    }
    return result
  }

  static func decode(_ data: Data, grid: MikshatSpringGrid) throws -> [Self] {
    guard data.count <= 524_288 else { throw MikshatFieldError.tooLarge }
    let raw = try MikshatSpringCompression.inflate(data, maximum: 6 * 65_536)
    guard raw.count % 6 == 0 else { throw MikshatFieldError.invalidData }
    let bytes = [UInt8](raw)
    var result: [Self] = [], previous = -1
    for i in stride(from: 0, to: bytes.count, by: 6) {
      let index = Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
      let code = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8
      guard index > previous, index < grid.width * grid.height, (1...3).contains(code >> 14) else {
        throw MikshatFieldError.invalidData
      }
      result.append(.init(index: index, code: code)); previous = index
    }
    return result
  }
}

struct MikshatSpringHit {
  let key: String
  let coordinate: MikshatWeatherCoordinate
  let pixels: Int
  let ndvi: Double
  let day: Int
  let oldest: Int
  let distance: Double
  var areaM2: Int { pixels * 10_000 }
}

// Reconnect after removing stale cells or user exclusions. Components never split by colour/region.
enum MikshatSpringSearch {
  static func hits(members: [MikshatSpringMember], metadata: MikshatSpringMetadata, id: Int,
                   origin: MikshatWeatherCoordinate, radius: Double, strength: Int, areaLimit: Int,
                   today: Int, excluded: Set<Int> = []) throws -> [MikshatSpringHit] {
    guard members.count <= 2_000_000, (1...3).contains(strength), MikshatSeasonalPolicy.areaLimits.contains(areaLimit),
          (0...50_000).contains(radius) else { throw MikshatFieldError.invalidData }
    var pending: [Int: MikshatSpringMember] = [:]
    for m in try MikshatSpringMember.ordered(members) {
      guard pending[m.index] == nil, (0..<metadata.grid.width * metadata.grid.height).contains(m.index),
            (1...3).contains(m.level) else { throw MikshatFieldError.invalidData }
      let captured = metadata.day - m.age
      if captured >= metadata.sourceFrom, captured <= metadata.sourceTo, captured <= today,
         today - captured <= 14, !excluded.contains(m.index) { pending[m.index] = m }
    }
    var results: [MikshatSpringHit] = []
    let width = metadata.grid.width
    while let first = pending.first {
      var queue = [first.value], offset = 0
      pending.removeValue(forKey: first.key)
      var sum = 0, anchor = first.value, oldest = metadata.day, nearest = Double.infinity, minimumIndex = first.key
      while offset < queue.count {
        if offset % 4096 == 0 { try Task.checkCancellation() }
        let m = queue[offset]; offset += 1; sum += m.q
        minimumIndex = min(minimumIndex, m.index); oldest = min(oldest, metadata.day - m.age)
        if m.q > anchor.q || (m.q == anchor.q && m.index < anchor.index) { anchor = m }
        let coordinate = metadata.grid.coordinate(index: m.index)
        nearest = min(nearest, origin.distance(to: coordinate))
        let x = m.index % width, y = m.index / width
        for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
          let nx = x + dx, ny = y + dy
          guard nx >= 0, nx < width, ny >= 0, ny < metadata.grid.height else { continue }
          if let neighbour = pending.removeValue(forKey: ny * width + nx) { queue.append(neighbour) }
        } }
      }
      let ndvi = Double(sum) / Double(queue.count) / 1023
      guard nearest <= radius, ndvi >= [0.20, 0.32, 0.50][strength - 1],
            MikshatSeasonalPolicy.allows(areaM2: queue.count * 10_000, excludingAtOrBelow: areaLimit) else { continue }
      results.append(.init(key: metadata.namespace + ":\(id):\(minimumIndex)", coordinate: metadata.grid.coordinate(index: anchor.index),
                           pixels: queue.count, ndvi: ndvi, day: metadata.day - anchor.age, oldest: oldest, distance: nearest))
    }
    return results
  }

  static func select(_ hits: [MikshatSpringHit]) -> [MikshatSpringHit] {
    let side = sqrt(2_000_000.0)
    var cells: [String: MikshatSpringHit] = [:]
    for hit in hits {
      let p = MikshatSpringGrid.equalArea(latitude: hit.coordinate.latitude, longitude: hit.coordinate.longitude)
      let key = "\(Int(floor(p.x / side))):\(Int(floor(p.y / side)))"
      if let old = cells[key] {
        if hit.ndvi < old.ndvi || (hit.ndvi == old.ndvi && (hit.pixels < old.pixels ||
          (hit.pixels == old.pixels && (hit.distance > old.distance || (hit.distance == old.distance && hit.key >= old.key))))) { continue }
      }
      cells[key] = hit
    }
    return cells.values.sorted { $0.distance == $1.distance ? $0.key < $1.key : $0.distance < $1.distance }.prefix(100).map { $0 }
  }
}

// One connection per actor operation. Immutable generation files never change under a reader.
final class MikshatSpringDatabase {
  private var database: OpaquePointer?
  init(file: URL) throws {
    guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
      if let database { sqlite3_close(database) }; database = nil; throw MikshatFieldError.invalidData
    }
    sqlite3_progress_handler(database, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
  }
  deinit { if let database { sqlite3_close(database) } }

  func query(_ sql: String, numbers: [Double] = [], row: (OpaquePointer) throws -> Void) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw MikshatFieldError.invalidData
    }
    defer { sqlite3_finalize(statement) }
    for (i, n) in numbers.enumerated() {
      guard sqlite3_bind_double(statement, Int32(i + 1), n) == SQLITE_OK else { throw MikshatFieldError.invalidData }
    }
    var status = sqlite3_step(statement)
    while status == SQLITE_ROW { try row(statement); status = sqlite3_step(statement) }
    guard status == SQLITE_DONE else { throw MikshatFieldError.invalidData }
  }

  static func blob(_ s: OpaquePointer, _ column: Int32, maximum: Int) throws -> Data {
    let count = Int(sqlite3_column_bytes(s, column))
    guard count > 0, count <= maximum, let p = sqlite3_column_blob(s, column) else { throw MikshatFieldError.invalidData }
    return Data(bytes: p, count: count)
  }

  func metadata() throws -> MikshatSpringMetadata {
    var values: [String: Any] = [:]
    try query("SELECT name,value FROM metadata") { s in
      guard values.count < 256, let k = sqlite3_column_text(s, 0), let v = sqlite3_column_text(s, 1),
            sqlite3_column_bytes(s, 1) <= 65_536 else { throw MikshatFieldError.invalidData }
      values[String(cString: k)] = try JSONSerialization.jsonObject(with: Data(String(cString: v).utf8), options: [.fragmentsAllowed])
    }
    return try .init(values)
  }

  func tile(z: Int, x: Int, y: Int, today: Int) throws -> Data? {
    var result: Data?
    try query("SELECT data FROM display WHERE z=? AND x=? AND y=? AND valid_from<=? AND valid_to>=? LIMIT 1",
              numbers: [Double(z), Double(x), Double(y), Double(today), Double(today)]) { s in
      result = try Self.blob(s, 0, maximum: 1_048_576)
    }
    return result
  }

  func members(id: Int, grid: MikshatSpringGrid) throws -> [MikshatSpringMember] {
    var values: [MikshatSpringMember] = [], block = 0
    try query("SELECT block,data FROM parts WHERE feature=? ORDER BY block", numbers: [Double(id)]) { s in
      guard sqlite3_column_int(s, 0) == block else { throw MikshatFieldError.invalidData }
      let members = try MikshatSpringMember.decode(Self.blob(s, 1, maximum: 524_288), grid: grid)
      guard values.count + members.count <= 2_000_000 else {
        throw MikshatFieldError.invalidData
      }
      values += members; block += 1
    }
    return try MikshatSpringMember.ordered(values)
  }
}
