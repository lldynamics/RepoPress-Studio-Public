import CryptoKit
import Foundation
import PublishingKnowledgeCore

extension RSSArticleHTMLRenderer {
  private static let renderCacheKeyVersion = 4

  static func renderCacheKey(
    article: RSSArticle,
    feedTitle: String?,
    readingMinutes: Int?,
    allowRemoteImages: Bool,
    mediaAssets: [RSSMediaAsset],
    mediaCacheDirectoryURL: URL?,
    fontSize: Double,
    lineSpacing: Double,
    paragraphSpacing: Double,
    fontFamily: ReaderFontFamily,
    textAlignment: ReaderTextAlignment,
    codeHighlightTheme: ReaderCodeHighlightTheme,
    theme: RSSReadingTheme,
    initialReadingProgress: Double,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let mediaToken = mediaAssets.map { asset in
      "\(stableStringToken(asset.id)):\(stableStringToken(asset.relativePath))"
    }.joined(separator: ",")
    let identity = [
      "version=\(renderCacheKeyVersion)",
      "locale=\(stableStringToken(locale.identifier))",
      "article.id=\(stableStringToken(article.id))",
      "article.link=\(stableStringToken(article.link?.absoluteString))",
      "article.title=\(stableStringToken(article.title))",
      "article.author=\(stableStringToken(article.author))",
      "article.publishedAt=\(stableDateToken(article.publishedAt))",
      "article.summaryHTML=\(stableStringToken(article.summaryHTML))",
      "article.contentHTML=\(stableStringToken(article.contentHTML))",
      "article.webPageSnapshotHTML=\(stableStringToken(article.webPageSnapshotHTML))",
      "article.fetchedAt=\(stableDateToken(article.fetchedAt))",
      "feedTitle=\(stableStringToken(feedTitle))",
      "readingMinutes=\(readingMinutes.map(String.init) ?? "nil")",
      "allowRemoteImages=\(allowRemoteImages ? "true" : "false")",
      "fontSize=\(ReaderTypographyConfiguration.normalizedFontSize(fontSize).bitPattern)",
      "lineSpacing=\(ReaderTypographyConfiguration.normalizedLineSpacing(lineSpacing).bitPattern)",
      "paragraphSpacing=\(ReaderTypographyConfiguration.normalizedParagraphSpacing(paragraphSpacing).bitPattern)",
      "fontFamily=\(fontFamily.rawValue)",
      "textAlignment=\(textAlignment.rawValue)",
      "codeHighlightTheme=\(codeHighlightTheme.rawValue)",
      "theme=\(theme.rawValue)",
      "initialReadingProgress=\(initialReadingProgress.bitPattern)",
      "mediaCacheDirectoryURL=\(stableStringToken(mediaCacheDirectoryURL?.absoluteString))",
      "mediaToken=\(mediaToken)",
    ].joined(separator: "\u{001F}")
    let digest = SHA256.hash(data: Data(identity.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
    return "\(article.id)|v\(renderCacheKeyVersion)|\(digest)"
  }

  private static func stableStringToken(_ value: String?) -> String {
    guard let value else { return "nil" }
    return "\(value.utf8.count):\(value)"
  }

  private static func stableDateToken(_ value: Date?) -> String {
    guard let value else { return "nil" }
    return String(value.timeIntervalSince1970.bitPattern)
  }
}
