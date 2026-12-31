import Foundation
import PublishingDomainContracts
import os

private let logger = Logger(subsystem: "com.repopress", category: "DraftFullTextSavedQueryService")

public struct DraftFullTextSearchHitID: Hashable, Sendable {
  public var draftID: UUID
  public var field: DraftFullTextSearchField
  public var location: Int

  public init(draftID: UUID, field: DraftFullTextSearchField, location: Int) {
    self.draftID = draftID
    self.field = field
    self.location = location
  }
}

public struct DraftFullTextSearchHit: Identifiable, Equatable, Sendable {
  public var id: DraftFullTextSearchHitID
  public var draftID: UUID
  public var siteProfileID: UUID
  public var draftTitle: String
  public var field: DraftFullTextSearchField
  public var sourceRange: NSRange
  public var snippetPrefix: String
  public var matchedText: String
  public var snippetSuffix: String
  public var updatedAt: Date
  public var score: Int

  public init(
    draftID: UUID,
    siteProfileID: UUID,
    draftTitle: String,
    field: DraftFullTextSearchField,
    sourceRange: NSRange,
    snippetPrefix: String,
    matchedText: String,
    snippetSuffix: String,
    updatedAt: Date,
    score: Int
  ) {
    id = DraftFullTextSearchHitID(
      draftID: draftID,
      field: field,
      location: sourceRange.location
    )
    self.draftID = draftID
    self.siteProfileID = siteProfileID
    self.draftTitle = draftTitle
    self.field = field
    self.sourceRange = sourceRange
    self.snippetPrefix = snippetPrefix
    self.matchedText = matchedText
    self.snippetSuffix = snippetSuffix
    self.updatedAt = updatedAt
    self.score = score
  }

  public var snippet: String {
    snippetPrefix + matchedText + snippetSuffix
  }
}

public struct DraftFullTextSavedQuery: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var query: String
  public var scope: DraftFullTextSearchScope
  public var savedAt: Date

  /// Compatibility projection for clients that only distinguish the current site from all sites.
  public var searchesAllSites: Bool {
    get { scope == .allSites }
    set { scope = newValue ? .allSites : .currentSite }
  }

  public init(
    id: UUID = UUID(),
    query: String,
    searchesAllSites: Bool,
    savedAt: Date = Date()
  ) {
    self.id = id
    self.query = query
    self.scope = searchesAllSites ? .allSites : .currentSite
    self.savedAt = savedAt
  }

  public init(
    query: String,
    scope: DraftFullTextSearchScope,
    id: UUID = UUID(),
    savedAt: Date = Date()
  ) {
    self.id = id
    self.query = query
    self.scope = scope
    self.savedAt = savedAt
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case query
    case scope
    case searchesAllSites
    case savedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    query = try container.decode(String.self, forKey: .query)
    savedAt = try container.decode(Date.self, forKey: .savedAt)

    let legacySearchesAllSites =
      try container.decodeIfPresent(Bool.self, forKey: .searchesAllSites) ?? false
    if let rawScope = try container.decodeIfPresent(String.self, forKey: .scope),
      let decodedScope = DraftFullTextSearchScope(rawValue: rawScope)
    {
      scope = decodedScope
    } else {
      scope = legacySearchesAllSites ? .allSites : .currentSite
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(query, forKey: .query)
    try container.encode(scope.rawValue, forKey: .scope)
    try container.encode(scope == .allSites, forKey: .searchesAllSites)
    try container.encode(savedAt, forKey: .savedAt)
  }
}

public enum DraftFullTextSavedQueryService {
  public static let maximumCount = 20

  public static func saving(
    query: String,
    searchesAllSites: Bool,
    in existing: [DraftFullTextSavedQuery],
    id: UUID = UUID(),
    savedAt: Date = Date()
  ) -> [DraftFullTextSavedQuery] {
    saving(
      query: query,
      scope: searchesAllSites ? .allSites : .currentSite,
      in: existing,
      id: id,
      savedAt: savedAt
    )
  }

