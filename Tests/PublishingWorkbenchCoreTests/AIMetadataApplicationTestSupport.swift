import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
func installAIMetadataSuggestionForApplicationTest(
  _ suggestion: AIPublishingMetadataSuggestion, draft: ArticleDraft, store: WorkbenchStore,
  file: StaticString = #filePath, line: UInt = #line
) {
  let generation = store.aiStore.beginAIMetadataSuggestionOperation(for: draft.id)
  XCTAssertTrue(
    store.aiStore.installAIMetadataSuggestion(
      suggestion, for: draft.id, generation: generation), file: file, line: line)
  store.aiStore.finishAIMetadataSuggestionOperation(for: draft.id, generation: generation)
}

@MainActor
final class ReviewedAIMetadataApplicationTests: XCTestCase {
  func testAutomaticPreflightKeepsScopedChecksAndPreviewAfterApplyAndUndo() async throws {
    let (store, _, article, _) = try makeStore()
    store.setSelectedDraftID(article.id)
    store.setAutomaticallyRefreshPreflightOnEdit(true)
    let title = "Reviewed title"
    let proposal = AIPublishingMetadataSuggestion(titles: [title])
    let reviewID = install(proposal, on: article, in: store)
    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
    try await assertAutomaticPreflightKeepsScopedChecks(
      store: store, draftID: article.id, title: title)

    // Undo commits the pending editor body first. Its automatic refresh
    // replaces that ordinary body's queued refresh after invalidating caches.
    let editedBody = "Keep the current body after undo"
    _ = try stageBody(editedBody, on: article, in: store)
    let restored = store.restoreAIMetadataApplication(
      applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID)
    XCTAssertTrue(restored.didRestore)
    XCTAssertEqual(store.draft(for: article.id)?.bodyMarkdown, editedBody)
    try await assertAutomaticPreflightKeepsScopedChecks(
      store: store, draftID: article.id, title: article.title)
  }

