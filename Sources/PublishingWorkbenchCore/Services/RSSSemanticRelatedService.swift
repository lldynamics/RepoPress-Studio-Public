import Foundation
import NaturalLanguage
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore

public struct RSSSemanticRelatedDraftMatch: Identifiable, Equatable, Hashable, Sendable {
  public var id: UUID { draftID }
  public let draftID: UUID
  public let title: String
  public let summary: String
  public let score: Int
  public let isPrivateMasked: Bool

  public init(
    draftID: UUID,
    title: String,
    summary: String,
    score: Int,
    isPrivateMasked: Bool
  ) {
    self.draftID = draftID
    self.title = title
    self.summary = summary
    self.score = score
    self.isPrivateMasked = isPrivateMasked
  }
}

public struct RSSSemanticRelatedKnowledgeMatch: Identifiable, Equatable, Hashable, Sendable {
  public var id: UUID { documentID }
  public let documentID: UUID
  public let title: String
  public let snippet: String
  public let score: Double
  public let sourceURL: URL?

  public init(
    documentID: UUID,
    title: String,
    snippet: String,
    score: Double,
    sourceURL: URL?
  ) {
    self.documentID = documentID
    self.title = title
    self.snippet = snippet
    self.score = score
    self.sourceURL = sourceURL
  }
}

public struct RSSSemanticRelatedResult: Equatable, Sendable {
  public let drafts: [RSSSemanticRelatedDraftMatch]
  public let knowledgeDocuments: [RSSSemanticRelatedKnowledgeMatch]

  public init(
    drafts: [RSSSemanticRelatedDraftMatch] = [],
    knowledgeDocuments: [RSSSemanticRelatedKnowledgeMatch] = []
  ) {
    self.drafts = drafts
    self.knowledgeDocuments = knowledgeDocuments
  }

  public var isEmpty: Bool {
    drafts.isEmpty && knowledgeDocuments.isEmpty
  }
}

public struct RSSKnowledgeNoteSyncOutcome: Equatable, Sendable {
  public let noteID: UUID
  public let wasUpdated: Bool
  public let title: String

  public init(noteID: UUID, wasUpdated: Bool, title: String) {
    self.noteID = noteID
    self.wasUpdated = wasUpdated
    self.title = title
  }
}

public enum RSSKnowledgeNoteSyncError: LocalizedError, Equatable, Sendable {
  case saveFailed(String)
  case protectedNote

  public var errorDescription: String? {
    switch self {
    case .protectedNote:
      return CoreL10n.text("关联笔记含有手动修改或缺少生成记录，已保留原内容。请将更新另存为笔记。")
    case .saveFailed(let message):
      return CoreL10n.format("同步 RSS 文章到本地笔记失败：%@", message)
    }
  }
}

public enum RSSSemanticRelatedService {
  @MainActor
  public static func findRelated(
    for article: RSSArticle,
    bodyPlainText: String? = nil,
    in workbenchStore: WorkbenchStore,
    limit: Int = 5
  ) async -> RSSSemanticRelatedResult {
    guard limit > 0 else { return RSSSemanticRelatedResult() }
    let keywords = extractedSearchTerms(article: article, bodyPlainText: bodyPlainText)
    let draftMatches = relatedDrafts(
      articleTags: article.tags,
      keywords: keywords,
      in: workbenchStore,
      limit: limit
    )
    let knowledgeMatches = await relatedKnowledgeDocuments(
      article: article,
      keywords: keywords,
      in: workbenchStore.knowledge,
      limit: limit
    )
    return RSSSemanticRelatedResult(
      drafts: draftMatches,
      knowledgeDocuments: knowledgeMatches
    )
  }

