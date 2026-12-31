import Combine
import CoreServices
import Foundation
import XCTest
import os

@testable import PublishingWorkbenchCore

/// FSEventStreamStart can succeed before the daemon delivers its first batch.
/// Probe only an ignored path so the operation under test still happens once.
func waitForFileEventDelivery(
  in directory: URL, lastEventID: () async -> UInt64?
) async throws {
  let probe = directory.appendingPathComponent("watcher-ready")
  let baseline = FSEventsGetCurrentEventId()
  let deadline = ContinuousClock.now + .seconds(10)
  repeat {
    try Data("ready".utf8).write(to: probe)
    try await Task.sleep(for: .milliseconds(100))
    if let latest = await lastEventID(),
      latest != FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latest > baseline
    {
      return
    }
  } while ContinuousClock.now < deadline
  XCTFail("The FSEvents stream did not receive the readiness probe")
}

final class RepositoryTestEventStream: Sendable {
  private let active = OSAllocatedUnfairLock(uncheckedState: FSEventStreamRef?.none)
  let started = XCTestExpectation(description: "repository event stream started")
  let released = XCTestExpectation(description: "repository event stream released")

  var driver: RepositoryContentChangeMonitor.FSEventStreamDriver {
    let live = RepositoryContentChangeMonitor.FSEventStreamDriver.live
    var observed = live
    observed.start = { [self] stream in
      guard live.start(stream) else { return false }
      active.withLockUnchecked { $0 = stream }
      started.fulfill()
      return true
    }
    observed.stop = { [self] stream in
      // Clear the borrowed reference before the live driver tears it down.
      active.withLockUnchecked { $0 = nil }
      live.stop(stream)
    }
    observed.release = { [self] stream in
      live.release(stream)
      released.fulfill()
    }
    return observed
  }

