import Foundation
import os

/// Opt-in identity for callers that own every body mutation. Change `revision`
/// for every replacement, including equal-length edits, and `documentID` when
/// changing documents. Calls without a version validate the complete source.
public struct MarkdownCompletionDocumentVersion: Equatable, Sendable {
  public let documentID: UUID
  public let revision: UInt64

  public init(documentID: UUID, revision: UInt64) {
    self.documentID = documentID
    self.revision = revision
  }
}

struct MarkdownCompletionCodeRanges: Sendable {
  var blockRanges: [NSRange]
  var allRanges: [NSRange]
}

struct MarkdownCompletionArticleIndexEntry: Sendable {
  var article: MarkdownCompletionArticle
  var title: String
  var slug: String
  var destination: String
  var sourceReference: String
}

/// One bounded document/catalog cache per service, shared safely by service
/// copies. No revision or length-only guess is used for unversioned callers.
final class MarkdownCompletionCache: Sendable {
  private struct State: Sendable {
    var source: String?
    var documentVersion: MarkdownCompletionDocumentVersion?
    var ranges: MarkdownCompletionCodeRanges?
    var articles: [MarkdownCompletionArticle] = []
    var localeIdentifier: String?
    var entries: [MarkdownCompletionArticleIndexEntry] = []
    var sourceValidationCount = 0
    var codeRangeScanCount = 0
    var articleIndexBuildCount = 0
    var linkCandidateBuildCount = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var sourceValidationCount: Int { state.withLock { $0.sourceValidationCount } }
  var codeRangeScanCount: Int { state.withLock { $0.codeRangeScanCount } }
  var articleIndexBuildCount: Int { state.withLock { $0.articleIndexBuildCount } }
  var linkCandidateBuildCount: Int { state.withLock { $0.linkCandidateBuildCount } }

  func codeRanges(
    in markdown: String,
    version: MarkdownCompletionDocumentVersion? = nil
  ) -> MarkdownCompletionCodeRanges {
    state.withLock { state in
      let matchesSource: Bool
      if let version {
        matchesSource = version == state.documentVersion
      } else if let source = state.source {
        state.sourceValidationCount += 1
        matchesSource = source.utf8.elementsEqual(markdown.utf8)
      } else {
        matchesSource = false
      }
      if let ranges = state.ranges, matchesSource { return ranges }
      let scan = MarkdownCodeRangeScanner.scan(markdown)
      let ranges = MarkdownCompletionCodeRanges(
        blockRanges: scan.blockRanges, allRanges: scan.allRanges)
      state.source = markdown
      state.documentVersion = version
      state.ranges = ranges
      state.codeRangeScanCount += 1
      return ranges
    }
  }

  func articleIndex(
    for articles: [MarkdownCompletionArticle]
  ) -> [MarkdownCompletionArticleIndexEntry] {
    state.withLock { state in
      let localeIdentifier = Locale.current.identifier
      if state.localeIdentifier == localeIdentifier,
        Self.identicalArticles(state.articles, articles)
      {
        return state.entries
      }
      state.articles = articles
      state.localeIdentifier = localeIdentifier
      state.entries = articles.map {
        MarkdownCompletionArticleIndexEntry(
          article: $0,
          title: Self.normalized($0.title),
          slug: Self.normalized($0.slug),
          destination: Self.normalized($0.destination),
          sourceReference: Self.normalized($0.sourceReference ?? "")
        )
      }.sorted {
        $0.article.title.localizedStandardCompare($1.article.title) == .orderedAscending
      }
      state.articleIndexBuildCount += 1
      return state.entries
    }
  }

  func recordLinkCandidates(_ count: Int) {
    state.withLock { $0.linkCandidateBuildCount += count }
  }

  static func escapedLinkLabel(_ label: String) -> String {
    label
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
  }

  static func normalized(_ value: String) -> String {
    value.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: .current
    ).lowercased()
  }

  private static func identicalArticles(
    _ lhs: [MarkdownCompletionArticle], _ rhs: [MarkdownCompletionArticle]
  ) -> Bool {
    lhs.count == rhs.count
      && zip(lhs, rhs).allSatisfy {
        $0.id == $1.id && $0.title.utf8.elementsEqual($1.title.utf8)
          && $0.slug.utf8.elementsEqual($1.slug.utf8)
          && $0.destination.utf8.elementsEqual($1.destination.utf8)
          && ($0.sourceReference ?? "") == ($1.sourceReference ?? "")
          && $0.headings == $1.headings
      }
  }
}

