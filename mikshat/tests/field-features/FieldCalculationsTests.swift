import Foundation

@main
struct FieldCalculationsTests {
  static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
  }
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let csv = try String(contentsOf: root.appendingPathComponent("iphone/Maps/Resources/Mikshat/Prayer/umalqura-months.csv"), encoding: .utf8)
    let calendar = try MikshatUmmAlQuraCalendar(csv: csv)
    let raw = try Data(contentsOf: root.appendingPathComponent("mikshat/tests/field-features/fixtures/android-parity.json"))
    let json = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
    let prayers = json["prayer_cases"] as! [[String: Any]]
    for row in prayers {
      let date = (row["date"] as! String).split(separator: "-").map { Int($0)! }
      let latitude = row["latitude"] as! Double, longitude = row["longitude"] as! Double
      let result = try MikshatLocalPrayers(year: date[0], month: date[1], day: date[2],
                                         latitude: latitude, longitude: longitude, calendar: calendar)
      let expected = row["prayer_utc_millis"] as! [Double]
      require(result.times.count == 5, "Exactly five prayers")
      for (actual, value) in zip(result.times, expected) {
        require(abs(actual.timeIntervalSince1970 * 1000 - value) < 0.5, "Prayer parity: \(row["date"]!)")
      }
      let hijri = row["hijri"] as! [Int]
      require(result.hijri == MikshatHijriDate(year: hijri[0], month: hijri[1], day: hijri[2]), "Calendar parity")
      require(abs(MikshatFieldMath.qibla(latitude: latitude, longitude: longitude)! -
                    (row["qibla_degrees_true_north"] as! Double)) < 1e-9, "Qibla parity")
      require(MikshatLocalPrayers.next(in: result.times, now: result.times[4]) == nil, "After Isha uses tomorrow")
      let zone = TimeZone(identifier: row["display_timezone"] as! String)!
      let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd HH:mm"
      require(result.times.map { formatter.string(from: $0) } == row["display_times"] as! [String], "Timezone applied once")
    }
    let wind = json["wind_cases"] as! [[String: Double]]
    for row in wind {
      require(abs(MikshatFieldMath.windAngle(from: row["wind_from"], mapBearing: row["map_bearing"])! -
                    row["arrow_to_degrees_on_map"]!) < 1e-9, "Camera-relative wind parity")
    }
    require(MikshatFieldMath.windAngle(from: 0, mapBearing: nil) == nil, "Unknown camera hides arrow")
    require(MikshatFieldMath.windAngle(from: .nan, mapBearing: 0) == nil, "NaN wind hides arrow")
    require(MikshatUmmAlQuraCalendar.epochDay(year: 2026, month: 2, day: 30) == nil, "Invalid civil date")
    require(calendar.date(year: 2200, month: 1, day: 1) == nil, "Calendar bounds")
    do {
      _ = try MikshatLocalPrayers(year: 2026, month: 6, day: 21, latitude: 90, longitude: 0, calendar: calendar)
      fatalError("Polar location accepted")
    } catch MikshatFieldError.unavailable {}
    require(!MikshatFieldMath.usableCourse(age: 0, accuracy: 5, speed: 0, speedAccuracy: 0,
                                         courseAccuracy: 2, course: 90), "Stationary course rejected")
    require(!MikshatFieldMath.usableCourse(age: 16, accuracy: 5, speed: 2, speedAccuracy: 0,
                                         courseAccuracy: 2, course: 90), "Stale course rejected")
    require(MikshatFieldMath.usableCourse(age: 1, accuracy: 5, speed: 2, speedAccuracy: 0.2,
                                        courseAccuracy: 2, course: 90), "Accurate moving course")
    try testSeasonalAndWater(root: root)
    print("PASS: \(prayers.count) prayer/calendar/Qibla cases; \(wind.count) wind cases; timezone, polar, invalid date and heading checks")
  }

  static func rejected(_ action: () throws -> Void, _ message: String) {
    do { try action(); fatalError(message) } catch {}
  }

  static func testSeasonalAndWater(root: URL) throws {
    var reference: [String: Any] = ["year": 2026, "from": "2026-08-01", "to": "2026-09-30",
      "reference_months": [8, 9], "reference_scl_classes": [4, 5], "generation": String(repeating: "a", count: 24),
      "contract": MikshatSeasonalPolicy.referenceContract, "historical_green_ndvi": 0.2,
      "historical_distinct_green_dates_min": 2, "minimum_clear_observations_per_month": 2,
      "reference_policy": "AUGSEP_TWO_DISTINCT_GREEN_DATES_TWO_CLEAR_PER_MONTH_V1",
      "reference_calibration": "EARTHSEARCH_S2L2A_COG_ASSET_SCALE_OFFSET_V1",
      "reference_sampling": "NATIVE_NEAREST_NO_OVERVIEWS", "reference_missing_action": "UNKNOWN_NOT_DRY"]
    var metadata: [String: Any] = ["as_of": "2026-12-29", "display_policy": MikshatSeasonalPolicy.policy,
      "seasonal_comparison": true, "farm_mask_applied": false, "farm_urban_mask_applied": false,
      "urban_mask_applied": true, "manual_exclusions_only": false, "mask_classes": [50],
      "mask_buffer_m": 100, "mask_year": 2021, "source_resolution_m": 100,
      "landuse_mask_policy": "WORLDCOVER2021_URBAN50_BUFFER100_V1", "seasonal_reference": reference]
    try MikshatSeasonalPolicy.validate(metadata)
    metadata["mask_classes"] = [40, 50]
    rejected({ try MikshatSeasonalPolicy.validate(metadata) }, "Farm mask accepted")
    metadata["mask_classes"] = [50]; metadata["farm_mask_applied"] = true
    rejected({ try MikshatSeasonalPolicy.validate(metadata) }, "Farm flag accepted")
    metadata["farm_mask_applied"] = false; metadata["seasonal_comparison"] = 1
    rejected({ try MikshatSeasonalPolicy.validate(metadata) }, "Numeric boolean accepted")
    metadata["seasonal_comparison"] = true; reference["reference_missing_action"] = "DRY"
    metadata["seasonal_reference"] = reference
    rejected({ try MikshatSeasonalPolicy.validate(metadata) }, "Unknown reference treated as dry")
    reference["reference_missing_action"] = "UNKNOWN_NOT_DRY"; metadata["seasonal_reference"] = reference
    metadata["as_of"] = "2027-01-01"; try MikshatSeasonalPolicy.validate(metadata)
    reference["year"] = 2027; metadata["seasonal_reference"] = reference
    rejected({ try MikshatSeasonalPolicy.validate(metadata) }, "Future summer accepted in January")
    for threshold in [100_000, 300_000, 500_000] {
      require(!MikshatSeasonalPolicy.allows(areaM2: threshold, excludingAtOrBelow: threshold), "Inclusive area limit")
      require(MikshatSeasonalPolicy.allows(areaM2: threshold + 10_000, excludingAtOrBelow: threshold), "Cell above limit")
    }
    require(!MikshatSeasonalPolicy.marker(areaM2: 600_000, zoom: 20), "Strict marker area")
    require(!MikshatSeasonalPolicy.marker(areaM2: 610_000, zoom: 19), "Marker zoom")
    require(MikshatSeasonalPolicy.marker(areaM2: 610_000, zoom: 20), "Marker threshold")
    let cells = [MikshatPreparedCell(x: 0, y: 0, level: 1), .init(x: 1, y: 0, level: 3), .init(x: 2, y: 0, level: 2)]
    let mixed = try MikshatPreparedComponents.groups(cells)
    let split = try MikshatPreparedComponents.groups(cells, excluded: ["1:0"])
    let diagonal = try MikshatPreparedComponents.groups([.init(x: 0, y: 0, level: 1), .init(x: 1, y: 1, level: 3)])
    require(mixed.count == 1, "Mixed colour component")
    require(split.count == 2, "Exclusion before reconnect")
    require(diagonal.count == 1, "Eight neighbours")
    rejected({ _ = try MikshatPreparedComponents.groups(cells + [cells[0]]) }, "Duplicate cells accepted")
    _ = try MikshatSeasonalPolicy.allowedURL(MikshatSeasonalPolicy.catalogueURL)
    for address in ["http://pub-3314452481f14e59ae53fc507ab08b5e.r2.dev/seasonal-urban/catalogue.json",
                    MikshatSeasonalPolicy.catalogueURL + "?key=x", MikshatSeasonalPolicy.origin + "/v2/catalogue.json",
                    MikshatSeasonalPolicy.origin + "/seasonal-urban/%2e%2e/catalogue.json", "https://example.org/catalogue.json"] {
      rejected({ _ = try MikshatSeasonalPolicy.allowedURL(address) }, "Untrusted spring URL accepted")
    }
    let xml = try Data(contentsOf: root.appendingPathComponent("mikshat/tests/field-features/fixtures/gibs-capabilities.xml"))
    let source = try MikshatFloodCapabilities.parse(xml, now: Date(timeIntervalSince1970: 1_798_588_800))
    require(source.identifier == "VIIRS_Combined_Flood_2-Day", "Prefer VIIRS")
    require(source.date == "2026-12-29", "Actual advertised date")
    require(source.tile(z: 10, x: 0, y: 0) == nil, "Unsupported zoom")
    require(source.tile(z: 9, x: 300, y: 200)?.absoluteString.contains("2026-12-29/GoogleMapsCompatible_Level9/9/200/300.png") == true, "Actual WMTS template")
    rejected({ _ = try MikshatFloodCapabilities.parse(Data("<!DOCTYPE x><Capabilities/>".utf8)) }, "XML entities allowed")
    print("PASS: seasonal policy, farm rejection, unknown reference, January season, inclusive areas, eight-neighbour/exclusion, pinned URLs, live-recorded GIBS dates/matrices")
  }
}
