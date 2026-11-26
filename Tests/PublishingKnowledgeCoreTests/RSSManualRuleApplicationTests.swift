import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class RSSManualRuleApplicationTests: XCTestCase {
  private struct Fixture: Sendable {
    let store: RSSReaderStore
    let database: RSSReaderDatabase
    let fileURL: URL
    let feed: RSSFeed
  }

  private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Synthetic fixture cleanup failed: \(error)")
      }
    }
    let suite = "ManualRuleTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let seed = try RSSReaderDatabase(fileURL: fileURL)
    let feed = RSSFeed(
      title: "Synthetic", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")))
    try seed.upsertFeed(feed)
    try seed.upsertArticles(
      (0..<3).map { RSSArticle(id: "item-\($0)", feedID: feed.id, title: "Item \($0)") })
    try seed.upsertAutomationRule(
      RSSAutomationRule(name: "Star", pattern: "Item", actionKind: .star))
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true)
      }, userDefaults: defaults, bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL))
    try await body(
      Fixture(store: store, database: XCTUnwrap(store.database), fileURL: fileURL, feed: feed))
  }

  func testSyntheticManualRuleCommitTiming() async throws {
    // Diagnostic samples, not a throughput or UI-responsiveness guarantee.
    for articleCount in [100, 1_000] {
      try await withFixture { fixture in
        try fixture.database.upsertArticles(
          (0..<articleCount).map {
            RSSArticle(id: "item-\($0)", feedID: fixture.feed.id, title: "Item \($0)")
          })
        let timings = try await Task.detached {
          let clock = ContinuousClock()
          let preparationStarted = clock.now
          let (plan, version) = try fixture.database.prepareManualRules()
          let commitStarted = clock.now
          try fixture.database.commitManualRules(plan, expected: version)
          return (
            plan.updates.count, preparationStarted.duration(to: commitStarted),
            commitStarted.duration(to: clock.now)
          )
        }.value
        XCTAssertEqual(timings.0, articleCount)
        XCTAssertTrue(try fixture.database.articles().allSatisfy(\.isStarred))
        print(
          "RSS_SYNTHETIC_TIMING rows=\(articleCount) prepare=\(timings.1) lockedCommit=\(timings.2)"
        )
      }
    }
  }

  func testRunsOffMainAndPublishesCommittedResults() async throws {
    try await withFixture { fixture in
      let count = try await fixture.store.applyManualAutomationRules(
        hooks: RSSManualRuleHooks(beforeCommit: { offMain in
          XCTAssertTrue(offMain)
        }))
      XCTAssertEqual(count, 3)
      XCTAssertTrue(try fixture.database.articles().allSatisfy(\.isStarred))
      XCTAssertTrue(fixture.store.articleHeaders.allSatisfy(\.isStarred))
    }
  }

  func testConcurrentRefreshPersistenceRejectsStalePlan() async throws {
    try await withFixture { fixture in
      do {
        _ = try await fixture.store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(beforeCommit: { _ in
            var latest = try XCTUnwrap(fixture.database.articles().first)
            latest.title = "Refreshed article"
            try fixture.database.upsertArticles([latest])
          }))
        XCTFail("Expected conflict")
      } catch { XCTAssertTrue(error is RSSManualRuleApplicationError) }
      let rows = try fixture.database.articles()
      XCTAssertTrue(rows.contains { $0.title == "Refreshed article" })
      XCTAssertTrue(rows.allSatisfy { !$0.isStarred })
    }
  }

  func testConcurrentFeedRefreshRejectsThePreparedPlan() async throws {
    try await withFixture { fixture in
      do {
        _ = try await fixture.store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(beforeCommit: { _ in
            await fixture.store.refresh(feedID: fixture.feed.id)
          }))
        XCTFail("Expected refresh conflict")
      } catch { XCTAssertTrue(error is RSSManualRuleApplicationError) }
      XCTAssertTrue(try fixture.database.articles().allSatisfy { !$0.isStarred })
    }
  }

  func testOtherSQLiteConnectionChangeRejectsPlan() async throws {
    try await withFixture { fixture in
      do {
        _ = try await fixture.store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(beforeCommit: { _ in
            let other = try RSSReaderDatabase(fileURL: fixture.fileURL)
            try other.updateRead(articleID: "item-0", readAt: Date())
          }))
        XCTFail("Expected external-version conflict")
      } catch { XCTAssertTrue(error is RSSManualRuleApplicationError) }
      XCTAssertTrue(try fixture.database.articles().allSatisfy { !$0.isStarred })
      XCTAssertNotNil(try fixture.database.articles().first { $0.id == "item-0" }?.readAt)
    }
  }

  func testManualReadAndRuleEditsRejectBeforeCommit() async throws {
    for changeRule in [false, true] {
      try await withFixture { fixture in
        do {
          _ = try await fixture.store.applyManualAutomationRules(
            hooks: RSSManualRuleHooks(beforeCommit: { _ in
              if changeRule {
                var rule = try XCTUnwrap(fixture.store.automationRules.first)
                rule.isEnabled = false
                try fixture.store.upsertAutomationRule(rule)
              } else {
                fixture.store.markRead("item-0")
              }
            }))
          XCTFail("Expected state-version conflict")
        } catch { XCTAssertTrue(error is RSSManualRuleApplicationError) }
        XCTAssertTrue(try fixture.database.articles().allSatisfy { !$0.isStarred })
        if !changeRule {
          XCTAssertNotNil(try fixture.database.articles().first { $0.id == "item-0" }?.readAt)
        }
      }
    }
  }

  func testCancellationBeforeCommitMakesNoChanges() async throws {
    try await withFixture { fixture in
      let gate = ManualRuleTestGate()
      let task = Task {
        try await fixture.store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(beforeCommit: { _ in await gate.pause() }))
      }
      await gate.waitUntilPaused()
      task.cancel()
      await gate.release()
      do {
        _ = try await task.value
        XCTFail("Expected cancellation")
      } catch { XCTAssertTrue(error is CancellationError) }
      XCTAssertTrue(try fixture.database.articles().allSatisfy { !$0.isStarred })
    }
  }

  func testSharedDatabaseLockStillSerializesSynchronousManualMutations() async throws {
    try await withFixture { fixture in
      let entered = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
      let manualStarted = DispatchSemaphore(value: 0)
      let run = Task {
        try await fixture.store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(afterWrite: { index in
            if index == 0 {
              entered.signal()
              release.wait()
            }
          }))
      }
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          entered.wait()
          continuation.resume()
        }
      }
      let releaser = Task.detached {
        await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            manualStarted.wait()
            continuation.resume()
          }
        }
        try await Task.sleep(for: .milliseconds(50))
        release.signal()
      }
      let started = Date()
      manualStarted.signal()
      fixture.store.markRead("item-0")
      // This intentionally records the remaining lock-contention limitation, not a responsiveness guarantee.
      XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.03)
      try await releaser.value
      _ = try await run.value
      let updated = try XCTUnwrap(fixture.database.articles().first { $0.id == "item-0" })
      XCTAssertTrue(updated.isStarred)
      XCTAssertNotNil(updated.readAt)
    }
  }

  func testLegacyJSONNormalConflictAndWriteFailurePreserveState() async throws {
    for mode in 0..<3 {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer {
        do { try FileManager.default.removeItem(at: root) } catch {
          XCTFail("Synthetic JSON fixture cleanup failed: \(error)")
        }
      }
      let suite = "ManualLegacyTests.\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let fileURL = root.appendingPathComponent("reader.json")
      let feed = RSSFeed(
        title: "Synthetic", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")))
      let article = RSSArticle(id: "legacy", feedID: feed.id, title: "Item")
      let rule = RSSAutomationRule(name: "Star", pattern: "Item", actionKind: .star)
      let snapshot = RSSReaderSnapshot(
        feeds: [feed], articles: [article], highlights: [], automationRules: [rule])
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      let original = try encoder.encode(snapshot)
      try original.write(to: fileURL)
      let bootstrap = RSSReaderBootstrap(
        databaseURL: root.appendingPathComponent("reader.sqlite"), legacyURL: fileURL,
        feeds: [feed], articleHeaders: [RSSArticleHeader(article: article)], highlights: [],
        mediaAssets: [], automationRules: [rule], legacyArticles: [article], articleCount: 1,
        loadedAllArticleHeaders: true, statusMessage: nil, errorMessage: nil, database: nil)
      let manager: FileManager = mode == 2 ? ManualRuleFailingWriteFileManager() : .default
      let store = RSSReaderStore(
        fileURL: fileURL, fileManager: manager,
        fetchOperation: { _, _, _ in
          RSSFeedFetchResult(
            parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true)
        }, userDefaults: defaults, bootstrap: bootstrap)
      do {
        _ = try await store.applyManualAutomationRules(
          hooks: RSSManualRuleHooks(beforeCommit: { offMain in
            XCTAssertTrue(offMain)
            if mode == 1 {
              var disabled = rule
              disabled.isEnabled = false
              try store.upsertAutomationRule(disabled)
            }
          }))
        XCTAssertEqual(mode, 0)
      } catch { XCTAssertNotEqual(mode, 0) }
      XCTAssertEqual(store.articleHeaders.first?.isStarred, mode == 0)
      XCTAssertEqual(store.legacyArticles.first?.isStarred, mode == 0)
      let bytes = try Data(contentsOf: fileURL)
      if mode == 2 { XCTAssertEqual(bytes, original) }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let persisted = try decoder.decode(RSSReaderSnapshot.self, from: bytes)
      XCTAssertEqual(persisted.articles.first?.isStarred, mode == 0)
      if mode == 1 { XCTAssertEqual(persisted.automationRules.first?.isEnabled, false) }
    }
  }

  func testFailureAndMidWriteCancellationRollbackWholeBatch() async throws {
    for cancel in [false, true] {
      try await withFixture { fixture in
        do {
          _ = try await fixture.store.applyManualAutomationRules(
            hooks: RSSManualRuleHooks(afterWrite: { index in
              if index == 0 {
                if cancel {
                  withUnsafeCurrentTask { $0?.cancel() }
                } else {
                  throw RSSManualRuleApplicationError.conflict
                }
              }
            }))
          XCTFail("Expected rollback")
        } catch {
          XCTAssertTrue(error is CancellationError || error is RSSManualRuleApplicationError)
        }
        XCTAssertTrue(try fixture.database.articles().allSatisfy { !$0.isStarred })
        XCTAssertTrue(fixture.store.articleHeaders.allSatisfy { !$0.isStarred })
      }
    }
  }
}

private actor ManualRuleTestGate {
  private var waiting: CheckedContinuation<Void, Never>?
  private var observer: CheckedContinuation<Void, Never>?
  private var paused = false
  func pause() async {
    paused = true
    observer?.resume()
    observer = nil
    await withCheckedContinuation { waiting = $0 }
  }
  func waitUntilPaused() async {
    if paused { return }
    await withCheckedContinuation { observer = $0 }
  }
  func release() {
    waiting?.resume()
    waiting = nil
  }
}

private final class ManualRuleFailingWriteFileManager: FileManager {
  override func createDirectory(
    at url: URL, withIntermediateDirectories: Bool, attributes: [FileAttributeKey: Any]? = nil
  ) throws {
    throw CocoaError(.fileWriteOutOfSpace)
  }
}
