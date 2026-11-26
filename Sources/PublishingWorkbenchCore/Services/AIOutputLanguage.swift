import Foundation
import NaturalLanguage
import PublishingMarkdownCore

/// The dominant language of the source prose, detected locally.
struct AIOutputLanguage: Equatable, Sendable {
  static let minimumLetterCount = 12
  static let maximumSampleCharacters = 6_000

  /// BCP 47 code such as `en` or `zh-Hans`.
  let languageCode: String?

  static func detect(_ candidates: String?...) -> AIOutputLanguage {
    for candidate in candidates {
      guard let candidate, let code = dominantLanguageCode(in: candidate) else { continue }
      return AIOutputLanguage(languageCode: code)
    }
    return AIOutputLanguage(languageCode: nil)
  }

  static func detect(for request: AIPublishingActionRequest) -> AIOutputLanguage? {
    let kind = request.convergence?.canonicalActionKind ?? request.kind
    guard !kind.choosesOutputLanguage else { return nil }
    let draft = request.draft
    if request.contextRecipe == .selection {
      if case .rewriteSelection(let configuration) = request.convergence,
        let candidate = configuration.previousCandidate
      {
        return detect(candidate, request.selectedText, draft.title)
      }
      return detect(request.selectedText, draft.title)
    }
    let metadata = [draft.title, draft.summary].joined(separator: "\n")
    if kind == .pullRequestDescription {
      return detect(metadata)
    }
    return detect(draft.bodyMarkdown, metadata)
  }

  var promptInstruction: String {
    "输出语言：使用与原文相同的语言输出\(detectedClause)。代码、链接、专有名词和有固定格式要求的字段（如 slug）保持原样。"
  }

  var chatPromptInstruction: String {
    "输出语言：生成或改写可直接放进文章的内容（正文、标题、摘要、标签等）时，使用与原文相同的语言输出\(detectedClause)；与用户交流的说明文字可沿用用户提问的语言。"
  }

  var continuationPromptInstruction: String {
    "输出语言：使用与光标前文相同的语言续写\(detectedClause)。"
  }

  var displayName: String? {
    languageCode.flatMap { Locale(identifier: "zh-Hans").localizedString(forIdentifier: $0) }
  }

  private var detectedClause: String {
    displayName.map { "（本机检测原文主要语言为\($0)）" } ?? ""
  }

  private static func dominantLanguageCode(in text: String) -> String? {
    let proseSample = sampled(prose(in: text))
    let sample = AIOutboundPayloadPrivacyService().sanitize(proseSample).text.replacingOccurrences(
      of: #"\[(?:secret|(?:home|local) path|(?:local|preview|build) command) removed\]"#,
      with: " ",
      options: .regularExpression
    )
    guard sample.unicodeScalars.lazy.filter(\.properties.isAlphabetic).count >= minimumLetterCount
    else { return nil }

    let recognizer = NLLanguageRecognizer()
    recognizer.processString(sample)
    guard let language = recognizer.dominantLanguage, language != .undetermined else {
      return nil
    }
    return language.rawValue
  }

  private static func sampled(_ text: String) -> String {
    let count = text.count
    guard count > maximumSampleCharacters else { return text }
    let part = (maximumSampleCharacters - 2) / 3
    let middle = text.index(text.startIndex, offsetBy: (count - part) / 2)
    return [
      text.prefix(part),
      text[middle...].prefix(part),
      text.suffix(part),
    ].joined(separator: "\n")
  }

  private static func prose(in markdown: String) -> String {
    // Locate code in the complete source so samples do not start inside
    // a fence whose opening delimiter was outside their slice.
    let code = MarkdownCodeRangeScanner.scan(markdown).allRanges
    let source = markdown as NSString
    var cursor = 0
    var prose = ""
    for range in code {
      prose += source.substring(
        with: NSRange(location: cursor, length: range.location - cursor)
      )
      prose += "\n"
      cursor = NSMaxRange(range)
    }
    prose += source.substring(from: cursor)

    for pattern in [
      #"\]\([^\r\n)]*\)"#,
      #"(?m)^ {0,3}\[[^\]\r\n]+\]:[^\r\n]*"#,
      #"\]\[[^\]\r\n]*\]"#,
      #"(?i)\b(?:https?://|mailto:|www\.)[^\s<>]+"#,
      #"<[^>\r\n]+>"#,
    ] {
      prose = prose.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
    }
    return prose
  }
}