  @MainActor
  public static func syncArticleToKnowledgeNote(
    _ article: RSSArticle,
    feedTitle: String,
    bodyPlainText: String?,
    highlights: [RSSArticleHighlight],
    knowledgeStore: KnowledgeStore,
    locale: Locale = .autoupdatingCurrent
  ) async throws -> RSSKnowledgeNoteSyncOutcome {
    let title = normalizedNoteTitle(from: article.title, locale: locale)
    let validSourceURL = normalizedHTTPURL(article.link)
    let canonicalLinkKey = validSourceURL.map { RSSReaderStore.canonicalArticleLinkKey(for: $0) }
    let tags = normalizedNoteTags(article.tags)
    let markdown = noteMarkdown(
      article: article,
      feedTitle: feedTitle,
      bodyPlainText: bodyPlainText,
      highlights: highlights,
      locale: locale
    )

    if let existing = try await findExistingRSSNote(
      articleID: article.id,
      canonicalLinkKey: canonicalLinkKey,
      knowledgeStore: knowledgeStore
    ) {
      guard RSSNoteSyncProtection.canReplace(existing) else {
        throw RSSKnowledgeNoteSyncError.protectedNote
      }
      let expectedRevision = knowledgeStore.noteEditRevision(existing)
      var updated = existing
      updated.title = title
      updated.tags = normalizedNoteTags(existing.tags + tags)
      updated.sourceURL = validSourceURL ?? existing.sourceURL
      updated.markdown = RSSNoteSyncProtection.stampedMarkdown(
        markdown, title: title, sourceURL: updated.sourceURL
      )
      updated.updatedAt = Date()
      guard
        let saved = await knowledgeStore.updateNote(
          updated, expectedContentRevision: expectedRevision
        )
      else {
        throw RSSKnowledgeNoteSyncError.saveFailed(
          knowledgeStore.lastError ?? CoreL10n.text("未能写入资料库笔记。")
        )
      }
      return RSSKnowledgeNoteSyncOutcome(noteID: saved.id, wasUpdated: true, title: saved.title)
    }

    let note = KnowledgeNote(
      title: title,
      tags: tags,
      sourceURL: validSourceURL,
      markdown: RSSNoteSyncProtection.stampedMarkdown(
        markdown, title: title, sourceURL: validSourceURL
      )
    )
    guard let saved = await knowledgeStore.createNote(note) else {
      throw RSSKnowledgeNoteSyncError.saveFailed(
        knowledgeStore.lastError ?? CoreL10n.text("未能创建资料库笔记。")
      )
    }
    return RSSKnowledgeNoteSyncOutcome(noteID: saved.id, wasUpdated: false, title: saved.title)
  }

  @MainActor
  private static func relatedDrafts(
    articleTags: [String],
    keywords: [String],
    in workbenchStore: WorkbenchStore,
    limit: Int
  ) -> [RSSSemanticRelatedDraftMatch] {
    let rawDrafts = workbenchStore.visibleDrafts
    guard !rawDrafts.isEmpty else { return [] }
    let rawByID = Dictionary(uniqueKeysWithValues: rawDrafts.map { ($0.id, $0) })
    let protectedDrafts = rawDrafts.map { workbenchStore.privacyProtectedSearchDraft(for: $0) }
    let normalizedArticleTags = Set(
      articleTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter {
        !$0.isEmpty
      }
    )

    let searchService = DraftFullTextSearchService()
    var scoreByDraftID: [UUID: Int] = [:]
    var matchedTermsCount: [UUID: Int] = [:]

    for term in keywords.prefix(8) {
      guard !Task.isCancelled else { return [] }
      let hits = searchService.search(
        query: term,
        drafts: protectedDrafts,
        limit: 40,
        matchesPerDraft: 2
      )
      var seenForTerm = Set<UUID>()
      for hit in hits where seenForTerm.insert(hit.draftID).inserted {
        scoreByDraftID[hit.draftID, default: 0] += max(1, hit.score)
        matchedTermsCount[hit.draftID, default: 0] += 1
      }
    }

    for protectedDraft in protectedDrafts {
      let draftTagSet = Set(
        (protectedDraft.tags + protectedDraft.categories)
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
          .filter { !$0.isEmpty }
      )
      let overlap = normalizedArticleTags.intersection(draftTagSet).count
      if overlap > 0 {
        scoreByDraftID[protectedDraft.id, default: 0] += overlap * 25
      }
    }

    let scoredDrafts: [(draft: ArticleDraft, score: Int, matchCount: Int)] =
      protectedDrafts.compactMap { protectedDraft in
        let score = scoreByDraftID[protectedDraft.id, default: 0]
        guard score > 0, let rawDraft = rawByID[protectedDraft.id] else { return nil }
        return (
          draft: rawDraft,
          score: score,
          matchCount: matchedTermsCount[protectedDraft.id, default: 0]
        )
      }

    let sorted = scoredDrafts.sorted { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score > rhs.score }
      if lhs.matchCount != rhs.matchCount { return lhs.matchCount > rhs.matchCount }
      return lhs.draft.updatedAt > rhs.draft.updatedAt
    }

