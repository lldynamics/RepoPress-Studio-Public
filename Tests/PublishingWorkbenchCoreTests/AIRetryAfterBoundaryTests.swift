import Foundation
import XCTest

@testable import PublishingAICore

final class AIRetryAfterBoundaryTests: XCTestCase {
  func testHugeChatHeaderIsRecoverable() async throws {
    let error = try await chatFailure(header: "1e300")
    let description = error.localizedDescription
    XCTAssertTrue(description.contains("HTTP 429"))
    XCTAssertTrue(description.contains("busy"))
    XCTAssertNil(error.retryAfterSeconds)
    XCTAssertTrue(error.supportsManualRetry)
    XCTAssertFalse(error.requiresDuplicateChargeConfirmation)
  }

  func testHugeDiscoveryHeaderIsRecoverable() async throws {
    let error = try await discoveryFailure(header: "1e300")
    let description = error.localizedDescription
    XCTAssertTrue(description.contains("HTTP 429"))
    XCTAssertTrue(description.contains("busy"))
    XCTAssertEqual(description, discoveryError(nil).localizedDescription)
  }

  func testOrdinaryRetryHintsRemainSupported() {
    for (header, expected) in [("0", 0.0), ("0.25", 0.25), (" 12 \n", 12.0)] {
      XCTAssertEqual(AIChatCompletionClient.retryAfterInterval(from: header), expected)
      let error = chatError(expected)
      XCTAssertEqual(error.retryAfterSeconds, expected)
      XCTAssertNotEqual(error.localizedDescription, chatError(nil).localizedDescription)
      XCTAssertNotEqual(
        discoveryError(expected).localizedDescription, discoveryError(nil).localizedDescription)
    }
  }

  func testHTTPDateAndPastDateRemainSupported() {
    let now = Date(timeIntervalSince1970: 784_111_777)
    let header = "Sun, 06 Nov 1994 08:49:47 GMT"
    XCTAssertEqual(AIChatCompletionClient.retryAfterInterval(from: header, now: now), 10)
    XCTAssertEqual(
      AIChatCompletionClient.retryAfterInterval(from: header, now: now.addingTimeInterval(20)), 0)
  }

  func testMalformedAndNegativeHeadersRemainAbsent() {
    for header in ["", "  ", "nonsense", "-1", "-infinity", "NaN"] {
      XCTAssertNil(AIChatCompletionClient.retryAfterInterval(from: header), header)
    }
    XCTAssertNil(AIChatCompletionClient.retryAfterInterval(from: nil))
  }

  func testFarFutureHTTPDateDoesNotBecomeRetryStateOrAutomaticReplay() throws {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
    let header = formatter.string(from: Date(timeIntervalSince1970: 32_503_680_000))
    let raw = try XCTUnwrap(
      AIChatCompletionClient.retryAfterInterval(from: header, now: Date(timeIntervalSince1970: 0)))
    XCTAssertGreaterThan(raw, Double(Int32.max))
    let error = chatError(raw)
    XCTAssertNil(error.retryAfterSeconds)
    XCTAssertEqual(error.localizedDescription, chatError(nil).localizedDescription)
    XCTAssertEqual(
      discoveryError(raw).localizedDescription, discoveryError(nil).localizedDescription)
    let client = AIChatCompletionClient(
      transport: RecordingAIChatTransport(data: Data(), statusCode: 429),
      networkRecoveryPolicy: policy(maximumDelay: .infinity))
    XCTAssertFalse(client.shouldAutomaticallyRetry(error, completedRetryCount: 0))
  }

  func testDirectChatErrorsOmitUnusableHintsAndMetadata() {
    for seconds in unusableDurations {
      let error = chatError(seconds)
      XCTAssertEqual(error.localizedDescription, chatError(nil).localizedDescription)
      XCTAssertNil(error.retryAfterSeconds)
      XCTAssertNil(error.retryAfterSeconds.map { Date().addingTimeInterval($0) })
      XCTAssertTrue(error.supportsManualRetry)
      XCTAssertFalse(error.requiresDuplicateChargeConfirmation)
    }
  }

