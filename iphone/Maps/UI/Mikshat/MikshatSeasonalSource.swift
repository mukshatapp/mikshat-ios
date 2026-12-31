import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif os(Linux)
import CFieldCrypto
#endif
import SQLite3

// Diagnostic stages contain no credentials, URLs, coordinates or downloaded values.
struct MikshatSpringInstallFailure: Error, CustomStringConvertible {
  let stage: String
  let cause: Error
  var description: String {
    let detail: String
    if let nested = cause as? MikshatSpringInstallFailure { detail = nested.description }
    else if let field = cause as? MikshatFieldError { detail = String(describing: field) }
    else { detail = String(describing: type(of: cause)) + "(code=" + String((cause as NSError).code) + ")" }
    return "Seasonal install stage=" + stage + " cause=" + detail
  }
}

struct MikshatSpringRegion {
  let id: String
  let generation: String
  let sha256: String
  let bytes: Int64
  let sourceFrom: String
  let sourceTo: String
  let bounds: [Double]
  let dataURL: URL
  let manifestURL: URL
}

struct MikshatSpringCatalogue {
  let asOf: String
  let regions: [MikshatSpringRegion]
  let online: [String: Any]

  static func decode(_ data: Data, now: Date = Date()) throws -> Self {
    guard data.count <= 65_536,
          let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          root["schema"] as? String == "mukshat-s2-100m-regions-v1",
          root["national_scope_prepared"] as? Bool == true,
          root["processing_policy"] as? String == MikshatSeasonalPolicy.policy,
          let asOf = root["as_of"] as? String,
          let rows = root["regions"] as? [[String: Any]], rows.count == 13,
          let online = root["online"] as? [String: Any] else { throw MikshatFieldError.invalidData }
    let asOfDay = try MikshatSeasonalPolicy.day(asOf)
    guard asOfDay <= Int(floor(now.timeIntervalSince1970 / 86_400)) + 1 else { throw MikshatFieldError.invalidData }
    var seen: Set<String> = [], regions: [MikshatSpringRegion] = []
    for row in rows {
      guard let id = row["id"] as? String, MikshatSeasonalPolicy.regionIDs.contains(id), seen.insert(id).inserted,
            let sha = row["sha256"] as? String, sha.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
            let gen = row["generation"] as? String, gen.count == 24, sha.hasPrefix(gen),
            let size = row["bytes"] as? Int64, size >= 4096, size <= 1_073_741_824,
            let from = row["source_from"] as? String, let to = row["source_to"] as? String,
            let bounds = row["bounds"] as? [Double], bounds.count == 4, bounds.allSatisfy(\.isFinite),
            bounds[0] < bounds[2], bounds[1] < bounds[3],
            let dataAddress = row["data_url"] as? String, let manifestAddress = row["manifest_url"] as? String else {
        throw MikshatFieldError.invalidData
      }
      let first = try MikshatSeasonalPolicy.day(from), last = try MikshatSeasonalPolicy.day(to)
      let prefix = MikshatSeasonalPolicy.origin + "/regions/\(id)/\(gen)"
      guard first >= asOfDay - 14, first <= last, last <= asOfDay,
            dataAddress == prefix + "/spring.db", manifestAddress == prefix + "/manifest.json" else {
        throw MikshatFieldError.invalidData
      }
      regions.append(.init(id: id, generation: gen, sha256: sha, bytes: size, sourceFrom: from, sourceTo: to,
                           bounds: bounds, dataURL: try MikshatSeasonalPolicy.allowedURL(dataAddress),
                           manifestURL: try MikshatSeasonalPolicy.allowedURL(manifestAddress)))
    }
    return .init(asOf: asOf, regions: regions, online: online)
  }
}

enum MikshatPreparedPackage {
  static func sha256(file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
    #if canImport(CryptoKit)
    var digest = SHA256()
    #else
    guard let digest = EVP_MD_CTX_new() else { throw MikshatFieldError.invalidData }
    defer { EVP_MD_CTX_free(digest) }
    guard EVP_DigestInit_ex(digest, EVP_sha256(), nil) == 1 else { throw MikshatFieldError.invalidData }
    #endif
    while let data = try handle.read(upToCount: 65_536), !data.isEmpty {
      try Task.checkCancellation()
      #if canImport(CryptoKit)
      digest.update(data: data)
      #else
      let updated = data.withUnsafeBytes { EVP_DigestUpdate(digest, $0.baseAddress, $0.count) }
      guard updated == 1 else { throw MikshatFieldError.invalidData }
      #endif
    }
    #if canImport(CryptoKit)
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
    #else
    var bytes = [UInt8](repeating: 0, count: 32)
    var count: UInt32 = 0
    let status = bytes.withUnsafeMutableBufferPointer { EVP_DigestFinal_ex(digest, $0.baseAddress, &count) }
    guard status == 1, count == 32 else { throw MikshatFieldError.invalidData }
    return bytes.map { String(format: "%02x", $0) }.joined()
    #endif
  }

