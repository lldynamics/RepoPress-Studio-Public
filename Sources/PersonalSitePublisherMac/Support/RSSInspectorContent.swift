import Foundation
import PublishingKnowledgeCore
import SwiftUI

struct RSSInspectorLink: Identifiable, Equatable, Sendable {
  var id: String { url.absoluteString }
  let title: String
  let url: URL
}

/// Local, bounded projections. Reading the inspector never fetches link destinations.
enum RSSInspectorContent {
  enum LinkExtraction: Equatable, Sendable {
    case available([RSSInspectorLink])
    case unavailable(LinkExtractionFailure)
  }

  enum LinkExtractionFailure: Equatable, Sendable {
    case tooLarge
    case unsupportedEntity
    case invalidContent
  }

  static func links(in article: RSSArticle) -> LinkExtraction {
    let html = article.contentHTML.isEmpty ? article.summaryHTML : article.contentHTML
    guard html.utf8.count <= 2 * 1_024 * 1_024 else { return .unavailable(.tooLarge) }
    guard !html.localizedCaseInsensitiveContains("<!ENTITY") else {
      return .unavailable(.unsupportedEntity)
    }
    if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .available([])
    }
    let linkXPath = "//a[@href]"
    guard
      let document = try? XMLDocument(
        xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
      let nodes = try? document.nodes(forXPath: linkXPath)
    else { return .unavailable(.invalidContent) }
    var seen = Set<String>()
    var result: [RSSInspectorLink] = []
    for case let element as XMLElement in nodes.prefix(2_000) {
      guard let raw = element.attribute(forName: "href")?.stringValue else { continue }
      let href = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !href.isEmpty, !href.hasPrefix("#"), href.utf8.count <= 8_192,
        let url = safeWebURL(URL(string: href, relativeTo: article.link)?.absoluteURL),
        seen.insert(url.absoluteString).inserted
      else { continue }
      let title = (element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      result.append(RSSInspectorLink(title: String(title.prefix(160)), url: url))
      if result.count == 50 { break }
    }
    return .available(result)
  }

  static func safeWebURL(_ url: URL?) -> URL? {
    guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      url.host != nil, url.user == nil, url.password == nil
    else { return nil }
    return url
  }

  enum Relation: Int, Comparable {
    case title = 1
    case tag
    case source

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  /// Explicit source/title/tag matches, not an inferred semantic relationship.
  static func relation(
    article: RSSArticleHeader, title: String, tags: [String], sourceURL: URL?
  ) -> Relation? {
    if let source = article.link, source == sourceURL { return .source }
    let articleTags = Set(article.tags.map { $0.lowercased() })
    if tags.contains(where: { articleTags.contains($0.lowercased()) }) { return .tag }
    let query = article.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidate = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if min(query.count, candidate.count) >= 4,
      query.localizedCaseInsensitiveContains(candidate)
        || candidate.localizedCaseInsensitiveContains(query)
    {
      return .title
    }
    return nil
  }
}

// Reader and inspector share only this window's current text selection.
extension RSSReaderView {
  var selectedReaderText: String {
    get { presentation.selectedReaderText }
    nonmutating set { presentation.selectedReaderText = newValue }
  }
}

extension RSSReaderPresentationState {
  func updateReaderSelection(_ text: String, articleID: String?) {
    guard let articleID, articleID == selectedArticleID else { return }
    selectedReaderText = String(text.prefix(20_000))
  }
}

extension RSSReaderView {
  func readerSelectionBinding(for articleID: String?) -> Binding<String> {
    Binding(
      get: { articleID == presentation.selectedArticleID ? presentation.selectedReaderText : "" },
      set: { presentation.updateReaderSelection($0, articleID: articleID) }
    )
  }
}