  func testDirectDiscoveryErrorsOmitUnusableHints() {
    for seconds in unusableDurations {
      XCTAssertEqual(
        discoveryError(seconds).localizedDescription, discoveryError(nil).localizedDescription)
    }
  }

  func testWrappedErrorsNeverExposeUnusableDateMetadata() {
    for seconds in unusableDurations {
      let underlying = chatError(seconds)
      for error in [
        AIChatCompletionClientError.acceptedResponseFailure(underlying),
        .partialContentFailure(underlying),
      ] {
        XCTAssertFalse(error.localizedDescription.isEmpty)
        XCTAssertNil(error.retryAfterSeconds)
        XCTAssertNil(error.retryAfterSeconds.map { Date().addingTimeInterval($0) })
        XCTAssertTrue(error.requiresDuplicateChargeConfirmation)
        XCTAssertTrue(error.supportsManualRetry)
      }
    }
  }

  func testTimeoutDescriptionsAreTotalForPathologicalDurations() {
    for seconds in unusableDurations + [0, 0.25, Double(Int32.max)] {
      XCTAssertFalse(
        AIChatCompletionClientError.firstByteTimedOut(seconds).localizedDescription.isEmpty)
      XCTAssertFalse(
        AIChatCompletionClientError.resourceTimedOut(seconds).localizedDescription.isEmpty)
    }
  }

  func testInt32DisplayBoundaryRemainsUsable() {
    let maximum = Double(Int32.max)
    let formattedMaximum = String(format: "%d", locale: .autoupdatingCurrent, Int32.max)
    for seconds in [maximum - 0.25, maximum] {
      let error = chatError(seconds)
      XCTAssertEqual(error.retryAfterSeconds, seconds)
      XCTAssertTrue(
        error.localizedDescription.contains(formattedMaximum), error.localizedDescription)
      XCTAssertTrue(
        discoveryError(seconds).localizedDescription.contains(formattedMaximum),
        discoveryError(seconds).localizedDescription)
    }
    XCTAssertEqual(chatError(maximum + 1).localizedDescription, chatError(nil).localizedDescription)
  }

  func testUnusableRawHintsCannotBecomeAutomaticReplayEvenWithPermissivePolicy() {
    let client = AIChatCompletionClient(
      transport: RecordingAIChatTransport(data: Data(), statusCode: 429),
      networkRecoveryPolicy: policy(maximumDelay: .infinity)
    )
    XCTAssertTrue(client.shouldAutomaticallyRetry(chatError(nil), completedRetryCount: 0))
    for seconds in unusableDurations {
      XCTAssertFalse(client.shouldAutomaticallyRetry(chatError(seconds), completedRetryCount: 0))
    }
  }

  func testValidAutomaticRetryThresholdAndCountRemainUnchanged() {
    let client = AIChatCompletionClient(
      transport: RecordingAIChatTransport(data: Data(), statusCode: 429),
      networkRecoveryPolicy: policy(maximumDelay: 5)
    )
    XCTAssertTrue(client.shouldAutomaticallyRetry(chatError(0), completedRetryCount: 0))
    XCTAssertTrue(client.shouldAutomaticallyRetry(chatError(5), completedRetryCount: 0))
    XCTAssertFalse(client.shouldAutomaticallyRetry(chatError(5.1), completedRetryCount: 0))
    XCTAssertFalse(client.shouldAutomaticallyRetry(chatError(0), completedRetryCount: 2))
    XCTAssertEqual(client.automaticRetryDelay(for: chatError(0.25), completedRetryCount: 0), 0.25)
  }

  func testUnsafeCompleteHeadersDoNotReplayWithRecoveryEnabled() async throws {
    for header in ["1e300", "+infinity", "1e9999", "2147483648"] {
      let transport = RecordingAIChatTransport(
        data: Data("busy".utf8), statusCode: 429, headerFields: ["Retry-After": header])
      let client = AIChatCompletionClient(transport: transport, networkRecoveryPolicy: policy())
      let error = try await completeFailure(client: client)
      XCTAssertTrue(error.localizedDescription.contains("HTTP 429"))
      XCTAssertNil(error.retryAfterSeconds, header)
      XCTAssertTrue(error.supportsManualRetry)
      XCTAssertFalse(error.requiresDuplicateChargeConfirmation)
      let count = await transport.capturedRequestCount()
      XCTAssertEqual(count, 1, header)
    }
  }