  static func sha256(data: Data) throws -> String {
    #if canImport(CryptoKit)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #else
    var result = [UInt8](repeating: 0, count: 32)
    var length: UInt32 = 0
    let status = data.withUnsafeBytes { input in
      result.withUnsafeMutableBufferPointer { output in
        EVP_Digest(input.baseAddress, input.count, output.baseAddress, &length, EVP_sha256(), nil)
      }
    }
    guard status == 1, length == 32 else { throw MikshatFieldError.invalidData }
    return result.map { String(format: "%02x", $0) }.joined()
    #endif
  }

  static func validateManifest(_ data: Data, region: MikshatSpringRegion, asOf: String) throws -> [String: Any] {
    guard data.count <= 32_768, let m = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          m["schema"] as? String == "mukshat-prepared-spring-100m-v1",
          m["id"] as? String == region.id, m["generation"] as? String == region.generation,
          m["sha256"] as? String == region.sha256, m["bytes"] as? Int64 == region.bytes,
          m["source_from"] as? String == region.sourceFrom, m["source_to"] as? String == region.sourceTo,
          m["as_of"] as? String == asOf, m["bounds"] as? [Double] == region.bounds,
          m["data_url"] as? String == region.dataURL.absoluteString,
          m["coverage"] as? String == "ADM1", m["area_cutoff_m2"] as? Int == 0,
          m["min_zoom"] as? Int == 0, m["max_zoom"] as? Int == 11,
          m["resampling"] as? String == "NEAREST", m["native_red_nir_resolution_m"] as? Int == 10,
          let scale = m["reflectance_scale"] as? Double, abs(scale - 0.0001) < 1e-12,
          m["reflectance_offset"] as? Double == 0,
          let width = m["width"] as? Int, let height = m["height"] as? Int,
          (1...30_000).contains(width), (1...30_000).contains(height),
          abs(region.bounds[2] - region.bounds[0] - Double(width) * 100) < 0.001,
          abs(region.bounds[3] - region.bounds[1] - Double(height) * 100) < 0.001 else {
      throw MikshatFieldError.invalidData
    }
    try MikshatSeasonalPolicy.validate(m)
    return m
  }

  static func validateSQLite(_ file: URL, region: MikshatSpringRegion, manifest: [String: Any]) throws {
    guard (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize == Int(region.bytes),
          try sha256(file: file) == region.sha256 else { throw MikshatFieldError.checksum }
    var database: OpaquePointer?
    guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
          let database else { if let database { sqlite3_close(database) }; throw MikshatFieldError.invalidData }
    defer { sqlite3_close(database) }
    sqlite3_progress_handler(database, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    func rows(_ sql: String) throws -> [[String]] {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw MikshatFieldError.invalidData
      }
      defer { sqlite3_finalize(statement) }
      var result: [[String]] = [], status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        guard result.count < 256 else { throw MikshatFieldError.tooLarge }
        var row: [String] = []
        for index in 0..<sqlite3_column_count(statement) {
          guard let p = sqlite3_column_text(statement, index), sqlite3_column_bytes(statement, index) < 65_536 else {
            throw MikshatFieldError.invalidData
          }
          row.append(String(cString: p))
        }
        result.append(row); status = sqlite3_step(statement)
      }
      guard status == SQLITE_DONE else { throw MikshatFieldError.invalidData }
      return result
    }
    guard try rows("PRAGMA quick_check") == [["ok"]] else { throw MikshatFieldError.invalidData }
    // Published SQLite metadata stores JSON fragments, including quoted strings.
    let metadata = try rows("SELECT name, value FROM metadata")
    var values: [String: String] = [:]
    for row in metadata {
      guard row.count == 2, values.updateValue(row[1], forKey: row[0]) == nil else { throw MikshatFieldError.invalidData }
    }
    var decoded: [String: Any] = [:]
    for (key, value) in values {
      decoded[key] = try JSONSerialization.jsonObject(with: Data(value.utf8), options: [.fragmentsAllowed])
    }
    for key in ["id", "as_of", "source_from", "source_to", "display_policy", "width", "height", "source_resolution_m",
                "feature_grid", "feature_namespace", "connected_components_global", "component_connectivity"] {
      guard let expected = manifest[key], let actual = decoded[key],
            (try JSONSerialization.data(withJSONObject: expected, options: [.fragmentsAllowed, .sortedKeys])) ==
              (try JSONSerialization.data(withJSONObject: actual, options: [.fragmentsAllowed, .sortedKeys])) else {
        throw MikshatSpringInstallFailure(stage: "metadataComparison." + key, cause: MikshatFieldError.invalidData)
      }
    }
    try MikshatSeasonalPolicy.validate(decoded)
    guard decoded["bounds"] as? [Double] == region.bounds else { throw MikshatFieldError.invalidData }
    // Package generation is derived from the file hash and belongs to the external
    // manifest/receipt. Requiring it inside the hashed SQLite file creates a hash cycle.
  }
}

