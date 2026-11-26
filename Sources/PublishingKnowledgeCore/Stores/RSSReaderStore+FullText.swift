import Foundation
import PublishingCoreSupport

extension RSSReaderStore {
  /// Returns the original-page extraction without mutating the feed payload.
  public func fullTextRecord(articleID: String) throws -> RSSArticleFullTextRecord? {
    try database?.fullTextRecord(articleID: articleID)
  }

  public func saveFullTextRecord(_ record: RSSArticleFullTextRecord) throws {
    guard let database else {
      throw RSSReaderError.persistence(CoreL10n.text("全文缓存需要可用的 SQLite 数据库。"))
    }
    try database.upsertFullTextRecord(record)
    bumpMutationRevision()
  }

  /// Persists and reindexes a potentially large extracted page away from the
  /// main actor, then publishes the lightweight store revision update.
  public func saveFullTextRecordAsync(_ record: RSSArticleFullTextRecord) async throws {
    guard let database else {
      throw RSSReaderError.persistence(CoreL10n.text("全文缓存需要可用的 SQLite 数据库。"))
    }
    let task = Task.detached(priority: .utility) {
      try database.upsertFullTextRecord(record)
    }
    try await task.value
    bumpMutationRevision()
  }

  /// Persists extraction results for the current link. A failed or rejected
  /// attempt preserves any ready record for the same link.
  @discardableResult
  public func saveFullTextRecordIfCurrentSourceAsync(
    _ record: RSSArticleFullTextRecord
  ) async throws -> Bool {
    try await saveFullTextRecordIfCurrentSourceAsync(record, condition: .currentSource)
  }

  private func saveFullTextRecordIfCurrentSourceAsync(
    _ record: RSSArticleFullTextRecord,
    condition: RSSReaderDatabase.FullTextWriteCondition
  ) async throws -> Bool {
    guard let database else {
      throw RSSReaderError.persistence(CoreL10n.text("全文缓存需要可用的 SQLite 数据库。"))
    }
    let task = Task.detached(priority: .utility) {
      try database.upsertFullTextRecordIfCurrentSource(record, condition: condition)
    }
    let saved = try await task.value
    if saved { bumpMutationRevision() }
    return saved
  }

  public func deleteFullTextRecord(articleID: String) throws {
    try database?.deleteFullTextRecord(articleID: articleID)
    bumpMutationRevision()
  }

  @discardableResult
  public func prefetchFullTextForOfflineCache(articleIDs: [String]) async -> Int {
    let service = fullTextService
    let broker = RSSArticleFullTextRequestBroker.shared
    let now = Date()
    typealias Candidate = (
      article: RSSArticle,
      cachedRecord: RSSArticleFullTextRecord?,
      baseline: RSSArticleFullTextRecord?
    )
    var candidates: [Candidate] = []
    for articleID in articleIDs {
      do {
        guard let article = try await loadArticle(id: articleID) else { continue }
        guard service.isTruncatedCandidate(article) else { continue }
        let storedRecord = try fullTextRecord(articleID: articleID)
        let cachedRecord: RSSArticleFullTextRecord? = storedRecord.flatMap { record in
          guard record.articleID == article.id,
            record.sourceURL?.absoluteString == article.link?.absoluteString
          else {
            return nil
          }
          return record
        }
        if cachedRecord?.status == .ready { continue }
        if let retryAfter = cachedRecord?.retryAfter, retryAfter > now { continue }
        candidates.append((article, cachedRecord, storedRecord))
      } catch {
        continue
      }
    }

    let allowsPrivateNetworkAccess = privateNetworkAccessEnabled
    let extractionOperation:
      @Sendable (
        RSSArticle,
        RSSArticleFullTextRecord?
      ) async -> RSSArticleFullTextRecord = { article, cachedRecord in
        do {
          return try await broker.fetch(
            article: article,
            cachedRecord: cachedRecord,
            allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
            service: service
          )
        } catch {
          return service.failureRecord(
            for: article,
            cachedRecord: cachedRecord,
            error: error
          )
        }
      }
    return await withTaskGroup(
      of: (Int, RSSArticleFullTextRecord).self
    ) { group in
      var nextCandidateIndex = 0
      func enqueueCandidate() {
        guard nextCandidateIndex < candidates.count else { return }
        let index = nextCandidateIndex
        let candidate = candidates[index]
        nextCandidateIndex += 1
        group.addTask {
          (index, await extractionOperation(candidate.article, candidate.cachedRecord))
        }
      }
      for _ in 0..<min(2, candidates.count) { enqueueCandidate() }

      var successfulCount = 0
      while let (index, record) = await group.next() {
        do {
          if try await saveFullTextRecordIfCurrentSourceAsync(
            record, condition: .unchangedCache(candidates[index].baseline)
          ), record.status == .ready {
            successfulCount += 1
          }
        } catch {
          // Keep draining the bounded queue even if one persistence fails.
        }
        enqueueCandidate()
      }
      return successfulCount
    }
  }
}
