import PublishingCoreSupport
import XCTest

@testable import PublishingAICore

final class AIChatRequestTokenBudgetTests: XCTestCase {
  func testDiscoveredInputOutputAndContextAreIndependentLimits() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown",
      modelLimits: AIModelTokenLimits(
        contextWindow: 4096, maxInputTokens: 200, maxOutputTokens: 300),
      safetyMargin: 16
    )
    let result = budget.fit(
      messages: [AIChatMessage(role: "user", content: String(repeating: "hello ", count: 2000))],
      requestedOutputTokens: 1000, additionalPromptTokens: 50
    )
    XCTAssertEqual(budget.contextWindow, 4096)
    XCTAssertEqual(budget.promptTokenLimit, 200)
    XCTAssertLessThanOrEqual(result.promptTokenCount, 200)
    XCTAssertEqual(result.outputTokenBudget, 300)
    XCTAssertTrue(result.fitsContextWindow)
  }

  func testInputOnlyMetadataDoesNotBecomeTotalContextWindow() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxInputTokens: 100)
    )
    let result = budget.fit(
      messages: [AIChatMessage(role: "user", content: "hello")], requestedOutputTokens: 1000)
    XCTAssertEqual(budget.contextWindow, 8192)
    XCTAssertEqual(result.outputTokenBudget, 1000)
    XCTAssertTrue(result.fitsContextWindow)
  }

  func testOutputCeilingAlsoBoundsDefaultAndKeepsLowerExplicitValue() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxOutputTokens: 64)
    )
    XCTAssertEqual(budget.fit(messages: []).outputTokenBudget, 64)
    XCTAssertEqual(budget.fit(messages: [], requestedOutputTokens: 8).outputTokenBudget, 8)
  }

  func testMandatoryInputAndSchemaCannotSilentlyExceedInputCeiling() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxInputTokens: 4)
    )
    XCTAssertFalse(budget.fit(messages: [], additionalPromptTokens: 5).fitsContextWindow)
    let image = AIChatMessageContentPart.imageURL("https://example.com/image.png")
    XCTAssertFalse(
      budget.fit(messages: [AIChatMessage(role: "user", content: .parts([image]))])
        .fitsContextWindow)
  }

  func testInvalidProviderLimitsDoNotReplaceFallbackAndHugeLimitsDoNotOverflow() {
    let invalid = AIModelTokenLimits(contextWindow: 0, maxInputTokens: -1, maxOutputTokens: 0)
    XCTAssertNil(invalid.contextWindow)
    XCTAssertNil(invalid.maxInputTokens)
    XCTAssertNil(invalid.maxOutputTokens)
    XCTAssertEqual(
      AIChatRequestTokenBudget(model: "unknown", modelLimits: invalid).contextWindow, 8192)
    let huge = AIChatRequestTokenBudget(
      model: "unknown",
      modelLimits: AIModelTokenLimits(contextWindow: Int.max, maxOutputTokens: Int.max)
    )
    XCTAssertTrue(huge.fit(messages: [], requestedOutputTokens: Int.max).fitsContextWindow)
  }

  func testTinyProviderContextFailsClosedForMandatoryMessage() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(contextWindow: 1)
    )
    XCTAssertFalse(
      budget.fit(messages: [AIChatMessage(role: "user", content: "hello")])
        .fitsContextWindow)
  }

  func testExtremeOverheadFailsWithoutOverflowAndKeepsMandatoryInput() {
    let message = AIChatMessage(role: "user", content: "hello")
    let budget = AIChatRequestTokenBudget(model: "unknown")
    let result = budget.fit(messages: [message], additionalPromptTokens: Int.max)
    XCTAssertFalse(result.fitsContextWindow)
    XCTAssertEqual(result.messages.last?.role, "user")
    let huge = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(contextWindow: Int.max))
    XCTAssertTrue(huge.fit(messages: [message], requestedOutputTokens: Int.max).fitsContextWindow)
  }

  func testLongToolArgumentsCannotBypassDiscoveredInputLimit() {
    let call = AIToolCall(
      id: "large",
      function: AIToolFunctionCall(
        name: "search", arguments: String(repeating: "large arguments ", count: 2000)))
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxInputTokens: 512))
    let result = budget.fit(messages: [
      AIChatMessage(role: "assistant", content: nil, toolCalls: [call]),
      AIChatMessage(role: "tool", content: "ok", toolCallID: "large"),
      AIChatMessage(role: "user", content: "continue"),
    ])
    XCTAssertTrue(result.fitsContextWindow)
    XCTAssertFalse(result.messages.contains { $0.toolCalls != nil || $0.toolCallID != nil })
    XCTAssertEqual(result.messages.last?.role, "user")
  }

  func testSystemClippingReservesAtomicImageInput() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxInputTokens: 2000))
    let image = AIChatMessageContentPart.imageURL("https://example.com/image.png")
    let result = budget.fit(messages: [
      AIChatMessage(
        role: "system", content: String(repeating: "system instructions ", count: 2000)),
      AIChatMessage(role: "user", content: .parts([image])),
    ])
    XCTAssertTrue(result.fitsContextWindow)
    XCTAssertEqual(result.messages.map(\.role), ["system", "user"])
    XCTAssertLessThanOrEqual(result.promptTokenCount, 2000)
  }

  func testMultipleToolResultsAreEvictedTogetherWhenOneCannotFit() {
    let calls = ["a", "b"].map {
      AIToolCall(id: $0, function: AIToolFunctionCall(name: "search", arguments: "{}"))
    }
    let budget = AIChatRequestTokenBudget(
      model: "unknown", modelLimits: AIModelTokenLimits(maxInputTokens: 512))
    for largeResultID in ["a", "b"] {
      let results = ["a", "b"].map { id in
        AIChatMessage(
          role: "tool",
          content: id == largeResultID ? String(repeating: "large result ", count: 2000) : "ok",
          toolCallID: id)
      }
      let result = budget.fit(
        messages: [
          AIChatMessage(role: "assistant", content: nil, toolCalls: calls)
        ] + results + [AIChatMessage(role: "user", content: "continue")])
      XCTAssertTrue(result.fitsContextWindow)
      XCTAssertEqual(result.messages.map(\.role), ["user"])
    }
  }

  func testSlidingWindowKeepsFirstSystemAndLatestUser() {
    let budget = AIChatRequestTokenBudget(
      model: "gpt-4o-mini",
      contextWindow: 1_000,
      safetyMargin: 16,
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    )
    var messages = [AIChatMessage(role: "system", content: "首个系统指令必须保留。")]
    messages.append(
      AIChatMessage(
        role: "system",
        content: "知识片段起点：保留资料来源。\n\n" + String(repeating: "知识正文。", count: 400)
      )
    )
    for index in 0..<18 {
      messages.append(
        AIChatMessage(
          role: "user", content: "旧消息 \(index)：" + String(repeating: "历史内容。", count: 30)))
      messages.append(
        AIChatMessage(
          role: "assistant", content: "旧回复 \(index)：" + String(repeating: "回答内容。", count: 30)))
    }
    messages.append(AIChatMessage(role: "user", content: "最新用户问题：请保留这一句。"))

    let result = budget.fit(messages: messages, requestedOutputTokens: 160)
    XCTAssertTrue(result.didTrim)
    XCTAssertEqual(result.messages.first?.role, "system")
    XCTAssertTrue(result.messages.first?.contentText.contains("首个系统指令") == true)
    XCTAssertTrue(result.messages.contains { $0.contentText.contains("最新用户问题") })
    XCTAssertFalse(result.messages.contains { $0.contentText.contains("旧消息 0") })
    XCTAssertLessThanOrEqual(
      result.promptTokenCount + result.outputTokenBudget + result.safetyMargin,
      result.contextWindow
    )
  }

  func testKnowledgeAndExplicitContextClipAtParagraphHeadAndTail() {
    let budget = AIChatRequestTokenBudget(
      model: "unknown-private-model",
      contextWindow: 360,
      safetyMargin: 8,
      tokenizer: LocalBPETokenizer(model: "unknown-private-model")
    )
    let context =
      "资料标题与来源\n\n" + String(repeating: "中间正文。", count: 500)
      + "\n\n资料末尾引用编号 [K9]。"
    let result = budget.fit(
      messages: [
        AIChatMessage(role: "system", content: "系统规则"),
        AIChatMessage(role: "system", content: context),
        AIChatMessage(role: "user", content: "最新问题"),
      ],
      requestedOutputTokens: 64
    )
    let contextMessage = result.messages.first { $0.contentText.contains("资料标题") }
    XCTAssertNotNil(contextMessage)
    XCTAssertTrue(contextMessage?.contentText.contains("[K9]") == true)
    XCTAssertTrue(result.fitsContextWindow)
  }

  func testSchemaTokensConsumeBudgetAndOutputIsClamped() {
    let budget = AIChatRequestTokenBudget(
      model: "gpt-4o",
      contextWindow: 400,
      safetyMargin: 12,
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    )
    let tools = [
      AIToolDefinition(
        function: AIToolFunctionDefinition(
          name: "search",
          description: "Search local knowledge",
          parameters: .object(["query": .string("string")])
        )
      )
    ]
    let schemaTokens = budget.additionalPromptTokens(
      tools: tools,
      responseFormat: .jsonObject,
      toolChoice: .auto
    )
    XCTAssertGreaterThan(schemaTokens, 0)
    let result = budget.fit(
      messages: [
        AIChatMessage(role: "system", content: "规则"),
        AIChatMessage(role: "user", content: "请回答"),
      ],
      requestedOutputTokens: 2_000,
      additionalPromptTokens: schemaTokens
    )
    XCTAssertTrue(result.fitsContextWindow)
    XCTAssertLessThan(result.outputTokenBudget, 2_000)
  }

  func testUnknownModelUsesConservativeWindow() {
    XCTAssertEqual(
      AIChatRequestTokenBudget.contextWindow(forModel: "vendor-secret-model"),
      AIChatRequestTokenBudget.unknownModelContextWindow
    )
    XCTAssertEqual(AIChatRequestTokenBudget.contextWindow(forModel: "gpt-5.1"), 128_000)
    XCTAssertEqual(LocalBPETokenizer.encoding(forModel: "gpt-5.1"), .o200kBase)
  }

  func testFormattedContextWindowAndTokenCount() {
    XCTAssertEqual(
      AIChatRequestTokenBudget.formattedContextWindow(forModel: "claude-3-5-sonnet"), "200k")
    XCTAssertEqual(
      AIChatRequestTokenBudget.formattedContextWindow(forModel: "gemini-1.5-pro"), "1M")
    XCTAssertEqual(AIChatRequestTokenBudget.formattedContextWindow(forModel: "gpt-4o"), "128k")
    XCTAssertEqual(
      AIChatRequestTokenBudget.formattedContextWindow(forModel: "deepseek-chat"), "64k")
    XCTAssertEqual(
      AIChatRequestTokenBudget.formattedContextWindow(forModel: "moonshot-v1-32k"), "32k")
    XCTAssertEqual(AIChatRequestTokenBudget.formattedContextWindow(forModel: "gpt-4-0613"), "16k")
    XCTAssertEqual(AIChatRequestTokenBudget.formattedContextWindow(forModel: "llama-3-8b"), "8k")
    XCTAssertEqual(
      AIChatRequestTokenBudget.formattedContextWindow(forModel: "custom-model-128k"), "128k")
    XCTAssertEqual(AIChatRequestTokenBudget.formatTokenCount(1_000_000), "1M")
    XCTAssertEqual(AIChatRequestTokenBudget.formatTokenCount(128_000), "128k")
    XCTAssertEqual(AIChatRequestTokenBudget.formatTokenCount(8_192), "8k")
  }

  func testToolCallAndToolResultAreRetainedOrDroppedAsAGroup() {
    let call = AIToolCall(
      id: "call-1",
      function: AIToolFunctionCall(name: "search", arguments: "{\"query\":\"local\"}")
    )
    let messages = [
      AIChatMessage(role: "system", content: "规则"),
      AIChatMessage(role: "assistant", content: nil, toolCalls: [call]),
      AIChatMessage(role: "tool", content: "搜索结果", toolCallID: "call-1"),
      AIChatMessage(role: "user", content: "请总结"),
    ]
    let result = AIChatRequestTokenBudget(
      model: "gpt-4o",
      contextWindow: 200,
      safetyMargin: 8,
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    ).fit(messages: messages, requestedOutputTokens: 64)
    let selectedCall = result.messages.contains { $0.toolCalls?.contains(call) == true }
    let selectedResult = result.messages.contains { $0.toolCallID == "call-1" }
    XCTAssertEqual(selectedCall, selectedResult)
  }

  func testContinuationCheckpointTokenClipPreservesNewestSuffix() {
    let budget = AIChatRequestTokenBudget(
      model: "gpt-4o",
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    )
    let checkpoint = String(repeating: "较早段落。", count: 100) + "必须保留的未完成句尾"
    let fitted = budget.fitTextSuffix(checkpoint, maximumTokens: 24)

    XCTAssertLessThanOrEqual(budget.tokenizer.tokenCount(fitted), 24)
    XCTAssertTrue(fitted.hasSuffix("必须保留的未完成句尾"))
    XCTAssertTrue(fitted.hasPrefix("…"))
  }

  func testImageOnlyLatestUserMessageIsNeverCollapsedToEmptyContent() {
    let image = AIChatMessageContentPart.imageURL("https://example.com/image.png")
    let messages = [
      AIChatMessage(role: "system", content: "规则"),
      AIChatMessage(role: "user", content: .parts([image])),
    ]
    let result = AIChatRequestTokenBudget(
      model: "gpt-4o",
      contextWindow: 2_000,
      safetyMargin: 8,
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    ).fit(messages: messages, requestedOutputTokens: 128)
    let latest = result.messages.last { $0.role == "user" }
    guard case .parts(let parts)? = latest?.content else {
      return XCTFail("latest image-only input must remain an image part")
    }
    XCTAssertEqual(parts.map(\.type), [.imageURL])
  }

  func testTrailingToolGroupRemainsAtomicUnderTightBudget() {
    let call = AIToolCall(
      id: "call-tail",
      function: AIToolFunctionCall(name: "search", arguments: #"{"q":"docs"}"#)
    )
    let messages = [
      AIChatMessage(role: "system", content: "规则"),
      AIChatMessage(role: "user", content: "先查资料"),
      AIChatMessage(role: "assistant", content: nil, toolCalls: [call]),
      AIChatMessage(
        role: "tool",
        content: String(repeating: "result ", count: 200),
        toolCallID: "call-tail"
      ),
    ]
    let result = AIChatRequestTokenBudget(
      model: "unknown",
      modelLimits: AIModelTokenLimits(contextWindow: 4_096, maxInputTokens: 220),
      safetyMargin: 8
    ).fit(messages: messages, requestedOutputTokens: 64)

    XCTAssertTrue(result.fitsContextWindow)
    XCTAssertLessThanOrEqual(result.promptTokenCount, 220)
    XCTAssertTrue(result.messages.contains { $0.toolCalls?.contains(call) == true })
    XCTAssertTrue(result.messages.contains { $0.toolCallID == "call-tail" })
  }

  func testFinalClipKeepsTrailingToolProtocolAndClipsOversizedResult() throws {
    let budget = AIChatRequestTokenBudget(model: "unknown")
    let call = AIToolCall(
      id: "call-1", function: AIToolFunctionCall(name: "read_reference", arguments: "{}"))
    let prompt = AIChatMessage(role: "user", content: "Read the reference.")
    let assistant = AIChatMessage(role: "assistant", toolCalls: [call])
    let result = AIChatMessage(
      role: "tool", content: String(repeating: "reference text ", count: 300), toolCallID: call.id)
    let messages = [prompt, assistant, result]
    let completeCost = messages.reduce(0) { $0 + budget.messageTokenCount($1) }
    XCTAssertEqual(budget.finalClip(messages, maximumTokens: completeCost + 16), messages)

    let clipped = budget.finalClip(messages, maximumTokens: 180)
    XCTAssertEqual(clipped.map(\.role), ["user", "assistant", "tool"])
    XCTAssertEqual(clipped.dropFirst().first?.toolCalls, [call])
    let tool = try XCTUnwrap(clipped.last)
    XCTAssertEqual(tool.toolCallID, call.id)
    guard case .text(let text) = tool.content else {
      return XCTFail("Expected retained tool result text.")
    }
    XCTAssertLessThan(text.utf8.count, 300 * "reference text ".utf8.count)
    XCTAssertLessThan(budget.messageTokenCount(tool), budget.messageTokenCount(result))
  }

  func testSlidingWindowBreaksInsteadOfSplicingOlderNonContiguousTurns() {
    let budget = AIChatRequestTokenBudget(
      model: "gpt-4o",
      contextWindow: 120,
      safetyMargin: 8,
      tokenizer: LocalBPETokenizer(encoding: .o200kBase)
    )
    let messages = [
      AIChatMessage(role: "system", content: "规则"),
      AIChatMessage(role: "user", content: "tiny oldest"),
      AIChatMessage(role: "assistant", content: "tiny oldest reply"),
      AIChatMessage(role: "user", content: String(repeating: "medium middle turn ", count: 30)),
      AIChatMessage(role: "assistant", content: "tiny recent reply"),
      AIChatMessage(role: "user", content: "latest question"),
    ]
    let result = budget.fit(messages: messages, requestedOutputTokens: 32)
    let contents = result.messages.map(\.contentText)

    XCTAssertTrue(contents.contains("tiny recent reply"))
    XCTAssertTrue(contents.contains("latest question"))
    XCTAssertFalse(contents.contains { $0.contains("medium middle turn") })
    XCTAssertFalse(contents.contains("tiny oldest"))
    XCTAssertFalse(contents.contains("tiny oldest reply"))
  }
}

extension AIChatMessage {
  fileprivate var contentText: String {
    switch content {
    case .none:
      return ""
    case .text(let text):
      return text
    case .parts(let parts):
      return parts.compactMap(\.text).joined()
    }
  }
}
