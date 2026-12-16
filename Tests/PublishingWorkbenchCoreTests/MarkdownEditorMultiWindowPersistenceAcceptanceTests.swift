import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

struct WritingIntegrityFixture: Decodable {
  let stagedPath: String
  let stagedBody: String
  let edits: [String]

  static func load() throws -> Self {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Fixtures/writing-integrity.json")
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }
}

@MainActor
final class MarkdownEditorMultiWindowPersistenceAcceptanceTests: XCTestCase {
  func testSharedLiteralEditsPersistAcrossReloadWithoutConflictCopies() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    let count = store.drafts.count
    var previous = draft.bodyMarkdown
    for body in try WritingIntegrityFixture.load().edits {
      let buffer = store.draftBodyEditorBuffer(for: draft.id)
      let staged = try XCTUnwrap(
        store.stageDraftBody(
          body, for: draft.id, baseRevision: buffer.revision, replacingBaseBody: previous,
          preserveRejectedBody: true))
      XCTAssertTrue(staged.wasAccepted)
      XCTAssertNil(staged.conflictRecovery)
      XCTAssertTrue(store.saveDraftImmediately(draftID: draft.id))
      let reopened = fixture.makeStore()
      let saved = try XCTUnwrap(reopened.draft(for: draft.id))
      XCTAssertTrue(saved.bodyMarkdown.utf8.elementsEqual(body.utf8))
      XCTAssertEqual(reopened.drafts.count, count)
      previous = body
    }
  }

  func testLiveBufferRejectsCanonicallyEquivalentButByteDistinctBaseAtCurrentRevision() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    let prefix = String(repeating: "段落🌲\r\n", count: 5_000)
    let current = prefix + "é e\u{301}"
    let stale = prefix + "e\u{301} é"
    XCTAssertEqual(current, stale)
    XCTAssertEqual(current.utf8.count, stale.utf8.count)
    let staged = try XCTUnwrap(
      store.stageDraftBody(current, for: draft.id, baseRevision: 0, preserveRejectedBody: true))
    let copy = String(decoding: Array(current.utf8), as: UTF8.self)
    let echo = try XCTUnwrap(
      store.stageDraftBody(
        copy, for: draft.id, baseRevision: staged.buffer.revision, replacingBaseBody: copy,
        preserveRejectedBody: true))
    XCTAssertTrue(echo.wasAccepted)
    XCTAssertEqual(echo.buffer.revision, staged.buffer.revision)
    let conflict = try XCTUnwrap(
      store.stageDraftBody(
        stale + "!", for: draft.id, baseRevision: staged.buffer.revision,
        replacingBaseBody: stale, preserveRejectedBody: true))
    XCTAssertFalse(conflict.wasAccepted)
    XCTAssertNotNil(conflict.conflictRecovery)
    let retained = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    XCTAssertTrue(retained.utf8.elementsEqual(current.utf8))
  }

  func testMetadataFromAnotherWindowKeepsCommittedBodyAndWordCountAcrossReload() async throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    var titleWindow = try XCTUnwrap(store.selectedDraft)
    let id = titleWindow.id
    let body = "第一窗口的新正文 🧑🏽‍💻\r\nCafe\u{301}\n"
    let original = store.draftBodyEditorBuffer(for: id)
    let staged = try XCTUnwrap(store.stageDraftBody(body, for: id, baseRevision: original.revision))
    XCTAssertTrue(staged.wasAccepted)
    store.flushDraftBodyEditorBuffer(for: id)
    await store.waitForPendingDraftWordCountRefreshes()
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let committed = try XCTUnwrap(store.draft(for: id))
    XCTAssertEqual(committed.editorMetadataRevision, titleWindow.editorMetadataRevision)
    XCTAssertFalse(committed.wordCountNeedsRefresh)
    XCTAssertGreaterThan(committed.wordCount, 0)
    let clean = store.draftBodyEditorBuffer(for: id)
    XCTAssertFalse(clean.isDirty)

    // Body timestamps can coincide. The binding's purpose determines what it owns.
    titleWindow.updatedAt = committed.updatedAt
    titleWindow.title = "另一窗口只改标题"
    titleWindow.tags = ["writing"]
    XCTAssertTrue(store.updateDraftMetadataFromEditor(titleWindow))
    let combined = try XCTUnwrap(store.draft(for: id))
    XCTAssertEqual(Array(combined.bodyMarkdown.utf8), Array(body.utf8))
    XCTAssertEqual(combined.wordCount, committed.wordCount)
    XCTAssertFalse(combined.wordCountNeedsRefresh)
    XCTAssertEqual(combined.writingActivity, committed.writingActivity)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: id), clean)
    XCTAssertTrue(store.flushPendingChanges())
    let reopened = fixture.makeStore()
    let saved = try XCTUnwrap(reopened.draft(for: id))
    XCTAssertEqual(Array(saved.bodyMarkdown.utf8), Array(body.utf8))
    XCTAssertEqual(saved.title, titleWindow.title)
    XCTAssertEqual(saved.tags, titleWindow.tags)
    XCTAssertEqual(saved.wordCount, committed.wordCount)
  }

  func testMetadataMergeKeepsPendingInputAndRejectsStaleMetadataOrDeletedDraft() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    var edit = try XCTUnwrap(store.selectedDraft)
    var stale = edit
    let buffer = store.draftBodyEditorBuffer(for: edit.id)
    let accepted = try XCTUnwrap(
      store.stageDraftBody("尚未自动保存", for: edit.id, baseRevision: buffer.revision))
    let recovery = try XCTUnwrap(store.draftRecoveryRecords[edit.id])
    edit.summary = "有效的摘要"
    XCTAssertTrue(store.updateDraftMetadataFromEditor(edit))
    XCTAssertEqual(store.draftBodyEditorBuffer(for: edit.id), accepted.buffer)
    XCTAssertEqual(store.draftRecoveryRecords[edit.id], recovery)
    stale.summary = "陈旧的摘要"
    XCTAssertFalse(store.updateDraftMetadataFromEditor(stale))
    XCTAssertEqual(store.draft(for: edit.id)?.summary, edit.summary)
    XCTAssertEqual(store.draft(for: edit.id)?.bodyMarkdown, accepted.buffer.bodyMarkdown)
    XCTAssertTrue(store.flushPendingChanges())
    let saved = try XCTUnwrap(fixture.makeStore().draft(for: edit.id))
    XCTAssertEqual(saved.bodyMarkdown, accepted.buffer.bodyMarkdown)
    XCTAssertEqual(saved.summary, edit.summary)
    store.deleteDraft(id: edit.id)
    XCTAssertFalse(store.updateDraftMetadataFromEditor(saved))
    XCTAssertNil(store.draft(for: edit.id))
  }

  func testStaleWindowWritesFlushAndReloadLatestBodyMetadataAndSessionState() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "MarkdownEditorMultiWindowPersistence"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let initialDraft = try XCTUnwrap(store.selectedDraft)
    let firstWindowDraft = initialDraft
    let staleWindowDraft = initialDraft
    let initialBuffer = store.draftBodyEditorBuffer(for: initialDraft.id)
    let latestBody = "主窗口的最新正文，包含中文与 Markdown。"
    let staleBody = "陈旧窗口不应覆盖的正文。"

    let firstBodyWrite = try XCTUnwrap(
      store.stageDraftBody(
        latestBody,
        for: initialDraft.id,
        baseRevision: initialBuffer.revision
      )
    )
    let staleBodyWrite = try XCTUnwrap(
      store.stageDraftBody(
        staleBody,
        for: initialDraft.id,
        baseRevision: initialBuffer.revision
      )
    )

    XCTAssertTrue(firstBodyWrite.wasAccepted)
    XCTAssertFalse(staleBodyWrite.wasAccepted)
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: initialDraft.id).bodyMarkdown,
      latestBody
    )

    var latestMetadata = firstWindowDraft
    latestMetadata.title = "主窗口的最新标题"
    latestMetadata.summary = "主窗口的最新摘要"
    XCTAssertTrue(store.updateDraftFromEditor(latestMetadata))

    var staleMetadata = staleWindowDraft
    staleMetadata.title = "陈旧窗口的标题"
    staleMetadata.summary = "陈旧窗口的摘要"
    XCTAssertFalse(store.updateDraftFromEditor(staleMetadata))

    let currentDraftBeforeFlush = try XCTUnwrap(
      store.drafts.first(where: { $0.id == initialDraft.id })
    )
    XCTAssertEqual(currentDraftBeforeFlush.title, latestMetadata.title)
    XCTAssertEqual(currentDraftBeforeFlush.summary, latestMetadata.summary)

    let sessionState = MarkdownEditorSessionState(
      selectedRange: NSRange(location: 3, length: 7),
      editorScrollProgress: 0.42,
      isFindReplacePresented: true,
      findQuery: "最新正文",
      replacementText: "替换内容",
      isFindCaseSensitive: true,
      isFindWholeWord: true,
      isFindRegularExpression: false
    )
    store.updateMarkdownEditorSessionState(
      sessionState,
      for: initialDraft.id,
      bodyUTF16Count: latestBody.utf16.count
    )

    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertTrue(store.flushPendingChanges())

    let reloadedStore = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let restoredDraft = try XCTUnwrap(
      reloadedStore.drafts.first(where: { $0.id == initialDraft.id })
    )

    XCTAssertEqual(restoredDraft.bodyMarkdown, latestBody)
    XCTAssertEqual(restoredDraft.title, latestMetadata.title)
    XCTAssertEqual(restoredDraft.summary, latestMetadata.summary)
    XCTAssertEqual(
      reloadedStore.markdownEditorSessionState(for: initialDraft.id),
      sessionState
    )
  }
}

