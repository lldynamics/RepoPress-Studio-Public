import Foundation

public struct AIPublishingChatDraftParagraph: Identifiable, Hashable, Sendable {
  public var id: String
  public var title: String
  public var text: String
  public var range: NSRange

  public init(id: String, title: String, text: String, range: NSRange) {
    self.id = id
    self.title = title
    self.text = text
    self.range = range
  }
}

public enum AIPublishingChatDraftParagraphParser {
  public static func extract(from markdown: String) -> [AIPublishingChatDraftParagraph] {
    var paragraphs: [AIPublishingChatDraftParagraph] = []
    var currentLines: [String] = []
    var currentStart: Int?
    var currentEnd: Int?
    let nsMarkdown = markdown as NSString

    func flush() {
      guard let start = currentStart, let end = currentEnd, !currentLines.isEmpty else {
        currentLines.removeAll()
        currentStart = nil
        currentEnd = nil
        return
      }

      let rawText = currentLines.joined(separator: "\n")
      let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
      defer {
        currentLines.removeAll()
        currentStart = nil
        currentEnd = nil
      }

      guard trimmed.count >= 6 else {
        return
      }

      let safeEnd = min(end, nsMarkdown.length)
      let range = NSRange(location: start, length: max(0, safeEnd - start))
      paragraphs.append(
        AIPublishingChatDraftParagraph(
          id: "\(range.location)-\(range.length)",
          title: title(for: trimmed, index: paragraphs.count),
          text: trimmed,
          range: range
        )
      )
    }

    var location = 0
    while location < nsMarkdown.length {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      nsMarkdown.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )
      let line = nsMarkdown.substring(
        with: NSRange(location: lineStart, length: max(0, contentsEnd - lineStart))
      )
      if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        flush()
      } else {
        if currentStart == nil {
          currentStart = lineStart
        }
        currentLines.append(line)
        currentEnd = contentsEnd
      }
      let nextLocation = max(lineEnd, lineStart + 1)
      if nextLocation <= location { break }
      location = nextLocation
    }

    flush()
    return Array(paragraphs.prefix(40))
  }

  private static func title(for text: String, index: Int) -> String {
    let firstLine = text.components(separatedBy: .newlines).first ?? text
    let cleaned =
      firstLine
      .replacingOccurrences(
        of: #"^\s*(?:#{1,6}\s*|[-*+]\s+|>\s*|\d+[\).）、]\s*)"#,
        with: "",
        options: .regularExpression
      )
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = "段落 \(index + 1)"
    guard !cleaned.isEmpty else {
      return fallback
    }
    return cleaned.count > 36 ? "\(cleaned.prefix(36))..." : cleaned
  }
}
