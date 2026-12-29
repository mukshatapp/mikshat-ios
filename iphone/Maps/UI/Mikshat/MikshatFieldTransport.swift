import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// No credentials, cookies, redirects or location logging. Bound the body while receiving it.
final class MikshatFieldRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let maximum: Int
  private let url: URL
  private let mimeTypes: Set<String>
  private var continuation: CheckedContinuation<Data, Error>?
  private var session: URLSession?
  private var body = Data()
  private var cancelled = false

  private init(url: URL, maximum: Int, mimeTypes: Set<String>) {
    self.url = url; self.maximum = maximum; self.mimeTypes = mimeTypes
  }

  static func load(_ url: URL, maximum: Int, mimeTypes: Set<String>, timeout: TimeInterval = 20) async throws -> Data {
    guard url.scheme == "https", url.user == nil, url.password == nil, maximum > 0 else {
      throw MikshatFieldError.untrustedSource
    }
    let loader = MikshatFieldRequest(url: url, maximum: maximum, mimeTypes: mimeTypes)
    return try await withTaskCancellationHandler(operation: {
      try await withCheckedThrowingContinuation { loader.start($0, timeout: timeout) }
    }, onCancel: { loader.cancel() })
  }

  private func start(_ value: CheckedContinuation<Data, Error>, timeout: TimeInterval) {
    lock.lock()
    guard !cancelled else { lock.unlock(); value.resume(throwing: CancellationError()); return }
    continuation = value
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil
    configuration.timeoutIntervalForRequest = timeout; configuration.timeoutIntervalForResource = timeout + 5
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    self.session = session
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    request.setValue(mimeTypes.sorted().joined(separator: ", "), forHTTPHeaderField: "Accept")
    let task = session.dataTask(with: request)
    lock.unlock()
    task.resume()
  }

  private func cancel() {
    lock.lock(); cancelled = true; lock.unlock()
    finish(.failure(CancellationError()))
  }

  private func finish(_ result: Result<Data, Error>) {
    lock.lock()
    let continuation = self.continuation, session = self.session
    self.continuation = nil; self.session = nil
    lock.unlock()
    session?.invalidateAndCancel()
    continuation?.resume(with: result)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
    finish(.failure(MikshatFieldError.untrustedSource))
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                  completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    guard let http = response as? HTTPURLResponse, http.url == url else {
      completionHandler(.cancel); finish(.failure(MikshatFieldError.untrustedSource)); return
    }
    guard http.statusCode == 200 else {
      completionHandler(.cancel)
      if http.statusCode == 429 || http.statusCode == 503 {
        let deadline = MikshatOpenMeteoClient.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: Date())
          ?? Date().addingTimeInterval(60)
        finish(.failure(MikshatFieldError.rateLimited(until: deadline)))
      } else { finish(.failure(MikshatFieldError.httpStatus(http.statusCode))) }
      return
    }
    guard response.expectedContentLength <= Int64(maximum),
          response.mimeType.map({ mimeTypes.contains($0.lowercased()) }) == true else {
      completionHandler(.cancel); finish(.failure(MikshatFieldError.tooLarge)); return
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard body.count <= maximum - data.count else { finish(.failure(MikshatFieldError.tooLarge)); return }
    body.append(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error { finish(.failure(error)) } else { finish(.success(body)) }
  }
}

enum MikshatHijriSynchronization {
  static func decode(_ data: Data, requestedDate: String) throws -> MikshatHijriDate {
    guard data.count <= 65_536,
          let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          root["code"] as? Int == 200, let payload = root["data"] as? [String: Any],
          let gregorian = payload["gregorian"] as? [String: Any], gregorian["date"] as? String == requestedDate,
          let hijri = payload["hijri"] as? [String: Any], hijri["method"] as? String == "UAQ",
          let month = hijri["month"] as? [String: Any], let monthNumber = month["number"] as? Int,
          let y = hijri["year"] as? String, let year = Int(y),
          let d = hijri["day"] as? String, let day = Int(d) else { throw MikshatFieldError.invalidData }
    let value = MikshatHijriDate(year: year, month: monthNumber, day: day)
    guard value.isValid else { throw MikshatFieldError.invalidData }
    return value
  }

  static func fetch(date: String) async throws -> MikshatHijriDate {
    let parts = date.split(separator: "-").compactMap { Int($0) }
    guard date.range(of: #"^\d{2}-\d{2}-\d{4}$"#, options: .regularExpression) != nil,
          parts.count == 3, MikshatUmmAlQuraCalendar.epochDay(year: parts[2], month: parts[1], day: parts[0]) != nil,
          let url = URL(string: "https://api.aladhan.com/v1/gToH/\(date)?calendarMethod=UAQ") else {
      throw MikshatFieldError.invalidData
    }
    return try decode(await MikshatFieldRequest.load(url, maximum: 65_536, mimeTypes: ["application/json"], timeout: 10),
                      requestedDate: date)
  }
}
