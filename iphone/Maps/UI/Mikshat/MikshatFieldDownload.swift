import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// A package never becomes a Data buffer. Cancellation closes only this staging file.
final class MikshatFieldDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let url: URL
  private let expected: Int64
  private var received: Int64 = 0
  private var file: FileHandle?
  private var continuation: CheckedContinuation<Void, Error>?
  private var session: URLSession?
  private var cancelled = false

  private init(url: URL, destination: URL, expected: Int64) throws {
    self.url = url; self.expected = expected
    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    file = try FileHandle(forWritingTo: destination)
  }

  static func save(_ url: URL, to destination: URL, expectedBytes: Int64) async throws {
    _ = try MikshatSeasonalPolicy.allowedURL(url.absoluteString)
    guard expectedBytes >= 4096, expectedBytes <= 1_073_741_824 else { throw MikshatFieldError.tooLarge }
    let writer = try MikshatFieldDownload(url: url, destination: destination, expected: expectedBytes)
    try await withTaskCancellationHandler(operation: {
      try await withCheckedThrowingContinuation { writer.start($0) }
    }, onCancel: { writer.cancel() })
  }

  private func start(_ value: CheckedContinuation<Void, Error>) {
    lock.lock()
    guard !cancelled else { lock.unlock(); value.resume(throwing: CancellationError()); return }
    continuation = value
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil; config.httpCookieStorage = nil
    config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 20 * 60
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    self.session = session
    let task = session.dataTask(with: url)
    lock.unlock(); task.resume()
  }

  private func cancel() {
    lock.lock(); cancelled = true; lock.unlock()
    finish(.failure(CancellationError()))
  }

  private func finish(_ result: Result<Void, Error>) {
    lock.lock()
    let value = continuation, session = self.session, handle = file
    continuation = nil; self.session = nil; file = nil
    lock.unlock()
    var final = result
    do { try handle?.synchronize(); try handle?.close() }
    catch { if case .success = final { final = .failure(error) } }
    session?.invalidateAndCancel()
    value?.resume(with: final)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil); finish(.failure(MikshatFieldError.untrustedSource))
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let http = response as? HTTPURLResponse, http.url == url else {
      completionHandler(.cancel); finish(.failure(MikshatFieldError.untrustedSource)); return
    }
    guard http.statusCode == 200 else {
      completionHandler(.cancel); finish(.failure(MikshatFieldError.httpStatus(http.statusCode))); return
    }
    guard response.expectedContentLength < 0 || response.expectedContentLength == expected else {
      completionHandler(.cancel); finish(.failure(MikshatFieldError.invalidData)); return
    }
    completionHandler(.allow)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    guard let file, continuation != nil, !cancelled else { lock.unlock(); return }
    guard received <= expected - Int64(data.count) else {
      lock.unlock(); finish(.failure(MikshatFieldError.tooLarge)); return
    }
    do { try file.write(contentsOf: data); received += Int64(data.count); lock.unlock() }
    catch { lock.unlock(); finish(.failure(error)) }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error { finish(.failure(error)) }
    else { finish(received == expected ? .success(()) : .failure(MikshatFieldError.invalidData)) }
  }
}
