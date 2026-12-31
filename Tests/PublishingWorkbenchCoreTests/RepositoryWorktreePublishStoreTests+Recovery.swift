import Foundation
import XCTest

@testable import PublishingWorkbenchCore

extension RepositoryWorktreePublishStoreTests {
  func testFormalDraftReviewKeepsProjectAndRestartSnapshotAsDraftUntilConfirmation() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let before = try Data(contentsOf: fixture.articleURL)
    let review = try await formalDraftReview(fixture, id: id)
    XCTAssertNotNil(review.draftPromotion)
    XCTAssertEqual(review.articleVerificationTarget?.draftID, id)
    XCTAssertEqual(review.snapshot.paths, ["content/posts/article.md"])
    XCTAssertNil(review.fileReviews.first?.notice)
    XCTAssertTrue(review.fileReviews.first?.patch.contains("false") == true)
    XCTAssertFalse(review.safetyReport.diagnostics.contains { $0.code == .draftSourcePublication })
    XCTAssertEqual(store.draft(for: id)?.articleState, .draft)
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), before)
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let snapshot = try WorkbenchPersistence(fileURL: fixture.persistenceURL).load()
    XCTAssertEqual(snapshot?.drafts.first { $0.id == id }?.articleState, .draft)
    XCTAssertTrue(try git(["status", "--porcelain"], at: fixture.worktreeURL).isEmpty)

    let result = await store.publishRepositoryWorktree(review)
    XCTAssertEqual(result?.pushed, true, store.publishActionMessage ?? "")
    XCTAssertEqual(store.draft(for: id)?.draft, false)
    XCTAssertEqual(
      try git(["rev-parse", "HEAD:content/posts/article.md"], at: fixture.worktreeURL)
        .trimmedForPublishing, review.snapshot.entries.first?.blobOID)
  }

  func testFormalDraftPublishRejectsSwitchedBranchWithoutPromotingOrWriting() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let head = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    let before = try Data(contentsOf: fixture.articleURL)
    let review = try await formalDraftReview(fixture, id: id)
    XCTAssertNotNil(review.draftPromotion)
    try git(["switch", "-c", "other-work"], at: fixture.worktreeURL)

    let result = await store.publishRepositoryWorktree(review)
    XCTAssertNil(result)
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktreeURL), head)
    XCTAssertEqual(
      try git(["branch", "--show-current"], at: fixture.worktreeURL)
        .trimmedForPublishing, "other-work")
    XCTAssertEqual(store.draft(for: id)?.articleState, .draft)
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), before)
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let snapshot = try WorkbenchPersistence(fileURL: fixture.persistenceURL).load()
    XCTAssertEqual(snapshot?.drafts.first { $0.id == id }?.articleState, .draft)
  }

  func testFormalDraftReviewDoesNotOverwriteConcurrentEditorOrExternalChanges() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let head = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    let first = try await formalDraftReview(fixture, id: id)
    var edited = try XCTUnwrap(store.draft(for: id))
    edited.bodyMarkdown = "另一窗口保存的新正文。"
    store.updateDraft(edited)
    await store.waitForPendingSiteDraftFileWrites()
    let staleResult = await store.publishRepositoryWorktree(first)
    XCTAssertNil(staleResult)
    XCTAssertEqual(store.draft(for: id)?.articleState, .draft)
    XCTAssertEqual(store.draft(for: id)?.bodyMarkdown, edited.bodyMarkdown)

    let next = try await formalDraftReview(fixture, id: id)
    let external = "外部编辑器修改，禁止覆盖。\n"
    try external.write(to: fixture.articleURL, atomically: true, encoding: .utf8)
    let changedResult = await store.publishRepositoryWorktree(next)
    XCTAssertNil(changedResult)
    let fresh = await store.prepareArticleRepositoryPublish(draftID: id, publishAsReady: true)
    guard case .unavailable = fresh else { return XCTFail("Expected an external edit conflict") }
    XCTAssertEqual(store.draft(for: id)?.articleState, .draft)
    XCTAssertEqual(try String(contentsOf: fixture.articleURL, encoding: .utf8), external)
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktreeURL), head)
  }

  func testFormalDraftReceiptFailureRestoresPromotedFileAndRestartState() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let before = try Data(contentsOf: fixture.articleURL)
    let review = try await formalDraftReview(fixture, id: id)
    // The receipt is saved after the temporary commit, before updating HEAD.
    let blocked = store.worktreePushRecoveryStore.directoryURL
    try FileManager.default.createDirectory(
      at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("occupied".utf8).write(to: blocked)
    let result = await store.publishRepositoryWorktree(review)
    XCTAssertNil(result)
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertEqual(
      store.draft(for: id)?.articleState, .draft, store.publishActionMessage ?? "No failure detail")
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), before)
    XCTAssertEqual(
      try git(["rev-parse", "HEAD"], at: fixture.worktreeURL).trimmedForPublishing,
      review.snapshot.headSHA)
    XCTAssertTrue(try git(["status", "--porcelain"], at: fixture.worktreeURL).isEmpty)
    let snapshot = try WorkbenchPersistence(fileURL: fixture.persistenceURL).load()
    XCTAssertEqual(snapshot?.drafts.first { $0.id == id }?.articleState, .draft)
  }

  func testFormalDraftReceiptFailurePreservesOriginalLineEndingsAndDiskBinding() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    await store.waitForPendingSiteDraftFileWrites()
    let rendered = try String(contentsOf: fixture.articleURL, encoding: .utf8)
    let original = rendered.replacingOccurrences(of: "\n", with: "\r\n")
    let originalDigest = ArticleDraft.repositoryDocumentDigest(original)
    XCTAssertNotEqual(originalDigest, ArticleDraft.repositoryDocumentDigest(rendered))
    try original.write(to: fixture.articleURL, atomically: true, encoding: .utf8)
    let imported = LocalContentImportService(isContentIndexEnabled: false).importDraft(
      document: original, rootURL: fixture.worktreeURL,
      repositoryPath: "content/posts/article.md", profile: fixture.profile)
    let draft = try XCTUnwrap(imported.importedDrafts.first)
    XCTAssertNotNil(draft.importedFrontMatter)
    XCTAssertEqual(draft.repositoryBinding?.projectFileContentDigest, originalDigest)
    store.setDrafts([draft])
    XCTAssertTrue(store.focusDraft(draft.id, section: .writing))
    let review = try await formalDraftReview(fixture, id: draft.id)
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), Data(original.utf8))
    let blocked = store.worktreePushRecoveryStore.directoryURL
    try FileManager.default.createDirectory(
      at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("occupied".utf8).write(to: blocked)
    let result = await store.publishRepositoryWorktree(review)
    XCTAssertNil(result)
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), Data(original.utf8))
    let snapshot = try XCTUnwrap(WorkbenchPersistence(fileURL: fixture.persistenceURL).load())
    let saved = try XCTUnwrap(snapshot.drafts.first { $0.id == draft.id })
    XCTAssertEqual(saved.articleState, .draft)
    XCTAssertEqual(saved.repositoryBinding?.projectFileContentDigest, originalDigest)
    XCTAssertEqual(
      saved.repositoryBinding?.projectFileRenderedContentDigest,
      saved.renderedRepositoryContentDigest(profile: fixture.profile))
  }

  func testFormalDraftRejectsChangedPushDestinationBeforePromotion() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let original = try Data(contentsOf: fixture.articleURL)
    let review = try await formalDraftReview(fixture, id: id)
    let other = fixture.baseURL.appendingPathComponent("unreviewed.git")
    try git(["remote", "set-url", "--push", "origin", other.path], at: fixture.worktreeURL)
    let result = await store.publishRepositoryWorktree(review)
    XCTAssertNil(result)
    XCTAssertEqual(store.draft(for: id)?.articleState, .draft)
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), original)
    XCTAssertTrue(try git(["status", "--porcelain"], at: fixture.worktreeURL).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
  }

  func testFormalDraftUndoHonorsNewEditorTextAndExternalContent() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let review = try await formalDraftReview(fixture, id: id)
    let promotion = try XCTUnwrap(review.draftPromotion)
    let ready = try XCTUnwrap(store.applyConfirmedDraftPromotion(promotion))
    let expected = try Data(contentsOf: fixture.articleURL)
    let service = RepositoryWorktreePublishService()
    let unchanged = await Task.detached {
      service.canUndoPromotion(for: review.snapshot)
    }.value
    XCTAssertTrue(unchanged)
    let external = Data("Other editor changed the file.".utf8)
    try external.write(to: fixture.articleURL, options: .atomic)
    XCTAssertFalse(store.undoDraftPromotion(promotion, ifUnchanged: ready))
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), external)
    try expected.write(to: fixture.articleURL, options: .atomic)
    let revision = store.draftBodyEditorBuffer(for: id).revision
    XCTAssertEqual(
      store.replaceDraftBody("New edit", for: id, expectedRevision: revision)?.wasAccepted, true)
    XCTAssertFalse(store.undoDraftPromotion(promotion, ifUnchanged: ready))
    XCTAssertEqual(store.draftBodyEditorBuffer(for: id).bodyMarkdown, "New edit")
    store.flushDraftBodyEditorBuffer(for: id)
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertFalse(store.undoDraftPromotion(promotion, ifUnchanged: ready))
    XCTAssertTrue(try String(contentsOf: fixture.articleURL, encoding: .utf8).contains("New edit"))
  }

  func testFormalDraftPushRejectionPreservesCommittedStateAndReceipt() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    let id = fixture.draft.id
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(id, section: .writing))
    let review = try await formalDraftReview(fixture, id: id)
    let hook = fixture.baseURL.appendingPathComponent("owner/site.git/hooks/pre-receive")
    try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
    let result = await store.publishRepositoryWorktree(review)
    XCTAssertNil(result)
    let committed = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL).trimmedForPublishing
    XCTAssertNotEqual(committed, review.snapshot.headSHA)
    XCTAssertEqual(store.draft(for: id)?.articleState, .ready)
    XCTAssertTrue(try git(["status", "--porcelain"], at: fixture.worktreeURL).isEmpty)
    let receipts = try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id)
    XCTAssertEqual(receipts.map(\.commitSHA), [committed])
    XCTAssertEqual(
      try git(["rev-parse", "origin/main"], at: fixture.worktreeURL).trimmedForPublishing,
      review.snapshot.remoteBranchSHA)
  }

  func testFormalNewDraftReviewMaterializesOnlyDraftAndRejectsFailedPreparation() async throws {
    let fixture = try makeFixture()
    defer { removeDraftFixture(fixture) }
    let store = fixture.store
    await store.waitForPendingSiteDraftFileWrites()
    var draft = ArticleDraft(
      siteProfileID: fixture.profile.id, title: "New draft", slug: "new-article",
      bodyMarkdown: "新建的未发布草稿。")
    draft.setArticleState(.draft)
    store.publishingStore.drafts.append(draft)
    XCTAssertTrue(store.focusDraft(draft.id, section: .writing))
    let review = try await formalDraftReview(fixture, id: draft.id)
    XCTAssertEqual(review.snapshot.entries.first?.status, "??")
    XCTAssertNil(review.fileReviews.first?.notice)
    let file = fixture.worktreeURL.appendingPathComponent("content/posts/new-article.md")
    XCTAssertEqual(
      try String(contentsOf: file, encoding: .utf8),
      FrontMatterRenderer().renderDocument(draft: draft, profile: fixture.profile))
    XCTAssertEqual(store.draft(for: draft.id)?.articleState, .draft)
    try git(["add", "--", "content/posts/new-article.md"], at: fixture.worktreeURL)
    let failed = await store.prepareArticleRepositoryPublish(
      draftID: draft.id, publishAsReady: true)
    guard case .unavailable = failed else { return XCTFail("Expected a dirty index failure") }
    XCTAssertEqual(store.draft(for: draft.id)?.articleState, .draft)
    XCTAssertEqual(
      try String(contentsOf: file, encoding: .utf8),
      FrontMatterRenderer().renderDocument(draft: draft, profile: fixture.profile))
  }

  private func formalDraftReview(_ fixture: Fixture, id: UUID) async throws
    -> RepositoryWorktreePublishConfirmation
  {
    let preparation = await fixture.store.prepareArticleRepositoryPublish(
      draftID: id, publishAsReady: true)
    guard case .review(let review) = preparation else {
      XCTFail("Expected a draft review, got \(preparation)")
      throw RepositoryWorktreePublishError.snapshotDrift
    }
    return review
  }

  private func removeDraftFixture(_ fixture: Fixture) {
    do { try FileManager.default.removeItem(at: fixture.baseURL) } catch {
      XCTFail("Could not remove temporary Git fixture: \(error)")
    }
  }
}

