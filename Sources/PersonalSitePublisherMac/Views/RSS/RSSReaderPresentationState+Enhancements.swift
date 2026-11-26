import Foundation
import PublishingKnowledgeCore

extension RSSReaderPresentationState {
  func deduplicatedMatchingArticles(
    _ filtered: [RSSArticleHeader],
    in store: RSSReaderStore
  ) -> [RSSArticleHeader] {
    if case .feed = selectedScope {
      return filtered
    }
    return store.deduplicatedHeaders(from: filtered)
  }
}
