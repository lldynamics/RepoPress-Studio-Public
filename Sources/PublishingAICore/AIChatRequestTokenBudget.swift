import Foundation
import PublishingCoreSupport

/// A bounded, local request-context planner.  It deliberately owns no
/// provider state: model context windows are a conservative local table and
/// callers may override one when a provider has advertised a different limit.
public struct AIChatRequestTokenBudget: Sendable {
  public static let unknownModelContextWindow = 8_192
  public static let defaultSafetyMargin = 128

  public let model: String
  public let contextWindow: Int
  public let safetyMargin: Int
  public let modelLimits: AIModelTokenLimits?
  public let tokenizer: LocalBPETokenizer

  public var promptTokenLimit: Int {
    max(1, min(modelLimits?.maxInputTokens ?? Int.max, contextWindow - safetyMargin))
  }

  public init(
    model: String,
    contextWindow: Int? = nil,
    modelLimits: AIModelTokenLimits? = nil,
    safetyMargin: Int = Self.defaultSafetyMargin,
    tokenizer: LocalBPETokenizer? = nil
  ) {
    self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    self.modelLimits = modelLimits
    self.contextWindow = max(
      1, contextWindow ?? modelLimits?.contextWindow ?? Self.contextWindow(forModel: model))
    self.safetyMargin = min(max(0, safetyMargin), max(0, self.contextWindow - 1))
    self.tokenizer = tokenizer ?? LocalBPETokenizer(model: model)
  }

  /// Endpoint-aware bounds for preview, transport and continuation. A gateway
  /// reusing the same name retains its own limits or the unknown-model fallback.
  init(model: String, config: AIProviderConfig, modelLimits: AIModelTokenLimits?) {
    guard config.usesOfficialLuna(model) else {
      self.init(model: model, modelLimits: modelLimits)
      return
    }
    self.init(
      model: model,
      modelLimits: AIModelTokenLimits(
        contextWindow: min(modelLimits?.contextWindow ?? OpenAILuna.context, OpenAILuna.context),
        maxInputTokens: modelLimits?.maxInputTokens,
        maxOutputTokens: min(modelLimits?.maxOutputTokens ?? OpenAILuna.output, OpenAILuna.output)))
  }

  /// The table intentionally chooses the smaller common limit for ambiguous
  /// provider aliases.  Unknown models use 8k, so a request is compacted
  /// before a small/local endpoint can reject it with a context-window error.
  public static func contextWindow(forModel model: String) -> Int {
    let value = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !value.isEmpty else { return unknownModelContextWindow }

    if value.contains("1000k") || value.contains("1m") || value.contains("gemini") {
      return 1_000_000
    }
    if value.contains("200k") || value.contains("claude") {
      return 200_000
    }
    if value.contains("128k")
      || value.contains("gpt-4o") || value.contains("gpt-4.1") || value.contains("gpt-5")
      || value.hasPrefix("o1") || value.hasPrefix("o3") || value.hasPrefix("o4")
      || value.contains("codex")
    {
      return 128_000
    }
    if value.contains("64k") || value.contains("deepseek") {
      return 64_000
    }
    if value.contains("32k") || value.contains("moonshot") || value.contains("kimi") {
      return 32_000
    }
    if value.contains("16k") || value.contains("gpt-4") || value.contains("gpt-3.5") {
      return 16_384
    }
    if value.contains("llama") || value.contains("mistral") || value.contains("qwen") {
      return 8_192
    }
    return unknownModelContextWindow
  }

  public static func contextWindow(for model: String) -> Int {
    contextWindow(forModel: model)
  }

  public static func formatTokenCount(_ tokens: Int) -> String {
    if tokens >= 1_000_000 {
      let millions = Double(tokens) / 1_000_000.0
      return millions.truncatingRemainder(dividingBy: 1) == 0
        ? "\(Int(millions))M" : String(format: "%.1fM", millions)
    } else if tokens >= 1_000 {
      let thousands = Double(tokens) / 1_000.0
      return thousands.truncatingRemainder(dividingBy: 1) == 0
        ? "\(Int(thousands))k" : String(format: "%.0fk", thousands)
    } else {
      return "\(tokens)"
    }
  }

  public static func formattedContextWindow(forModel model: String) -> String {
    formatTokenCount(contextWindow(forModel: model))
  }

