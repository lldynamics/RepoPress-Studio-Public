import Foundation
import PublishingKnowledgeCore

enum RSSShortcutRouting {
  @MainActor
  static func applySubscribeFeed(
    _ url: URL,
    rssEnabled: Bool,
    presentation: RSSReaderPresentationState,
    rssStore: RSSReaderStore,
    selectRSSSection: () -> Void
  ) {
    guard rssEnabled else { return }
    selectRSSSection()
    presentation.addSubscription(url.absoluteString, to: rssStore)
  }

  @MainActor
  static func applyOpenRSS(
    articleID: String?,
    feedID: UUID?,
    rssEnabled: Bool,
    presentation: RSSReaderPresentationState,
    rssStore: RSSReaderStore,
    selectRSSSection: () -> Void
  ) {
    guard rssEnabled else { return }
    selectRSSSection()
    presentation.selectedScope = feedID.map { .feed($0) } ?? .all
    if let articleID {
      _ = presentation.openContentSearchResult(articleID, in: rssStore)
    } else {
      presentation.selectedArticleID = nil
    }
  }
}

extension ContentView {
  func handleRSSShortcut(_ request: WorkbenchShortcutRequest) {
    let rssEnabled = WorkspaceModuleVisibility.load(defaults: .standard).rssEnabled
    switch request {
    case .subscribeRSSFeed(let url):
      RSSShortcutRouting.applySubscribeFeed(
        url,
        rssEnabled: rssEnabled,
        presentation: rssPresentation,
        rssStore: rssStore,
        selectRSSSection: { selectWorkspaceSection(.rss) }
      )
    case .openRSSArticle(let articleID, let feedID):
      RSSShortcutRouting.applyOpenRSS(
        articleID: articleID,
        feedID: feedID,
        rssEnabled: rssEnabled,
        presentation: rssPresentation,
        rssStore: rssStore,
        selectRSSSection: { selectWorkspaceSection(.rss) }
      )
    default:
      break
    }
  }
}
