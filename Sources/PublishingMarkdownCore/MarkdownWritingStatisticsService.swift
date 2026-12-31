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
    var before: [String]? = []
    let oldCount = scan(previous, units: &before).writingUnitCount
    var after: [String]? = before == nil ? nil : []
    let newCount = scan(current, units: &after).writingUnitCount
    let net = newCount - oldCount
    guard let old = before, let new = after else {
      return MarkdownSavedBodyChange(currentWritingUnits: newCount, netWritingUnits: net)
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

  public static func statistics(in text: String) -> MarkdownWritingStatistics {
    var units: [String]?
    return scan(text, units: &units)
  }

  /// Drop the bounded diff tokens as soon as only net counts can be reported.
  private static func scan(_ text: String, units: inout [String]?) -> MarkdownWritingStatistics {
    var han = 0
    var words = 0
    var insideWord = false
    var word = ""
    func flush() {
      if !word.isEmpty {
        units?.append(word)
        word = ""
      }
      insideWord = false
    }
    for scalar in text.unicodeScalars {
      // The basic CJK unified block is entirely ideographic. Leave all
      // extensions, compatibility forms and symbols to Unicode properties.
      if (0x4E00...0x9FFF).contains(scalar.value)
        || (!scalar.isASCII && scalar.properties.isIdeographic)
      {
        flush()
        han += 1
        if han + words > maximumRecordedDiffUnits { units = nil }
        units?.append(String(scalar))
      } else if isWordScalar(scalar) {
        if !insideWord {
          words += 1
          insideWord = true
          if han + words > maximumRecordedDiffUnits { units = nil }
        }
        if units != nil { word.unicodeScalars.append(scalar) }
      } else if !scalar.isASCII && isCombiningMark(scalar) {
        if insideWord && units != nil { word.unicodeScalars.append(scalar) }
      } else {
        flush()
      }
    }
    flush()
    return MarkdownWritingStatistics(hanCharacterCount: han, wordCount: words)
  }

  private static let wordScalars = CharacterSet.alphanumerics

  // ASCII has no ideographs or combining marks. Use the Unicode character
  // set for the remaining scalars after the scanner has counted ideographs.
  private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 48...57, 65...90, 97...122: true
    case 0...127: false
    default: wordScalars.contains(scalar)
    }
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