extension RepositoryWorktreePublishStoreTests {
  func testPushReceiptWaitsForMissingPeerObjectThenRestoresOriginalReleaseWithoutMovingHEAD()
    async throws
  {
    let fixture = try makeFixture(draftFlag: false)
    defer { removeHistoryFixture(fixture) }
    let store = fixture.store
    let receipt = try await publishWithoutRecording(fixture)
    let receiptID = try XCTUnwrap(receipt.receiptID)
    let tip = try advanceFromPeer(fixture)
    let root = fixture.worktreeURL
    let before = try git(["show-ref"], at: root)
    let fetchFile = root.appendingPathComponent(".git/FETCH_HEAD").path
    let beforeFetch = FileManager.default.contents(atPath: fetchFile)
    var draft = try XCTUnwrap(store.draft(for: fixture.draft.id))
    draft.bodyMarkdown = "Newer work that must remain local."
    store.updateDraft(draft)
    await store.waitForPendingSiteDraftFileWrites()
    let binding = try XCTUnwrap(store.draft(for: draft.id)?.repositoryBinding)
    let localBytes = try Data(contentsOf: fixture.articleURL)
    let browser = store.makeBrowserWorkbenchSession()
    let request = ["id": receiptID.uuidString]
    let pending = try await browser.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(pending["phase"] as? String, "verificationRequired")
    XCTAssertTrue((pending["status"] as? String)?.contains("git fetch origin") == true)
    let blocked = await store.prepareRepositoryWorktreePushRetry()
    XCTAssertNil(blocked)
    XCTAssertTrue(store.publishActionMessage?.contains("git fetch origin") == true)
    XCTAssertFalse(store.releaseRecords.contains { $0.id == receiptID })
    XCTAssertEqual(
      try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id), [receipt])
    XCTAssertEqual(try git(["show-ref"], at: root), before)
    XCTAssertEqual(FileManager.default.contents(atPath: fetchFile), beforeFetch)