  func testUnsafeStreamHeadersDoNotReplayWithRecoveryEnabled() async throws {
    for header in ["1e300", "+infinity", "1e9999", "2147483648"] {
      let transport = RecordingAIChatTransport(
        data: Data(), statusCode: 429, streamLines: ["busy"],
        headerFields: ["Retry-After": header])
      let client = AIChatCompletionClient(transport: transport, networkRecoveryPolicy: policy())
      do {
        let stream = try await client.stream(
          request: request, config: config, apiKey: "key", purpose: .capabilityProbe)
        for try await _ in stream {}
        XCTFail("Expected HTTP 429 for \(header)")
      } catch let error as AIChatCompletionClientError {
        XCTAssertTrue(error.localizedDescription.contains("HTTP 429"))
        XCTAssertNil(error.retryAfterSeconds, header)
        XCTAssertTrue(error.supportsManualRetry)
        XCTAssertFalse(error.requiresDuplicateChargeConfirmation)
      }
      let count = await transport.capturedRequestCount()
      XCTAssertEqual(count, 1, header)
    }
  }

  func testUnsafeDiscoveryHeadersPreserveStatusAndBodyWithoutHints() async throws {
    for header in ["+infinity", "1e9999", "2147483648"] {
      let error = try await discoveryFailure(header: header)
      XCTAssertEqual(error.localizedDescription, discoveryError(nil).localizedDescription, header)
    }
  }

  private var unusableDurations: [TimeInterval] {
    [.infinity, -.infinity, .nan, .greatestFiniteMagnitude, -1, Double(Int32.max) + 1]
  }

  private var config: AIProviderConfig {
    AIProviderConfig(
      preset: .custom, baseURL: "https://api.openai.com/v1", model: "model", requiresAPIKey: true)
  }

  private var request: AIChatCompletionRequest {
    AIChatCompletionRequest(model: "model", messages: [])
  }

  private func policy(maximumDelay: TimeInterval = 5) -> AIChatNetworkRecoveryPolicy {
    AIChatNetworkRecoveryPolicy(
      firstByteTimeout: 1, resourceTimeout: 2, maximumAutomaticRetryCount: 2,
      automaticRetryBaseDelay: 0, maximumAutomaticRetryAfterDelay: maximumDelay)
  }

  private func chatError(_ seconds: TimeInterval?) -> AIChatCompletionClientError {
    .httpStatus(429, "busy", retryAfterSeconds: seconds)
  }

  private func discoveryError(_ seconds: TimeInterval?) -> AIModelDiscoveryError {
    .httpStatus(429, "busy", retryAfterSeconds: seconds)
  }

  private func chatFailure(header: String) async throws -> AIChatCompletionClientError {
    let transport = RecordingAIChatTransport(
      data: Data("busy".utf8), statusCode: 429, headerFields: ["Retry-After": header])
    return try await completeFailure(client: AIChatCompletionClient(transport: transport))
  }

  private func completeFailure(client: AIChatCompletionClient) async throws
    -> AIChatCompletionClientError
  {
    do {
      _ = try await client.complete(
        request: request, config: config, apiKey: "key", purpose: .connectionTest)
      XCTFail("Expected HTTP error")
      return .invalidResponse
    } catch let error as AIChatCompletionClientError {
      return error
    }
  }

  private func discoveryFailure(header: String) async throws -> AIModelDiscoveryError {
    let service = AIModelDiscoveryService(
      transport: RetryBoundaryDiscoveryTransport(header: header))
    do {
      _ = try await service.discoverModels(for: config, apiKey: "key")
      XCTFail("Expected discovery HTTP error")
      return .invalidResponse
    } catch let error as AIModelDiscoveryError {
      return error
    }
  }
}

private struct RetryBoundaryDiscoveryTransport: AIModelDiscoveryTransport {
  let header: String

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(
      HTTPURLResponse(
        url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": header]))
    return (Data("busy".utf8), response)
  }
}
