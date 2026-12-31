import PublishingDomainContracts
import PublishingTestSupport
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class WritingDraftFolderPresentationStateTests: XCTestCase {
  func testDisplayModeUsesStableRawValuesForAppStorage() {
    XCTAssertEqual(WritingDraftListDisplayMode.flat.rawValue, "flat")
    XCTAssertEqual(WritingDraftListDisplayMode.folders.rawValue, "folders")
    XCTAssertEqual(WritingDraftListDisplayMode(rawValue: "folders"), .folders)
  }

  func testToggleAddsAndRemovesUserExpansion() {
    var state = WritingDraftFolderExpansionState()

    state.toggle("posts")
    XCTAssertEqual(state.userExpandedFolderIDs, ["posts"])
    XCTAssertTrue(state.isExpanded("posts"))

    state.toggle("posts")
    XCTAssertTrue(state.userExpandedFolderIDs.isEmpty)
    XCTAssertFalse(state.isExpanded("posts"))
  }

  func testEffectiveExpansionIsUnionOfUserAndTransientIDs() {
    var state = WritingDraftFolderExpansionState(initiallyExpandedFolderIDs: ["user"])

    state.revealSearchResultAncestors(["search"])

    XCTAssertEqual(state.expandedFolderIDs, ["user", "search"])
    XCTAssertEqual(state.effectiveExpandedFolderIDs, ["user", "search"])
    XCTAssertEqual(state.userExpandedFolderIDs, ["user"])
    XCTAssertEqual(state.transientlyRevealedFolderIDs, ["search"])
  }

  func testReconcileDropsStaleUserAndTransientIDs() {
    var state = WritingDraftFolderExpansionState(initiallyExpandedFolderIDs: ["live", "stale"])
    state.revealSearchResultAncestors(["live-search", "stale-search"])

    state.reconcile(validFolderIDs: ["live", "live-search"])

    XCTAssertEqual(state.userExpandedFolderIDs, ["live"])
    XCTAssertEqual(state.transientlyRevealedFolderIDs, ["live-search"])
    XCTAssertEqual(state.expandedFolderIDs, ["live", "live-search"])
  }

  func testProgrammaticSelectionRevealsAllSuppliedAncestors() {
    var state = WritingDraftFolderExpansionState()

    state.revealAncestorsForSelection(["posts", "posts/2026", "posts/2026/june"])

    XCTAssertEqual(
      state.userExpandedFolderIDs,
      ["posts", "posts/2026", "posts/2026/june"]
    )
    XCTAssertEqual(state.expandedFolderIDs, state.userExpandedFolderIDs)
  }

  func testClearingSearchRevealRestoresUserExpansionChoices() {
    var state = WritingDraftFolderExpansionState(initiallyExpandedFolderIDs: ["kept"])
    state.revealSearchResultAncestors(["kept", "temporarily-open"])

    state.clearTransientReveal()

    XCTAssertEqual(state.userExpandedFolderIDs, ["kept"])
    XCTAssertEqual(state.expandedFolderIDs, ["kept"])
    XCTAssertTrue(state.transientlyRevealedFolderIDs.isEmpty)
  }

  func testRootInitializerIsDeterministicAndInMemory() {
    let roots = ["archive", "posts"]
    let first = WritingDraftFolderExpansionState(rootFolderIDs: roots)
    let second = WritingDraftFolderExpansionState(rootFolderIDs: roots)

    XCTAssertEqual(first, second)
    XCTAssertEqual(first.userExpandedFolderIDs, Set(roots))
    XCTAssertTrue(first.transientlyRevealedFolderIDs.isEmpty)
  }

  func testDefaultTopLevelExpansionKeepsProtectedContentCollapsed() throws {
    let profileID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    let profile = SiteProfile(
      id: profileID,
      name: "测试站点",
      contentRoot: "content",
      markdownPathPattern: "content/{slug}.md"
    )
    let publicDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "公开文章",
      slug: "posts/public"
    )
    let privateDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "隐私文章",
      slug: "private/secret",
      visibility: .private
    )
    let projection = DraftFolderProjection(
      profile: profile,
      drafts: [publicDraft, privateDraft],
      maskedDraftIDs: [privateDraft.id]
    )
    let protectedNode = try XCTUnwrap(
      projection.topLevelNodes.first { $0.kind == .protectedContent }
    )
    var state = WritingDraftFolderExpansionState(
      defaultExpandedTopLevelNodes: projection.topLevelNodes
    )

    XCTAssertFalse(state.isExpanded(protectedNode.id))
    XCTAssertEqual(
      state.userExpandedFolderIDs,
      Set(projection.topLevelNodes.filter { $0.kind != .protectedContent }.map(\.id))
    )

    state.toggle(protectedNode.id)
    XCTAssertTrue(state.isExpanded(protectedNode.id))
  }

  func testSetExpandedChangesOnlyUserChoice() {
    var state = WritingDraftFolderExpansionState()
    state.revealSearchResultAncestors(["search"])

    state.setExpanded(false, for: "search")

    XCTAssertFalse(state.userExpandedFolderIDs.contains("search"))
    XCTAssertTrue(state.isExpanded("search"))
    state.setExpanded(true, for: "search")
    XCTAssertTrue(state.userExpandedFolderIDs.contains("search"))
  }

  func testPublicationDisplayModeHasOneMenuChoiceAndRestoresLegacyValues() {
    XCTAssertEqual(WritingDraftListDisplayMode.allCases, [.flat, .folders, .publicationDate])
    XCTAssertEqual(WritingDraftListDisplayMode.flat.rawValue, "flat")
    XCTAssertEqual(WritingDraftListDisplayMode.folders.rawValue, "folders")
    XCTAssertEqual(WritingDraftListDisplayMode.publicationDate.rawValue, "publication-date")
    for value in ["publication-date", "publication-year", "publication-month", "publication-day"] {
      XCTAssertEqual(WritingDraftListDisplayMode(rawValue: value), .publicationDate)
    }
    XCTAssertNil(WritingDraftListDisplayMode(rawValue: "invalid"))
  }

  func testPublicationTreeContainsOnlyYearsMonthsAndArticlesWithStableIDs() {
    let drafts = [
      publicationDraft("Old October", year: 2025, month: 10, day: 1),
      publicationDraft("October first", year: 2026, month: 10, day: 1),
      publicationDraft("October second", year: 2026, month: 10, day: 2),
      publicationDraft("November", year: 2026, month: 11, day: 1),
    ]
    let projection = publicationProjection(drafts)
    let repeated = publicationProjection(drafts)

    XCTAssertEqual(projection.roots.map(\.kind), [.year, .year])
    XCTAssertEqual(projection.roots.map(\.totalDraftCount), [1, 3])
    XCTAssertEqual(projection.roots[1].children.map(\.kind), [.month, .month])
    XCTAssertEqual(projection.roots[1].children.map(\.totalDraftCount), [2, 1])
    XCTAssertTrue(projection.roots.flatMap(\.children).allSatisfy { $0.children.isEmpty })
    XCTAssertNotEqual(projection.roots[0].children[0].id, projection.roots[1].children[0].id)
    XCTAssertEqual(projection.allNodeIDs, repeated.allNodeIDs)
    XCTAssertEqual(projection.allNodeIDs.count, 5)
  }

  func testPublicationCountsUseAllFilteredResultsWhileEntriesUseLoadedPrefix() {
    let first = publicationDraft("Loaded", year: 2026, month: 10, day: 1)
    let later = publicationDraft("Same month later", year: 2026, month: 10, day: 2)
    let nextMonth = publicationDraft("Next month", year: 2026, month: 11, day: 1)
    let filtered = [first, later, nextMonth]
    let projection = publicationProjection(filtered)
    let firstPage = projection.entries(
      loadedDraftIDs: [first.id], expandedNodeIDs: projection.allNodeIDs)

    XCTAssertEqual(projection.roots[0].totalDraftCount, 3)
    XCTAssertEqual(firstPage.compactMap(\.node).map(\.totalDraftCount), [3, 2])
    XCTAssertEqual(firstPage.compactMap { $0.row?.draft.id }, [first.id])
    let allPages = projection.entries(
      loadedDraftIDs: Set(filtered.map(\.id)), expandedNodeIDs: projection.allNodeIDs)
    XCTAssertEqual(allPages.compactMap { $0.row?.draft.id }, filtered.map(\.id))
    XCTAssertEqual(Set(allPages.map(\.id)).count, allPages.count)
    XCTAssertEqual(publicationProjection([first]).roots[0].totalDraftCount, 1)
    // Collapsed groups still have headers, and the caller's global pagination
    // remains independent from these visible entry counts.
    let collapsed = projection.entries(loadedDraftIDs: Set(filtered.map(\.id)), expandedNodeIDs: [])
    XCTAssertEqual(collapsed.count, 1)
    XCTAssertNil(collapsed[0].row)
    XCTAssertEqual(collapsed[0].node?.totalDraftCount, 3)
  }

  func testUntrustedNonfiniteAndMaskedDatesShareOneUnknownGroup() {
    let known = publicationDraft("Known", year: 2026, month: 10, day: 1)
    var untrusted = publicationDraft("Untrusted", year: 2001, month: 1, day: 1, trusted: false)
    untrusted.updatedAt = known.date
    var invalid = publicationDraft("Invalid", year: 2026, month: 10, day: 1)
    invalid.date = Date(timeIntervalSinceReferenceDate: .infinity)
    let masked = publicationDraft("Masked", year: 2026, month: 11, day: 1)
    let projection = publicationProjection(
      [untrusted, known, invalid, masked], maskedIDs: [masked.id])
    let unknown = projection.roots[0]

    XCTAssertEqual(projection.roots.count, 2)
    XCTAssertEqual(unknown.kind, .unknown)
    XCTAssertNil(unknown.periodStart)
    XCTAssertEqual(unknown.title, String(localized: "日期未知"))
    XCTAssertEqual(unknown.totalDraftCount, 3)
    XCTAssertEqual(unknown.rows.map(\.draft.id), [untrusted.id, invalid.id, masked.id])
    XCTAssertTrue(unknown.children.isEmpty)
    XCTAssertEqual(projection.ancestorsByDraftID[masked.id], [unknown.id])
  }

  func testPublicationTreePreservesFirstOccurrenceAndMemberSortIndices() {
    let late = publicationDraft("First by selected sort", year: 2026, month: 11, day: 20)
    let middle = publicationDraft("Second by selected sort", year: 2026, month: 10, day: 3)
    let early = publicationDraft("Third by selected sort", year: 2026, month: 11, day: 1)
    let projection = publicationProjection([late, middle, early])
    let months = projection.roots[0].children

    XCTAssertEqual(months[0].rows.map(\.draft.id), [late.id, early.id])
    XCTAssertEqual(months[0].rows.map(\.index), [0, 2])
    XCTAssertEqual(months[1].rows.map(\.draft.id), [middle.id])
    XCTAssertEqual(months[1].rows.map(\.index), [1])
  }

  func testPublicationDisclosureSearchAndSelectionRevealKeepUserChoices() throws {
    let drafts = (1...40).map { publicationDraft("Synthetic \($0)", year: 2026, month: 10, day: 1) }
    let projection = publicationProjection(drafts)
    let selected = drafts[39]
    let ancestors = try XCTUnwrap(projection.ancestorsByDraftID[selected.id])
    let otherYear = publicationDraft("Other year", year: 2025, month: 9, day: 1)
    let universe = publicationProjection(drafts + [otherYear])
    let priorUserChoices = Set(try XCTUnwrap(universe.ancestorsByDraftID[otherYear.id]))
    var state = WritingDraftFolderExpansionState(initiallyExpandedFolderIDs: priorUserChoices)
    XCTAssertEqual(ancestors.count, 2)
    // A search matches only 2026. Reconciliation uses the full source tree,
    // retaining the user's open 2025 year and month while they are hidden.
    state.reconcile(validFolderIDs: universe.allNodeIDs)
    state.revealSearchResultAncestors(projection.allNodeIDs)
    XCTAssertEqual(state.expandedFolderIDs, projection.allNodeIDs.union(priorUserChoices))
    state.clearTransientReveal()
    XCTAssertEqual(state.expandedFolderIDs, priorUserChoices)
    state.revealAncestorsForSelection(ancestors)
    let loadedIDs = Set(drafts.map(\.id))
    let revealed = projection.entries(
      loadedDraftIDs: loadedIDs, expandedNodeIDs: state.expandedFolderIDs)
    XCTAssertEqual(revealed.compactMap { $0.row?.draft.id }, drafts.map(\.id))
    XCTAssertEqual(revealed.last?.row?.index, 39)
    state.toggle(ancestors[0])
    XCTAssertEqual(
      projection.entries(loadedDraftIDs: loadedIDs, expandedNodeIDs: state.expandedFolderIDs).count,
      1)
    XCTAssertTrue(state.userExpandedFolderIDs.contains(ancestors[1]))
  }

  func testPublicationHeadersUseSuppliedLocaleCalendarAndTimeZone() throws {
    let draft = publicationDraft("UTC new year", year: 2026, month: 1, day: 1)
    var calendar = publicationCalendar
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 60 * 60))
    let locale = Locale(identifier: "fr_FR")
    let projection = publicationProjection([draft], calendar: calendar, locale: locale)
    let month = projection.roots[0].children[0]
    let start = try XCTUnwrap(month.periodStart)
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("MMMM")

    XCTAssertEqual(calendar.component(.year, from: start), 2025)
    XCTAssertEqual(calendar.component(.month, from: start), 12)
    XCTAssertEqual(month.title, formatter.string(from: start))
  }

  @MainActor
  func testCalendarHostUsesSavedBodyWithoutFlushingPendingEditorText() async throws {
    let store = try makeCalendarStore()
    let date = publicationCalendar.date(from: DateComponents(year: 2026, month: 10, day: 31))!
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Saved snapshot", date: date,
      articleDateIsTrusted: true, bodyMarkdown: "一二三")
    store.setDrafts([draft])
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    let staged = store.stageDraftBody("一二三四五六七八九十", for: draft.id, baseRevision: buffer.revision)
    XCTAssertEqual(staged?.wasAccepted, true)
    // Hold the unsaved fixture steady while the detached calendar read runs.
    store.draftBodyCommitTasks[draft.id]?.cancel()
    defer { store.discardDraftBodyEditorBuffer(for: draft.id) }
    let host = WritingCalendarHost(
      store: store, profile: store.activeProfile, scope: .site(store.activeProfileID),
      onOpenDraft: { _ in })

    let report = await host.calendarView.loadMonth(date, date, date, TimeZone(secondsFromGMT: 0)!)

    XCTAssertEqual(report.rangeArticles.map(\.id), [draft.id])
    XCTAssertEqual(report.rangeArticles.first?.currentWritingUnits, 3)
    XCTAssertEqual(store.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertTrue(store.draftBodyEditorBuffer(for: draft.id).isDirty)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, "一二三四五六七八九十")
    XCTAssertNil(store.drafts.first?.writingActivity)
  }

  @MainActor
  func testCalendarHostRechecksPrivacyAndDeletionUsingPreviouslyCreatedActions() async throws {
    let store = try makeCalendarStore()
    let date = publicationCalendar.date(from: DateComponents(year: 2026, month: 10, day: 31))!
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Synthetic private article", date: date,
      articleDateIsTrusted: true, visibility: .private, bodyMarkdown: "一二三")
    store.setDrafts([draft])
    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: false))
    var opened: [UUID] = []
    let host = WritingCalendarHost(
      store: store, profile: store.activeProfile, scope: .site(store.activeProfileID),
      onOpenDraft: { opened.append($0) })
    let calendar = host.calendarView
    let visible = await calendar.loadMonth(date, date, date, TimeZone(secondsFromGMT: 0)!)
    XCTAssertEqual(visible.rangeArticles.map(\.id), [draft.id])
    calendar.onOpenDraft(draft.id)
    XCTAssertEqual(opened, [draft.id])

    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: true))
    calendar.onOpenDraft(draft.id)
    let hidden = await calendar.loadMonth(date, date, date, TimeZone(secondsFromGMT: 0)!)
    XCTAssertTrue(hidden.rangeArticles.isEmpty)
    XCTAssertTrue(hidden.writingChanges.isEmpty)
    XCTAssertTrue(hidden.days.allSatisfy { $0.archivedArticles.isEmpty })
    XCTAssertEqual(opened, [draft.id])

    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: false))
    store.setDrafts([])
    calendar.onOpenDraft(draft.id)
    XCTAssertEqual(opened, [draft.id])
  }

  @MainActor
  private func makeCalendarStore() throws -> WorkbenchStore {
    let root = TestTemporaryDirectory.rootURL
      .appendingPathComponent("writing-calendar-host-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    addTeardownBlock { @MainActor in
      await store.waitForPendingSave()
      try FileManager.default.removeItem(at: root)
    }
    return store
  }

  private var publicationCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }

  private func publicationDraft(
    _ title: String, year: Int, month: Int, day: Int, trusted: Bool = true
  ) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
      title: title,
      date: publicationCalendar.date(from: DateComponents(year: year, month: month, day: day))!,
      articleDateIsTrusted: trusted
    )
  }

  private func publicationProjection(
    _ drafts: [ArticleDraft], maskedIDs: Set<UUID> = [],
    calendar: Calendar? = nil, locale: Locale = Locale(identifier: "en_US")
  ) -> WritingDraftPublicationDateProjection {
    let profile = SiteProfile(
      id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
      name: "Synthetic site", contentRoot: "content", markdownPathPattern: "content/{slug}.md"
    )
    let service = WritingCalendarService()
    return WritingDraftPublicationDateProjection(
      filteredDrafts: drafts, calendar: calendar ?? publicationCalendar, locale: locale,
      publicationDate: {
        maskedIDs.contains($0.id) ? nil : service.publicationDate(for: $0, profile: profile)
      }
    )
  }
}

