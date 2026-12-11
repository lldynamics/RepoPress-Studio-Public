import Foundation
public struct DeploymentStatusService: Sendable {
  let transport: RemoteRepositoryHTTPTransport
  let decoder: DeploymentStatusJSONDecoder

  public init(
    transport: RemoteRepositoryHTTPTransport? = nil,
    decoder: JSONDecoder = JSONDecoder()
  ) {
    self.transport =
      transport
      ?? URLSessionRemoteRepositoryHTTPTransport(makeSession: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(
          configuration: configuration, delegate: DeploymentStatusRedirectDelegate(),
          delegateQueue: nil)
      })
    self.decoder = DeploymentStatusJSONDecoder(decoder)
  }

}

private final class DeploymentStatusRedirectDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    guard let origin = task.originalRequest?.url, let destination = request.url,
      let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = origin.host?.lowercased(), host == destination.host?.lowercased(),
      destination.scheme?.lowercased() == scheme,
      (origin.port ?? (scheme == "https" ? 443 : 80))
        == (destination.port ?? (scheme == "https" ? 443 : 80)),
      destination.user == nil, destination.password == nil
    else { return completionHandler(nil) }
    completionHandler(request)
  }
}

final class DeploymentStatusJSONDecoder: @unchecked Sendable {
  private let lock = NSLock()
  private let decoder: JSONDecoder

  init(_ decoder: JSONDecoder) {
    self.decoder = decoder
  }

  func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
    lock.lock()
    defer { lock.unlock() }
    return try decoder.decode(type, from: data)
  }
}
