import Foundation
import PublishingCoreSupport

struct AnthropicStreamState: Sendable {
  struct PartialTool: Sendable {
    var id: String = ""
    var name: String = ""
    var arguments: String = ""
    var fallbackArguments: String?
  }

  var toolsByIndex: [Int: PartialTool] = [:]
  var inputTokens: Int?
  var outputTokens: Int?

  mutating func apply(usage: AnthropicUsage?) {
    if let inputTokens = usage?.inputTokens {
      self.inputTokens = inputTokens
    }
    if let outputTokens = usage?.outputTokens {
      self.outputTokens = outputTokens
    }
  }

  mutating func startTool(
    index: Int,
    id: String?,
    name: String?,
    fallbackArguments: String? = nil
  ) -> AIToolCallDelta? {
    var tool = toolsByIndex[index] ?? PartialTool()
    if let id {
      tool.id = id
    }
    if let name {
      tool.name = name
    }
    if let fallbackArguments, !fallbackArguments.isEmpty {
      tool.fallbackArguments = fallbackArguments
    }
    toolsByIndex[index] = tool
    guard !tool.id.isEmpty || !tool.name.isEmpty else { return nil }
    return AIToolCallDelta(
      index: index,
      id: tool.id.nilIfEmpty,
      type: "function",
      function: AIToolFunctionCallDelta(name: tool.name.nilIfEmpty)
    )
  }

  mutating func appendToolInput(index: Int, partialJSON: String?) -> AIToolCallDelta? {
    guard let partialJSON, !partialJSON.isEmpty else { return nil }
    var tool = toolsByIndex[index] ?? PartialTool()
    tool.arguments.append(partialJSON)
    tool.fallbackArguments = nil
    toolsByIndex[index] = tool
    return AIToolCallDelta(
      index: index,
      function: AIToolFunctionCallDelta(arguments: partialJSON)
    )
  }

  mutating func finalizeToolInput(at index: Int) throws -> AIToolCallDelta? {
    guard var tool = toolsByIndex[index] else { return nil }
    if tool.arguments.isEmpty,
      let fallback = tool.fallbackArguments,
      !fallback.isEmpty
    {
      _ = try anthropicToolInput(from: fallback)
      tool.arguments = fallback
      tool.fallbackArguments = nil
      toolsByIndex[index] = tool
      return AIToolCallDelta(
        index: index,
        function: AIToolFunctionCallDelta(arguments: fallback)
      )
    }
    try validateToolInput(at: index)
    return nil
  }

  func validateToolInput(at index: Int) throws {
    guard let tool = toolsByIndex[index] else { return }
    _ = try anthropicToolInput(from: tool.arguments.nilIfEmpty ?? tool.fallbackArguments ?? "")
  }

  func validateToolInputs() throws {
    for index in toolsByIndex.keys {
      try validateToolInput(at: index)
    }
  }

  var toolCalls: [AIToolCall] {
    toolsByIndex.keys.sorted().compactMap { index in
      guard let tool = toolsByIndex[index], !tool.id.isEmpty, !tool.name.isEmpty else {
        return nil
      }
      return AIToolCall(
        id: tool.id,
        function: AIToolFunctionCall(
          name: tool.name,
          arguments: tool.arguments.nilIfEmpty ?? tool.fallbackArguments?.nilIfEmpty ?? "{}"
        )
      )
    }
  }

  var tokenUsage: AIChatTokenUsage? {
    guard inputTokens != nil || outputTokens != nil else { return nil }
    let total = inputTokens.flatMap { input in outputTokens.map { input + $0 } }
    return AIChatTokenUsage(
      promptTokens: inputTokens,
      completionTokens: outputTokens,
      totalTokens: total
    )
  }
}
