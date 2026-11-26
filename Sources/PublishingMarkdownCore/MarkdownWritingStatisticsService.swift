import Foundation

public struct MarkdownWritingStatistics: Equatable, Sendable {
  public let hanCharacterCount: Int
  public let wordCount: Int

  public init(hanCharacterCount: Int, wordCount: Int) {
    self.hanCharacterCount = max(0, hanCharacterCount)
    self.wordCount = max(0, wordCount)
  }

  /// One Chinese ideograph counts as one writing unit; other text is counted by word.
  public var writingUnitCount: Int {
    hanCharacterCount + wordCount
  }

  public var estimatedReadingMinutes: Int {
    guard writingUnitCount > 0 else { return 0 }
    let chineseMinutes =
      Double(hanCharacterCount)
      / Double(MarkdownWritingStatisticsService.chineseCharactersPerMinute)
    let otherLanguageMinutes =
      Double(wordCount)
      / Double(MarkdownWritingStatisticsService.otherLanguageWordsPerMinute)
    return max(1, Int(ceil(chineseMinutes + otherLanguageMinutes)))
  }

  public static let empty = MarkdownWritingStatistics(
    hanCharacterCount: 0,
    wordCount: 0
  )
}

public struct MarkdownSavedBodyChange: Equatable, Sendable {
  public let currentWritingUnits: Int
  public let netWritingUnits: Int
  public var addedWritingUnits: Int?
  public var removedWritingUnits: Int?
}

public enum MarkdownWritingStatisticsService {
  public static let chineseCharactersPerMinute = 500
  public static let otherLanguageWordsPerMinute = 250

  /// Bounds expensive sequence comparisons. A larger/disjoint rewrite retains
  /// its observed net length but leaves separate insertion/deletion totals unknown.
  private static let maximumRecordedDiffUnits = 25_000
  private static let maximumRecordedDiffWork = 4_000_000

  public static func savedBodyChange(from previous: String, to current: String)
    -> MarkdownSavedBodyChange
  {
    let old = writingUnits(in: previous)
    let new = writingUnits(in: current)
    let net = new.count - old.count
    guard old.count <= maximumRecordedDiffUnits, new.count <= maximumRecordedDiffUnits else {
      return MarkdownSavedBodyChange(currentWritingUnits: new.count, netWritingUnits: net)
    }
    var prefix = 0
    while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < min(old.count, new.count) - prefix,
      old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
    { suffix += 1 }
    let removed = Array(old[prefix..<(old.count - suffix)])
    let inserted = Array(new[prefix..<(new.count - suffix)])
    guard removed.count == 0 || inserted.count <= maximumRecordedDiffWork / removed.count else {
      return MarkdownSavedBodyChange(currentWritingUnits: new.count, netWritingUnits: net)
    }
    var additions = 0
    var deletions = 0
    for change in inserted.difference(from: removed) {
      switch change {
      case .insert: additions += 1
      case .remove: deletions += 1
      }
    }
    return MarkdownSavedBodyChange(
      currentWritingUnits: new.count, netWritingUnits: net,
      addedWritingUnits: additions, removedWritingUnits: deletions)
  }

  private static func writingUnits(in text: String) -> [String] {
    var units: [String] = []
    var word = ""
    func flushWord() {
      if !word.isEmpty {
        units.append(word)
        word = ""
      }
    }
    for scalar in text.unicodeScalars {
      if scalar.properties.isIdeographic {
        flushWord()
        units.append(String(scalar))
      } else if isWordScalar(scalar) {
        word.unicodeScalars.append(scalar)
      } else if isCombiningMark(scalar) {
        if !word.isEmpty { word.unicodeScalars.append(scalar) }
      } else {
        flushWord()
      }
    }
    flushWord()
    return units
  }

  public static func statistics(in text: String) -> MarkdownWritingStatistics {
    var hanCharacterCount = 0
    var wordCount = 0
    var isInsideWord = false

    for scalar in text.unicodeScalars {
      if scalar.properties.isIdeographic {
        hanCharacterCount += 1
        isInsideWord = false
      } else if isWordScalar(scalar) {
        if !isInsideWord {
          wordCount += 1
          isInsideWord = true
        }
      } else if !isCombiningMark(scalar) {
        isInsideWord = false
      }
    }

    return MarkdownWritingStatistics(
      hanCharacterCount: hanCharacterCount,
      wordCount: wordCount
    )
  }

  private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
    !scalar.properties.isIdeographic && CharacterSet.alphanumerics.contains(scalar)
  }

  private static func isCombiningMark(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark:
      return true
    default:
      return false
    }
  }
}
