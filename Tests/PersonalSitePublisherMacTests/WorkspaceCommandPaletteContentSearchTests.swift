import Combine
import Foundation
import PublishingCoreSupport
import PublishingTestSupport
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class WorkspaceCommandPaletteContentSearchTests: XCTestCase {
  func testSupersededQueryCannotReplaceNewerResults() async throws {
    let oldResult = makeKnowledgeResult(title: "旧查询")
    let newResult = makeKnowledgeResult(title: "新查询")
    let clock = ManualClock()
    let oldSearch = ContentSearchGate()
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, query, _ in
        if query == "旧" {
          // A storage query can finish after its caller is cancelled. The
          // controller must still suppress that late result.
          await oldSearch.wait()
          return [oldResult]
        }
        return [newResult]
      },
      rssSearch: { _, _, _ in [] },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let oldTask = try XCTUnwrap(
      controller.update(
        query: "旧", scope: .resources, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent - .milliseconds(1))
    XCTAssertEqual(controller.knowledgeState, .searching)
    clock.advance(by: .milliseconds(1))
    await oldSearch.waitUntilEntered()
    let newTask = try XCTUnwrap(
      controller.update(
        query: "新", scope: .resources, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(2)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await newTask.value

    XCTAssertEqual(controller.knowledgeResults.map(\.document.title), ["新查询"])
    XCTAssertEqual(controller.knowledgeState, .ready)
    await oldSearch.release()
    await oldTask.value
    XCTAssertEqual(controller.knowledgeResults.map(\.document.title), ["新查询"])
  }

  func testScopeAndEmptyQueryControlWhichPersistentSourceIsRead() async throws {
    var requestedSources: [String] = []
    let clock = ManualClock()
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in
        requestedSources.append("knowledge")
        return []
      },
      rssSearch: { _, _, _ in
        requestedSources.append("rss")
        return []
      },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    controller.update(
      query: "   ", scope: .all, moduleVisibility: .init(), knowledge: knowledge,
      rssStore: rssStore)
    XCTAssertTrue(requestedSources.isEmpty)

    let knowledgeTask = try XCTUnwrap(
      controller.update(
        query: "资料", scope: .resources, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await knowledgeTask.value
    XCTAssertEqual(requestedSources, ["knowledge"])

    let rssTask = try XCTUnwrap(
      controller.update(
        query: "RSS", scope: .rss, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(2)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await rssTask.value
    XCTAssertEqual(requestedSources, ["knowledge", "rss"])
  }

  func testDisabledModulesAreNeverQueriedOrAllowedToPublishStaleResults() async throws {
    var requestedSources: [String] = []
    let clock = ManualClock()
    let rssSearch = ContentSearchGate()
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in
        requestedSources.append("knowledge")
        return []
      },
      rssSearch: { _, _, _ in
        requestedSources.append("rss")
        await rssSearch.wait()
        return []
      },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let oldTask = try XCTUnwrap(
      controller.update(
        query: "RSS", scope: .rss, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await rssSearch.waitUntilEntered()
    controller.update(
      query: "RSS", scope: .rss,
      moduleVisibility: .init(rssEnabled: false), knowledge: knowledge, rssStore: rssStore)
    await rssSearch.release()
    await oldTask.value

    XCTAssertEqual(requestedSources, ["rss"])
    XCTAssertTrue(controller.rssResults.isEmpty)
    XCTAssertEqual(controller.rssState, .idle)
  }

  func testKnowledgeFailureDoesNotDiscardSuccessfulRSSResults() async throws {
    let clock = ManualClock()
    let rssResult = makeRSSResult(title: "Saved article")
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in throw ContentSearchFailure(message: "library failed") },
      rssSearch: { _, _, _ in [rssResult] },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let task = try XCTUnwrap(
      controller.update(
        query: "query", scope: .all, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await task.value

    XCTAssertEqual(controller.knowledgeState, .failed("library failed"))
    XCTAssertTrue(controller.knowledgeResults.isEmpty)
    XCTAssertEqual(controller.rssState, .ready)
    XCTAssertEqual(controller.rssResults, [rssResult])
  }

  func testRSSFailureDoesNotDiscardSuccessfulKnowledgeResults() async throws {
    let clock = ManualClock()
    let knowledgeResult = makeKnowledgeResult(title: "Saved document")
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in [knowledgeResult] },
      rssSearch: { _, _, _ in throw ContentSearchFailure(message: "rss failed") },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let task = try XCTUnwrap(
      controller.update(
        query: "query", scope: .all, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await task.value

    XCTAssertEqual(controller.knowledgeState, .ready)
    XCTAssertEqual(controller.knowledgeResults, [knowledgeResult])
    XCTAssertEqual(controller.rssState, .failed("rss failed"))
    XCTAssertTrue(controller.rssResults.isEmpty)
  }

  func testBothFailuresRemainSpecificToTheirSources() async throws {
    let clock = ManualClock()
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in throw ContentSearchFailure(message: "library failed") },
      rssSearch: { _, _, _ in throw ContentSearchFailure(message: "rss failed") },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let task = try XCTUnwrap(
      controller.update(
        query: "query", scope: .all, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await task.value

    XCTAssertEqual(controller.knowledgeState, .failed("library failed"))
    XCTAssertEqual(controller.rssState, .failed("rss failed"))
  }

  func testCompletedSourceAppearsWhileOtherSourceIsStillSearching() async throws {
    let clock = ManualClock()
    let rssSearch = ContentSearchGate()
    let result = makeKnowledgeResult(title: "Ready first")
    let controller = WorkspaceCommandPaletteContentSearch(
      knowledgeSearch: { _, _, _ in [result] },
      rssSearch: { _, _, _ in
        await rssSearch.wait()
        return []
      },
      clock: clock
    )
    let (knowledge, rssStore, rootURL) = try makeStores()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let ready = expectation(description: "knowledge result appears")
    let observation = controller.$knowledgeState.sink { state in
      if state == .ready { ready.fulfill() }
    }

    let task = try XCTUnwrap(
      controller.update(
        query: "query", scope: .all, moduleVisibility: .init(), knowledge: knowledge,
        rssStore: rssStore))
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteContent)
    await rssSearch.waitUntilEntered()
    await fulfillment(of: [ready], timeout: 2)
    XCTAssertEqual(controller.knowledgeResults, [result])
    XCTAssertEqual(controller.rssState, .searching)
    await rssSearch.release()
    await task.value
    XCTAssertEqual(controller.rssState, .ready)
    observation.cancel()
  }

  private func makeStores() throws -> (KnowledgeStore, RSSReaderStore, URL) {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("palette-controller-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    return (
      KnowledgeStore(
        service: KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("library"))),
      RSSReaderStore(fileURL: rootURL.appendingPathComponent("reader.sqlite")),
      rootURL
    )
  }

  private func makeKnowledgeResult(title: String) -> KnowledgeSearchResult {
    let revisionID = UUID()
    let document = KnowledgeDocument(
      kind: .text,
      title: title,
      currentRevisionID: revisionID
    )
    let chunk = KnowledgeChunk(
      documentID: document.id,
      revisionID: revisionID,
      ordinal: 0,
      content: title,
      tokenEstimate: 1,
      contentHash: "test"
    )
    return KnowledgeSearchResult(
      document: document,
      chunk: chunk,
      score: 1,
      signals: [.fullText]
    )
  }

  private func makeRSSResult(title: String) -> RSSWorkspacePaletteSearchResult {
    let article = RSSArticle(
      id: "article", feedID: UUID(), title: title,
      link: URL(string: "https://example.com/article"), contentHTML: "<p>Saved</p>"
    )
    return RSSWorkspacePaletteSearchResult(
      article: RSSArticleHeader(article: article), snippet: title)
  }
}

private struct ContentSearchFailure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

private actor ContentSearchGate {
  private var entered = false
  private var entryWaiter: CheckedContinuation<Void, Never>?
  private var releaseWaiter: CheckedContinuation<Void, Never>?

  func wait() async {
    entered = true
    entryWaiter?.resume()
    entryWaiter = nil
    await withCheckedContinuation { releaseWaiter = $0 }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { entryWaiter = $0 }
  }

  func release() {
    releaseWaiter?.resume()
    releaseWaiter = nil
  }
}
