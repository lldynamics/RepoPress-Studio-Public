import Foundation
import PublishingCoreSupport
import os

/// Synchronous transport seam for local loopback embedding calls so unit tests
/// remain strictly offline and deterministic.
public protocol LocalLoopbackEmbeddingTransport: Sendable {
  func send(request: URLRequest, timeout: TimeInterval) -> (Data, HTTPURLResponse)?
}

/// Default `URLSession` transport restricted to loopback endpoints with a short timeout.
public struct URLSessionLocalLoopbackEmbeddingTransport: LocalLoopbackEmbeddingTransport {
  public init() {}

  public func send(request: URLRequest, timeout: TimeInterval) -> (Data, HTTPURLResponse)? {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = timeout
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    let delegate = LoopbackRedirectAndSizeDelegate(
      maximumBytes: LocalLoopbackEmbeddingProvider.maximumResponseBytes
    )
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    let semaphore = DispatchSemaphore(value: 0)
    delegate.onFinish = { semaphore.signal() }
    let task = session.dataTask(with: request)
    task.resume()
    let waitResult = semaphore.wait(timeout: .now() + timeout + 0.5)
    if waitResult == .timedOut {
      task.cancel()
      return nil
    }
    return delegate.result()
  }
}

private final class LoopbackRedirectAndSizeDelegate: NSObject, URLSessionTaskDelegate,
  URLSessionDataDelegate
{
  private struct State {
    var response: HTTPURLResponse?
    var data = Data()
    var exceededLimit = false
    var failed = false
    var onFinish: (@Sendable () -> Void)?
  }

  private let maximumBytes: Int
  private let state: OSAllocatedUnfairLock<State>

  var onFinish: (@Sendable () -> Void)? {
    get { state.withLock { $0.onFinish } }
    set { state.withLock { $0.onFinish = newValue } }
  }

  init(maximumBytes: Int) {
    self.maximumBytes = maximumBytes
    self.state = OSAllocatedUnfairLock(initialState: State())
  }

  func result() -> (Data, HTTPURLResponse)? {
    state.withLock { s in
      guard !s.failed, !s.exceededLimit, let response = s.response else { return nil }
      return (s.data, response)
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      state.withLock { $0.failed = true }
      completionHandler(.cancel)
      return
    }
    if response.expectedContentLength > Int64(maximumBytes) {
      state.withLock { $0.exceededLimit = true }
      completionHandler(.cancel)
      return
    }
    state.withLock { $0.response = http }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let overLimit = state.withLock { s -> Bool in
      if s.data.count + data.count > maximumBytes {
        s.exceededLimit = true
        return true
      }
      s.data.append(data)
      return false
    }
    if overLimit { dataTask.cancel() }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let callback = state.withLock { s -> (@Sendable () -> Void)? in
      if error != nil { s.failed = true }
      let cb = s.onFinish
      s.onFinish = nil
      return cb
    }
    callback?()
  }
}

/// Calls a verified strict-loopback (`127.0.0.1` / `localhost` / `::1`)
/// OpenAI-compatible `/v1/embeddings` endpoint (Ollama, LM Studio, MLX, vLLM).
/// Never contacts non-loopback hosts.
public final class LocalLoopbackEmbeddingProvider: KnowledgeSemanticEmbeddingProvider, Sendable {
  public static let maximumResponseBytes = 4 * 1_024 * 1_024
  public static let defaultTimeout: TimeInterval = 5.0

  public let endpointURL: URL
  public let modelName: String
  public let timeout: TimeInterval
  package let descriptor: KnowledgeSemanticEmbeddingDescriptor
  private let transport: any LocalLoopbackEmbeddingTransport

