import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class SlugRedirectWorkflowTests: XCTestCase {
  private func appliedSlugBatch(fileURL: URL? = nil) throws -> (
    store: WorkbenchStore, target: ArticleDraft, first: ArticleDraft, second: ArticleDraft,
    receipt: SlugReferenceUndo
  ) {
    let store = try TestWorkbenchFactory.makeStore(fileURL: fileURL)
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "New", slug: "updated",
      aliases: ["/legacy/"], pendingSlugRedirectPaths: ["/old/", "/older/"], permalink: "/new/")
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "First", slug: "first",
      bodyMarkdown: "🍊\r\n[One](/old/?a=1#part)\r\n[[older|Two]]\r\n")
    let second = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Second", slug: "second",
      bodyMarkdown: "[Three](/older/)")
    store.setDrafts([target, first, second])
    let impact = try XCTUnwrap(store.slugChangeImpact(for: target.id))
    XCTAssertEqual(impact.referenceCount, 3)
    let result = store.updateReferencesForPendingSlugChange(
      draftID: target.id, expectedImpact: impact, expectedTargetSlug: target.slug)
    XCTAssertTrue(result.wasApplied, result.message)
    XCTAssertEqual(store.draft(for: second.id)?.bodyMarkdown, "[Three](/new/)")
    return (store, target, first, second, try XCTUnwrap(result.undo))
  }

  func testBatchUndoRestoresOriginalReferencesAndPendingRoutesInOneCheckpoint() async throws {
    let url = try temporaryPersistenceURL()
    let (store, target, first, second, receipt) = try appliedSlugBatch(fileURL: url)
    await store.waitForPendingSave()
    let changed = try XCTUnwrap(store.draft(for: first.id))
    let result = store.undoSlugReferenceUpdate(receipt)
    XCTAssertTrue(result.wasApplied, result.message)
    XCTAssertEqual(result.affectedDraftCount, 2)
    XCTAssertEqual(result.referenceCount, 3)
    XCTAssertNil(result.undo)
    for source in [first, second] {
      XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
      XCTAssertEqual(store.draftBodyEditorBuffer(for: source.id).bodyMarkdown, source.bodyMarkdown)
      XCTAssertFalse(store.draftBodyEditorBuffer(for: source.id).isDirty)
    }
    let restored = try XCTUnwrap(store.draft(for: target.id))
    XCTAssertEqual(restored.pendingSlugRedirectPaths, target.pendingSlugRedirectPaths)
    XCTAssertEqual(restored.slug, target.slug)
    XCTAssertEqual(restored.permalink, target.permalink)
    XCTAssertEqual(restored.aliases, target.aliases)
    XCTAssertEqual(store.slugChangeImpact(for: target.id)?.referenceCount, 3)
    let snapshot = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    XCTAssertEqual(snapshot.drafts.first { $0.id == first.id }?.bodyMarkdown, first.bodyMarkdown)
    XCTAssertEqual(
      snapshot.drafts.first { $0.id == target.id }?.pendingSlugRedirectPaths,
      target.pendingSlugRedirectPaths)
    XCTAssertTrue(
      snapshot.draftVersions.contains {
        $0.draftID == first.id && $0.reason == .beforeRestore
          && $0.draft.bodyMarkdown == changed.bodyMarkdown
      })
    let versions = store.draftVersions
    XCTAssertFalse(store.undoSlugReferenceUpdate(receipt).wasApplied)
    XCTAssertEqual(store.draftVersions, versions)
  }

  func testBatchUndoRejectsDriftWithoutFlushingBuffersOrPartiallyRestoring() throws {
    for change in [
      "body", "typing", "metadata", "target", "site", "privacy", "protected", "lostVersion",
      "modifiedVersion", "occupiedRoute", "inFlight",
    ] {
      let (store, target, first, second, receipt) = try appliedSlugBatch()
      var altered = try XCTUnwrap(store.draft(for: second.id))
      switch change {
      case "body":
        altered.bodyMarkdown += "\nSubsequent edit"
        store.updateDraft(altered)
      case "typing":
        let revision = store.draftBodyEditorBuffer(for: second.id).revision
        _ = store.stageDraftBody("Typing", for: second.id, baseRevision: revision)
      case "metadata":
        altered.summary = "New summary"
        store.updateDraft(altered)
      case "target":
        var updated = try XCTUnwrap(store.draft(for: target.id))
        updated.recordPendingSlugRedirectPath("/extra/")
        store.updateDraft(updated)
      case "site": store.updateActiveProfile { $0.markdownPathPattern = "pages/{slug}.md" }
      case "privacy":
        altered.visibility = .private
        store.updateDraft(altered)
      case "protected":
        store.persistenceStore.protectWritesForUnrecoverableSnapshot(message: "Test")
      case "lostVersion":
        store.publishingStore.draftVersions.removeAll { $0.draftID == first.id }
      case "modifiedVersion":
        let index = try XCTUnwrap(store.draftVersions.firstIndex { $0.draftID == first.id })
        store.publishingStore.draftVersions[index].draft.bodyMarkdown = "Different snapshot"
      case "occupiedRoute":
        let other = ArticleDraft(
          siteProfileID: store.activeProfileID, title: "Other", slug: "other", permalink: "/old/")
        store.setDrafts(store.drafts + [other])
      default: store.siteDraftFileWritesInProgress.insert(first.id)
      }
      let drafts = store.drafts
      let versions = store.draftVersions
      let buffers = store.publishingStore.draftBodyEditorBuffers
      XCTAssertFalse(store.undoSlugReferenceUpdate(receipt).wasApplied, change)
      XCTAssertEqual(store.drafts, drafts, change)
      XCTAssertEqual(store.draftVersions, versions, change)
      XCTAssertEqual(store.publishingStore.draftBodyEditorBuffers, buffers, change)
      store.siteDraftFileWritesInProgress.remove(first.id)
    }
  }

  func testBatchUndoWriteFailurePreservesAppliedStateAndRecoveryVersions() throws {
    let url = try temporaryPersistenceURL()
    let (store, _, _, _, receipt) = try appliedSlugBatch(fileURL: url)
    let applied = store.drafts
    let versions = store.draftVersions
    let lock = url.deletingPathExtension().appendingPathExtension("store.lock")
    try FileManager.default.removeItem(at: lock)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: lock) }
    XCTAssertFalse(store.undoSlugReferenceUpdate(receipt).wasApplied)
    XCTAssertEqual(store.drafts, applied)
    XCTAssertEqual(store.draftVersions, versions)
  }

  func testConfirmationWithoutReferenceUpdatesHasNoUndoReceipt() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "New", slug: "new",
      pendingSlugRedirectPaths: ["/old/"])
    store.setDrafts([target])
    let result = store.updateReferencesForPendingSlugChange(draftID: target.id)
    XCTAssertTrue(result.wasApplied, result.message)
    XCTAssertNil(result.undo)
    XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, [])
  }

  func testSavedBatchReopensFromDiskAndCannotBeUndoneTwice() async throws {
    let url = try temporaryPersistenceURL()
    let (original, target, first, second, oldReceipt) = try appliedSlugBatch(fileURL: url)
    await original.waitForPendingSave()
    let snapshot = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    let markers = snapshot.draftVersions.compactMap(\.slugReferenceCheckpoint)
    XCTAssertEqual(markers.count, 1)
    let marker = try XCTUnwrap(markers.first)
    XCTAssertEqual(marker.versionIDs.count, 3)
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marker))
    let fields = try XCTUnwrap(json as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["id", "profileID", "versionIDs", "digest"])
    let reopened = try TestWorkbenchFactory.makeStore(fileURL: url)
    XCTAssertEqual(reopened.savedSlugReferenceUpdateID, oldReceipt.batchID)
    XCTAssertFalse(reopened.undoSlugReferenceUpdate(oldReceipt).wasApplied)
    let saved = try XCTUnwrap(reopened.reviewSavedSlugReferenceUpdate())
    let receipt = try XCTUnwrap(saved.application.undo)
    XCTAssertEqual(saved.impact.referenceCount, 3)
    XCTAssertEqual(receipt.originalBody(for: first.id), first.bodyMarkdown)
    XCTAssertTrue(reopened.undoSlugReferenceUpdate(receipt).wasApplied)
    XCTAssertNil(reopened.savedSlugReferenceUpdateID)
    XCTAssertFalse(reopened.undoSlugReferenceUpdate(receipt).wasApplied)
    await reopened.waitForPendingSave()
    let again = try TestWorkbenchFactory.makeStore(fileURL: url)
    XCTAssertNil(again.reviewSavedSlugReferenceUpdate())
    XCTAssertEqual(
      again.draft(for: target.id)?.pendingSlugRedirectPaths, target.pendingSlugRedirectPaths)
    XCTAssertEqual(again.draft(for: target.id)?.permalink, target.permalink)
    XCTAssertEqual(again.draft(for: first.id)?.bodyMarkdown, first.bodyMarkdown)
    XCTAssertEqual(again.draft(for: second.id)?.bodyMarkdown, second.bodyMarkdown)
  }

  func testNewBatchRetiresOnlyTheEarlierUndoReceipt() async throws {
    let url = try temporaryPersistenceURL()
    let (store, firstTarget, firstSource, _, firstReceipt) = try appliedSlugBatch(fileURL: url)
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Next", slug: "next",
      pendingSlugRedirectPaths: ["/previous/"], permalink: "/next/")
    let source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Other", slug: "other",
      bodyMarkdown: "[link](/previous/)")
    store.setDrafts(store.drafts + [target, source])
    let secondReceipt = try XCTUnwrap(
      store.updateReferencesForPendingSlugChange(draftID: target.id).undo)
    XCTAssertNotEqual(firstReceipt.batchID, secondReceipt.batchID)
    XCTAssertFalse(store.undoSlugReferenceUpdate(firstReceipt).wasApplied)
    await store.waitForPendingSave()
    let reopened = try TestWorkbenchFactory.makeStore(fileURL: url)
    let saved = try XCTUnwrap(reopened.reviewSavedSlugReferenceUpdate())
    XCTAssertEqual(saved.impact.targetDraftID, target.id)
    XCTAssertTrue(
      reopened.undoSlugReferenceUpdate(try XCTUnwrap(saved.application.undo)).wasApplied)
    XCTAssertEqual(reopened.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
    XCTAssertEqual(reopened.draft(for: firstTarget.id)?.pendingSlugRedirectPaths, [])
    XCTAssertTrue(
      reopened.versions(for: firstSource.id).contains {
        $0.draft.bodyMarkdown == firstSource.bodyMarkdown
      })
    XCTAssertNil(reopened.savedSlugReferenceUpdateID)
  }

  func testSavedBatchRejectsStaleOrIncompleteSnapshotsAndPendingInput() async throws {
    let url = try temporaryPersistenceURL()
    let (original, target, first, second, _) = try appliedSlugBatch(fileURL: url)
    await original.waitForPendingSave()
    let baseline = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    for change in [
      "legacy", "trimmed", "original", "current", "metadata", "site", "private", "typing",
    ] {
      var snapshot = baseline
      let index = try XCTUnwrap(snapshot.drafts.firstIndex { $0.id == first.id })
      let history = try XCTUnwrap(snapshot.draftVersions.firstIndex { $0.draftID == second.id })
      switch change {
      case "legacy":
        for i in snapshot.draftVersions.indices {
          snapshot.draftVersions[i].slugReferenceCheckpoint = nil
        }
      case "trimmed": snapshot.draftVersions.remove(at: history)
      case "original": snapshot.draftVersions[history].draft.bodyMarkdown = "edited original"
      case "current": snapshot.drafts[index].bodyMarkdown += " another edit"
      case "metadata": snapshot.drafts[index].title = "Renamed"
      case "site":
        let site = try XCTUnwrap(snapshot.profiles.firstIndex { $0.id == target.siteProfileID })
        snapshot.profiles[site].markdownPathPattern = "other/{slug}.md"
      case "private": snapshot.drafts[index].visibility = .private
      default: break
      }
      let copy = try temporaryPersistenceURL()
      _ = try WorkbenchPersistence(fileURL: copy).save(snapshot)
      let store = try TestWorkbenchFactory.makeStore(fileURL: copy)
      if change == "typing" {
        let revision = store.draftBodyEditorBuffer(for: second.id).revision
        _ = store.stageDraftBody("Typing", for: second.id, baseRevision: revision)
      }
      let drafts = store.drafts
      let versions = store.draftVersions
      let buffers = store.publishingStore.draftBodyEditorBuffers
      XCTAssertNil(store.reviewSavedSlugReferenceUpdate(), change)
      XCTAssertEqual(store.drafts, drafts, change)
      XCTAssertEqual(store.draftVersions, versions, change)
      XCTAssertEqual(store.publishingStore.draftBodyEditorBuffers, buffers, change)
    }
  }

  func testPermalinkOnlyChangePreservesAbsoluteURLsAndLeavesExamplesAlone() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updateActiveProfile { $0.deploymentSiteURL = "https://example.test" }
    var target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Target", slug: "same", permalink: "/old/")
    let examples = """
      <!--
      [comment](/old/)
      -->
      ~~~md
      [code](/old/)
      ~~~
      \u{60}[literal](/old/)\u{60}
      ![image](https://example.test/old/?x=1#photo)
      [external](https://other.test/old/?x=1#title)
      """
    let links = """
      📝 [article](https://EXAMPLE.test:443/old/?from=notes#details)
      https://example.test/old/?from=bare#section.
      <https://example.test/old/#part>
      <a href="https://example.test/old/?lang=zh#标题">read</a>
      [ref]: /old/?q=a%2Fb#3 "Ref"
      """
    let source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Source", slug: "source",
      bodyMarkdown: examples + "\r\n" + links)
    store.setDrafts([target, source])
    target.permalink = "/articles/new/"
    XCTAssertTrue(store.updateDraftMetadataFromEditor(target))
    let impact = try XCTUnwrap(store.slugChangeImpact(for: target.id))
    XCTAssertEqual(impact.oldRoutes, ["/old/"])
    XCTAssertEqual(impact.referenceCount, 5)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
    let result = store.updateReferencesForPendingSlugChange(
      draftID: target.id, expectedImpact: impact, expectedTargetSlug: target.slug)
    XCTAssertTrue(result.wasApplied, result.message)
    XCTAssertEqual(
      store.draft(for: source.id)?.bodyMarkdown,
      examples + "\r\n" + links.replacingOccurrences(of: "/old/", with: "/articles/new/"))
    XCTAssertTrue(
      store.versions(for: source.id).contains { $0.draft.bodyMarkdown == source.bodyMarkdown })
    XCTAssertNil(store.slugChangeImpact(for: target.id))
  }

  func testRouteTrackingUsesDateAndTitleTemplatesAndSkipsStableOrCrossSiteEdits() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{year}/{titleSlug}.md"
    let original = ArticleDraft(
      siteProfileID: profile.id, title: "Hello", date: Date(timeIntervalSince1970: 1_600_000_000),
      slug: "fixed")
    var renamed = original
    renamed.title = "Welcome"
    SlugChangeRedirectService.recordRouteChange(from: original, to: &renamed, profile: profile)
    XCTAssertEqual(renamed.pendingSlugRedirectPaths, ["/posts/2020/hello/"])
    var moved = renamed
    moved.date = Date(timeIntervalSince1970: 1_700_000_000)
    SlugChangeRedirectService.recordRouteChange(from: renamed, to: &moved, profile: profile)
    XCTAssertEqual(moved.pendingSlugRedirectPaths, ["/posts/2020/hello/", "/posts/2020/welcome/"])
    var reverted = moved
    reverted.title = original.title
    reverted.date = original.date
    SlugChangeRedirectService.recordRouteChange(from: moved, to: &reverted, profile: profile)
    XCTAssertEqual(
      reverted.pendingSlugRedirectPaths, ["/posts/2020/welcome/", "/posts/2023/welcome/"])
    var fixed = original
    fixed.permalink = "/fixed/"
    var edit = fixed
    edit.title = "Updated"
    SlugChangeRedirectService.recordRouteChange(from: fixed, to: &edit, profile: profile)
    XCTAssertTrue(edit.pendingSlugRedirectPaths.isEmpty)
    edit.assignToSite(UUID())
    SlugChangeRedirectService.recordRouteChange(from: original, to: &edit, profile: profile)
    XCTAssertTrue(edit.pendingSlugRedirectPaths.isEmpty)
  }

  func testAmbiguousSourceOrDestinationKeepsPendingReviewAndCreatesNoVersions() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Target", slug: "next",
      pendingSlugRedirectPaths: ["/old/"], permalink: "/next/")
    let source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Source", slug: "source",
      bodyMarkdown: "中文 [old](/old/?q=one#chapter) [[old]]")
    for (title, route) in [("Other", "/old/"), ("Other", "/next/"), ("next", "/different/")] {
      let other = ArticleDraft(
        siteProfileID: store.activeProfileID, title: title, slug: "other", permalink: route)
      store.setDrafts([target, source, other])
      let impact = try XCTUnwrap(store.slugChangeImpact(for: target.id))
      XCTAssertTrue(impact.hasAmbiguousLinks)
      let result = store.updateReferencesForPendingSlugChange(
        draftID: target.id, expectedImpact: impact, expectedTargetSlug: target.slug)
      XCTAssertFalse(result.wasApplied)
      XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, ["/old/"])
      XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
      XCTAssertTrue(store.versions(for: source.id).isEmpty)
    }
  }

  func testStillValidWikiSlugIsNotRewrittenWhenOnlyTheDirectoryChanges() throws {
    let profile = SiteProfile.defaultProfile
    let target = ArticleDraft(
      siteProfileID: profile.id, title: "Article", slug: "stable",
      pendingSlugRedirectPaths: ["/previous/stable/"], permalink: "/next/stable/")
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "Source", slug: "source",
      bodyMarkdown: "[[stable]]\n[old](/previous/stable/)")
    let service = SlugChangeRedirectService()
    let impact = try XCTUnwrap(
      service.impact(target: target, drafts: [target, source], profile: profile))
    XCTAssertEqual(impact.references.map(\.syntax), [.markdown])
    var stale = source
    stale.bodyMarkdown = source.bodyMarkdown.replacingOccurrences(of: "previous", with: "changing")
    XCTAssertNil(service.replacementBodies(for: impact, target: target, drafts: [target, stale]))
  }

  func testReviewedReferenceUpdateRejectsNewReferencesWithoutWriting() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { $0.markdownPathPattern = "content/posts/{slug}.md" }
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Target",
      slug: "new-route", pendingSlugRedirectPaths: ["/posts/old-route/"])
    var source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Source",
      slug: "source", bodyMarkdown: "[first](/posts/old-route/)")
    store.setDrafts([target, source])
    let review = try XCTUnwrap(store.slugChangeImpact(for: target.id))
    source.bodyMarkdown += "\n[added after review](/posts/old-route/)"
    store.updateDraft(source)
    let priorVersionCount = store.versions(for: source.id).count

    let result = store.updateReferencesForPendingSlugChange(
      draftID: target.id,
      expectedImpact: review, expectedTargetSlug: target.slug)

    XCTAssertFalse(result.wasApplied)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
    XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, ["/posts/old-route/"])
    XCTAssertEqual(store.versions(for: source.id).count, priorVersionCount)
  }

  func testReviewedReferenceUpdateRejectsChangedWikiTargetSlug() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { $0.markdownPathPattern = "content/posts/{slug}.md" }
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Target",
      slug: "new-route", pendingSlugRedirectPaths: ["/posts/old-route/"])
    let source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Source",
      slug: "source", bodyMarkdown: "[[old-route]]")
    store.setDrafts([target, source])
    let review = try XCTUnwrap(store.slugChangeImpact(for: target.id))

    let result = store.updateReferencesForPendingSlugChange(
      draftID: target.id,
      expectedImpact: review, expectedTargetSlug: "different-reviewed-slug")

    XCTAssertFalse(result.wasApplied)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
  }

  func testOneClickReferenceUpdateUsesTokenRangesAndClearsPendingRoute() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    let target = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "Target",
      slug: "old-route"
    )
    let source = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: """
        [old](/posts/old-route/#details) and [[old-route#part|legacy]]
        <a href="/posts/old-route/?ref=legacy#top">HTML legacy</a>
        """
    )
    store.setDrafts([target, source])
    var renamed = try XCTUnwrap(store.draft(for: target.id))
    renamed.slug = "new-route"
    XCTAssertTrue(store.updateDraftFromEditor(renamed))

    let impact = try XCTUnwrap(store.slugChangeImpact(for: target.id))
    XCTAssertEqual(impact.affectedDraftCount, 1)
    XCTAssertEqual(impact.referenceCount, 3)

    let result = store.updateReferencesForPendingSlugChange(
      draftID: target.id,
      expectedImpact: impact, expectedTargetSlug: renamed.slug)

    XCTAssertTrue(result.wasApplied)
    XCTAssertEqual(
      store.draft(for: source.id)?.bodyMarkdown,
      """
      [old](/posts/new-route/#details) and [[new-route#part|legacy]]
      <a href="/posts/new-route/?ref=legacy#top">HTML legacy</a>
      """
    )
    XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, [])
    XCTAssertFalse(store.versions(for: source.id).isEmpty)
  }

  func testAliasResolutionKeepsPendingRoutesWhenRecoveryCannotBeRetained() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "AliasRetention")
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "New", slug: "updated",
      aliases: ["/legacy/"], pendingSlugRedirectPaths: ["/old/"], permalink: "/new/")
    store.setDrafts([target])
    XCTAssertNotNil(store.slugChangeImpact(for: target.id))
    let history = (0..<DraftLifecycleService.maximumVersionsPerDraft).map { index in
      var old = target
      old.bodyMarkdown = "Old \(index)"
      return DraftVersionSnapshot(draft: old, capturedAt: .distantFuture, reason: .manual)
    }
    store.publishingStore.draftVersions = history
    let result = store.addAliasesForPendingSlugChange(draftID: target.id)
    XCTAssertFalse(result.wasApplied)
    XCTAssertEqual(store.draft(for: target.id)?.aliases, target.aliases)
    XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, ["/old/"])
    XCTAssertEqual(store.draftVersions.map(\.id), history.map(\.id))
  }

  func testAliasResolutionWritesFrontMatterMetadataWithoutChangingReferences() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    let target = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "Target",
      slug: "old-route"
    )
    let source = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "[old](/posts/old-route/)"
    )
    store.setDrafts([target, source])
    var renamed = try XCTUnwrap(store.draft(for: target.id))
    renamed.slug = "new-route"
    XCTAssertTrue(store.updateDraftFromEditor(renamed))

    let result = store.addAliasesForPendingSlugChange(draftID: target.id)

    XCTAssertTrue(result.wasApplied)
    XCTAssertEqual(store.draft(for: target.id)?.aliases, ["/posts/old-route/"])
    XCTAssertEqual(store.draft(for: target.id)?.pendingSlugRedirectPaths, [])
    let original = try XCTUnwrap(store.versions(for: target.id).first?.draft)
    XCTAssertTrue(original.aliases.isEmpty)
    XCTAssertEqual(original.pendingSlugRedirectPaths, ["/posts/old-route/"])
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, "[old](/posts/old-route/)")
  }

  func testEditorSlugChangeRecordsPreviousRouteForLaterResolution() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    let draft = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "Route",
      slug: "old-route"
    )
    store.setDrafts([draft])

    var edited = try XCTUnwrap(store.draft(for: draft.id))
    edited.slug = "new-route"
    XCTAssertTrue(store.updateDraftFromEditor(edited))

    let current = try XCTUnwrap(store.draft(for: draft.id))
    XCTAssertEqual(current.slug, "new-route")
    XCTAssertEqual(current.pendingSlugRedirectPaths, ["/posts/old-route/"])
  }

  func testPendingRoutesRoundTripAndVersionRestoreIncludesRedirectMetadata() throws {
    var draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "Route",
      slug: "new-route",
      aliases: ["/published-old-route/"],
      pendingSlugRedirectPaths: ["/old-route/"],
      permalink: "/canonical-route/"
    )
    draft.recordPendingSlugRedirectPath("old-route?source=legacy#top")
    XCTAssertEqual(draft.pendingSlugRedirectPaths, ["/old-route/"])

    let decoded = try JSONDecoder().decode(
      ArticleDraft.self,
      from: JSONEncoder().encode(draft)
    )
    XCTAssertEqual(decoded.pendingSlugRedirectPaths, draft.pendingSlugRedirectPaths)

    var changed = draft
    changed.aliases = []
    changed.pendingSlugRedirectPaths = []
    changed.permalink = nil
    let restored = DraftVersionComparisonService().restoringContent(
      from: draft,
      into: changed
    )
    XCTAssertEqual(restored.aliases, draft.aliases)
    XCTAssertEqual(restored.pendingSlugRedirectPaths, draft.pendingSlugRedirectPaths)
    XCTAssertEqual(restored.permalink, draft.permalink)
  }
}
