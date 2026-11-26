import Foundation
import PublishingCoreSupport

public enum RSSManualRuleApplicationError: Error, LocalizedError {
  case conflict
  public var errorDescription: String? {
    CoreL10n.text("文章或规则已变化，本次未应用。请重新运行规则。")
  }
}

struct RSSManualRuleHooks: Sendable {
  var beforeCommit: (@MainActor @Sendable (Bool) async throws -> Void)?
  var afterWrite: (@Sendable (Int) throws -> Void)?
  static let none = RSSManualRuleHooks()
}

struct RSSManualRulePlan: Sendable {
  let originals: [RSSArticle]
  let updates: [RSSArticle]
  let notifications: [RSSImportantArticleNotificationEvent]
  let computedOffMainThread: Bool

  static func compute(articles: [RSSArticle], feeds: [RSSFeed], rules: [RSSAutomationRule]) throws
    -> Self
  {
    var updates: [RSSArticle] = []
    var notifications: [RSSImportantArticleNotificationEvent] = []
    let grouped = Dictionary(grouping: articles, by: \.feedID)
    let now = Date()
    for feed in feeds {
      try Task.checkCancellation()
      let evaluation = try RSSAutomationRuleEngine.applyRulesCancellable(
        rules, to: grouped[feed.id] ?? [], feed: feed, now: now)
      updates += evaluation.updatedArticles.filter { evaluation.modifiedArticleIDs.contains($0.id) }
      notifications += evaluation.notifyArticles.map {
        RSSImportantArticleNotificationEvent(
          feedID: feed.id, feedTitle: feed.displayTitle,
          articleID: $0.id, articleTitle: $0.title, reason: .automationRule)
      }
    }
    try Task.checkCancellation()
    return Self(
      originals: articles, updates: updates, notifications: notifications,
      computedOffMainThread: !Thread.isMainThread)
  }
}