  func waitForDelivery(in root: URL) async throws {
    let directory = root.appendingPathComponent(".build", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try await waitForFileEventDelivery(in: directory) {
      flushPendingEvents()
    }
  }

  // Only call from the test task. A synchronous flush waits for the real
  // callback queue, so neither that queue nor the driver lock may be held.
  func flushPendingEvents() -> FSEventStreamEventId? {
    let borrowed = active.withLockUnchecked { stream in
      if let stream { FSEventStreamRetain(stream) }
      return stream
    }
    guard let borrowed else { return nil }
    defer { FSEventStreamRelease(borrowed) }
    FSEventStreamFlushSync(borrowed)
    return FSEventStreamGetLatestEventId(borrowed)
  }
}

final class RepositoryEventDrivenRefreshTests: XCTestCase {
  func testEventClassificationAvoidsFullScanForParentMetadataChanges() {
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemIsDir, .itemModified],
        relativePath: "content/posts",
        allowedPrefixes: ["content", "private"]
      ),
      .ignore
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemIsDir, .itemCreated],
        relativePath: "content/new-folder",
        allowedPrefixes: ["content", "private"]
      ),
      .fullScan
    )
  }

  func testEventClassificationScansAssetsAndUsesPathImportForMarkdown() {
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified],
        relativePath: "content/posts/post.md",
        allowedPrefixes: ["content", "private"]
      ),
      .paths(["content/posts/post.md"])
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified],
        relativePath: "static/images/post.png",
        allowedPrefixes: ["content", "private"]
      ),
      .ignore  // outside an explicitly scoped content watch
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified], relativePath: "static/images/post.png", allowedPrefixes: []
      ), .fullScan
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemRemoved], relativePath: "content/posts/post.md", allowedPrefixes: []
      ), .fullScan
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified], relativePath: ".git/HEAD", allowedPrefixes: []
      ), .fullScan
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified], relativePath: ".git/objects/pack/a", allowedPrefixes: []
      ), .ignore
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified], relativePath: ".build/debug/app", allowedPrefixes: []
      ), .ignore
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.itemModified],
        relativePath: "themes/example/public/source.css",
        allowedPrefixes: []
      ), .fullScan
    )
    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.userDropped],
        relativePath: nil,
        allowedPrefixes: ["content"]
      ),
      .fullScan
    )
  }

  func testEventClassificationIgnoresGitLockLifecycleAndDirectoryMetadata() {
    let lockEvents: [RepositoryContentChangeEventFlags] = [
      .itemCreated,
      .itemModified,
      .itemRemoved,
      .itemRenamed,
      .itemInodeMetaMod,
    ]
    for relativePath in [".git/index.lock", ".git/HEAD.lock", ".git/refs/heads/main.lock"] {
      for flags in lockEvents {
        XCTAssertEqual(
          RepositoryContentChangeEventDecision.classify(
            flags: flags,
            relativePath: relativePath,
            allowedPrefixes: []
          ),
          .ignore,
          "Expected \(relativePath) event \(flags) to be ignored"
        )
      }
    }

    for relativePath in [".git", ".git/refs"] {
      XCTAssertEqual(
        RepositoryContentChangeEventDecision.classify(
          flags: [.itemIsDir, .itemModified],
          relativePath: relativePath,
          allowedPrefixes: []
        ),
        .ignore
      )
      XCTAssertEqual(
        RepositoryContentChangeEventDecision.classify(
          flags: [.itemIsDir, .itemInodeMetaMod],
          relativePath: relativePath,
          allowedPrefixes: []
        ),
        .ignore
      )
    }
  }

  func testEventClassificationKeepsRealGitStateChangesAsFullScan() {
    for relativePath in [
      ".git/index",
      ".git/HEAD",
      ".git/refs/heads/main",
      ".git/packed-refs",
      ".git/config",
      "content/article.lock",
    ] {
      XCTAssertEqual(
        RepositoryContentChangeEventDecision.classify(
          flags: [.itemModified],
          relativePath: relativePath,
          allowedPrefixes: []
        ),
        .fullScan,
        "Expected real Git state \(relativePath) to trigger a full scan"
      )
    }

    let topologyEvents: [RepositoryContentChangeEventFlags] = [
      .itemCreated, .itemRemoved, .itemRenamed,
    ]
    for flags in topologyEvents {
      XCTAssertEqual(
        RepositoryContentChangeEventDecision.classify(
          flags: flags.union(.itemIsDir),
          relativePath: ".git/refs/heads",
          allowedPrefixes: []
        ),
        .fullScan
      )
    }

    XCTAssertEqual(
      RepositoryContentChangeEventDecision.classify(
        flags: [.userDropped, .itemRemoved],
        relativePath: ".git/index.lock",
        allowedPrefixes: []
      ),
      .fullScan
    )
  }

  func testMonitorCoalescesMarkdownAndAssetNoiseIntoOneSafeNotification() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("repository-event-monitor-\(UUID().uuidString)", isDirectory: true)
    let contentURL = rootURL.appendingPathComponent("content", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let state = LockedRepositoryEventState()
    let changeExpectation = expectation(description: "one debounced markdown change")
    let stream = RepositoryTestEventStream()
    let monitor = RepositoryContentChangeMonitor(
      streamDriver: stream.driver
    ) { paths in
      if state.record(paths) {
        changeExpectation.fulfill()
      }
    }
    monitor.reconfigure(
      repositoryRootPath: rootURL.path,
      watchedPath: rootURL.path,
      allowedRelativePrefixes: ["content"]
    )
    await fulfillment(of: [stream.started], timeout: 5)
    try await stream.waitForDelivery(in: rootURL)
    try Data("# first".utf8).write(to: contentURL.appendingPathComponent("first.md"))
    try Data("# second".utf8).write(to: contentURL.appendingPathComponent("second.md"))
    try Data("asset".utf8).write(to: contentURL.appendingPathComponent("image.png"))

    // The readiness probe precedes the edits. Deliver the entire burst in
    // one flush before measuring the monitor's own debounce and notification.
    XCTAssertNotNil(
      stream.flushPendingEvents(), "The monitor stopped before the edits were delivered")
    await fulfillment(of: [changeExpectation], timeout: 3)
    try await Task.sleep(for: .milliseconds(600))
    monitor.stop()

    // A just-created temporary content directory can produce one separate
    // topology fallback before the path-level batch. The production action is
    // still safe: either one path import, or one full discovery followed by the
    // coalesced Markdown paths; the PNG must never create a third callback.
    XCTAssertGreaterThanOrEqual(state.callbackCount, 1)
    XCTAssertLessThanOrEqual(state.callbackCount, 2)
    if !state.paths.isEmpty {
      XCTAssertEqual(state.paths, ["content/first.md", "content/second.md"])
    } else {
      XCTAssertTrue(state.receivedFullScan)
    }
  }

  func testMonitorStopSuppressesPendingDebouncedCallback() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("repository-event-stop-\(UUID().uuidString)", isDirectory: true)
    let contentURL = rootURL.appendingPathComponent("content", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let state = LockedRepositoryEventState()
    let stream = RepositoryTestEventStream()
    let monitor = RepositoryContentChangeMonitor(
      debounceInterval: 0.4, streamDriver: stream.driver
    ) { paths in
      state.record(paths)
    }
    monitor.reconfigure(repositoryRootPath: rootURL.path, watchedPath: contentURL.path)
    await fulfillment(of: [stream.started], timeout: 5)
    try Data("# post".utf8).write(to: contentURL.appendingPathComponent("post.md"))
    monitor.stop()
    try await Task.sleep(for: .milliseconds(800))

    XCTAssertEqual(state.callbackCount, 0)
  }

  func testMonitorDeallocatesWithoutExplicitStopAndStopsStream() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("repository-event-deinit-\(UUID().uuidString)", isDirectory: true)
    let contentURL = rootURL.appendingPathComponent("content", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let state = LockedRepositoryEventState()
    let stream = RepositoryTestEventStream()
    weak var weakMonitor: RepositoryContentChangeMonitor?
    do {
      let monitor = RepositoryContentChangeMonitor(
        debounceInterval: 0.4,
        streamDriver: stream.driver
      ) { paths in
        state.record(paths)
      }
      weakMonitor = monitor
      monitor.reconfigure(repositoryRootPath: rootURL.path, watchedPath: contentURL.path)
      await fulfillment(of: [stream.started], timeout: 5)
      XCTAssertNotNil(weakMonitor)
    }

    await fulfillment(of: [stream.released], timeout: 5)
    XCTAssertNil(weakMonitor)

    try Data("# after-deinit".utf8).write(to: contentURL.appendingPathComponent("after.md"))
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertEqual(state.callbackCount, 0)
  }
}

