import Foundation

struct RSSParsedSearchQuery: Equatable, Sendable {
  struct PositiveClause: Equatable, Sendable {
    let ftsExpression: String
    let isExactPhrase: Bool
    let value: String
    let requiresSubstringScan: Bool
  }

  struct ExcludedTerm: Equatable, Sendable {
    let value: String
    let isExactPhrase: Bool
    let requiresSubstringScan: Bool
  }

  let positiveFTSQuery: String?
  let excludedFTSQuery: String?
  let positiveGroups: [[PositiveClause]]
  let excludedTerms: [ExcludedTerm]

  var isEmpty: Bool {
    positiveGroups.isEmpty && excludedTerms.isEmpty
  }

  var requiresSubstringScan: Bool {
    positiveGroups.contains { group in group.contains(where: \.requiresSubstringScan) }
      || excludedTerms.contains(where: \.requiresSubstringScan)
  }
}

enum RSSReaderFTSQueryBuilder {
  private enum Token: Equatable {
    case word(String)
    case phrase(String)
    case excludedWord(String)
    case excludedPhrase(String)
    case orOperator
  }

  static func ftsQuery(for normalizedSearch: String) -> String {
    let parsed = parse(normalizedSearch)
    if let positive = parsed.positiveFTSQuery {
      return positive
    }
    return ""
  }

  static func parse(_ rawQuery: String) -> RSSParsedSearchQuery {
    let trimmed =
      rawQuery
      .replacingOccurrences(of: "\0", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return RSSParsedSearchQuery(
        positiveFTSQuery: nil,
        excludedFTSQuery: nil,
        positiveGroups: [],
        excludedTerms: []
      )
    }

    let tokens = tokenize(trimmed)
    var orGroups: [[RSSParsedSearchQuery.PositiveClause]] = [[]]
    var excludedTerms: [RSSParsedSearchQuery.ExcludedTerm] = []
    var excludedFTSExpressions: [String] = []

    for token in tokens {
      switch token {
      case .orOperator:
        if let last = orGroups.last, !last.isEmpty {
          orGroups.append([])
        }
      case .word(let value):
        guard let literal = sanitizedLiteral(value) else { continue }
        let clause = RSSParsedSearchQuery.PositiveClause(
          ftsExpression: "\"\(literal)\"*",
          isExactPhrase: false,
          value: value,
          requiresSubstringScan: containsCJKScalar(literal)
        )
        orGroups[orGroups.count - 1].append(clause)
      case .phrase(let value):
        guard let literal = sanitizedLiteral(value) else { continue }
        let normalizedPhrase = normalizedWhitespace(literal)
        let clause = RSSParsedSearchQuery.PositiveClause(
          ftsExpression: "\"\(literal)\"",
          isExactPhrase: true,
          value: normalizedPhrase,
          requiresSubstringScan: containsCJKScalar(normalizedPhrase)
        )
        orGroups[orGroups.count - 1].append(clause)
      case .excludedWord(let value):
        guard let literal = sanitizedLiteral(value) else { continue }
        excludedTerms.append(
          RSSParsedSearchQuery.ExcludedTerm(
            value: value,
            isExactPhrase: false,
            requiresSubstringScan: containsCJKScalar(literal)
          )
        )
        excludedFTSExpressions.append("\"\(literal)\"*")
      case .excludedPhrase(let value):
        guard let literal = sanitizedLiteral(value) else { continue }
        let normalizedPhrase = normalizedWhitespace(literal)
        excludedTerms.append(
          RSSParsedSearchQuery.ExcludedTerm(
            value: normalizedPhrase,
            isExactPhrase: true,
            requiresSubstringScan: containsCJKScalar(normalizedPhrase)
          )
        )
        excludedFTSExpressions.append("\"\(literal)\"")
      }
    }

    let nonEmptyGroups = orGroups.filter { !$0.isEmpty }
    let positiveFTSQuery: String?
    if nonEmptyGroups.isEmpty {
      positiveFTSQuery = nil
    } else if nonEmptyGroups.count == 1 {
      positiveFTSQuery = nonEmptyGroups[0].map(\.ftsExpression).joined(separator: " AND ")
    } else {
      positiveFTSQuery =
        nonEmptyGroups
        .map { group in
          let joined = group.map(\.ftsExpression).joined(separator: " AND ")
          return group.count > 1 ? "(\(joined))" : joined
        }
        .joined(separator: " OR ")
    }

    let excludedFTSQuery =
      excludedFTSExpressions.isEmpty
      ? nil
      : excludedFTSExpressions.joined(separator: " OR ")

    return RSSParsedSearchQuery(
      positiveFTSQuery: positiveFTSQuery,
      excludedFTSQuery: excludedFTSQuery,
      positiveGroups: nonEmptyGroups,
      excludedTerms: excludedTerms
    )
  }

