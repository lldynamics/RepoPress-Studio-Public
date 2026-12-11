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
  private static let sharedSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpMaximumConnectionsPerHost = 4
    return URLSession(configuration: config)
  }()

  public init() {}

  public func send(request: URLRequest, timeout: TimeInterval) -> (Data, HTTPURLResponse)? {
    let delegate = LoopbackRedirectAndSizeDelegate(
      maximumBytes: LocalLoopbackEmbeddingProvider.maximumResponseBytes
    )
    let semaphore = DispatchSemaphore(value: 0)
    delegate.onFinish = { semaphore.signal() }
    var timedRequest = request
    timedRequest.timeoutInterval = timeout
    let task = Self.sharedSession.dataTask(with: timedRequest)
    task.delegate = delegate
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
  private struct CircuitBreakerState {
    var consecutiveFailures = 0
    var openUntil: Date?
  }

  public static let maximumResponseBytes = 4 * 1_024 * 1_024
  public static let defaultTimeout: TimeInterval = 5.0
  public static let defaultCircuitBreakerCooldown: TimeInterval = 30.0
  private static let circuitBreakerFailureThreshold = 3

  public let endpointURL: URL
  public let modelName: String
  public let timeout: TimeInterval
  private let circuitBreakerCooldown: TimeInterval
  private let circuitBreaker = OSAllocatedUnfairLock<CircuitBreakerState>(
    initialState: CircuitBreakerState()
  )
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
    circuitBreakerCooldown: TimeInterval =
      LocalLoopbackEmbeddingProvider.defaultCircuitBreakerCooldown,
    transport: any LocalLoopbackEmbeddingTransport = URLSessionLocalLoopbackEmbeddingTransport()
  ) {
    let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedModel.isEmpty,
      let resolvedURL = Self.embeddingsEndpointURL(from: baseURLString)
    else { return nil }

    self.endpointURL = resolvedURL
    self.modelName = trimmedModel
    self.timeout = min(max(timeout, 0.5), 30.0)
    self.circuitBreakerCooldown = max(0, circuitBreakerCooldown)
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
    guard !Task.isCancelled, !isCircuitOpen(),
      let cappedText = preparedInputText(for: input)
    else { return nil }

    guard
      let decoded = sendEmbeddingRequest(
        payload: RequestPayload(model: modelName, input: cappedText)),
      let values = decoded.data.first?.embedding
    else { return nil }
    return validatedVector(from: values)
  }

  package func vectors(for inputs: [KnowledgeSemanticEmbeddingInput]) -> [KnowledgeSemanticVector?]
  {
    guard !inputs.isEmpty, !Task.isCancelled else { return [] }
    if inputs.count == 1 { return [vector(for: inputs[0])] }
    guard !isCircuitOpen() else {
      return Array(repeating: nil, count: inputs.count)
    }

    var results: [KnowledgeSemanticVector?] = Array(repeating: nil, count: inputs.count)
    var activeIndices: [Int] = []
    var activeTexts: [String] = []
    activeIndices.reserveCapacity(inputs.count)
    activeTexts.reserveCapacity(inputs.count)
    for (idx, input) in inputs.enumerated() {
      if let prepared = preparedInputText(for: input) {
        activeIndices.append(idx)
        activeTexts.append(prepared)
      }
    }
    guard !activeTexts.isEmpty else { return results }

    if let decoded = sendEmbeddingRequest(
      payload: BatchRequestPayload(model: modelName, input: activeTexts)
    ),
      decoded.data.count == activeTexts.count
    {
      var mappedCount = 0
      for (offset, entry) in decoded.data.enumerated() {
        let localIndex = entry.index ?? offset
        guard localIndex >= 0, localIndex < activeIndices.count,
          let vector = validatedVector(from: entry.embedding)
        else { continue }
        results[activeIndices[localIndex]] = vector
        mappedCount += 1
      }
      if mappedCount == activeTexts.count {
        return results
      }
    }

    guard !isCircuitOpen() else { return results }
    for (idx, input) in inputs.enumerated() {
      guard !Task.isCancelled, !isCircuitOpen() else { break }
      results[idx] = vector(for: input)
    }
    return results
  }

  private func preparedInputText(for input: KnowledgeSemanticEmbeddingInput) -> String? {
    let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let preparedText: String
    if input.role == .query, let instruction = descriptor.queryInstruction {
      let separator = instruction.hasSuffix(" ") || instruction.hasSuffix("\n") ? "" : " "
      preparedText = instruction + separator + trimmed
    } else {
      preparedText = trimmed
    }
    return String(preparedText.prefix(descriptor.maximumTokenCount * 6))
  }

  private func sendEmbeddingRequest<Payload: Encodable>(payload: Payload) -> ResponsePayload? {
    let encodedBody: Data
    do {
      encodedBody = try JSONEncoder().encode(payload)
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
    else {
      recordCircuitFailure()
      return nil
    }

    do {
      let decoded = try JSONDecoder().decode(ResponsePayload.self, from: data)
      recordCircuitSuccess()
      return decoded
    } catch {
      recordCircuitFailure()
      return nil
    }
  }

  private func validatedVector(from values: [Float]) -> KnowledgeSemanticVector? {
    guard !values.isEmpty, values.allSatisfy(\.isFinite) else { return nil }
    let vector = KnowledgeSemanticVector(
      modelIdentifier: descriptor.modelIdentifier,
      values: values,
      minimumSimilarity: descriptor.minimumSimilarity,
      encodingVersion: descriptor.encodingVersion
    )
    return vector.isEmpty ? nil : vector
  }

  private func isCircuitOpen() -> Bool {
    guard circuitBreakerCooldown > 0 else { return false }
    let now = Date()
    return circuitBreaker.withLock { state in
      guard let openUntil = state.openUntil else { return false }
      if now >= openUntil {
        state.openUntil = nil
        state.consecutiveFailures = 0
        return false
      }
      return true
    }
  }

  private func recordCircuitSuccess() {
    circuitBreaker.withLock { state in
      state.consecutiveFailures = 0
      state.openUntil = nil
    }
  }

  private func recordCircuitFailure() {
    guard circuitBreakerCooldown > 0 else { return }
    let now = Date()
    circuitBreaker.withLock { state in
      state.consecutiveFailures += 1
      if state.consecutiveFailures >= Self.circuitBreakerFailureThreshold {
        state.openUntil = now.addingTimeInterval(circuitBreakerCooldown)
      }
    }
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

  private struct BatchRequestPayload: Encodable {
    let model: String
    let input: [String]
  }

  private struct ResponsePayload: Decodable {
    struct Entry: Decodable {
      let index: Int?
      let embedding: [Float]
    }
    let data: [Entry]
  }
}