  public init?(
    baseURLString: String,
    modelName: String,
    dimension: Int = 768,
    minimumSimilarity: Double = 0.35,
    maximumTokenCount: Int = 512,
    queryInstruction: String? = nil,
    timeout: TimeInterval = LocalLoopbackEmbeddingProvider.defaultTimeout,
    transport: any LocalLoopbackEmbeddingTransport = URLSessionLocalLoopbackEmbeddingTransport()
  ) {
    let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedModel.isEmpty,
      let resolvedURL = Self.embeddingsEndpointURL(from: baseURLString)
    else { return nil }

    self.endpointURL = resolvedURL
    self.modelName = trimmedModel
    self.timeout = min(max(timeout, 0.5), 30.0)
    self.transport = transport
    let cleanInstruction = queryInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
    let instructionValue = cleanInstruction?.isEmpty == true ? nil : cleanInstruction
    self.descriptor = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "local-loopback-\(Self.sanitizedIdentifier(trimmedModel))",
      dimension: max(1, dimension),
      minimumSimilarity: min(max(minimumSimilarity, 0.05), 0.95),
      maximumTokenCount: max(32, maximumTokenCount),
      weightsVersion: "loopback-v1",
      artifactDigest: resolvedURL.absoluteString,
      preprocessingVersion: "utf8-trim-v1",
      poolingVersion: "server-v1",
      normalizationVersion: "l2-v1",
      precisionVersion: "float32-v1",
      availability: .available,
      queryInstruction: instructionValue
    )
  }

  public static func embeddingsEndpointURL(from rawBaseURL: String) -> URL? {
    let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      var components = URLComponents(string: trimmed),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      components.user == nil,
      components.password == nil,
      components.fragment == nil,
      let host = components.host?.lowercased(),
      isStrictLoopbackHost(host)
    else { return nil }

    let existingPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if existingPath.hasSuffix("embeddings") {
      components.path = "/" + existingPath
    } else if existingPath.hasSuffix("v1") {
      components.path = "/" + existingPath + "/embeddings"
    } else if existingPath.isEmpty {
      components.path = "/v1/embeddings"
    } else {
      components.path = "/" + existingPath + "/v1/embeddings"
    }
    return components.url
  }

  public static func isStrictLoopbackHost(_ host: String) -> Bool {
    let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if normalized == "localhost" || normalized == "::1" || normalized == "0:0:0:0:0:0:0:1" {
      return true
    }
    let octets = normalized.split(separator: ".")
    if octets.count == 4, octets[0] == "127",
      octets.allSatisfy({ UInt8($0) != nil })
    {
      return true
    }
    return false
  }

  package func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
    guard !Task.isCancelled else { return nil }
    let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let preparedText: String
    if input.role == .query, let instruction = descriptor.queryInstruction {
      let separator = instruction.hasSuffix(" ") || instruction.hasSuffix("\n") ? "" : " "
      preparedText = instruction + separator + trimmed
    } else {
      preparedText = trimmed
    }

    let cappedText = String(preparedText.prefix(descriptor.maximumTokenCount * 6))
    let bodyPayload = RequestPayload(model: modelName, input: cappedText)
    let encodedBody: Data
    do {
      encodedBody = try JSONEncoder().encode(bodyPayload)
    } catch {
      return nil
    }

    var request = URLRequest(url: endpointURL)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = encodedBody

    guard let (data, response) = transport.send(request: request, timeout: timeout),
      (200..<300).contains(response.statusCode),
      data.count <= Self.maximumResponseBytes
    else { return nil }

    let decoded: ResponsePayload
    do {
      decoded = try JSONDecoder().decode(ResponsePayload.self, from: data)
    } catch {
      return nil
    }

    guard let values = decoded.data.first?.embedding,
      !values.isEmpty,
      values.allSatisfy(\.isFinite)
    else { return nil }

    let vector = KnowledgeSemanticVector(
      modelIdentifier: descriptor.modelIdentifier,
      values: values,
      minimumSimilarity: descriptor.minimumSimilarity,
      encodingVersion: descriptor.encodingVersion
    )
    return vector.isEmpty ? nil : vector
  }

  private static func sanitizedIdentifier(_ raw: String) -> String {
    let lowered = raw.lowercased()
    var result = ""
    for scalar in lowered.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
        result.unicodeScalars.append(scalar)
      } else {
        result.append("-")
      }
    }
    return result.isEmpty ? "model" : result
  }

  private struct RequestPayload: Encodable {
    let model: String
    let input: String
  }

  private struct ResponsePayload: Decodable {
    struct Entry: Decodable {
      let embedding: [Float]
    }
    let data: [Entry]
  }
}
