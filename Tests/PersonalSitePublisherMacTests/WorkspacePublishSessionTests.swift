import AppKit
import Combine
import PublishingGitCore
import PublishingKnowledgeCore
import PublishingTestSupport
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class WorkspacePublishSessionTests: XCTestCase {
  func testPublishChecklistOpensBrokenLinkReviewForTheCurrentDraft() async throws {
    try XCTSkipUnless(AXIsProcessTrusted(), "Hosted review requires Accessibility authorization")
    let root = TestTemporaryDirectory.rootURL.appendingPathComponent("BrokenLinks-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workspace.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("notes")),
      knowledgeStartsAutomaticServices: false,
      rssReaderFileURL: root.appendingPathComponent("rss.sqlite"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Review links", bodyMarkdown: "Plain text")
    store.setDrafts([draft])
    let ui = EditorAccessibilityFixture(
      PublishChecklistView(publishingFacade: store.publishing, store: store, draftID: draft.id))
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "publish-checklist-broken-link-review") != nil }
    try ui.press(identifier: "publish-checklist-broken-link-review")
    try await ui.wait {
      ui.elements(includePopovers: true).contains {
        $0.accessibilityLabel() == "当前没有可修复的失效内链。"
          || $0.accessibilityValue() as? String == "当前没有可修复的失效内链。"
      }
    }
    await store.waitForPendingSave()
  }

  private func makePublishStore() -> WorkbenchStore {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("publish-preparation-\(UUID().uuidString)")
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
    }
    return WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workspace.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: directory.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      rssReaderFileURL: directory.appendingPathComponent("rss.sqlite"),
      workspaceBackupDirectoryURL: directory.appendingPathComponent("backups"),
      keychainTokenStore: KeychainTokenStore(
        service: "publish-preparation-\(UUID().uuidString)", accountPrefix: "test", inMemory: true),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
  }

  func testGitOutcomeOffersPushRetryOnlyForAnUnverifiedLocalCommit() throws {
    let store = makePublishStore()
    func outcome() -> WorkspacePublishSession.Outcome {
      WorkspacePublishSession.storeOutcome(store, fallback: "Unknown status")
    }
    XCTAssertFalse(outcome().offersPushRetry)
    store.setGitActionFailure(RepositoryGitExecutionPolicyError.hookFailed("hook", "private text"))
    XCTAssertEqual(outcome().diagnosis, .fixHook)
    XCTAssertFalse(try XCTUnwrap(outcome().diagnosis).recoveryAdvice.contains("private text"))
    XCTAssertFalse(outcome().offersPushRetry)
    store.setGitActionFailure(RepositoryWorktreePublishError.snapshotDrift)
    XCTAssertEqual(outcome().diagnosis, .refreshReview)
    XCTAssertFalse(outcome().offersPushRetry)
    store.setGitActionMessage("No commit was made", status: .warning)
    XCTAssertFalse(outcome().offersPushRetry)
    store.setGitActionFailure(
      RepositoryWorktreePublishError.commitSucceededButPushFailed(
        commitSHA: "abc123", message: "Unconfirmed"), status: .warning)
    XCTAssertEqual(outcome().diagnosis, .verifyPush)
    XCTAssertTrue(outcome().offersPushRetry)
    store.publishingStore.setPublishingActionMessage(
      "A different workflow", status: .failure, diagnosis: .verifyPush)
    XCTAssertFalse(outcome().offersPushRetry)
    store.setGitActionMessage("Done", status: .success)
    XCTAssertNil(outcome().diagnosis)
    XCTAssertFalse(outcome().offersPushRetry)
  }

  func testPreparationFailureDoesNotOfferPushRetry() {
    let store = makePublishStore()
    let error = RepositoryWorktreePublishError.sitePreflightFailed("Build failed")
    let message = error.localizedDescription
    store.setGitActionFailure(error)

    let result = WorkspacePublishSession.result(
      .unavailable(message: message), target: .all, title: "Site", clearedDraftFlag: false,
      store: store)
    guard case .outcome(let outcome) = result else { return XCTFail("Expected an outcome") }
    XCTAssertEqual(outcome.status, .failure)
    XCTAssertFalse(outcome.offersPushRetry)
    XCTAssertEqual(outcome.message, message)
    XCTAssertEqual(outcome.diagnosis, .fixPreflight)

    let unrelated = WorkspacePublishSession.result(
      .unavailable(message: "Another operation"), target: .all, title: "Site",
      clearedDraftFlag: false, store: store)
    guard case .outcome(let other) = unrelated else { return XCTFail("Expected an outcome") }
    XCTAssertNil(other.diagnosis)
    store.setGitActionMessage("Done", status: .success)
    XCTAssertNil(store.publishDrawerFeedback?.diagnosis)
  }

  func testReviewIsDeliveredAndDiscardingItReturnsToIdle() async {
    let session = WorkspacePublishSession()
    let context = context(draftID: UUID())
    var discarded = 0
    XCTAssertTrue(
      session.prepare(
        .article(context.draftID!), context: context, currentContext: { context },
        operation: { .review(self.review(.article(context.draftID!))) },
        onDiscard: { discarded += 1 }))
    XCTAssertTrue(session.isBusy)
    await session.waitUntilIdle()
    XCTAssertNotNil(session.pendingReview)
    XCTAssertTrue(session.presentsSheet)
    XCTAssertEqual(discarded, 0, "A delivered review keeps its temporary draft change")
    XCTAssertFalse(session.isBusy)
  }

  func testBlockersAndOutcomesUndoTemporaryChanges() async {
    let session = WorkspacePublishSession()
    let draftID = UUID()
    let context = context(draftID: draftID)
    var discarded = 0
    session.prepare(
      .article(draftID), context: context, currentContext: { context },
      operation: {
        .blockers(.init(draftID: draftID, title: "Article", issues: []))
      },
      onDiscard: { discarded += 1 })
    await session.waitUntilIdle()
    XCTAssertNotNil(session.pendingBlockers)
    XCTAssertEqual(discarded, 1)

    session.pendingBlockers = nil
    session.prepare(
      .all, context: context, currentContext: { context },
      operation: {
        .outcome(
          .init(message: "Nothing", status: .information, recordID: nil, offersPushRetry: false))
      },
      onDiscard: { discarded += 1 })
    await session.waitUntilIdle()
    XCTAssertEqual(session.outcome?.message, "Nothing")
    XCTAssertEqual(discarded, 2)
  }

  func testSwitchingArticleDiscardsArticlePreparationButNotSiteWidePreparation() async {
    let draftID = UUID()
    let window = WorkspaceWindowSession(
      windowID: UUID(), selectedSection: .writing, selectedDraftID: draftID)
    let profiles = CurrentValueSubject<UUID, Never>(UUID())
    let session = WorkspacePublishSession()
    session.observeWindow(window, profileChanges: profiles.eraseToAnyPublisher())
    let articleContext = WorkspacePublishSession.Context(
      windowID: window.windowID, profileID: profiles.value, draftID: draftID)
    let currentArticle: @MainActor () -> WorkspacePublishSession.Context? = {
      guard window.selectedDraftID == draftID else { return nil }
      return articleContext
    }
    let gate = SuspendedOperation()
    var discarded = 0
    session.prepare(
      .article(draftID), context: articleContext, currentContext: currentArticle,
      operation: {
        await gate.run()
        return .review(self.review(.article(draftID)))
      },
      onDiscard: { discarded += 1 })
    await gate.waitUntilStarted()
    window.selectDraft(UUID()) { _ in }
    XCTAssertFalse(session.isBusy)
    gate.resume()
    for _ in 0..<20 { await Task.yield() }
    XCTAssertNil(session.pendingReview)
    XCTAssertEqual(discarded, 1)

    let siteContext = WorkspacePublishSession.Context(
      windowID: window.windowID, profileID: profiles.value, draftID: nil)
    let siteGate = SuspendedOperation()
    session.prepare(
      .all, context: siteContext, currentContext: { siteContext },
      operation: {
        await siteGate.run()
        return .review(self.review(.all))
      })
    await siteGate.waitUntilStarted()
    window.selectDraft(UUID()) { _ in }
    XCTAssertTrue(session.isBusy, "Publishing everything does not depend on the shown article")
    siteGate.resume()
    await session.waitUntilIdle()
    XCTAssertEqual(session.pendingReview?.target, .all)
  }

  func testSiteSwitchCancelsPreparationAndAllowsANewOne() async {
    let window = WorkspaceWindowSession(windowID: UUID(), selectedSection: .writing)
    let profiles = CurrentValueSubject<UUID, Never>(UUID())
    let session = WorkspacePublishSession()
    session.observeWindow(window, profileChanges: profiles.eraseToAnyPublisher())
    let initialProfile = profiles.value
    let current: @MainActor () -> WorkspacePublishSession.Context? = {
      .init(windowID: window.windowID, profileID: profiles.value, draftID: nil)
    }
    let context = current()!
    let old = SuspendedOperation()
    var deliveries = 0
    session.prepare(
      .all, context: context, currentContext: current,
      operation: {
        await old.run()
        deliveries += 1
        return .review(self.review(.all))
      })
    await old.waitUntilStarted()
    profiles.send(UUID())
    profiles.send(initialProfile)
    XCTAssertFalse(session.isBusy)
    XCTAssertTrue(
      session.prepare(
        .all, context: context, currentContext: current,
        operation: { .review(self.review(.all)) }))
    await session.waitUntilIdle()
    old.resume()
    for _ in 0..<20 { await Task.yield() }
    XCTAssertNotNil(session.pendingReview)
    XCTAssertEqual(deliveries, 1, "The old operation finished but could not replace the new review")
  }

  func testConfirmedPublishFinishesAndReportsEvenAfterCancel() async throws {
    let session = WorkspacePublishSession()
    let context = context(draftID: nil)
    session.prepare(
      .all, context: context, currentContext: { context },
      operation: { .review(self.review(.all)) })
    await session.waitUntilIdle()
    let review = try XCTUnwrap(session.pendingReview)
    let gate = SuspendedOperation()
    XCTAssertTrue(
      session.publish(review: review) {
        await gate.run()
        return .init(message: "Pushed", status: .success, recordID: UUID(), offersPushRetry: false)
      })
    await gate.waitUntilStarted()
    XCTAssertTrue(session.isPublishing)
    session.cancel()
    XCTAssertTrue(session.isPublishing, "A running commit and push is never interrupted")
    XCTAssertNotNil(session.pendingReview)
    gate.resume()
    await session.waitUntilIdle()
    XCTAssertNil(session.pendingReview)
    XCTAssertEqual(session.outcome?.message, "Pushed")
    XCTAssertTrue(session.presentsSheet)
  }

  func testTerminationCoordinatorTracksActivePublishCancelsPreparationAndGuardsSecondaryEditors()
    async throws
  {
    let coordinator = WorkspaceTerminationCoordinator.shared
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "termination-coordinator-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    do {
      let preparingSession = WorkspacePublishSession()
      let activeSession = WorkspacePublishSession()
      let context = context(draftID: nil)
      let gate = SuspendedOperation()

      XCTAssertTrue(
        preparingSession.prepare(
          .all, context: context, currentContext: { context },
          operation: { .review(self.review(.all)) }))
      await preparingSession.waitUntilIdle()
      XCTAssertNotNil(preparingSession.pendingReview)

      XCTAssertTrue(
        activeSession.prepare(
          .all, context: context, currentContext: { context },
          operation: { .review(self.review(.all)) }))
      await activeSession.waitUntilIdle()
      let review = try XCTUnwrap(activeSession.pendingReview)
      XCTAssertTrue(
        activeSession.publish(review: review) {
          await gate.run()
          return .init(message: "Done", status: .success, recordID: UUID(), offersPushRetry: false)
        })
      await gate.waitUntilStarted()

      XCTAssertTrue(coordinator.hasActivePublish)
      coordinator.cancelUnconfirmedPublishWork()
      XCTAssertNil(preparingSession.pendingReview)
      XCTAssertTrue(activeSession.isPublishing)

      gate.resume()
      await activeSession.waitUntilIdle()
    }
    XCTAssertFalse(coordinator.hasActivePublish)

    let pageFile = tempDir.appendingPathComponent("content/about.md")
    try FileManager.default.createDirectory(
      at: pageFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("# About\n".utf8).write(to: pageFile)
    let pageModel = JinfangSitePagesEditorModel(
      repositoryRoot: tempDir,
      configuration: .init(contentRoot: "content")
    )
    pageModel.start()
    defer { pageModel.stop() }
    if let first = pageModel.pages.first {
      pageModel.open(first)
      pageModel.updateSource("# About\n\nUpdated body\n")
      XCTAssertTrue(pageModel.hasUnsavedChanges)
      XCTAssertTrue(coordinator.prepareSecondaryEditorsForTermination())
      XCTAssertFalse(pageModel.hasUnsavedChanges)
      XCTAssertTrue(try String(contentsOf: pageFile, encoding: .utf8).contains("Updated body"))
    } else {
      XCTFail("Expected discovered site page")
    }

    var discarded = false
    let gallerySession = JinfangGalleryEditorSession(
      snapshot: .init(
        draftID: UUID(),
        title: "Gallery",
        bodyMarkdown: "![a](/images/a.png)\n![b](/images/b.png)\n",
        bodyRevision: 1,
        editorMetadataRevision: 1
      ),
      originalAttachments: [],
      repositoryRootURL: tempDir,
      sourcePath: "content/posts/a.md",
      publicRoute: "/posts/a/",
      importAttachment: { _, _ in fatalError("unused") },
      validateAttachments: { _, _ in },
      pathConflictError: { _ in CocoaError(.fileWriteUnknown) },
      discardAttachments: { _ in discarded = true },
      applyChanges: { _, _, _ in false }
    )
    gallerySession.move(try XCTUnwrap(gallerySession.images.first?.id), by: 1)
    XCTAssertTrue(gallerySession.hasChanges)
    XCTAssertFalse(coordinator.prepareSecondaryEditorsForTermination())
    coordinator.discardSecondaryEditorsOnConfirmedQuit()
    XCTAssertTrue(discarded)
  }

  func testCancellationBeforeSchedulingDoesNotStartPreparationOrRepair() async {
    let session = WorkspacePublishSession()
    let context = context(draftID: nil)
    let repairID = UUID()
    var operations = 0
    XCTAssertTrue(
      session.prepare(
        .all, context: context, currentContext: { context },
        operation: {
          operations += 1
          return .review(self.review(.all))
        }))
    XCTAssertTrue(
      session.refreshChecks(
        context: context, repairID: repairID, currentContext: { context },
        currentRepairID: { repairID },
        operation: { _ in
          operations += 1
          return true
        }, onResult: { XCTFail("Cancelled repair") }))
    session.cancel()
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(operations, 0)
    XCTAssertFalse(session.isBusy)
    XCTAssertFalse(session.isRefreshingChecks)
  }

  func testRepairReplacementDuringPreflightSkipsPreviewAndCompletion() async {
    let session = WorkspacePublishSession()
    let context = context(draftID: UUID())
    let repairID = UUID()
    var currentRepairID = repairID
    let preflight = SuspendedOperation()
    var previewStarted = false
    XCTAssertTrue(
      session.refreshChecks(
        context: context, repairID: repairID, currentContext: { context },
        currentRepairID: { currentRepairID },
        operation: { isCurrent in
          await preflight.run()
          guard isCurrent() else { return false }
          previewStarted = true
          return true
        },
        onResult: { XCTFail("Replaced repair cannot reopen the checklist") }))
    await preflight.waitUntilStarted()
    currentRepairID = UUID()
    preflight.resume()
    await session.waitUntilIdle()
    XCTAssertFalse(previewStarted)
    XCTAssertFalse(session.isRefreshingChecks)
  }

  func testFailedRepairRefreshDoesNotDeliverSuccess() async {
    let session = WorkspacePublishSession()
    let context = context(draftID: UUID())
    let repairID = UUID()
    XCTAssertTrue(
      session.refreshChecks(
        context: context, repairID: repairID, currentContext: { context },
        currentRepairID: { repairID }, operation: { _ in false },
        onResult: { XCTFail("Failed refresh cannot reopen the checklist as refreshed") }))
    await session.waitUntilIdle()
    XCTAssertFalse(session.isRefreshingChecks)
  }

  func testArticleSwitchCancelsConsentBeforeFinalPublicationBuild() async throws {
    let draftID = UUID()
    let window = WorkspaceWindowSession(
      windowID: UUID(), selectedSection: .writing, selectedDraftID: draftID)
    let session = WorkspacePublishSession()
    session.observeWindow(window)
    let context = WorkspacePublishSession.Context(
      windowID: window.windowID, profileID: UUID(), draftID: draftID)
    session.prepare(
      .article(draftID), context: context, currentContext: { context },
      operation: {
        .review(self.review(.article(draftID)))
      })
    await session.waitUntilIdle()
    let review = try XCTUnwrap(session.pendingReview)
    let request = RepositoryPublishBuildAuthorizationRequest(
      id: UUID(), profileID: context.profileID,
      repositoryPath: "/synthetic/site", siteKind: .quartz, commands: ["synthetic build"],
      fingerprint: "synthetic")
    var granted = false
    session.publish(review: review) {
      granted = await session.requestBuildAuthorization(request) != nil
      return .init(
        message: "Cancelled", status: .information, recordID: nil, offersPushRetry: false)
    }
    for _ in 0..<20 where session.pendingBuildAuthorization == nil { await Task.yield() }
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    XCTAssertTrue(session.isPublishing)
    window.selectDraft(UUID()) { _ in }
    session.finishBuildAuthorization(request, allow: true)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertFalse(granted)
    XCTAssertNil(session.pendingBuildAuthorization)
    XCTAssertNil(session.pendingReview)
    XCTAssertFalse(session.isBusy)
  }

  func testProfileRoundTripRejectsPendingPreparationConsent() async {
    let window = WorkspaceWindowSession(windowID: UUID(), selectedSection: .writing)
    let original = UUID()
    let profiles = CurrentValueSubject<UUID, Never>(original)
    let session = WorkspacePublishSession()
    session.observeWindow(window, profileChanges: profiles.eraseToAnyPublisher())
    let context = WorkspacePublishSession.Context(
      windowID: window.windowID, profileID: original, draftID: nil)
    let request = RepositoryPublishBuildAuthorizationRequest(
      id: UUID(), profileID: original,
      repositoryPath: "/synthetic/site", siteKind: .quartz, commands: ["synthetic build"],
      fingerprint: "synthetic")
    var granted = false
    session.prepare(
      .all, context: context, currentContext: { context },
      operation: {
        granted = await session.requestBuildAuthorization(request) != nil
        return .review(self.review(.all))
      })
    for _ in 0..<20 where session.pendingBuildAuthorization == nil { await Task.yield() }
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    profiles.send(UUID())
    profiles.send(original)
    session.finishBuildAuthorization(request, allow: true)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertFalse(granted)
    XCTAssertNil(session.pendingBuildAuthorization)
    XCTAssertNil(session.pendingReview)
    XCTAssertFalse(session.isBusy)
  }

  private func context(draftID: UUID?) -> WorkspacePublishSession.Context {
    .init(windowID: UUID(), profileID: UUID(), draftID: draftID)
  }

  private func review(_ target: WorkspacePublishSession.Target) -> WorkspacePublishSession.Review {
    let snapshot = RepositoryWorktreePublishSnapshot(
      repositoryRoot: "/tmp/site", gitCommonDirectory: "/tmp/site/.git", branch: "main",
      headSHA: "a", originURL: "origin", remoteBranchSHA: "a", statusFingerprint: "",
      entries: [RepositoryWorktreePublishEntry(kind: .modified, status: " M", path: "a.md")])
    return .init(
      target: target, title: "Title",
      confirmation: RepositoryWorktreePublishConfirmation(
        snapshot: snapshot, commitMessage: "Publish",
        pathScope: target == .all ? nil : ["a.md"]),
      clearedDraftFlag: false)
  }
}

