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
  let bundleIdentifier: String
  private let transport: URLSession
  private let delegate: MikshatImagerySessionDelegate?

  init(apiKey: String, bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "", transport: URLSession? = nil) {
    key = Self.validatedKey(apiKey) ?? ""
    self.bundleIdentifier = bundleIdentifier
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

  static func configured(serviceConfiguration: [String: Any]? = nil,
                         infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:],
                         environment: [String: String] = ProcessInfo.processInfo.environment) -> MikshatGoogleTileClient? {
    // CI packages a restricted mobile key in the installed app. Credentials never enter UserDefaults or logs.
    let configuration = serviceConfiguration ?? bundledConfiguration()
    let bundledKey = validatedKey(configuration["MikshatGoogleMapsAPIKey"] as? String)
    #if DEBUG
    let key = bundledKey ?? validatedKey(environment["GOOGLE_API_KEY"])
    #else
    let key = bundledKey
    #endif
    guard let key, let identifier = infoDictionary["CFBundleIdentifier"] as? String,
          isValidBundleIdentifier(identifier) else { return nil }
    return MikshatGoogleTileClient(apiKey: key, bundleIdentifier: identifier)
  }

  private static func bundledConfiguration() -> [String: Any] {
    guard let url = Bundle.main.url(forResource: "MikshatServiceConfiguration", withExtension: "plist"),
          let data = try? Data(contentsOf: url),
          let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let configuration = object as? [String: Any] else { return [:] }
    return configuration
  }

  private static func validatedKey(_ value: String?) -> String? {
    guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
          !key.contains("$("), !key.contains("${"),
          key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
    return key
  }

  private static func isValidBundleIdentifier(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+\\z", options: .regularExpression) != nil
  }

  func createSession(now: Date = Date()) async throws -> MikshatGoogleTileSession {
    let data = try await response(for: sessionRequest(), maximumBytes: 64 * 1024)
    return try Self.decodeSession(data, key: key, now: now)
  }

  func sessionRequest() throws -> URLRequest {
    var request = try authenticatedRequest(path: "createSession", items: [])
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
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
    return try Self.decodeAttribution(data)
  }

  static func decodeAttribution(_ data: Data) throws -> String {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let copyright = object["copyright"] as? String else {
      throw MikshatImageryError.invalidResponse
    }
    // Google can return an empty string at overview zooms. Preserve the supplied
    // attribution exactly; the controller still requires the Google Maps logo.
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
    return try authenticatedRequest(path: "viewport", items: items)
  }

  private func authenticatedRequest(path: String, items: [URLQueryItem]) throws -> URLRequest {
    guard !key.isEmpty, Self.isValidBundleIdentifier(bundleIdentifier) else { throw MikshatImageryError.notConfigured }
    let prefix = path == "viewport" ? "tile/v1" : "v1"
    var components = URLComponents(string: "https://tile.googleapis.com/\(prefix)/\(path)")!
    components.queryItems = items + [URLQueryItem(name: "key", value: key)]
    guard let url = components.url else { throw MikshatImageryError.invalidResponse }
    var request = URLRequest(url: url)
    request.setValue(bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    return request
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