extension WritingHomeExperienceTests {
  func testOnlyTheLastRelatedPublicationDeterminesFailureAndIncludesBatchItems() {
    let site = UUID()
    let article = UUID()
    let other = UUID()
    let failed = ReleaseRecord(
      kind: .remotePublishFailure, title: "Failed", summary: "", siteProfileID: site,
      draftID: article,
      batchItems: [
        .init(draftID: other, draftTitle: "Second", markdownPath: "b.md", changedPaths: ["b.md"])
      ],
      createdAt: Date(timeIntervalSince1970: 10))
    let saved = ReleaseRecord(
      kind: .localWrite, title: "Saved", summary: "", siteProfileID: site,
      draftID: article, createdAt: Date(timeIntervalSince1970: 20))
    var success = saved
    success.kind = .remoteDirectCommit
    XCTAssertEqual(
      WritingHomeAttention.failedPublications([saved, failed], site: site), [article, other])
    XCTAssertEqual(WritingHomeAttention.failedPublications([failed, success], site: site), [other])
    XCTAssertTrue(WritingHomeAttention.failedPublications([failed], site: UUID()).isEmpty)
  }

  func testHomeAlertsAndRecoveryUseOnlyVisibleArticlesFromTheCurrentScope() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let site = store.activeProfileID
    let save = ArticleDraft(siteProfileID: site, title: "Save", slug: "save")
    let publish = ArticleDraft(siteProfileID: site, title: "Release", slug: "release")
    let hidden = ArticleDraft(siteProfileID: site, title: "Secret", visibility: .private)
    let foreign = ArticleDraft(siteProfileID: UUID(), title: "Elsewhere")
    let local = ArticleDraft(siteProfileID: site, scope: .general, title: "Local")
    store.setDrafts([save, publish, hidden, foreign, local])
    store.siteDraftFileSaveStates = [
      save.id: .failed(repositoryPath: "path", message: "Sensitive details"),
      hidden.id: .failed(repositoryPath: "path", message: "Private"),
    ]
    store.setReleaseRecords([
      .init(
        kind: .remotePublishFailure, title: "Failed", summary: "", siteProfileID: site,
        draftID: publish.id)
    ])
    let rows = WritingHomeAttention.articles(in: store)
    XCTAssertEqual(Set(rows.map(\.id)), [save.id, publish.id])
    XCTAssertEqual(rows.first { $0.id == save.id }?.issue, .save)
    XCTAssertEqual(rows.first { $0.id == publish.id }?.issue, .publish)
    let recoveries = [save, hidden, foreign, local].map {
      DraftRecoveryRecord(draft: $0, recoveredBodyMarkdown: "Recovery")
    }
    XCTAssertEqual(
      recoveries.filter { WritingHomeAttention.includes($0, in: store) }.map(\.id), [save.id])
    store.setDraftListContentScope(.general)
    XCTAssertEqual(WritingHomeAttention.articles(in: store).map(\.id), [local.id])
    XCTAssertEqual(
      recoveries.filter { WritingHomeAttention.includes($0, in: store) }.map(\.id), [local.id])
    await store.waitForPendingSave()
  }
}
