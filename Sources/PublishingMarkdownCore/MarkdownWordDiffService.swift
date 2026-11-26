import Foundation

public enum MarkdownWordDiffKind: String, Hashable, Sendable {
  case unchanged
  case removed
  case added
}

public struct MarkdownWordDiffSegment: Identifiable, Hashable, Sendable {
  public let id: Int
  public let kind: MarkdownWordDiffKind
  public var text: String

  public init(id: Int, kind: MarkdownWordDiffKind, text: String) {
    self.id = id
    self.kind = kind
    self.text = text
  }
}

public struct MarkdownWordDiffSummary: Hashable, Sendable {
  public let segments: [MarkdownWordDiffSegment]
  public let removedTokenCount: Int
  public let addedTokenCount: Int
  public let beforeCharacterCount: Int
  public let afterCharacterCount: Int

  public init(
    segments: [MarkdownWordDiffSegment],
    removedTokenCount: Int,
    addedTokenCount: Int,
    beforeCharacterCount: Int,
    afterCharacterCount: Int
  ) {
    self.segments = segments
    self.removedTokenCount = removedTokenCount
    self.addedTokenCount = addedTokenCount
    self.beforeCharacterCount = beforeCharacterCount
    self.afterCharacterCount = afterCharacterCount
  }

  public var characterDelta: Int {
    afterCharacterCount - beforeCharacterCount
  }

  public var hasChanges: Bool {
    removedTokenCount > 0 || addedTokenCount > 0 || segments.contains { $0.kind != .unchanged }
  }
}

/// Word- and phrase-aware inline diff for Markdown selection rewrites.
///
/// Preserves exact text reconstruction: concatenating `.unchanged` + `.removed`
/// yields `before`, and concatenating `.unchanged` + `.added` yields `after`.
public enum MarkdownWordDiffService {
  private static let maximumDirectAlignmentCells = 65_536

  public static func compare(before: String, after: String) -> MarkdownWordDiffSummary {
    let beforeCount = before.count
    let afterCount = after.count
    if before == after {
      let segments =
        before.isEmpty
        ? []
        : [MarkdownWordDiffSegment(id: 0, kind: .unchanged, text: before)]
      return MarkdownWordDiffSummary(
        segments: segments,
        removedTokenCount: 0,
        addedTokenCount: 0,
        beforeCharacterCount: beforeCount,
        afterCharacterCount: afterCount
      )
    }

    let beforeTokens = tokenize(before)
    let afterTokens = tokenize(after)
    var rawOps: [(MarkdownWordDiffKind, String)] = []

    if canAlignDirectly(beforeCount: beforeTokens.count, afterCount: afterTokens.count) {
      appendTokenDiff(before: beforeTokens, after: afterTokens, into: &rawOps)
    } else {
      appendLineChunkedDiff(before: before, after: after, into: &rawOps)
    }

    var removedTokens = 0
    var addedTokens = 0
    for (kind, token) in rawOps where isCountableContentToken(token) {
      switch kind {
      case .removed:
        removedTokens += 1
      case .added:
        addedTokens += 1
      case .unchanged:
        break
      }
    }

    let coalesced = coalesceSegments(from: rawOps)
    return MarkdownWordDiffSummary(
      segments: coalesced,
      removedTokenCount: removedTokens,
      addedTokenCount: addedTokens,
      beforeCharacterCount: beforeCount,
      afterCharacterCount: afterCount
    )
  }

  // MARK: - Tokenization

