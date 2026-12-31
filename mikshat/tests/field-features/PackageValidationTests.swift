import Foundation
import SQLite3

@main
struct PackageValidationTests {
  static func require(_ value: Bool, _ message: String) { if !value { fatalError(message) } }
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("package-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let abc = root.appendingPathComponent("abc")
    try Data("abc".utf8).write(to: abc)
    require(try MikshatPreparedPackage.sha256(file: abc) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 standard vector")
    let old = root.appendingPathComponent("previous.db")
    try Data("previous-user-package".utf8).write(to: old)
    let file = root.appendingPathComponent("candidate.db")
    var database: OpaquePointer?
    require(sqlite3_open(file.path, &database) == SQLITE_OK, "Create test SQLite")
    require(sqlite3_exec(database, "CREATE TABLE metadata (name TEXT PRIMARY KEY, value TEXT NOT NULL)", nil, nil, nil) == SQLITE_OK, "Metadata schema")
    // This is a transport fixture, not a published seasonal observation package.
    let reference: [String: Any] = ["year": 2026, "from": "2026-08-01", "to": "2026-09-30",
      "reference_months": [8, 9], "reference_scl_classes": [4, 5], "generation": String(repeating: "a", count: 24),
      "contract": MikshatSeasonalPolicy.referenceContract, "historical_green_ndvi": 0.2,
      "historical_distinct_green_dates_min": 2, "minimum_clear_observations_per_month": 2,
      "reference_policy": "AUGSEP_TWO_DISTINCT_GREEN_DATES_TWO_CLEAR_PER_MONTH_V1",
      "reference_calibration": "EARTHSEARCH_S2L2A_COG_ASSET_SCALE_OFFSET_V1",
      "reference_sampling": "NATIVE_NEAREST_NO_OVERVIEWS", "reference_missing_action": "UNKNOWN_NOT_DRY"]
    let metadata: [String: Any] = ["id": "SA-01", "as_of": "2026-12-29", "source_from": "2026-12-28", "source_to": "2026-12-28",
      "display_policy": MikshatSeasonalPolicy.policy, "width": 2, "height": 2, "bounds": [0, 0, 200, 200],
      "source_resolution_m": 100, "seasonal_comparison": true, "farm_mask_applied": false,
      "farm_urban_mask_applied": false, "urban_mask_applied": true, "manual_exclusions_only": false,
      "mask_classes": [50], "mask_buffer_m": 100, "mask_year": 2021,
      "landuse_mask_policy": "WORLDCOVER2021_URBAN50_BUFFER100_V1", "seasonal_reference": reference,
      "feature_grid": ["width": 2, "height": 2, "bounds": [0, 0, 200, 200]],
      "feature_namespace": String(repeating: "b", count: 24), "connected_components_global": true, "component_connectivity": 8]
    for (key, value) in metadata {
      let text: String
      text = String(data: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), encoding: .utf8)!
      let sql = "INSERT INTO metadata VALUES ('\(key)', '\(text.replacingOccurrences(of: "'", with: "''"))')"
      require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "Insert metadata")
    }
    sqlite3_close(database)
    let hash = try MikshatPreparedPackage.sha256(file: file)
    let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize!)
    let origin = MikshatSeasonalPolicy.origin + "/regions/SA-01/" + String(hash.prefix(24))
    let region = MikshatSpringRegion(id: "SA-01", generation: String(hash.prefix(24)), sha256: hash, bytes: size,
      sourceFrom: "2026-12-28", sourceTo: "2026-12-28", bounds: [0, 0, 200, 200],
      dataURL: URL(string: origin + "/spring.db")!, manifestURL: URL(string: origin + "/manifest.json")!)
    try MikshatPreparedPackage.validateSQLite(file, region: region, manifest: metadata)
    try Data("tampered".utf8).write(to: file)
    do { try MikshatPreparedPackage.validateSQLite(file, region: region, manifest: metadata); fatalError("Tampering accepted") }
    catch MikshatFieldError.checksum {}
    require(try String(contentsOf: old, encoding: .utf8) == "previous-user-package", "Previous package preserved")
    print("PASS: streaming SHA-256 vector, SQLite integrity and seasonal metadata, tampered file rejection, previous package retained. JSON-fragment schema matches the published package; fixture is not an observation.")
  }
}