    // Simulate a separate, explicitly requested synchronization. The
    // recovery command itself never fetches or changes any Git references.
    try git(["fetch", "--no-tags", "origin"], at: root)
    let refsAfterSync = try git(["show-ref"], at: root)
    let action = await store.prepareRepositoryWorktreePushRetry()
    XCTAssertNil(action)
    let restored = try XCTUnwrap(store.releaseRecords.first { $0.id == receiptID })
    XCTAssertEqual(restored.commitSHA, receipt.commitSHA)
    XCTAssertEqual(restored.verifiedRemoteDescendantSHA, tip)
    XCTAssertEqual(restored.deploymentCommitSHA, receipt.commitSHA)
    XCTAssertEqual(restored.articlePublishTrackingRequest, receipt.articleTrackingRequest)
    XCTAssertNotEqual(store.releaseLedgerEntry(for: restored).status, .succeeded)
    XCTAssertEqual(store.draft(for: draft.id)?.repositoryBinding, binding)
    XCTAssertEqual(try Data(contentsOf: fixture.articleURL), localBytes)
    XCTAssertEqual(try git(["show-ref"], at: root), refsAfterSync)
    XCTAssertEqual(
      try git(["rev-parse", "HEAD"], at: root).trimmedForPublishing, receipt.commitSHA)
    XCTAssertTrue(
      try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id).isEmpty)
    let saved = try WorkbenchPersistence(fileURL: fixture.persistenceURL).load()
    XCTAssertEqual(
      saved?.releaseRecords.first { $0.id == receiptID }?.verifiedRemoteDescendantSHA, tip)
    let confirmed = try await browser.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(confirmed["phase"] as? String, "pushed")
    XCTAssertEqual(confirmed["remoteAdvanced"] as? Bool, true)
    XCTAssertEqual(confirmed["commit"] as? String, String(receipt.commitSHA.prefix(8)))
  }

  func testBrowserRestoresAdvancedReceiptOnceAndHidesPrivateDraftAndReviewRequest() async throws {
    let fixture = try makeFixture(draftFlag: false)
    defer { removeHistoryFixture(fixture) }
    let store = fixture.store
    let receipt = try await publishWithoutRecording(fixture)
    let receiptID = try XCTUnwrap(receipt.receiptID)
    let tip = try advanceFromPeer(fixture)
    try git(["fetch", "--no-tags", "origin"], at: fixture.worktreeURL)
    let browser = store.makeBrowserWorkbenchSession()
    let request = ["id": receiptID.uuidString]
    store.publishingStore.releaseRecords.append(
      .init(
        id: receiptID, kind: .remoteReviewRequest, title: "Review", summary: "",
        siteProfileID: fixture.profile.id, draftID: fixture.draft.id, commitSHA: receipt.commitSHA))
    let review = try await browser.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(review["phase"] as? String, "unknown")
    XCTAssertNil(review["commit"])
    XCTAssertEqual(
      try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id), [receipt])
    store.publishingStore.releaseRecords.removeAll { $0.id == receiptID }

    for _ in 0..<2 {
      let response = try await browser.handle(path: "/api/publish/receipt", payload: request)
      XCTAssertEqual(response["phase"] as? String, "pushed")
      XCTAssertEqual(response["remoteAdvanced"] as? Bool, true)
      XCTAssertEqual(response["commit"] as? String, String(receipt.commitSHA.prefix(8)))
    }
    let matching = store.releaseRecords.filter { $0.id == receiptID }
    XCTAssertEqual(matching.count, 1)
    XCTAssertEqual(matching.first?.verifiedRemoteDescendantSHA, tip)
    XCTAssertTrue(
      try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id).isEmpty)
    var privateDraft = try XCTUnwrap(store.draft(for: fixture.draft.id))
    privateDraft.visibility = .private
    XCTAssertTrue(store.updateDraftFromEditor(privateDraft))
    let hidden = try await browser.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(hidden["phase"] as? String, "unknown")
    XCTAssertNil(hidden["commit"])
    await store.waitForPendingSiteDraftFileWrites()
  }

  func testRewrittenRemoteHistoryCannotConfirmReceiptEvenWithStaleTrackingRef() async throws {
    let fixture = try makeFixture(draftFlag: false)
    defer { removeHistoryFixture(fixture) }
    let store = fixture.store
    let receipt = try await publishWithoutRecording(fixture)
    let receiptID = try XCTUnwrap(receipt.receiptID)
    let tip = try advanceFromPeer(fixture, rewrite: true)
    // Obtain the divergent commit without updating the stale origin/main ref.
    let remote = try git(["remote", "get-url", "origin"], at: fixture.worktreeURL)
      .trimmedForPublishing
    try git(["fetch", "--no-tags", remote, "refs/heads/main"], at: fixture.worktreeURL)
    XCTAssertEqual(
      try git(["rev-parse", "refs/remotes/origin/main"], at: fixture.worktreeURL)
        .trimmedForPublishing, receipt.commitSHA)
    XCTAssertNotEqual(tip, receipt.commitSHA)
    let result = try RepositoryWorktreePushRetryService().confirmedRecordedPush(
      receipt, profile: fixture.profile)
    XCTAssertNil(result)
    let pending = try await store.makeBrowserWorkbenchSession().handle(
      path: "/api/publish/receipt", payload: ["id": receiptID.uuidString])
    XCTAssertEqual(pending["phase"] as? String, "verificationRequired")
    let retry = await store.prepareRepositoryWorktreePushRetry()
    XCTAssertNil(retry)
    XCTAssertFalse(store.releaseRecords.contains { $0.id == receiptID })
    XCTAssertEqual(
      try store.worktreePushRecoveryStore.records(profileID: fixture.profile.id), [receipt])
  }

  private func publishWithoutRecording(_ fixture: Fixture) async throws
    -> RepositoryWorktreePushRecoveryRecord
  {
    let store = fixture.store
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.focusDraft(fixture.draft.id, section: .writing))
    var draft = try XCTUnwrap(store.draft(for: fixture.draft.id))
    draft.bodyMarkdown = "The original reviewed article."
    store.updateDraft(draft)
    await store.waitForPendingSiteDraftFileWrites()
    let preparation = await store.prepareArticleRepositoryPublish(draftID: draft.id)
    guard case .review(let confirmation) = preparation else {
      XCTFail("Expected the article review, got \(preparation)")
      throw RepositoryWorktreePublishError.noChanges
    }
    XCTAssertNotNil(confirmation.articleVerificationTarget?.sourceDocumentDigest)
    let profile = fixture.profile
    let journal = store.worktreePushRecoveryStore
    let id = UUID()
    _ = try RepositoryWorktreePublishService().publish(profile: profile, confirmation: confirmation)
    {
      sha in
      try journal.save(
        .init(profile: profile, confirmation: confirmation, commitSHA: sha, receiptID: id))
    }
    return try XCTUnwrap(journal.records(profileID: profile.id).first)
  }

  private func advanceFromPeer(_ fixture: Fixture, rewrite: Bool = false) throws -> String {
    let remote = try git(["remote", "get-url", "origin"], at: fixture.worktreeURL)
      .trimmedForPublishing
    let peer = fixture.baseURL.appendingPathComponent("peer")
    try git(["clone", "--no-local", "--branch", "main", remote, peer.path], at: fixture.baseURL)
    if rewrite { try git(["checkout", "--detach", "HEAD^"], at: peer) }
    try "A different document on the peer.\n".write(
      to: peer.appendingPathComponent("content/posts/article.md"), atomically: true, encoding: .utf8
    )
    try git(
      [
        "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
        "commit", "--no-gpg-sign", "-am", "Peer revision",
      ], at: peer)
    let tip = try git(["rev-parse", "HEAD"], at: peer).trimmedForPublishing
    if rewrite {
      let bare = URL(fileURLWithPath: remote)
      try git(["fetch", peer.path, "HEAD"], at: bare)
      try git(["update-ref", "refs/heads/main", tip], at: bare)
    } else {
      try git(["push", "origin", "HEAD:refs/heads/main"], at: peer)
    }
    return tip
  }

  private func removeHistoryFixture(_ fixture: Fixture) {
    do { try FileManager.default.removeItem(at: fixture.baseURL) } catch {
      XCTFail("Failed to remove test fixture: \(error)")
    }
  }
}