actor MikshatSeasonalSource {
  static let shared = MikshatSeasonalSource()
  var catalogue: MikshatSpringCatalogue?
  var catalogueBytes: Data?
  var profile: MikshatSpringProfile?
  var profileCheckedAt = Date.distantPast
  private var checkedAt = Date.distantPast
  private var activeDownloads: [String: Task<Void, Error>] = [:]
  private var request: Task<MikshatSpringCatalogue, Error>?

  func refresh(force: Bool = false) async throws -> MikshatSpringCatalogue {
    if !force, let catalogue, Date().timeIntervalSince(checkedAt) < 30 * 60 { return catalogue }
    if let request { return try await request.value }
    let next = Task {
      let url = try MikshatSeasonalPolicy.allowedURL(MikshatSeasonalPolicy.catalogueURL)
      let data = try await MikshatFieldRequest.load(url, maximum: 65_536, mimeTypes: ["application/json"])
      let catalogue = try MikshatSpringCatalogue.decode(data)
      self.catalogueBytes = data
      return catalogue
    }
    request = next
    defer { request = nil }
    do {
      let value = try await next.value
      catalogue = value; checkedAt = Date()
      return value
    } catch {
      try Task.checkCancellation()
      if let catalogue { return catalogue }
      if let data = try? Data(contentsOf: Self.storageDirectory().appendingPathComponent("catalogue.json")),
         let cached = try? MikshatSpringCatalogue.decode(data) {
        catalogueBytes = data; catalogue = cached; checkedAt = Date()
        return cached
      }
      throw error
    }
  }

  func install(_ region: MikshatSpringRegion, asOf: String) async throws {
    if let task = activeDownloads[region.id] { return try await task.value }
    let task = Task {
      let fm = FileManager.default
      let root = try Self.storageDirectory()
      #if os(Linux)
      let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity.map(Int64.init)
      #else
      let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
      #endif
      guard let free, free > region.bytes + 32 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
      var stage = "manifestRequest"
      do {
        let manifestData = try await MikshatFieldRequest.load(region.manifestURL, maximum: 32_768, mimeTypes: ["application/json"])
        stage = "manifestValidation"
        let manifest = try MikshatPreparedPackage.validateManifest(manifestData, region: region, asOf: asOf)
        let temporary = root.appendingPathComponent(".incoming-\(UUID().uuidString).db")
        defer { try? fm.removeItem(at: temporary) }
        stage = "download"
        try await MikshatFieldDownload.save(region.dataURL, to: temporary, expectedBytes: region.bytes)
        stage = "sqliteValidation"
        try MikshatPreparedPackage.validateSQLite(temporary, region: region, manifest: manifest)
        stage = "readerMetadata"
        _ = try MikshatSpringDatabase(file: temporary).metadata()
        try Task.checkCancellation()
        stage = "atomicInstallation"
        let final = root.appendingPathComponent("\(region.id)-\(region.generation).db")
        // Generation files are immutable. Readers of the previous generation remain valid.
        if !fm.fileExists(atPath: final.path) { try fm.moveItem(at: temporary, to: final) }
        let installed: [String: Any] = ["policy": MikshatSeasonalPolicy.policy, "generation": region.generation,
                                      "sha256": region.sha256, "bytes": region.bytes, "as_of": asOf,
                                      "source_from": region.sourceFrom, "source_to": region.sourceTo]
        let oldReceipt = root.appendingPathComponent(region.id + ".json")
        let previous = (try? Data(contentsOf: oldReceipt)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["generation"] as? String
        let receipt = try JSONSerialization.data(withJSONObject: installed, options: [.sortedKeys])
        try receipt.write(to: root.appendingPathComponent(region.id + ".json"), options: [.atomic])
        // Keep one previous generation for review/rollback; never accumulate every weekly download.
        let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let retained = Set([final.lastPathComponent, previous.map { "\(region.id)-\($0).db" }].compactMap { $0 })
        for file in files where file.lastPathComponent.hasPrefix(region.id + "-") && file.pathExtension == "db" &&
          !retained.contains(file.lastPathComponent) { try? fm.removeItem(at: file) }
      } catch {
        if error is CancellationError { throw error }
        throw MikshatSpringInstallFailure(stage: stage, cause: error)
      }
    }
    activeDownloads[region.id] = task
    defer { activeDownloads[region.id] = nil }
    try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
  }

  func cancel(regionID: String) { activeDownloads[regionID]?.cancel() }

  func installed(_ region: MikshatSpringRegion) -> Bool {
    guard let root = try? Self.storageDirectory(),
          let data = try? Data(contentsOf: root.appendingPathComponent(region.id + ".json")),
          let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
    return receipt["policy"] as? String == MikshatSeasonalPolicy.policy && receipt["generation"] as? String == region.generation
  }

  static func storageDirectory() throws -> URL {
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true).appendingPathComponent("MikshatSeasonalUrbanV3", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }
}