private final class LockedRepositoryEventState: Sendable {
  private struct State: Sendable {
    var callbackCount = 0
    var paths: [String] = []
    var receivedFullScan = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var callbackCount: Int { state.withLock { $0.callbackCount } }
  var paths: [String] { state.withLock { $0.paths } }
  var receivedFullScan: Bool { state.withLock { $0.receivedFullScan } }

  @discardableResult
  func record(_ changedPaths: [String]?) -> Bool {
    state.withLock { current in
      current.callbackCount += 1
      if let changedPaths {
        current.paths = changedPaths.sorted()
      } else {
        current.paths = []
        current.receivedFullScan = true
      }
      return current.callbackCount == 1
    }
  }
}

#if DEBUG
  @MainActor
  final class RepositoryWritingPreparationCoordinationTests: XCTestCase {
    func testProfileCommitLetsWritingPreparationFinishBeforeAutomaticDiscovery() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: fixture.store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }

      let automaticImport = AutomaticImportGate()
      fixture.store.repositoryStore.remoteFileSnapshotTestHook = {
        await automaticImport.waitForCancellationOnFirstCall()
      }

      XCTAssertTrue(fixture.store.commitActiveProfileSynchronously(fixture.profile))
      await fulfillment(of: [automaticImport.entered], timeout: 5)

