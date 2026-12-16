import Combine
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class DraftScopedPreflightSchedulingTests: XCTestCase {
  func testPassiveListChecksWaitThroughAnEditingCommitOnlyForTheAffectedList() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftListCheckIdle")
    let draft = makeDraft(profile: store.activeProfile, title: "A", slug: "a", body: "正文")
    store.setDrafts([draft])
    let ids = [draft.id]
    XCTAssertNil(store.draftListCheckDeadline(for: ids))
    let edit = try XCTUnwrap(
      store.stageDraftBody("正文🚀", for: draft.id, baseRevision: 0, notifyEditorObservers: false))
    let time = try XCTUnwrap(store.publishingStore.documentSession.lastLiveBodyEdit?.time)
    let deadline = try XCTUnwrap(store.draftListCheckDeadline(for: ids, now: time))
    XCTAssertEqual(deadline - time, .milliseconds(240))
    XCTAssertNil(store.draftListCheckDeadline(for: [UUID()], now: time))
    store.flushDraftBodyEditorBuffer(for: draft.id)
    XCTAssertFalse(store.draftBodyEditorBuffer(for: draft.id).isDirty)
    XCTAssertEqual(store.draftListCheckDeadline(for: ids, now: time), deadline)
    XCTAssertNil(store.draftListCheckDeadline(for: ids, now: deadline))
    let external = try XCTUnwrap(
      store.stageDraftBody("外部修改", for: draft.id, baseRevision: edit.buffer.revision))
    XCTAssertTrue(external.wasAccepted)
    XCTAssertNil(store.draftListCheckDeadline(for: ids, now: time))
  }

  func testLiveEditsInvalidateImmediatelyAndPublishFirstAndLatestRevision() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "LiveEditPresentation")
    let draft = makeDraft(profile: store.activeProfile, title: "A", slug: "a", body: "初稿")
    store.setDrafts([draft])
    let initial = try XCTUnwrap(store.draftPreflightRefreshIdentity(for: draft.id))
    let session = store.publishingStore.publishSession
    try await Task.sleep(for: .milliseconds(20))
    var displayed: [UInt64] = []
    let subscription = session.draftPublishStatusDidChange.sink {
      displayed.append(store.draftBodyEditorBuffer(for: draft.id).revision)
    }
    defer { subscription.cancel() }
    for revision in UInt64(1)...4 {
      let result = try XCTUnwrap(
        store.stageDraftBody(
          "初稿\(revision)", for: draft.id, baseRevision: revision - 1,
          notifyEditorObservers: false))
      XCTAssertTrue(result.wasAccepted)
      XCTAssertEqual(
        store.draftPreflightRefreshIdentity(for: draft.id)?.draftInputGeneration,
        initial.draftInputGeneration + revision)
      try await Task.sleep(for: .milliseconds(10))
      XCTAssertEqual(displayed, [1])
    }
    for _ in 0..<60 where displayed.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(displayed, [1, 4])
    XCTAssertTrue(store.draftBodyEditorBuffer(for: draft.id).isDirty)
  }

  func testSwitchingDraftOrReceivingExternalChangeSupersedesDeferredStatus() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "LiveEditSwitch")
    let session = store.publishingStore.publishSession
    try await Task.sleep(for: .milliseconds(20))
    var count = 0
    let subscription = session.draftPublishStatusDidChange.sink { count += 1 }
    defer { subscription.cancel() }
    let first = UUID()
    let second = UUID()
    for (id, expected) in [(first, 1), (first, 1), (second, 2), (second, 2), (nil, 3)] {
      session.invalidateDraftPreflightInputs(liveDraftID: id)
      try await Task.sleep(for: .milliseconds(10))
      XCTAssertEqual(count, expected)
    }
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(count, 3)
  }

  func testRunPreflightOnlyFlushesTheSelectedDraftBuffer() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftScopedPreflightSelected")
    let profile = store.activeProfile
    let firstDraft = makeDraft(
      profile: profile,
      title: "A draft",
      slug: "a-draft",
      body: "原始 A"
    )
    let secondDraft = makeDraft(
      profile: profile,
      title: "B draft",
      slug: "b-draft",
      body: "原始 B"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)

    let firstStage = try XCTUnwrap(
      store.stageDraftBody("已修改 A", for: firstDraft.id, baseRevision: 0)
    )
    let secondStage = try XCTUnwrap(
      store.stageDraftBody("已修改 B", for: secondDraft.id, baseRevision: 0)
    )
    XCTAssertTrue(firstStage.buffer.isDirty)
    XCTAssertTrue(secondStage.buffer.isDirty)

    store.runPreflight()

    XCTAssertFalse(store.draftBodyEditorBuffer(for: firstDraft.id).isDirty)
    XCTAssertTrue(store.draftBodyEditorBuffer(for: secondDraft.id).isDirty)
    XCTAssertEqual(
      store.drafts.first(where: { $0.id == firstDraft.id })?.bodyMarkdown,
      "已修改 A"
    )
    XCTAssertEqual(
      store.drafts.first(where: { $0.id == secondDraft.id })?.bodyMarkdown,
      "原始 B"
    )
  }

  func testDelayedRefreshForOldSelectionCannotOverwriteNewSelection() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftScopedPreflightSelection")
    let profile = store.activeProfile
    let firstDraft = makeDraft(
      profile: profile,
      title: "A draft",
      slug: "a-draft",
      body: "A"
    )
    let secondDraft = makeDraft(
      profile: profile,
      title: "B draft",
      slug: "b-draft",
      body: "B"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)
    store.preflightRefreshTask?.cancel()
    store.preflightRefreshTask = nil

    let sentinel = PreflightIssue(
      severity: .warning,
      title: "B 当前检查",
      message: "旧 A 请求不得覆盖这个结果。"
    )
    store.setPreflightIssues([sentinel])
    store.schedulePreflightRefresh(for: firstDraft.id)

    try await Task.sleep(nanoseconds: 100_000_000)
    store.setSelectedDraftID(secondDraft.id)
    try await Task.sleep(nanoseconds: 750_000_000)

    XCTAssertEqual(store.selectedDraftID, secondDraft.id)
    XCTAssertEqual(store.preflightIssues, [sentinel])
  }

  func testNoArgumentRunPreflightAndWaitStillRefreshesCurrentDraft() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftScopedPreflightCurrent")
    let profile = store.activeProfile
    let firstDraft = makeDraft(
      profile: profile,
      title: "A draft",
      slug: "a-draft",
      body: "A"
    )
    let secondDraft = makeDraft(
      profile: profile,
      title: "B draft",
      slug: "b-draft",
      body: "原始 B"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(secondDraft.id)
    _ = try XCTUnwrap(
      store.stageDraftBody("已修改 B", for: secondDraft.id, baseRevision: 0)
    )

    await store.runPreflightAndWait()

    XCTAssertEqual(
      store.drafts.first(where: { $0.id == secondDraft.id })?.bodyMarkdown,
      "已修改 B"
    )
    XCTAssertNil(store.preflightRefreshTask)
  }

  private func makeDraft(
    profile: SiteProfile,
    title: String,
    slug: String,
    body: String
  ) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: profile.id,
      title: title,
      slug: slug,
      bodyMarkdown: body
    )
  }
}
