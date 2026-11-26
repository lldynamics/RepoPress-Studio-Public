import Foundation
import PublishingAICore
import PublishingCoreSupport
import PublishingMarkdownCore

/// Prompt allowance measured with the client’s model limits and tokenizer.
struct AIPublishingPromptBudget: Sendable {
  /// Extra framing for text-only prompt estimates.
  static let messageOverheadTokens = 16

  private let requestBudget: AIChatRequestTokenBudget
  let promptTokenLimit: Int
  var tokenizer: LocalBPETokenizer { requestBudget.tokenizer }

  init(model: String, requestedOutputTokens: Int? = nil, appendedSystemPrompt: String = "") {
    self.init(
      budget: AIChatRequestTokenBudget(model: model),
      requestedOutputTokens: requestedOutputTokens,
      appendedSystemPrompt: appendedSystemPrompt
    )
  }

  init(
    budget: AIChatRequestTokenBudget,
    requestedOutputTokens: Int? = nil,
    appendedSystemPrompt: String = ""
  ) {
    let outputReserve = budget.fit(messages: [], requestedOutputTokens: requestedOutputTokens)
      .outputTokenBudget
    let limit = min(
      budget.promptTokenLimit, budget.contextWindow - budget.safetyMargin - outputReserve)
    let framing = appendedSystemPrompt.isEmpty ? 0 : Self.messageOverheadTokens
    let available = max(0, limit - framing)
    requestBudget = budget
    promptTokenLimit =
      available
      - min(
        available, budget.tokenizer.promptTokenCount(appendedSystemPrompt))
  }

  init(
    client: AIChatCompletionClient,
    config: AIProviderConfig,
    purpose: AIProviderRequestPurpose,
    modelBudget: AIModelBudgetSnapshot? = nil
  ) {
    let settings = config.resolvedAdvancedSettings
    let isInteractive = purpose == .interactiveChat
    let outputLimit = isInteractive ? settings.normalizedMaximumOutputTokens : nil
    self.init(
      budget: client.requestTokenBudget(for: config, modelBudget: modelBudget),
      requestedOutputTokens: outputLimit ?? (config.usesAnthropicAPI ? 4_096 : nil),
      appendedSystemPrompt: isInteractive ? settings.normalizedSystemPrompt : ""
    )
  }

  static var standard: AIPublishingPromptBudget { AIPublishingPromptBudget(model: "") }

  func tokenCount(_ text: String) -> Int {
    tokenizer.promptTokenCount(text)
  }

  func remainingTokens(afterMessages messages: [String]) -> Int {
    var remaining = promptTokenLimit
    for text in messages {
      remaining = max(0, remaining - Self.messageOverheadTokens)
      remaining -= min(remaining, tokenCount(text))
      if remaining == 0 { break }
    }
    return remaining
  }

  func remainingTokens(afterMessages messages: [AIChatMessage]) -> Int {
    max(0, promptTokenLimit - requestBudget.tokenCount(of: messages))
  }
}

struct AIArticleBodyWindow: Equatable, Sendable {
  let text: String
  let isTruncated: Bool
}

/// Fits a whole Markdown body or describes the omissions in an excerpt.
struct AIArticleBodyWindowService: Sendable {
  static let minimumSectionExcerptCharacters = 40
  static let omissionMarker = "[…]"
  private static let notice =
    "（正文未全文发送。“[…]”表示省略原文。只依据已提供的内容作答。）"
  private static let shortNotice = "正文未全文发送。"

  let tokenizer: LocalBPETokenizer