      let result = await fixture.store.prepareRepositoryForWriting(expectedProfile: fixture.profile)
      await automaticImport.release()

      XCTAssertEqual(result.outcome, .succeeded)
      XCTAssertEqual(result.summary.insertedCount, 1)
      XCTAssertTrue(fixture.store.drafts.contains { $0.repositoryPath == fixture.articlePath })
    }

    func testFinalLeaseResumesFullDiscoveryForDeferredPathsAndFullEvent() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      store.updateActiveProfile(fixture.profile)
      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }

      let first = coordinator.pauseAutomaticDiscoveryForWriting()
      let second = coordinator.pauseAutomaticDiscoveryForWriting()
      coordinator.handleFileChange(paths: [fixture.articlePath])
      coordinator.handleFileChange(paths: nil)
      let secondArticlePath = "content/posts/after.md"
      let root = try XCTUnwrap(fixture.profile.localRepositoryRootURL)
      try writeArticle("after", to: root.appendingPathComponent(secondArticlePath))
      coordinator.handleFileChange(paths: [secondArticlePath])

      coordinator.resumeAutomaticDiscoveryAfterWriting(first)
      await coordinator.waitForAutomaticDiscoveryTasks()
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      coordinator.resumeAutomaticDiscoveryAfterWriting(second)
      await coordinator.waitForAutomaticDiscoveryTasks()
      XCTAssertTrue(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      XCTAssertTrue(store.drafts.contains { $0.repositoryPath == secondArticlePath })
    }

    func testCancelledWritingPreparationResumesDiscoveryForTheNewSite() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      let newSiteID = store.createProfile(named: "Second site").id
      let secondRoot = fixture.directory.appendingPathComponent("second", isDirectory: true)
      let secondPath = "content/posts/second.md"
      let secondArticle = secondRoot.appendingPathComponent(secondPath)
      try FileManager.default.createDirectory(
        at: secondArticle.deletingLastPathComponent(), withIntermediateDirectories: true)
      try writeArticle("second", to: secondArticle)
      store.updateActiveProfile {
        $0.rememberLocalRepositoryRoot(secondRoot)
        $0.contentRoot = "content"
        $0.markdownPathPattern = "content/posts/{slug}.md"
      }
      store.selectProfile(fixture.profile.id)
      store.updateActiveProfile(fixture.profile)

      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }

      let preparationGate = WritingPreparationGate(
        description: "The foreground scan captured the initial site")
      var scanCount = 0
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        scanCount += 1
        if scanCount == 1 { await preparationGate.waitForRelease() }
      }
      let discovered = expectation(description: "Automatic discovery imported the new site")
      let subscription = store.publishingStore.documents.$drafts.sink { drafts in
        if drafts.contains(where: {
          $0.siteProfileID == newSiteID && $0.repositoryPath == secondPath
        }) {
          discovered.fulfill()
        }
      }
      defer { subscription.cancel() }

      let preparation = Task {
        await store.prepareRepositoryForWriting(expectedProfile: fixture.profile)
      }
      await fulfillment(of: [preparationGate.entered], timeout: 5)
      store.selectProfile(newSiteID)
      coordinator.handleFileChange(paths: [secondPath])
      preparation.cancel()
      preparationGate.release()
      let result = await preparation.value
      await fulfillment(of: [discovered], timeout: 5)

      XCTAssertEqual(result.outcome, .cancelled)
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      XCTAssertTrue(
        store.drafts.contains { $0.siteProfileID == newSiteID && $0.repositoryPath == secondPath })
    }

    func testSiteSwitchDrainsCancelledDiscoveryBeforeDiscoveringNewSite() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      let newSiteID = store.createProfile(named: "Second site").id
      let secondRoot = fixture.directory.appendingPathComponent("second", isDirectory: true)
      let secondPath = "content/posts/second.md"
      let secondArticle = secondRoot.appendingPathComponent(secondPath)
      try FileManager.default.createDirectory(
        at: secondArticle.deletingLastPathComponent(), withIntermediateDirectories: true)
      try writeArticle("second", to: secondArticle)
      store.updateActiveProfile {
        $0.rememberLocalRepositoryRoot(secondRoot)
        $0.contentRoot = "content"
        $0.markdownPathPattern = "content/posts/{slug}.md"
      }
      store.selectProfile(fixture.profile.id)
      store.updateActiveProfile(fixture.profile)

      let firstDiscovery = AutomaticImportGate(releaseOnCancellation: false)
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await firstDiscovery.waitForCancellationOnFirstCall()
      }
      let earlyScan = expectation(description: "No new-site scan while old discovery is draining")
      earlyScan.isInverted = true
      var firstDiscoveryReleased = false
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        if store.activeProfileID == newSiteID, !firstDiscoveryReleased {
          earlyScan.fulfill()
        }
      }

      let discovered = expectation(description: "Automatic discovery imports the selected site")
      discovered.assertForOverFulfill = false
      let subscription = store.publishingStore.documents.$drafts.sink { drafts in
        if drafts.contains(where: {
          $0.siteProfileID == newSiteID && $0.repositoryPath == secondPath
        }) {
          discovered.fulfill()
        }
      }
      defer { subscription.cancel() }
      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }
      coordinator.requestImport()

      await fulfillment(of: [firstDiscovery.entered], timeout: 5)
      store.selectProfile(newSiteID)
      await fulfillment(of: [firstDiscovery.cancelled], timeout: 5)
      await fulfillment(of: [earlyScan], timeout: 1)
      firstDiscoveryReleased = true
      await firstDiscovery.release()
      await fulfillment(of: [discovered], timeout: 5)

      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
      XCTAssertTrue(
        store.drafts.contains { $0.siteProfileID == newSiteID && $0.repositoryPath == secondPath })
    }

    func testRememberRepositoryRootImportsWithActiveMonitorAndAutomaticImportDisabled() async throws
    {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      let root = try XCTUnwrap(fixture.profile.localRepositoryRootURL)
      store.updateActiveProfile {
        $0.contentRoot = fixture.profile.contentRoot
        $0.markdownPathPattern = fixture.profile.markdownPathPattern
        $0.resolvedAutomaticallyImportsNewRepositoryArticles = false
      }

      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }

      let manual = WritingPreparationGate(description: "Manual root selection started scanning")
      let earlyScan = expectation(description: "Monitor does not displace the manual scan")
      earlyScan.isInverted = true
      var scanCount = 0
      var manualScanReleased = false
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        scanCount += 1
        if scanCount == 1 {
          await manual.waitForRelease()
        } else if !manualScanReleased {
          earlyScan.fulfill()
        }
      }
      let request = Task {
        await store.rememberRepositoryRootAsync(root)
      }

      await fulfillment(of: [manual.entered], timeout: 5)
      await fulfillment(of: [earlyScan], timeout: 1)
      manualScanReleased = true
      manual.release()
      await request.value
      await coordinator.waitForAutomaticDiscoveryTasks()

      XCTAssertEqual(store.activeProfile.localRepositoryRootURL, root)
      XCTAssertTrue(
        store.drafts.contains {
          $0.siteProfileID == fixture.profile.id && $0.repositoryPath == fixture.articlePath
        })
    }

    func testRememberRepositoryRootDoesNotRetargetWhenSiteChangesWhileDiscoveryDrains() async throws
    {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      let otherSite = store.createProfile(named: "Other site")
      store.selectProfile(fixture.profile.id)
      store.updateActiveProfile(fixture.profile)
      let newRoot = fixture.directory.appendingPathComponent("new", isDirectory: true)
      let newPath = "content/posts/new.md"
      let article = newRoot.appendingPathComponent(newPath)
      try FileManager.default.createDirectory(
        at: article.deletingLastPathComponent(), withIntermediateDirectories: true)
      try writeArticle("new", to: article)

      let automatic = AutomaticImportGate(releaseOnCancellation: false)
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await automatic.waitForCancellationOnFirstCall()
      }
      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }
      coordinator.requestImport()
      await fulfillment(of: [automatic.entered], timeout: 5)

      await store.waitForPendingSave()
      let saved = expectation(description: "The manual scan returned and saved the new root")
      let subscription = store.persistenceStore.$successfulSaveSequence
        .dropFirst()
        .first()
        .sink { _ in saved.fulfill() }
      defer { subscription.cancel() }
      var requestReturned = false
      let request = Task {
        await store.rememberRepositoryRootAsync(newRoot)
        requestReturned = true
      }
      await fulfillment(of: [automatic.cancelled, saved], timeout: 5)
      XCTAssertEqual(store.activeProfile.localRepositoryRootURL, newRoot)
      XCTAssertNotNil(store.repositoryReport(for: store.activeProfile))
      XCTAssertFalse(requestReturned)
      store.selectProfile(otherSite.id)
      await automatic.release()
      await request.value
      await coordinator.waitForAutomaticDiscoveryTasks()

      XCTAssertEqual(store.activeProfile.id, otherSite.id)
      XCTAssertNil(store.activeProfile.localRepositoryRootURL)
      XCTAssertEqual(
        store.profiles.first { $0.id == fixture.profile.id }?.localRepositoryRootURL, newRoot)
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == newPath })
    }

    func testDisplacedMonitorScanCannotContinueIntoAutomaticImport() async throws {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      let store = fixture.store
      store.updateActiveProfile(fixture.profile)
      let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
      let client = UUID()
      coordinator.start(clientID: client)
      defer { coordinator.stop(clientID: client) }

      let automatic = WritingPreparationGate(
        description: "Automatic discovery is waiting to publish its report")
      var scans = 0
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        scans += 1
        if scans == 1 { await automatic.waitForRelease() }
      }
      coordinator.requestImport()
      await fulfillment(of: [automatic.entered], timeout: 5)
      await store.refreshRepositoryReportAsync()
      automatic.release()
      await coordinator.waitForAutomaticDiscoveryTasks()

      XCTAssertNotNil(store.repositoryReport(for: fixture.profile))
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fixture.articlePath })
    }

    private func writeArticle(_ slug: String, to url: URL) throws {
      try "+++\ntitle = \"Article \(slug)\"\nslug = \"\(slug)\"\n+++\n\nBody.\n".write(
        to: url, atomically: true, encoding: .utf8
      )
    }

    private func makeFixture() throws -> (
      directory: URL, store: WorkbenchStore, profile: SiteProfile, articlePath: String
    ) {
      let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
        prefix: "RepositoryWritingPreparation")
      let root = directory.appendingPathComponent("site", isDirectory: true)
      let articlePath = "content/posts/first.md"
      let article = root.appendingPathComponent(articlePath)
      try FileManager.default.createDirectory(
        at: article.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "+++\ntitle = \"First article\"\nslug = \"first\"\n+++\n\nBody.\n".write(
        to: article, atomically: true, encoding: .utf8)
      let store = WorkbenchStore(
        persistence: WorkbenchPersistence(
          fileURL: directory.appendingPathComponent("workbench.json")),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment()
      )
      var profile = store.activeProfile
      profile.rememberLocalRepositoryRoot(root)
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
      return (directory, store, profile, articlePath)
    }
  }

  @MainActor
  private final class WritingPreparationGate {
    let entered: XCTestExpectation
    private var isReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(description: String) { entered = XCTestExpectation(description: description) }

    func waitForRelease() async {
      entered.fulfill()
      guard !isReleased else { return }
      await withCheckedContinuation { continuation = $0 }
    }

    func release() {
      isReleased = true
      continuation?.resume()
      continuation = nil
    }
  }

  private actor AutomaticImportGate {
    nonisolated let entered = XCTestExpectation(
      description: "Automatic discovery started importing")
    nonisolated let cancelled = XCTestExpectation(
      description: "Automatic discovery requested cancellation")
    private let releaseOnCancellation: Bool
    private var didEnter = false
    private var isReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(releaseOnCancellation: Bool = true) {
      self.releaseOnCancellation = releaseOnCancellation
    }

    func waitForCancellationOnFirstCall() async {
      guard !didEnter else { return }
      didEnter = true
      entered.fulfill()
      await withTaskCancellationHandler {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation = $0 }
      } onCancel: {
        self.cancelled.fulfill()
        if self.releaseOnCancellation {
          Task { await self.release() }
        }
      }
    }

    func release() {
      isReleased = true
      continuation?.resume()
      continuation = nil
    }
  }
