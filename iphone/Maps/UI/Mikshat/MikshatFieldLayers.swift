import CoreLocation
import ImageIO
import Network
import UIKit

@MainActor
enum MikshatFieldPreferences {
  static let changed = Notification.Name("MikshatFieldPreferencesChanged")
  static func enabled(_ key: String) -> Bool {
    if key == "weather" { return MikshatMapFeatures.weatherEnabled }
    return UserDefaults.standard.object(forKey: "mikshat_field_\(key)_v1") as? Bool ?? (key == "recent")
  }
  static func toggle(_ key: String) {
    let storageKey = key == "weather" ? "mikshat_map_weather_hud_v1" : "mikshat_field_\(key)_v1"
    UserDefaults.standard.set(!enabled(key), forKey: storageKey)
    if key == "weather" { MikshatMapFeatures.weatherPreferenceChanged() }
    NotificationCenter.default.post(name: changed, object: nil)
  }
}

actor MikshatFieldTileCache {
  static let shared = MikshatFieldTileCache()
  private let maximumBytes = 40 * 1024 * 1024
  private var unavailableUntil: [String: Date] = [:]

  func data(url: URL, key: String) async throws -> Data {
    let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("MikshatPublicWaterTiles", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard key.range(of: #"^[A-Za-z0-9_-]{1,100}$"#, options: .regularExpression) != nil else { throw MikshatFieldError.invalidData }
    let file = folder.appendingPathComponent(key + ".png")
    if let stored = try? Data(contentsOf: file), Self.validPNG(stored) { return stored }
    if let deadline = unavailableUntil[key], deadline > Date() { throw MikshatFieldError.unavailable }
    do {
      let body = try await MikshatFieldRequest.load(url, maximum: 1_048_576, mimeTypes: ["image/png"])
      guard Self.validPNG(body) else { throw MikshatFieldError.invalidData }
      try Task.checkCancellation()
      try body.write(to: file, options: [.atomic])
      let files = try FileManager.default.contentsOfDirectory(at: folder,
                    includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
      var total = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
      for old in files.sorted(by: {
        ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <
          ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
      }) where total > maximumBytes && old != file {
        let size = (try? old.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        try FileManager.default.removeItem(at: old); total -= size
      }
      unavailableUntil = unavailableUntil.filter { $0.value > Date() }
      return body
    } catch {
      if case MikshatFieldError.rateLimited(let until) = error { unavailableUntil[key] = until }
      else if !(error is CancellationError) { unavailableUntil[key] = Date().addingTimeInterval(60) }
      throw error
    }
  }

  static func validPNG(_ body: Data) -> Bool {
    guard body.count >= 24, body.count <= 1_048_576,
          Array(body.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10],
          let source = CGImageSourceCreateWithData(body as CFData, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          p[kCGImagePropertyPixelWidth] as? Int == 256, p[kCGImagePropertyPixelHeight] as? Int == 256 else { return false }
    return true
  }
}

@MainActor
final class MikshatFieldLayers: NSObject {
  static let shared = MikshatFieldLayers()
  private struct Tile: Hashable {
    let kind: String
    let date: String
    let z: Int
    let x: Int
    let y: Int
    var key: String { "\(kind)_\(date)_\(z)_\(x)_\(y)" }
  }
  private weak var drawing: UIView?
  private weak var credits: UILabel?
  private weak var map: MapViewController?
  private var timer: Timer?
  private var sourceTask: Task<Void, Never>?
  private var source: MikshatFloodSource?
  private var sourceChecked = Date.distantPast
  private var wanted = Set<Tile>()
  private var bitmaps: [Tile: CALayer] = [:]
  private var requests: [Tile: Task<Void, Never>] = [:]
  private var failures: [Tile: Date] = [:]
  private var springTask: Task<Void, Never>?
  private var springChecked = Date.distantPast
  private var springGeneration = ""
  private var springMarkers: [MikshatSpringProfile.Marker] = []
  private var markerLayers: [String: CALayer] = [:]
  private var pathMonitor: NWPathMonitor?
  private var wifiAvailable = false
  private var autoUpdateTask: Task<Void, Never>?
  private var springStatus = L("mikshat_seasonal_waiting")

  func install(in parent: UIView) {
    guard drawing == nil, let map = MapViewController.shared() else { return }
    self.map = map
    let view = UIView(frame: parent.bounds)
    view.isUserInteractionEnabled = false; view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.accessibilityElementsHidden = true
    var ancestor: UIView = map.mapView
    while let next = ancestor.superview, next !== parent { ancestor = next }
    if ancestor.superview === parent { parent.insertSubview(view, aboveSubview: ancestor) }
    else { parent.insertSubview(view, at: 0) }
    drawing = view
    let label = MikshatStyle.label(size: 11, color: .label)
    label.backgroundColor = .secondarySystemBackground
    label.layer.cornerRadius = 8; label.clipsToBounds = true
    label.translatesAutoresizingMaskIntoConstraints = false
    label.accessibilityIdentifier = "map.fieldSourceAttribution"
    parent.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.leadingAnchor, constant: 8),
      label.trailingAnchor.constraint(lessThanOrEqualTo: parent.safeAreaLayoutGuide.trailingAnchor, constant: -92),
      label.bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.bottomAnchor, constant: -100),
    ])
    label.isHidden = true; credits = label
    NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
                                           name: MikshatFieldPreferences.changed, object: nil)
  }

  func resume() {
    guard drawing != nil, timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor in
        guard let self else { return }
        self.wifiAvailable = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
      }
    }
    monitor.start(queue: DispatchQueue(label: "MikshatSeasonalNetwork"))
    tick()
  }
  func pause() {
    timer?.invalidate(); timer = nil
    pathMonitor?.cancel(); pathMonitor = nil
    autoUpdateTask?.cancel(); autoUpdateTask = nil
    sourceTask?.cancel(); sourceTask = nil
    springTask?.cancel(); springTask = nil
    requests.values.forEach { $0.cancel() }; requests.removeAll()
    bitmaps.values.forEach { $0.removeFromSuperlayer() }; bitmaps.removeAll(); wanted.removeAll()
    markerLayers.values.forEach { $0.removeFromSuperlayer() }; markerLayers.removeAll()
    drawing?.isHidden = true; credits?.isHidden = true
  }
  @objc private func preferencesChanged() { tick() }

  private func tick() {
    guard UIApplication.shared.applicationState == .active, let map, let drawing,
          map.isMapFullyVisible(), timer != nil else {
      drawing?.isHidden = true; credits?.isHidden = true
      requests.values.forEach { $0.cancel() }; requests.removeAll()
      return
    }
    let water = MikshatFieldPreferences.enabled("water")
    let recent = water && MikshatFieldPreferences.enabled("recent")
    let historical = water && MikshatFieldPreferences.enabled("historical")
    let spring = MikshatFieldPreferences.enabled("spring")
    drawing.isHidden = !(recent || historical || spring)
    credits?.isHidden = !(recent || historical || spring)
    if recent, sourceTask == nil, Date().timeIntervalSince(sourceChecked) > 24 * 60 * 60 { loadSource() }
    var labels: [String] = []
    if spring {
      labels.append(springStatus)
      if springTask == nil, Date().timeIntervalSince(springChecked) >= 30 * 60 { checkSpringSource() }
    } else { springTask?.cancel(); springTask = nil }
    if recent {
      labels.append(source.map { "NASA GIBS • \($0.identifier) • \($0.date)" } ?? L("mikshat_water_source_unavailable"))
    }
    if historical { labels.append("JRC Global Surface Water • 1984–2021\n" + L("mikshat_water_historical_notice")) }
    if recent || historical { labels.append(L("mikshat_water_safety_notice")) }
    credits?.text = labels.joined(separator: "\n")
    var visible = Set<Tile>()
    if recent, let source { visible.formUnion(visibleTiles(kind: source.identifier, date: source.date, maximumZoom: source.maximumZoom)) }
    if historical { visible.formUnion(visibleTiles(kind: "jrc", date: "1984-2021", maximumZoom: 12)) }
    if spring, !springGeneration.isEmpty {
      visible.formUnion(visibleTiles(kind: "spring", date: springGeneration + "_\(Int(Date().timeIntervalSince1970 / 86_400))", maximumZoom: 11))
    }
    updateMarkers(enabled: spring)
    wanted = visible
    for key in Array(requests.keys) where !visible.contains(key) { requests.removeValue(forKey: key)?.cancel() }
    for key in Array(bitmaps.keys) where !visible.contains(key) { bitmaps.removeValue(forKey: key)?.removeFromSuperlayer() }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    for (tile, layer) in bitmaps { position(layer, tile: tile) }
    CATransaction.commit()
    failures = failures.filter { $0.value > Date() }
    for tile in visible.sorted(by: { $0.key < $1.key }) where requests.count < 4 && requests[tile] == nil && bitmaps[tile] == nil {
      if let deadline = failures[tile], deadline > Date() { continue }
      let url = address(tile)
      guard tile.kind == "spring" || url != nil else { continue }
      requests[tile] = Task { [weak self] in
        do {
          let body: Data
          if tile.kind == "spring" {
            let pieces = try await MikshatSeasonalSource.shared.tile(z: tile.z, x: tile.x, y: tile.y,
                                today: Int(floor(Date().timeIntervalSince1970 / 86_400)))
            guard !Task.isCancelled else { return }
            guard pieces.allSatisfy(MikshatFieldTileCache.validPNG) else { throw MikshatFieldError.invalidData }
            // Regions share an immutable grid. Composite only the provider's transparent PNGs.
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: {
              let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false; return format
            }())
            body = renderer.pngData { _ in
              for piece in pieces { UIImage(data: piece)?.draw(in: CGRect(x: 0, y: 0, width: 256, height: 256)) }
            }
          } else {
            body = try await MikshatFieldTileCache.shared.data(url: url!, key: tile.key)
          }
          guard !Task.isCancelled, let self, self.wanted.contains(tile) else { return }
          guard let image = UIImage(data: body)?.cgImage else { throw MikshatFieldError.invalidData }
          let layer = CALayer(); layer.anchorPoint = .zero; layer.position = .zero
          layer.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
          layer.contents = image; layer.opacity = tile.kind == "spring" ? 0.55 : 0.34
          layer.magnificationFilter = .nearest; layer.minificationFilter = .nearest
          self.drawing?.layer.addSublayer(layer); self.bitmaps[tile] = layer
          self.position(layer, tile: tile); self.requests[tile] = nil
        } catch {
          guard !Task.isCancelled, let self else { return }
          self.requests[tile] = nil; self.failures[tile] = Date().addingTimeInterval(60)
        }
      }
    }
  }

  private func checkSpringSource() {
    springChecked = Date()
    springTask = Task { [weak self] in
      do {
        let profile = try await MikshatSeasonalSource.shared.online()
        let markers = await MikshatSeasonalSource.shared.markers(today: Int(floor(Date().timeIntervalSince1970 / 86_400)))
        guard !Task.isCancelled, let self else { return }
        self.springGeneration = profile.generation; self.springMarkers = markers
        self.springStatus = L("mikshat_seasonal_active_experimental") + " • " + profile.asOf +
          "\nCopernicus Sentinel / CDSE • ESA WorldCover 2021 • OpenStreetMap / geoBoundaries"
        if self.wifiAvailable, MikshatFieldPreferences.enabled("spring_wifi_update"), self.autoUpdateTask == nil {
          self.autoUpdateTask = Task { [weak self] in
            try? await MikshatSeasonalSource.shared.updateSaved()
            self?.autoUpdateTask = nil
          }
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if await MikshatSeasonalSource.shared.hasSavedRegions() {
          self.springGeneration = "offline"
          self.springMarkers = await MikshatSeasonalSource.shared.markers(today: Int(Date().timeIntervalSince1970 / 86_400))
          self.springStatus = L("mikshat_field_cached")
        } else { self.springStatus = L("mikshat_seasonal_waiting") }
      }
      self?.springTask = nil
      self?.tick()
    }
  }

  private func updateMarkers(enabled: Bool) {
    guard let map, let drawing else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let zoom = Int(FrameworkHelper.currentZoomLevel())
    var visible: Set<String> = []
    if enabled, zoom >= 20 {
      let view: UIView = map.mapView
      let today = Int(floor(Date().timeIntervalSince1970 / 86_400))
      for marker in springMarkers where marker.fresh(today: today) {
        let coordinate = marker.coordinate
        let p = FrameworkHelper.mikshatScreenPoint(for: .init(latitude: coordinate.latitude, longitude: coordinate.longitude),
                                                   contentScale: view.contentScaleFactor)
        guard p.x.isFinite, p.y.isFinite, view.bounds.insetBy(dx: -8, dy: -8).contains(p) else { continue }
        visible.insert(marker.key)
        let dot = markerLayers[marker.key] ?? CALayer()
        dot.bounds = CGRect(x: 0, y: 0, width: 10, height: 10); dot.cornerRadius = 5
        dot.backgroundColor = UIColor(red: 0.04, green: 0.45, blue: 0.15, alpha: 1).cgColor
        dot.borderColor = UIColor.white.cgColor; dot.borderWidth = 1.5
        dot.zPosition = 2; dot.position = view.convert(p, to: drawing)
        if markerLayers[marker.key] == nil { drawing.layer.addSublayer(dot); markerLayers[marker.key] = dot }
      }
    }
    for key in Array(markerLayers.keys) where !visible.contains(key) { markerLayers.removeValue(forKey: key)?.removeFromSuperlayer() }
  }

  private func loadSource() {
    sourceChecked = Date()
    sourceTask = Task { [weak self] in
      let result = try? await MikshatFloodRepository.shared.load()
      guard !Task.isCancelled, let self else { return }
      self.source = result; self.sourceTask = nil
      if result == nil { self.sourceChecked = Date().addingTimeInterval(-24 * 60 * 60 + 5 * 60) }
      self.tick()
    }
  }

  private func visibleTiles(kind: String, date: String, maximumZoom: Int) -> Set<Tile> {
    guard let map else { return [] }
    let view: UIView = map.mapView
    guard view.bounds.width > 0, view.bounds.height > 0 else { return [] }
    let z = max(0, min(maximumZoom, Int(FrameworkHelper.currentZoomLevel())))
    let corners = [CGPoint.zero, CGPoint(x: view.bounds.maxX, y: 0),
                   CGPoint(x: view.bounds.maxX, y: view.bounds.maxY), CGPoint(x: 0, y: view.bounds.maxY)]
    let values = corners.compactMap { point -> (x: Int, y: Int)? in
      let c = FrameworkHelper.mikshatCoordinate(at: point, contentScale: view.contentScaleFactor)
      return MikshatFieldTileGeometry.tile(latitude: c.latitude, longitude: c.longitude, zoom: z)
    }
    guard values.count == 4, let x0 = values.map(\.x).min(), let x1 = values.map(\.x).max(),
          let y0 = values.map(\.y).min(), let y1 = values.map(\.y).max(),
          (x1 - x0 + 1) * (y1 - y0 + 1) <= 24 else { return [] }
    var result = Set<Tile>()
    for y in y0...y1 { for x in x0...x1 { result.insert(.init(kind: kind, date: date, z: z, x: x, y: y)) } }
    return result
  }

  private func address(_ tile: Tile) -> URL? {
    if tile.kind == "jrc" {
      return URL(string: "https://storage.googleapis.com/global-surface-water/tiles2021/occurrence/\(tile.z)/\(tile.x)/\(tile.y).png")
    }
    return source?.tile(z: tile.z, x: tile.x, y: tile.y)
  }

  private func position(_ layer: CALayer, tile: Tile) {
    guard let map, let drawing else { return }
    let view: UIView = map.mapView
    let offsets = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)]
    let points = offsets.map { dx, dy -> CGPoint in
      let c = MikshatFieldTileGeometry.coordinate(x: Double(tile.x) + dx, y: Double(tile.y) + dy, zoom: tile.z)
      let p = FrameworkHelper.mikshatScreenPoint(for: .init(latitude: c.latitude, longitude: c.longitude), contentScale: view.contentScaleFactor)
      return view.convert(p, to: drawing)
    }
    guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { layer.isHidden = true; return }
    let a = points[0], b = points[1], c = points[2], d = points[3]
    let dx1 = b.x - c.x, dx2 = d.x - c.x, dx3 = a.x - b.x + c.x - d.x
    let dy1 = b.y - c.y, dy2 = d.y - c.y, dy3 = a.y - b.y + c.y - d.y
    let denominator = dx1 * dy2 - dx2 * dy1
    guard abs(denominator) > 0.0001 else { layer.isHidden = true; return }
    let g = (dx3 * dy2 - dx2 * dy3) / denominator, h = (dx1 * dy3 - dx3 * dy1) / denominator
    var t = CATransform3DIdentity
    t.m11 = b.x - a.x + g * b.x; t.m12 = b.y - a.y + g * b.y; t.m14 = g
    t.m21 = d.x - a.x + h * d.x; t.m22 = d.y - a.y + h * d.y; t.m24 = h
    t.m41 = a.x; t.m42 = a.y
    layer.transform = t; layer.isHidden = false
  }
}