  func window(
    for body: String,
    focus: AIArticleBodyWindowFocus,
    maximumTokens: Int
  ) -> AIArticleBodyWindow {
    guard maximumTokens > 0 else {
      return AIArticleBodyWindow(text: "", isTruncated: !body.isEmpty)
    }
    let limit = maximumTokens
    let totalTokens = tokenizer.promptTokenCount(body)
    guard totalTokens > limit else {
      return AIArticleBodyWindow(text: body, isTruncated: false)
    }

    let fallback =
      [Self.notice, Self.shortNotice, Self.omissionMarker].first {
        tokenizer.promptTokenCount($0) <= limit
      } ?? ""
    let fixedTokens = tokenizer.promptTokenCount(fallback)
    let available = limit - fixedTokens
    guard available > 0, fallback == Self.notice || fallback == Self.shortNotice else {
      return AIArticleBodyWindow(text: fallback, isTruncated: true)
    }

    let document = AIArticleBodyOutline(markdown: body)
    let count = body.count
    let estimate = Int(Double(count) * (Double(available) / Double(totalTokens)))
    let prefix = fallback + "\n\n"
    let excerpt = fittingWindow(
      maximumTokens: limit, estimatedCharacters: estimate, fixedTokens: fixedTokens
    ) { characters in
      switch focus {
      case .tail:
        let outline = document.outlineText(maximumCharacters: characters / 4)
        let tail = tailExcerpt(body, characters: max(0, characters - outline.count))
        let head = outline.isEmpty ? "" : "文章大纲（各级标题）：\n\(outline)\n\n"
        return prefix + head + "正文末尾：\n" + tail
      case .outline:
        return prefix + "分段摘录（保留各级标题）：\n"
          + sectionExcerpts(document.sections, characters: characters)
      }
    }

    // If the outline and labels consumed the budget, use the remaining
    // allowance for the article ending itself.
    let tail =
      focus == .tail && excerpt == nil
      ? fittingWindow(
        maximumTokens: limit, estimatedCharacters: estimate, fixedTokens: fixedTokens
      ) { prefix + tailExcerpt(body, characters: $0) }
      : nil
    return AIArticleBodyWindow(text: excerpt ?? tail ?? fallback, isTruncated: true)
  }

  private func fittingWindow(
    maximumTokens: Int,
    estimatedCharacters: Int,
    fixedTokens: Int,
    render: (Int) -> String
  ) -> String? {
    var characters = max(1, estimatedCharacters)
    for _ in 0..<8 {
      let candidate = render(characters)
      let candidateTokens = tokenizer.promptTokenCount(candidate)
      if candidateTokens <= maximumTokens { return candidate }
      guard characters > 1 else { return nil }
      let scale = Double(maximumTokens - fixedTokens) / Double(candidateTokens - fixedTokens)
      characters = max(1, min(characters - 1, Int(Double(characters) * scale * 0.95)))
    }
    return nil
  }

  private func tailExcerpt(_ markdown: String, characters: Int) -> String {
    let excerpt = markdown.suffix(characters)
    guard excerpt.startIndex > markdown.startIndex else { return String(excerpt) }
    let leading = excerpt.prefix(characters / 3)
    let cut =
      leading.firstIndex(where: \.isNewline).map { excerpt.index(after: $0) }
      ?? excerpt.startIndex
    return Self.omissionMarker + "\n" + excerpt[cut...]
  }

  /// Give short sections enough space for their complete text before dividing
  /// the remaining allowance evenly among the longer sections.
  private func sectionExcerpts(
    _ sections: [AIArticleBodyOutline.Section],
    characters: Int
  ) -> String {
    var remaining = characters
    let markerLength = Self.omissionMarker.count + 1
    for section in sections {
      let overhead = (section.heading?.count ?? 0) + markerLength + 3
      guard overhead <= remaining else {
        return AIArticleBodyOutline.outlineText(of: sections, maximumCharacters: characters)
      }
      remaining -= overhead
    }

    let allocations = sectionAllocations(lengths: sections.map(\.contentLength), total: remaining)
    return sections.indices.compactMap { index in
      let section = sections[index]
      let allocation = allocations[index]
      var lines = section.heading.map { [$0] } ?? []
      if section.contentLength <= allocation {
        if !section.content.isEmpty { lines.append(section.content) }
      } else if allocation >= Self.minimumSectionExcerptCharacters {
        lines += [
          headExcerpt(section.content, characters: allocation), Substring(Self.omissionMarker),
        ]
      } else {
        lines.append(Substring(Self.omissionMarker))
      }
      return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }

  private func sectionAllocations(lengths: [Int], total: Int) -> [Int] {
    let shortestFirst = lengths.indices.sorted { lengths[$0] < lengths[$1] }
    var allocations = Array(repeating: 0, count: lengths.count)
    var remaining = total
    for (offset, index) in shortestFirst.enumerated() {
      let share = remaining / (lengths.count - offset)
      let allocation = min(lengths[index], share)
      allocations[index] = allocation
      remaining -= allocation
    }
    return allocations
  }

  private func headExcerpt(_ text: Substring, characters: Int) -> Substring {
    let excerpt = text.prefix(characters)
    let trailing = excerpt.suffix(characters / 3)
    let end = trailing.lastIndex(where: \.isNewline) ?? excerpt.endIndex
    return excerpt[..<end]
  }
}

private struct AIArticleBodyOutline: Sendable {
  struct Section: Sendable {
    let heading: Substring?
    let content: Substring
    let contentLength: Int

