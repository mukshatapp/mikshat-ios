import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MikshatImageryError: Error, Equatable {
  case notConfigured, invalidResponse, unavailable(Int), invalidViewport
}

struct MikshatImageryViewport: Equatable {
  let south: Double
  let west: Double
  let north: Double
  let east: Double
  let zoom: Int

  var isValid: Bool {
    [south, west, north, east].allSatisfy(\.isFinite) && south >= -85.051129 && north <= 85.051129 &&
      west >= -180 && east <= 180 && south < north && west < east && (0...20).contains(zoom)
  }

  func contains(_ other: Self) -> Bool {
    isValid && other.isValid && zoom == other.zoom && south <= other.south && north >= other.north &&
      west <= other.west && east >= other.east
  }

  func expanded(margin: Double) -> Self {
    let latitudeMargin = (north - south) * max(0, margin)
    let longitudeMargin = (east - west) * max(0, margin)
    return Self(south: max(-85.051129, south - latitudeMargin), west: max(-180, west - longitudeMargin),
                north: min(85.051129, north + latitudeMargin), east: min(180, east + longitudeMargin), zoom: zoom)
  }
}

// Session credentials and authenticated URLs deliberately have no Codable conformance or persistent store.
final class MikshatGoogleTileSession: CustomStringConvertible {
  let expiresAt: Date
  let tileWidth: Int
  let tileHeight: Int
  fileprivate let token: String
  fileprivate let key: String
  var description: String { "Google satellite session (credentials redacted)" }

  init(token: String, key: String, expiresAt: Date, tileWidth: Int, tileHeight: Int) {
    self.token = token
    self.key = key
    self.expiresAt = expiresAt
    self.tileWidth = tileWidth
    self.tileHeight = tileHeight
  }

  func tileTemplate(now: Date = Date()) throws -> String {
    guard expiresAt.timeIntervalSince(now) > 30 else { throw MikshatImageryError.invalidResponse }
    var components = URLComponents(string: "https://tile.googleapis.com/v1/2dtiles/TILE_Z/TILE_X/TILE_Y")!
    components.queryItems = [URLQueryItem(name: "session", value: token), URLQueryItem(name: "key", value: key)]
    guard let value = components.url?.absoluteString else { throw MikshatImageryError.invalidResponse }
    return value.replacingOccurrences(of: "TILE_Z", with: "{z}")
      .replacingOccurrences(of: "TILE_X", with: "{x}").replacingOccurrences(of: "TILE_Y", with: "{y}")
  }
}

// Redirects are refused so an authenticated request cannot be forwarded to another host.
private final class MikshatImagerySessionDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse,
                  completionHandler: @escaping (CachedURLResponse?) -> Void) {
    completionHandler(nil)
  }
}

final class MikshatGoogleTileClient {
  private let key: String
  private let transport: URLSession
  private let delegate: MikshatImagerySessionDelegate?

  init(apiKey: String, transport: URLSession? = nil) {
    key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if let transport {
      self.transport = transport
      delegate = nil
    } else {
      let delegate = MikshatImagerySessionDelegate()
      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.timeoutIntervalForRequest = 20
      configuration.timeoutIntervalForResource = 25
      self.transport = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
      self.delegate = delegate
    }
  }

  deinit { if delegate != nil { transport.invalidateAndCancel() } }

  static func configured() -> MikshatGoogleTileClient? {
    // This runtime variable is supplied by the build/deployment environment, never written to source or UserDefaults.
    guard let key = ProcessInfo.processInfo.environment["GOOGLE_API_KEY"], !key.isEmpty else { return nil }
    return MikshatGoogleTileClient(apiKey: key)
  }

  func createSession(now: Date = Date()) async throws -> MikshatGoogleTileSession {
    let data = try await response(for: sessionRequest(), maximumBytes: 64 * 1024)
    return try Self.decodeSession(data, key: key, now: now)
  }

  func sessionRequest() throws -> URLRequest {
    guard !key.isEmpty else { throw MikshatImageryError.notConfigured }
    var request = URLRequest(url: try endpoint(path: "createSession", items: []))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["mapType": "satellite", "language": "ar", "region": "SA"])
    return request
  }

  static func decodeSession(_ data: Data, key: String, now: Date) throws -> MikshatGoogleTileSession {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let token = object["session"] as? String, !token.isEmpty,
          let width = object["tileWidth"] as? Int, let height = object["tileHeight"] as? Int,
          (1...4096).contains(width), (1...4096).contains(height),
          let expiry = Double(String(describing: object["expiry"] ?? "")), expiry.isFinite,
          Date(timeIntervalSince1970: expiry).timeIntervalSince(now) > 30 else {
      throw MikshatImageryError.invalidResponse
    }
    return MikshatGoogleTileSession(token: token, key: key, expiresAt: Date(timeIntervalSince1970: expiry),
                                   tileWidth: width, tileHeight: height)
  }

  func attribution(for viewport: MikshatImageryViewport, session: MikshatGoogleTileSession) async throws -> String {
    let data = try await response(for: attributionRequest(for: viewport, session: session), maximumBytes: 256 * 1024)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let copyright = object["copyright"] as? String, !copyright.trimmingCharacters(in: .whitespaces).isEmpty else {
      throw MikshatImageryError.invalidResponse
    }
    return copyright
  }

  func attributionRequest(for viewport: MikshatImageryViewport, session: MikshatGoogleTileSession) throws -> URLRequest {
    guard viewport.isValid else { throw MikshatImageryError.invalidViewport }
    let items = [URLQueryItem(name: "session", value: session.token),
                 URLQueryItem(name: "zoom", value: String(viewport.zoom)),
                 URLQueryItem(name: "north", value: String(viewport.north)),
                 URLQueryItem(name: "south", value: String(viewport.south)),
                 URLQueryItem(name: "east", value: String(viewport.east)),
                 URLQueryItem(name: "west", value: String(viewport.west))]
    return URLRequest(url: try endpoint(path: "viewport", items: items))
  }

  private func endpoint(path: String, items: [URLQueryItem]) throws -> URL {
    let prefix = path == "viewport" ? "tile/v1" : "v1"
    var components = URLComponents(string: "https://tile.googleapis.com/\(prefix)/\(path)")!
    components.queryItems = items + [URLQueryItem(name: "key", value: key)]
    guard let url = components.url else { throw MikshatImageryError.invalidResponse }
    return url
  }

  private func response(for request: URLRequest, maximumBytes: Int) async throws -> Data {
    do {
      let (data, response) = try await transport.data(for: request)
      guard let response = response as? HTTPURLResponse else { throw MikshatImageryError.invalidResponse }
      guard response.statusCode == 200 else { throw MikshatImageryError.unavailable(response.statusCode) }
      guard data.count <= maximumBytes else { throw MikshatImageryError.invalidResponse }
      return data
    } catch let error as MikshatImageryError { throw error }
    catch is CancellationError { throw CancellationError() }
    catch {
      if Task.isCancelled { throw CancellationError() }
      throw MikshatImageryError.unavailable(0)
    }
  }
}