  static func tokenize(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var tokens: [String] = []
    var index = text.startIndex

    while index < text.endIndex {
      let character = text[index]
      if character.isNewline {
        tokens.append(String(character))
        index = text.index(after: index)
        continue
      }

      if character.isWhitespace {
        let start = index
        index = text.index(after: index)
        while index < text.endIndex, text[index].isWhitespace, !text[index].isNewline {
          index = text.index(after: index)
        }
        tokens.append(String(text[start..<index]))
        continue
      }

      if isASCIIWordCharacter(character) {
        let start = index
        index = text.index(after: index)
        while index < text.endIndex, isASCIIWordCharacter(text[index]) {
          index = text.index(after: index)
        }
        tokens.append(String(text[start..<index]))
        continue
      }

      if isRepeatedMarkdownDelimiter(character) {
        let start = index
        index = text.index(after: index)
        while index < text.endIndex, text[index] == character {
          index = text.index(after: index)
        }
        tokens.append(String(text[start..<index]))
        continue
      }

      tokens.append(String(character))
      index = text.index(after: index)
    }

    return tokens
  }

  private static func isASCIIWordCharacter(_ character: Character) -> Bool {
    guard character.isASCII else { return false }
    return character.isLetter || character.isNumber || character == "_"
  }

  private static func isRepeatedMarkdownDelimiter(_ character: Character) -> Bool {
    character == "*" || character == "`" || character == "~" || character == "#" || character == "="
  }