  static func matches(searchableText: String, query: String) -> Bool {
    let parsed = parse(query)
    guard !parsed.isEmpty else { return true }

    for excluded in parsed.excludedTerms {
      if contains(searchableText, needle: excluded.value, exactPhrase: excluded.isExactPhrase) {
        return false
      }
    }

    guard !parsed.positiveGroups.isEmpty else { return true }
    return parsed.positiveGroups.contains { group in
      group.allSatisfy { clause in
        contains(searchableText, needle: clause.value, exactPhrase: clause.isExactPhrase)
      }
    }
  }

  private static func contains(_ haystack: String, needle: String, exactPhrase: Bool) -> Bool {
    let sanitizedNeedle = needle.replacingOccurrences(of: "\0", with: "")
    guard !sanitizedNeedle.isEmpty else { return true }
    if exactPhrase {
      let normalizedHaystack =
        haystack
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      let normalizedNeedle =
        sanitizedNeedle
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      guard !normalizedNeedle.isEmpty else { return true }
      return normalizedHaystack.range(
        of: normalizedNeedle,
        options: [.caseInsensitive, .diacriticInsensitive]
      ) != nil
    }
    return haystack.range(of: sanitizedNeedle, options: [.caseInsensitive, .diacriticInsensitive])
      != nil
  }

  private static func tokenize(_ source: String) -> [Token] {
    var tokens: [Token] = []
    var index = source.startIndex

    while index < source.endIndex {
      while index < source.endIndex, source[index].isWhitespace {
        index = source.index(after: index)
      }
      guard index < source.endIndex else { break }

      var isExcluded = false
      if source[index] == "-",
        source.index(after: index) < source.endIndex,
        !source[source.index(after: index)].isWhitespace
      {
        isExcluded = true
        index = source.index(after: index)
      }

      if source[index] == "\"" {
        let contentStart = source.index(after: index)
        if let closingQuote = source[contentStart...].firstIndex(of: "\"") {
          let phrase = String(source[contentStart..<closingQuote])
            .trimmingCharacters(in: .whitespacesAndNewlines)
          index = source.index(after: closingQuote)
          guard !phrase.isEmpty else { continue }
          tokens.append(isExcluded ? .excludedPhrase(phrase) : .phrase(phrase))
          continue
        }
      }

      var wordEnd = index
      while wordEnd < source.endIndex, !source[wordEnd].isWhitespace {
        wordEnd = source.index(after: wordEnd)
      }
      let word = String(source[index..<wordEnd])
      index = wordEnd
      guard !word.isEmpty else { continue }

      if !isExcluded, word == "OR" {
        tokens.append(.orOperator)
      } else {
        tokens.append(isExcluded ? .excludedWord(word) : .word(word))
      }
    }

    return tokens
  }

  private static func sanitizedLiteral(_ value: String) -> String? {
    let cleaned =
      value
      .replacingOccurrences(of: "\0", with: "")
      .replacingOccurrences(of: "\"", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : cleaned
  }

  private static func normalizedWhitespace(_ value: String) -> String {
    value
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  static func containsCJKScalar(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      switch scalar.value {
      case 0x1100...0x11FF,
        0x3040...0x30FF,
        0x3130...0x318F,
        0x31F0...0x31FF,
        0x3400...0x4DBF,
        0x4E00...0x9FFF,
        0xAC00...0xD7AF,
        0xF900...0xFAFF,
        0x20000...0x2FA1F:
        return true
      default:
        return false
      }
    }
  }
}
