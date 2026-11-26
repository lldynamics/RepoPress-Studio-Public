import Foundation
import XCTest

@testable import PublishingAICore

final class AIConnectionFailurePresentationTests: XCTestCase {
  func testOpenAITemplateIsPrimaryAndLegacyAccountProfileStillDecodesWithoutCreationTemplate()
    throws
  {
    let primary = AIConnectionProfile.templates
    XCTAssertEqual(primary.first?.config.preset, .openAICompatible)
    XCTAssertEqual(primary.first?.config.baseURL, "https://api.openai.com/v1")
    XCTAssertFalse(primary.contains { $0.config.usesCodexAppServer })
    XCTAssertTrue(AIConnectionProfile.advancedTemplates.isEmpty)
    var legacyConfig = AIProviderConfig(preset: .codexAppServer)
    legacyConfig.applyPresetDefaults()
    legacyConfig.model = "saved-account-model"
    let legacy = AIConnectionProfile(
      name: "Saved account", config: legacyConfig, allowsLegacyCredentialFallback: true)
    XCTAssertTrue(legacy.config.usesCodexAppServer)
    let data = try JSONEncoder().encode(legacy)
    XCTAssertEqual(try JSONDecoder().decode(AIConnectionProfile.self, from: data), legacy)
  }

  func testHTTPFailureKeepsStatusAndCategoryWithoutProviderEcho() {
    let secret = "fixture-credential-do-not-display"
    for status in [400, 401, 403, 404, 500] {
      let error = AIChatCompletionClientError.httpStatus(
        status, "{\"error\":{\"message\":\"Bearer \(secret) https://example.com/?key=\(secret)\"}}",
        retryAfterSeconds: nil)
      let presentation = AIConnectionFailurePresentation(error: error)
      XCTAssertEqual(presentation.httpStatus, status)
      XCTAssertTrue(presentation.message.contains("HTTP \(status)"))
      XCTAssertFalse(presentation.message.contains(secret))
      XCTAssertFalse(presentation.message.contains("example.com"))
      XCTAssertFalse(presentation.summary.isEmpty)
    }
  }

  func testRateLimitingIsNotMistakenForExplicitQuotaFailure() {
    let limited = AIConnectionFailurePresentation(
      error: AIChatCompletionClientError.httpStatus(
        429, "{\"error\":{\"message\":\"insufficient_quota is untrusted prose\"}}",
        retryAfterSeconds: nil))
    let quota = AIConnectionFailurePresentation(
      error: AIChatCompletionClientError.httpStatus(
        429, "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"sk-secret\"}}",
        retryAfterSeconds: nil))
    XCTAssertNotEqual(limited.category, quota.category)
    XCTAssertFalse(quota.message.contains("sk-secret"))
    XCTAssertFalse(limited.message.contains("untrusted prose"))
  }

  func testWrappedAndUnknownErrorsNeverEchoUntrustedDescriptions() {
    let raw = "sk-synthetic-private"
    let wrapped = AIChatCompletionClientError.acceptedResponseFailure(
      .httpStatus(401, raw, retryAfterSeconds: nil))
    XCTAssertEqual(AIConnectionFailurePresentation(error: wrapped).httpStatus, 401)
    let unknown = NSError(
      domain: "fixture", code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: raw
      ])
    let network = NSError(
      domain: NSURLErrorDomain, code: -1009,
      userInfo: [
        NSLocalizedDescriptionKey: raw
      ])
    for error in [unknown, network] {
      XCTAssertFalse(AIConnectionFailurePresentation(error: error).message.contains(raw))
    }
    XCTAssertFalse(
      AIConnectionFailurePresentation(
        error: AIConnectionTestError.invalidBaseURL("https://example.com/?key=\(raw)")
      ).message.contains(raw))
  }

  func testMissingModelExplainsThatBlankDoesNotSelectADefault() {
    let presentation = AIConnectionFailurePresentation(error: AIConnectionTestError.missingModel)
    XCTAssertNil(presentation.httpStatus)
    XCTAssertTrue(presentation.summary.contains("留空"))
  }
}
