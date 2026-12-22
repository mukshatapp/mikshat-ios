import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

protocol MikshatObservationClient: Sendable {
  var isConfigured: Bool { get }
  func fetch(region: MikshatObservationRegion,
             kinds: Set<MikshatObservationKind>) async throws -> MikshatObservationCollection
}

/// The URL is supplied by the operator after selecting a licensed detection provider.
/// No key, session token, or raw provider URL is written to logs.
struct MikshatObservationHTTPClient: MikshatObservationClient {
  let endpoint: URL?

  init(endpoint: URL? = MikshatObservationHTTPClient.configuredEndpoint()) {
    if let endpoint, endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil,
       endpoint.password == nil, endpoint.fragment == nil {
      self.endpoint = endpoint
    } else {
      self.endpoint = nil
    }
  }

  var isConfigured: Bool { endpoint != nil }

  static func configuredEndpoint(serviceConfiguration: [String: Any]? = nil,
                                 infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> URL? {
    let packaged: [String: Any]
    if let serviceConfiguration {
      packaged = serviceConfiguration
    } else if let url = Bundle.main.url(forResource: "MikshatServiceConfiguration", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
      packaged = value
    } else {
      packaged = [:]
    }
    let value = packaged["MikshatObservationFeedURL"] ?? infoDictionary["MikshatObservationFeedURL"]
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("$("), !trimmed.contains("${"),
          !trimmed.contains("<"), !trimmed.contains(">"), let url = URL(string: trimmed),
          url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
          url.fragment == nil else { return nil }
    return url
  }

  func fetch(region: MikshatObservationRegion,
             kinds: Set<MikshatObservationKind>) async throws -> MikshatObservationCollection {
    guard let endpoint else { throw MikshatObservationError.providerNotConfigured }
    guard region.isValid, region.intersects(.saudiEnvelope), !kinds.isEmpty else {
      throw MikshatObservationError.invalidRegion
    }
    guard region.approximateAreaSquareKilometers <= 25_000 else { throw MikshatObservationError.regionTooLarge }
    var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
    let names = Set(["bbox", "kinds", "schema_version"])
    let existing = components?.queryItems?.filter { !names.contains($0.name) } ?? []
    components?.queryItems = existing + [
      URLQueryItem(name: "bbox", value: [region.west, region.south, region.east, region.north]
        .map { String($0) }.joined(separator: ",")),
      URLQueryItem(name: "kinds", value: kinds.map(\.rawValue).sorted().joined(separator: ",")),
      URLQueryItem(name: "schema_version", value: "1")
    ]
    guard let url = components?.url else { throw MikshatObservationError.invalidResponse }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    request.setValue("application/geo+json, application/json", forHTTPHeaderField: "Accept")
    let operation = MikshatObservationDownload()
    let data = try await withTaskCancellationHandler(operation: {
      try await operation.load(request)
    }, onCancel: {
      operation.cancel()
    })
    try Task.checkCancellation()
    let collection = try MikshatObservationCollection.decode(data)
    guard collection.generatedAt <= Date().addingTimeInterval(300) else {
      throw MikshatObservationError.invalidCollection
    }
    return collection
  }
}

/// A bounded download avoids holding an untrusted, unbounded response in memory.
private final class MikshatObservationDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let maximumBytes: Int64 = 32 * 1024 * 1024
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Data, Error>?
  private var session: URLSession?
  private var task: URLSessionDownloadTask?
  private var cancelled = false
  private var originalHost: String?

  func load(_ request: URLRequest) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      guard !cancelled else {
        lock.unlock()
        continuation.resume(throwing: CancellationError())
        return
      }
      self.continuation = continuation
      originalHost = request.url?.host
      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      configuration.timeoutIntervalForResource = 60
      let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
      self.session = session
      let task = session.downloadTask(with: request)
      self.task = task
      lock.unlock()
      task.resume()
    }
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let task = task
    lock.unlock()
    task?.cancel()
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    guard request.url?.scheme == "https", request.url?.host == originalHost else {
      completionHandler(nil)
      finish(.failure(MikshatObservationError.invalidResponse))
      return
    }
    completionHandler(request)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    if totalBytesWritten > maximumBytes || totalBytesExpectedToWrite > maximumBytes {
      finish(.failure(MikshatObservationError.responseTooLarge))
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    do {
      guard let response = downloadTask.response as? HTTPURLResponse else {
        throw MikshatObservationError.invalidResponse
      }
      guard (200..<300).contains(response.statusCode) else {
        throw MikshatObservationError.httpStatus(response.statusCode)
      }
      guard let mime = response.mimeType?.lowercased(),
            mime == "application/json" || mime == "application/geo+json" else {
        throw MikshatObservationError.invalidResponse
      }
      let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size > 0, Int64(size) <= maximumBytes else { throw MikshatObservationError.responseTooLarge }
      finish(.success(try Data(contentsOf: location)))
    } catch {
      finish(.failure(error))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error { finish(.failure(error)) }
  }

  private func finish(_ result: Result<Data, Error>) {
    lock.lock()
    let continuation = continuation
    self.continuation = nil
    let session = session
    self.session = nil
    task = nil
    let cancelled = cancelled
    lock.unlock()
    guard let continuation else { return }
    session?.invalidateAndCancel()
    if cancelled { continuation.resume(throwing: CancellationError()) }
    else { continuation.resume(with: result) }
  }
}