#endif

final class RepositoryContentChangeBatchTests: XCTestCase {
  func testLimitCountsUniquePathsAcrossBatchesAndDrainsInOrder() {
    var batch = RepositoryContentChangeBatch()
    let paths = (0..<RepositoryContentChangeBatch.pathLimit).map { "posts/\($0).md" }
    batch.merge(Array(paths.reversed()))
    batch.merge(paths)
    XCTAssertEqual(batch.paths.count, paths.count)
    XCTAssertFalse(batch.requiresFullScan)
    XCTAssertEqual(batch.drain(), paths.sorted())
    XCTAssertTrue(batch.isEmpty)

    batch.merge(paths)
    batch.merge(["posts/new.md"])
    XCTAssertTrue(batch.requiresFullScan)
    XCTAssertTrue(batch.paths.isEmpty)
    batch.merge(paths)
    XCTAssertTrue(batch.paths.isEmpty)
    XCTAssertNil(batch.drain())
    XCTAssertTrue(batch.isEmpty)
    batch.merge(["next.md"])
    XCTAssertEqual(batch.drain(), ["next.md"])
  }

  func testLargeCallbackStopsClassifyingAsSoonAsFullDiscoveryIsRequired() {
    var batch = RepositoryContentChangeBatch()
    var classified = 0
    let changed = batch.collect(count: 100_000) { index in
      classified += 1
      return .paths(["posts/\(index).md"])
    }
    XCTAssertTrue(changed)
    XCTAssertEqual(classified, RepositoryContentChangeBatch.pathLimit + 1)
    XCTAssertTrue(batch.paths.isEmpty)
    XCTAssertTrue(batch.requiresFullScan)
    XCTAssertFalse(batch.collect(count: 50) { _ in .ignore })
    XCTAssertTrue(
      batch.collect(count: 100_000) { index in
        XCTAssertLessThanOrEqual(index, 1)
        return index == 0 ? .ignore : .paths(["last.md"])
      })
    XCTAssertNil(batch.drain())
  }

