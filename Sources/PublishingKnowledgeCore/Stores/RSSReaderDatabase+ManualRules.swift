import Foundation
import SQLite3

struct RSSManualRuleDatabaseVersion: Equatable, Sendable {
  let localChanges: Int64
  let externalVersion: Int64
}

extension RSSReaderDatabase {
  func manualRuleVersion() throws -> RSSManualRuleDatabaseVersion {
    try withCancellableLock { try manualRuleVersionUnlocked() }
  }

  private func manualRuleVersionUnlocked() throws -> RSSManualRuleDatabaseVersion {
    let statement = try prepareUnlocked("PRAGMA data_version;")
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseErrorUnlocked() }
    return RSSManualRuleDatabaseVersion(
      localChanges: sqlite3_total_changes64(handle),
      externalVersion: sqlite3_column_int64(statement, 0))
  }

  func prepareManualRules() throws -> (RSSManualRulePlan, RSSManualRuleDatabaseVersion) {
    let version = try manualRuleVersion()
    try Task.checkCancellation()
    let sourceFeeds = try feeds()
    let sourceRules = try automationRules()
    let sourceArticles: [RSSArticle] = try withCancellableLock {
      try withCancellationProgressHandler {
        let statement = try prepareUnlocked(rssArticleSelectSQL + " ORDER BY id;")
        defer { sqlite3_finalize(statement) }
        var articles: [RSSArticle] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          try Task.checkCancellation()
          articles.append(try decodeArticle(statement))
        }
        try checkStatementCompletion(statement)
        return articles
      }
    }
    guard try manualRuleVersion() == version else { throw RSSManualRuleApplicationError.conflict }
    let plan = try RSSManualRulePlan.compute(
      articles: sourceArticles, feeds: sourceFeeds, rules: sourceRules)
    return (plan, version)
  }

  func commitManualRules(
    _ plan: RSSManualRulePlan, expected: RSSManualRuleDatabaseVersion,
    afterWrite: (@Sendable (Int) throws -> Void)? = nil
  ) throws {
    try withCancellableLock {
      try transactionUnlocked {
        guard try manualRuleVersionUnlocked() == expected else {
          throw RSSManualRuleApplicationError.conflict
        }
        let originals = Dictionary(uniqueKeysWithValues: plan.originals.map { ($0.id, $0) })
        for (index, article) in plan.updates.enumerated() {
          try Task.checkCancellation()
          let statement = try prepareUnlocked(rssArticleSelectSQL + " WHERE id = ?;")
          let current: RSSArticle?
          do {
            defer { sqlite3_finalize(statement) }
            bind(article.id, at: 1, to: statement)
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW || step == SQLITE_DONE else { throw databaseErrorUnlocked() }
            current = step == SQLITE_ROW ? try decodeArticle(statement) : nil
          }
          guard let original = originals[article.id], current == original else {
            throw RSSManualRuleApplicationError.conflict
          }
          try upsertArticleUnlocked(article)
          try afterWrite?(index)
        }
        // Cancellation before this commit boundary rolls back every write, including FTS changes.
        try Task.checkCancellation()
      }
    }
  }
}