  func testBodyEditAfterReviewedMetadataKeepsFullInvalidationAndListNotification() async throws {
    for commitBeforeDebounce in [true, false] {
      let (store, _, article, _) = try makeStore()
      store.setSelectedDraftID(article.id)
      store.setAutomaticallyRefreshPreflightOnEdit(true)
      let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
      let reviewID = install(proposal, on: article, in: store)
      _ = try XCTUnwrap(
        store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
      XCTAssertTrue(store.pendingPreflightDraftListNotifications.contains(article.id))

      let body = "Body changed after applying the title"
      _ = try stageBody(body, on: article, in: store)
      if commitBeforeDebounce {
        store.flushDraftBodyEditorBuffer(for: article.id)
      } else {
        // Leave the new body for the reviewed metadata's preflight to flush.
        store.draftBodyCommitTasks[article.id]?.cancel()
      }
      let healthVersion = store.contentHealthSnapshotVersion
      let listVersion = store.draftList.taskQueueStateVersion
      let debounce = try XCTUnwrap(store.preflightRefreshTask)
      await debounce.value
      await store.preflightRefreshTask?.value

      XCTAssertEqual(store.draft(for: article.id)?.bodyMarkdown, body)
      XCTAssertGreaterThan(
        store.contentHealthSnapshotVersion, healthVersion + (commitBeforeDebounce ? 0 : 1))
      XCTAssertGreaterThan(store.draftList.taskQueueStateVersion, listVersion)
      XCTAssertFalse(store.pendingPreflightDraftListNotifications.contains(article.id))
    }
  }

  func testApplyAndPartialRestoreSurviveReloadAndPreserveOtherWindowBuffer() async throws {
    let (store, persistence, article, other) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(
      titles: ["Reviewed title"], slugs: ["Reviewed Slug.markdown"],
      summary: "Unselected summary", tags: ["Swift, AI, Swift"])
    let reviewID = install(proposal, on: article, in: store)
    store.save()
    store.scheduleAutosave()
    let otherBody = try stageBody("Other window typing", on: other, in: store)

    var approved = proposal
    approved.summary = nil
    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(approved, draft: article, reviewID: reviewID))
    XCTAssertEqual(applied.appliedFields, [.title, .slug, .tags])
    XCTAssertEqual(applied.draft.slug, "reviewed-slug")
    XCTAssertEqual(applied.draft.tags, ["Swift", "AI"])
    XCTAssertEqual(applied.draft.summary, article.summary)
    XCTAssertNil(applied.projectFileSaveState)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: other.id), otherBody)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertEqual(store.aiMetadataSuggestion(for: article.id)?.summary, proposal.summary)
    XCTAssertNil(store.metadataSuggestionForReview(draftID: article.id, reviewID: reviewID))

    var persisted = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(persisted.drafts.first { $0.id == article.id }?.title, "Reviewed title")
    XCTAssertEqual(persisted.aiMetadataApplicationRecords.first?.id, applied.recordID)
    XCTAssertNil(persisted.aiMetadataApplicationRecords.first?.restoredAt)
    XCTAssertEqual(
      persisted.seoSocialPreviewSnapshots.first { $0.draftID == article.id }?.cards.first?.title,
      "Reviewed title")

    var edited = applied.draft
    edited.title = "Author edited later"
    store.updateDraft(edited)
    _ = try stageBody("Article body typed before undo", on: article, in: store)
    let result = store.restoreAIMetadataApplication(
      applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID)
    XCTAssertTrue(result.isCompleted)
    XCTAssertTrue(result.didRestore)
    XCTAssertEqual(result.restoredFields, [.slug, .tags])
    XCTAssertEqual(result.keptFields, [.title])
    XCTAssertEqual(store.draftBodyEditorBuffer(for: other.id), otherBody)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)

    persisted = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    let reloaded = try XCTUnwrap(persisted.drafts.first { $0.id == article.id })
    XCTAssertEqual(reloaded.title, "Author edited later")
    XCTAssertEqual(reloaded.slug, article.slug)
    XCTAssertEqual(reloaded.tags, article.tags)
    XCTAssertEqual(reloaded.bodyMarkdown, "Article body typed before undo")
    XCTAssertEqual(persisted.aiMetadataApplicationRecords.first?.id, applied.recordID)
    XCTAssertEqual(persisted.aiMetadataApplicationRecords.first?.restoredFields, [.slug, .tags])
    XCTAssertNotNil(persisted.aiMetadataApplicationRecords.first?.restoredAt)

    // The superseded autosave and the other editor's later save must use the
    // new candidate as their baseline after the reviewed commit.
    store.flushDraftBodyEditorBuffer(for: other.id)
    await store.waitForPendingSave()
    persisted = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(persisted.aiMetadataApplicationRecords.first?.restoredFields, [.slug, .tags])
    XCTAssertEqual(persisted.drafts.first { $0.id == article.id }?.title, "Author edited later")
    XCTAssertEqual(
      persisted.drafts.first { $0.id == other.id }?.bodyMarkdown, "Other window typing")
  }

  func testReviewRejectsSupersededForeignAndStaleSuggestions() throws {
    let (store, _, article, other) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(titles: ["Shared suggestion"])
    let firstReview = install(proposal, on: article, in: store)
    let review = install(proposal, on: article, in: store)
    _ = install(proposal, on: other, in: store)
    let baseline = try XCTUnwrap(
      store.metadataSuggestionForReview(draftID: article.id, reviewID: review))
    XCTAssertEqual(baseline.suggestion, proposal)
    XCTAssertEqual(baseline.draft.title, article.title)
    XCTAssertNil(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: firstReview))
    XCTAssertNil(store.applyReviewedAIMetadataSuggestion(proposal, draft: other, reviewID: review))
    XCTAssertNil(
      store.applyReviewedAIMetadataSuggestion(
        AIPublishingMetadataSuggestion(titles: ["Unretained title"]), draft: article,
        reviewID: review))

    let staged = try stageBody("Changed after review", on: article, in: store)
    XCTAssertNil(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: review))
    XCTAssertEqual(store.draftBodyEditorBuffer(for: article.id), staged)
    XCTAssertEqual(store.draft(for: article.id)?.title, article.title)
    XCTAssertTrue(store.aiMetadataApplicationRecords.isEmpty)
  }

  func testRestoreRequiresRecordArticleAndSiteOwnership() throws {
    let (store, _, article, other) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
    let reviewID = install(proposal, on: article, in: store)
    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: other.id, siteProfileID: article.siteProfileID
      ).isCompleted)
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: other.siteProfileID
      ).isCompleted)

    var moved = applied.draft
    moved.assignToSite(other.siteProfileID)
    store.updateDraft(moved)
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)

    store.publishingStore.drafts.removeAll { $0.id == article.id }
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)
    XCTAssertNil(store.draft(for: article.id))
    XCTAssertEqual(store.draft(for: other.id)?.title, other.title)
    XCTAssertNil(store.aiMetadataApplicationRecords.first?.restoredAt)
  }

  func testRestoreRejectsSiteAndGeneralScopeTransfersWithUnchangedIdentity() throws {
    let (store, persistence, article, other) = try makeStore()
    var general = other
    general.assignToGeneralDraft(editingProfileID: other.siteProfileID)
    store.updateDraft(general)

    let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
    let siteReview = install(proposal, on: article, in: store)
    let siteApplication = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(
        proposal, draft: article, reviewID: siteReview))
    let generalReview = install(proposal, on: general, in: store)
    let generalApplication = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(
        proposal, draft: general, reviewID: generalReview))
    let lastSave = store.persistenceStore.successfulSaveSequence

    var movedToGeneral = siteApplication.draft
    movedToGeneral.assignToGeneralDraft(editingProfileID: article.siteProfileID)
    store.updateDraft(movedToGeneral)
    var movedToSite = generalApplication.draft
    movedToSite.assignToSite(other.siteProfileID)
    store.updateDraft(movedToSite)
    XCTAssertEqual(movedToGeneral.siteProfileID, article.siteProfileID)
    XCTAssertEqual(movedToSite.siteProfileID, other.siteProfileID)

    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        siteApplication.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        generalApplication.recordID, draftID: other.id, siteProfileID: other.siteProfileID
      ).isCompleted)
    XCTAssertEqual(store.draft(for: article.id)?.title, "Reviewed title")
    XCTAssertEqual(store.draft(for: other.id)?.title, "Reviewed title")
    XCTAssertEqual(store.persistenceStore.successfulSaveSequence, lastSave)
    let disk = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(disk.aiMetadataApplicationRecords.count, 2)
    XCTAssertTrue(disk.aiMetadataApplicationRecords.allSatisfy { $0.restoredAt == nil })
    XCTAssertEqual(
      disk.aiMetadataApplicationRecords.first { $0.id == siteApplication.recordID }?.draftScope,
      .site(article.siteProfileID))
    XCTAssertEqual(
      disk.aiMetadataApplicationRecords.first { $0.id == generalApplication.recordID }?.draftScope,
      .general)
  }

  func testFailedApplyAndRestoreAreRetryableAndKeepBothEditorBodies() async throws {
    let (store, persistence, article, other) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
    let reviewID = install(proposal, on: article, in: store)
    var otherEdited = try XCTUnwrap(store.draft(for: other.id))
    otherEdited.summary = "A pending metadata autosave from another window"
    store.updateDraft(otherEdited)
    let otherBody = try stageBody("Untouched window draft", on: other, in: store)
    try withBlockedPersistence(persistence) {
      XCTAssertNil(
        store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
      XCTAssertEqual(store.draft(for: article.id)?.title, article.title)
      XCTAssertTrue(store.aiMetadataApplicationRecords.isEmpty)
      XCTAssertEqual(store.draftBodyEditorBuffer(for: other.id), otherBody)
      XCTAssertNotNil(store.metadataSuggestionForReview(draftID: article.id, reviewID: reviewID))
      XCTAssertNotNil(store.lastSaveError)
    }
    await store.waitForPendingSave()
    var disk = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(disk.drafts.first { $0.id == other.id }?.summary, otherEdited.summary)
    XCTAssertEqual(disk.drafts.first { $0.id == article.id }?.title, article.title)
    XCTAssertTrue(disk.aiMetadataApplicationRecords.isEmpty)

    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
    let secondOtherBody = try stageBody("More writing in the other window", on: other, in: store)
    _ = try stageBody("Keep the typing after a failed write", on: article, in: store)
    try withBlockedPersistence(persistence) {
      let result = store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID)
      XCTAssertFalse(result.isCompleted)
      XCTAssertFalse(result.didRestore)
      XCTAssertNil(store.aiMetadataApplicationRecords.first?.restoredAt)
      XCTAssertEqual(store.draft(for: article.id)?.title, "Reviewed title")
      XCTAssertEqual(
        store.draftBodyEditorBuffer(for: article.id).bodyMarkdown,
        "Keep the typing after a failed write")
      XCTAssertEqual(store.draftBodyEditorBuffer(for: other.id), secondOtherBody)
      XCTAssertTrue(store.hasUnsavedChanges)
    }
    disk = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(disk.drafts.first { $0.id == article.id }?.title, "Reviewed title")
    XCTAssertNil(disk.aiMetadataApplicationRecords.first?.restoredAt)
    await store.waitForPendingSave()
    disk = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(
      disk.drafts.first { $0.id == article.id }?.bodyMarkdown,
      "Keep the typing after a failed write")
    XCTAssertEqual(disk.drafts.first { $0.id == article.id }?.title, "Reviewed title")
    XCTAssertNil(disk.aiMetadataApplicationRecords.first?.restoredAt)

    let retried = store.restoreAIMetadataApplication(
      applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID)
    XCTAssertTrue(retried.didRestore)
    XCTAssertEqual(store.draft(for: article.id)?.title, article.title)
    let retriedDisk = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(
      retriedDisk.drafts.first { $0.id == article.id }?.bodyMarkdown,
      "Keep the typing after a failed write")
  }

  func testRecoveryProtectionRejectsApplyAndRestoreWithoutMutatingSnapshot() throws {
    let (store, persistence, article, other) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
    let reviewID = install(proposal, on: article, in: store)
    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
    let otherReview = install(proposal, on: other, in: store)
    store.persistenceStore.protectWritesForUnrecoverableSnapshot(message: "Recovery fixture")
    let originalBytes = try Data(contentsOf: persistence.fileURL)

    XCTAssertNil(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: other, reviewID: otherReview))
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)
    XCTAssertEqual(store.draft(for: article.id)?.title, "Reviewed title")
    XCTAssertEqual(store.draft(for: other.id)?.title, other.title)
    XCTAssertNil(store.aiMetadataApplicationRecords.first?.restoredAt)
    XCTAssertEqual(try Data(contentsOf: persistence.fileURL), originalBytes)
  }

  func testAllConflictUndoIsRecordedAndCannotUndoLaterIdenticalValue() throws {
    let (store, persistence, article, _) = try makeStore()
    let proposal = AIPublishingMetadataSuggestion(titles: ["Reviewed title"])
    let reviewID = install(proposal, on: article, in: store)
    let applied = try XCTUnwrap(
      store.applyReviewedAIMetadataSuggestion(proposal, draft: article, reviewID: reviewID))
    var edited = applied.draft
    edited.title = "Author edit"
    store.updateDraft(edited)

    let result = store.restoreAIMetadataApplication(
      applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID)
    XCTAssertTrue(result.isCompleted)
    XCTAssertFalse(result.didRestore)
    XCTAssertEqual(result.keptFields, [.title])
    XCTAssertEqual(store.draft(for: article.id)?.title, "Author edit")
    let persisted = try XCTUnwrap(WorkbenchPersistence(fileURL: persistence.fileURL).load())
    XCTAssertEqual(persisted.aiMetadataApplicationRecords.first?.restoredFields, [])
    XCTAssertNotNil(persisted.aiMetadataApplicationRecords.first?.restoredAt)
    store.updateDraft(applied.draft)
    XCTAssertFalse(
      store.restoreAIMetadataApplication(
        applied.recordID, draftID: article.id, siteProfileID: article.siteProfileID
      ).isCompleted)
    XCTAssertEqual(store.draft(for: article.id)?.title, "Reviewed title")
  }

  func testLegacyRecordDecodesWithoutUndoKeys() throws {
    let legacy = AIPublishingMetadataApplicationRecord(
      siteProfileID: UUID(), draftID: UUID(), draftTitle: "Legacy", fields: [.title],
      previousTitle: "Before", newTitle: "Legacy")
    let data = try JSONEncoder.workbench.encode(legacy)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertNil(json["draftScope"])
    XCTAssertNil(json["restoredAt"])
    XCTAssertNil(json["restoredFields"])
    let decoded = try JSONDecoder.workbench.decode(
      AIPublishingMetadataApplicationRecord.self, from: data)
    XCTAssertEqual(decoded.id, legacy.id)
    XCTAssertEqual(decoded.previousTitle, "Before")
    XCTAssertNil(decoded.draftScope)
    XCTAssertNil(decoded.restoredAt)
    XCTAssertNil(decoded.restoredFields)
  }

  private func assertAutomaticPreflightKeepsScopedChecks(
    store: WorkbenchStore, draftID: UUID, title: String
  ) async throws {
    let debounce = try XCTUnwrap(store.preflightRefreshTask)
    let healthVersion = store.contentHealthSnapshotVersion
    let listVersion = store.draftList.taskQueueStateVersion
    let previousIssues = [
      PreflightIssue(severity: .warning, title: "Previous selection", message: "Out of date")
    ]
    store.publishingStore.preflightIssues = previousIssues
    let preflight = await store.runPreflight(for: draftID)
    let checked = try XCTUnwrap(preflight)
    let preview = await store.refreshPublishPreview(for: draftID)
    let previewed = try XCTUnwrap(preview)
    XCTAssertEqual(previewed.publishPackage.title, title)

    await debounce.value
    await store.preflightRefreshTask?.value

    XCTAssertEqual(store.contentHealthSnapshotVersion, healthVersion)
    XCTAssertEqual(store.cachedPreflightResult(for: draftID), checked)
    XCTAssertEqual(store.cachedPublishPreview(for: draftID), previewed)
    XCTAssertEqual(store.preflightIssues, checked.issues)
    XCTAssertNotEqual(store.preflightIssues, previousIssues)
    XCTAssertGreaterThan(store.draftList.taskQueueStateVersion, listVersion)
    XCTAssertFalse(store.pendingPreflightDraftListNotifications.contains(draftID))
  }

  private func makeStore() throws -> (
    WorkbenchStore, WorkbenchPersistence, ArticleDraft, ArticleDraft
  ) {
    let url = try TestWorkbenchFactory.temporaryPersistenceURL(prefix: "ReviewedAIMetadata")
    addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let firstSite = SiteProfile.defaultProfile
    var secondSite = SiteProfile.defaultProfile
    secondSite.id = UUID()
    secondSite.name = "Second site"
    let article = ArticleDraft(
      siteProfileID: firstSite.id, title: "Original title", slug: "original-slug",
      tags: ["Original tag"], summary: "Original summary", bodyMarkdown: "Original body")
    let other = ArticleDraft(
      siteProfileID: secondSite.id, title: "Other article", slug: "other-article",
      bodyMarkdown: "Other body")
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [firstSite, secondSite], activeProfileID: firstSite.id, drafts: [article, other],
        releaseRecords: []))
    let store = WorkbenchStore(
      persistence: persistence, safeMode: true, knowledgeStartsAutomaticServices: false,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    return (store, persistence, article, other)
  }

  private func install(
    _ proposal: AIPublishingMetadataSuggestion, on article: ArticleDraft, in store: WorkbenchStore
  ) -> UUID {
    let reviewID = UUID()
    let generation = store.aiStore.beginAIMetadataSuggestionOperation(for: article.id)
    XCTAssertTrue(
      store.aiStore.installAIMetadataSuggestion(
        proposal, for: article.id, generation: generation, reviewID: reviewID))
    store.aiStore.finishAIMetadataSuggestionOperation(for: article.id, generation: generation)
    return reviewID
  }

  private func stageBody(
    _ body: String, on article: ArticleDraft, in store: WorkbenchStore
  ) throws -> DraftBodyEditorBuffer {
    let staged = try XCTUnwrap(
      store.stageDraftBody(
        body, for: article.id, baseRevision: store.draftBodyEditorBuffer(for: article.id).revision))
    XCTAssertTrue(staged.wasAccepted)
    XCTAssertTrue(staged.buffer.isDirty)
    return staged.buffer
  }

  private func withBlockedPersistence(_ persistence: WorkbenchPersistence, perform: () -> Void)
    throws
  {
    let lockURL = persistence.fileURL.deletingPathExtension().appendingPathExtension("store.lock")
    try FileManager.default.removeItem(at: lockURL)
    try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: lockURL) }
    perform()
  }
}
