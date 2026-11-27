import Foundation
import os

struct URLSessionRSSExternalSyncTransport: RSSExternalSyncTransport {
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 30
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    let handle = RSSExternalSyncTransactionHandle(
      originalURL: request.url,
      maximumBytes: RSSExternalSyncService.maximumResponseByteCount
    )
    let delegate = RSSExternalSyncSessionDelegate(handle: handle)
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let task = session.dataTask(with: request)
        let cancelNow = handle.start(task: task, continuation: continuation)
        task.resume()
        if cancelNow { handle.cancel() }
      }
    } onCancel: {
      handle.cancel()
    }
  }
}

private final class RSSExternalSyncTransactionHandle: Sendable {
  struct State: Sendable {
    var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    var task: URLSessionDataTask?
    var response: URLResponse?
    var data = Data()
    var customError: Error?
  }

  let originalURL: URL?
  let maximumBytes: Int
  let state = OSAllocatedUnfairLock<State>(initialState: State())

  init(originalURL: URL?, maximumBytes: Int) {
    self.originalURL = originalURL
    self.maximumBytes = maximumBytes
  }

  func start(
    task: URLSessionDataTask,
    continuation: CheckedContinuation<(Data, URLResponse), Error>
  ) -> Bool {
    state.withLock { s in
      s.continuation = continuation
      s.task = task
      return Task.isCancelled
    }
  }

  func cancel() {
    let task = state.withLock { s -> URLSessionDataTask? in
      if s.customError == nil { s.customError = CancellationError() }
      return s.task
    }
    task?.cancel()
  }

  func validateRedirect(_ request: URLRequest) -> URLRequest? {
    guard let redirectURL = request.url else { return nil }
    let sameOrigin =
      originalURL?.scheme?.lowercased() == redirectURL.scheme?.lowercased()
      && originalURL?.host?.lowercased() == redirectURL.host?.lowercased()
      && originalURL?.port == redirectURL.port
    guard !sameOrigin else { return request }
    guard redirectURL.scheme?.lowercased() == "https" else {
      state.withLock {
        if $0.customError == nil { $0.customError = RSSExternalSyncError.invalidServerURL }
      }
      return nil
    }
    do {
      _ = try RSSNetworkURLPolicy.validatedURL(redirectURL, allowsPrivateNetworkAccess: false)
    } catch {
      state.withLock { if $0.customError == nil { $0.customError = error } }
      return nil
    }
    var stripped = request
    stripped.setValue(nil, forHTTPHeaderField: "X-Auth-Token")
    stripped.setValue(nil, forHTTPHeaderField: "Authorization")
    stripped.setValue(nil, forHTTPHeaderField: "Cookie")
    return stripped
  }

  func receiveResponse(_ response: URLResponse) -> URLSession.ResponseDisposition {
    if response.expectedContentLength > Int64(maximumBytes) {
      state.withLock { $0.customError = RSSExternalSyncError.responseTooLarge }
      return .cancel
    }
    state.withLock { $0.response = response }
    return .allow
  }

  func appendData(_ data: Data) -> Bool {
    state.withLock { s in
      if s.data.count + data.count > maximumBytes {
        s.customError = RSSExternalSyncError.responseTooLarge
        return true
      }
      s.data.append(data)
      return false
    }
  }

  func finish(error: Error?) {
    let result = state.withLock {
      s -> (CheckedContinuation<(Data, URLResponse), Error>?, Error?, Data, URLResponse?) in
      let continuation = s.continuation
      s.continuation = nil
      return (continuation, s.customError, s.data, s.response)
    }
    guard let continuation = result.0 else { return }
    if let customError = result.1 {
      continuation.resume(throwing: customError)
    } else if let error {
      continuation.resume(throwing: error)
    } else if let response = result.3 {
      continuation.resume(returning: (result.2, response))
    } else {
      continuation.resume(throwing: RSSExternalSyncError.invalidPayload)
    }
  }
}

private final class RSSExternalSyncSessionDelegate: NSObject, URLSessionTaskDelegate,
  URLSessionDataDelegate
{
  private let handle: RSSExternalSyncTransactionHandle

  init(handle: RSSExternalSyncTransactionHandle) {
    self.handle = handle
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(handle.validateRedirect(request))
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    completionHandler(handle.receiveResponse(response))
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    if handle.appendData(data) { dataTask.cancel() }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    handle.finish(error: error)
  }
}
