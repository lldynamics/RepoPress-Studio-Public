import Foundation
import Network
import PublishingBackupCore
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import SwiftUI
import XCTest
import os

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchLaunchCoordinatorTests: XCTestCase {
  func testFirstLaunchInspectsDefaultOnceAndOnlyCountsSiblingMarkers() throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("RepoPress Data", isDirectory: true)
    let sibling = parent.appendingPathComponent("Other", isDirectory: true)
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    try Data("invalid".utf8).write(to: WorkbenchDataRootLayout(rootURL: sibling).manifestURL)
    var inspected: [String] = []
    func inspect(_ url: URL) -> WorkbenchDataRootProbeResult {
      inspected.append(url.path)
      return WorkbenchDataRootInspector().probe(at: url)
    }

    let fresh = WorkbenchLaunchCoordinator.probeFirstLaunchRoots(root, in: parent, inspect: inspect)
    XCTAssertEqual(fresh.probe, .new)
    XCTAssertFalse(fresh.multipleRoots)
    XCTAssertEqual(inspected, [root.path, parent.path])
    guard
      case .notFound(.incompatible(.malformedManifest)) =
        WorkbenchLaunchCoordinator.resolveDataRootSelection(parent)
    else { return XCTFail("Explicit selection must still validate the only child") }

    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: root, appVersion: "test")
    inspected.removeAll()
    let ambiguous = WorkbenchLaunchCoordinator.probeFirstLaunchRoots(
      root, in: parent, inspect: inspect)
    XCTAssertTrue(ambiguous.multipleRoots)
    XCTAssertEqual(inspected, [root.path, parent.path])

    try FileManager.default.removeItem(at: sibling)
    inspected.removeAll()
    let sole = WorkbenchLaunchCoordinator.probeFirstLaunchRoots(root, in: parent, inspect: inspect)
    guard case .existing = sole.probe else { return XCTFail("Expected the default workspace") }
    XCTAssertFalse(sole.multipleRoots)
    XCTAssertEqual(inspected, [root.path, parent.path])
  }

  func testContainingDirectoryStopsProbingAfterSecondRoot() {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let children = (0..<1_000).map { parent.appendingPathComponent("child-\($0)") }
    var probed: [URL] = []
    let selection = WorkbenchLaunchCoordinator.resolveChildRoots(
      children, parentProbe: .incompatible(.missingManifestForNonEmptyRoot)
    ) { child in
      probed.append(child)
      return child == children[1] || child == children[3]
    }
    guard case .multipleRoots = selection else { return XCTFail("Expected ambiguous roots") }
    XCTAssertEqual(probed, Array(children.prefix(4)))
  }

  func testHistoryRechecksChosenSnapshotBeforePreviewAndNeverArmsRestore() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery,
      legacyDataAvailability: { false })
    await coordinator.createNewDataRoot(in: parent)
    let store = try XCTUnwrap(coordinator.store)
    let data = store.dataManagement
    let scheduler = WorkspaceBackupScheduler(
      store: store, defaults: harness.defaults,
      defaultDestinationFolderURL: parent.appendingPathComponent("snapshots", isDirectory: true))
    scheduler.setSelectedCategories([.workbench])
    store.createDraft()
    await scheduler.runBackupNow()
    let first = try XCTUnwrap(scheduler.recentBackups.first)
    store.createDraft()
    let draftIDs = store.drafts.map(\.id)
    await scheduler.runBackupNow()
    await scheduler.refreshRecentBackups()
    let rows = scheduler.recentBackups
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(AutomaticBackupHistoryView.filtered(rows, containing: .workbench), rows)
    XCTAssertEqual(AutomaticBackupHistoryView.filtered(rows, containing: nil), rows)
    XCTAssertTrue(AutomaticBackupHistoryView.filtered(rows, containing: .rssReader).isEmpty)
    let older = try XCTUnwrap(rows.first { $0.manifestDigest == first.manifestDigest })
    let newer = try XCTUnwrap(rows.first { $0.manifestDigest != first.manifestDigest })
    XCTAssertEqual(
      older.backupURL.standardizedFileURL.path, first.backupURL.standardizedFileURL.path)
    let reviewed = try await StorageRestorePreview.inspect(
      older.backupURL, target: data.workspaceRestoreDirectory, data: data,
      history: (scheduler, older))
    guard case .workspace(let preview) = reviewed.content else { return XCTFail("Wrong preview") }
    XCTAssertEqual(preview.availableCategories, [.workbench])
    XCTAssertEqual(preview.backupPreview.draftCount, first.draftCount)
    XCTAssertEqual(newer.draftCount, first.draftCount + 1)
    // Replace the old path with another valid backup between listing and opening.
    try FileManager.default.moveItem(
      at: older.backupURL, to: parent.appendingPathComponent("kept.psworkspacebackup"))
    try FileManager.default.copyItem(at: newer.backupURL, to: older.backupURL)
    do {
      _ = try await StorageRestorePreview.inspect(
        older.backupURL, target: data.workspaceRestoreDirectory, data: data,
        history: (scheduler, older))
      XCTFail("A different valid backup must require a new selection")
    } catch WorkspaceBackupError.stagingFailed {
      // The history entry's identity no longer matches the inspected manifest.
    }
    XCTAssertEqual(store.drafts.map(\.id), draftIDs)
    XCTAssertFalse(FileManager.default.fileExists(atPath: data.workspacePendingRestoreURL.path))
    XCTAssertFalse(coordinator.restoreExitRequest.isPending)
    await scheduler.stopAndWaitForBackgroundWork()
  }

  func testSetupUsesInjectedLegacyProbeWithoutReadingProductionData() throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    var calls = 0
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery,
      legacyDataAvailability: {
        calls += 1
        return true
      })
    coordinator.showDataRootSetup(message: nil)
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(coordinator.canMigrateLegacyData)
    coordinator.legacyDataAvailability = { false }
    coordinator.showDataRootSetup(message: nil)
    XCTAssertFalse(coordinator.canMigrateLegacyData)
  }

  func testIncompatibleRememberedRootDoesNotCreateExternalAccessLock() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "headless-incompatible-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("keep this directory unchanged".utf8).write(
      to: root.appendingPathComponent("user-file.txt"))
    let harness = try makeHarness(rootURL: root)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(root)
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    let before = try FileManager.default.contentsOfDirectory(atPath: root.path)
    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), before)
    XCTAssertNil(coordinator.store)
  }

  func testBrowserWorkbenchRestoresRememberedListenerWhenWorkspaceBecomesReady() async throws {
    let suite = "BrowserLaunchTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: root, appVersion: "test")
    let harness = try makeHarness(rootURL: root)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(root, dataID: manifest.dataID)
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    await coordinator.start()
    let store = try XCTUnwrap(coordinator.store)
    let origins: [(String, String?)] = [
      ("https://ipad.example:18462", "saved-identity"), ("http://ipad.local:18463", nil),
    ]
    for (origin, identity) in origins {
      let scope = BrowserWorkbenchTrustedLAN.Scope(
        workspace: store.browserWorkspacePath,
        site: store.activeProfileID, origin: origin, identity: identity)
      var grants = BrowserWorkbenchTrustedLAN(scope: scope)
      if identity == nil {
        try grants.register(
          "http:" + BrowserWorkbenchAccess.randomSecret(), replacing: nil, defaults: defaults)
      } else {
        _ = try grants.enroll(browserKey: UUID().uuidString, replacing: nil, defaults: defaults)
      }
      let browser = BrowserWorkbenchController(defaults: defaults) { origin, identity, port in
        XCTAssertEqual(origin.absoluteString, scope.origin)
        XCTAssertEqual(identity, scope.identity)
        XCTAssertEqual(port, 0)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        return parameters
      }
      await browser.restoreIfRemembered(coordinator)
      XCTAssertTrue(browser.running)
      XCTAssertNil(browser.pairingURL)
      await browser.pairUsingActiveConnection(coordinator)
      let link = try XCTUnwrap(browser.pairingURL)
      XCTAssertEqual(
        try BrowserWorkbenchController.remoteOrigin(origin, directHTTP: identity == nil),
        browser.activeRemoteOrigin)
      XCTAssertTrue(link.absoluteString.hasPrefix(origin + "/#code="))
      browser.stopAndForget()
      await browser.restoreIfRemembered(coordinator)
      XCTAssertFalse(browser.running)
      XCTAssertFalse(browser.hasRememberedDevices)
    }
  }

  func testReadyApplicationHoldsSharedLeaseAgainstExternalWrites() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "headless-launch-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: root, appVersion: "test")
    let harness = try makeHarness(rootURL: root)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(root, dataID: manifest.dataID)
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertThrowsError(try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite))
    XCTAssertNoThrow(try WorkbenchDataAccessLease(rootURL: root, access: .application))
    withExtendedLifetime(coordinator) {}
  }

  func testExternalWriteLeaseBlocksApplicationBeforeStoresAreCreated() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "headless-exclusive-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: root, appVersion: "test")
    let harness = try makeHarness(rootURL: root)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(root, dataID: manifest.dataID)
    let lease = try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite)
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)
    withExtendedLifetime(lease) {}
  }

  func testMissingPathStopsBeforeRuntimeCreation() async throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)
  }

  func testFreshInstallOffersRecoveryBeforeCreatingDefaultRoot() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-first-run-default-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery,
      firstLaunchDataRootParentURL: parentURL,
      legacyDataAvailability: { false }
    )

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(try harness.pathStore.storedRecord())
    XCTAssertFalse(FileManager.default.fileExists(atPath: parentURL.path))
    XCTAssertTrue(coordinator.offersWritingStart)
    let fixture = EditorAccessibilityFixture(
      WorkbenchDataRootSetupView(coordinator: coordinator), width: 780, height: 740)
    defer { fixture.tearDown() }
    try await fixture.wait {
      fixture.element(identifier: "first-run-write-local-draft") != nil
        && fixture.element(identifier: "first-run-open-publishing-rehearsal") != nil
    }
    XCTAssertNil(try harness.pathStore.storedRecord())
    XCTAssertFalse(FileManager.default.fileExists(atPath: parentURL.path))

    coordinator.pendingWritingStart = .localDraft
    coordinator.showDataRootSetup(message: "Recovery", severity: .error)
    XCTAssertNil(coordinator.pendingWritingStart)
    XCTAssertFalse(coordinator.offersWritingStart)
    try await fixture.wait { fixture.element(identifier: "first-run-write-local-draft") == nil }
  }

  func testBackupPreviewSelectiveRecoveryAndSetupRestartUsingIsolatedWorkspaces() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    func launch() -> WorkbenchLaunchCoordinator {
      WorkbenchLaunchCoordinator(
        pathStore: harness.pathStore,
        sessionRecovery: harness.sessionRecovery, legacyDataAvailability: { false })
    }
    var origin: WorkbenchLaunchCoordinator? = launch()
    await origin?.createNewDataRoot(in: parent)
    let root = try XCTUnwrap(origin?.dataRootPath)
    let layout = WorkbenchDataRootLayout(rootURL: URL(fileURLWithPath: root))
    let package = parent.appendingPathComponent("sample.psworkspacebackup")
    let originalIDs: [UUID]
    let note = KnowledgeNote(title: "Keep locally", markdown: "Retain this test note")
    let articleID = "keep-local-rss"
    do {
      let store = try XCTUnwrap(origin?.store)
      store.createDraft()
      originalIDs = store.drafts.map(\.id)
      let exported = await store.dataManagement.createWorkspaceBackup(at: package)
      let backup = try XCTUnwrap(exported)
      XCTAssertEqual(backup.knowledgeDocumentCount, 0)
      XCTAssertEqual(store.workspaceBackupScheduler.latestBackup?.url.path, package.path)
      XCTAssertEqual(store.workspaceBackupScheduler.latestBackup?.isAutomatic, false)
      store.createDraft()
      XCTAssertTrue(store.flushPendingChanges())
      _ = try KnowledgeLibraryService(rootURL: layout.knowledgeLibraryURL).createNote(note)
      let db = try RSSReaderDatabase(fileURL: layout.rssReaderDatabaseURL)
      let feed = RSSFeed(
        title: "Local test", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")))
      try db.upsertFeedAndArticles(
        feed, articles: [RSSArticle(id: articleID, feedID: feed.id, title: "Keep article")])
      let reviewed = try await StorageRestorePreview.inspect(
        package,
        target: store.dataManagement.workspaceRestoreDirectory, data: store.dataManagement)
      guard case .workspace(let workspace) = reviewed.content else {
        return XCTFail("Missing workspace preview")
      }
      let counts = try XCTUnwrap(reviewed.current)
      XCTAssertEqual(counts.drafts, originalIDs.count + 1)
      XCTAssertEqual(counts.documents, 1)
      XCTAssertEqual(counts.articles, 1)
      XCTAssertEqual(counts.feeds, 1)
      let defaults = RestoreContentCounts.initialSelection(workspace, current: counts)
      XCTAssertTrue(defaults.contains(.workbench))
      XCTAssertFalse(defaults.contains(.knowledgeLibrary))
      XCTAssertFalse(defaults.contains(.rssReader))
      let pending = WorkspaceBackupService.pendingRestoreURL(for: layout.workbenchFileURL)
      XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
      let restore = StorageRestoreExitRequest()
      try await restore.prepare {
        try await reviewed.prepare(in: store.dataManagement, categories: [.workbench])
      }
      XCTAssertTrue(restore.isPending)
      XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
      try restore.finish(
        mayExit: true, currentTarget: store.dataManagement.workspaceRestoreDirectory)
      XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
      XCTAssertEqual(store.drafts.count, originalIDs.count + 1)
    }
    origin = nil
    harness.sessionRecovery.markCleanExit()
    var restarted: WorkbenchLaunchCoordinator? = launch()
    await restarted?.start()
    XCTAssertEqual(restarted?.store?.drafts.map(\.id), originalIDs)
    XCTAssertEqual(
      try KnowledgeLibraryService(rootURL: layout.knowledgeLibraryURL).note(documentID: note.id)?
        .markdown, note.markdown)
    XCTAssertEqual(
      try RSSReaderDatabase(readOnlyFileURL: layout.rssReaderDatabaseURL).article(id: articleID)?
        .title, "Keep article")

    let freshHarness = try makeHarness(rootURL: nil)
    defer { freshHarness.cleanup() }
    let setup = WorkbenchLaunchCoordinator(
      pathStore: freshHarness.pathStore,
      sessionRecovery: freshHarness.sessionRecovery, legacyDataAvailability: { false })
    await setup.start()
    let newRoot = WorkbenchLaunchCoordinator.availableDataRootURL(
      in: parent, reuseEmptyExistingRoot: false)
    let setupPreview = try await StorageRestorePreview.inspect(package, target: newRoot)
    XCTAssertNil(try freshHarness.pathStore.storedRecord())
    XCTAssertFalse(FileManager.default.fileExists(atPath: newRoot.path))
    try await setup.prepareNewWorkspaceRestore(
      setupPreview, categories: [.workbench, .knowledgeLibrary, .rssReader])
    freshHarness.sessionRecovery.markCleanExit()
    var opened: WorkbenchLaunchCoordinator? = WorkbenchLaunchCoordinator(
      pathStore: freshHarness.pathStore,
      sessionRecovery: freshHarness.sessionRecovery, legacyDataAvailability: { false })
    await opened?.start()
    XCTAssertEqual(opened?.dataRootPath, newRoot.path)
    XCTAssertEqual(opened?.store?.drafts.map(\.id), originalIDs)
    XCTAssertEqual(
      try KnowledgeLibraryService.restoreComparisonDocumentCount(
        rootURL: WorkbenchDataRootLayout(rootURL: newRoot).knowledgeLibraryURL), 0)
    opened = nil
    let switched = await restarted?.switchToExistingDataRoot(at: newRoot)
    XCTAssertEqual(switched?.path, newRoot.path)
    restarted = nil
    harness.sessionRecovery.markCleanExit()
    let switchedLaunch = launch()
    await switchedLaunch.start()
    XCTAssertEqual(switchedLaunch.dataRootPath, newRoot.path)
    XCTAssertEqual(
      try KnowledgeLibraryService(rootURL: layout.knowledgeLibraryURL).note(documentID: note.id)?
        .markdown, note.markdown)
  }

  func testUnreadableRSSDoesNotBlockDraftPreviewAndCancelledExitCannotArmRestore() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery,
      legacyDataAvailability: { false })
    await coordinator.createNewDataRoot(in: parent)
    let store = try XCTUnwrap(coordinator.store)
    let data = store.dataManagement
    let package = parent.appendingPathComponent("valid.psworkspacebackup")
    store.createDraft()
    let backup = await data.createWorkspaceBackup(at: package)
    XCTAssertNotNil(backup)
    store.createDraft()
    let rss = try XCTUnwrap(data.rssDatabaseURL)
    try Data("unreadable SQLite".utf8).write(to: rss, options: .atomic)

    let reviewed = try await StorageRestorePreview.inspect(
      package, target: data.workspaceRestoreDirectory, data: data)
    guard case .workspace(let workspace) = reviewed.content else {
      return XCTFail("Missing workspace preview")
    }
    let counts = try XCTUnwrap(reviewed.current)
    XCTAssertTrue(counts.unreadable.contains(.rssReader))
    let selection = RestoreContentCounts.initialSelection(workspace, current: counts)
    XCTAssertTrue(selection.contains(.workbench))
    XCTAssertFalse(selection.contains(.rssReader))
    try await coordinator.restoreExitRequest.prepare {
      try await reviewed.prepare(in: data, categories: [.workbench])
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: data.workspacePendingRestoreURL.path))
    try coordinator.restoreExitRequest.finish(
      mayExit: false, currentTarget: data.workspaceRestoreDirectory)
    XCTAssertFalse(coordinator.restoreExitRequest.isPending)
    XCTAssertFalse(FileManager.default.fileExists(atPath: data.workspacePendingRestoreURL.path))
    XCTAssertEqual(store.drafts.count, counts.drafts)
  }

  func testStandaloneLibrarySetupRestoreOpensReviewedNotesAndLeavesSourceIntact() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let source = WorkbenchDataRootLayout(rootURL: parent.appendingPathComponent("Original"))
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: source.rootURL, appVersion: "test")
    let library = KnowledgeLibraryService(rootURL: source.knowledgeLibraryURL)
    let note = try library.createNote(
      KnowledgeNote(title: "Fixture", markdown: "Reviewed library body"))
    let backup = try await library.createBackup(
      at: parent.appendingPathComponent("notes.pslibrarybackup"))
    let target = WorkbenchLaunchCoordinator.availableDataRootURL(
      in: parent, reuseEmptyExistingRoot: false)
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery,
      legacyDataAvailability: { false })
    await coordinator.start()
    let selected = try await StorageRestorePreview.inspect(backup.backupURL, target: target)
    try await coordinator.prepareNewWorkspaceRestore(selected, categories: [.knowledgeLibrary])
    harness.sessionRecovery.markCleanExit()
    let opened = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery,
      legacyDataAvailability: { false })
    await opened.start()
    XCTAssertEqual(opened.dataRootPath, target.path)
    XCTAssertEqual(
      try KnowledgeLibraryService(
        rootURL: WorkbenchDataRootLayout(rootURL: target).knowledgeLibraryURL
      ).note(documentID: note.id)?.markdown, note.markdown)
    XCTAssertEqual(try library.note(documentID: note.id)?.markdown, note.markdown)
  }

  func testFreshInstallReopensExistingDefaultRoot() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-first-run-existing-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL, appVersion: "test")
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery,
      firstLaunchDataRootParentURL: parentURL,
      legacyDataAvailability: { false }
    )

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertEqual(try harness.pathStore.storedRecord()?.dataID, manifest.dataID)
  }

  func testInvalidDefaultDoesNotCreateNumberedWorkspaceOrOpenNestedRoot() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("RepoPress Data")
    let child = root.appendingPathComponent("RepoPress Data")
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: child, appVersion: "test")
    let marker = WorkbenchDataRootLayout(rootURL: root).manifestURL
    let invalid = Data("incomplete".utf8)
    try invalid.write(to: marker)
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery,
      firstLaunchDataRootParentURL: parent, legacyDataAvailability: { false })

    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(try harness.pathStore.storedRecord())
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: parent.appendingPathComponent("RepoPress Data 2").path)
    )
    await coordinator.restoreExistingDataRoot(at: root)
    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(try harness.pathStore.storedRecord())
    XCTAssertEqual(try Data(contentsOf: marker), invalid)

    let other = parent.appendingPathComponent("other")
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: other, appVersion: "test")
    await coordinator.restoreExistingDataRoot(at: parent)
    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(try harness.pathStore.storedRecord())
    await coordinator.restoreExistingDataRoot(at: other)
    XCTAssertEqual(try harness.pathStore.storedRecord()?.dataID, manifest.dataID)
  }

  func testNewWorkspaceInsideExistingWorkspaceKeepsRememberedSelection() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: root, appVersion: "test")
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let selected = try harness.pathStore.rememberRoot(root, dataID: manifest.dataID)
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    for parent in [root, WorkbenchDataRootLayout(rootURL: root).knowledgeLibraryURL] {
      await coordinator.createNewDataRoot(in: parent)
      XCTAssertEqual(coordinator.phase, .needsDataRoot)
      XCTAssertEqual(try harness.pathStore.storedRecord(), selected)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: parent.appendingPathComponent("RepoPress Data").path)
      )
    }
  }

  func testManuallySelectedInterruptedRootRecoversOnlyAfterWriterReleasesIt() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("workspace")
    let layout = WorkbenchDataRootLayout(rootURL: root)
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: root, appVersion: "test")
    let backup = parent.appendingPathComponent("copy.psworkspacebackup")
    let service = WorkspaceBackupService()
    let snapshot = try XCTUnwrap(try WorkbenchPersistence(fileURL: layout.workbenchFileURL).load())
    _ = try service.createBackup(
      at: backup, snapshot: snapshot, knowledgeRootURL: layout.knowledgeLibraryURL,
      applicationVersion: "test", selectedCategories: [.workbench])
    _ = try service.stageSelectiveRestore(
      from: backup, categories: [.workbench],
      to: WorkspaceBackupService.pendingRestoreURL(for: layout.workbenchFileURL))
    let interrupting = WorkspaceBackupService { checkpoint in
      if checkpoint == .existingDataMoved { throw WorkspaceRestoreProcessInterruption() }
    }
    XCTAssertThrowsError(
      try interrupting.applyPendingRestore(
        persistenceFileURL: layout.workbenchFileURL, knowledgeRootURL: layout.knowledgeLibraryURL,
        rssDatabaseURL: layout.rssReaderDatabaseURL,
        attachmentRootURL: layout.managedAttachmentsURL,
        currentApplicationVersion: "test")
    ) { XCTAssertTrue($0 is WorkspaceRestoreProcessInterruption) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    do {
      let writer = try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite)
      defer { withExtendedLifetime(writer) {} }
      await coordinator.restoreExistingDataRoot(at: root)
      XCTAssertNil(try harness.pathStore.storedRecord())
      XCTAssertTrue(
        try WorkspaceBackupService.hasUnfinishedRestoreTransaction(
          persistenceFileURL: layout.workbenchFileURL))
    }
    await coordinator.restoreExistingDataRoot(at: root)
    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(try harness.pathStore.storedRecord()?.dataID, manifest.dataID)
    XCTAssertFalse(
      try WorkspaceBackupService.hasUnfinishedRestoreTransaction(
        persistenceFileURL: layout.workbenchFileURL))
  }

  func testRememberedRootResolvesPathOffMainActor() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-off-main-data-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL,
      appVersion: "test"
    )
    let harness = try makeHarness(
      rootURL: rootURL
    )
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(rootURL, dataID: manifest.dataID)
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertEqual(harness.probeRecorder.mainThreadFlags, [false])
  }

  func testCreatingFreshRootFromSelectedParentEntersReadyAndReopens() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-create-data-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    let harness = try makeHarness(
      rootURL: rootURL,
    )
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .needsDataRoot)

    await coordinator.createNewDataRoot(in: parentURL)

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertNotNil(coordinator.store)
    XCTAssertNotNil(coordinator.rssStore)
    XCTAssertEqual(
      try harness.pathStore.storedRecord()?.path,
      rootURL.path
    )
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: parentURL.appendingPathComponent("RepoPress Data 2").path
      )
    )

    harness.sessionRecovery.markCleanExit()
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let restartedCoordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )
    await restartedCoordinator.start()

    XCTAssertEqual(restartedCoordinator.phase, .ready)
    XCTAssertEqual(restartedCoordinator.dataRootPath, rootURL.path)
    XCTAssertNotNil(restartedCoordinator.store)
    XCTAssertNotNil(restartedCoordinator.rssStore)
  }

  func testRecommendedRootCreatesAndPersistsASeparateRootWithoutReusingExistingData() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-recommended-data-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let existingRootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    let existingManifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: existingRootURL,
      appVersion: "test"
    )
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.createRecommendedDataRoot(in: parentURL)

    let expectedRootURL = parentURL.appendingPathComponent("RepoPress Data 2", isDirectory: true)
    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, expectedRootURL.path)
    XCTAssertEqual(try harness.pathStore.storedRecord()?.path, expectedRootURL.path)
    XCTAssertEqual(
      WorkbenchDataRootInspector().probe(at: existingRootURL),
      .existing(existingManifest)
    )
  }

  func testCreatingFreshRootReusesEmptyFolderLeftByExternalVolumeFailure() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-retry-external-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)
    try Data().write(to: rootURL.appendingPathComponent("._failed-stage"))
    let harness = try makeHarness(
      rootURL: rootURL,
    )
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()
    await coordinator.createNewDataRoot(in: parentURL)

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: parentURL.appendingPathComponent("RepoPress Data 2").path
      )
    )
  }

  func testMigrationDestinationSkipsEmptyFolderLeftByExternalVolumeFailure() throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-migration-external-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let failedRootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    try FileManager.default.createDirectory(at: failedRootURL, withIntermediateDirectories: false)
    try Data().write(to: failedRootURL.appendingPathComponent("._failed-stage"))

    let destinationURL = WorkbenchLaunchCoordinator.availableDataRootURL(
      in: parentURL,
      reuseEmptyExistingRoot: false
    )

    XCTAssertEqual(destinationURL.lastPathComponent, "RepoPress Data 2")
    XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))
  }

  func testRestoreAcceptsContainingExternalDriveFolder() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-restore-containing-folder-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL,
      appVersion: "test"
    )
    let harness = try makeHarness(
      rootURL: rootURL,
    )
    defer { harness.cleanup() }
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()
    await coordinator.restoreExistingDataRoot(at: parentURL)

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertEqual(
      try harness.pathStore.storedRecord()?.path,
      rootURL.path
    )
  }

  func testRememberedRootInjectsEveryDurableRuntimePathAndStartsNormally() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-data-root-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL,
      appVersion: "test"
    )
    let harness = try makeHarness(rootURL: rootURL)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(rootURL, dataID: manifest.dataID)
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()

    let layout = WorkbenchDataRootLayout(rootURL: rootURL)
    let store = try XCTUnwrap(coordinator.store)
    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertFalse(store.isSafeMode)
    XCTAssertEqual(coordinator.dataRootPath, rootURL.path)
    XCTAssertEqual(coordinator.rssStore?.fileURL, layout.rssReaderDatabaseURL)
    XCTAssertEqual(store.rssReaderFileURL, layout.rssReaderDatabaseURL)
    XCTAssertEqual(
      store.managedAttachmentFileStore.rootDirectoryURL,
      layout.managedAttachmentsURL
    )
    XCTAssertEqual(store.persistenceStore.persistence.fileURL, layout.workbenchFileURL)
    XCTAssertEqual(
      store.workspaceBackupDirectoryURL,
      rootURL.appendingPathComponent(
        WorkspaceBackupService.automaticBackupDirectoryName,
        isDirectory: true
      )
    )
  }

  func testFailedWorkspaceRestoreDoesNotApplyStandaloneKnowledgeRestore() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-failed-workspace-restore-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)

    let sourceKnowledgeURL = rootURL.appendingPathComponent("SourceKnowledge", isDirectory: true)
    let targetKnowledgeURL = rootURL.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
    let knowledgeBackupURL = rootURL.appendingPathComponent(
      "knowledge.pslibrarybackup",
      isDirectory: true
    )
    let sourceKnowledge = KnowledgeLibraryService(rootURL: sourceKnowledgeURL)
    _ = try sourceKnowledge.createFolder(name: "待恢复资料")
    _ = try await sourceKnowledge.createBackup(
      at: knowledgeBackupURL,
      applicationVersion: "test"
    )
    let targetKnowledge = KnowledgeLibraryService(rootURL: targetKnowledgeURL)
    _ = try await targetKnowledge.stageRestore(from: knowledgeBackupURL)
    let pendingKnowledgeURL = KnowledgeLibraryBackupService.pendingRestoreURL(
      for: targetKnowledgeURL
    )
    XCTAssertTrue(FileManager.default.fileExists(atPath: pendingKnowledgeURL.path))

    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("Workbench/workbench.json")
    )
    let pendingWorkspaceURL = WorkspaceBackupService.pendingRestoreURL(
      for: persistence.fileURL
    )
    try FileManager.default.createDirectory(
      at: pendingWorkspaceURL,
      withIntermediateDirectories: true
    )
    try Data("invalid workspace restore".utf8).write(
      to: pendingWorkspaceURL.appendingPathComponent("manifest.json"),
      options: .atomic
    )

    let suiteName = "WorkbenchLaunchCoordinatorTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let sessionRecovery = WorkbenchSessionRecovery(
      defaults: defaults,
      keyPrefix: "launch-session"
    )
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: targetKnowledge,
      rssReaderFileURL: rootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("ManagedAttachments")
      ),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("WorkspaceBackups"),
      sessionRecovery: sessionRecovery
    )

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: pendingKnowledgeURL.path),
      "工作区恢复失败后应保留独立资料库恢复包，留待后续处理。"
    )
  }

  #if DEBUG
    func testDemoLaunchDefersAllFilesUntilStartAndUsesSelectedRoots() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let harness = try makeHarness(rootURL: nil)
      defer { harness.cleanup() }
      let file = root.appendingPathComponent("fixture/workbench.json")
      let library = root.appendingPathComponent("separate-library")
      let coordinator = WorkbenchLaunchCoordinator.demo(
        fileURL: file, knowledgeRoot: library, isUITest: false,
        sessionRecovery: harness.sessionRecovery)
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
      XCTAssertNil(coordinator.store)
      await coordinator.start()
      XCTAssertEqual(coordinator.phase, .ready)
      XCTAssertEqual(coordinator.store?.activeProfile.name, "示例个人网站")
      XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
      XCTAssertTrue(FileManager.default.fileExists(atPath: library.path))
      XCTAssertNotNil(coordinator.rssStore)
    }

    func testDemoLaunchDoesNotReseedWhenAnExternalWriterHoldsTheWorkspace() async throws {
      try await checkBlockedDemoLaunch(externalWriter: true, isUITest: true)
    }

    func testDemoLaunchPreservesUnreadableFilesOutsideUITests() async throws {
      try await checkBlockedDemoLaunch(externalWriter: false, isUITest: false)
    }

    private func checkBlockedDemoLaunch(externalWriter: Bool, isUITest: Bool) async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let harness = try makeHarness(rootURL: nil)
      defer { harness.cleanup() }
      let file = root.appendingPathComponent("fixture.json")
      let original = Data("unreadable fixture".utf8)
      try original.write(to: file)
      let lease =
        externalWriter
        ? try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite) : nil
      defer { withExtendedLifetime(lease) {} }
      let coordinator = WorkbenchLaunchCoordinator.demo(
        fileURL: file, knowledgeRoot: nil, isUITest: isUITest,
        sessionRecovery: harness.sessionRecovery)
      coordinator.legacyDataAvailability = { false }
      await coordinator.start()
      XCTAssertEqual(coordinator.phase, .needsDataRoot)
      XCTAssertNotNil(coordinator.dataRootMessage)
      XCTAssertNil(coordinator.store)
      XCTAssertNil(coordinator.rssStore)
      XCTAssertEqual(try Data(contentsOf: file), original)
      if !externalWriter {
        XCTAssertNoThrow(try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite))
      }
      let rss = root.appendingPathComponent("RSSReader")
      XCTAssertFalse(FileManager.default.fileExists(atPath: rss.path))
    }
  #endif

  func testCancelledFilePreparationRemainsOffMainAndIsNotRepeated() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let recorder = PathProbeRecorder()
    let resume = DispatchSemaphore(value: 0)
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Notes")),
      rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("ManagedAttachments")),
      workspaceBackupDirectoryURL: root.appendingPathComponent("WorkspaceBackups"),
      sessionRecovery: harness.sessionRecovery,
      prepareExplicitFiles: { _ in
        recorder.record(isMainThread: Thread.isMainThread)
        if resume.wait(timeout: .now() + 5) == .timedOut { XCTFail("Startup did not yield") }
      })
    let launch = Task { await coordinator.start() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while recorder.mainThreadFlags.isEmpty && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(recorder.mainThreadFlags, [false])
    XCTAssertThrowsError(try WorkbenchDataAccessLease(rootURL: root, access: .externalWrite))
    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)
    launch.cancel()
    resume.signal()
    await launch.value
    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)
    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertEqual(recorder.mainThreadFlags, [false])
  }

  func testCancelledStartCanBeRetried() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-cancelled-start-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)
    let suiteName = "WorkbenchLaunchCoordinatorTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let sessionRecovery = WorkbenchSessionRecovery(
      defaults: defaults,
      keyPrefix: "launch-session"
    )
    sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: WorkbenchPersistence(
        fileURL: rootURL.appendingPathComponent("Workbench/workbench.json")
      ),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
      ),
      rssReaderFileURL: rootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("ManagedAttachments")
      ),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("WorkspaceBackups"),
      sessionRecovery: sessionRecovery
    )

    let cancelledStart = Task { await coordinator.start() }
    cancelledStart.cancel()
    await cancelledStart.value
    XCTAssertNil(coordinator.store)

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .ready)
    XCTAssertNotNil(coordinator.store)
  }

  func testInterruptedRestoreMarkerMustRecoverBeforeHealthyRootCanOpen() async throws {
    let parentURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "launch-interrupted-restore-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: parentURL) }
    try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: false)
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL,
      appVersion: "test"
    )
    // The ordinary root probe still succeeds here. Launch must nevertheless
    // inspect the transaction marker before opening any durable service.
    try Data("invalid transaction".utf8).write(
      to: rootURL.appendingPathComponent(
        WorkspaceBackupService.restoreTransactionFileName,
        isDirectory: false
      )
    )

    let harness = try makeHarness(rootURL: rootURL)
    defer { harness.cleanup() }
    try harness.pathStore.rememberRoot(rootURL, dataID: manifest.dataID)
    harness.sessionRecovery.requestSafeModeOnNextLaunch()
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    await coordinator.start()

    XCTAssertEqual(coordinator.phase, .needsDataRoot)
    XCTAssertNil(coordinator.store)
    XCTAssertNil(coordinator.rssStore)
    XCTAssertNotNil(coordinator.dataRootMessage)
  }

  func testModuleVisibilityPausesRSSAndRestoresTheExistingRefreshPreference() throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "module-refresh-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reader = RSSReaderStore(fileURL: directory.appendingPathComponent("reader.sqlite"))
    defer { reader.stopBackgroundRefresh() }
    harness.defaults.set(true, forKey: RSSReaderUserPreferences.backgroundRefreshEnabledKey)
    harness.defaults.set(60, forKey: RSSReaderUserPreferences.backgroundRefreshIntervalMinutesKey)

    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertTrue(reader.isBackgroundRefreshRunning)
    harness.defaults.set(false, forKey: WorkspaceModuleVisibility.rssEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertFalse(reader.isBackgroundRefreshRunning)
    XCTAssertTrue(RSSReaderUserPreferences.backgroundRefreshEnabled(defaults: harness.defaults))

    harness.defaults.set(true, forKey: WorkspaceModuleVisibility.rssEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertTrue(reader.isBackgroundRefreshRunning)
    XCTAssertEqual(reader.configuredBackgroundRefreshInterval, 3600)

    harness.defaults.set(false, forKey: RSSReaderUserPreferences.backgroundRefreshEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertFalse(reader.isBackgroundRefreshRunning)
  }

  func testRSSStartupRestoresFullTextPreferenceWithoutOpeningReaderViews() throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rss-startup-preference-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    harness.defaults.set(
      true, forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
    harness.defaults.set(120, forKey: RSSReaderUserPreferences.backgroundRefreshIntervalMinutesKey)
    let reader = RSSReaderStore(
      fileURL: directory.appendingPathComponent("reader.sqlite"), userDefaults: harness.defaults)
    defer { reader.stopBackgroundRefresh() }

    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)

    XCTAssertTrue(reader.isOfflineCacheFullTextEnabled)
    XCTAssertTrue(reader.isBackgroundRefreshRunning)
    XCTAssertEqual(reader.configuredBackgroundRefreshInterval, 120 * 60)
    // Reapplying the same interval must still pick up a newly disabled full-text policy.
    harness.defaults.set(
      false, forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertFalse(reader.isOfflineCacheFullTextEnabled)
    XCTAssertTrue(reader.isBackgroundRefreshRunning)
  }

  func testRSSStartupKeepsFullTextDisabledByDefaultAndRestoresPersistedOff() throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rss-startup-default-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reader = RSSReaderStore(
      fileURL: directory.appendingPathComponent("reader.sqlite"), userDefaults: harness.defaults)
    defer { reader.stopBackgroundRefresh() }
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertFalse(reader.isOfflineCacheFullTextEnabled)
    XCTAssertEqual(reader.configuredBackgroundRefreshInterval, 30 * 60)

    reader.isOfflineCacheFullTextEnabled = true
    harness.defaults.set(
      false, forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertFalse(reader.isOfflineCacheFullTextEnabled)
  }

  func testRSSStartupRestoresFullTextPolicyWhileAutomaticRefreshIsPaused() throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rss-startup-paused-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reader = RSSReaderStore(
      fileURL: directory.appendingPathComponent("reader.sqlite"), userDefaults: harness.defaults)
    defer { reader.stopBackgroundRefresh() }
    harness.defaults.set(
      true, forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
    harness.defaults.set(false, forKey: RSSReaderUserPreferences.backgroundRefreshEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertTrue(reader.isOfflineCacheFullTextEnabled)
    XCTAssertFalse(reader.isBackgroundRefreshRunning)

    harness.defaults.set(true, forKey: RSSReaderUserPreferences.backgroundRefreshEnabledKey)
    harness.defaults.set(false, forKey: WorkspaceModuleVisibility.rssEnabledKey)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertTrue(reader.isOfflineCacheFullTextEnabled)
    XCTAssertFalse(reader.isBackgroundRefreshRunning)
    XCTAssertTrue(RSSReaderUserPreferences.backgroundRefreshEnabled(defaults: harness.defaults))
  }

  func testRSSStartupTimerRefreshPersistsFullTextReadableAfterReopen() async throws {
    let harness = try makeHarness(rootURL: nil)
    defer { harness.cleanup() }
    harness.defaults.set(true, forKey: RSSReaderUserPreferences.backgroundRefreshEnabledKey)
    harness.defaults.set(60, forKey: RSSReaderUserPreferences.backgroundRefreshIntervalMinutesKey)
    harness.defaults.set(
      true, forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rss-startup-fulltext-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("reader.sqlite")
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/\(UUID().uuidString)/feed.xml"))
    let articleURL = feedURL.deletingLastPathComponent().appendingPathComponent("article")
    let feed = RSSFeed(id: UUID(), title: "重启订阅", url: feedURL)
    do {
      let database = try RSSReaderDatabase(fileURL: fileURL)
      try database.upsertFeed(feed)
    }
    let summary = "<p>这是订阅源返回的截断摘要。</p>"
    let parsedFeed = RSSParsedFeed(
      title: feed.title,
      articles: [
        RSSParsedArticle(id: "new-article", title: "完整文章", link: articleURL, summaryHTML: summary)
      ])
    let html = """
      <html><body><article class="post-content"><h1>完整文章</h1>
      <p>第一段是有完整语义的正文，不是导航或登录页面。</p>
      <p>第二段继续补充文章细节，并保留基本排版。</p></article></body></html>
      """
    let requests = RSSStartupRequestRecorder()
    let service = RSSArticleFullTextService(
      pageClient: RSSArticlePageClient(
        downloadOperation: { request, _, _ in
          await requests.recordPage()
          XCTAssertEqual(request.url, articleURL)
          return (
            Data(html.utf8),
            try XCTUnwrap(
              HTTPURLResponse(
                url: articleURL, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8", "ETag": "full-text-v1"]))
          )
        }))
    let reader = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { requestedURL, _, _ in
        await requests.recordFeed()
        XCTAssertEqual(requestedURL, feedURL)
        return RSSFeedFetchResult(
          parsedFeed: parsedFeed, responseURL: feedURL,
          etag: "feed-v1", lastModified: nil, notModified: false)
      },
      userDefaults: harness.defaults, fullTextService: service)
    defer { reader.stopBackgroundRefresh() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore, sessionRecovery: harness.sessionRecovery)
    coordinator.startBackgroundRefreshIfNeeded(for: reader, defaults: harness.defaults)
    XCTAssertEqual(reader.configuredBackgroundRefreshInterval, 60 * 60)
    // Exercise the real automatic callback without waiting an hour or opening a view.
    let timer = try XCTUnwrap(reader.backgroundRefreshTimer)
    timer.fire()

    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    var persisted: RSSArticleFullTextRecord?
    while clock.now < deadline {
      if let articleID = reader.articleHeaders.first?.id,
        let record = try reader.fullTextRecord(articleID: articleID)
      {
        persisted = record
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let record = try XCTUnwrap(persisted, "Automatic refresh must persist the extracted full text")
    reader.stopBackgroundRefresh()
    XCTAssertEqual(record.status, .ready)
    XCTAssertEqual(record.sourceURL, articleURL)
    XCTAssertEqual(record.sourceETag, "full-text-v1")
    XCTAssertTrue(record.plainText.contains("第二段继续补充文章细节"))
    let counts = await requests.counts()
    XCTAssertEqual(counts.feed, 1)
    XCTAssertEqual(counts.page, 1)

    let reopened = RSSReaderStore(fileURL: fileURL, userDefaults: harness.defaults)
    XCTAssertEqual(try reopened.fullTextRecord(articleID: record.articleID), record)
    let reopenedArticle = try await reopened.loadArticle(id: record.articleID)
    XCTAssertEqual(reopenedArticle?.summaryHTML, summary)
    XCTAssertEqual(reopenedArticle?.contentHTML, "")
  }

  func testAppSceneConstructionAndRSSEcosystemDefaultNotificationHandler() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AppSceneRSSEcosystem-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let harness = try makeHarness(rootURL: rootURL)
    defer { harness.cleanup() }
    let coordinator = WorkbenchLaunchCoordinator(
      pathStore: harness.pathStore,
      sessionRecovery: harness.sessionRecovery
    )

    let initialPhase = coordinator.phase
    let delegate = PersonalSitePublisherMacAppDelegate()
    delegate.launchCoordinator = coordinator
    let updates = AppUpdateController(
      configuration: AppUpdateConfiguration(infoDictionary: [:]), startsUpdater: false)
    let scenes = WorkbenchApplicationScenes(
      appDelegate: delegate, launchCoordinator: coordinator, appUpdateController: updates)
    _ = scenes.body
    XCTAssertTrue(scenes.launchCoordinator === coordinator)
    XCTAssertTrue(scenes.appUpdateController === updates)
    XCTAssertEqual(coordinator.phase, initialPhase)
    XCTAssertNil(delegate.workbenchStore)

    let peekScene = RSSMenuBarPeekScene(
      coordinator: coordinator,
      accentPalette: .system,
      isInserted: .constant(true),
      openWorkbench: {}
    )
    _ = peekScene.body

    _ = WorkbenchLaunchCoordinator.sharedDigestOutputURL(isSharedInboxEnabled: true)

    let feedURL = try XCTUnwrap(URL(string: "https://vip-ecosystem.example.com/feed.xml"))
    let articleURL = try XCTUnwrap(URL(string: "https://vip-ecosystem.example.com/post-1"))
    let vipStore = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("vip-reader.sqlite"),
      fetchOperation: { _, _, _ in
        let parsed = RSSParsedFeed(
          title: "VIP Echo",
          siteURL: feedURL,
          articles: [
            RSSParsedArticle(
              id: "vip-1",
              title: "VIP 新文章通知",
              link: articleURL,
              publishedAt: Date(),
              summaryHTML: "<p>重点更新内容</p>"
            )
          ]
        )
        return RSSFeedFetchResult(
          parsedFeed: parsed,
          responseURL: feedURL,
          etag: "v1",
          lastModified: nil,
          notModified: false
        )
      },
      userDefaults: harness.defaults
    )
    let feedID = try vipStore.addFeed(url: feedURL, title: "VIP Echo")
    let added = try XCTUnwrap(vipStore.feeds.first(where: { $0.id == feedID }))
    try vipStore.updateFeedMetadata(
      feedID: feedID,
      customTitle: added.customTitle,
      folder: added.folder,
      isPinned: added.isPinned,
      isPaused: added.isPaused,
      isMutedFromUnreadCounts: added.isMutedFromUnreadCounts,
      isVIP: true,
      autoFullTextOverride: added.autoFullTextOverride,
      autoTranslateOverride: added.autoTranslateOverride,
      customRefreshIntervalMinutes: added.customRefreshIntervalMinutes
    )
    coordinator.configureRSSEcosystem(for: vipStore)
    await vipStore.refresh(feedID: feedID, force: true)
    await Task.yield()
    XCTAssertEqual(vipStore.articleHeaders.count, 1)

    var readyCallbacks = 0
    var backupStarts = 0
    XCTAssertTrue(
      coordinator.activateReadyRuntimeIfNeeded(
        rssStore: vipStore,
        defaults: harness.defaults,
        startBackupScheduler: { backupStarts += 1 },
        onReady: { readyCallbacks += 1 }
      )
    )
    XCTAssertEqual(readyCallbacks, 1)
    XCTAssertEqual(backupStarts, 1)
    XCTAssertFalse(
      coordinator.activateReadyRuntimeIfNeeded(
        rssStore: vipStore,
        defaults: harness.defaults,
        startBackupScheduler: { backupStarts += 1 },
        onReady: { readyCallbacks += 1 }
      )
    )
    XCTAssertEqual(readyCallbacks, 1)
    XCTAssertEqual(backupStarts, 1)
  }

  private func makeHarness(
    rootURL: URL?
  ) throws -> LaunchCoordinatorHarness {
    let suiteName = "WorkbenchLaunchCoordinatorTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let probeRecorder = PathProbeRecorder()
    let pathStore = WorkbenchDataRootPathStore(
      defaults: defaults,
      storageKey: "selected-root",
      probe: { url in
        probeRecorder.record(isMainThread: Thread.isMainThread)
        return WorkbenchDataRootInspector().probe(at: url)
      }
    )
    return LaunchCoordinatorHarness(
      defaults: defaults,
      suiteName: suiteName,
      pathStore: pathStore,
      probeRecorder: probeRecorder,
      sessionRecovery: WorkbenchSessionRecovery(
        defaults: defaults,
        keyPrefix: "launch-session"
      )
    )
  }
}

private actor RSSStartupRequestRecorder {
  private var feed = 0
  private var page = 0

  func recordFeed() { feed += 1 }
  func recordPage() { page += 1 }
  func counts() -> (feed: Int, page: Int) { (feed, page) }
}

private struct LaunchCoordinatorHarness {
  let defaults: UserDefaults
  let suiteName: String
  let pathStore: WorkbenchDataRootPathStore
  let probeRecorder: PathProbeRecorder
  let sessionRecovery: WorkbenchSessionRecovery

  func cleanup() {
    defaults.removePersistentDomain(forName: suiteName)
  }
}

private final class PathProbeRecorder: Sendable {
  private let storedMainThreadFlags = OSAllocatedUnfairLock<[Bool]>(initialState: [])

  var mainThreadFlags: [Bool] {
    storedMainThreadFlags.withLock { $0 }
  }

  func record(isMainThread: Bool) {
    storedMainThreadFlags.withLock { $0.append(isMainThread) }
  }
}

@MainActor
final class SharedInboxIsolationTests: XCTestCase {
  func testNormalRunRetainsInboxAccess() {
    XCTAssertTrue(
      SharedInboxAccessPolicy.allowsAccess(
        environment: [:], isScreenshotBuild: false, isTestProcess: false
      )
    )
  }

  func testScreenshotBuildAndTestHostNeverAccessSharedInbox() {
    XCTAssertFalse(
      SharedInboxAccessPolicy.allowsAccess(
        environment: [:], isScreenshotBuild: true, isTestProcess: false
      )
    )
    XCTAssertFalse(
      SharedInboxAccessPolicy.allowsAccess(
        environment: [:], isScreenshotBuild: false, isTestProcess: true
      )
    )
    XCTAssertFalse(SharedInboxAccessPolicy.isEnabled)
    XCTAssertFalse(ExternalKnowledgeImportCoordinator.shared.isSharedInboxEnabled)
  }

  func testDemoUITestPreviewAndPerformanceFlagsDisableAccess() {
    let isolatedEnvironments: [[String: String]] = [
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO": "1"],
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO": "true"],
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO": "YES"],
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST": "1"],
      ["XCODE_RUNNING_FOR_PREVIEWS": "1"],
      ["XCTestConfigurationFilePath": "/temporary/test.xctestconfiguration"],
      ["XCTestBundlePath": "/temporary/test.xctest"],
      ["XCTestSessionIdentifier": "isolated-test"],
      ["CFFIXED_USER_HOME": "/temporary/isolated-home"],
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT": "/temporary/demo"],
      ["PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_ROOT": "/temporary/library"],
      ["PERSONAL_SITE_PUBLISHER_PERFORMANCE_PERSISTENCE_ROOT": "/temporary/performance"],
      ["PERSONAL_SITE_PUBLISHER_PERFORMANCE_FIXTURE": "markdown-scroll"],
      ["PERSONAL_SITE_PUBLISHER_PERFORMANCE_FIXTURE": " Markdown-Rich-Scroll "],
    ]
    for environment in isolatedEnvironments {
      XCTAssertFalse(
        SharedInboxAccessPolicy.allowsAccess(
          environment: environment, isScreenshotBuild: false, isTestProcess: false
        ),
        "Unexpected shared inbox access: \(environment)"
      )
    }
  }

  func testDisabledCoordinatorNeverResolvesContainerOrConsumesStagedNote() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    var containerLookupCount = 0
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: false,
      inboxContainerURL: {
        containerLookupCount += 1
        return fixture.rootURL
      }
    )

    coordinator.install(store: fixture.store)
    // Covers retries and activation/notification scheduling after installation.
    coordinator.scheduleInboxDrain()
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value

    XCTAssertEqual(containerLookupCount, 0)
    XCTAssertNil(coordinator.drainTask)
    XCTAssertNil(coordinator.inboxError)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    let importedNote = await fixture.store.knowledge.note(documentID: fixture.noteID)
    XCTAssertNil(importedNote)
  }

  func testNormalCoordinatorRemovesStagedNoteOnlyAfterSuccessfulImport() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL }
    )
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    let importedNote = await fixture.store.knowledge.note(documentID: fixture.noteID)
    XCTAssertEqual(importedNote?.markdown, "A note staged in an isolated inbox.")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNil(coordinator.inboxError)
  }

  func testDirectNoteImportKeepsShortcutBehaviorWithoutConsumingTheInbox() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { nil })
    coordinator.install(store: fixture.store)
    _ = try await coordinator.importNote(title: "Shortcut note", text: "  Direct entry body.  ")

    let document = try XCTUnwrap(fixture.store.knowledge.documents.first)
    XCTAssertEqual(document.title, "Shortcut note")
    let note = await fixture.store.knowledge.note(documentID: document.id)
    XCTAssertEqual(note?.markdown, "Direct entry body.")
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    await coordinator.drainTask?.value
  }

  func testInterruptedInboxNoteRecoversFolderAndAnnotationWithoutDuplicatingThem() async throws {
    let body = "A staged note whose body was already saved."
    let metadata = ["folderName": "Archive", "annotation": "Keep this staged annotation."]
    let fixture = try makeFixture(text: body, metadata: metadata)
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    await fixture.store.knowledge.createFolder(name: "Archive")
    let folderID = try XCTUnwrap(fixture.store.knowledge.folders.first?.id)
    let existing = await fixture.store.knowledge.createNote(
      KnowledgeNote(id: fixture.noteID, title: "Keep my edited title", markdown: body))
    XCTAssertNotNil(existing)
    let service = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("KnowledgeLibrary"))
    let originalRevision = try XCTUnwrap(service.document(id: fixture.noteID)).currentRevisionID
    let stagedManifest = try Data(contentsOf: fixture.manifestURL)

    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL })
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    let recovered = try XCTUnwrap(service.document(id: fixture.noteID))
    XCTAssertEqual(recovered.folderID, folderID)
    XCTAssertEqual(recovered.currentRevisionID, originalRevision)
    XCTAssertEqual(recovered.title, "Keep my edited title")
    let annotations = try service.annotations(documentID: fixture.noteID)
    XCTAssertEqual(annotations.map(\.id), [fixture.noteID])
    XCTAssertEqual(annotations.map(\.note), ["Keep this staged annotation."])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNil(coordinator.inboxError)

    // Model a crash after saving the metadata but before removing the item.
    try FileManager.default.createDirectory(at: fixture.entryURL, withIntermediateDirectories: true)
    try stagedManifest.write(to: fixture.manifestURL, options: .atomic)
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertEqual(try service.annotations(documentID: fixture.noteID), annotations)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNil(coordinator.inboxError)
  }

  func testInboxNoteStaysStagedWhenAnnotationWriteFailsAndCanBeRetried() async throws {
    let fixture = try makeFixture(metadata: ["annotation": "Recover after the write fails."])
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let otherNote = KnowledgeNote(title: "Other note", markdown: "Independent note body.")
    let savedNote = await fixture.store.knowledge.createNote(otherNote)
    XCTAssertNotNil(savedNote)
    let collision = await fixture.store.knowledge.saveAnnotation(
      KnowledgeAnnotation(id: fixture.noteID, documentID: otherNote.id, note: "Keep this too."))
    XCTAssertTrue(collision)

    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL })
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertEqual(coordinator.failedInboxEntryNames, [fixture.noteID.uuidString])
    XCTAssertNotNil(coordinator.inboxError)
    let service = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("KnowledgeLibrary"))
    let unrelatedAnnotations = try service.annotations(documentID: otherNote.id)
    XCTAssertEqual(unrelatedAnnotations.map(\.note), ["Keep this too."])

    await fixture.store.knowledge.deleteAnnotation(fixture.noteID)
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertEqual(
      try service.annotations(documentID: fixture.noteID).map(\.note),
      ["Recover after the write fails."])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNil(coordinator.inboxError)
  }

  func testInboxNoteReusesAnAnnotationWrittenByThePreviousVersion() async throws {
    let body = "A note accepted before the inbox item could be removed."
    let comment = "Already stored with a generated annotation ID."
    let fixture = try makeFixture(text: body, metadata: ["annotation": comment])
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let existing = await fixture.store.knowledge.createNote(
      KnowledgeNote(id: fixture.noteID, title: "Existing", markdown: body))
    XCTAssertNotNil(existing)
    let service = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("KnowledgeLibrary"))
    let document = try XCTUnwrap(service.document(id: fixture.noteID))
    let legacy = try service.saveAnnotation(
      KnowledgeAnnotation(
        documentID: fixture.noteID, revisionID: document.currentRevisionID,
        locator: String(localized: "系统分享速存"), highlightedText: body, note: comment))

    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL })
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    XCTAssertEqual(try service.annotations(documentID: fixture.noteID).map(\.id), [legacy.id])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
  }

  func testInboxNoteKeepsStagedMetadataUntilItsFolderExists() async throws {
    let fixture = try makeFixture(metadata: ["folderName": "Later", "annotation": "File this."])
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL })
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    let service = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("KnowledgeLibrary"))
    let partial = try XCTUnwrap(service.document(id: fixture.noteID))
    XCTAssertNil(partial.folderID)
    XCTAssertTrue(try service.annotations(documentID: fixture.noteID).isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNotNil(coordinator.inboxError)

    await fixture.store.knowledge.createFolder(name: "later")
    let folder = try XCTUnwrap(fixture.store.knowledge.folders.first)
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    let recovered = try XCTUnwrap(service.document(id: fixture.noteID))
    XCTAssertEqual(recovered.folderID, folder.id)
    XCTAssertEqual(recovered.currentRevisionID, partial.currentRevisionID)
    XCTAssertEqual(try service.annotations(documentID: fixture.noteID).map(\.id), [fixture.noteID])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
  }

  func testInboxNoteWithDifferentStoredBodyDoesNotOverwriteTheUserEdit() async throws {
    let fixture = try makeFixture(metadata: ["annotation": "Belongs to the original body."])
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let editedBody = "The user's later edit."
    let edited = await fixture.store.knowledge.createNote(
      KnowledgeNote(id: fixture.noteID, title: "Edited", markdown: editedBody))
    XCTAssertNotNil(edited)
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL })
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    let kept = await fixture.store.knowledge.note(documentID: fixture.noteID)
    XCTAssertEqual(kept?.markdown, editedBody)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertEqual(coordinator.failedInboxEntryNames, [fixture.noteID.uuidString])
  }

  func testFailedImportLeavesStagedBytesForRetry() async throws {
    let fixture = try makeFixture(text: "")
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL }
    )
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNotNil(coordinator.inboxError)
    let importedNote = await fixture.store.knowledge.note(documentID: fixture.noteID)
    XCTAssertNil(importedNote)
  }

  func testManifestReaderAcceptsRegularFileAtExactByteLimit() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let expected = Data(
      repeating: 0x20, count: ExternalKnowledgeImportCoordinator.maximumManifestByteCount
    )
    try expected.write(to: fixture.manifestURL)

    XCTAssertEqual(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL),
      expected
    )
  }

  func testManifestReaderRejectsRegularFileOneByteOverLimit() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    try Data(
      repeating: 0x20, count: ExternalKnowledgeImportCoordinator.maximumManifestByteCount + 1
    ).write(to: fixture.manifestURL)

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    ) { error in
      guard let boundedError = error as? BoundedFileReadError,
        case .exceedsByteLimit(_, let rejectedLimit) = boundedError
      else { return XCTFail("Expected manifest byte-limit rejection, got \(error)") }
      XCTAssertEqual(rejectedLimit, ExternalKnowledgeImportCoordinator.maximumManifestByteCount)
    }
  }

  func testManifestReaderRejectsInPlaceGrowthAfterMetadataCheck() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let checkedValues = try fixture.manifestURL.resourceValues(forKeys: [.fileSizeKey])
    let checkedByteCount = try XCTUnwrap(checkedValues.fileSize)
    let limit = ExternalKnowledgeImportCoordinator.maximumManifestByteCount
    XCTAssertLessThanOrEqual(checkedByteCount, limit)

    // Deterministically place the mutation in the former metadata/read window.
    let writer = try FileHandle(forWritingTo: fixture.manifestURL)
    defer { try? writer.close() }
    _ = try writer.seekToEnd()
    try writer.write(contentsOf: Data(repeating: 0x20, count: limit + 1 - checkedByteCount))

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    ) { error in
      guard let boundedError = error as? BoundedFileReadError,
        case .exceedsByteLimit(_, let rejectedLimit) = boundedError
      else { return XCTFail("Expected grown manifest rejection, got \(error)") }
      XCTAssertEqual(rejectedLimit, limit)
    }
  }

  func testManifestReaderRejectsOversizedPathReplacementAfterMetadataCheck() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let checkedValues = try fixture.manifestURL.resourceValues(forKeys: [.fileSizeKey])
    let checkedByteCount = try XCTUnwrap(checkedValues.fileSize)
    let limit = ExternalKnowledgeImportCoordinator.maximumManifestByteCount
    XCTAssertLessThanOrEqual(checkedByteCount, limit)

    // Atomic write replaces the pathname after the original metadata was accepted.
    try Data(repeating: 0x20, count: limit + 1).write(to: fixture.manifestURL, options: .atomic)

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    ) { error in
      guard let boundedError = error as? BoundedFileReadError,
        case .exceedsByteLimit(_, let rejectedLimit) = boundedError
      else { return XCTFail("Expected replacement manifest rejection, got \(error)") }
      XCTAssertEqual(rejectedLimit, limit)
    }
  }

  func testManifestReaderRejectsFinalSymlinkReplacementAfterMetadataCheck() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let checkedValues = try fixture.manifestURL.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    XCTAssertEqual(checkedValues.isRegularFile, true)
    XCTAssertNotEqual(checkedValues.isSymbolicLink, true)
    XCTAssertLessThanOrEqual(
      try XCTUnwrap(checkedValues.fileSize),
      ExternalKnowledgeImportCoordinator.maximumManifestByteCount
    )
    let outsideURL = fixture.rootURL.appendingPathComponent("outside-manifest.json")
    let outsideData = Data("outside inbox data".utf8)
    try outsideData.write(to: outsideURL)
    try FileManager.default.removeItem(at: fixture.manifestURL)
    try FileManager.default.createSymbolicLink(
      at: fixture.manifestURL, withDestinationURL: outsideURL)

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    )
    XCTAssertEqual(try Data(contentsOf: outsideURL), outsideData)
  }

  func testManifestReaderRejectsSymlinkedInboxAncestor() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let inboxURL = fixture.rootURL.appendingPathComponent("Inbox", isDirectory: true)
    let outsideURL = fixture.rootURL.appendingPathComponent("OutsideInbox", isDirectory: true)
    let originalData = try Data(contentsOf: fixture.manifestURL)
    try FileManager.default.moveItem(at: inboxURL, to: outsideURL)
    try FileManager.default.createSymbolicLink(at: inboxURL, withDestinationURL: outsideURL)

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    )
    XCTAssertEqual(
      try Data(
        contentsOf: outsideURL.appendingPathComponent("\(fixture.noteID.uuidString)/manifest.json")),
      originalData
    )
  }

  func testManifestReaderRejectsSymlinkedEntryAncestor() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let outsideURL = fixture.rootURL.appendingPathComponent("OutsideEntry", isDirectory: true)
    let originalData = try Data(contentsOf: fixture.manifestURL)
    try FileManager.default.moveItem(at: fixture.entryURL, to: outsideURL)
    try FileManager.default.createSymbolicLink(at: fixture.entryURL, withDestinationURL: outsideURL)

    XCTAssertThrowsError(
      try ExternalKnowledgeImportCoordinator.readInboxManifestData(
        at: fixture.entryURL, under: fixture.rootURL)
    )
    XCTAssertEqual(
      try Data(contentsOf: outsideURL.appendingPathComponent("manifest.json")), originalData)
  }

  func testManifestExactlyAtByteLimitImportsValidNoteAndRemovesEntry() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    var manifestData = try Data(contentsOf: fixture.manifestURL)
    manifestData.append(
      Data(
        repeating: 0x20,
        count: ExternalKnowledgeImportCoordinator.maximumManifestByteCount - manifestData.count
      )
    )
    try manifestData.write(to: fixture.manifestURL)
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL }
    )

    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    let importedNote = await fixture.store.knowledge.note(documentID: fixture.noteID)
    XCTAssertEqual(importedNote?.markdown, "A note staged in an isolated inbox.")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertNil(coordinator.inboxError)
  }

  func testManifestInvalidPayloadsRemainStagedWithoutImportingNote() async throws {
    for invalidKind in ["oversized", "malformed", "empty", "directory"] {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
      let stagedData: Data
      switch invalidKind {
      case "oversized":
        stagedData = Data(
          repeating: 0x20, count: ExternalKnowledgeImportCoordinator.maximumManifestByteCount + 1
        )
      case "malformed":
        stagedData = Data("{not a JSON manifest".utf8)
      case "empty":
        stagedData = Data()
      default:
        stagedData = Data("Preserve nonregular manifest contents.".utf8)
      }
      let retainedURL: URL
      if invalidKind == "directory" {
        try FileManager.default.removeItem(at: fixture.manifestURL)
        try FileManager.default.createDirectory(
          at: fixture.manifestURL, withIntermediateDirectories: false)
        retainedURL = fixture.manifestURL.appendingPathComponent("retained.txt")
      } else {
        retainedURL = fixture.manifestURL
      }
      try stagedData.write(to: retainedURL)
      let coordinator = ExternalKnowledgeImportCoordinator(
        isSharedInboxEnabled: true, inboxContainerURL: { fixture.rootURL }
      )

      coordinator.install(store: fixture.store)
      await coordinator.drainTask?.value

      XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entryURL.path), invalidKind)
      XCTAssertEqual(try Data(contentsOf: retainedURL), stagedData, invalidKind)
      XCTAssertNotNil(coordinator.inboxError, invalidKind)
      let importedNote = await fixture.store.knowledge.note(documentID: fixture.noteID)
      XCTAssertNil(importedNote, invalidKind)
    }
  }

  func testInboxDrainHandlesRSSSubscriptionManifestAndMissingURL() async throws {
    let validFixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: validFixture.rootURL) }
    let validManifest: [String: Any] = [
      "version": 1,
      "kind": "rssSubscription",
      "url": "https://staged-inbox.example.com/feed.xml",
    ]
    try JSONSerialization.data(withJSONObject: validManifest).write(
      to: validFixture.manifestURL, options: .atomic
    )

    let suiteName = "SharedInboxRSSTest.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rssStore = RSSReaderStore(
      fileURL: validFixture.rootURL.appendingPathComponent("rss.sqlite"),
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true,
      inboxContainerURL: { validFixture.rootURL },
      rssVisibilityDefaults: defaults
    )
    defer { coordinator.setRSSReaderStore(nil) }
    coordinator.install(store: validFixture.store, rssStore: rssStore)
    await coordinator.drainTask?.value
    XCTAssertNil(coordinator.inboxError)
    XCTAssertEqual(rssStore.feeds.count, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: validFixture.entryURL.path))

    let missingURLFixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: missingURLFixture.rootURL) }
    let invalidManifest: [String: Any] = [
      "version": 1,
      "kind": "rssSubscription",
    ]
    try JSONSerialization.data(withJSONObject: invalidManifest).write(
      to: missingURLFixture.manifestURL, options: .atomic
    )
    let failureCoordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true,
      inboxContainerURL: { missingURLFixture.rootURL },
      rssVisibilityDefaults: defaults
    )
    failureCoordinator.install(store: missingURLFixture.store, rssStore: rssStore)
    await failureCoordinator.drainTask?.value
    XCTAssertNotNil(failureCoordinator.inboxError)
    XCTAssertTrue(FileManager.default.fileExists(atPath: missingURLFixture.entryURL.path))
    XCTAssertEqual(
      failureCoordinator.failedInboxEntryNames,
      [missingURLFixture.entryURL.lastPathComponent]
    )

    failureCoordinator.discardFailedInboxEntries()
    await failureCoordinator.drainTask?.value
    XCTAssertNil(failureCoordinator.inboxError)
    XCTAssertTrue(failureCoordinator.failedInboxEntryNames.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: missingURLFixture.entryURL.path))
  }

  func testSharedInboxFileSystemRejectsSymlinksAndHardlinkedFiles() throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "shared-inbox-security-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let outsideDir = tempRoot.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    let targetFile = outsideDir.appendingPathComponent("secret.md")
    try Data("secret".utf8).write(to: targetFile)

    let symlinkContainer = tempRoot.appendingPathComponent("symlink-container", isDirectory: true)
    try FileManager.default.createDirectory(at: symlinkContainer, withIntermediateDirectories: true)
    let symlinkInbox = symlinkContainer.appendingPathComponent("Inbox", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: symlinkInbox, withDestinationURL: outsideDir)
    XCTAssertThrowsError(
      try SharedInboxFileSystem.openVerifiedInboxDirectory(under: symlinkContainer)
    )

    let cleanContainer = tempRoot.appendingPathComponent("clean-container", isDirectory: true)
    let cleanInbox = cleanContainer.appendingPathComponent("Inbox", isDirectory: true)
    try FileManager.default.createDirectory(at: cleanInbox, withIntermediateDirectories: true)

    let hardlinkTarget = cleanInbox.appendingPathComponent("linked.md")
    try FileManager.default.linkItem(at: targetFile, to: hardlinkTarget)
    XCTAssertThrowsError(
      try SharedInboxFileSystem.verifySingleHardlinkRegularFile(
        relativePath: "Inbox/linked.md",
        under: cleanContainer,
        maximumByteCount: 1_024
      )
    )

    let entrySymlink = cleanInbox.appendingPathComponent("symlink-entry")
    try FileManager.default.createSymbolicLink(at: entrySymlink, withDestinationURL: outsideDir)
    try SharedInboxFileSystem.removeEntry(named: "symlink-entry", inContainer: cleanContainer)
    XCTAssertFalse(FileManager.default.fileExists(atPath: entrySymlink.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path))
  }

  func testInboxDrainPreservesWebShareManifestTitle() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let webManifest: [String: Any] = [
      "version": 1,
      "kind": "webURL",
      "url": "https://example.com/articles/deep-dive",
      "title": "浏览器传入的自定义网页标题",
    ]
    try JSONSerialization.data(withJSONObject: webManifest).write(
      to: fixture.manifestURL, options: .atomic
    )

    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true,
      inboxContainerURL: { fixture.rootURL },
      webImportPreviewLoader: { _, url in
        let candidate = KnowledgeImportCandidate(
          kind: .webpage,
          title: "Fallback Host Title",
          sourceURL: url,
          sourceName: url.host ?? url.absoluteString,
          originalData: Data("<html><body>Hello</body></html>".utf8),
          originalContentHash: KnowledgeChunkingService.contentHash(
            for: "<html><body>Hello</body></html>"),
          normalizedText: "Hello",
          normalizedContentHash: KnowledgeChunkingService.contentHash(for: "Hello"),
          sections: [KnowledgeExtractedSection(text: "Hello")]
        )
        return KnowledgeImportPreview(sourceName: url.absoluteString, candidates: [candidate])
      }
    )
    coordinator.install(store: fixture.store)
    await coordinator.drainTask?.value

    XCTAssertNil(coordinator.inboxError)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entryURL.path))
    XCTAssertEqual(fixture.store.knowledge.documents.first?.title, "浏览器传入的自定义网页标题")
  }

  func testPodcastTimestampCitationInsertsIntoActiveWorkbenchDraft() throws {
    let fixture = try makeFixture()
    defer {
      do {
        try FileManager.default.removeItem(at: fixture.rootURL)
      } catch {}
    }

    let createdDraft = fixture.store.createDraftWithContent(
      title: "播客听读笔记",
      summary: "",
      bodyMarkdown: "初始段落。",
      tags: ["Podcast"],
      asGeneralDraft: true,
      targetProfile: nil,
      selectCreatedDraft: true
    )
    let draftID = createdDraft.id

    let wavURL = fixture.rootURL.appendingPathComponent("episode.wav")
    try makeTinyWAVData().write(to: wavURL, options: .atomic)
    let suiteName = "PodcastInsertBench.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    RSSPodcastPlaybackProgressStore.recordPosition(
      95,
      duration: 600,
      for: wavURL,
      defaults: defaults
    )
    let playback = RSSAudioEnclosurePlaybackController(progressDefaults: defaults)
    defer { playback.stop() }
    let enclosure = RSSArticleEnclosure(
      url: wavURL,
      mimeType: "audio/wav",
      durationSeconds: 600,
      title: "内核播客第 5 期"
    )
    playback.togglePlay(
      url: wavURL,
      knownDuration: 600,
      enclosure: enclosure,
      articleID: "pod-5",
      articleTitle: "内核播客第 5 期",
      articleLink: URL(string: "https://example.com/podcast/5"),
      feedTitle: "系统周刊",
      allowedLocalDirectoryURL: fixture.rootURL,
      enforcesManagedLocalDirectory: true
    )

    let didInsert = RSSPodcastTimestampCitationFormatter.insertIntoActiveDraft(
      playback: playback,
      store: fixture.store,
      preferredWindowDraftID: draftID,
      returnsToWriting: true
    )
    XCTAssertTrue(didInsert)
    let updatedDraft = try XCTUnwrap(
      fixture.store.drafts.first { $0.id == draftID }
    )
    XCTAssertTrue(updatedDraft.bodyMarkdown.contains("[01:35]"))
    XCTAssertTrue(
      updatedDraft.bodyMarkdown.contains(
        "[内核播客第 5 期](https://example.com/podcast/5)（系统周刊）"
      )
    )
    XCTAssertEqual(fixture.store.selectedSection, .writing)
  }

  func testQuickSaveMetadataAndLibraryFolderSnapshotSyncAcrossInboxKinds() async throws {
    let fixture = try makeFixture()
    defer {
      do {
        try FileManager.default.removeItem(at: fixture.rootURL)
      } catch {}
    }

    await fixture.store.knowledge.createFolder(name: "精选归档")
    let targetFolder = try XCTUnwrap(
      fixture.store.knowledge.folders.first { $0.name == "精选归档" }
    )

    // Remove the default note entry created by makeFixture so we control the batch cleanly.
    try FileManager.default.removeItem(at: fixture.entryURL)

    let inboxDir = fixture.rootURL.appendingPathComponent("Inbox", isDirectory: true)
    let noteEntryID = UUID()
    let noteEntryURL = inboxDir.appendingPathComponent(noteEntryID.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: noteEntryURL, withIntermediateDirectories: true)
    let noteManifest: [String: Any] = [
      "version": 1,
      "kind": "note",
      "title": "速存卡片自定义笔记标题",
      "text": "这是一段通过分享速存卡片捕获的技术灵感。",
      "tags": ["Swift, 并发", "精读"],
      "folderID": targetFolder.id.uuidString,
      "folderName": targetFolder.name,
      "annotation": "来自速存卡片的一句话批注",
    ]
    try JSONSerialization.data(withJSONObject: noteManifest).write(
      to: noteEntryURL.appendingPathComponent("manifest.json"),
      options: .atomic
    )

    let webEntryID = UUID()
    let webEntryURL = inboxDir.appendingPathComponent(webEntryID.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: webEntryURL, withIntermediateDirectories: true)
    let webManifest: [String: Any] = [
      "version": 1,
      "kind": "webURL",
      "url": "https://example.com/posts/structured-concurrency",
      "title": "速存网页自定义标题",
      "tags": ["Architecture", "精读"],
      "folderID": targetFolder.id.uuidString,
      "annotation": "网页核心论点速记",
    ]
    try JSONSerialization.data(withJSONObject: webManifest).write(
      to: webEntryURL.appendingPathComponent("manifest.json"),
      options: .atomic
    )

    let rssEntryID = UUID()
    let rssEntryURL = inboxDir.appendingPathComponent(rssEntryID.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: rssEntryURL, withIntermediateDirectories: true)
    let rssManifest: [String: Any] = [
      "version": 1,
      "kind": "rssSubscription",
      "url": "http://example.com/podcast-feed.xml",
      "title": "速存播客源",
      "folderName": "播客专栏",
    ]
    try JSONSerialization.data(withJSONObject: rssManifest).write(
      to: rssEntryURL.appendingPathComponent("manifest.json"),
      options: .atomic
    )

    let rssSuite = "InboxRSSStore.\(UUID().uuidString)"
    let rssDefaults = try XCTUnwrap(UserDefaults(suiteName: rssSuite))
    defer { rssDefaults.removePersistentDomain(forName: rssSuite) }

    let rssStore = RSSReaderStore(
      fileURL: fixture.rootURL.appendingPathComponent("RSSReader/inbox-rss.sqlite"),
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: rssDefaults
    )

    let coordinator = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true,
      inboxContainerURL: { fixture.rootURL },
      rssVisibilityDefaults: rssDefaults,
      webImportPreviewLoader: { _, url in
        let candidate = KnowledgeImportCandidate(
          kind: .webpage,
          title: "Original Web Title",
          sourceURL: url,
          sourceName: url.host ?? url.absoluteString,
          originalData: Data("<html><body>Structured Concurrency</body></html>".utf8),
          originalContentHash: KnowledgeChunkingService.contentHash(
            for: "<html><body>Structured Concurrency</body></html>"),
          normalizedText: "Structured Concurrency",
          normalizedContentHash: KnowledgeChunkingService.contentHash(
            for: "Structured Concurrency"),
          sections: [KnowledgeExtractedSection(text: "Structured Concurrency")]
        )
        return KnowledgeImportPreview(sourceName: url.absoluteString, candidates: [candidate])
      }
    )
    coordinator.install(store: fixture.store, rssStore: rssStore)
    await coordinator.drainTask?.value

    XCTAssertNil(coordinator.inboxError)

    // Verify LibraryFolders.json snapshot was written for the Share Extension card.
    let snapshotFolders = SharedLibraryFolderSnapshotStore.readSnapshot(from: fixture.rootURL)
    XCTAssertTrue(
      snapshotFolders.contains(
        SharedLibraryFolderSnapshotEntry(id: targetFolder.id, name: "精选归档")
      )
    )

    let noteDoc = try XCTUnwrap(
      fixture.store.knowledge.documents.first { $0.id == noteEntryID }
    )
    XCTAssertEqual(noteDoc.title, "速存卡片自定义笔记标题")
    XCTAssertEqual(noteDoc.folderID, targetFolder.id)
    XCTAssertEqual(Set(noteDoc.tags), Set(["Swift", "并发", "精读"]))

    let webDoc = try XCTUnwrap(
      fixture.store.knowledge.documents.first { $0.title == "速存网页自定义标题" }
    )
    XCTAssertEqual(webDoc.folderID, targetFolder.id)
    XCTAssertEqual(Set(webDoc.tags), Set(["Architecture", "精读"]))

    let knowledgeService = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
    )
    let noteAnnotations = try knowledgeService.annotations(documentID: noteDoc.id)
    XCTAssertEqual(noteAnnotations.first?.note, "来自速存卡片的一句话批注")
    let webAnnotations = try knowledgeService.annotations(documentID: webDoc.id)
    XCTAssertEqual(webAnnotations.first?.note, "网页核心论点速记")

    let addedFeed = try XCTUnwrap(rssStore.feeds.first)
    XCTAssertEqual(addedFeed.url.absoluteString, "http://example.com/podcast-feed.xml")
    XCTAssertEqual(addedFeed.displayTitle, "速存播客源")
    XCTAssertEqual(addedFeed.folder, "播客专栏")
  }

  private func makeTinyWAVData() -> Data {
    var data = Data()
    data.append(contentsOf: "RIFF".utf8)
    var chunkSize = UInt32(36 + 8_000).littleEndian
    data.append(withUnsafeBytes(of: &chunkSize) { Data($0) })
    data.append(contentsOf: "WAVEfmt ".utf8)
    var fmtSize = UInt32(16).littleEndian
    var pcm = UInt16(1).littleEndian
    var channels = UInt16(1).littleEndian
    var sampleRate = UInt32(8_000).littleEndian
    var byteRate = UInt32(8_000).littleEndian
    var blockAlign = UInt16(1).littleEndian
    var bitsPerSample = UInt16(8).littleEndian
    var dataSize = UInt32(8_000).littleEndian
    data.append(withUnsafeBytes(of: &fmtSize) { Data($0) })
    data.append(withUnsafeBytes(of: &pcm) { Data($0) })
    data.append(withUnsafeBytes(of: &channels) { Data($0) })
    data.append(withUnsafeBytes(of: &sampleRate) { Data($0) })
    data.append(withUnsafeBytes(of: &byteRate) { Data($0) })
    data.append(withUnsafeBytes(of: &blockAlign) { Data($0) })
    data.append(withUnsafeBytes(of: &bitsPerSample) { Data($0) })
    data.append(contentsOf: "data".utf8)
    data.append(withUnsafeBytes(of: &dataSize) { Data($0) })
    data.append(Data(repeating: 128, count: 8_000))
    return data
  }

  private func makeFixture(
    text: String = "A note staged in an isolated inbox.",
    metadata: [String: String] = [:]
  ) throws -> Fixture {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SharedInboxIsolationTests-\(UUID().uuidString)", isDirectory: true
    )
    let noteID = UUID()
    let entryURL = rootURL.appendingPathComponent("Inbox/\(noteID.uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: entryURL, withIntermediateDirectories: true)
    let manifest: [String: Any] = [
      "version": 1, "kind": "note", "title": "Isolated inbox note", "text": text,
    ].merging(metadata.mapValues { $0 as Any }) { existing, _ in existing }
    try JSONSerialization.data(withJSONObject: manifest).write(
      to: entryURL.appendingPathComponent("manifest.json"), options: .atomic
    )
    let store = Self.makeStore(at: rootURL)
    return Fixture(rootURL: rootURL, entryURL: entryURL, noteID: noteID, store: store)
  }

  static func makeStore(at rootURL: URL) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
      ),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("ManagedAttachments", isDirectory: true)
      ),
      rssReaderFileURL: rootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("Backups", isDirectory: true),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
  }

  private struct Fixture {
    let rootURL: URL
    let entryURL: URL
    let noteID: UUID
    let store: WorkbenchStore

    var manifestURL: URL { entryURL.appendingPathComponent("manifest.json") }
  }
}