extension MarkdownCursorCompletionService {
  func internalLinkCompletion(
    in markdown: String,
    cursor: Int,
    articles: [MarkdownCompletionArticle],
    candidateLimit: Int?
  ) -> MarkdownCompletionContext? {
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefixRange = NSRange(location: lineRange.location, length: cursor - lineRange.location)
    let prefix = source.substring(with: prefixRange) as NSString
    let localOpeningRange = prefix.range(of: "[[", options: .backwards)
    guard localOpeningRange.location != NSNotFound else { return nil }
    let afterOpening = prefix.substring(from: NSMaxRange(localOpeningRange))
    let query: String
    var triggerEnd = cursor
    if let closing = afterOpening.range(of: "]]") {
      guard closing.upperBound == afterOpening.endIndex else { return nil }
      query = String(afterOpening[..<closing.lowerBound])
    } else {
      query = afterOpening
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      source.getLineStart(
        &lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: lineRange)
      if cursor + 2 <= contentsEnd,
        source.substring(with: NSRange(location: cursor, length: 2)) == "]]"
      {
        triggerEnd += 2
      }
    }
    guard !query.contains(where: \.isNewline) else { return nil }
    let triggerStart = lineRange.location + localOpeningRange.location
    let triggerRange = NSRange(location: triggerStart, length: triggerEnd - triggerStart)
    let expected = source.substring(with: triggerRange)
    let limit = max(0, candidateLimit ?? Int.max)

    if let hashIndex = query.firstIndex(of: "#") {
      return headingAnchorCompletion(
        in: markdown,
        query: query,
        hashIndex: hashIndex,
        triggerRange: triggerRange,
        expected: expected,
        articles: articles,
        limit: limit
      )
    }

    guard !articles.isEmpty else { return nil }
    let normalizedQuery = MarkdownCompletionCache.normalized(query)
    var prefixMatches: [MarkdownCompletionArticle] = []
    var otherMatches: [MarkdownCompletionArticle] = []
    var totalCount = 0
    // The index is already in stable localized-title order. Partitioning it
    // preserves the original prefix-first sort while retaining only the rows
    // that can be displayed. Every match still contributes to the total.
    for entry in completionCache.articleIndex(for: articles) {
      guard
        normalizedQuery.isEmpty || entry.title.contains(normalizedQuery)
          || entry.slug.contains(normalizedQuery) || entry.destination.contains(normalizedQuery)
      else { continue }
      totalCount += 1
      if entry.title.hasPrefix(normalizedQuery) {
        if prefixMatches.count < limit { prefixMatches.append(entry.article) }
      } else if otherMatches.count < limit {
        otherMatches.append(entry.article)
      }
    }
    guard totalCount > 0 else { return nil }
    let candidates = (prefixMatches + otherMatches).prefix(limit).map { article in
      let title = MarkdownCompletionCache.escapedLinkLabel(article.title)
      let replacement = "[\(title)](\(article.destination))"
      return MarkdownCompletionCandidate(
        id: "article-\(article.id.uuidString)",
        kind: .internalLink,
        title: article.title,
        detail: article.destination,
        replacementRange: triggerRange,
        expectedText: expected,
        replacement: replacement,
        selectedRangeAfterApplying: NSRange(
          location: triggerRange.location + (replacement as NSString).length,
          length: 0
        )
      )
    }
    completionCache.recordLinkCandidates(candidates.count)
    return MarkdownCompletionContext(
      kind: .internalLink,
      query: query,
      triggerRange: triggerRange,
      candidates: candidates,
      totalCandidateCount: totalCount
    )
  }

  private func headingAnchorCompletion(
    in markdown: String,
    query: String,
    hashIndex: String.Index,
    triggerRange: NSRange,
    expected: String,
    articles: [MarkdownCompletionArticle],
    limit: Int
  ) -> MarkdownCompletionContext? {
    let articleFilter = MarkdownCompletionCache.normalized(String(query[..<hashIndex]))
    let headingFilter = MarkdownCompletionCache.normalized(
      String(query[query.index(after: hashIndex)...])
    )

    if articleFilter.isEmpty {
      let localHeadings = Self.extractHeadings(in: markdown).filter { heading in
        headingFilter.isEmpty
          || MarkdownCompletionCache.normalized(heading.title).contains(headingFilter)
          || MarkdownCompletionCache.normalized(heading.anchor).contains(headingFilter)
      }
      guard !localHeadings.isEmpty else { return nil }
      let candidates = localHeadings.prefix(limit).map { heading in
        let title = MarkdownCompletionCache.escapedLinkLabel(heading.title)
        let replacement = "[\(title)](#\(heading.anchor))"
        return MarkdownCompletionCandidate(
          id: "heading-\(heading.anchor)",
          kind: .internalLink,
          title: heading.title,
          detail: "#\(heading.anchor)",
          replacementRange: triggerRange,
          expectedText: expected,
          replacement: replacement,
          selectedRangeAfterApplying: NSRange(
            location: triggerRange.location + (replacement as NSString).length,
            length: 0
          )
        )
      }
      completionCache.recordLinkCandidates(candidates.count)
      return MarkdownCompletionContext(
        kind: .internalLink,
        query: query,
        triggerRange: triggerRange,
        candidates: candidates,
        totalCandidateCount: localHeadings.count
      )
    }

    var matchedCandidates: [MarkdownCompletionCandidate] = []
    var totalCount = 0
    for entry in completionCache.articleIndex(for: articles) {
      guard
        entry.title.contains(articleFilter) || entry.slug.contains(articleFilter)
          || entry.destination.contains(articleFilter)
      else { continue }
      for heading in entry.article.headings {
        guard
          headingFilter.isEmpty
            || MarkdownCompletionCache.normalized(heading.title).contains(headingFilter)
            || MarkdownCompletionCache.normalized(heading.anchor).contains(headingFilter)
        else { continue }
        totalCount += 1
        guard matchedCandidates.count < limit else { continue }
        let destination = "\(entry.article.destination)#\(heading.anchor)"
        let label = MarkdownCompletionCache.escapedLinkLabel(
          "\(entry.article.title) · \(heading.title)")
        let replacement = "[\(label)](\(destination))"
        matchedCandidates.append(
          MarkdownCompletionCandidate(
            id: "article-heading-\(entry.article.id.uuidString)-\(heading.anchor)",
            kind: .internalLink,
            title: "\(entry.article.title) · \(heading.title)",
            detail: destination,
            replacementRange: triggerRange,
            expectedText: expected,
            replacement: replacement,
            selectedRangeAfterApplying: NSRange(
              location: triggerRange.location + (replacement as NSString).length,
              length: 0
            )
          )
        )
      }
    }
    guard totalCount > 0 else { return nil }
    completionCache.recordLinkCandidates(matchedCandidates.count)
    return MarkdownCompletionContext(
      kind: .internalLink,
      query: query,
      triggerRange: triggerRange,
      candidates: matchedCandidates,
      totalCandidateCount: totalCount
    )
  }
}