  public static func saving(
    query: String,
    scope: DraftFullTextSearchScope,
    in existing: [DraftFullTextSavedQuery],
    id: UUID = UUID(),
    savedAt: Date = Date()
  ) -> [DraftFullTextSavedQuery] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else { return existing }
    var result = existing.filter {
      $0.scope != scope
        || $0.query.compare(
          normalizedQuery,
          options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        ) != .orderedSame
    }
    result.insert(
      DraftFullTextSavedQuery(
        query: normalizedQuery,
        scope: scope,
        id: id,
        savedAt: savedAt
      ),
      at: 0
    )
    return Array(result.prefix(maximumCount))
  }

  public static func removing(
    id: UUID,
    from existing: [DraftFullTextSavedQuery]
  ) -> [DraftFullTextSavedQuery] {
    existing.filter { $0.id != id }
  }

  public static func encode(_ queries: [DraftFullTextSavedQuery]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(Array(queries.prefix(maximumCount)))
    } catch {
      logger.warning("无法序列化查询历史: \(error.localizedDescription, privacy: .public)")
      return ""
    }
    return String(data: data, encoding: .utf8) ?? ""
  }

  public static func decode(_ value: String) -> [DraftFullTextSavedQuery] {
    guard let data = value.data(using: .utf8) else { return [] }
    let decoded: [DraftFullTextSavedQuery]
    do {
      decoded = try JSONDecoder().decode([DraftFullTextSavedQuery].self, from: data)
    } catch {
      logger.warning("无法反序列化查询历史: \(error.localizedDescription, privacy: .public)")
      return []
    }
    return Array(
      decoded.filter { !$0.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .prefix(maximumCount))
  }
}

public struct DraftFullTextSearchService: Sendable {
  public init() {}

  public func search(
    query: String,
    drafts: [ArticleDraft],
    limit: Int = 120,
    matchesPerDraft: Int = 5
  ) -> [DraftFullTextSearchHit] {
    let parsedQuery = parse(query: query)
    guard parsedQuery.hasCriteria, limit > 0, matchesPerDraft > 0 else {
      return []
    }

    let phrase = parsedQuery.textPhrase
    let fields = Dictionary(
      uniqueKeysWithValues: DraftFullTextSearchField.allCases.map {
        // An exact phrase covering the entire field earns every bonus.
        let ceiling = score(
          field: $0, sourceLength: 1, range: NSRange(location: 0, length: 1), isPhraseMatch: true)
        return ($0, (terms: parsedQuery.highlightTerms(for: $0), ceiling: ceiling))
      })
    // With no required field terms a single free-text hit already proves
    // eligibility. Avoid searching each field once more just to test presence.
    let singleTerm = parsedQuery.textTerms.count == 1 && parsedQuery.required.fields.isEmpty
    let canPruneSources = singleTerm && parsedQuery.excluded.text.isEmpty
    let perDraftLimit = min(limit, matchesPerDraft)
    var sourceFields = DraftFullTextSearchField.allCases
    var minimumScore = Int.min
    var ranking = Ranking(drafts: drafts, limit: limit)
    for (index, draft) in drafts.enumerated() {
      guard !Task.isCancelled else { return [] }
      guard matchesFilters(parsedQuery, draft: draft) else { continue }
      // A full heap provides a lower bound, never a tie breaker. Required
      // and excluded free text must still be checked against every field.
      if ranking.matches.count == limit, ranking.matches[0].score > minimumScore {
        minimumScore = ranking.matches[0].score
        if canPruneSources {
          sourceFields.removeAll { (fields[$0]?.ceiling ?? Int.max) < minimumScore }
        }
      }
      let sources = searchSources(for: draft, fields: sourceFields)
      guard matchesText(parsedQuery, in: sources, checkRequired: !singleTerm) else {
        continue
      }

      var draftHits: [SearchMatch] = []
      for source in sources {
        guard !Task.isCancelled else { return [] }
        guard let plan = fields[source.field], !plan.terms.isEmpty else { continue }
        if !parsedQuery.textTerms.isEmpty && plan.ceiling < minimumScore { continue }
        if perDraftLimit == 1, draftHits.contains(where: { $0.score > plan.ceiling }) { continue }
        let terms = plan.terms
        guard
          let sourceHits = matches(
            in: source, terms: terms, phrase: terms == parsedQuery.textTerms ? phrase : nil,
            draftIndex: index, limit: perDraftLimit)
        else { return [] }
        draftHits.append(contentsOf: sourceHits)
      }
      if draftHits.isEmpty, parsedQuery.textTerms.isEmpty, let source = sources.first {
        draftHits = [representativeMatch(for: index, source: source)]
      }
      guard !Task.isCancelled else { return [] }
      draftHits.sort(by: ranking.precedes)
      for hit in draftHits.prefix(perDraftLimit) { ranking.insert(hit) }
    }

    return ranking.results { match in
      let draft = drafts[match.draftIndex]
      let source = match.source
      let snippet = snippet(in: source.value, around: match.range, field: source.field)
      return DraftFullTextSearchHit(
        draftID: draft.id,
        siteProfileID: draft.siteProfileID,
        draftTitle: draft.title,
        field: source.field,
        sourceRange: match.range,
        snippetPrefix: snippet.prefix,
        matchedText: snippet.match,
        snippetSuffix: snippet.suffix,
        updatedAt: draft.updatedAt,
        score: match.score
      )
    }
  }