  func testDroppedEventsSupersedePathsEvenOutsideWatchedPrefixes() {
    for flags: RepositoryContentChangeEventFlags in [
      .mustScanSubDirs, .userDropped, .kernelDropped, .eventIdsWrapped, .rootChanged,
    ] {
      var batch = RepositoryContentChangeBatch()
      batch.merge(["draft.md"])
      let changed = batch.collect(count: 10_000) { index in
        XCTAssertEqual(index, 0)
        return .classify(flags: flags, relativePath: nil, allowedPrefixes: ["content"])
      }
      XCTAssertTrue(changed)
      XCTAssertTrue(batch.paths.isEmpty)
      XCTAssertNil(batch.drain())
      XCTAssertTrue(batch.isEmpty)
    }
  }

  func testAttachStreamIfCurrentHandlesStaleGenerationStartFailureAndNormalStop() throws {
    let dummyStream = try XCTUnwrap(FSEventStreamRef(bitPattern: 0x1000))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "repo-monitor-lifecycle-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func makeContext() -> UnsafeMutablePointer<FSEventStreamContext> {
      let ptr = UnsafeMutablePointer<FSEventStreamContext>.allocate(capacity: 1)
      ptr.initialize(
        to: FSEventStreamContext(
          version: 0,
          info: nil,
          retain: nil,
          release: nil,
          copyDescription: nil
        )
      )
      return ptr
    }