final class WorkbenchHeadlessExecutableTests: XCTestCase {
  func testExecutableStreamsRequestsAndPersistsDraftAcrossProcessesWithoutOpeningWorkbench() throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "headless-process-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: root, appVersion: "test")
    let described = try invoke("workspace.describe", root: root)
    let profile = try XCTUnwrap((described["profiles"] as? [[String: Any]])?.first)
    let profileID = try XCTUnwrap(profile["id"] as? String)
    let revision = try XCTUnwrap(described["workspaceRevision"] as? String)
    let draftID = UUID().uuidString
    let created = try invoke(
      "drafts.create", root: root,
      arguments: [
        "draftID": draftID, "profileID": profileID, "title": "Process fixture",
        "slug": "process-fixture", "bodyMarkdown": "Persisted through stdin",
        "expectedWorkspaceRevision": revision,
      ], writes: true)
    let createdArticle = try XCTUnwrap(created["article"] as? [String: Any])
    let updated = try invoke(
      "drafts.update", root: root,
      arguments: [
        "draftID": draftID, "bodyMarkdown": "Updated across another process",
        "expectedRevision": try XCTUnwrap(createdArticle["revision"] as? String),
        "expectedWorkspaceRevision": try XCTUnwrap(created["workspaceRevision"] as? String),
      ], writes: true)
    XCTAssertEqual(updated["published"] as? Bool, false)
    let read = try invoke("articles.get", root: root, arguments: ["draftID": draftID])
    XCTAssertEqual(
      (read["article"] as? [String: Any])?["bodyMarkdown"] as? String,
      "Updated across another process")
    let rss = try invoke("rss.feeds", root: root)
    XCTAssertEqual((rss["feeds"] as? [[String: Any]])?.count, 0)
    let preflight = try invoke("publish.preflight", root: root, arguments: ["draftID": draftID])
    XCTAssertEqual(preflight["scope"] as? String, "local_content")
    XCTAssertTrue((preflight["notChecked"] as? [String])?.contains("site_build") == true)
  }

  private func invoke(
    _ command: String, root: URL, arguments: [String: Any] = [:], writes: Bool = false
  ) throws
    -> [String: Any]
  {
    let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("PersonalSitePublisherMac")
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path), executable.path)
    let outputURL = root.appendingPathComponent("process-output-\(UUID()).json")
    let errorURL = root.appendingPathComponent("process-error-\(UUID()).txt")
    try Data().write(to: outputURL)
    try Data().write(to: errorURL)
    let output = try FileHandle(forWritingTo: outputURL)
    let error = try FileHandle(forWritingTo: errorURL)
    defer {
      try? output.close()
      try? error.close()
    }
    let pipe = Pipe()
    let process = Process()
    process.executableURL = executable
    process.arguments =
      ["--headless", "--data-root", root.path] + (writes ? ["--allow-writes"] : [])
    process.standardInput = pipe
    process.standardOutput = output
    process.standardError = error
    try process.run()
    defer {
      if process.isRunning {
        process.terminate()
        process.waitUntilExit()
      }
    }
    try pipe.fileHandleForWriting.write(
      contentsOf: JSONSerialization.data(withJSONObject: [
        "version": 1, "id": "process", "command": command, "arguments": arguments,
      ]) + Data([0x0A]))
    let first = try waitForResponses(count: 1, at: outputURL, process: process)
    XCTAssertTrue(process.isRunning, "The client keeps stdin open between requests")
    try pipe.fileHandleForWriting.write(
      contentsOf: JSONSerialization.data(withJSONObject: [
        "version": 1, "id": "next-line", "command": "capabilities", "arguments": [:],
      ]) + Data([0x0A]))
    let second = try waitForResponses(count: 2, at: outputURL, process: process)
    XCTAssertEqual(second.last?["id"] as? String, "next-line")
    XCTAssertEqual(second.last?["ok"] as? Bool, true)
    try pipe.fileHandleForWriting.close()
    let deadline = Date().addingTimeInterval(15)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    if process.isRunning {
      process.terminate()
      XCTFail("Headless process did not finish before its deadline")
    }
    process.waitUntilExit()
    let data = try Data(contentsOf: outputURL)
    XCTAssertEqual(process.terminationStatus, 0, String(decoding: data, as: UTF8.self))
    let response = try XCTUnwrap(first.first)
    XCTAssertEqual(response["id"] as? String, "process")
    XCTAssertEqual(response["ok"] as? Bool, true)
    return try XCTUnwrap(response["result"] as? [String: Any])
  }

  private func waitForResponses(count: Int, at url: URL, process: Process) throws -> [[String: Any]]
  {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      let data = try Data(contentsOf: url)
      let lines = data.split(separator: 0x0A)
      if data.last == 0x0A && lines.count >= count {
        return try lines.map {
          try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
      }
      if !process.isRunning { break }
      Thread.sleep(forTimeInterval: 0.01)
    }
    XCTFail("Expected a JSON response before the client closes stdin")
    throw NSError(domain: "WorkbenchHeadlessExecutableTests", code: 1)
  }
}

extension WorkbenchLaunchCoordinatorTests {
  static func makeTwoSiteBrowserLaunchCoordinator(
    root: URL, defaults: UserDefaults
  ) async throws -> (coordinator: WorkbenchLaunchCoordinator, siteBID: UUID) {
    let siteA = SiteProfile(name: "Site A")
    let siteB = SiteProfile(name: "Site B")
    let draftA = ArticleDraft(
      siteProfileID: siteA.id, title: "Secret Title A", bodyMarkdown: "Private body A")
    let draftB = ArticleDraft(siteProfileID: siteB.id, title: "Draft B", bodyMarkdown: "Body B")
    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [siteA, siteB], activeProfileID: siteA.id, drafts: [draftA, draftB],
        releaseRecords: []))

    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("KnowledgeLibrary")),
      rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("ManagedAttachments")),
      workspaceBackupDirectoryURL: root.appendingPathComponent("Backups"),
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults, keyPrefix: "session"))
    await coordinator.start()
    XCTAssertEqual(coordinator.phase, .ready)
    return (coordinator, siteB.id)
  }
}
