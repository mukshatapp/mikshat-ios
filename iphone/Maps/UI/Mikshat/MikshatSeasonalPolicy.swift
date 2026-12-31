import Foundation
import CoreFoundation

enum MikshatSeasonalPolicy {
  static let origin = "https://pub-3314452481f14e59ae53fc507ab08b5e.r2.dev"
  static let catalogueURL = origin + "/seasonal-urban/catalogue.json"
  static let policy = "S2_NDVI100M_AUGSEP_URBAN50_V3"
  static let referenceContract = "dd3a56a8d2f21cc4e0dccb6579cfe6d3e59e711ad6ad519aa32f5fa5c2e6e3a9"
  static let regionIDs = Set((1...12).map { String(format: "SA-%02d", $0) } + ["SA-14"])
  static let areaLimits = [0, 100_000, 300_000, 500_000]

  static func allows(areaM2: Int, excludingAtOrBelow limit: Int) -> Bool {
    areaLimits.contains(limit) && areaM2 > 0 && (limit == 0 || areaM2 > limit)
  }
  static func marker(areaM2: Int, zoom: Int) -> Bool { areaM2 > 600_000 && zoom >= 20 }

  static func allowedURL(_ address: String) throws -> URL {
    guard let u = URLComponents(string: address), u.scheme == "https",
          u.host == "pub-3314452481f14e59ae53fc507ab08b5e.r2.dev",
          u.user == nil, u.password == nil, u.port == nil, u.query == nil, u.fragment == nil,
          !u.percentEncodedPath.contains("%"), !u.path.contains(".."), let url = u.url else {
      throw MikshatFieldError.untrustedSource
    }
    let patterns = [#"^/seasonal-urban/catalogue\.json$"#,
                    #"^/regions/SA-(0[1-9]|1[0-2]|14)/[0-9a-f]{24}/(manifest\.json|spring\.db)$"#,
                    #"^/online/[0-9a-f]{24}/index\.json\.gz$"#,
                    #"^/online/[0-9a-f]{24}/tiles/SA-(0[1-9]|1[0-2]|14)/[0-9]{1,2}/[0-9]{1,6}/[0-9]{1,6}/[0-9]{5}-[0-9]{5}\.png$"#,
                    #"^/online/[0-9a-f]{24}/search/SA-(0[1-9]|1[0-2]|14)/[0-9]{1,3}/[0-9]{1,3}\.json\.gz$"#,
                    #"^/online/[0-9a-f]{24}/members/[0-9a-f]{24}/[1-9][0-9]{0,8}/[0-9]{1,5}\.bin$"#]
    guard patterns.contains(where: { u.path.range(of: $0, options: .regularExpression) != nil }) else {
      throw MikshatFieldError.untrustedSource
    }
    return url
  }

  static func dateLabel(day: Int) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian); formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date(timeIntervalSince1970: Double(day) * 86_400))
  }

  static func day(_ value: String) throws -> Int {
    let components = value.split(separator: "-").compactMap { Int($0) }
    guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
          components.count == 3,
          let epoch = MikshatUmmAlQuraCalendar.epochDay(year: components[0], month: components[1], day: components[2]),
          (20_000...40_000).contains(epoch) else { throw MikshatFieldError.invalidData }
    return epoch
  }

  static func validate(_ m: [String: Any]) throws {
    func bool(_ key: String, equals expected: Bool) -> Bool {
      guard let value = m[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
      return value.boolValue == expected
    }
    guard m["display_policy"] as? String == policy, bool("seasonal_comparison", equals: true),
          bool("farm_mask_applied", equals: false), bool("farm_urban_mask_applied", equals: false),
          bool("urban_mask_applied", equals: true), bool("manual_exclusions_only", equals: false),
          m["mask_classes"] as? [Int] == [50], m["mask_buffer_m"] as? Int == 100,
          m["mask_year"] as? Int == 2021, m["source_resolution_m"] as? Int == 100,
          m["landuse_mask_policy"] as? String == "WORLDCOVER2021_URBAN50_BUFFER100_V1",
          let asOf = m["as_of"] as? String, let r = m["seasonal_reference"] as? [String: Any] else {
      throw MikshatFieldError.invalidData
    }
    _ = try day(asOf)
    let year = Int(asOf.prefix(4))! - (String(asOf.suffix(5)) < "10-01" ? 1 : 0)
    guard r["year"] as? Int == year, r["from"] as? String == "\(year)-08-01",
          r["to"] as? String == "\(year)-09-30", r["reference_months"] as? [Int] == [8, 9],
          r["reference_scl_classes"] as? [Int] == [4, 5],
          (r["generation"] as? String)?.range(of: #"^[0-9a-f]{24}$"#, options: .regularExpression) != nil,
          r["contract"] as? String == referenceContract,
          let ndvi = r["historical_green_ndvi"] as? Double, abs(ndvi - 0.20) < 1e-9,
          r["historical_distinct_green_dates_min"] as? Int == 2,
          r["minimum_clear_observations_per_month"] as? Int == 2,
          r["reference_policy"] as? String == "AUGSEP_TWO_DISTINCT_GREEN_DATES_TWO_CLEAR_PER_MONTH_V1",
          r["reference_calibration"] as? String == "EARTHSEARCH_S2L2A_COG_ASSET_SCALE_OFFSET_V1",
          r["reference_sampling"] as? String == "NATIVE_NEAREST_NO_OVERVIEWS",
          r["reference_missing_action"] as? String == "UNKNOWN_NOT_DRY" else { throw MikshatFieldError.invalidData }
  }
}

// These are prepared cells, not Sentinel imagery. Exclusions run before the eight-neighbour grouping.
struct MikshatPreparedCell: Equatable {
  let x: Int
  let y: Int
  let level: Int
}

enum MikshatPreparedComponents {
  static func groups(_ cells: [MikshatPreparedCell], excluded: Set<String> = []) throws -> [[MikshatPreparedCell]] {
    guard cells.count <= 2_000_000 else { throw MikshatFieldError.tooLarge }
    func key(_ x: Int, _ y: Int) -> String { "\(x):\(y)" }
    var pending: [String: MikshatPreparedCell] = [:]
    for cell in cells {
      guard cell.x >= 0, cell.x < 30_000, cell.y >= 0, cell.y < 30_000, (1...3).contains(cell.level) else {
        throw MikshatFieldError.invalidData
      }
      let k = key(cell.x, cell.y)
      if excluded.contains(k) { continue }
      guard pending.updateValue(cell, forKey: k) == nil else { throw MikshatFieldError.invalidData }
    }
    var result: [[MikshatPreparedCell]] = []
    while let first = pending.first {
      var group = [first.value], index = 0
      pending.removeValue(forKey: first.key)
      while index < group.count {
        if index % 4096 == 0, Task.isCancelled { throw CancellationError() }
        let cell = group[index]; index += 1
        for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
          if let neighbour = pending.removeValue(forKey: key(cell.x + dx, cell.y + dy)) { group.append(neighbour) }
        } }
      }
      result.append(group)
    }
    return result
  }
}
