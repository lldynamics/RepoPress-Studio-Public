import CryptoKit
import Foundation
import PublishingCoreSupport

public struct KnowledgeChunkingService: Sendable {
  private static let tokenizer = LocalBPETokenizer(encoding: .o200kBase)

  public var maximumChunkCharacters: Int
  public var overlapCharacters: Int

  public init(
    maximumChunkCharacters: Int = 1_400,
    overlapCharacters: Int = 160
  ) {
    self.maximumChunkCharacters = max(320, maximumChunkCharacters)
    self.overlapCharacters = min(max(0, overlapCharacters), self.maximumChunkCharacters / 3)
  }

  public func chunks(
    documentID: UUID,
    revisionID: UUID,
    sections: [KnowledgeExtractedSection]
  ) -> [KnowledgeChunk] {
    var output: [KnowledgeChunk] = []

    for section in sections {
      let normalized = Self.normalizedText(section.text)
      guard !normalized.isEmpty else { continue }

      let paragraphs = Self.splitParagraphsPreservingCodeFences(normalized)

      var buffer = ""
      for paragraph in paragraphs {
        if paragraph.count > maximumChunkCharacters {
          flush(
            &buffer,
            documentID: documentID,
            revisionID: revisionID,
            section: section,
            output: &output
          )
          appendLongParagraph(
            paragraph,
            documentID: documentID,
            revisionID: revisionID,
            section: section,
            output: &output
          )
          continue
        }

        let separator = buffer.isEmpty ? "" : "\n\n"
        if buffer.count + separator.count + paragraph.count > maximumChunkCharacters {
          let overlap = suffixForOverlap(buffer)
          flush(
            &buffer,
            documentID: documentID,
            revisionID: revisionID,
            section: section,
            output: &output
          )
          buffer = overlap
        }

        if !buffer.isEmpty {
          buffer += "\n\n"
        }
        buffer += paragraph
      }

      flush(
        &buffer,
        documentID: documentID,
        revisionID: revisionID,
        section: section,
        output: &output
      )
    }

    return output.enumerated().map { index, chunk in
      var numbered = chunk
      numbered.ordinal = index
      return numbered
    }
  }

  public static func normalizedText(_ text: String) -> String {
    text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .joined(separator: "\n")
      .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func contentHash(for data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  public static func contentHash(for text: String) -> String {
    contentHash(for: Data(text.utf8))
  }

  private static func splitParagraphsPreservingCodeFences(_ text: String) -> [String] {
    var paragraphs: [String] = []
    var currentLines: [String] = []
    var activeFence: Character?
    var activeFenceLength = 0

    func flushCurrent() {
      let joined = currentLines.joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      currentLines.removeAll(keepingCapacity: true)
      if !joined.isEmpty { paragraphs.append(joined) }
    }

    for line in text.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let fence = activeFence {
        currentLines.append(line)
        let runLength = trimmed.prefix { $0 == fence }.count
        if runLength >= activeFenceLength,
          trimmed.dropFirst(runLength).trimmingCharacters(in: .whitespaces).isEmpty
        {
          activeFence = nil
          activeFenceLength = 0
        }
        continue
      }

      if let first = trimmed.first, first == "`" || first == "~" {
        let runLength = trimmed.prefix { $0 == first }.count
        if runLength >= 3 {
          activeFence = first
          activeFenceLength = runLength
          currentLines.append(line)
          continue
        }
      }

      if trimmed.isEmpty {
        flushCurrent()
      } else {
        currentLines.append(line)
      }
    }
    flushCurrent()
    return paragraphs
  }

  private func appendLongParagraph(
    _ paragraph: String,
    documentID: UUID,
    revisionID: UUID,
    section: KnowledgeExtractedSection,
    output: inout [KnowledgeChunk]
  ) {
    var start = paragraph.startIndex
    while start < paragraph.endIndex {
      let hardEnd =
        paragraph.index(
          start,
          offsetBy: maximumChunkCharacters,
          limitedBy: paragraph.endIndex
        ) ?? paragraph.endIndex
      let end =
        hardEnd < paragraph.endIndex
        ? preferredSplitBoundary(in: paragraph, from: start, hardEnd: hardEnd)
        : hardEnd
      let text = String(paragraph[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        output.append(
          makeChunk(
            text,
            documentID: documentID,
            revisionID: revisionID,
            section: section,
            ordinal: output.count
          ))
      }
      guard end < paragraph.endIndex else { break }
      let overlapTarget =
        paragraph.index(
          end,
          offsetBy: -overlapCharacters,
          limitedBy: start
        ) ?? end
      start = overlapTarget > start ? overlapTarget : end
    }
  }

  private func preferredSplitBoundary(
    in paragraph: String,
    from start: String.Index,
    hardEnd: String.Index
  ) -> String.Index {
    let minOffset = max(1, (maximumChunkCharacters * 65) / 100)
    guard
      let searchFloor = paragraph.index(start, offsetBy: minOffset, limitedBy: hardEnd),
      searchFloor < hardEnd
    else { return hardEnd }

    if let newlineRange = paragraph.range(
      of: "\n",
      options: .backwards,
      range: searchFloor..<hardEnd
    ) {
      return newlineRange.upperBound
    }

    var cursor = hardEnd
    var fallbackWhitespace: String.Index?
    while cursor > searchFloor {
      let prev = paragraph.index(before: cursor)
      let ch = paragraph[prev]
      if "。！？；".contains(ch) {
        return cursor
      }
      if ".!?".contains(ch), cursor < paragraph.endIndex, paragraph[cursor].isWhitespace {
        return cursor
      }
      if fallbackWhitespace == nil, ch.isWhitespace {
        fallbackWhitespace = cursor
      }
      cursor = prev
    }
    return fallbackWhitespace ?? hardEnd
  }

  private func flush(
    _ buffer: inout String,
    documentID: UUID,
    revisionID: UUID,
    section: KnowledgeExtractedSection,
    output: inout [KnowledgeChunk]
  ) {
    let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
    buffer = ""
    guard !text.isEmpty else { return }
    output.append(
      makeChunk(
        text,
        documentID: documentID,
        revisionID: revisionID,
        section: section,
        ordinal: output.count
      ))
  }

  private func makeChunk(
    _ text: String,
    documentID: UUID,
    revisionID: UUID,
    section: KnowledgeExtractedSection,
    ordinal: Int
  ) -> KnowledgeChunk {
    KnowledgeChunk(
      documentID: documentID,
      revisionID: revisionID,
      ordinal: ordinal,
      headingPath: section.headingPath?.nilIfEmpty,
      locator: section.locator?.nilIfEmpty,
      content: text,
      tokenEstimate: max(1, Self.tokenizer.tokenCount(text)),
      contentHash: Self.contentHash(for: text),
      visualAnchor: section.visualAnchor
    )
  }

  private func suffixForOverlap(_ text: String) -> String {
    guard overlapCharacters > 0, text.count > overlapCharacters else { return "" }
    let start = text.index(text.endIndex, offsetBy: -overlapCharacters)
    let suffix = String(text[start...])
    if let paragraphBoundary = suffix.range(of: "\n\n") {
      return String(suffix[paragraphBoundary.upperBound...])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return suffix.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