  private static func isCountableContentToken(_ token: String) -> Bool {
    !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func canAlignDirectly(beforeCount: Int, afterCount: Int) -> Bool {
    guard beforeCount < maximumDirectAlignmentCells, afterCount < maximumDirectAlignmentCells else {
      return false
    }
    let (product, overflow) = (beforeCount + 1).multipliedReportingOverflow(by: afterCount + 1)
    return !overflow && product <= maximumDirectAlignmentCells
  }

  // MARK: - Token & Line Alignment

  private static func appendTokenDiff(
    before: [String],
    after: [String],
    into output: inout [(MarkdownWordDiffKind, String)]
  ) {
    var prefixCount = 0
    let maxPrefix = min(before.count, after.count)
    while prefixCount < maxPrefix, before[prefixCount] == after[prefixCount] {
      output.append((.unchanged, before[prefixCount]))
      prefixCount += 1
    }

    var suffixCount = 0
    let maxSuffix = min(before.count, after.count) - prefixCount
    while suffixCount < maxSuffix,
      before[before.count - 1 - suffixCount] == after[after.count - 1 - suffixCount]
    {
      suffixCount += 1
    }

    let beforeMid = Array(before[prefixCount..<(before.count - suffixCount)])
    let afterMid = Array(after[prefixCount..<(after.count - suffixCount)])

    if beforeMid.isEmpty {
      for token in afterMid {
        output.append((.added, token))
      }
    } else if afterMid.isEmpty {
      for token in beforeMid {
        output.append((.removed, token))
      }
    } else if canAlignDirectly(beforeCount: beforeMid.count, afterCount: afterMid.count) {
      appendLCSOperations(before: beforeMid, after: afterMid, into: &output)
    } else {
      for token in beforeMid {
        output.append((.removed, token))
      }
      for token in afterMid {
        output.append((.added, token))
      }
    }

    if suffixCount > 0 {
      for token in before.suffix(suffixCount) {
        output.append((.unchanged, token))
      }
    }
  }

  private static func appendLCSOperations(
    before: [String],
    after: [String],
    into output: inout [(MarkdownWordDiffKind, String)]
  ) {
    let width = after.count + 1
    var lengths = [Int](repeating: 0, count: (before.count + 1) * width)

    for i in stride(from: before.count - 1, through: 0, by: -1) {
      for j in stride(from: after.count - 1, through: 0, by: -1) {
        let cell = i * width + j
        if before[i] == after[j] {
          lengths[cell] = lengths[cell + width + 1] + 1
        } else {
          lengths[cell] = max(lengths[cell + width], lengths[cell + 1])
        }
      }
    }

    var i = 0
    var j = 0
    var pendingRemoved: [String] = []
    var pendingAdded: [String] = []

    func flushPending() {
      for token in pendingRemoved {
        output.append((.removed, token))
      }
      for token in pendingAdded {
        output.append((.added, token))
      }
      pendingRemoved.removeAll(keepingCapacity: true)
      pendingAdded.removeAll(keepingCapacity: true)
    }

    while i < before.count || j < after.count {
      if i < before.count, j < after.count, before[i] == after[j] {
        flushPending()
        output.append((.unchanged, before[i]))
        i += 1
        j += 1
      } else if i < before.count,
        j == after.count || lengths[(i + 1) * width + j] >= lengths[i * width + j + 1]
      {
        pendingRemoved.append(before[i])
        i += 1
      } else if j < after.count {
        pendingAdded.append(after[j])
        j += 1
      }
    }
    flushPending()
  }

  private static func appendLineChunkedDiff(
    before: String,
    after: String,
    into output: inout [(MarkdownWordDiffKind, String)]
  ) {
    let beforeLines = splitPreservingLineEndings(before)
    let afterLines = splitPreservingLineEndings(after)
    let difference = afterLines.difference(from: beforeLines)
    let removedOffsets = Set(
      difference.removals.compactMap { change -> Int? in
        guard case .remove(let offset, _, _) = change else { return nil }
        return offset
      }
    )
    let addedOffsets = Set(
      difference.insertions.compactMap { change -> Int? in
        guard case .insert(let offset, _, _) = change else { return nil }
        return offset
      }
    )

    var beforeIndex = 0
    var afterIndex = 0
    while beforeIndex < beforeLines.count || afterIndex < afterLines.count {
      if beforeIndex < beforeLines.count,
        afterIndex < afterLines.count,
        !removedOffsets.contains(beforeIndex),
        !addedOffsets.contains(afterIndex),
        beforeLines[beforeIndex] == afterLines[afterIndex]
      {
        for token in tokenize(beforeLines[beforeIndex]) {
          output.append((.unchanged, token))
        }
        beforeIndex += 1
        afterIndex += 1
        continue
      }

      var removedChunk: [String] = []
      var addedChunk: [String] = []
      while beforeIndex < beforeLines.count, removedOffsets.contains(beforeIndex) {
        removedChunk.append(beforeLines[beforeIndex])
        beforeIndex += 1
      }
      while afterIndex < afterLines.count, addedOffsets.contains(afterIndex) {
        addedChunk.append(afterLines[afterIndex])
        afterIndex += 1
      }

      if removedChunk.isEmpty, addedChunk.isEmpty {
        if beforeIndex < beforeLines.count {
          removedChunk.append(beforeLines[beforeIndex])
          beforeIndex += 1
        }
        if afterIndex < afterLines.count {
          addedChunk.append(afterLines[afterIndex])
          afterIndex += 1
        }
      }

      let pairCount = max(removedChunk.count, addedChunk.count)
      for pairIndex in 0..<pairCount {
        let left = pairIndex < removedChunk.count ? removedChunk[pairIndex] : ""
        let right = pairIndex < addedChunk.count ? addedChunk[pairIndex] : ""
        appendTokenDiff(before: tokenize(left), after: tokenize(right), into: &output)
      }
    }
  }

  private static func splitPreservingLineEndings(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    var lines: [String] = []
    var lineStart = text.startIndex
    var index = text.startIndex
    while index < text.endIndex {
      if text[index].isNewline {
        let next = text.index(after: index)
        lines.append(String(text[lineStart..<next]))
        lineStart = next
        index = next
      } else {
        index = text.index(after: index)
      }
    }
    if lineStart < text.endIndex {
      lines.append(String(text[lineStart..<text.endIndex]))
    }
    return lines
  }

  private static func coalesceSegments(
    from operations: [(MarkdownWordDiffKind, String)]
  ) -> [MarkdownWordDiffSegment] {
    var segments: [MarkdownWordDiffSegment] = []
    for (kind, text) in operations where !text.isEmpty {
      if let lastIndex = segments.indices.last, segments[lastIndex].kind == kind {
        segments[lastIndex].text += text
      } else {
        segments.append(MarkdownWordDiffSegment(id: segments.count, kind: kind, text: text))
      }
    }
    return segments
  }
}
