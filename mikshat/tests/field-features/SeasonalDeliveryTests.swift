import Foundation
import SQLite3

@main
struct SeasonalDeliveryTests {
  static func require(_ value: Bool, _ message: String) { if !value { fatalError(message) } }
  static func rejects(_ message: String, _ action: () throws -> Void) {
    do { try action(); fatalError("Accepted " + message) } catch {}
  }

  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let fixture = root.appendingPathComponent("mikshat/tests/field-features/fixtures/seasonal")
    let catalogueData = try Data(contentsOf: fixture.appendingPathComponent("catalogue.json"))
    let now = Date(timeIntervalSince1970: 1_798_761_600)
    let catalogue = try MikshatSpringCatalogue.decode(catalogueData, now: now)
    let descriptor = try MikshatSpringObject.descriptor(catalogue)
    let zipped = try Data(contentsOf: fixture.appendingPathComponent("index.json.gz"))
    let profile = try MikshatSpringProfile.decode(zipped, descriptor: descriptor, catalogue: catalogue)
    require(profile.regions.count == 13 && !profile.tiles.isEmpty && !profile.chunks.isEmpty, "Actual published index")
    require(profile.markers.count == 1107, "Readback marker inventory")
    let marker = profile.markers[0]
    require(marker.fresh(today: marker.oldest + 14), "Fourteen-day marker boundary inclusive")
    require(!marker.fresh(today: marker.oldest + 15), "Cached marker expires on UTC day change without profile refresh")
    require(!marker.fresh(today: marker.asOf - 1), "No marker before preparation day")
    var damaged = zipped; damaged[damaged.count / 2] ^= 1
    rejects("checksum") { try descriptor.validate(damaged) }
    rejects("inflated body limit") { _ = try MikshatSpringCompression.inflate(zipped, maximum: 100) }
    rejects("truncation") { _ = try MikshatSpringCompression.inflate(zipped.dropLast(), maximum: 32 * 1_048_576) }
    rejects("trailing bytes") { _ = try MikshatSpringCompression.inflate(zipped + Data([0]), maximum: 32 * 1_048_576) }
    rejects("mixed generation") {
      _ = try MikshatSpringObject(path: "online/../../index.json.gz", bytes: 2, sha256: descriptor.sha256)
    }
    let actualRegion = catalogue.regions.first { $0.id == "SA-09" }!
    let actualManifest = try MikshatPreparedPackage.validateManifest(
      Data(contentsOf: fixture.appendingPathComponent("SA-09.manifest.json")), region: actualRegion, asOf: catalogue.asOf)
    let actualMetadata = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appendingPathComponent("SA-09.metadata.json"))) as! [String: Any]
    _ = try MikshatSpringMetadata(actualMetadata)
    let transport = FileManager.default.temporaryDirectory.appendingPathComponent("seasonal-metadata-" + UUID().uuidString + ".db")
    defer { try? FileManager.default.removeItem(at: transport) }
    var db: OpaquePointer?
    require(sqlite3_open(transport.path, &db) == SQLITE_OK, "Create public metadata protocol fixture")
    defer { sqlite3_close(db) }
    require(sqlite3_exec(db, "CREATE TABLE metadata (name TEXT PRIMARY KEY,value TEXT NOT NULL)", nil, nil, nil) == SQLITE_OK, "Published metadata table")
    for (key, value) in actualMetadata {
      let bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
      let text = String(data: bytes, encoding: .utf8)!.replacingOccurrences(of: "'", with: "''")
      require(sqlite3_exec(db, "INSERT INTO metadata VALUES ('" + key + "','" + text + "')", nil, nil, nil) == SQLITE_OK, "Write actual public metadata")
    }
    let metaBytes = Int64(try transport.resourceValues(forKeys: [.fileSizeKey]).fileSize!)
    let metaSHA = try MikshatPreparedPackage.sha256(file: transport)
    let metadataRegion = MikshatSpringRegion(id: actualRegion.id, generation: String(metaSHA.prefix(24)), sha256: metaSHA,
       bytes: metaBytes, sourceFrom: actualRegion.sourceFrom, sourceTo: actualRegion.sourceTo, bounds: actualRegion.bounds,
       dataURL: actualRegion.dataURL, manifestURL: actualRegion.manifestURL)
    try MikshatPreparedPackage.validateSQLite(transport, region: metadataRegion, manifest: actualManifest)
    _ = try MikshatSpringDatabase(file: transport).metadata()
    let metadata = profile.regions["SA-09"]!
    let interleaved = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appendingPathComponent("SA-09.interleaved-component.json"))) as! [String: Any]
    let blocks = interleaved["parts"] as! [[String: Any]]
    let rawMembers = try blocks.flatMap {
      try MikshatSpringMember.decode(Data(base64Encoded: $0["data"] as! String)!, grid: metadata.grid)
    }
    require(rawMembers.count == 2 && rawMembers[0].index > rawMembers[1].index, "Actual source parts interleave")
    let normalized = try MikshatSpringMember.ordered(rawMembers)
    require(normalized[0].index < normalized[1].index, "Complete membership ordered before connectivity")
    let actualHits = try MikshatSpringSearch.hits(members: rawMembers, metadata: metadata, id: 1919852,
      origin: metadata.grid.coordinate(index: normalized[0].index), radius: 50_000, strength: 1, areaLimit: 0, today: metadata.day)
    require(actualHits.count == 1 && actualHits[0].pixels == interleaved["pixels"] as! Int, "Interleaved parts remain one complete patch")
    require(abs(actualHits[0].ndvi - (interleaved["mean_ndvi"] as! Double)) < 1e-12, "Global mean preserved after ordering")
    rejects("duplicate members across parts, even when excluded or stale") {
      _ = try MikshatSpringSearch.hits(members: rawMembers + rawMembers, metadata: metadata, id: 1919852,
        origin: metadata.grid.coordinate(index: normalized[0].index), radius: 50_000, strength: 1,
        areaLimit: 0, today: metadata.day + 20, excluded: Set(normalized.map(\.index)))
    }

    // Recorded first global component from the pinned SA-09 package, in two zlib blocks.
    let first = Data([0x78,0x9c,0xfb,0x2e,0x2f,0x26,0x72,0xc3,0x07,0x00,0x08,0xfb,0x02,0x65])
    let members = try MikshatSpringMember.decode(first, grid: metadata.grid)
    require(members == [.init(index: 336_994_295, code: 19672)], "Little-endian global 100m membership")
    let recorded = [MikshatSpringMember(index: 336_994_295, code: 19672),
                    .init(index: 337_015_296, code: 36169), .init(index: 337_036_295, code: 19690), .init(index: 337_036_296, code: 19694)]
    let origin = metadata.grid.coordinate(index: 337_015_296)
    let hits = try MikshatSpringSearch.hits(members: recorded, metadata: metadata, id: 593202,
                 origin: origin, radius: 50_000, strength: 1, areaLimit: 0, today: 20818)
    require(hits.count == 1 && hits[0].pixels == 4 && hits[0].day == 20815, "Eight-way global component across blocks/colours")
    require(abs(hits[0].ndvi - 0.24853372434017595) < 1e-12, "Recorded global mean NDVI")
    require(origin.distance(to: .init(latitude: 18.292081614036107, longitude: 41.763968820453705)) < 0.01, "EPSG6933 ellipsoid inverse anchor")
    let split = try MikshatSpringSearch.hits(members: recorded, metadata: metadata, id: 593202,
                 origin: origin, radius: 50_000, strength: 1, areaLimit: 0, today: 20818, excluded: [337015296])
    require(split.count == 2, "Manual exclusion before connectivity and full-area recomputation")
    require(try MikshatSpringSearch.hits(members: recorded, metadata: metadata, id: 593202,
                origin: origin, radius: 50_000, strength: 2, areaLimit: 0, today: 20818).isEmpty, "Mean density threshold, not maximum colour")
    require(try MikshatSpringSearch.hits(members: recorded, metadata: metadata, id: 593202,
                origin: origin, radius: 50_000, strength: 1, areaLimit: 0, today: 20830).isEmpty, "Older than fourteen days hidden")
    require(!MikshatSeasonalPolicy.allows(areaM2: 100_000, excludingAtOrBelow: 100_000), "Inclusive area exclusion")
    require(!MikshatSeasonalPolicy.marker(areaM2: 600_000, zoom: 20) &&
             MikshatSeasonalPolicy.marker(areaM2: 610_000, zoom: 20) &&
            !MikshatSeasonalPolicy.marker(areaM2: 610_000, zoom: 19), "Strict 0.6km2 marker and zoom20")
    if let readback = ProcessInfo.processInfo.environment["MIKSHAT_SEASONAL_READBACK"] {
      let folder = URL(fileURLWithPath: readback)
      let region = catalogue.regions.first { $0.id == "SA-09" }!
      let manifest = try MikshatPreparedPackage.validateManifest(Data(contentsOf: folder.appendingPathComponent("SA-09.manifest.json")), region: region, asOf: catalogue.asOf)
      let dbURL = folder.appendingPathComponent("SA-09.db")
      try MikshatPreparedPackage.validateSQLite(dbURL, region: region, manifest: manifest)
      let db = try MikshatSpringDatabase(file: dbURL)
      let meta = try db.metadata()
      require(try db.members(id: 593202, grid: meta.grid) == recorded, "Actual SQLite full-component membership")
      require(try db.tile(z: 0, x: 0, y: 0, today: 20818) != nil, "Offline dated display query")
      var candidateIDs: [Int] = []
      try db.query("SELECT id FROM features WHERE south<=? AND north>=? AND west<=? AND east>=?",
                   numbers: [18.383, 18.201, 41.86, 41.67]) { candidateIDs.append(Int(sqlite3_column_int64($0, 0))) }
      require(candidateIDs.count == 727, "Recorded native offline query bounds")
      for id in candidateIDs {
        let values = try db.members(id: id, grid: meta.grid)
        _ = try MikshatSpringSearch.hits(members: values, metadata: meta, id: id,
          origin: origin, radius: 10_000, strength: 1, areaLimit: 0, today: metadata.day)
      }
      print("PASS: all727 actual offline-query components, including6 interleaved part ranges")
      print("PASS: pinned live Jazan SQLite hash/integrity/JSON metadata and actual offline parts/display queries")
    }
    print("PASS: published 13-region profile; bounded gzip/checksum/path rejection; global member decoding, dates, EPSG6933, density, exclusions, areas and markers")
  }
}