/// Finishes only when resumed, even if its caller was cancelled, like a late
/// Git or provider callback.
@MainActor
private final class SuspendedOperation {
  private var continuation: CheckedContinuation<Void, Never>?
  private var startWaiters: [CheckedContinuation<Void, Never>] = []
  private var started = false

  func run() async {
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      started = true
      for waiter in startWaiters { waiter.resume() }
      startWaiters.removeAll()
    }
  }

  func waitUntilStarted() async {
    guard !started else { return }
    await withCheckedContinuation { startWaiters.append($0) }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
final class RepositoryPublishBuildConsentTests: XCTestCase {
  func testExplicitApprovalCompletesOnlyTheDisplayedRequest() async {
    let session = WorkspacePublishSession()
    let request = makeRequest()
    let task = Task { await session.requestBuildAuthorization(request) }
    await Task.yield()
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    XCTAssertTrue(session.presentsSheet)
    session.finishBuildAuthorization(makeRequest(), allow: true)
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    session.finishBuildAuthorization(request, allow: true)
    let grant = await task.value
    XCTAssertNotNil(grant)
    XCTAssertNil(session.pendingBuildAuthorization)
    session.finishBuildAuthorization(request, allow: true)
    XCTAssertNil(session.pendingBuildAuthorization)
  }

  func testCancellationAndLateApprovalCannotAuthorizeNewGeneration() async {
    let session = WorkspacePublishSession()
    let old = makeRequest()
    let oldTask = Task { await session.requestBuildAuthorization(old) }
    await Task.yield()
    XCTAssertEqual(session.pendingBuildAuthorization, old)
    session.cancel()
    session.finishBuildAuthorization(old, allow: true)
    let cancelled = await oldTask.value
    XCTAssertNil(cancelled)
    let current = makeRequest()
    let currentTask = Task { await session.requestBuildAuthorization(current) }
    await Task.yield()
    session.finishBuildAuthorization(old, allow: true)
    XCTAssertEqual(session.pendingBuildAuthorization, current)
    session.finishBuildAuthorization(current, allow: false)
    let declined = await currentTask.value
    XCTAssertNil(declined)
  }

  func testTaskCancellationRejectsEvenAnApprovalRacingTheCancelHandler() async {
    let session = WorkspacePublishSession()
    let request = makeRequest()
    let task = Task { await session.requestBuildAuthorization(request) }
    await Task.yield()
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    task.cancel()
    session.finishBuildAuthorization(request, allow: true)
    let result = await task.value
    XCTAssertNil(result)
    XCTAssertNil(session.pendingBuildAuthorization)
  }

  func testConcurrentRequestCannotReplacePendingContinuation() async {
    let session = WorkspacePublishSession()
    let request = makeRequest()
    let first = Task { await session.requestBuildAuthorization(request) }
    await Task.yield()
    let rejected = await session.requestBuildAuthorization(makeRequest())
    XCTAssertNil(rejected)
    XCTAssertEqual(session.pendingBuildAuthorization, request)
    session.finishBuildAuthorization(request, allow: false)
    let result = await first.value
    XCTAssertNil(result)
  }

  private func makeRequest() -> RepositoryPublishBuildAuthorizationRequest {
    RepositoryPublishBuildAuthorizationRequest(
      id: UUID(), profileID: UUID(),
      repositoryPath: "/synthetic/site", siteKind: .quartz,
      commands: ["/synthetic/node <source>/quartz/bootstrap-cli.mjs build"],
      fingerprint: "synthetic")
  }
}
