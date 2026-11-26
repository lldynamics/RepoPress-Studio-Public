import Foundation

/// A small in-memory cache for model discovery results.
///
/// Discovery entries use the catalog configuration and a keyed credential
/// digest, so raw API keys are never retained by this type. Entries are
/// bounded by both age and count and are safe to access from concurrent
/// discovery tasks.
public actor AIModelDiscoveryCache {
  public static let shared = AIModelDiscoveryCache()
  public static let defaultTTL: TimeInterval = 5 * 60
  public static let defaultMaximumEntryCount = 16

  public struct InsertionToken: Hashable, Sendable {
    private let id = UUID()

    fileprivate init() {}
  }

  private enum Key: Hashable, Sendable {
    case opaque(String)
    case catalog(AIModelCatalogIdentity)
  }

  private struct Entry: Sendable {
    let models: [AIModelDescriptor]
    let budgetSnapshot: AIModelBudgetSnapshot?
    let expiresAt: Date
    var lastAccess: UInt64
    let insertionToken: InsertionToken
  }

  private let ttl: TimeInterval
  private let maximumEntryCount: Int
  private let insertionBarrier: (@Sendable () async -> Void)?
  private var entries: [Key: Entry] = [:]
  // Only the newest active refresh may publish. An evicted entry has no
  // persistent version record; superseded refresh tokens stay ineligible.
  private var activeRefreshes: [Key: InsertionToken] = [:]
  private var accessCounter: UInt64 = 0

  public init(
    ttl: TimeInterval = AIModelDiscoveryCache.defaultTTL,
    maximumEntryCount: Int = AIModelDiscoveryCache.defaultMaximumEntryCount
  ) {
    self.ttl = max(0, ttl)
    self.maximumEntryCount = max(1, maximumEntryCount)
    insertionBarrier = nil
  }

  /// Internal test-only injection point used to exercise cancellation while
  /// the actor is in the insertion window. Production callers use the public
  /// initializer above, which has no suspension in the insertion path.
  package init(
    ttl: TimeInterval = AIModelDiscoveryCache.defaultTTL,
    maximumEntryCount: Int = AIModelDiscoveryCache.defaultMaximumEntryCount,
    insertionBarrier: (@Sendable () async -> Void)?
  ) {
    self.ttl = max(0, ttl)
    self.maximumEntryCount = max(1, maximumEntryCount)
    self.insertionBarrier = insertionBarrier
  }

  public func value(for key: String, now: Date = Date()) -> [AIModelDescriptor]? {
    entry(for: .opaque(key), now: now)?.models
  }

  func models(for identity: AIModelCatalogIdentity) -> [AIModelDescriptor]? {
    entry(for: .catalog(identity), now: Date())?.models
  }

  func budgetSnapshot(
    for identity: AIModelCatalogIdentity,
    now: Date = Date()
  ) -> AIModelBudgetSnapshot? {
    entry(for: .catalog(identity), now: now)?.budgetSnapshot
  }

  private func entry(for key: Key, now: Date) -> Entry? {
    removeExpiredEntries(now: now)
    guard var entry = entries[key] else { return nil }
    accessCounter &+= 1
    entry.lastAccess = accessCounter
    entries[key] = entry
    return entry
  }

  public func insert(
    _ models: [AIModelDescriptor],
    for key: String,
    now: Date = Date()
  ) async -> InsertionToken? {
    let cacheKey = Key.opaque(key)
    let insertion = beginRefresh(for: cacheKey)
    defer { finishRefresh(for: cacheKey, insertion: insertion) }
    do {
      let didPublish = try await publish(models, for: cacheKey, now: now, insertion: insertion)
      return didPublish ? insertion : nil
    } catch {
      // This nonthrowing cache API treats cancellation before publication as a miss.
      return nil
    }
  }

  private func beginRefresh(for key: Key) -> InsertionToken {
    let insertion = InsertionToken()
    activeRefreshes[key] = insertion
    return insertion
  }

  func refreshCatalog(
    for identity: AIModelCatalogIdentity,
    now: Date? = nil,
    fetch: @Sendable () async throws -> (models: [AIModelDescriptor], isComplete: Bool)
  ) async throws -> [AIModelDescriptor] {
    try Task.checkCancellation()
    let key = Key.catalog(identity)
    let insertion = beginRefresh(for: key)
    defer { finishRefresh(for: key, insertion: insertion) }
    let result = try await fetch()
    try Task.checkCancellation()
    if result.isComplete {
      _ = try await publish(result.models, for: key, now: now ?? Date(), insertion: insertion)
    }
    return result.models
  }

  private func publish(
    _ models: [AIModelDescriptor],
    for key: Key,
    now: Date,
    insertion: InsertionToken
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard ttl > 0, activeRefreshes[key] == insertion else { return false }
    if let insertionBarrier {
      await insertionBarrier()
    }
    let expiresAt = now.addingTimeInterval(ttl)
    let snapshot: AIModelBudgetSnapshot? =
      if case .catalog(let identity) = key {
        AIModelBudgetSnapshot(models: models, identity: identity, expiresAt: expiresAt)
      } else {
        nil
      }
    // Commit the descriptor list and its budget together. Cancellation
    // before this point leaves the previous publication in place.
    try Task.checkCancellation()
    guard activeRefreshes[key] == insertion else { return false }
    removeExpiredEntries(now: now)
    accessCounter &+= 1
    entries[key] = Entry(
      models: models,
      budgetSnapshot: snapshot,
      expiresAt: expiresAt,
      lastAccess: accessCounter,
      insertionToken: insertion
    )
    evictLeastRecentlyUsedEntriesIfNeeded()
    return true
  }

  private func finishRefresh(for key: Key, insertion: InsertionToken) {
    guard activeRefreshes[key] == insertion else { return }
    activeRefreshes[key] = nil
  }

  package func removeValue(
    for key: String,
    ifGeneration insertionToken: InsertionToken
  ) {
    let cacheKey = Key.opaque(key)
    guard entries[cacheKey]?.insertionToken == insertionToken else { return }
    entries[cacheKey] = nil
  }

  public func removeAll() {
    activeRefreshes.removeAll(keepingCapacity: true)
    entries.removeAll(keepingCapacity: true)
  }

  public var count: Int {
    entries.count
  }

  private func removeExpiredEntries(now: Date) {
    entries = entries.filter { _, entry in now < entry.expiresAt }
  }

  private func evictLeastRecentlyUsedEntriesIfNeeded() {
    guard entries.count > maximumEntryCount else { return }
    let overflow = entries.count - maximumEntryCount
    let keysToRemove =
      entries
      .sorted { lhs, rhs in lhs.value.lastAccess < rhs.value.lastAccess }
      .prefix(overflow)
      .map(\.key)
    for key in keysToRemove {
      entries[key] = nil
    }
  }
}
