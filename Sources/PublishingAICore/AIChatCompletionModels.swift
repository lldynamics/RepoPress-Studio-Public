import Foundation

public struct AIChatMessage: Codable, Hashable, Sendable {
  public var role: String
  public var content: AIChatMessageContent?
  public var toolCalls: [AIToolCall]?
  public var toolCallID: String?

  public init(
    role: String,
    content: String,
    toolCalls: [AIToolCall]? = nil,
    toolCallID: String? = nil
  ) {
    self.role = role
    self.content = .text(content)
    self.toolCalls = toolCalls
    self.toolCallID = toolCallID
  }

  public init(
    role: String,
    content: AIChatMessageContent? = nil,
    toolCalls: [AIToolCall]? = nil,
    toolCallID: String? = nil
  ) {
    self.role = role
    self.content = content
    self.toolCalls = toolCalls
    self.toolCallID = toolCallID
  }

  private enum CodingKeys: String, CodingKey {
    case role
    case content
    case toolCalls = "tool_calls"
    case toolCallID = "tool_call_id"
  }
}

public enum AIChatMessageContent: Codable, Hashable, Sendable {
  case text(String)
  case parts([AIChatMessageContentPart])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) {
      self = .text(text)
      return
    }
    if let parts = try? container.decode([AIChatMessageContentPart].self) {
      self = .parts(parts)
      return
    }
    throw DecodingError.typeMismatch(
      AIChatMessageContent.self,
      DecodingError.Context(
        codingPath: decoder.codingPath,
        debugDescription: "Expected string content or OpenAI-compatible content parts."
      )
    )
  }

  public func encode(to encoder: Encoder) throws {
    switch self {
    case .text(let text):
      var container = encoder.singleValueContainer()
      try container.encode(text)
    case .parts(let parts):
      var container = encoder.singleValueContainer()
      try container.encode(parts)
    }
  }
}

public struct AIChatMessageContentPart: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case text
    case imageURL = "image_url"
  }

  public var type: Kind
  public var text: String?
  public var imageURL: AIChatImageURL?

  public init(type: Kind, text: String? = nil, imageURL: AIChatImageURL? = nil) {
    self.type = type
    self.text = text
    self.imageURL = imageURL
  }

  public static func text(_ text: String) -> AIChatMessageContentPart {
    AIChatMessageContentPart(type: .text, text: text)
  }

  public static func imageURL(_ url: String) -> AIChatMessageContentPart {
    AIChatMessageContentPart(type: .imageURL, imageURL: AIChatImageURL(url: url))
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case text
    case imageURL = "image_url"
  }
}

public struct AIChatImageURL: Codable, Hashable, Sendable {
  public var url: String

  public init(url: String) {
    self.url = url
  }
}

public struct AIChatImageAttachment: Codable, Hashable, Sendable {
  public var filename: String
  public var mimeType: String
  public var data: Data
  /// SHA-256 addressed blob filename, persisted instead of embedding `data` in JSON.
  public var storageReference: String?
  public var thumbnailReference: String?
  public var byteCount: Int64

  public init(
    filename: String,
    mimeType: String,
    data: Data,
    storageReference: String? = nil,
    thumbnailReference: String? = nil,
    byteCount: Int64? = nil
  ) {
    self.filename = filename
    self.mimeType = mimeType
    self.data = data
    self.storageReference = storageReference
    self.thumbnailReference = thumbnailReference
    self.byteCount = byteCount ?? Int64(data.count)
  }

  public var dataURL: String {
    "data:\(mimeType);base64,\(data.base64EncodedString())"
  }

