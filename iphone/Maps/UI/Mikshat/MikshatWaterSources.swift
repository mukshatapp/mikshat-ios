import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct MikshatFloodSource: Equatable {
  let identifier: String
  let date: String
  let matrix: String
  let maximumZoom: Int
  let template: String
  let legend: String

  func tile(z: Int, x: Int, y: Int) -> URL? {
    guard z >= 0, z <= maximumZoom, x >= 0, y >= 0, x < 1 << z, y < 1 << z else { return nil }
    let value = template.replacingOccurrences(of: "{Time}", with: date)
      .replacingOccurrences(of: "{TileMatrixSet}", with: matrix)
      .replacingOccurrences(of: "{TileMatrix}", with: String(z))
      .replacingOccurrences(of: "{TileCol}", with: String(x))
      .replacingOccurrences(of: "{TileRow}", with: String(y))
    guard !value.contains("{"), let u = URLComponents(string: value), u.scheme == "https",
          u.host == "gibs.earthdata.nasa.gov", u.port == nil, u.query == nil, u.fragment == nil,
          u.user == nil, u.password == nil else { return nil }
    return u.url
  }
}

final class MikshatFloodCapabilities: NSObject, XMLParserDelegate {
  static let url = URL(string: "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/1.0.0/WMTSCapabilities.xml")!
  private var path: [String] = []
  private var text = ""
  private var id = "", date = "", matrix = "", template = "", legend = ""
  private var ranges: [String] = []
  private var found: [MikshatFloodSource] = []
  private let today: String

  private init(today: String) { self.today = today }

  static func parse(_ data: Data, now: Date = Date()) throws -> MikshatFloodSource {
    guard data.count <= 8 * 1024 * 1024, let text = String(data: data, encoding: .utf8),
          !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"), !text.contains("\0") else {
      throw MikshatFieldError.invalidData
    }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"
    let delegate = MikshatFloodCapabilities(today: f.string(from: now))
    let parser = XMLParser(data: data); parser.shouldResolveExternalEntities = false; parser.delegate = delegate
    guard parser.parse() else { throw MikshatFieldError.invalidData }
    for preferred in ["VIIRS_Combined_Flood_2-Day", "MODIS_Combined_Flood_2-Day"] {
      if let layer = delegate.found.first(where: { $0.identifier == preferred }), layer.tile(z: 0, x: 0, y: 0) != nil {
        return layer
      }
    }
    throw MikshatFieldError.unavailable
  }

  func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
              qualifiedName qName: String?, attributes attributeDict: [String: String]) {
    let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
    path.append(name); text = ""
    if name == "Layer" { id = ""; date = ""; matrix = ""; template = ""; legend = ""; ranges = [] }
    if path.contains("Layer"), name == "ResourceURL", attributeDict["resourceType"] == "tile",
       attributeDict["format"] == "image/png", let value = attributeDict["template"], value.contains("{Time}") {
      template = value
    }
    if path.contains("Layer"), name == "LegendURL", attributeDict["format"] == "image/png" {
      legend = attributeDict["xlink:href"] ?? ""
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if text.count + string.count <= 4096 { text += string }
  }

  func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
    let name = path.last ?? "", parent = path.dropLast().last ?? "", value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if path.contains("Layer") {
      if name == "Identifier", parent == "Layer" { id = value }
      if name == "Default", parent == "Dimension" { date = value }
      if name == "Value", parent == "Dimension" { ranges.append(value) }
      if name == "TileMatrixSet", parent == "TileMatrixSetLink" { matrix = value }
      if name == "Layer", ["VIIRS_Combined_Flood_2-Day", "MODIS_Combined_Flood_2-Day"].contains(id),
         matrix == "GoogleMapsCompatible_Level9", !template.isEmpty,
         let advertised = advertisedDate() {
        found.append(.init(identifier: id, date: advertised, matrix: matrix, maximumZoom: 9, template: template, legend: legend))
      }
    }
    if !path.isEmpty { path.removeLast() }; text = ""
  }

  private func advertisedDate() -> String? {
    // Choose only an advertised date/range member. A missing date is never replaced by today.
    let valid = ranges.compactMap { range -> (String, String)? in
      let pieces = range.split(separator: "/").map(String.init)
      guard pieces.count == 1 || (pieces.count == 3 && pieces[2] == "P1D"),
            (try? MikshatSeasonalPolicy.day(pieces[0])) != nil else { return nil }
      let end = pieces.count == 1 ? pieces[0] : pieces[1]
      guard (try? MikshatSeasonalPolicy.day(end)) != nil, end >= pieces[0] else { return nil }
      return (pieces[0], end)
    }
    if date <= today, (try? MikshatSeasonalPolicy.day(date)) != nil,
       valid.contains(where: { $0.0 <= date && date <= $0.1 }) { return date }
    return valid.compactMap { first, last in first <= today ? min(last, today) : nil }.max()
  }
}

enum MikshatFieldTileGeometry {
  static func tile(latitude: Double, longitude: Double, zoom: Int) -> (x: Int, y: Int)? {
    guard (0...20).contains(zoom), MikshatFieldMath.validCoordinate(latitude: latitude, longitude: longitude),
          abs(latitude) <= 85.05112878 else { return nil }
    let count = Double(1 << zoom), angle = latitude * .pi / 180
    let x = Int(floor((longitude + 180) / 360 * count))
    let y = Int(floor((1 - log(tan(angle) + 1 / cos(angle)) / .pi) / 2 * count))
    return (max(0, min(Int(count) - 1, x)), max(0, min(Int(count) - 1, y)))
  }
  static func coordinate(x: Double, y: Double, zoom: Int) -> MikshatWeatherCoordinate {
    let n = Double(1 << zoom)
    return .init(latitude: atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi, longitude: x / n * 360 - 180)
  }
}

actor MikshatFloodRepository {
  static let shared = MikshatFloodRepository()
  private var source: MikshatFloodSource?
  private var checkedAt = Date.distantPast

  func load() async throws -> MikshatFloodSource {
    if let source, Date().timeIntervalSince(checkedAt) < 24 * 60 * 60 { return source }
    let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MikshatFloodCapabilities", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("capabilities.xml")
    do {
      let data = try await MikshatFieldRequest.load(MikshatFloodCapabilities.url, maximum: 8 * 1024 * 1024,
                                                   mimeTypes: ["application/xml", "text/xml"], timeout: 40)
      let value = try MikshatFloodCapabilities.parse(data)
      try Task.checkCancellation()
      try data.write(to: file, options: [.atomic]); source = value; checkedAt = Date()
      return value
    } catch {
      try Task.checkCancellation()
      guard let data = try? Data(contentsOf: file), let cached = try? MikshatFloodCapabilities.parse(data) else { throw error }
      // Keep the advertised observation date; cached capabilities never acquire today's date.
      source = cached; checkedAt = Date().addingTimeInterval(-24 * 60 * 60 + 5 * 60)
      return cached
    }
  }
}