  public func parse(query: String) -> DraftFullTextSearchQuery {
    DraftFullTextSearchQuery(query)
  }

  /// For a list with its own sort order, skip ranking, ranges and snippets.
  public func matches(_ query: DraftFullTextSearchQuery, draft: ArticleDraft) -> Bool {
    guard query.hasCriteria, matchesFilters(query, draft: draft) else { return false }
    if query.textTerms.isEmpty && query.excluded.text.isEmpty { return true }
    let sources = searchSources(for: draft, fields: DraftFullTextSearchField.allCases)
    return matchesText(query, in: sources, checkRequired: true)
  }

  private func matchesText(
    _ query: DraftFullTextSearchQuery, in sources: [SearchSource], checkRequired: Bool
  ) -> Bool {
    func containsTerm(_ term: String) -> Bool {
      sources.contains { contains(term, in: $0.value) }
    }
    return (!checkRequired || query.textTerms.allSatisfy(containsTerm))
      && !query.excluded.text.contains(where: containsTerm)
  }

  private func searchSources(
    for draft: ArticleDraft, fields: [DraftFullTextSearchField]
  ) -> [SearchSource] {
    fields.compactMap { field in
      let value: String
      switch field {
      case .title: value = draft.title
      case .summary: value = draft.summary
      case .body: value = draft.bodyMarkdown
      case .slug: value = draft.slug
      case .tags: value = draft.tags.joined(separator: " · ")
      case .categories: value = draft.categories.joined(separator: " · ")
      case .authors: value = draft.authors.joined(separator: " · ")
      case .repositoryPath: value = draft.repositoryPath ?? ""
      }
      return value.isEmpty ? nil : SearchSource(field: field, value: value)
    }
  }

  private func matches(
    in source: SearchSource, terms: [String], phrase: String?, draftIndex: Int, limit: Int
  ) -> [SearchMatch]? {
    let text = source.value as NSString
    let matchedPhrase = phrase.flatMap {
      terms.count == 1 || contains($0, in: source.value) ? $0 : nil
    }
    let needles = matchedPhrase.map { [$0] } ?? terms
    // Later occurrences in one field cannot score higher than earlier ones.
    let maximumMatches = source.field == .body ? min(3, limit) : 1
    guard
      let ranges = matchRanges(of: needles, in: text, maximumMatches: maximumMatches)
    else { return nil }
    return ranges.map { range in
      SearchMatch(
        draftIndex: draftIndex, source: source, range: range,
        score: score(
          field: source.field, sourceLength: text.length, range: range,
          isPhraseMatch: matchedPhrase != nil)
      )
    }
  }