  public struct Result: Sendable {
    public let messages: [AIChatMessage]
    public let promptTokenCount: Int
    public let outputTokenBudget: Int
    public let contextWindow: Int
    public let safetyMargin: Int
    public let maximumInputTokens: Int?
    public let didTrim: Bool
    public let tokenizerPrecision: LocalBPETokenizer.Precision

    public var fitsContextWindow: Bool {
      promptTokenCount <= (maximumInputTokens ?? Int.max)
        && promptTokenCount <= contextWindow - safetyMargin
        && outputTokenBudget <= contextWindow - safetyMargin - promptTokenCount
    }
  }

  /// Compacts messages before they are encoded or sent.  The first system
  /// instruction and the latest user message are mandatory; older turns are
  /// admitted newest-first and then restored to their original order.  Other
  /// system messages (normally explicit/knowledge context) are retained when
  /// possible and clipped at paragraph boundaries before history is dropped.
  public func fit(
    messages: [AIChatMessage],
    requestedOutputTokens: Int? = nil,
    additionalPromptTokens: Int = 0
  ) -> Result {
    let requiredPrompt = addingTokens(
      requiredPromptTokens(for: messages), max(0, additionalPromptTokens))
    let outputBudget = min(
      resolvedOutputBudget(requestedOutputTokens),
      max(1, contextWindow - safetyMargin - min(requiredPrompt, contextWindow - safetyMargin))
    )
    let promptLimit = max(
      1,
      min(promptTokenLimit, contextWindow - safetyMargin - outputBudget)
        - min(Int.max - 1, max(0, additionalPromptTokens))
    )
    guard !messages.isEmpty else {
      return Result(
        messages: [],
        promptTokenCount: max(0, additionalPromptTokens),
        outputTokenBudget: max(
          1,
          min(outputBudget, max(1, contextWindow - safetyMargin - max(0, additionalPromptTokens)))
        ),
        contextWindow: contextWindow,
        safetyMargin: safetyMargin,
        maximumInputTokens: modelLimits?.maxInputTokens,
        didTrim: false,
        tokenizerPrecision: tokenizer.precision
      )
    }

    let firstSystemIndex = messages.firstIndex { $0.role.lowercased() == "system" }
    let latestUserIndex = messages.lastIndex { $0.role.lowercased() == "user" }
    let trailingToolIndexes = trailingToolGroup(in: messages)
    let trailingToolSet = Set(trailingToolIndexes)
    let mandatoryToolMinimum = mandatoryTrailingToolMinimum(
      in: messages,
      indexes: trailingToolIndexes
    )

    var selected: [Int: AIChatMessage] = [:]
    var used = 0

    // Allocate the mandatory messages first. If their full text cannot
    // fit, split the remaining prompt budget so none of them disappears.
    if let firstSystemIndex {
      let first = messages[firstSystemIndex]
      let fullCost = messageTokenCount(first)
      let reserveForLatest =
        latestUserIndex.map {
          messageTokenCount(clippedMessage(messages[$0], maximumTokens: minimumMessageTokens))
        } ?? 0
      let allowance = max(
        minimumMessageTokens,
        promptLimit - reserveForLatest - mandatoryToolMinimum
      )
      let fitted =
        fullCost <= allowance
        ? first
        : clippedMessage(first, maximumTokens: allowance)
      selected[firstSystemIndex] = fitted
      used += messageTokenCount(fitted)
    }

    if let latestUserIndex, latestUserIndex != firstSystemIndex {
      let latest = messages[latestUserIndex]
      let allowance = max(
        minimumMessageTokens,
        promptLimit - used - mandatoryToolMinimum
      )
      let fitted =
        messageTokenCount(latest) <= allowance
        ? latest
        : clippedMessage(latest, maximumTokens: allowance)
      selected[latestUserIndex] = fitted
      used += messageTokenCount(fitted)
    }

    admitTrailingToolGroup(
      trailingToolIndexes,
      from: messages,
      into: &selected,
      used: &used,
      promptLimit: promptLimit
    )

    // Put explicit/knowledge system context ahead of old conversation turns.
    // A context message can be reduced to its head and tail at paragraph
    // boundaries, preserving source labels and the newest citation material.
    let contextIndexes = messages.indices.filter { index in
      index != firstSystemIndex
        && index != latestUserIndex
        && !trailingToolSet.contains(index)
        && messages[index].role.lowercased() == "system"
    }
    for index in contextIndexes {
      let remaining = promptLimit - used
      guard remaining >= minimumMessageTokens else { break }
      let message = messages[index]
      let cost = messageTokenCount(message)
      let fitted =
        cost <= remaining
        ? message
        : clippedMessage(message, maximumTokens: remaining)
      guard messageTokenCount(fitted) > messageOverhead else { continue }
      selected[index] = fitted
      used += messageTokenCount(fitted)
    }

    // Sliding window: newest turns win, but stop on the first turn that
    // cannot fit so older turns are never spliced across a missing gap.
    for index in messages.indices.reversed() {
      guard selected[index] == nil else { continue }
      guard messages[index].role.lowercased() != "system" else { continue }
      let remaining = promptLimit - used
      guard remaining >= minimumMessageTokens else { break }
      let group = protocolGroup(containing: index, in: messages)
      guard group.allSatisfy({ selected[$0] == nil }) else { continue }
      let groupCost = group.reduce(0) { $0 + messageTokenCount(messages[$1]) }
      guard groupCost <= remaining else { break }
      for groupIndex in group {
        selected[groupIndex] = messages[groupIndex]
      }
      used += groupCost
    }

    // If a large context consumed the allowance needed by the latest user
    // turn, restore that mandatory turn by evicting optional messages from
    // oldest to newest. This also handles very small injected test windows.
    if let latestUserIndex, selected[latestUserIndex] == nil {
      var remaining = promptLimit
      let mandatorySystem = firstSystemIndex.flatMap { selected[$0] }
      if let mandatorySystem {
        remaining -= messageTokenCount(mandatorySystem)
      }
      for toolIndex in trailingToolIndexes {
        if let toolMessage = selected[toolIndex] {
          remaining -= messageTokenCount(toolMessage)
        }
      }
      let fitted = clippedMessage(
        messages[latestUserIndex],
        maximumTokens: max(
          minimumMessageTokens,
          remaining
        ))
      for index in selected.keys.sorted()
      where index != firstSystemIndex && !trailingToolSet.contains(index) {
        selected.removeValue(forKey: index)
      }
      selected[latestUserIndex] = fitted
    }

    let boundedMessages = selected.keys.sorted().compactMap { selected[$0] }
    let promptTokenCount =
      addingTokens(
        boundedMessages.reduce(0) { $0 + messageTokenCount($1) },
        max(0, additionalPromptTokens))
    let didModifyMessage = selected.contains { index, message in
      message != messages[index]
    }
    let didTrim =
      boundedMessages.count != messages.count
      || didModifyMessage
      || promptTokenCount > contextWindow - safetyMargin - outputBudget

    // A conservative token limit is the final invariant. The clipping logic
    // above works in whole messages first; this last pass handles a mandatory
    // system/user pair whose overhead alone exceeds a tiny test window.
    let finalMessages: [AIChatMessage]
    if promptTokenCount <= addingTokens(promptLimit, max(0, additionalPromptTokens)) {
      finalMessages = boundedMessages
    } else {
      finalMessages = finalClip(
        boundedMessages,
        maximumTokens: promptLimit
      )
    }
    let finalPromptTokenCount =
      addingTokens(
        finalMessages.reduce(0) { $0 + messageTokenCount($1) },
        max(0, additionalPromptTokens))
    let finalOutputBudget = max(
      1,
      min(
        outputBudget,
        contextWindow - safetyMargin - min(finalPromptTokenCount, contextWindow - safetyMargin - 1)
      )
    )

    return Result(
      messages: finalMessages,
      promptTokenCount: finalPromptTokenCount,
      outputTokenBudget: finalOutputBudget,
      contextWindow: contextWindow,
      safetyMargin: safetyMargin,
      maximumInputTokens: modelLimits?.maxInputTokens,
      didTrim: didTrim || finalMessages.count != messages.count,
      tokenizerPrecision: tokenizer.precision
    )
  }