extension MarkdownEditorMultiWindowPersistenceAcceptanceTests {
  func testConflictPersistsBothBodiesAcrossReloadAndLaterSaveWithoutChangingFocus() async throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    store.save()
    await store.waitForPendingSave()
    let selectedSection = store.selectedSection
    let acceptedBody = "获胜正文 📝\r\n精确保留 e\u{301} \n"
    let rejectedBody = "另一窗口 🧑🏽‍💻\r\n尚未采用的正文 e\u{301} \n"
    let accepted = try XCTUnwrap(
      store.stageDraftBody(
        acceptedBody, for: source.id, baseRevision: 0))
    let existingRecovery = store.draftRecoveryRecords[source.id]
    let rejected = try XCTUnwrap(
      store.stageDraftBody(
        rejectedBody, for: source.id, baseRevision: 0,
        replacingBaseBody: source.bodyMarkdown, preserveRejectedBody: true))
    let recovery = try XCTUnwrap(rejected.conflictRecovery)
    XCTAssertFalse(rejected.wasAccepted)
    XCTAssertTrue(recovery.isPersisted)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: source.id), accepted.buffer)
    XCTAssertEqual(store.draftRecoveryRecords[source.id], existingRecovery)
    XCTAssertEqual(store.selectedDraftID, source.id)
    XCTAssertEqual(store.selectedSection, selectedSection)
    let copy = try XCTUnwrap(store.draft(for: recovery.draftID))
    XCTAssertTrue(copy.isGeneralDraft)
    XCTAssertNil(copy.repositoryBinding)
    XCTAssertNil(copy.repositoryPath)
    XCTAssertEqual(copy.rejectedBodyRecoverySourceDraftID, source.id)
    XCTAssertTrue(copy.title.contains("未采用修改恢复副本"))
    XCTAssertTrue(store.siteDraftFileSaveStates.isEmpty)

    // Snapshot freezing remains correct even before the debounced body commit.
    let checkpoint = store.persistenceStore.persistence.snapshotInput(from: store)
    XCTAssertEqual(checkpoint.drafts.first { $0.id == source.id }?.bodyMarkdown, acceptedBody)
    try assertBodies(
      fixture.makeStore(), sourceID: source.id, recoveryID: recovery.draftID,
      acceptedBody: acceptedBody, rejectedBody: rejectedBody)

    store.save()
    await store.waitForPendingSave()
    try assertBodies(
      fixture.makeStore(), sourceID: source.id, recoveryID: recovery.draftID,
      acceptedBody: acceptedBody, rejectedBody: rejectedBody)
  }

  func testRepeatedCallbacksAndRestartDoNotDuplicateOrOverwriteRecoveryCopies() async throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    let first = try XCTUnwrap(
      store.stageDraftBody(
        "Rejected é", for: source.id, baseRevision: 0, preserveRejectedBody: true)?.conflictRecovery
    )
    let repeated = try XCTUnwrap(
      store.stageDraftBody(
        "Rejected é", for: source.id, baseRevision: 0, preserveRejectedBody: true)?.conflictRecovery
    )
    XCTAssertEqual(first.draftID, repeated.draftID)
    let repeatedWithUpdatedRevision = try XCTUnwrap(
      store.stageDraftBody(
        "Rejected é", for: source.id, baseRevision: 1,
        replacingBaseBody: source.bodyMarkdown, preserveRejectedBody: true))
    XCTAssertFalse(repeatedWithUpdatedRevision.wasAccepted)
    XCTAssertEqual(repeatedWithUpdatedRevision.conflictRecovery?.draftID, first.draftID)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: source.id).bodyMarkdown, "Accepted")
    let distinctUnicode = try XCTUnwrap(
      store.stageDraftBody(
        "Rejected e\u{301}", for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    XCTAssertNotEqual(first.draftID, distinctUnicode.draftID)
    XCTAssertEqual(
      store.drafts.filter { $0.rejectedBodyRecoverySourceDraftID == source.id }.count, 2)

    let reloaded = fixture.makeStore()
    let repeatedAfterRestart = try XCTUnwrap(
      reloaded.preserveRejectedDraftBody("Rejected é", for: source.id))
    XCTAssertEqual(repeatedAfterRestart.draftID, first.draftID)
    var editedCopy = try XCTUnwrap(reloaded.draft(for: first.draftID))
    editedCopy.bodyMarkdown = "Manually edited recovery"
    reloaded.updateDraft(editedCopy)
    let afterManualEdit = try XCTUnwrap(
      reloaded.preserveRejectedDraftBody("Rejected é", for: source.id))
    XCTAssertNotEqual(afterManualEdit.draftID, first.draftID)
    XCTAssertEqual(reloaded.draft(for: first.draftID)?.bodyMarkdown, "Manually edited recovery")
    XCTAssertEqual(
      reloaded.drafts.filter { $0.rejectedBodyRecoverySourceDraftID == source.id }.count, 3)
    await reloaded.waitForPendingSave()
  }

  func testEmptyAndOversizeConflictsSurviveReloadWithoutTruncation() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    let empty = try XCTUnwrap(
      store.stageDraftBody(
        "", for: source.id, baseRevision: 0, preserveRejectedBody: true)?.conflictRecovery)
    let largeBody = String(repeating: "正文 📝 e\u{301}\r\n", count: 100_000)
    XCTAssertGreaterThan(largeBody.utf8.count, 1_024 * 1_024)
    let large = try XCTUnwrap(
      store.stageDraftBody(
        largeBody, for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    XCTAssertTrue(empty.isPersisted)
    XCTAssertTrue(large.isPersisted)
    let reloaded = fixture.makeStore()
    XCTAssertEqual(reloaded.draft(for: empty.draftID)?.bodyMarkdown, "")
    XCTAssertEqual(
      Array(try XCTUnwrap(reloaded.draft(for: large.draftID)).bodyMarkdown.utf8),
      Array(largeBody.utf8))
    XCTAssertEqual(reloaded.draft(for: source.id)?.bodyMarkdown, "Accepted")
  }

  func testDirtyRecoveryCopyAndRetryPreserveOriginalInputInFreshCopies() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    let first = try XCTUnwrap(
      store.stageDraftBody(
        "Original rejected", for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    _ = store.stageDraftBody("Recovery edit in flight", for: first.draftID, baseRevision: 0)
    let repeated = try XCTUnwrap(
      store.stageDraftBody(
        "Original rejected", for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    XCTAssertNotEqual(first.draftID, repeated.draftID)
    _ = store.stageDraftBody("Second recovery edit", for: repeated.draftID, baseRevision: 0)
    let retry = try XCTUnwrap(
      store.retryRejectedDraftBodyRecoverySave(
        draftID: repeated.draftID, expectedBodyMarkdown: "Original rejected"))
    XCTAssertTrue(retry.isPersisted)
    XCTAssertNotEqual(repeated.draftID, retry.draftID)
    let reloaded = fixture.makeStore()
    XCTAssertEqual(reloaded.draft(for: first.draftID)?.bodyMarkdown, "Recovery edit in flight")
    XCTAssertEqual(reloaded.draft(for: repeated.draftID)?.bodyMarkdown, "Second recovery edit")
    XCTAssertEqual(reloaded.draft(for: retry.draftID)?.bodyMarkdown, "Original rejected")
    XCTAssertEqual(reloaded.draft(for: source.id)?.bodyMarkdown, "Accepted")
  }

  func testFailedWriteKeepsVisibleCopyAndRetryPersistsBothBodiesWithoutDuplicates() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    try FileManager.default.createDirectory(
      at: fixture.persistence.fileURL,
      withIntermediateDirectories: true)
    let rejected = try XCTUnwrap(
      store.stageDraftBody(
        "Must survive failure", for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    XCTAssertFalse(rejected.isPersisted)
    XCTAssertNotNil(store.lastSaveError)
    XCTAssertEqual(store.draft(for: rejected.draftID)?.bodyMarkdown, "Must survive failure")
    XCTAssertEqual(store.selectedDraftID, source.id)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: source.id).bodyMarkdown, "Accepted")
    try FileManager.default.removeItem(at: fixture.persistence.fileURL)
    XCTAssertEqual(
      store.retryRejectedDraftBodyRecoverySave(
        draftID: rejected.draftID, expectedBodyMarkdown: "Must survive failure")?.isPersisted, true)
    XCTAssertNil(store.lastSaveError)
    XCTAssertEqual(
      store.drafts.filter { $0.rejectedBodyRecoverySourceDraftID == source.id }.count, 1)
    try assertBodies(
      fixture.makeStore(), sourceID: source.id, recoveryID: rejected.draftID,
      acceptedBody: "Accepted", rejectedBody: "Must survive failure")
  }

  func testOrdinaryStaleCommandDoesNotCreateRecoveryAndLegacyDraftDecodes() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let source = try XCTUnwrap(store.selectedDraft)
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    let rejected = try XCTUnwrap(
      store.stageDraftBody("Stale command", for: source.id, baseRevision: 0))
    XCTAssertFalse(rejected.wasAccepted)
    XCTAssertNil(rejected.conflictRecovery)
    XCTAssertFalse(store.drafts.contains { $0.rejectedBodyRecoverySourceDraftID != nil })
    let legacy = try JSONDecoder().decode(ArticleDraft.self, from: JSONEncoder().encode(source))
    XCTAssertNil(legacy.rejectedBodyRecoverySourceDraftID)
  }

  func testRecoveryCopyKeepsPrivacyAndAttachmentReferencesButClearsActivityAndProvenance() throws {
    let fixture = try RejectedBodyRecoveryFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    var source = try XCTUnwrap(store.selectedDraft)
    source.visibility = .private
    source.recordProjectFile(
      profile: store.activeProfile, repositoryPath: "posts/synthetic.md",
      renderedContentDigest: "synthetic-digest")
    source.attachments = [
      DraftAttachment(
        originalFilename: "synthetic.png",
        relativePublishPath: "images/synthetic.png", repositoryPath: "static/images/synthetic.png")
    ]
    source.writingActivity = [.init(dayKey: "2026-11-18", netWritingUnits: 5, bodySaveCount: 1)]
    source.workspaceExchangeMetadata = .init(targetWordCount: 200)
    source.publishReminderAt = Date()
    source.softwareGuideID = "synthetic-guide"
    source.softwareGuideTemplateVersion = 1
    let index = try XCTUnwrap(store.publishingStore.drafts.firstIndex { $0.id == source.id })
    store.publishingStore.drafts[index] = source
    _ = store.stageDraftBody("Accepted", for: source.id, baseRevision: 0)
    let conflict = try XCTUnwrap(
      store.stageDraftBody(
        "Rejected ![image](images/synthetic.png)", for: source.id, baseRevision: 0,
        preserveRejectedBody: true)?.conflictRecovery)
    let copy = try XCTUnwrap(store.draft(for: conflict.draftID))
    XCTAssertTrue(conflict.isPersisted)
    XCTAssertEqual(copy.visibility, .private)
    XCTAssertTrue(copy.isGeneralDraft)
    XCTAssertEqual(copy.attachments, source.attachments)
    XCTAssertNil(copy.repositoryBinding)
    XCTAssertNil(copy.repositoryPath)
    XCTAssertNil(copy.writingActivity)
    XCTAssertNil(copy.workspaceExchangeMetadata)
    XCTAssertNil(copy.publishReminderAt)
    XCTAssertNil(copy.softwareGuideID)
    XCTAssertNil(copy.softwareGuideTemplateVersion)
    XCTAssertNil(copy.translationLink)
    XCTAssertEqual(store.draft(for: source.id), source)
    XCTAssertTrue(store.siteDraftFileSaveStates.isEmpty)
  }

  private func assertBodies(
    _ store: WorkbenchStore, sourceID: UUID, recoveryID: UUID,
    acceptedBody: String, rejectedBody: String
  ) throws {
    XCTAssertEqual(
      Array(try XCTUnwrap(store.draft(for: sourceID)).bodyMarkdown.utf8),
      Array(acceptedBody.utf8))
    XCTAssertEqual(
      Array(try XCTUnwrap(store.draft(for: recoveryID)).bodyMarkdown.utf8),
      Array(rejectedBody.utf8))
  }
}

@MainActor
private struct RejectedBodyRecoveryFixture {
  let root: URL
  let persistence: WorkbenchPersistence
  let defaults: UserDefaults
  let suiteName = "RejectedBodyRecovery.\(UUID().uuidString)"

  init() throws {
    root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "RejectedBodyRecovery")
    persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  func makeStore() -> WorkbenchStore {
    WorkbenchStore(
      persistence: persistence, safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" })
  }

  func remove() {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: root)
  }
}