    init(heading: Substring?, content: Substring) {
      self.heading = heading
      self.content = content
      contentLength = content.count
    }
  }

  let sections: [Section]

  init(markdown: String) {
    let codeBlocks = MarkdownCodeRangeScanner.scan(markdown).blockRanges
    var blockIndex = 0
    var sections: [Section] = []
    var heading: Substring?
    var contentStart = markdown.startIndex
    var lineStart = markdown.startIndex
    var utf16Offset = 0
    while lineStart < markdown.endIndex {
      let lineEnd = markdown[lineStart...].firstIndex(where: \.isNewline) ?? markdown.endIndex
      let nextLineStart = lineEnd == markdown.endIndex ? lineEnd : markdown.index(after: lineEnd)
      defer {
        utf16Offset += markdown[lineStart..<nextLineStart].utf16.count
        lineStart = nextLineStart
      }
      while blockIndex < codeBlocks.count, NSMaxRange(codeBlocks[blockIndex]) <= utf16Offset {
        blockIndex += 1
      }
      guard blockIndex == codeBlocks.count || utf16Offset < codeBlocks[blockIndex].location,
        let nextHeading = Self.heading(in: markdown[lineStart..<lineEnd])
      else { continue }
      if heading != nil || contentStart < lineStart {
        sections.append(
          Section(heading: heading, content: Self.trimNewlines(markdown[contentStart..<lineStart]))
        )
      }
      heading = nextHeading
      contentStart = nextLineStart
    }
    if heading != nil || contentStart < markdown.endIndex {
      sections.append(
        Section(heading: heading, content: Self.trimNewlines(markdown[contentStart...])))
    }
    self.sections = sections
  }

  func outlineText(maximumCharacters: Int) -> String {
    Self.outlineText(of: sections, maximumCharacters: maximumCharacters)
  }

  static func outlineText(of sections: [Section], maximumCharacters: Int) -> String {
    var lines: [Substring] = []
    var remaining = maximumCharacters
    let marker = Substring(AIArticleBodyWindowService.omissionMarker)
    for section in sections {
      guard let heading = section.heading else { continue }
      if heading.count + 1 > remaining {
        if remaining >= marker.count { lines.append(marker) }
        break
      }
      lines.append(heading)
      remaining -= heading.count + 1
    }
    return lines.joined(separator: "\n")
  }

  private static func heading(in line: Substring) -> Substring? {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return nil }
    let trimmed = line.dropFirst(indent)
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard let separator = rest.first, separator == " " || separator == "\t",
      rest.contains(where: { !$0.isWhitespace })
    else { return nil }
    return trimmed
  }

  private static func trimNewlines(_ content: Substring) -> Substring {
    let start = content.firstIndex(where: { !$0.isNewline }) ?? content.endIndex
    guard let end = content.lastIndex(where: { !$0.isNewline }) else { return content[start...] }
    return content[start...end]
  }
}

extension LocalBPETokenizer {
  fileprivate func promptTokenCount(_ text: String) -> Int {
    usesConservativeFallback ? Self.conservativeTokenCount(text) : tokenCount(text)
  }
}