    return sorted.prefix(limit).map { entry in
      let display = workbenchStore.privateContentDisplay(for: entry.draft)
      return RSSSemanticRelatedDraftMatch(
        draftID: entry.draft.id,
        title: display.title,
        summary: display.summary,
        score: entry.score,
        isPrivateMasked: display.isMasked
      )
    }
  }

  @MainActor
  private static func relatedKnowledgeDocuments(
    article: RSSArticle,
    keywords: [String],
    in knowledgeStore: KnowledgeStore,
    limit: Int
  ) async -> [RSSSemanticRelatedKnowledgeMatch] {
    var candidatesByDocID: [UUID: KnowledgeSearchResult] = [:]
    let primaryQuery = ([article.title] + article.tags.prefix(3))
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)

    var queries: [String] = []
    if !primaryQuery.isEmpty {
      queries.append(String(primaryQuery.prefix(160)))
    }
    for term in keywords.prefix(3) {
      queries.append(term)
    }

    for query in queries where !query.isEmpty {
      if Task.isCancelled { return [] }
      do {
        let results = try await knowledgeStore.hybridRelatedSearch(
          query: query,
          limit: max(limit * 2, 10)
        )
        for result in results where !result.document.isArchived {
          if let existing = candidatesByDocID[result.document.id] {
            if result.score > existing.score {
              candidatesByDocID[result.document.id] = result
            }
          } else {
            candidatesByDocID[result.document.id] = result
          }
        }
      } catch {
        continue
      }
      if candidatesByDocID.count >= limit * 2 { break }
    }

    return candidatesByDocID.values
      .sorted { $0.score > $1.score }
      .prefix(limit)
      .map { result in
        RSSSemanticRelatedKnowledgeMatch(
          documentID: result.document.id,
          title: result.document.title,
          snippet: String(
            result.chunk.content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180)
          ),
          score: result.score,
          sourceURL: result.document.sourceURL
        )
      }
  }

  @MainActor
  private static func findExistingRSSNote(
    articleID: String,
    canonicalLinkKey: String?,
    knowledgeStore: KnowledgeStore
  ) async throws -> KnowledgeNote? {
    let activeNotes = knowledgeStore.documents.filter { $0.kind == .note && !$0.isArchived }
    if let canonicalLinkKey {
      for doc in activeNotes {
        guard let url = doc.sourceURL,
          RSSReaderStore.canonicalArticleLinkKey(for: url) == canonicalLinkKey,
          let note = await knowledgeStore.note(documentID: doc.id),
          !note.isArchived,
          RSSNoteSyncProtection.hasRSSOrigin(note.markdown)
        else { continue }
        return note
      }
    }
    let marker = noteSyncMarker(articleID: articleID)
    for doc in activeNotes {
      guard let note = await knowledgeStore.note(documentID: doc.id),
        !note.isArchived,
        RSSNoteSyncProtection.hasArticleMarker(marker, in: note.markdown)
      else { continue }
      return note
    }
    return nil
  }

  private static func noteSyncMarker(articleID: String) -> String {
    let sanitizedID =
      articleID
      .replacingOccurrences(of: "-->", with: "-")
      .replacingOccurrences(of: "\n", with: " ")
    return "<!-- repopress-rss-id: \(sanitizedID) -->"
  }

  private static func noteMarkdown(
    article: RSSArticle,
    feedTitle: String,
    bodyPlainText: String?,
    highlights: [RSSArticleHighlight],
    locale: Locale
  ) -> String {
    var sections: [String] = [noteSyncMarker(articleID: article.id)]
    var metaLines: [String] = []
    if !feedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      metaLines.append("- " + CoreL10n.format("订阅源：%@", locale: locale, arguments: [feedTitle]))
    }
    if let author = article.author?.trimmingCharacters(in: .whitespacesAndNewlines),
      !author.isEmpty
    {
      metaLines.append("- " + CoreL10n.format("作者：%@", locale: locale, arguments: [author]))
    }
    if let link = article.link {
      metaLines.append(
        "- " + CoreL10n.format("原文链接：%@", locale: locale, arguments: [link.absoluteString]))
    }
    if !metaLines.isEmpty {
      sections.append(metaLines.joined(separator: "\n"))
    }
    let body = RSSArticleSummaryContentHasher.effectiveBodyPlainText(
      for: article,
      bodyTextOverride: bodyPlainText
    )
    if !body.isEmpty {
      sections.append(
        "## " + CoreL10n.text("原文要点摘录", locale: locale) + "\n\n" + String(body.prefix(4_000)))
    }
    if !highlights.isEmpty {
      let highlightMarkdown = highlights.map { highlight in
        let quote = highlight.text
          .split(separator: "\n", omittingEmptySubsequences: false)
          .map { "> \($0)" }
          .joined(separator: "\n")
        let note = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty
          ? quote : "\(quote)\n>\n> " + CoreL10n.format("批注：%@", locale: locale, arguments: [note])
      }.joined(separator: "\n\n")
      sections.append("## " + CoreL10n.text("高亮与阅读批注", locale: locale) + "\n\n" + highlightMarkdown)
    }
    return sections.joined(separator: "\n\n")
  }

  static func extractedSearchTerms(
    article: RSSArticle,
    bodyPlainText: String?
  ) -> [String] {
    let stopWords: Set<String> = [
      "the", "and", "for", "with", "that", "this", "from", "into", "about", "your", "have", "are",
      "was", "were", "will", "not", "can", "how", "why", "what", "when", "using", "via", "new",
    ]
    var terms: [String] = []
    var seen = Set<String>()
    func appendTerm(_ raw: String) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let lower = trimmed.lowercased()
      guard trimmed.count >= 2,
        !stopWords.contains(lower),
        seen.insert(lower).inserted
      else { return }
      terms.append(trimmed)
    }

    for tag in article.tags {
      appendTerm(tag)
    }
    let sourceText =
      article.title
      + " "
      + String(
        RSSArticleSummaryContentHasher.effectiveBodyPlainText(
          for: article,
          bodyTextOverride: bodyPlainText
        ).prefix(500)
      )
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = sourceText
    tokenizer.enumerateTokens(in: sourceText.startIndex..<sourceText.endIndex) { range, _ in
      appendTerm(String(sourceText[range]))
      return terms.count < 12
    }
    return terms
  }

  private static func normalizedNoteTitle(from rawTitle: String, locale: Locale) -> String {
    let cleaned =
      rawTitle
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
    let fallback = cleaned.isEmpty ? CoreL10n.text("RSS 阅读笔记", locale: locale) : cleaned
    return String(fallback.prefix(300))
  }

  private static func normalizedNoteTags(_ tags: [String]) -> [String] {
    var combined = ["RSS"] + tags
    combined = RSSArticle.normalizedTags(combined).map { String($0.prefix(80)) }
    return Array(combined.prefix(50))
  }

  private static func normalizedHTTPURL(_ url: URL?) -> URL? {
    guard let url,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      url.host?.isEmpty == false,
      url.user == nil,
      url.password == nil
    else { return nil }
    return url
  }
}