  private func matchesFilters(
    _ query: DraftFullTextSearchQuery,
    draft: ArticleDraft
  ) -> Bool {
    guard query.statuses.isEmpty || query.statuses.contains(draft.status) else {
      return false
    }
    guard query.visibilities.isEmpty || query.visibilities.contains(draft.visibility) else {
      return false
    }
    if let beforeDate = query.beforeDate, draft.date >= beforeDate {
      return false
    }
    if let afterDate = query.afterDate, draft.date <= afterDate {
      return false
    }
    let excluded = query.excluded
    guard !excluded.statuses.contains(draft.status),
      !excluded.visibilities.contains(draft.visibility)
    else { return false }
    if let before = excluded.before, draft.date < before { return false }
    if let after = excluded.after, draft.date > after { return false }

    // Every required term must match its own field. For multi-value metadata,
    // a phrase has to match a single entry, never a joined display separator.
    for (field, terms) in query.required.fields {
      for term in terms {
        guard !Task.isCancelled, matches(term, field: field, draft: draft) else { return false }
      }
    }
    for (field, terms) in excluded.fields {
      for term in terms {
        guard !Task.isCancelled, !matches(term, field: field, draft: draft) else { return false }
      }
    }
    return true
  }

  private func matches(
    _ term: String, field: DraftFullTextSearchField, draft: ArticleDraft
  ) -> Bool {
    switch field {
    case .title: contains(term, in: draft.title)
    case .summary: contains(term, in: draft.summary)
    case .body: contains(term, in: draft.bodyMarkdown)
    case .slug: contains(term, in: draft.slug)
    case .tags: draft.tags.contains { contains(term, in: $0) }
    case .categories: draft.categories.contains { contains(term, in: $0) }
    case .authors: draft.authors.contains { contains(term, in: $0) }
    case .repositoryPath: contains(term, in: draft.repositoryPath ?? "")
    }
  }

  private func representativeMatch(for draftIndex: Int, source: SearchSource) -> SearchMatch {
    let text = source.value as NSString
    let desiredRange = NSRange(location: 0, length: min(text.length, 80))
    let range = text.rangeOfComposedCharacterSequences(for: desiredRange)
    return SearchMatch(
      draftIndex: draftIndex, source: source, range: range,
      score: score(
        field: source.field, sourceLength: text.length, range: range, isPhraseMatch: false)
    )
  }

  /// Finds the globally earliest non-overlapping matches for all needles.
  ///
  /// Each needle keeps only its next candidate. Selecting the smallest
  /// candidate and advancing that needle makes the result equivalent to
  /// collecting, sorting, and de-duplicating every match, while stopping as
  /// soon as the field's result bound is reached. `nil` means cancellation;
  /// callers must discard the entire search rather than return partial hits.
  private func matchRanges(
    of needles: [String],
    in source: NSString,
    maximumMatches: Int
  ) -> [NSRange]? {
    guard maximumMatches > 0 else { return [] }
    let nonEmptyNeedles = needles.filter { !$0.isEmpty }
    guard !nonEmptyNeedles.isEmpty else { return [] }

    if nonEmptyNeedles.count == 1 {
      var results: [NSRange] = []
      var cursor = 0
      while results.count < maximumMatches {
        guard !Task.isCancelled else { return nil }
        guard let range = Self.nextMatch(of: nonEmptyNeedles[0], in: source, from: cursor) else {
          break
        }
        results.append(range)
        cursor = NSMaxRange(range)
      }
      return results
    }

    var cursors = Array(repeating: 0, count: nonEmptyNeedles.count)
    var candidates = nonEmptyNeedles.indices.map { index in
      Self.nextMatch(
        of: nonEmptyNeedles[index],
        in: source,
        from: cursors[index]
      )
    }
    var results: [NSRange] = []

    while results.count < maximumMatches {
      guard !Task.isCancelled else { return nil }
      guard
        let candidateIndex = candidates.indices.min(by: { lhs, rhs in
          guard let lhsRange = candidates[lhs] else { return false }
          guard let rhsRange = candidates[rhs] else { return true }
          if lhsRange.location != rhsRange.location {
            return lhsRange.location < rhsRange.location
          }
          return lhsRange.length > rhsRange.length
        }), let candidate = candidates[candidateIndex]
      else {
        break
      }

      let overlappingRangeEnd =
        results
        .filter { NSIntersectionRange($0, candidate).length > 0 }
        .map(NSMaxRange)
        .max()
      if overlappingRangeEnd == nil {
        results.append(candidate)
        if results.count == maximumMatches { break }
      }

      // When a long match contains many short-needle matches, jump that
      // needle past the selected range in one step instead of visiting every
      // character inside the overlap.
      let nextCursor = max(NSMaxRange(candidate), overlappingRangeEnd ?? 0)
      guard nextCursor > cursors[candidateIndex] else { break }
      cursors[candidateIndex] = nextCursor
      candidates[candidateIndex] = Self.nextMatch(
        of: nonEmptyNeedles[candidateIndex],
        in: source,
        from: nextCursor
      )
    }
    return results
  }