    // 1. Stale generation must release unscheduled stream directly without calling invalidate.
    let staleLog = OSAllocatedUnfairLock(initialState: [String]())
    let staleMonitor = RepositoryContentChangeMonitor(
      debounceInterval: 0,
      streamDriver: .init(
        setDispatchQueue: { _, _ in staleLog.withLock { $0.append("setDispatchQueue") } },
        start: { _ in
          staleLog.withLock { $0.append("start") }
          return true
        },
        stop: { _ in staleLog.withLock { $0.append("stop") } },
        invalidate: { _ in staleLog.withLock { $0.append("invalidate") } },
        release: { _ in staleLog.withLock { $0.append("release") } }
      ),
      onChange: { _ in }
    )
    staleMonitor.attachStreamIfCurrent(dummyStream, context: makeContext(), generation: 99)
    XCTAssertEqual(staleLog.withLock { $0 }, ["release"])

    // 2. Start failure must invalidate and release immediately without retaining stream for stop.
    let failedLog = OSAllocatedUnfairLock(initialState: [String]())
    let failedReleased = expectation(description: "failed stream released immediately")
    let failedMonitor = RepositoryContentChangeMonitor(
      debounceInterval: 0,
      streamDriver: .init(
        setDispatchQueue: { stream, queue in
          failedLog.withLock { $0.append("setDispatchQueue") }
          FSEventStreamSetDispatchQueue(stream, queue)
        },
        start: { _ in
          failedLog.withLock { $0.append("start") }
          return false
        },
        stop: { stream in
          failedLog.withLock { $0.append("stop") }
          FSEventStreamStop(stream)
        },
        invalidate: { stream in
          failedLog.withLock { $0.append("invalidate") }
          FSEventStreamInvalidate(stream)
        },
        release: { stream in
          failedLog.withLock { $0.append("release") }
          FSEventStreamRelease(stream)
          failedReleased.fulfill()
        }
      ),
      onChange: { _ in }
    )
    failedMonitor.reconfigure(repositoryRootPath: root.path, watchedPath: root.path)
    wait(for: [failedReleased], timeout: 2)
    failedMonitor.stop()
    XCTAssertEqual(
      failedLog.withLock { $0 },
      ["setDispatchQueue", "start", "invalidate", "release"]
    )

