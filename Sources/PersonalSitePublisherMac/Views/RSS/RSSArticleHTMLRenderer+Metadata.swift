import Foundation
import PublishingCoreSupport

extension RSSArticleHTMLRenderer {
  static func renderArticleHeader(
    title: String?,
    feedTitle: String?,
    author: String?,
    publishedAt: Date?,
    readingMinutes: Int?,
    locale: Locale
  ) -> String {
    guard let title, !title.isEmpty else { return "" }
    var metaItems: [String] = []
    if let feedTitle, !feedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      metaItems.append(
        "<span class=\"rss-meta-item\">\(escapeText(feedTitle.trimmingCharacters(in: .whitespacesAndNewlines)))</span>"
      )
    }
    if let author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      metaItems.append(
        "<span class=\"rss-meta-item\">\(escapeText(author.trimmingCharacters(in: .whitespacesAndNewlines)))</span>"
      )
    }
    if let publishedAt {
      let dateText = formattedPublicationDate(publishedAt, locale: locale)
      metaItems.append("<span class=\"rss-meta-item\">\(escapeText(dateText))</span>")
    }
    if let readingMinutes, readingMinutes > 0 {
      let readingTime = CoreL10n.format(
        "约 %lld 分钟读完", locale: locale, arguments: [Int64(readingMinutes)])
      metaItems.append("<span class=\"rss-meta-item\">\(escapeText(readingTime))</span>")
    }

    let metaHTML =
      metaItems.isEmpty
      ? ""
      : """
        <div class="rss-article-meta">
          \(metaItems.joined(separator: " · "))
        </div>
      """

    return """
      <header class="rss-article-header">
        <h1 class="rss-article-title">\(escapeText(title))</h1>
        \(metaHTML)
      </header>
      <hr class="rss-header-divider" />
      """
  }

  static func formattedPublicationDate(_ date: Date, locale: Locale) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
  }
}