  private enum CodingKeys: String, CodingKey {
    case filename
    case mimeType
    case data
    case storageReference
    case thumbnailReference
    case byteCount
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    filename = try container.decode(String.self, forKey: .filename)
    mimeType = try container.decode(String.self, forKey: .mimeType)
    storageReference = try container.decodeIfPresent(String.self, forKey: .storageReference)
    thumbnailReference = try container.decodeIfPresent(String.self, forKey: .thumbnailReference)
    data = try container.decodeIfPresent(Data.self, forKey: .data) ?? Data()
    byteCount = try container.decodeIfPresent(Int64.self, forKey: .byteCount) ?? Int64(data.count)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(filename, forKey: .filename)
    try container.encode(mimeType, forKey: .mimeType)
    try container.encodeIfPresent(storageReference, forKey: .storageReference)
    try container.encodeIfPresent(thumbnailReference, forKey: .thumbnailReference)
    try container.encode(byteCount, forKey: .byteCount)
    // Backwards-compatible snapshots retain inline data only until the next
    // WorkbenchPersistence save migrates it into the content-addressed store.
    if storageReference == nil {
      try container.encode(data, forKey: .data)
    }
  }
}

public struct AIChatCompletionRequest: Codable, Hashable, Sendable {
  /// Selects the wire key without changing the shared output-budget value.
  public enum OutputTokenParameter: String, Hashable, Sendable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
  }

  public var model: String
  public var messages: [AIChatMessage]
  public var temperature: Double?
  public var maximumOutputTokens: Int?
  public var outputTokenParameter: OutputTokenParameter
  public var thinking: AIProviderThinkingOption?
  public var reasoningEffort: String?
  public var stream: Bool?
  public var streamOptions: AIChatStreamOptions?
  public var tools: [AIToolDefinition]?
  public var toolChoice: AIToolChoice?
  public var responseFormat: AIStructuredOutputFormat?

  public init(
    model: String,
    messages: [AIChatMessage],
    temperature: Double? = nil,
    maximumOutputTokens: Int? = nil,
    outputTokenParameter: OutputTokenParameter = .maxTokens,
    thinking: AIProviderThinkingOption? = nil,
    reasoningEffort: String? = nil,
    stream: Bool? = nil,
    streamOptions: AIChatStreamOptions? = nil,
    tools: [AIToolDefinition]? = nil,
    toolChoice: AIToolChoice? = nil,
    responseFormat: AIStructuredOutputFormat? = nil
  ) {
    self.model = model
    self.messages = messages
    self.temperature = temperature
    self.maximumOutputTokens = maximumOutputTokens
    self.outputTokenParameter = outputTokenParameter
    self.thinking = thinking
    self.reasoningEffort = reasoningEffort
    self.stream = stream
    self.streamOptions = streamOptions
    self.tools = tools
    self.toolChoice = toolChoice
    self.responseFormat = responseFormat
  }

  private enum CodingKeys: String, CodingKey {
    case model
    case messages
    case temperature
    case maximumOutputTokens = "max_tokens"
    case maximumCompletionTokens = "max_completion_tokens"
    case thinking
    case reasoningEffort = "reasoning_effort"
    case stream
    case streamOptions = "stream_options"
    case tools
    case toolChoice = "tool_choice"
    case responseFormat = "response_format"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let completionTokens = try container.decodeIfPresent(Int.self, forKey: .maximumCompletionTokens)
    let legacyTokens = try container.decodeIfPresent(Int.self, forKey: .maximumOutputTokens)
    self.init(
      model: try container.decode(String.self, forKey: .model),
      messages: try container.decode([AIChatMessage].self, forKey: .messages),
      temperature: try container.decodeIfPresent(Double.self, forKey: .temperature),
      maximumOutputTokens: completionTokens ?? legacyTokens,
      outputTokenParameter: completionTokens == nil ? .maxTokens : .maxCompletionTokens,
      thinking: try container.decodeIfPresent(AIProviderThinkingOption.self, forKey: .thinking),
      reasoningEffort: try container.decodeIfPresent(String.self, forKey: .reasoningEffort),
      stream: try container.decodeIfPresent(Bool.self, forKey: .stream),
      streamOptions: try container.decodeIfPresent(
        AIChatStreamOptions.self, forKey: .streamOptions),
      tools: try container.decodeIfPresent([AIToolDefinition].self, forKey: .tools),
      toolChoice: try container.decodeIfPresent(AIToolChoice.self, forKey: .toolChoice),
      responseFormat: try container.decodeIfPresent(
        AIStructuredOutputFormat.self, forKey: .responseFormat)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(model, forKey: .model)
    try container.encode(messages, forKey: .messages)
    try container.encodeIfPresent(temperature, forKey: .temperature)
    try container.encodeIfPresent(
      maximumOutputTokens,
      forKey: outputTokenParameter == .maxCompletionTokens
        ? .maximumCompletionTokens : .maximumOutputTokens
    )
    try container.encodeIfPresent(thinking, forKey: .thinking)
    try container.encodeIfPresent(reasoningEffort, forKey: .reasoningEffort)
    try container.encodeIfPresent(stream, forKey: .stream)
    try container.encodeIfPresent(streamOptions, forKey: .streamOptions)
    try container.encodeIfPresent(tools, forKey: .tools)
    try container.encodeIfPresent(toolChoice, forKey: .toolChoice)
    try container.encodeIfPresent(responseFormat, forKey: .responseFormat)
  }

}

