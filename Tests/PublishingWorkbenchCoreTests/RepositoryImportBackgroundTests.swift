import Foundation
import XCTest
import os

@testable import PublishingWorkbenchCore

#if DEBUG
  @MainActor
  final class RepositoryImportBackgroundTests: XCTestCase {
    func testLocalImportUsesOneRemoteBatchAndParsesBaselinesOffMainActor() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

      let parseProbe = ImportThreadProbe()
      let importService = LocalContentImportService(
        fileManager: .default,
        contentIndexDirectoryURL: nil,
        isContentIndexEnabled: false,
        frontMatterParseObserver: { parseProbe.record() },
        imageReferenceScanObserver: nil
      )
      let store = try makeStore(importService: importService)
      var profile = store.activeProfile
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
      _ = profile.rememberLocalRepositoryRoot(fixture.rootURL)
      store.updateActiveProfile(profile)

      let batchProbe = RemoteSnapshotProbe()
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await batchProbe.record()
      }
      let summary = await store.importDraftsFromLocalRepositoryAsync()
      store.repositoryStore.remoteFileSnapshotTestHook = nil

      XCTAssertEqual(summary.insertedCount, 1)
      XCTAssertEqual(summary.updatedCount, 0)
      let operationEvent = try XCTUnwrap(store.operationHistory.records.first)
      XCTAssertEqual(store.operationHistory.records.count, 1)
      XCTAssertEqual(operationEvent.kind, .localContentImport)
      XCTAssertEqual(operationEvent.outcome, .succeeded)
      XCTAssertEqual(operationEvent.actor, .user)
      XCTAssertEqual(operationEvent.profileID, profile.id)
      XCTAssertEqual(operationEvent.createdItemCount, 1)
      let batchInvocationCount = await batchProbe.count
      XCTAssertEqual(batchInvocationCount, 1)
      XCTAssertGreaterThanOrEqual(parseProbe.totalCount, 1)
      XCTAssertEqual(parseProbe.mainThreadCount, 0)
      let imported = try XCTUnwrap(
        store.drafts.first { $0.repositoryPath == fixture.articlePath }
      )
      XCTAssertNil(imported.repositorySHA)
      XCTAssertNotNil(imported.repositoryImportFingerprint)
      XCTAssertNotEqual(imported.repositoryBinding?.verification, .verified)
    }

    func testLocalImportAdoptsBaselineOnlyWhenRemoteDocumentMatchesRenderedDraft() async throws {
      var matchingProfile = SiteProfile.defaultProfile
      matchingProfile.contentRoot = "content"
      matchingProfile.markdownPathPattern = "content/posts/{slug}.md"
      let matchingDate = try XCTUnwrap(
        Calendar(identifier: .gregorian).date(
          from: DateComponents(year: 2026, month: 8, day: 29)
        )
      )
      let matchingDraft = ArticleDraft(
        siteProfileID: matchingProfile.id,
        title: "Remote baseline",
        date: matchingDate,
        slug: "background-import",
        authors: ["Jinfang"],
        draft: false,
        bodyMarkdown: "Remote baseline body.",
        repositoryPath: "content/posts/background-import.md"
      )
      let matchingDocument = FrontMatterRenderer().renderDocument(
        draft: matchingDraft,
        profile: matchingProfile
      )
      let fixture = try makeFixture(
        remoteDocument: matchingDocument,
        localDocument: matchingDocument
      )
      defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

      let store = try makeStore(
        importService: LocalContentImportService(isContentIndexEnabled: false))
      var profile = store.activeProfile
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
      _ = profile.rememberLocalRepositoryRoot(fixture.rootURL)
      store.updateActiveProfile(profile)

      let summary = await store.importDraftsFromLocalRepositoryAsync()
      XCTAssertEqual(summary.insertedCount, 1)
      let imported = try XCTUnwrap(
        store.drafts.first { $0.repositoryPath == fixture.articlePath }
      )
      XCTAssertEqual(imported.repositorySHA, fixture.remoteBlobSHA)
      XCTAssertNotNil(imported.repositoryImportFingerprint)
    }

    func testLocalImportDropsBatchResultWhenRepositoryProfileDrifts() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

      let store = try makeStore(
        importService: LocalContentImportService(isContentIndexEnabled: false))
      var profile = store.activeProfile
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
      _ = profile.rememberLocalRepositoryRoot(fixture.rootURL)
      store.updateActiveProfile(profile)

      let gate = RemoteSnapshotGate()
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await gate.waitUntilReleased()
      }
      let importTask = Task { @MainActor in
        await store.importDraftsFromLocalRepositoryAsync()
      }
      for _ in 0..<100 {
        if await gate.hasEntered { break }
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      let didEnter = await gate.hasEntered
      XCTAssertTrue(didEnter)

      let changedRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent(
          "RepositoryImportProfileDrift-\(UUID().uuidString)",
          isDirectory: true
        )
      try FileManager.default.createDirectory(at: changedRoot, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: changedRoot) }
      var changedProfile = store.activeProfile
      _ = changedProfile.rememberLocalRepositoryRoot(changedRoot)
      store.updateActiveProfile(changedProfile)
      store.setPublishActionMessage("上一个操作失败。", status: .failure)

      await gate.release()
      let summary = await importTask.value
      store.repositoryStore.remoteFileSnapshotTestHook = nil

      XCTAssertEqual(summary.changedCount, 0)
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      let operationEvent = try XCTUnwrap(store.operationHistory.records.first)
      XCTAssertEqual(store.operationHistory.records.count, 1)
      XCTAssertEqual(operationEvent.kind, .localContentImport)
      XCTAssertEqual(operationEvent.outcome, .cancelled)
    }

    func testLocalImportCancellationDoesNotPublishHydratedDrafts() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

      let store = try makeStore(
        importService: LocalContentImportService(isContentIndexEnabled: false))
      var profile = store.activeProfile
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
      _ = profile.rememberLocalRepositoryRoot(fixture.rootURL)
      store.updateActiveProfile(profile)

      let gate = RemoteSnapshotGate()
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await gate.waitUntilReleased()
      }
      let importTask = Task { @MainActor in
        await store.importDraftsFromLocalRepositoryAsync()
      }
      for _ in 0..<100 {
        if await gate.hasEntered { break }
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      let didEnter = await gate.hasEntered
      XCTAssertTrue(didEnter)

      store.setPublishActionMessage("上一个操作失败。", status: .failure)
      importTask.cancel()
      await gate.release()
      let summary = await importTask.value
      store.repositoryStore.remoteFileSnapshotTestHook = nil

      XCTAssertEqual(summary.changedCount, 0)
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      let operationEvent = try XCTUnwrap(store.operationHistory.records.first)
      XCTAssertEqual(store.operationHistory.records.count, 1)
      XCTAssertEqual(operationEvent.kind, .localContentImport)
      XCTAssertEqual(operationEvent.outcome, .cancelled)
    }

    func testWritingPreparationRejectsProfileEditsAndCancellationDuringImport() async throws {
      for cancelTask in [false, true] {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
        let store = try makeStore(
          importService: LocalContentImportService(isContentIndexEnabled: false))
        var profile = store.activeProfile
        profile.repositoryProvider = .github
        profile.repositoryBaseURL = "https://api.github.com"
        profile.repoOwner = "owner"
        profile.repoName = "site"
        profile.contentRoot = "content"
        profile.markdownPathPattern = "content/posts/{slug}.md"
        _ = profile.rememberLocalRepositoryRoot(fixture.rootURL)
        store.updateActiveProfile(profile)
        let selectedID = store.selectedDraftID
        let selectedSection = store.selectedSection

        let gate = RemoteSnapshotGate()
        store.repositoryStore.remoteFileSnapshotTestHook = {
          await gate.waitUntilReleased()
        }
        let preparation = Task { @MainActor in
          await store.prepareRepositoryForWriting(expectedProfile: profile)
        }
        for _ in 0..<200 {
          if await gate.hasEntered { break }
          try await Task.sleep(nanoseconds: 10_000_000)
        }
        let didEnter = await gate.hasEntered
        if cancelTask {
          preparation.cancel()
        } else {
          var editedProfile = store.activeProfile
          editedProfile.name = "Edited during preparation"
          store.updateActiveProfile(editedProfile)
        }
        await gate.release()
        let result = await preparation.value
        store.repositoryStore.remoteFileSnapshotTestHook = nil

        XCTAssertTrue(didEnter, "The test must interrupt an in-flight import.")
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertEqual(result.summary.insertedCount, 0)
        XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
        XCTAssertEqual(store.selectedDraftID, selectedID)
        XCTAssertEqual(store.selectedSection, selectedSection)
      }
    }

    private func makeStore(importService: LocalContentImportService) throws -> WorkbenchStore {
      let persistenceURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("RepositoryImportBackground-\(UUID().uuidString).json")
      return WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: persistenceURL),
        safeMode: true,
        localContentImportService: importService, keychainTokenStore: .inMemoryAI(),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
      )
    }

    private func makeFixture(
      remoteDocument: String? = nil,
      localDocument: String? = nil
    ) throws -> RepositoryImportFixture {
      let rootURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("RepositoryImportFixture-\(UUID().uuidString)", isDirectory: true)
      let contentURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
      try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
      _ = try git(["init", "-b", "main"], rootURL: rootURL)
      _ = try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
      _ = try git(["config", "user.name", "Tests"], rootURL: rootURL)
      try "initial\n".write(
        to: rootURL.appendingPathComponent("README.md"),
        atomically: true,
        encoding: .utf8
      )
      _ = try git(["add", "README.md"], rootURL: rootURL)
      _ = try git(["commit", "-m", "Initial"], rootURL: rootURL)

      let articlePath = "content/posts/background-import.md"
      _ = try git(["switch", "-c", "remote-work"], rootURL: rootURL)
      try
        (remoteDocument ?? """
          ---
          title: "Remote baseline"
          slug: background-import
          ---

          Remote baseline body.
          """).write(
          to: rootURL.appendingPathComponent(articlePath),
          atomically: true,
          encoding: .utf8
        )
      _ = try git(["add", articlePath], rootURL: rootURL)
      _ = try git(["commit", "-m", "Remote article"], rootURL: rootURL)
      let remoteCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
      let remoteBlobSHA = try git(
        ["rev-parse", "\(remoteCommit):\(articlePath)"],
        rootURL: rootURL
      )

      _ = try git(["switch", "main"], rootURL: rootURL)
      _ = try git(
        ["remote", "add", "origin", "https://github.com/owner/site.git"], rootURL: rootURL)
      _ = try git(["update-ref", "refs/remotes/origin/main", remoteCommit], rootURL: rootURL)
      _ = try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
      _ = try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)
      // Git removes the now-empty content directory when switching back to the
      // main branch, so recreate it before writing the local working-tree copy.
      try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
      try
        (localDocument ?? """
          ---
          title: "Local article"
          slug: background-import
          ---

          Local working tree body.
          """).write(
          to: rootURL.appendingPathComponent(articlePath),
          atomically: true,
          encoding: .utf8
        )

      return RepositoryImportFixture(
        rootURL: rootURL,
        articlePath: articlePath,
        remoteBlobSHA: remoteBlobSHA
      )
    }

    @discardableResult
    private func git(_ arguments: [String], rootURL: URL) throws -> String {
      try gitTestCommand(
        arguments,
        rootURL: rootURL,
        errorDomain: "RepositoryImportBackgroundTests"
      )
    }
  }

  private struct RepositoryImportFixture {
    let rootURL: URL
    let articlePath: String
    let remoteBlobSHA: String
  }

  private final class ImportThreadProbe: Sendable {
    private struct State: Sendable {
      var total = 0
      var main = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func record() {
      state.withLock { current in
        current.total += 1
        if Thread.isMainThread {
          current.main += 1
        }
      }
    }

    var totalCount: Int {
      state.withLock { $0.total }
    }

    var mainThreadCount: Int {
      state.withLock { $0.main }
    }
  }

  private actor RemoteSnapshotProbe {
    private var invocations = 0

    func record() {
      invocations += 1
    }

    var count: Int { invocations }
  }

  private actor RemoteSnapshotGate {
    private(set) var hasEntered = false
    private var continuation: CheckedContinuation<Void, Never>?

    func waitUntilReleased() async {
      hasEntered = true
      await withCheckedContinuation { continuation = $0 }
    }

    func release() {
      continuation?.resume()
      continuation = nil
    }
  }
#endif