  func requiredPromptTokens(for messages: [AIChatMessage]) -> Int {
    let requiredIndexes = Set(
      [
        messages.firstIndex { $0.role.lowercased() == "system" },
        messages.lastIndex { $0.role.lowercased() == "user" },
      ].compactMap { $0 } + trailingToolGroup(in: messages))
    return requiredIndexes.reduce(0) {
      $0 + messageTokenCount(clippedMessage(messages[$1], maximumTokens: minimumMessageTokens))
    }
  }

  public func tokenCount(of messages: [AIChatMessage]) -> Int {
    messages.reduce(0) { $0 + messageTokenCount($1) }
  }

  /// Clips one text value with the same tokenizer and paragraph-aware policy
  /// used by request compaction. Continuation checkpoints use this before they
  /// become mandatory protocol messages.
  public func fitText(_ text: String, maximumTokens: Int) -> String {
    clipText(text, maximumTokens: maximumTokens)
  }

  /// Fits a continuation checkpoint while preserving the newest incomplete
  /// sentence at the end rather than the older head of the checkpoint.
  public func fitTextSuffix(_ text: String, maximumTokens: Int) -> String {
    guard !text.isEmpty, maximumTokens > 0 else { return "" }
    guard tokenizer.tokenCount(text) > maximumTokens else { return text }

    let scalars = Array(text.unicodeScalars)
    let marker = "…"
    var low = 0
    var high = scalars.count
    var best = ""
    while low <= high {
      let middle = (low + high) / 2
      let suffix = String(String.UnicodeScalarView(scalars.suffix(middle)))
      let candidate = marker + suffix
      if tokenizer.tokenCount(candidate) <= maximumTokens {
        best = candidate
        low = middle + 1
      } else {
        high = middle - 1
      }
    }
    return best
  }