public struct AIChatStreamOptions: Codable, Hashable, Sendable {
  public var includeUsage: Bool

  public init(includeUsage: Bool) {
    self.includeUsage = includeUsage
  }

  private enum CodingKeys: String, CodingKey {
    case includeUsage = "include_usage"
  }
}

public struct AIChatCompletionResult: Hashable, Sendable {
  public var content: String
  public var toolCalls: [AIToolCall]
  public var rawModel: String?
  public var tokenUsage: AIChatTokenUsage?
  public var finishReason: AIChatFinishReason?

  public var isTruncated: Bool { finishReason?.isTruncated == true }

  public init(
    content: String,
    toolCalls: [AIToolCall] = [],
    rawModel: String? = nil,
    tokenUsage: AIChatTokenUsage? = nil,
    finishReason: AIChatFinishReason? = nil
  ) {
    self.content = content
    self.toolCalls = toolCalls
    self.rawModel = rawModel
    self.tokenUsage = tokenUsage
    self.finishReason = finishReason
  }
}

public struct AIChatStreamUpdate: Hashable, Sendable {
  public var contentDelta: String
  public var toolCallDeltas: [AIToolCallDelta]
  /// Complete accumulated snapshots, ordered by the provider's tool-call index.
  public var toolCalls: [AIToolCall]
  public var tokenUsage: AIChatTokenUsage?
  public var isFinished: Bool
  public var finishReason: AIChatFinishReason?

  public var isTruncated: Bool { finishReason?.isTruncated == true }

  public init(
    contentDelta: String,
    toolCallDeltas: [AIToolCallDelta] = [],
    toolCalls: [AIToolCall] = [],
    tokenUsage: AIChatTokenUsage? = nil,
    isFinished: Bool = false,
    finishReason: AIChatFinishReason? = nil
  ) {
    self.contentDelta = contentDelta
    self.toolCallDeltas = toolCallDeltas
    self.toolCalls = toolCalls
    self.tokenUsage = tokenUsage
    self.isFinished = isFinished
    self.finishReason = finishReason
  }
}

public struct AIChatTokenUsage: Codable, Hashable, Sendable {
  public var promptTokens: Int?
  public var completionTokens: Int?
  public var totalTokens: Int?

  public init(
    promptTokens: Int? = nil,
    completionTokens: Int? = nil,
    totalTokens: Int? = nil
  ) {
    self.promptTokens = promptTokens
    self.completionTokens = completionTokens
    self.totalTokens = totalTokens
  }

  public var displayText: String {
    if let totalTokens, let promptTokens, let completionTokens {
      return "\(totalTokens) tokens · 输入 \(promptTokens) · 输出 \(completionTokens)"
    }
    if let totalTokens {
      return "\(totalTokens) tokens"
    }
    if let completionTokens {
      return "输出 \(completionTokens) tokens"
    }
    if let promptTokens {
      return "输入 \(promptTokens) tokens"
    }
    return "token 统计不可用"
  }
}

