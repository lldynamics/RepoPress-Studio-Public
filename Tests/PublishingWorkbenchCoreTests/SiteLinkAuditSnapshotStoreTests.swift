import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class SiteLinkAuditSnapshotStoreTests: XCTestCase {
  func testTypingReusesCommittedAuditUntilAnEqualLengthBodyIsFlushed() async throws {
    let store = makeAuditStore()
    let profile = store.activeProfile
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "Source", slug: "source",
      bodyMarkdown: "[Link](/old-path/)")
    store.setDrafts([source])
    _ = store.draftTaskQueueStates(for: [source])
    let initial = try XCTUnwrap(store.siteLinkAuditRefreshTask)
    _ = await initial.value
    let committed = store.draftTaskQueueStates(for: [source])
    let taskVersion = store.draftList.taskQueueStateVersion
    let replacementCount = store.siteLinkAuditSnapshotStore.replacementCount
    XCTAssertEqual(replacementCount, 1)

    for path in ["draft", "partial", "new-path"] {
      let result = try XCTUnwrap(
        store.stageDraftBody(
          "[Link](/\(path)/)", for: source.id,
          baseRevision: store.draftBodyEditorBuffer(for: source.id).revision,
          notifyEditorObservers: false))
      XCTAssertTrue(result.wasAccepted)
      XCTAssertTrue(result.buffer.isDirty)
      XCTAssertEqual(store.draftTaskQueueStates(for: [source]), committed)
      XCTAssertNil(store.siteLinkAuditRefreshTask)
      XCTAssertEqual(store.draftList.taskQueueStateVersion, taskVersion)
      XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, replacementCount)
      let live = store.draftsIncludingPendingBodyEdits(for: [source.id])
      XCTAssertNil(store.cachedSiteLinkAuditReport(drafts: live, profile: profile))
      XCTAssertEqual(
        store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)?
          .references.first?.target, "/old-path/")
    }

    store.flushDraftBodyEditorBuffer(for: source.id)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, "[Link](/new-path/)")
    _ = store.draftTaskQueueStates(for: [source])
    let changed = try XCTUnwrap(store.siteLinkAuditRefreshTask)
    _ = await changed.value
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, replacementCount + 1)
    let report = try XCTUnwrap(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile))
    XCTAssertEqual(report.references.map(\.target), ["/new-path/"])
    XCTAssertEqual(report.references.first?.resolution, .brokenInternal)

    let revision = store.draftBodyEditorBuffer(for: source.id).revision
    XCTAssertTrue(
      store.stageDraftBody("discard me", for: source.id, baseRevision: revision)?.wasAccepted
        == true)
    store.discardDraftBodyEditorBuffer(for: source.id)
    _ = store.draftTaskQueueStates(for: [source])
    XCTAssertNil(store.siteLinkAuditRefreshTask)
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)?
        .references.first?.target, "/new-path/")
  }

  func testPendingEditorDoesNotBlockColdAuditOrNewSiblingAndOtherSiteLinks() async throws {
    let store = makeAuditStore()
    let profile = store.activeProfile
    var otherProfile = profile
    otherProfile.id = UUID()
    otherProfile.name = "Other site"
    store.setProfiles([profile, otherProfile])
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "Editing", slug: "editing", bodyMarkdown: "[A](/a/)")
    let sibling = ArticleDraft(
      siteProfileID: profile.id, title: "Sibling", slug: "sibling", bodyMarkdown: "[B](/b/)")
    let other = ArticleDraft(
      siteProfileID: otherProfile.id, title: "Other", slug: "other", bodyMarkdown: "[C](/c/)")
    store.setDrafts([source, sibling, other])
    let staged = try XCTUnwrap(
      store.stageDraftBody(
        "[D](/d/)", for: source.id, baseRevision: 0, notifyEditorObservers: false))
    XCTAssertTrue(staged.wasAccepted)
    _ = store.draftTaskQueueStates(for: [source, sibling])
    let inFlight = try XCTUnwrap(store.siteLinkAuditRefreshTask)
    XCTAssertTrue(
      store.stageDraftBody(
        "[E](/e/)", for: source.id, baseRevision: staged.buffer.revision,
        notifyEditorObservers: false)?.wasAccepted == true)
    // Hold this editor open across the unrelated writes below.
    store.draftBodyCommitTasks[source.id]?.cancel()
    defer { store.discardDraftBodyEditorBuffer(for: source.id) }
    _ = await inFlight.value
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: [sibling, source], profile: profile)?
        .references.map(\.target).sorted(), ["/a/", "/b/"])

    XCTAssertTrue(
      store.stageDraftBody("[F](/f/)", for: sibling.id, baseRevision: 0)?.wasAccepted == true)
    store.flushDraftBodyEditorBuffer(for: sibling.id)
    _ = store.draftTaskQueueStates(for: [source, sibling])
    let refreshed = try XCTUnwrap(store.siteLinkAuditRefreshTask)
    _ = await refreshed.value
    let activeDrafts = store.drafts.filter { $0.siteProfileID == profile.id }
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: activeDrafts, profile: profile)?
        .references.map(\.target).sorted(), ["/a/", "/f/"])

    let otherDrafts = store.drafts.filter { $0.siteProfileID == otherProfile.id }
    let report = try await store.localSiteLinkAuditReportAsync(
      drafts: otherDrafts, profile: otherProfile)
    XCTAssertEqual(report.references.map(\.target), ["/c/"])
    XCTAssertNil(store.cachedSiteLinkAuditReport(drafts: otherDrafts, profile: profile))
    XCTAssertTrue(
      store.stageDraftBody("[G](/g/)", for: other.id, baseRevision: 0)?.wasAccepted == true)
    store.flushDraftBodyEditorBuffer(for: other.id)
    let updated = try await store.localSiteLinkAuditReportAsync(
      drafts: store.drafts.filter { $0.siteProfileID == otherProfile.id }, profile: otherProfile)
    XCTAssertEqual(updated.references.map(\.target), ["/g/"])
    XCTAssertTrue(store.draftBodyEditorBuffer(for: source.id).isDirty)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
  }

  func testAuditKeyAndCurrentInputCheckPreserveExactMarkdownSpellingForLinkRanges() async throws {
    let store = makeAuditStore()
    let profile = store.activeProfile
    store.setDrafts([
      ArticleDraft(
        siteProfileID: profile.id, title: "Unicode", slug: "unicode",
        bodyMarkdown: "é before a link [A](/a/)")
    ])
    let current = try XCTUnwrap(store.drafts.first)
    let original = store.siteLinkAuditKey(drafts: [current], profile: profile)
    var copy = current
    copy.bodyMarkdown = String(decoding: Array(current.bodyMarkdown.utf8), as: UTF8.self)
    XCTAssertEqual(original, store.siteLinkAuditKey(drafts: [copy], profile: profile))
    copy.bodyMarkdown = "e\u{301} before a link [A](/a/)"
    XCTAssertEqual(current.bodyMarkdown, copy.bodyMarkdown)
    XCTAssertNotEqual(original, store.siteLinkAuditKey(drafts: [copy], profile: profile))
    do {
      _ = try await store.localSiteLinkAuditReportAsync(drafts: [copy], profile: profile)
      XCTFail("An equivalent spelling with different link offsets must be rejected")
    } catch is CancellationError {
      XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 0)
    }

    let report = try await store.localSiteLinkAuditReportAsync(drafts: [current], profile: profile)
    XCTAssertEqual(
      report.references.first?.targetUTF16Range,
      (current.bodyMarkdown as NSString).range(of: "/a/"))
    XCTAssertNil(store.cachedSiteLinkAuditReport(drafts: [copy], profile: profile))
  }

  private func makeAuditStore() -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
  }

  func testTaskQueueRefreshesBrokenLinkAfterBodyChangeDespiteWordCountBackfill() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let target = ArticleDraft(
      siteProfileID: profile.id,
      title: "Target",
      slug: "target",
      bodyMarkdown: "Target body"
    )
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "[Target](/target/)"
    )
    store.setDrafts([source, target])

    _ = store.draftTaskQueueStates(for: store.drafts)
    if let task = store.siteLinkAuditRefreshTask { _ = await task.value }
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)

    _ = store.draftTaskQueueStates(for: store.drafts)
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)

    var changed = try XCTUnwrap(store.draft(for: source.id))
    changed.bodyMarkdown = "[Missing](/missing/)"
    store.updateDraft(changed)

    _ = store.draftTaskQueueStates(for: store.drafts)
    // The queued report is already evaluating the changed Markdown. Simulate
    // the real asynchronous word-count completion before it returns: this
    // mutates the draft collection but not any link-audit input.
    store.publishingStore.updateDraftWordCount(
      1,
      for: source.id,
      matching: changed.bodyMarkdown,
      store: store
    )
    if let task = store.siteLinkAuditRefreshTask { _ = await task.value }
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 2)
    let report = try XCTUnwrap(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)
    )
    XCTAssertEqual(
      report.references.first(where: { $0.target == "/missing/" })?.resolution,
      .brokenInternal
    )
  }

  func testSlugMetadataChangeInvalidatesSiteLinkAuditSnapshot() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let target = ArticleDraft(
      siteProfileID: profile.id,
      title: "Target",
      slug: "target"
    )
    let originalPath = SiteArticleURLResolver().relativeWebPath(
      from: profile.markdownPath(for: target), profile: profile, permalink: target.permalink)
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "[Target](\(originalPath))"
    )
    store.setDrafts([source, target])

    _ = store.draftTaskQueueStates(for: store.drafts)
    if let task = store.siteLinkAuditRefreshTask { _ = await task.value }

    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)?
        .references.first?.resolution,
      .validInternal
    )

    var renamedTarget = try XCTUnwrap(store.draft(for: target.id))
    renamedTarget.slug = "renamed-target"
    store.updateDraft(renamedTarget)

    _ = store.draftTaskQueueStates(for: store.drafts)
    if let task = store.siteLinkAuditRefreshTask { _ = await task.value }

    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 2)
    let report = try XCTUnwrap(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)
    )
    XCTAssertEqual(
      report.references.first(where: { $0.target == originalPath })?.resolution,
      .pendingSlugRedirect
    )
  }

  func testInvalidatedTaskCannotReplaceNewerSiteLinkAuditSnapshot() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "[Missing](/missing/)"
    )
    store.setDrafts([draft])
    let staleKey = store.siteLinkAuditKey(drafts: store.drafts, profile: profile)
    let staleReport = SiteLinkAuditService().report(drafts: store.drafts, profile: profile)

    store.invalidateSiteLinkAuditSnapshot()
    let currentKey = store.siteLinkAuditKey(drafts: store.drafts, profile: profile)
    XCTAssertNotEqual(staleKey, currentKey)
    let list = store.draftList
    let presentationRevision = list.presentationRevision
    let taskRevision = list.taskQueueStateVersion

    store.replaceSiteLinkAuditSnapshotIfCurrent(
      staleReport,
      key: staleKey,
      drafts: store.drafts,
      profile: profile
    )
    XCTAssertNil(store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile))
    XCTAssertEqual(list.taskQueueStateVersion, taskRevision)

    let currentReport = SiteLinkAuditService().report(drafts: store.drafts, profile: profile)
    store.replaceSiteLinkAuditSnapshotIfCurrent(
      currentReport,
      key: currentKey,
      drafts: store.drafts,
      profile: profile
    )
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)?.items,
      currentReport.items
    )
    XCTAssertEqual(list.taskQueueStateVersion, taskRevision + 1)
    XCTAssertEqual(list.presentationRevision, presentationRevision)
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)

    // A second article using these same inputs must keep task/search caches warm.
    store.replaceSiteLinkAuditSnapshotIfCurrent(
      currentReport, key: currentKey, drafts: store.drafts, profile: profile
    )
    XCTAssertEqual(list.taskQueueStateVersion, taskRevision + 1)
    XCTAssertEqual(list.presentationRevision, presentationRevision)
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)
  }

  func testConcurrentConsumersCoalesceOneSiteReportReplacement() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let drafts = (0..<80).map { index in
      ArticleDraft(
        siteProfileID: profile.id,
        title: "Draft \(index)",
        slug: "draft-\(index)",
        bodyMarkdown: index == 0 ? "[Target](/draft-79/)" : "Body \(index)"
      )
    }
    store.setDrafts(drafts)

    let first = Task {
      try await store.localSiteLinkAuditReportAsync(
        drafts: drafts,
        profile: profile
      )
    }
    await Task.yield()
    let second = Task {
      try await store.localSiteLinkAuditReportAsync(
        drafts: drafts,
        profile: profile
      )
    }

    let firstReport = try await first.value
    let secondReport = try await second.value
    XCTAssertEqual(firstReport.items, secondReport.items)
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)
  }

  func testPreflightInstallationCoalescesWithAnAlreadyScheduledSiteAudit() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()), safeMode: true,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let drafts = [
      ArticleDraft(
        siteProfileID: profile.id, title: "Source", slug: "source",
        bodyMarkdown: "[Missing](/missing/)"
      )
    ]
    store.setDrafts(drafts)
    let key = store.siteLinkAuditKey(drafts: drafts, profile: profile)
    let report = SiteLinkAuditService().report(drafts: drafts, profile: profile)
    let list = store.draftList
    let taskRevision = list.taskQueueStateVersion
    let presentationRevision = list.presentationRevision

    store.scheduleSiteLinkAuditSnapshotRefresh(drafts: drafts, profile: profile, key: key)
    let scheduled = try XCTUnwrap(store.siteLinkAuditRefreshTask)
    // No actor suspension until the competing preflight has installed its report.
    store.replaceSiteLinkAuditSnapshotIfCurrent(
      report, key: key, drafts: drafts, profile: profile
    )
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)
    XCTAssertEqual(list.taskQueueStateVersion, taskRevision + 1)
    _ = await scheduled.value

    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, 1)
    XCTAssertEqual(list.taskQueueStateVersion, taskRevision + 1)
    XCTAssertEqual(list.presentationRevision, presentationRevision)
    XCTAssertNil(store.siteLinkAuditRefreshTask)
    XCTAssertNil(store.siteLinkAuditRefreshKey)
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: drafts, profile: profile)?.items, report.items)
  }

  func testStaleDraftSnapshotCannotPopulateCurrentLinkAuditCache() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "Body"
    )
    store.setDrafts([source])
    let staleDrafts = store.drafts

    var changed = try XCTUnwrap(store.draft(for: source.id))
    changed.bodyMarkdown = "[Missing](/missing/)"
    store.updateDraft(changed)

    do {
      _ = try await store.localSiteLinkAuditReportAsync(drafts: staleDrafts, profile: profile)
      XCTFail("An obsolete draft snapshot must not enter the current cache")
    } catch is CancellationError {
      // The caller must retry with a current snapshot.
    }

    let report = try await store.localSiteLinkAuditReportAsync(
      drafts: store.drafts,
      profile: profile
    )
    XCTAssertEqual(report.items.map(\.target), ["/missing/"])
    XCTAssertEqual(
      store.cachedSiteLinkAuditReport(drafts: store.drafts, profile: profile)?.items.map(\.target),
      ["/missing/"]
    )
  }

  private func temporaryPersistenceURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("site-link-snapshot-tests-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("workbench.json")
  }
}
