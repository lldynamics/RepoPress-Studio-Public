import Foundation
import PublishingKnowledgeCore

struct RSSExplicitArticleCandidate: Equatable, Sendable {
  let articleID: String
  let displayTitle: String
  let characterCount: Int
}

struct RSSReaderFileStamp: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let modifiedAt: Date?
    let fileSize: Int?
  }

  let databaseEntry: Entry?
  let walEntry: Entry?
  let legacyEntry: Entry?
}

enum RSSAIContextBridgeService {
  static let maximumExplicitArticleBodyCharacters = 12_000

  static func fileStamp(
    for fileURL: URL,
    fileManager: FileManager = .default
  ) -> RSSReaderFileStamp {
    let databaseURL = RSSReaderStore.databaseFileURL(for: fileURL)
    let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
    let legacyURL = RSSReaderStore.legacyFileURL(for: fileURL)
    return RSSReaderFileStamp(
      databaseEntry: fileEntry(at: databaseURL, fileManager: fileManager),
      walEntry: fileEntry(at: walURL, fileManager: fileManager),
      legacyEntry: fileEntry(at: legacyURL, fileManager: fileManager)
    )
  }

  static func candidateItems(
    from fileURL: URL,
    limit: Int = 20,
    fileManager: FileManager = .default
  ) -> [RSSExplicitArticleCandidate] {
    guard limit > 0 else { return [] }
    let databaseURL = RSSReaderStore.databaseFileURL(for: fileURL)
    if fileManager.fileExists(atPath: databaseURL.path) {
      do {
        let access = try RSSReaderReadAccess(databaseURL: databaseURL)
        let feedsByID = Dictionary(
          uniqueKeysWithValues: try access.feeds().map { ($0.id, $0) }
        )
        let headers = try access.articles(limit: min(100, max(limit * 3, 40)))
        let starred = headers.filter(\.isStarred)
        let recent = headers.filter { !$0.isStarred }
        let ordered = Array((starred + recent).prefix(limit))
        return ordered.map { header in
          let feedTitle = feedsByID[header.feedID]?.displayTitle.trimmingCharacters(
            in: .whitespacesAndNewlines)
          let title =
            feedTitle.flatMap { $0.isEmpty ? nil : "\(header.title) · \($0)" }
            ?? header.title
          let estimatedLength = max(header.title.count, header.readableSummary.count)
          return RSSExplicitArticleCandidate(
            articleID: header.id,
            displayTitle: title,
            characterCount: estimatedLength
          )
        }
      } catch {
        // Fallback to legacy JSON snapshot if SQLite cannot be opened read-only.
      }
    }

    guard let snapshot = loadLegacySnapshot(from: fileURL, fileManager: fileManager) else {
      return []
    }
    let feedsByID = Dictionary(uniqueKeysWithValues: snapshot.feeds.map { ($0.id, $0) })
    let sorted = snapshot.articles.sorted { lhs, rhs in
      if lhs.isStarred != rhs.isStarred { return lhs.isStarred }
      let leftDate = lhs.publishedAt ?? lhs.fetchedAt
      let rightDate = rhs.publishedAt ?? rhs.fetchedAt
      if leftDate != rightDate { return leftDate > rightDate }
      return lhs.id < rhs.id
    }
    return Array(sorted.prefix(limit)).map { article in
      let feedTitle = feedsByID[article.feedID]?.displayTitle.trimmingCharacters(
        in: .whitespacesAndNewlines)
      let title =
        feedTitle.flatMap { $0.isEmpty ? nil : "\(article.title) · \($0)" }
        ?? article.title
      let body = bestPlainText(article: article, fullText: nil)
      return RSSExplicitArticleCandidate(
        articleID: article.id,
        displayTitle: title,
        characterCount: max(article.title.count, body.count)
      )
    }
  }

