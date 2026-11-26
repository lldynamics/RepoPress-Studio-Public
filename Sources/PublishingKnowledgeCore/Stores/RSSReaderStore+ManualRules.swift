import Foundation
import PublishingCoreSupport

extension RSSReaderStore {
  @discardableResult
  func applyManualAutomationRules(hooks: RSSManualRuleHooks) async throws -> Int {
    guard requireCompleteArticleIndex() else { return 0 }
    let revision = mutationRevision
    let rules = governanceState.automationRules
    let sourceFeeds = feeds
    let sourceArticles = legacyArticles
    let db = database
    let preparation = Task.detached(priority: .utility) {
      if let db {
        return try db.prepareManualRules() as (RSSManualRulePlan, RSSManualRuleDatabaseVersion?)
      }
      return (
        try RSSManualRulePlan.compute(articles: sourceArticles, feeds: sourceFeeds, rules: rules),
        nil
      )
    }
    let (plan, version) = try await withTaskCancellationHandler {
      try await preparation.value
    } onCancel: {
      preparation.cancel()
    }
    try await hooks.beforeCommit?(plan.computedOffMainThread)
    try Task.checkCancellation()
    guard mutationRevision == revision, governanceState.automationRules == rules,
      feeds == sourceFeeds,
      database === db
    else { throw RSSManualRuleApplicationError.conflict }

    var reconciled = true
    if let db, let version {
      let commit = Task.detached(priority: .utility) {
        try db.commitManualRules(plan, expected: version, afterWrite: hooks.afterWrite)
      }
      try await withTaskCancellationHandler {
        try await commit.value
      } onCancel: {
        commit.cancel()
      }
      // The commit has succeeded. A later cancellation must not be reported as "nothing changed".
      reconciled = await reconcileManualRuleHeaders(ids: Set(plan.updates.map(\.id)), database: db)
    } else {
      // Compatibility JSON writes remain serialized on the main actor. Only evaluation is detached;
      // no background writer may race existing JSON mutation paths.
      let byID = Dictionary(uniqueKeysWithValues: plan.updates.map { ($0.id, $0) })
      let updated = legacyArticles.map { byID[$0.id] ?? $0 }
      try persistLegacySnapshotIfNeeded(feeds: feeds, articles: updated, highlights: highlights)
      legacyArticles = updated
      articleHeaders = updated.map(RSSArticleHeader.init(article:))
      invalidatePayloads(for: byID.keys)
      if !plan.updates.isEmpty { bumpMutationRevision() }
    }
    if reconciled, governanceState.automationRules == rules {
      emitImportantNotificationEventsIfNeeded(plan.notifications)
    }
    let feedCount = Set(plan.updates.map(\.feedID)).count
    statusMessage =
      plan.updates.isEmpty
      ? CoreL10n.text("现有文章未命中任何自动化规则。")
      : CoreL10n.format(
        "已对 %lld 个订阅中的 %lld 篇文章应用自动化规则。", Int64(feedCount), Int64(plan.updates.count))
    if !reconciled {
      statusMessage = CoreL10n.text("规则已写入，列表状态仍在变化，请刷新阅读列表。")
    }
    return plan.updates.count
  }

  private func reconcileManualRuleHeaders(ids: Set<String>, database db: RSSReaderDatabase) async
    -> Bool
  {
    guard !ids.isEmpty else { return true }
    invalidatePayloads(for: ids)
    // Read back current rows rather than publishing an old plan over a newer read/star/refresh.
    for _ in 0..<3 {
      let revision = mutationRevision
      do {
        let rows = try await Task.detached(priority: .utility) { try db.articles(ids: ids) }.value
        guard database === db else { return false }
        guard mutationRevision == revision else { continue }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        articleHeaders = articleHeaders.compactMap { header in
          guard ids.contains(header.id) else { return header }
          return byID[header.id].map(RSSArticleHeader.init(article:))
        }
        bumpMutationRevision()
        return true
      } catch { break }
    }
    // Never replace newer UI state with an obsolete plan if refreshes keep racing the readback.
    lastError = CoreL10n.text("规则已写入，列表状态仍在变化，请刷新阅读列表。")
    return false
  }
}