    // 3. Normal start retains stream and stop() runs stop -> invalidate -> release.
    let startedLog = OSAllocatedUnfairLock(initialState: [String]())
    let started = expectation(description: "active stream started")
    let released = expectation(description: "active stream released on stop")
    let activeMonitor = RepositoryContentChangeMonitor(
      debounceInterval: 0,
      streamDriver: .init(
        setDispatchQueue: { stream, queue in
          startedLog.withLock { $0.append("setDispatchQueue") }
          FSEventStreamSetDispatchQueue(stream, queue)
        },
        start: { stream in
          startedLog.withLock { $0.append("start") }
          let ok = FSEventStreamStart(stream)
          started.fulfill()
          return ok
        },
        stop: { stream in
          startedLog.withLock { $0.append("stop") }
          FSEventStreamStop(stream)
        },
        invalidate: { stream in
          startedLog.withLock { $0.append("invalidate") }
          FSEventStreamInvalidate(stream)
        },
        release: { stream in
          startedLog.withLock { $0.append("release") }
          FSEventStreamRelease(stream)
          released.fulfill()
        }
      ),
      onChange: { _ in }
    )
    activeMonitor.reconfigure(repositoryRootPath: root.path, watchedPath: root.path)
    wait(for: [started], timeout: 2)
    activeMonitor.stop()
    wait(for: [released], timeout: 2)
    XCTAssertEqual(
      startedLog.withLock { $0 },
      ["setDispatchQueue", "start", "stop", "invalidate", "release"]
    )
  }
}