public enum AIChatAutomaticReplayPolicy: String, Codable, Equatable, Sendable {
  case never
  case beforeContent
}

/// Bounds automatic recovery after a stream has already exposed plain text.
///
/// A continuation is a new request, but it is still bound to the original
/// prepared request's authorization deadline. Keeping this policy separate
/// from the pre-content replay policy makes the extra request explicit and
/// lets callers turn it off without changing the older transport retry rules.
public struct AIChatPartialTextRecoveryPolicy: Equatable, Sendable {
  /// Maximum number of continuation requests for one original stream.
  public var maximumRecoveryCount: Int
  /// Maximum number of characters copied into the continuation checkpoint.
  public var checkpointCharacterCount: Int
  /// Maximum prefix held while resolving an overlap at the continuation edge.
  public var overlapProbeCharacterCount: Int

  public init(
    maximumRecoveryCount: Int = 1,
    checkpointCharacterCount: Int = 8_192,
    overlapProbeCharacterCount: Int = 8_192
  ) {
    self.maximumRecoveryCount = max(0, maximumRecoveryCount)
    self.checkpointCharacterCount = max(256, checkpointCharacterCount)
    self.overlapProbeCharacterCount = max(256, overlapProbeCharacterCount)
  }

  public static let `default` = AIChatPartialTextRecoveryPolicy()
  public static let disabled = AIChatPartialTextRecoveryPolicy(maximumRecoveryCount: 0)
}

public struct AIChatNetworkRecoveryPolicy: Equatable, Sendable {
  public var firstByteTimeout: TimeInterval
  public var resourceTimeout: TimeInterval
  public var maximumAutomaticRetryCount: Int
  public var automaticRetryBaseDelay: TimeInterval
  public var maximumAutomaticRetryAfterDelay: TimeInterval
  /// Interactive requests allow one network attempt per automatic authorization.
  /// Re-enabling replay must be an explicit caller policy decision.
  public var automaticReplay: AIChatAutomaticReplayPolicy
  /// Connection tests and capability probes have their own non-interactive
  /// policy so changing interactive authorization semantics is not global.
  public var nonInteractiveAutomaticReplay: AIChatAutomaticReplayPolicy
  /// Explicit, bounded recovery for a stream that already yielded plain text.
  /// This is independent from pre-content transport replay and is still bound
  /// by the prepared request's authorization deadline.
  public var partialTextRecovery: AIChatPartialTextRecoveryPolicy

  public init(
    firstByteTimeout: TimeInterval = 45,
    resourceTimeout: TimeInterval = 300,
    maximumAutomaticRetryCount: Int = 1,
    automaticRetryBaseDelay: TimeInterval = 0.5,
    maximumAutomaticRetryAfterDelay: TimeInterval = 5,
    automaticReplay: AIChatAutomaticReplayPolicy = .never,
    nonInteractiveAutomaticReplay: AIChatAutomaticReplayPolicy = .beforeContent,
    partialTextRecovery: AIChatPartialTextRecoveryPolicy = .default
  ) {
    self.firstByteTimeout = max(0.001, firstByteTimeout)
    self.resourceTimeout = max(self.firstByteTimeout, resourceTimeout)
    self.maximumAutomaticRetryCount = max(0, maximumAutomaticRetryCount)
    self.automaticRetryBaseDelay = max(0, automaticRetryBaseDelay)
    self.maximumAutomaticRetryAfterDelay = max(0, maximumAutomaticRetryAfterDelay)
    self.automaticReplay = automaticReplay
    self.nonInteractiveAutomaticReplay = nonInteractiveAutomaticReplay
    self.partialTextRecovery = partialTextRecovery
  }

  public static let `default` = AIChatNetworkRecoveryPolicy()
}
