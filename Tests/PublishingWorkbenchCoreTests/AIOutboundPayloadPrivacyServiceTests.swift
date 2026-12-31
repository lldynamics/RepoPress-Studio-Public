import Foundation
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

final class AIOutboundPayloadPrivacyServiceTests: XCTestCase {
  func testCredentialVariantsRemoveCompleteSensitiveValuesWithoutOvermatchingOrdinaryText() throws {
    let cases: [(input: String, secret: String)] = [
      ("Authorization: Bearer secret-token", "secret-token"),
      ("authorization=Bearer second-secret", "second-secret"),
      ("Authorization: Basic basic-secret", "basic-secret"),
      ("Authorization   :    Token token-secret", "token-secret"),
      ("Proxy-Authorization: Basic proxy-secret", "proxy-secret"),
      ("  Proxy-Authorization   =    Token spaced-secret  ", "spaced-secret"),
      ("inline authorization: Basic fixture-basic", "fixture-basic"),
      ("inline authorization: Digest id=abc, signature=fixture-digest", "fixture-digest"),
      ("Cookie: a=b; token=fixture-cookie", "fixture-cookie"),
      (#"{"client-secret":"a\"b fixture-escaped"}"#, "fixture-escaped"),
      ("https://fixture-user@host.invalid/resource", "fixture-user"),
      ("Bearer naked-secret", "naked-secret"),
      ("OPENAI_API_KEY=key-one", "key-one"),
      ("deepseek_api_key = 'key two'", "key two"),
      ("MY_CUSTOM_API_KEY=\"key-three\"", "key-three"),
      (#"{"api_key":"json-secret"}"#, "json-secret"),
      (#"{"access_token" : "access-secret"}"#, "access-secret"),
      ("password: password-value", "password-value"),
      ("token=query-like-value", "query-like-value"),
      ("AuThOrIzAtIoN : BeArEr \"mixed case secret\"", "mixed case secret"),
    ]
    let service = AIOutboundPayloadPrivacyService()

    for testCase in cases {
      let prepared = service.prepare(descriptor(text: testCase.input))
      let encodedMessages = try JSONEncoder().encode(prepared.messages)
      let messageJSON = try XCTUnwrap(String(data: encodedMessages, encoding: .utf8))
      let previewJSON = try XCTUnwrap(
        String(data: JSONEncoder().encode(prepared.preview), encoding: .utf8)
      )

      XCTAssertFalse(messageJSON.contains(testCase.secret), testCase.input)
      XCTAssertFalse(previewJSON.contains(testCase.secret), testCase.input)
      XCTAssertTrue(prepared.preview.strippedFields.contains(.credentialLikeSecret))
      XCTAssertTrue(prepared.preview.sensitiveCategories.contains(.credentialLikeSecret))
    }

    let ordinary = "Token budget is 4096; keep content/posts/token-guide.md as a relative path."
    let ordinaryResult = service.sanitize(ordinary)
    XCTAssertEqual(ordinaryResult.text, ordinary)
    XCTAssertFalse(ordinaryResult.strippedFields.contains(.credentialLikeSecret))
  }

  func testPreparedMessagesStripAbsolutePathsUsernameAndCommandsButKeepRelativePaths() throws {
    let service = AIOutboundPayloadPrivacyService()
    let prepared = service.prepare(
      descriptor(
        text: """
          请检查 /Users/alice/Projects/RepoPress/content/post.md
          保留 content/post.md
          预览命令：zola serve --root /Users/alice/Projects/RepoPress
          swift build --package-path /Users/alice/Projects/RepoPress
          """
      )
    )

    let encodedMessages = try JSONEncoder().encode(prepared.messages)
    let requestText = try XCTUnwrap(String(data: encodedMessages, encoding: .utf8))
    XCTAssertFalse(requestText.contains("/Users/"))
    XCTAssertFalse(requestText.contains("alice"))
    XCTAssertFalse(requestText.contains("zola serve"))
    XCTAssertFalse(requestText.contains("swift build"))
    guard case .text(let sanitizedText) = prepared.messages.first?.content else {
      return XCTFail("Expected sanitized text payload")
    }
    XCTAssertTrue(sanitizedText.contains("content/post.md"))
    XCTAssertTrue(prepared.preview.strippedFields.contains(.absoluteLocalPath))
    XCTAssertTrue(prepared.preview.strippedFields.contains(.homeUsername))
    XCTAssertTrue(prepared.preview.strippedFields.contains(.previewCommand))
    XCTAssertTrue(prepared.preview.strippedFields.contains(.buildCommand))
  }

  func testEachSelectedContextProducesOnlyItsDeclaredCategory() {
    let service = AIOutboundPayloadPrivacyService()
    let selectable = AIOutboundPayloadContextCategory.allCases.filter {
      $0 != .conversationHistory && $0 != .imageAttachment
    }

    for category in selectable {
      let prepared = service.prepare(
        AIOutboundPayloadDescriptor(
          endpoint: endpoint("/v1/chat/completions"),
          model: "model-a",
          messages: [AIChatMessage(role: "user", content: "hello")],
          contextCounts: [AIOutboundPayloadContextCount(category: category, count: 1)]
        )
      )
      let explicit = prepared.preview.contextCounts.filter {
        $0.category != .conversationHistory && $0.category != .imageAttachment
      }
      XCTAssertEqual(explicit, [AIOutboundPayloadContextCount(category: category, count: 1)])
    }
  }

  func testTransportChecksToolNamesAndNonDataImageURLs() throws {
    let secret = "hf_" + String(repeating: "s", count: 24)
    let call = AIToolCall(
      id: "example", function: AIToolFunctionCall(name: secret, arguments: "{}"))
    let messages = [
      AIChatMessage(role: "assistant", toolCalls: [call]),
      AIChatMessage(
        role: "user", content: .parts([.imageURL("https://example.invalid/?token=\(secret)")])),
    ]
    let result = AIOutboundPayloadPrivacyService().sanitizedMessagesForTransport(messages)
    XCTAssertFalse(
      String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains(secret))
  }

  func testPreparedToolArgumentsRemoveLocalPathsAndKeepOtherJSONFields() throws {
    let fixturePath = ["", "Users", "fixture", "notes.md"].joined(separator: "/")
    let toolCall = AIToolCall(
      id: "call-1",
      function: AIToolFunctionCall(
        name: "summarize_reference",
        arguments: #"{"path":"\#(fixturePath)","format":"outline"}"#))
    let message = AIChatMessage(role: "assistant", toolCalls: [toolCall])
    let prepared = AIOutboundPayloadPrivacyService().prepare(
      AIOutboundPayloadDescriptor(
        endpoint: endpoint("/v1/chat/completions"), model: "model-a", messages: [message]))

    let sanitized = try XCTUnwrap(prepared.messages.first?.toolCalls?.first)
    XCTAssertEqual(sanitized.id, toolCall.id)
    XCTAssertEqual(sanitized.function.name, toolCall.function.name)
    let arguments = Data(sanitized.function.arguments.utf8)
    let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: arguments) as? [String: String])
    XCTAssertEqual(fields, ["path": "[home path removed]", "format": "outline"])
    XCTAssertTrue(prepared.preview.sensitiveCategories.contains(.absoluteLocalPath))
    XCTAssertTrue(prepared.preview.sensitiveCategories.contains(.homeUsername))
  }

  func testUnconfirmedCancelledExpiredAndDriftedPayloadsNeverReachTransport() async throws {
    let service = AIOutboundPayloadPrivacyService(confirmationLifetime: 30)
    let clock = Date(timeIntervalSince1970: 2_000)
    let prepared = service.prepare(descriptor(text: "hello"), now: clock)
    let transport = PrivacyGateRecordingTransport()

    await attemptTransport(
      prepared: prepared,
      confirmation: nil,
      service: service,
      now: clock,
      transport: transport
    )
    // Cancellation deliberately supplies no confirmation.
    await attemptTransport(
      prepared: prepared,
      confirmation: nil,
      service: service,
      now: clock,
      transport: transport
    )
    await attemptTransport(
      prepared: prepared,
      confirmation: AIOutboundPayloadConfirmation(preview: prepared.preview, confirmedAt: clock),
      service: service,
      now: clock.addingTimeInterval(31),
      transport: transport
    )

    let drifted = service.prepare(
      descriptor(text: "changed message"),
      now: clock,
      nonce: prepared.preview.nonce
    )
    await attemptTransport(
      prepared: drifted,
      confirmation: AIOutboundPayloadConfirmation(preview: prepared.preview, confirmedAt: clock),
      service: service,
      now: clock,
      transport: transport
    )

    let rejectedRequestCount = await transport.count()
    XCTAssertEqual(rejectedRequestCount, 0)
  }

  func testConfirmedUnchangedPayloadReachesTransportExactlyOnce() async throws {
    let service = AIOutboundPayloadPrivacyService()
    let now = Date(timeIntervalSince1970: 3_000)
    let prepared = service.prepare(descriptor(text: "hello"), now: now)
    let transport = PrivacyGateRecordingTransport()

    await attemptTransport(
      prepared: prepared,
      confirmation: AIOutboundPayloadConfirmation(preview: prepared.preview, confirmedAt: now),
      service: service,
      now: now,
      transport: transport
    )

    let confirmedRequestCount = await transport.count()
    XCTAssertEqual(confirmedRequestCount, 1)
  }

  @MainActor
  func testTransportAuthorizationRechecksExpiryAndCanBeConsumedOnlyOnce() throws {
    let service = AIOutboundPayloadPrivacyService(confirmationLifetime: 30)
    let now = Date(timeIntervalSince1970: 3_500)
    let prepared = service.prepare(descriptor(text: "one attempt"), now: now)
    let confirmation = AIOutboundPayloadConfirmation(preview: prepared.preview, confirmedAt: now)
    let authorization = AIOutboundPayloadTransportAuthorization(
      confirmation: confirmation,
      prepared: prepared,
      privacyService: service
    )

    XCTAssertNoThrow(try authorization.consume(now: now.addingTimeInterval(1)))
    XCTAssertThrowsError(try authorization.consume(now: now.addingTimeInterval(2))) { error in
      XCTAssertEqual(error as? AIOutboundPayloadConfirmationError, .alreadyConsumed)
    }

    let expiredAuthorization = AIOutboundPayloadTransportAuthorization(
      confirmation: confirmation,
      prepared: prepared,
      privacyService: service
    )
    XCTAssertThrowsError(
      try expiredAuthorization.consume(now: now.addingTimeInterval(31))
    ) { error in
      XCTAssertEqual(error as? AIOutboundPayloadConfirmationError, .expired)
    }
  }

  func testEndpointPathChangeInvalidatesConfirmationAndDestinationDropsSecrets() throws {
    let service = AIOutboundPayloadPrivacyService()
    let now = Date(timeIntervalSince1970: 4_000)
    let nonce = UUID()
    let original = service.prepare(
      AIOutboundPayloadDescriptor(
        endpoint: URL(
          string: "https://user:password@example.com:8443/v1/chat/completions?key=secret#fragment"
        )!,
        model: "model-a",
        messages: [AIChatMessage(role: "user", content: "hello")]
      ),
      now: now,
      nonce: nonce
    )
    let changed = service.prepare(
      AIOutboundPayloadDescriptor(
        endpoint: endpoint("/v2/chat/completions"),
        model: "model-a",
        messages: [AIChatMessage(role: "user", content: "hello")]
      ),
      now: now,
      nonce: nonce
    )

    XCTAssertEqual(original.preview.destination, "https://example.com:8443/v1/chat/completions")
    XCTAssertFalse(original.preview.destination.contains("password"))
    XCTAssertFalse(original.preview.destination.contains("secret"))
    XCTAssertThrowsError(
      try service.validate(
        confirmation: AIOutboundPayloadConfirmation(preview: original.preview, confirmedAt: now),
        prepared: changed,
        now: now
      )
    ) { error in
      XCTAssertEqual(error as? AIOutboundPayloadConfirmationError, .drifted)
    }
  }

  func testContextIdentityChangeInvalidatesConfirmationEvenWhenPayloadTextMatches() throws {
    let service = AIOutboundPayloadPrivacyService()
    let now = Date(timeIntervalSince1970: 4_500)
    let nonce = UUID()
    let original = service.prepare(
      AIOutboundPayloadDescriptor(
        endpoint: endpoint("/v1/chat/completions"),
        model: "model-a",
        messages: [AIChatMessage(role: "user", content: "same resolved text")],
        contextCounts: [.init(category: .specifiedArticle, count: 1)],
        contextBindingValues: ["specifiedArticle|article-a"]
      ),
      now: now,
      nonce: nonce
    )
    let changed = service.prepare(
      AIOutboundPayloadDescriptor(
        endpoint: endpoint("/v1/chat/completions"),
        model: "model-a",
        messages: [AIChatMessage(role: "user", content: "same resolved text")],
        contextCounts: [.init(category: .specifiedArticle, count: 1)],
        contextBindingValues: ["specifiedArticle|article-b"]
      ),
      now: now,
      nonce: nonce
    )

    XCTAssertThrowsError(
      try service.validate(
        confirmation: AIOutboundPayloadConfirmation(preview: original.preview, confirmedAt: now),
        prepared: changed,
        now: now
      )
    ) { error in
      XCTAssertEqual(error as? AIOutboundPayloadConfirmationError, .drifted)
    }
  }

  func testImagesAreSummarizedWithoutContentAndImageChangeInvalidatesFingerprint() throws {
    let service = AIOutboundPayloadPrivacyService()
    let now = Date(timeIntervalSince1970: 5_000)
    let nonce = UUID()
    let first = service.prepare(
      descriptor(text: "caption", imageData: Data([1, 2, 3, 4])),
      now: now,
      nonce: nonce
    )
    let changed = service.prepare(
      descriptor(text: "caption", imageData: Data([1, 2, 3, 5])),
      now: now,
      nonce: nonce
    )

    XCTAssertEqual(first.preview.imageCount, 1)
    XCTAssertEqual(first.preview.imageByteCount, 4)
    XCTAssertNotEqual(first.preview.fingerprint, changed.preview.fingerprint)
    XCTAssertThrowsError(
      try service.validate(
        confirmation: AIOutboundPayloadConfirmation(preview: first.preview, confirmedAt: now),
        prepared: changed,
        now: now
      )
    )
  }

  func testPreviewCodableContainsNoBodyRawPathKeyOrImageContent() throws {
    let service = AIOutboundPayloadPrivacyService()
    let prepared = service.prepare(
      descriptor(
        text: "secret body /Users/alice/private.md API_KEY=do-not-store",
        imageData: Data("secret image bytes".utf8)
      )
    )

    let data = try JSONEncoder().encode(prepared.preview)
    let json = try XCTUnwrap(String(data: data, encoding: .utf8))
    XCTAssertFalse(json.contains("secret body"))
    XCTAssertFalse(json.contains("/Users/"))
    XCTAssertFalse(json.contains("alice"))
    XCTAssertFalse(json.contains("do-not-store"))
    XCTAssertFalse(json.contains("secret image bytes"))
    XCTAssertFalse(json.contains("data:image"))
    XCTAssertNoThrow(try JSONDecoder().decode(AIOutboundPayloadPreview.self, from: data))
  }

  func testCompiledRegexCacheReusesExpressionAndHandlesInvalidPatternGracefully() {
    let first = AIOutboundPayloadPrivacyService.compiledRegex(
      for: AIOutboundPayloadPrivacyService.basicAuthURLPattern
    )
    let second = AIOutboundPayloadPrivacyService.compiledRegex(
      for: AIOutboundPayloadPrivacyService.basicAuthURLPattern
    )
    XCTAssertNotNil(first)
    XCTAssertTrue(first === second)
    XCTAssertNil(AIOutboundPayloadPrivacyService.compiledRegex(for: "[unclosed"))

    let service = AIOutboundPayloadPrivacyService()
    XCTAssertEqual(
      service.replacingMatches(in: "unchanged", pattern: "[unclosed", replacement: "x") { _ in },
      "unchanged"
    )
    XCTAssertEqual(
      service.replacingMatches(
        in: "unchanged",
        pattern: "[unclosed",
        replacementForMatch: { _ in "x" }
      ) { _ in },
      "unchanged"
    )
    XCTAssertEqual(
      service.replacingCaptureGroupMatches(
        in: "unchanged",
        pattern: "[unclosed",
        captureGroup: 1,
        replacement: "x"
      ) { _ in },
      "unchanged"
    )
  }

  @MainActor
  func testRemoteBrokerAutomaticallyAuthorizesWithoutPendingContinuationAndKeepsScopeIsolation()
    async throws
  {
    let broker = AIOutboundPayloadApprovalBroker()
    let service = AIOutboundPayloadPrivacyService()
    let previewA = service.prepare(descriptor(text: "request-a")).preview
    let previewB = service.prepare(descriptor(text: "request-b")).preview
    let scopeA = UUID()
    let scopeB = UUID()

    let taskA = Task { await broker.requestApproval(for: previewA, scopeID: scopeA) }
    let taskB = Task { await broker.requestApproval(for: previewB, scopeID: scopeB) }
    guard case .confirmed(let confirmationA) = await taskA.value else {
      return XCTFail("Request A should be confirmed independently")
    }
    guard case .confirmed(let confirmationB) = await taskB.value else {
      return XCTFail("Request B should be confirmed independently")
    }

    XCTAssertEqual(confirmationA.fingerprint, previewA.fingerprint)
    XCTAssertEqual(confirmationB.fingerprint, previewB.fingerprint)
    XCTAssertNotEqual(confirmationA.fingerprint, confirmationB.fingerprint)

    XCTAssertNil(broker.pendingRequest(for: scopeA))
    XCTAssertNil(broker.pendingRequest(for: scopeB))
    XCTAssertEqual(broker.pendingRequestCountForTesting, 0)
    XCTAssertEqual(broker.continuationCountForTesting, 0)
    XCTAssertEqual(broker.lastPreview(for: scopeA), previewA)
    XCTAssertEqual(broker.lastPreview(for: scopeB), previewB)
    XCTAssertNotEqual(broker.lastPreview(for: scopeA), broker.lastPreview(for: scopeB))
  }

  @MainActor
  func testTestingDecisionProviderCanCancelWithoutCreatingPendingState() async throws {
    let broker = AIOutboundPayloadApprovalBroker()
    let service = AIOutboundPayloadPrivacyService()
    let scopeID = UUID()

    broker.testingDecisionProvider = { _ in .cancel }
    defer { broker.testingDecisionProvider = nil }
    let preview = service.prepare(descriptor(text: "cancelled by test")).preview
    let outcome = await broker.requestApproval(for: preview, scopeID: scopeID)
    guard case .cancelled = outcome else {
      return XCTFail("The injected testing decision should cancel the request")
    }

    broker.cancelPendingRequest()
    broker.cancelPendingRequests(for: scopeID)
    XCTAssertNil(broker.pendingRequest(for: scopeID))
    XCTAssertEqual(broker.pendingRequestCountForTesting, 0)
    XCTAssertEqual(broker.continuationCountForTesting, 0)
    XCTAssertEqual(broker.lastPreview(for: scopeID), preview)
  }

  func testSanitizesStandaloneTokenFormatsAndPEMPrivateKeys() {
    let service = AIOutboundPayloadPrivacyService()
    let openAIToken = "sk-" + String(repeating: "aB3x", count: 6)
    let githubToken = "ghp_" + String(repeating: "Zx9q", count: 6)
    let pemLabel = "RSA PRIVATE KEY"
    let fixtureBody = Data("synthetic test data".utf8).base64EncodedString()
    let pemKey = "-----BEGIN \(pemLabel)-----\n\(fixtureBody)\n-----END \(pemLabel)-----"
    let sample = "Keys: \(openAIToken) and \(githubToken)\n\(pemKey)"

    let result = service.sanitize(sample)
    XCTAssertFalse(result.text.contains(openAIToken))
    XCTAssertFalse(result.text.contains(githubToken))
    XCTAssertFalse(result.text.contains("BEGIN RSA PRIVATE KEY"))
    XCTAssertFalse(result.text.contains(fixtureBody))
    XCTAssertTrue(result.strippedFields.contains(.credentialLikeSecret))
  }

  func testIndexedRedactionMapRehydratesDistinctSecretsInOrderAndTracksUnmappedTokens() {
    let service = AIOutboundPayloadPrivacyService()
    let firstSecret = "sk-" + String(repeating: "aB3x", count: 6)
    let secondSecret = "AKIA" + String(repeating: "1A2B", count: 4)
    let sample = "First=\(firstSecret) Second=\(secondSecret)"
    var map = AIOutboundRedactionMap()

    let (sanitized, mappings) = service.redactWithMap(sample, map: &map)

    XCTAssertEqual(sanitized.text, "First=[[RP_REDACTED_1]] Second=[[RP_REDACTED_2]]")
    XCTAssertEqual(mappings.map(\.placeholder), ["[[RP_REDACTED_1]]", "[[RP_REDACTED_2]]"])
    XCTAssertEqual(map.entriesByPlaceholder["[[RP_REDACTED_1]]"], firstSecret)
    XCTAssertEqual(map.entriesByPlaceholder["[[RP_REDACTED_2]]"], secondSecret)
    XCTAssertEqual(map.rehydrate(sanitized.text), sample)
    let firstToken = mappings[0].placeholder
    let secondToken = mappings[1].placeholder
    XCTAssertEqual(map.rehydrate(firstToken, from: firstToken, original: firstSecret), firstSecret)
    for value in [
      map.rehydrate(firstToken, from: secondToken, original: secondSecret),
      map.rehydrate(firstToken, from: firstToken, original: secondSecret),
    ] {
      XCTAssertEqual(value, firstToken)
      XCTAssertTrue(
        AIPublishingChatDirectEditService.containsIntroducedPrivacyPlaceholder(
          value, relativeTo: secondSecret, redactionMap: map))
    }
    XCTAssertEqual(
      map.rehydrate("Reversed: [[RP_REDACTED_2]] -> [[RP_REDACTED_1]]"),
      "Reversed: \(secondSecret) -> \(firstSecret)"
    )
    XCTAssertFalse(map.containsUnmappedPlaceholder(in: sanitized.text, relativeTo: sample))
    XCTAssertTrue(
      map.containsUnmappedPlaceholder(in: "Unknown [[RP_REDACTED_9]]", relativeTo: sample)
    )
  }

  func testUTF16RedactionSpanMapperRoundTripsAroundEmojiAndRejectsSplitPlaceholders() throws {
    let service = AIOutboundPayloadPrivacyService()
    let secret = "/Users/alice/private.md"
    let original = "🪶 前缀 \(secret) 中段 👩🏽‍💻 后缀"
    var map = AIOutboundRedactionMap()

    let (sanitized, mappings) = service.redactWithMap(original, map: &map)
    XCTAssertEqual(sanitized.text, "🪶 前缀 [[RP_REDACTED_1]] 中段 👩🏽‍💻 后缀")
    let originalNS = original as NSString
    let redactedNS = sanitized.text as NSString

    let prefixRange = originalNS.range(of: "🪶 前缀")
    let mappedPrefix = try XCTUnwrap(
      AIOutboundRedactionSpanMapper.mapOriginalRangeToRedacted(prefixRange, mappings: mappings)
    )
    XCTAssertEqual(redactedNS.substring(with: mappedPrefix), "🪶 前缀")
    XCTAssertEqual(
      AIOutboundRedactionSpanMapper.mapRedactedRangeToOriginal(mappedPrefix, mappings: mappings),
      prefixRange
    )

    let suffixRange = originalNS.range(of: "中段 👩🏽‍💻 后缀")
    let mappedSuffix = try XCTUnwrap(
      AIOutboundRedactionSpanMapper.mapOriginalRangeToRedacted(suffixRange, mappings: mappings)
    )
    XCTAssertEqual(redactedNS.substring(with: mappedSuffix), "中段 👩🏽‍💻 后缀")
    XCTAssertEqual(
      AIOutboundRedactionSpanMapper.mapRedactedRangeToOriginal(mappedSuffix, mappings: mappings),
      suffixRange
    )

    let spanningRange = originalNS.range(of: "前缀 \(secret) 中段")
    let mappedSpan = try XCTUnwrap(
      AIOutboundRedactionSpanMapper.mapOriginalRangeToRedacted(spanningRange, mappings: mappings)
    )
    XCTAssertEqual(redactedNS.substring(with: mappedSpan), "前缀 [[RP_REDACTED_1]] 中段")
    XCTAssertEqual(
      AIOutboundRedactionSpanMapper.mapRedactedRangeToOriginal(mappedSpan, mappings: mappings),
      spanningRange
    )

    let firstMapping = try XCTUnwrap(mappings.first)
    let state = AIOutboundRedactionState(map: map, bodyMappings: mappings)
    XCTAssertEqual(
      state.mapOriginalBodyRangeToRedacted(firstMapping.originalRange),
      firstMapping.redactedRange)
    XCTAssertEqual(
      state.mapRedactedBodyRangeToOriginal(firstMapping.redactedRange),
      firstMapping.originalRange)
    let portionInsideOriginal = NSRange(
      location: firstMapping.originalRange.location + 1, length: 2)
    XCTAssertEqual(
      state.mapOriginalBodyRangeToRedacted(portionInsideOriginal), firstMapping.redactedRange)
    let splitPlaceholderRange = NSRange(
      location: firstMapping.redactedRange.location + 2,
      length: 4
    )
    XCTAssertNil(
      AIOutboundRedactionSpanMapper.mapRedactedRangeToOriginal(
        splitPlaceholderRange,
        mappings: mappings
      )
    )
  }

  func testDetectsSecretEnvVarsGoogleAWSKeysAndBasicAuthURLs() {
    let service = AIOutboundPayloadPrivacyService()
    let googleKey = "AIza" + String(repeating: "aB3x9", count: 7)
    let awsKey = "AKIA" + String(repeating: "A1B2", count: 4)
    let cases: [(input: String, secret: String, preservedSubstrings: [String])] = [
      ("MY_APP_SECRET=app-secret-value", "app-secret-value", []),
      ("WEBHOOK_SECRET_TOKEN=\"hook-token-value\"", "hook-token-value", []),
      ("Google key: \(googleKey)", googleKey, ["Google key: "]),
      ("AWS key: \(awsKey)", awsKey, ["AWS key: "]),
      (
        "Remote: https://alice:s3cr3tPass@example.com/repo.git",
        "alice:s3cr3tPass",
        ["https://", "@example.com/repo.git"]
      ),
    ]

    for testCase in cases {
      let sanitized = service.sanitize(testCase.input)
      XCTAssertFalse(sanitized.text.contains(testCase.secret), testCase.input)
      XCTAssertTrue(sanitized.strippedFields.contains(.credentialLikeSecret), testCase.input)
      XCTAssertTrue(sanitized.sensitiveCategories.contains(.credentialLikeSecret), testCase.input)
      for preserved in testCase.preservedSubstrings {
        XCTAssertTrue(sanitized.text.contains(preserved), testCase.input)
      }

      var map = AIOutboundRedactionMap()
      let (redacted, mappings) = service.redactWithMap(testCase.input, map: &map)
      XCTAssertFalse(redacted.text.contains(testCase.secret), testCase.input)
      XCTAssertTrue(redacted.text.contains("[[RP_REDACTED_1]]"), testCase.input)
      XCTAssertEqual(mappings.count, 1, testCase.input)
      XCTAssertEqual(map.rehydrate(redacted.text), testCase.input, testCase.input)
    }
  }

  func testTruncatedPEMPrivateKeysAndNonHTTPCredentialedURLsAreRedacted() throws {
    let service = AIOutboundPayloadPrivacyService()
    let pemLabel = "OPENSSH PRIVATE KEY"
    let firstPayloadLine =
      Data("synthetic-openssh-key-v1-fixture-header-bytes".utf8).base64EncodedString()
    let secondPayloadLine = "QyNTUxOQAAACBtruncatedSecretPayloadLineWithoutFooter"
    let truncatedKey = [
      "-----BEGIN \(pemLabel)-----",
      firstPayloadLine,
      secondPayloadLine,
    ].joined(separator: "\n")
    let urlCases = [
      "postgres://admin:s3cr3tPass@db.internal:5432/prod",
      "redis://default:redisSecret@cache.internal:6379/0",
    ]
    let pemPrepared = service.prepare(descriptor(text: truncatedKey))
    let pemJSON = String(decoding: try JSONEncoder().encode(pemPrepared.messages), as: UTF8.self)
    XCTAssertFalse(pemJSON.contains(firstPayloadLine))
    XCTAssertFalse(pemJSON.contains(secondPayloadLine))
    XCTAssertTrue(pemPrepared.preview.strippedFields.contains(.credentialLikeSecret))

    for urlInput in urlCases {
      let prepared = service.prepare(descriptor(text: urlInput))
      let json = String(decoding: try JSONEncoder().encode(prepared.messages), as: UTF8.self)
      XCTAssertFalse(json.contains("s3cr3tPass"), urlInput)
      XCTAssertFalse(json.contains("redisSecret"), urlInput)
      XCTAssertTrue(prepared.preview.strippedFields.contains(.credentialLikeSecret), urlInput)
    }
  }

  private func descriptor(
    text: String,
    imageData: Data? = nil
  ) -> AIOutboundPayloadDescriptor {
    let content: AIChatMessageContent
    if let imageData {
      content = .parts([
        .text(text),
        .imageURL("data:image/png;base64,\(imageData.base64EncodedString())"),
      ])
    } else {
      content = .text(text)
    }
    return AIOutboundPayloadDescriptor(
      endpoint: endpoint("/v1/chat/completions"),
      model: "model-a",
      messages: [AIChatMessage(role: "user", content: content)]
    )
  }

  private func endpoint(_ path: String) -> URL {
    URL(string: "https://example.com\(path)")!
  }

  private func attemptTransport(
    prepared: AIPreparedOutboundPayload,
    confirmation: AIOutboundPayloadConfirmation?,
    service: AIOutboundPayloadPrivacyService,
    now: Date,
    transport: PrivacyGateRecordingTransport
  ) async {
    do {
      try service.validate(confirmation: confirmation, prepared: prepared, now: now)
      await transport.record()
    } catch {
      // A rejected gate intentionally performs no transport operation.
    }
  }
}

private actor PrivacyGateRecordingTransport {
  private var requestCount = 0

  func record() {
    requestCount += 1
  }

  func count() -> Int {
    requestCount
  }
}

// Integration with the outgoing sanitizer also needs the workbench service.
extension KnowledgeRemoteAIContextAuthorizationTests {
  func testPinnedOnlyUsesAuthoritativePinSetAndSnapshotDecodingIsBackwardCompatible() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "knowledge-binding-pinned")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let library = KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("library"))
    let documentID = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "固定资料",
      text: "固定资料的权限应该经过权威 pin 状态校验。",
      allowsRemoteAIUse: true,
      library: library
    )
    let snapshotValue = try await library.explicitAIContextSnapshot(documentID: documentID)
    let snapshot = try XCTUnwrap(snapshotValue)
    let binding = snapshot.authorizationBinding

    try library.setPinned(true, documentID: documentID)
    let pinnedValid = try await library.validateKnowledgeAuthorizationBindings(
      [binding],
      policy: .pinnedOnly
    )
    XCTAssertTrue(pinnedValid)
    try library.setPinned(false, documentID: documentID)
    let unpinnedValid = try await library.validateKnowledgeAuthorizationBindings(
      [binding],
      policy: .pinnedOnly
    )
    XCTAssertFalse(unpinnedValid)

    let context = KnowledgeContextSnapshot(query: "旧", citations: [])
    let encoded = try JSONEncoder().encode(context)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "authorizationBindings")
    let legacyData = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(KnowledgeContextSnapshot.self, from: legacyData)
    XCTAssertTrue(decoded.authorizationBindings.isEmpty)

    let populated = KnowledgeContextSnapshot(
      query: "sanitizer",
      citations: [],
      authorizationBindings: [binding]
    )
    let sanitized = AIOutboundPayloadPrivacyService().sanitizedKnowledgeContext(populated)
    XCTAssertEqual(sanitized?.authorizationBindings, [binding])
  }
}