  static func articleExists(
    in fileURL: URL,
    articleID: String,
    fileManager: FileManager = .default
  ) -> Bool {
    guard !articleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return false
    }
    let databaseURL = RSSReaderStore.databaseFileURL(for: fileURL)
    if fileManager.fileExists(atPath: databaseURL.path) {
      do {
        let access = try RSSReaderReadAccess(databaseURL: databaseURL)
        return try access.article(id: articleID) != nil
      } catch {
        // Fallback to legacy JSON snapshot if SQLite cannot be opened read-only.
      }
    }
    guard let snapshot = loadLegacySnapshot(from: fileURL, fileManager: fileManager) else {
      return false
    }
    return snapshot.articles.contains { $0.id == articleID }
  }

  static func loadExplicitArticleSnapshot(
    fileURL: URL,
    articleID: String
  ) async -> String? {
    await Task.detached(priority: .userInitiated) {
      guard !Task.isCancelled else { return nil }
      return loadExplicitArticleSnapshotSynchronously(fileURL: fileURL, articleID: articleID)
    }.value
  }

  static func loadExplicitArticleSnapshotSynchronously(
    fileURL: URL,
    articleID: String,
    fileManager: FileManager = .default
  ) -> String? {
    let databaseURL = RSSReaderStore.databaseFileURL(for: fileURL)
    if fileManager.fileExists(atPath: databaseURL.path) {
      do {
        let access = try RSSReaderReadAccess(databaseURL: databaseURL)
        guard let article = try access.article(id: articleID) else { return nil }
        let feedTitle = try access.feeds().first(where: { $0.id == article.feedID })?.displayTitle
        let fullText = try access.fullText(articleID: articleID)
        let highlights = try access.highlights(articleID: articleID)
        return formattedSection(
          article: article,
          feedTitle: feedTitle,
          fullText: fullText,
          highlights: highlights
        )
      } catch {
        // Fallback to legacy JSON snapshot if SQLite cannot be opened read-only.
      }
    }

    guard let snapshot = loadLegacySnapshot(from: fileURL, fileManager: fileManager),
      let article = snapshot.articles.first(where: { $0.id == articleID })
    else { return nil }
    let feedTitle = snapshot.feeds.first(where: { $0.id == article.feedID })?.displayTitle
    let highlights = snapshot.highlights.filter { $0.articleID == articleID }
    return formattedSection(
      article: article,
      feedTitle: feedTitle,
      fullText: nil,
      highlights: highlights
    )
  }

  private static func formattedSection(
    article: RSSArticle,
    feedTitle: String?,
    fullText: RSSArticleFullTextRecord?,
    highlights: [RSSArticleHighlight]
  ) -> String {
    let escapedTitle = sanitizedAttribute(article.title)
    let source = sanitizedAttribute(article.link?.absoluteString ?? "无链接")
    let escapedFeed = sanitizedAttribute(feedTitle ?? "未命名订阅")
    let bodyText = bestPlainText(article: article, fullText: fullText)
    var blocks: [String] = []
    if let feedTitle = feedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !feedTitle.isEmpty
    {
      blocks.append("订阅源：\(feedTitle)")
    }
    if let link = article.link {
      blocks.append("来源：\(link.absoluteString)")
    }
    if !article.tags.isEmpty {
      blocks.append("标签：\(article.tags.joined(separator: "、"))")
    }
    if !bodyText.isEmpty {
      blocks.append("正文：\n\(String(bodyText.prefix(Self.maximumExplicitArticleBodyCharacters)))")
    }
    if !highlights.isEmpty {
      let highlightLines = highlights.prefix(12).map { highlight in
        let note = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.isEmpty {
          return "- 高亮：\(highlight.text)"
        }
        return "- 高亮：\(highlight.text)（批注：\(note)）"
      }
      blocks.append("阅读批注：\n" + highlightLines.joined(separator: "\n"))
    }
    let rawSection = """
      <explicit_rss_article title="\(escapedTitle)" source="\(source)" feed="\(escapedFeed)">
      \(blocks.joined(separator: "\n"))
      </explicit_rss_article>
      """
    return AIOutboundPayloadPrivacyService().sanitize(rawSection).text
  }

  private static func bestPlainText(
    article: RSSArticle,
    fullText: RSSArticleFullTextRecord?
  ) -> String {
    if let fullText, fullText.status == .ready {
      return fullText.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let content = RSSHTMLTextSanitizer.plainText(from: article.contentHTML)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !content.isEmpty { return content }
    return RSSHTMLTextSanitizer.plainText(from: article.summaryHTML)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func sanitizedAttribute(_ value: String) -> String {
    value
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\"", with: "'")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func fileEntry(
    at url: URL,
    fileManager: FileManager
  ) -> RSSReaderFileStamp.Entry? {
    guard fileManager.fileExists(atPath: url.path),
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
    else { return nil }
    return RSSReaderFileStamp.Entry(
      modifiedAt: values.contentModificationDate,
      fileSize: values.fileSize
    )
  }

  private static func loadLegacySnapshot(
    from fileURL: URL,
    fileManager: FileManager
  ) -> RSSReaderSnapshot? {
    let legacyURL = RSSReaderStore.legacyFileURL(for: fileURL)
    guard fileManager.fileExists(atPath: legacyURL.path) else { return nil }
    do {
      let data = try Data(contentsOf: legacyURL)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      return try decoder.decode(RSSReaderSnapshot.self, from: data)
    } catch {
      return nil
    }
  }
}