  /// Estimates provider-side schema overhead without serializing credentials
  /// or sending anything. JSON encoding is intentionally local and bounded by
  /// the caller's own tool/response-format values.
  public func additionalPromptTokens(
    tools: [AIToolDefinition]?,
    responseFormat: AIStructuredOutputFormat?,
    toolChoice: AIToolChoice? = nil
  ) -> Int {
    let encoder = JSONEncoder()
    var tokenCount = 0
    if let tools, let data = try? encoder.encode(tools) {
      tokenCount += tokenizer.tokenCount(String(decoding: data, as: UTF8.self))
    }
    if let responseFormat, let data = try? encoder.encode(responseFormat) {
      tokenCount += tokenizer.tokenCount(String(decoding: data, as: UTF8.self))
    }
    if let toolChoice, let data = try? encoder.encode(toolChoice) {
      tokenCount += tokenizer.tokenCount(String(decoding: data, as: UTF8.self))
    }
    return tokenCount
  }

  // MARK: - Counting and clipping

  let messageOverhead = 4
  let minimumMessageTokens = 5

  private func addingTokens(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? Int.max : sum
  }

  private func toolTokenCount(_ calls: [AIToolCall]) -> Int {
    calls.reduce(0) {
      $0
        + max(
          128,
          tokenizer.tokenCount($1.id) + tokenizer.tokenCount($1.function.name)
            + tokenizer.tokenCount($1.function.arguments) + 16)
    }
  }

  private func resolvedOutputBudget(_ requested: Int?) -> Int {
    let fallback = min(2_048, max(256, contextWindow / 8))
    return max(
      1,
      min(
        requested ?? fallback, modelLimits?.maxOutputTokens ?? Int.max,
        max(1, contextWindow - safetyMargin - 1)))
  }

  func messageTokenCount(_ message: AIChatMessage) -> Int {
    var count = messageOverhead + tokenizer.tokenCount(message.role)
    switch message.content {
    case .none:
      break
    case .text(let text):
      count += tokenizer.tokenCount(text)
    case .parts(let parts):
      for part in parts {
        switch part.type {
        case .text:
          count += tokenizer.tokenCount(part.text ?? "")
        case .imageURL:
          // Image payload tokens are provider-specific. This deliberately
          // over-approximates them so an image cannot consume the output
          // reserve unnoticed.
          count += 1_536
        }
      }
    }
    if let toolCalls = message.toolCalls {
      count += toolTokenCount(toolCalls)
    }
    if let toolCallID = message.toolCallID {
      count += tokenizer.tokenCount(toolCallID)
    }
    return count
  }

