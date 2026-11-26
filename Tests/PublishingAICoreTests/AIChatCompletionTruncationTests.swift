import Foundation
import PublishingAICore
import XCTest

final class AIChatCompletionTruncationTests: XCTestCase {
  func testOpenAICompletionNormalizesProviderFinishReasons() async throws {
    let cases: [(String, AIChatFinishReason?, Bool)] = [
      (#","finish_reason":" LENGTH ""#, .outputTokenLimit, true),
      (#","finish_reason":"stop""#, .completed, false),
      (#","finish_reason":"function_call""#, .toolCalls, false),
      (#","finish_reason":"content_filter""#, .contentFilter, false),
      (#","finish_reason":"incomplete""#, .other("incomplete"), false),
      (#","finish_reason":"provider_specific""#, .other("provider_specific"), false),
      ("", nil, false),
    ]
    for (reasonField, expectedReason, isTruncated) in cases {
      let transport = TruncationTransport(attempts: [
        .data(#"{"choices":[{"message":{"content":"partial"}\#(reasonField)}]}"#)
      ])
      let result = try await client(transport).complete(
        request: request, config: openAI, apiKey: nil)

      XCTAssertEqual(result.content, "partial")
      XCTAssertEqual(result.finishReason, expectedReason)
      XCTAssertEqual(result.isTruncated, isTruncated)
    }
  }

  func testAnthropicCompletionPreservesContextWindowLimit() async throws {
    let transport = TruncationTransport(attempts: [
      .data(
        """
        {"model":"claude-test","content":[{"type":"text","text":"partial"}],
         "stop_reason":"model_context_window_exceeded","usage":{"input_tokens":5,"output_tokens":3}}
        """)
    ])
    let result = try await client(transport).complete(
      request: request, config: anthropic, apiKey: "fixture-key"
    )

    XCTAssertEqual(result.content, "partial")
    XCTAssertEqual(result.rawModel, "claude-test")
    XCTAssertEqual(result.tokenUsage?.totalTokens, 8)
    XCTAssertEqual(result.finishReason, .contextWindowLimit)
    XCTAssertTrue(result.isTruncated)
  }

  func testBlankCompletionDistinguishesExplicitLimitFromOrdinaryEmptyContent() async throws {
    let cases: [(AIProviderConfig, String?, String, AIChatCompletionClientError)] = [
      (
        openAI, nil,
        #"{"choices":[{"message":{"content":null,"reasoning_content":"hidden"},"finish_reason":"length"}]}"#,
        .outputLimitReachedBeforeContent
      ),
      (
        openAI, nil, #"{"choices":[{"message":{"content":" "},"finish_reason":"stop"}]}"#,
        .emptyContent
      ),
      (
        anthropic, "fixture-key", #"{"content":[],"stop_reason":"max_tokens"}"#,
        .outputLimitReachedBeforeContent
      ),
      (
        anthropic, "fixture-key", #"{"content":[],"stop_reason":"refusal"}"#,
        .emptyContent
      ),
    ]
    for (config, apiKey, body, expectedError) in cases {
      let transport = TruncationTransport(attempts: [.data(body)])
      do {
        _ = try await client(transport).complete(
          request: request, config: config, apiKey: apiKey, purpose: .connectionTest
        )
        XCTFail("Expected an empty-content error")
      } catch let error as AIChatCompletionClientError {
        XCTAssertEqual(error, expectedError)
        XCTAssertFalse(error.isAutomaticallyRetryable)
      }
      let requestCount = await transport.requestCount
      XCTAssertEqual(requestCount, 1)
    }
  }

  func testOpenAIStreamKeepsLengthOnUsageAndDoneUpdates() async throws {
    let transport = TruncationTransport(attempts: [
      .stream(
        [
          #"{"choices":[{"delta":{"content":"partial"},"finish_reason":null}]}"#,
          #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#,
          #"{"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}"#,
          "[DONE]",
        ],
        connectionLost: true
      )
    ])
    let updates = try await collect(
      client(transport).stream(request: request, config: openAI, apiKey: nil)
    )

    XCTAssertEqual(updates.map(\.contentDelta).joined(), "partial")
    XCTAssertNil(updates.first?.finishReason)
    XCTAssertEqual(updates.first(where: \.isFinished)?.finishReason, .outputTokenLimit)
    XCTAssertEqual(
      updates.first(where: { $0.tokenUsage?.totalTokens == 5 })?.finishReason,
      .outputTokenLimit)
    XCTAssertEqual(updates.last?.finishReason, .outputTokenLimit)
    XCTAssertEqual(updates.last?.isTruncated, true)
    XCTAssertEqual(updates.last?.isFinished, true)
  }

  func testOpenAIFinishReasonMatchesTheChoicesReturnedInEachMode() async throws {
    let transport = TruncationTransport(attempts: [
      .data(
        """
        {"choices":[{"message":{"content":"First"},"finish_reason":"stop"},
                    {"message":{"content":"Second"},"finish_reason":"length"}]}
        """),
      .stream([
        """
        {"choices":[{"delta":{"content":"First"},"finish_reason":"stop"},
                    {"delta":{"content":"Second"},"finish_reason":"length"}]}
        """,
        "[DONE]",
      ]),
    ])
    let client = client(transport)
    let result = try await client.complete(request: request, config: openAI, apiKey: nil)
    let updates = try await collect(client.stream(request: request, config: openAI, apiKey: nil))

    XCTAssertEqual(result.content, "First")
    XCTAssertEqual(result.finishReason, .completed)
    XCTAssertEqual(updates.map(\.contentDelta).joined(), "FirstSecond")
    XCTAssertEqual(updates.last?.finishReason, .outputTokenLimit)
  }

  func testDoneOnlyLeavesFinishReasonUnknown() async throws {
    let transport = TruncationTransport(attempts: [.stream(["[DONE]"])])
    let updates = try await collect(
      client(transport).stream(request: request, config: openAI, apiKey: nil)
    )
    XCTAssertEqual(updates, [AIChatStreamUpdate(contentDelta: "", isFinished: true)])
  }

  func testBlankLengthThenConnectionLossNeverReplays() async throws {
    let transport = TruncationTransport(attempts: [
      .stream(
        [#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#],
        connectionLost: true
      )
    ])
    let stream = try await client(transport).stream(
      request: request, config: openAI, apiKey: nil, purpose: .connectionTest
    )
    var updates: [AIChatStreamUpdate] = []
    do {
      for try await update in stream {
        updates.append(update)
      }
      XCTFail("Expected the connection failure after accepted stream metadata")
    } catch let error as AIChatCompletionClientError {
      guard case .acceptedResponseFailure(.networkFailure) = error else {
        return XCTFail("Expected an accepted response failure, got \(error)")
      }
      XCTAssertTrue(error.requiresDuplicateChargeConfirmation)
    }
    XCTAssertEqual(updates.map(\.contentDelta).joined(), "")
    XCTAssertEqual(updates.last?.finishReason, .outputTokenLimit)
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 1)
  }

  func testStopThenConnectionLossNeverContinues() async throws {
    let transport = TruncationTransport(attempts: [
      .stream(
        [#"{"choices":[{"delta":{"content":"finished"},"finish_reason":"stop"}]}"#],
        connectionLost: true
      )
    ])
    let stream = try await client(transport).stream(
      request: request, config: openAI, apiKey: nil
    )
    var updates: [AIChatStreamUpdate] = []
    do {
      for try await update in stream {
        updates.append(update)
      }
      XCTFail("Expected the connection failure before [DONE]")
    } catch let error as AIChatCompletionClientError {
      guard case .partialContentFailure(.networkFailure) = error else {
        return XCTFail("Expected a partial-content network failure, got \(error)")
      }
      XCTAssertTrue(error.requiresDuplicateChargeConfirmation)
    }
    XCTAssertEqual(updates.map(\.contentDelta).joined(), "finished")
    XCTAssertEqual(updates.last?.finishReason, .completed)
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 1)
  }

  func testAnthropicBlankStreamKeepsContextLimitWithoutEndingAtMessageDelta() async throws {
    let transport = TruncationTransport(attempts: [
      .stream(
        [
          #"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}"#,
          #"{"type":"message_delta","delta":{"stop_reason":"model_context_window_exceeded"}}"#,
          #"{"type":"message_delta","delta":{},"usage":{"output_tokens":20}}"#,
          #"{"type":"message_stop"}"#,
        ],
        connectionLost: true
      )
    ])
    let updates = try await collect(
      client(transport).stream(request: request, config: anthropic, apiKey: "fixture-key")
    )

    XCTAssertEqual(updates.map(\.contentDelta).joined(), "")
    XCTAssertEqual(updates.first?.finishReason, .contextWindowLimit)
    XCTAssertEqual(updates.first?.isFinished, false)
    XCTAssertEqual(
      updates.first(where: { $0.tokenUsage?.completionTokens == 20 })?.finishReason,
      .contextWindowLimit)
    XCTAssertEqual(updates.last?.finishReason, .contextWindowLimit)
    XCTAssertEqual(updates.last?.isTruncated, true)
    XCTAssertEqual(updates.last?.isFinished, true)
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 1)
  }

  func testAnthropicLimitDoesNotReplaceMessageStopOrTriggerContinuation() async throws {
    let transport = TruncationTransport(attempts: [
      .stream([
        #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"partial"}}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#,
        "[DONE]",
      ])
    ])
    let stream = try await client(transport).stream(
      request: request, config: anthropic, apiKey: "fixture-key"
    )
    var updates: [AIChatStreamUpdate] = []
    do {
      for try await update in stream {
        updates.append(update)
      }
      XCTFail("Expected native Anthropic streams to require message_stop")
    } catch let error as AIChatCompletionClientError {
      XCTAssertEqual(error, .partialContentFailure(.incompleteStream))
    }
    XCTAssertEqual(updates.last?.finishReason, .outputTokenLimit)
    XCTAssertFalse(updates.contains(where: \.isFinished))
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 1)
  }

  func testCompatibilityFallbackKeepsNonStreamingFinishReason() async throws {
    let transport = TruncationTransport(attempts: [
      .stream([#"{"error":{"message":"stream parameter is not supported"}}"#], status: 400),
      .data(#"{"choices":[{"message":{"content":"partial"},"finish_reason":"length"}]}"#),
    ])
    let updates = try await collect(
      client(transport).stream(
        request: request, config: openAI, apiKey: nil, purpose: .connectionTest
      )
    )

    XCTAssertEqual(
      updates,
      [
        AIChatStreamUpdate(
          contentDelta: "partial", isFinished: true, finishReason: .outputTokenLimit
        )
      ])
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 2)
  }

  func testContinuationPreservesTruncationOnBufferedTail() async throws {
    let transport = TruncationTransport(attempts: [
      .stream([#"{"choices":[{"delta":{"content":"Writing ends here."}}]}"#]),
      .stream([#"{"choices":[{"delta":{"content":"Wri"},"finish_reason":"length"}]}"#, "[DONE]"]),
    ])
    let updates = try await collect(
      client(transport).stream(request: request, config: openAI, apiKey: nil)
    )

    XCTAssertEqual(updates.map(\.contentDelta).joined(), "Writing ends here.Wri")
    XCTAssertEqual(updates.first(where: \.isFinished)?.finishReason, .outputTokenLimit)
    XCTAssertEqual(updates.last?.contentDelta, "Wri")
    XCTAssertEqual(updates.last?.finishReason, .outputTokenLimit)
    let requestCount = await transport.requestCount
    XCTAssertEqual(requestCount, 2)
  }

  func testTerminalMarkerCancelsOpenLineReader() async throws {
    let transport = OpenTruncationStreamTransport()
    let updates = try await collect(
      AIChatCompletionClient(
        transport: transport,
        networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(firstByteTimeout: 1, resourceTimeout: 2)
      ).stream(request: request, config: openAI, apiKey: nil)
    )
    XCTAssertEqual(updates, [AIChatStreamUpdate(contentDelta: "", isFinished: true)])
    let finished = await transport.readerTermination.first { _ in true }
    XCTAssertEqual(finished, true)
  }

  private var request: AIChatCompletionRequest {
    AIChatCompletionRequest(
      model: "fixture-model",
      messages: [
        AIChatMessage(role: "user", content: "Write a paragraph.")
      ])
  }

  private var openAI: AIProviderConfig {
    var config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.com/v1",
      model: request.model,
      requiresAPIKey: false
    )
    let now = Date()
    config.capabilityProbeEvidence = [
      .streamingResponse: AIProviderCapabilityProbeEvidence(
        key: AIProviderCapabilityCacheKey(config: config),
        capability: .streamingResponse,
        outcome: .supported,
        observedAt: now,
        expiresAt: now.addingTimeInterval(60)
      )
    ]
    return config
  }

  private var anthropic: AIProviderConfig {
    AIProviderConfig(
      preset: .anthropic,
      baseURL: "https://api.anthropic.com/v1",
      model: request.model,
      requiresAPIKey: true
    )
  }

  private func client(_ transport: TruncationTransport) -> AIChatCompletionClient {
    AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        firstByteTimeout: 5, resourceTimeout: 10, automaticRetryBaseDelay: 0
      )
    )
  }

  private func collect(
    _ stream: AsyncThrowingStream<AIChatStreamUpdate, Error>
  ) async throws -> [AIChatStreamUpdate] {
    var updates: [AIChatStreamUpdate] = []
    for try await update in stream {
      updates.append(update)
    }
    return updates
  }
}

private struct OpenTruncationStreamTransport: AIChatStreamingTransport {
  let readerTermination: AsyncStream<Bool>
  private let termination: AsyncStream<Bool>.Continuation

  init() {
    (readerTermination, termination) = AsyncStream<Bool>.makeStream()
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    throw URLError(.badServerResponse)
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    let response = try XCTUnwrap(
      HTTPURLResponse(
        url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil
      )
    )
    let lines = AsyncThrowingStream<String, Error> { continuation in
      let producer = Task {
        continuation.yield("data: [DONE]")
        continuation.yield("")
        do {
          try await Task.sleep(for: .seconds(3))
          termination.yield(false)
          continuation.finish()
        } catch {
          termination.yield(true)
        }
        termination.finish()
      }
      continuation.onTermination = { _ in producer.cancel() }
    }
    return (lines, response)
  }
}

private actor TruncationTransport: AIChatStreamingTransport {
  enum Attempt: Sendable {
    case data(String)
    case stream([String], status: Int = 200, connectionLost: Bool = false)
  }

  private var attempts: [Attempt]
  private(set) var requestCount = 0

  init(attempts: [Attempt]) {
    self.attempts = attempts
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    guard case .data(let body) = try nextAttempt() else {
      throw URLError(.badServerResponse)
    }
    return (Data(body.utf8), try response(for: request, status: 200))
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    guard case .stream(let events, let status, let connectionLost) = try nextAttempt() else {
      throw URLError(.badServerResponse)
    }
    let lines = AsyncThrowingStream<String, Error> { continuation in
      for event in events {
        continuation.yield(status == 200 ? "data: \(event)" : event)
        continuation.yield("")
      }
      if connectionLost {
        continuation.finish(throwing: URLError(.networkConnectionLost))
      } else {
        continuation.finish()
      }
    }
    return (lines, try response(for: request, status: status))
  }

  private func nextAttempt() throws -> Attempt {
    requestCount += 1
    guard !attempts.isEmpty else { throw URLError(.badServerResponse) }
    return attempts.removeFirst()
  }

  private func response(for request: URLRequest, status: Int) throws -> HTTPURLResponse {
    try XCTUnwrap(
      HTTPURLResponse(
        url: try XCTUnwrap(request.url),
        statusCode: status,
        httpVersion: nil,
        headerFields: nil
      )
    )
  }
}