  private static func nextMatch(
    of needle: String,
    in source: NSString,
    from cursor: Int
  ) -> NSRange? {
    guard cursor < source.length else { return nil }
    let range = source.range(
      of: needle,
      options: comparisonOptions,
      range: NSRange(location: cursor, length: source.length - cursor)
    )
    guard range.location != NSNotFound, range.length > 0 else { return nil }
    return range
  }

  private func contains(_ needle: String, in value: String) -> Bool {
    guard !needle.isEmpty else { return false }
    return (value as NSString).range(
      of: needle,
      options: Self.comparisonOptions
    ).location != NSNotFound
  }

  private func snippet(
    in value: String,
    around matchRange: NSRange,
    field: DraftFullTextSearchField
  ) -> (prefix: String, match: String, suffix: String) {
    let source = value as NSString
    let contextBefore = field == .body ? 72 : 44
    let contextAfter = field == .body ? 120 : 76
    let desiredRange = NSRange(
      location: max(0, matchRange.location - contextBefore),
      length: min(
        source.length - max(0, matchRange.location - contextBefore),
        matchRange.length + contextBefore + contextAfter
      )
    )
    let snippetRange = source.rangeOfComposedCharacterSequences(for: desiredRange)
    let prefixRange = NSRange(
      location: snippetRange.location,
      length: max(0, matchRange.location - snippetRange.location)
    )
    let suffixLocation = NSMaxRange(matchRange)
    let suffixRange = NSRange(
      location: suffixLocation,
      length: max(0, NSMaxRange(snippetRange) - suffixLocation)
    )
    return (
      prefix: (snippetRange.location > 0 ? "…" : "") + source.substring(with: prefixRange),
      match: source.substring(with: matchRange),
      suffix: source.substring(with: suffixRange)
        + (NSMaxRange(snippetRange) < source.length ? "…" : "")
    )
  }

  private func score(
    field: DraftFullTextSearchField,
    sourceLength: Int,
    range: NSRange,
    isPhraseMatch: Bool
  ) -> Int {
    let fieldScore: Int
    switch field {
    case .title: fieldScore = 900
    case .summary: fieldScore = 720
    case .body: fieldScore = 560
    case .slug: fieldScore = 500
    case .tags: fieldScore = 440
    case .categories: fieldScore = 420
    case .authors: fieldScore = 400
    case .repositoryPath: fieldScore = 320
    }
    return fieldScore
      + (isPhraseMatch ? 90 : 0)
      + (range.location == 0 ? 45 : 0)
      + (range.length == sourceLength ? 70 : 0)
      - min(40, range.location / 24)
  }

  private static let comparisonOptions: NSString.CompareOptions = [
    .caseInsensitive,
    .diacriticInsensitive,
    .widthInsensitive,
  ]
}
