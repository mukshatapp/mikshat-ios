import CoreGraphics
import Foundation
import ImageIO

enum MikshatWaterSearch {
  struct Hit {
    let coordinate: MikshatWeatherCoordinate
    let distance: Double
    let source: MikshatFloodSource
  }
  struct Report {
    let hits: [Hit]
    let failedTiles: Int
  }

  // Match NASA's original flood classes. Blue permanent water and transparent pixels are not floods.
  static func observedFlood(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) -> Bool {
    alpha >= 32 && ((red == 255 && green == 255 && blue == 0) || (red == 250 && green == 30 && blue == 36))
  }

  static func search(near point: MikshatWeatherCoordinate, radius: Double) async throws -> Report {
    guard point.isValid, radius > 0, radius <= 50_000 else { throw MikshatFieldError.invalidData }
    let source = try await MikshatFloodRepository.shared.load()
    let z = source.maximumZoom
    let dy = radius / 110_000, dx = dy / cos(point.latitude * .pi / 180)
    guard let northwest = MikshatFieldTileGeometry.tile(latitude: min(85, point.latitude + dy), longitude: max(-180, point.longitude - dx), zoom: z),
          let southeast = MikshatFieldTileGeometry.tile(latitude: max(-85, point.latitude - dy), longitude: min(180, point.longitude + dx), zoom: z) else {
      throw MikshatFieldError.invalidData
    }
    let width = (southeast.x - northwest.x + 1) * 256, height = (southeast.y - northwest.y + 1) * 256
    guard width > 0, height > 0, width * height <= 1_048_576 else { throw MikshatFieldError.tooLarge }
    // The actor below keeps PNG decoding, pixel scanning and grouping off MainActor.
    return try await Worker().run(point: point, radius: radius, source: source,
                                  firstX: northwest.x, firstY: northwest.y, width: width, height: height)
  }

  private actor Worker {
    func run(point: MikshatWeatherCoordinate, radius: Double, source: MikshatFloodSource,
             firstX: Int, firstY: Int, width: Int, height: Int) async throws -> Report {
      var observed = [UInt8](repeating: 0, count: width * height), failed = 0
      let z = source.maximumZoom
      for ty in 0..<(height / 256) { for tx in 0..<(width / 256) {
        try Task.checkCancellation()
        guard let url = source.tile(z: z, x: firstX + tx, y: firstY + ty) else { throw MikshatFieldError.invalidData }
        do {
          let key = "\(source.identifier)_\(source.date)_\(z)_\(firstX + tx)_\(firstY + ty)"
          let data = try await MikshatFieldTileCache.shared.data(url: url, key: key)
          guard let decoder = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil) else { throw MikshatFieldError.invalidData }
          var pixels = [UInt8](repeating: 0, count: 256 * 256 * 4)
          let decoded = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                                          bytesPerRow: 256 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
          }
          guard decoded else { throw MikshatFieldError.invalidData }
          for y in 0..<256 { for x in 0..<256 {
            let offset = (y * 256 + x) * 4
            if observedFlood(red: pixels[offset], green: pixels[offset + 1], blue: pixels[offset + 2], alpha: pixels[offset + 3]) {
              observed[(ty * 256 + y) * width + tx * 256 + x] = 1
            }
          } }
        } catch {
          try Task.checkCancellation(); failed += 1
        }
      } }
      var hits: [Hit] = []
      for start in observed.indices where observed[start] == 1 {
        try Task.checkCancellation()
        var queue = [start], index = 0
        observed[start] = 0
        while index < queue.count {
          let at = queue[index]; index += 1
          let x = at % width, y = at / width
          for dy in -1...1 { for dx in -1...1 {
            let xx = x + dx, yy = y + dy
            if xx >= 0, xx < width, yy >= 0, yy < height, observed[yy * width + xx] == 1 {
              observed[yy * width + xx] = 0; queue.append(yy * width + xx)
            }
          } }
        }
        // Anchor on an actual observed cell; never a bounding-box centre outside the component.
        var nearest: Hit?
        for cell in queue {
          let c = MikshatFieldTileGeometry.coordinate(x: Double(firstX) + (Double(cell % width) + 0.5) / 256,
                                                      y: Double(firstY) + (Double(cell / width) + 0.5) / 256, zoom: z)
          let distance = point.distance(to: c)
          if distance <= radius, nearest.map({ distance < $0.distance }) ?? true {
            nearest = .init(coordinate: c, distance: distance, source: source)
          }
        }
        if let nearest { hits.append(nearest) }
      }
      return .init(hits: Array(hits.sorted { $0.distance < $1.distance }.prefix(80)), failedTiles: failed)
    }
  }
}
