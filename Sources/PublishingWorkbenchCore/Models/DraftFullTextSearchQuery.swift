import Foundation
import PublishingDomainContracts

public enum DraftFullTextSearchField: String, CaseIterable, Hashable, Sendable {
  case title
  case summary
  case body
  case slug
  case tags
  case categories
  case authors
  case repositoryPath

  /// Shared by the query parser, the article list and the command palette.
  public var queryPrefix: String {
    switch self {
    case .title: "title:"
    case .summary: "summary:"
    case .body: "body:"
    case .slug: "slug:"
    case .tags: "tag:"
    case .categories: "category:"
    case .authors: "author:"
    case .repositoryPath: "path:"
    }
  }
}

public struct DraftFullTextSearchQuery: Equatable, Sendable {
  struct Criteria: Equatable, Sendable {
    var text: [String] = []
    var fields: [DraftFullTextSearchField: [String]] = [:]
    var statuses = Set<DraftStatus>()
    var visibilities = Set<ArticleVisibility>()
    var before: Date?
    var after: Date?

    var isEmpty: Bool {
      text.isEmpty && fields.isEmpty && statuses.isEmpty && visibilities.isEmpty
        && before == nil && after == nil
    }

    mutating func add(_ token: Token) -> Bool {
      let text = token.text
      guard !token.literal, let colon = text.firstIndex(of: ":") else {
        appendUnique(text, to: &self.text)
        return true
      }

      let prefix = text[...colon].lowercased()
      let value = text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
      if let field = DraftFullTextSearchField.allCases.first(where: { $0.queryPrefix == prefix }) {
        guard !value.isEmpty else { return false }
        appendUnique(value, to: &fields[field, default: []])
        return true
      }

      switch prefix {
      case "status:":
        guard let status = status(for: value) else { return false }
        statuses.insert(status)
      case "is:":
        guard let visibility = visibility(for: value) else { return false }
        visibilities.insert(visibility)
      case "before:":
        guard let date = date(from: value) else { return false }
        before = before.map { token.excluded ? max($0, date) : min($0, date) } ?? date
      case "after:":
        guard let date = date(from: value) else { return false }
        after = after.map { token.excluded ? min($0, date) : max($0, date) } ?? date
      default:
        // URLs and unknown prefixes remain searchable as ordinary text.
        appendUnique(text, to: &self.text)
      }
      return true
    }
  }

  private(set) var required = Criteria()
  private(set) var excluded = Criteria()
  public private(set) var invalidFilters: [String] = []

  public var textTerms: [String] { required.text }
  public var titleTerms: [String] { required.fields[.title] ?? [] }
  public var tagTerms: [String] { required.fields[.tags] ?? [] }
  public var statuses: Set<DraftStatus> { required.statuses }
  public var visibilities: Set<ArticleVisibility> { required.visibilities }
  public var beforeDate: Date? { required.before }
  public var afterDate: Date? { required.after }

  public init(_ value: String) {
    for token in Self.tokens(in: value) {
      let valid = token.excluded ? excluded.add(token) : required.add(token)
      if !valid {
        Self.appendUnique((token.excluded ? "-" : "") + token.text, to: &invalidFilters)
      }
    }
  }

  public var hasCriteria: Bool { !required.isEmpty || !excluded.isEmpty }

  /// The sidebar keeps its literal metadata search until a field is requested.
  /// A prefix with no value is still a field query while the author is typing.
  public var usesFieldSyntax: Bool {
    !required.fields.isEmpty || !excluded.fields.isEmpty
      || invalidFilters.contains { token in
        let prefix = (token.hasPrefix("-") ? String(token.dropFirst()) : token).lowercased()
        return DraftFullTextSearchField.allCases.contains { $0.queryPrefix == prefix }
      }
  }

  var textPhrase: String { textTerms.joined(separator: " ") }

  func highlightTerms(for field: DraftFullTextSearchField) -> [String] {
    var result = textTerms
    for term in required.fields[field] ?? [] { Self.appendUnique(term, to: &result) }
    return result
  }

  /// Quoting a whole token escapes its operators. Quoting just a field value
  /// preserves spaces without disabling the field, as in body:"Swift UI".
  struct Token {
    var text = ""
    var excluded = false
    var literal = false
  }

  private static func tokens(in value: String) -> [Token] {
    var tokens: [Token] = []
    var token = Token()
    var closingQuote: Character?
    var index = value.startIndex
    while index < value.endIndex {
      let character = value[index]
      index = value.index(after: index)
      if let closing = closingQuote {
        if character == closing {
          closingQuote = nil
        } else {
          token.text.append(character)
        }
      } else if character == "\"" || character == "“" {
        if token.text.isEmpty { token.literal = true }
        closingQuote = character == "“" ? "”" : "\""
      } else if character.isWhitespace {
        if !token.text.isEmpty { tokens.append(token) }
        token = Token()
      } else if character == "-", token.text.isEmpty, !token.literal, !token.excluded,
        index < value.endIndex, !value[index].isWhitespace, value[index] != "-"
      {
        token.excluded = true
      } else {
        token.text.append(character)
      }
    }
    if !token.text.isEmpty { tokens.append(token) }
    return tokens
  }

  private static func appendUnique(_ value: String, to values: inout [String]) {
    guard !value.isEmpty,
      !values.contains(where: {
        $0.compare(value, options: comparisonOptions) == .orderedSame
      })
    else {
      return
    }
    values.append(value)
  }

  private static func status(for value: String) -> DraftStatus? {
    switch value.lowercased() {
    case "draft", "草稿": .draft
    case "ready", "待发布", "待發佈": .ready
    case "published", "已发布", "已發佈": .published
    case "failed", "失败", "失敗": .failed
    default: nil
    }
  }

  private static func visibility(for value: String) -> ArticleVisibility? {
    switch value.lowercased() {
    case "private", "私密": .private
    case "public", "公开", "公開": .public
    default: nil
    }
  }

  private static func date(from value: String) -> Date? {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.isLenient = false
    return formatter.date(from: value)
  }

  private static let comparisonOptions: String.CompareOptions = [
    .caseInsensitive,
    .diacriticInsensitive,
    .widthInsensitive,
  ]
}