  /// Tool-call messages form one protocol transaction. Selecting one without
  /// its matching `tool` result can make an otherwise bounded request invalid,
  /// so history admission always handles the transaction atomically.
  func protocolGroup(
    containing index: Int,
    in messages: [AIChatMessage]
  ) -> [Int] {
    let message = messages[index]
    var result: Set<Int> = [index]
    if let toolCallID = message.toolCallID?.nilIfEmpty {
      for candidate in messages.indices where candidate < index {
        guard let calls = messages[candidate].toolCalls else { continue }
        if calls.contains(where: { $0.id == toolCallID }) {
          result.insert(candidate)
        }
      }
    }
    let calls = result.flatMap { messages[$0].toolCalls ?? [] }
    if !calls.isEmpty {
      let callIDs = Set(calls.map(\.id))
      let firstCallIndex = result.min() ?? index
      for candidate in messages.indices where candidate > firstCallIndex {
        guard messages[candidate].role.lowercased() == "tool",
          let toolCallID = messages[candidate].toolCallID,
          callIDs.contains(toolCallID)
        else { continue }
        result.insert(candidate)
      }
    }
    return result.sorted()
  }

  func clippedMessage(
    _ message: AIChatMessage,
    maximumTokens: Int
  ) -> AIChatMessage {
    var clipped = message
    let imageAllowance = message.contentParts.reduce(0) { partial, part in
      partial + (part.type == .imageURL ? 1_536 : 0)
    }
    let toolAllowance =
      toolTokenCount(message.toolCalls ?? [])
      + (message.toolCallID.map { tokenizer.tokenCount($0) } ?? 0)
    let contentLimit = max(
      1,
      maximumTokens
        - messageOverhead
        - tokenizer.tokenCount(message.role)
        - imageAllowance
        - toolAllowance
    )
    switch message.content {
    case .text(let text):
      clipped.content = .text(clipText(text, maximumTokens: contentLimit))
    case .parts(let parts):
      let text = parts.compactMap { $0.type == .text ? $0.text : nil }.joined()
      let boundedText = clipText(text, maximumTokens: contentLimit)
      let imageParts = parts.filter { $0.type == .imageURL }
      var boundedParts: [AIChatMessageContentPart] = []
      if !boundedText.isEmpty {
        boundedParts.append(.text(boundedText))
      }
      boundedParts.append(contentsOf: imageParts)
      clipped.content = boundedParts.isEmpty ? nil : .parts(boundedParts)
    case .none:
      break
    }
    // Tool calls and image parts are atomic protocol material. They are kept
    // intact while ordinary text is clipped; optional history containing them
    // is admitted only as a whole message by the sliding-window pass.
    return clipped
  }

  private func clipText(_ text: String, maximumTokens: Int) -> String {
    guard !text.isEmpty, maximumTokens > 0 else { return "" }
    guard tokenizer.tokenCount(text) > maximumTokens else { return text }

    let paragraphs =
      text
      .components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let marker = "\n…\n"
    if paragraphs.count >= 2 {
      var head = paragraphs[0]
      var tail = paragraphs[paragraphs.count - 1]
      var candidate = head + marker + tail
      while tokenizer.tokenCount(candidate) > maximumTokens {
        if tokenizer.tokenCount(head) >= tokenizer.tokenCount(tail), head.count > 1 {
          head = String(head.dropLast(max(1, head.count / 8)))
        } else if tail.count > 1 {
          tail = String(tail.dropFirst(max(1, tail.count / 8)))
        } else {
          break
        }
        candidate = head + marker + tail
      }
      if tokenizer.tokenCount(candidate) <= maximumTokens {
        return candidate
      }
    }

    // One oversized paragraph has no safe paragraph boundary. Binary search
    // Unicode scalar boundaries, then keep both ends with an explicit marker.
    let scalars = Array(text.unicodeScalars)
    var low = 0
    var high = scalars.count
    var best = ""
    while low <= high {
      let middle = (low + high) / 2
      let prefix = String(String.UnicodeScalarView(scalars.prefix(middle)))
      if tokenizer.tokenCount(prefix) <= maximumTokens {
        best = prefix
        low = middle + 1
      } else {
        high = middle - 1
      }
    }
    if best.isEmpty { return String(text.prefix(1)) }
    return best
  }
}

extension AIChatMessage {
  fileprivate var contentParts: [AIChatMessageContentPart] {
    guard case .parts(let parts)? = content else { return [] }
    return parts
  }
}
