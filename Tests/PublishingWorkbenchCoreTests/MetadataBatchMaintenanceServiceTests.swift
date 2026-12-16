import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class MetadataBatchMaintenanceServiceTests: XCTestCase {
  private let service = MetadataBatchMaintenanceService()

  func testRecoveryCoverageRequiresEveryArticleAndCountsRetainedSnapshotsAtCapacity() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let drafts = (0...DraftLifecycleService.maximumTotalVersions).map {
      ArticleDraft(siteProfileID: store.activeProfileID, title: "Article \($0)")
    }
    store.setDrafts(drafts)
    XCTAssertNil(store.prepareRetainedBatchRecoveryVersions(for: Set(drafts.map(\.id))))
    XCTAssertTrue(store.draftVersions.isEmpty)
    let supported = Array(drafts.prefix(DraftLifecycleService.maximumTotalVersions))
    store.setDrafts(supported)
    XCTAssertEqual(
      store.prepareRetainedBatchRecoveryVersions(for: Set(supported.map(\.id))), supported.count)
    XCTAssertEqual(
      BatchRecoveryCoverage.count(drafts: supported, versions: store.draftVersions), supported.count
    )
  }

  func testRenameToExistingValueMergesAndDeduplicatesOnlyMatchingArticles() {
    let profileID = UUID()
    let matching = ArticleDraft(siteProfileID: profileID, title: "匹配", tags: ["旧标签", "保留", "新标签"])
    let untouched = ArticleDraft(siteProfileID: profileID, title: "不匹配", tags: ["保留"])

    let plan = service.plan(
      drafts: [matching, untouched],
      field: .tags,
      operation: .rename(source: "旧标签", destination: "新标签")
    )

    XCTAssertEqual(plan.applicablePreviews.map(\.documentID), [matching.id])
    XCTAssertEqual(plan.applicablePreviews.first?.originalValues, ["旧标签", "保留", "新标签"])
    XCTAssertEqual(plan.applicablePreviews.first?.proposedValues, ["新标签", "保留"])
  }

  func testAddAndRemoveNormalizeInputAndPreserveOrder() {
    XCTAssertEqual(
      service.applying(.add("新闻，新闻, 推荐"), to: ["现有"]),
      ["现有", "新闻", "推荐"]
    )
    XCTAssertEqual(
      service.applying(.remove("新闻"), to: ["新闻", "保留", "新闻"]),
      ["保留"]
    )
  }

  func testFillEmptyRequiresAnEntirelyBlankFieldAndAnActualValue() {
    let fill = MetadataBatchMaintenanceOperation.fillEmpty(" Swift，swift, Café\nCafe ")
    XCTAssertEqual(service.applying(fill, to: []), ["Swift", "Café"])
    XCTAssertEqual(service.applying(fill, to: [" ", "\n"]), ["Swift", "Café"])
    let populated = ["", "已有", "Swift", "swift"]
    XCTAssertEqual(service.applying(fill, to: populated), populated)
    XCTAssertEqual(service.applying(.fillEmpty(", ，\n"), to: [" "]), [" "])
    XCTAssertEqual(service.applying(.add("swift"), to: populated), populated)
    XCTAssertEqual(
      service.applying(.rename(source: "无", destination: "新"), to: populated), populated)
    XCTAssertEqual(
      service.applying(.rename(source: "已有", destination: "新"), to: populated),
      ["", "新", "Swift", "swift"])
  }

  func testRefreshingPreviewDoesNotOptInDeselectedOrNewlyEligibleArticles() {
    let profile = UUID()
    let first = ArticleDraft(siteProfileID: profile, title: "A")
    let second = ArticleDraft(siteProfileID: profile, title: "B")
    var third = ArticleDraft(siteProfileID: profile, title: "C", tags: ["已有"])
    let initial = service.plan(
      drafts: [first, second, third], field: .tags, operation: .fillEmpty("Swift"))
    XCTAssertEqual(initial.selection(refreshing: nil, selectedDraftIDs: []), [first.id, second.id])
    third.tags = []
    let refreshed = service.plan(
      drafts: [first, second, third], field: .tags, operation: .fillEmpty("Swift"))
    XCTAssertEqual(
      refreshed.selection(refreshing: initial, selectedDraftIDs: [first.id]), [first.id])
    XCTAssertTrue(refreshed.selection(refreshing: initial, selectedDraftIDs: []).isEmpty)
  }

  func testFillEmptyWritesOnlyChosenChangesAndRetainsAnOriginalForEach() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "A", tags: ["保留"], bodyMarkdown: "正文")
    let second = ArticleDraft(siteProfileID: store.activeProfileID, title: "B")
    let third = ArticleDraft(siteProfileID: store.activeProfileID, title: "C", categories: ["已有"])
    store.setDrafts([first, second, third])
    let plan = service.plan(
      drafts: store.drafts, field: .categories, operation: .fillEmpty("专题，速记"))
    XCTAssertEqual(Set(plan.applicablePreviews.map(\.documentID)), [first.id, second.id])
    XCTAssertEqual(
      store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: [first.id, third.id]),
      .applied(changedCount: 1, versionCount: 1))
    let saved = try XCTUnwrap(store.draft(for: first.id))
    XCTAssertEqual(saved.categories, ["专题", "速记"])
    XCTAssertEqual(saved.tags, first.tags)
    XCTAssertEqual(saved.bodyMarkdown, first.bodyMarkdown)
    XCTAssertEqual(store.draft(for: second.id)?.categories, [])
    XCTAssertEqual(store.draft(for: third.id)?.categories, ["已有"])
    XCTAssertEqual(BatchRecoveryCoverage.count(drafts: [first], versions: store.draftVersions), 1)
    XCTAssertEqual(store.reviewMetadataBatch(plan).conflicts, [first.id])
    let versions = store.draftVersions
    XCTAssertEqual(
      store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: [first.id, second.id]),
      .conflicts([first.id]))
    XCTAssertEqual(store.draftVersions, versions)
    XCTAssertEqual(store.draft(for: second.id)?.categories, [])
  }

  func testMaskedOrOffSiteDraftCannotBeUpdatedFromAnOldPreview() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let site = store.activeProfileID
    let hidden = ArticleDraft(siteProfileID: site, title: "Hidden", visibility: .private)
    var local = ArticleDraft(siteProfileID: site, title: "Local")
    local.assignToGeneralDraft()
    let visible = ArticleDraft(siteProfileID: site, title: "Visible")
    store.setDrafts([hidden, visible, local])
    let ids = Set(store.drafts.map(\.id))
    store.updatePrivacySettings(.init(masksPrivateContent: false))
    let plan = service.plan(
      drafts: store.metadataBatchCandidates(in: ids), field: .tags, operation: .fillEmpty("Swift"))
    XCTAssertEqual(Set(plan.applicablePreviews.map(\.documentID)), ids)
    store.updatePrivacySettings(.init(masksPrivateContent: true))
    XCTAssertEqual(Set(store.metadataBatchCandidates(in: ids).map(\.id)), [visible.id, local.id])
    XCTAssertEqual(store.reviewMetadataBatch(plan).unavailable, [hidden.id])
    XCTAssertEqual(
      store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: ids), .unavailable([hidden.id]))
    XCTAssertEqual(store.draft(for: visible.id)?.tags, [])
    XCTAssertEqual(store.draft(for: hidden.id)?.tags, [])
    _ = store.createProfile(named: "Other")
    XCTAssertEqual(store.metadataBatchCandidates(in: ids).map(\.id), [local.id])
    XCTAssertEqual(
      store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: [visible.id]),
      .unavailable([visible.id]))
  }

  func testPlanCapturesOnlyRequestedField() {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "文章",
      tags: ["标签"],
      categories: ["旧分类"],
      bodyMarkdown: "正文不得进入计划"
    )
    let plan = service.plan(
      drafts: [draft],
      field: .categories,
      operation: .rename(source: "旧分类", destination: "新分类")
    )

    XCTAssertEqual(plan.previews.single?.originalValues, ["旧分类"])
    XCTAssertEqual(plan.previews.single?.proposedValues, ["新分类"])
  }

  func testStoreRejectsEntireBatchWhenOneFieldBaselineConflicts() throws {
    let persistenceURL = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var first = try XCTUnwrap(store.selectedDraft)
    first.tags = ["旧标签"]
    store.updateDraft(first)
    store.createDraft()
    var second = try XCTUnwrap(store.selectedDraft)
    second.tags = ["旧标签"]
    store.updateDraft(second)
    XCTAssertTrue(store.flushPendingChanges())

    let plan = service.plan(
      drafts: [first, second],
      field: .tags,
      operation: .rename(source: "旧标签", destination: "新标签")
    )
    second.tags = ["已在别处修改"]
    store.updateDraft(second)
    XCTAssertTrue(store.flushPendingChanges())
    let versionsBefore = store.draftVersions

    let outcome = store.applyMetadataBatchMaintenance(
      plan,
      selectedDraftIDs: Set([first.id, second.id])
    )

    XCTAssertEqual(outcome, .conflicts([second.id]))
    XCTAssertEqual(store.draft(for: first.id)?.tags, ["旧标签"])
    XCTAssertEqual(store.draft(for: second.id)?.tags, ["已在别处修改"])
    XCTAssertEqual(store.draftVersions, versionsBefore)
  }

  func testStoreDoesNotApplyMetadataWhenPreflightSaveFails() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "MetadataBatchMaintenanceBlocked-\(UUID().uuidString)", isDirectory: true)
    let blockingParentURL = rootURL.appendingPathComponent("not-a-directory")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try Data("block".utf8).write(to: blockingParentURL)
    let persistenceURL = blockingParentURL.appendingPathComponent("workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.tags = ["原标签"]
    store.updateDraft(draft)
    let plan = service.plan(
      drafts: [draft],
      field: .tags,
      operation: .add("新标签")
    )
    let versionsBefore = store.draftVersions

    let outcome = store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: [draft.id])

    XCTAssertEqual(outcome, .preflightPersistenceFailed)
    XCTAssertEqual(store.draft(for: draft.id)?.tags, ["原标签"])
    XCTAssertEqual(store.draftVersions, versionsBefore)
  }

  func testStoreSuccessPreservesBodyAndUnmanagedFrontMatterSource() throws {
    let persistenceURL = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var draft = try XCTUnwrap(store.selectedDraft)
    let sourceBody = "---\ncustom_front_matter: keep-me\n---\n\n正文保持原样"
    draft.tags = ["旧标签"]
    draft.bodyMarkdown = sourceBody
    draft.authors = ["作者保持原样"]
    store.updateDraft(draft)
    XCTAssertTrue(store.flushPendingChanges())
    let baseline = try XCTUnwrap(store.draft(for: draft.id))
    let plan = service.plan(
      drafts: [baseline],
      field: .tags,
      operation: .rename(source: "旧标签", destination: "新标签")
    )

    let outcome = store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: [baseline.id])
    let updated = try XCTUnwrap(store.draft(for: baseline.id))

    guard case .applied(changedCount: 1, versionCount: _) = outcome else {
      return XCTFail("Expected a successful metadata batch, got \(outcome)")
    }
    XCTAssertEqual(updated.tags, ["新标签"])
    XCTAssertEqual(updated.bodyMarkdown, sourceBody)
    XCTAssertEqual(updated.authors, ["作者保持原样"])
    XCTAssertEqual(updated.repositoryBinding, baseline.repositoryBinding)
  }

  private func temporaryPersistenceURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "MetadataBatchMaintenanceTests-\(UUID().uuidString)", isDirectory: true
      )
      .appendingPathComponent("workbench.json")
  }
}

extension Array {
  fileprivate var single: Element? { count == 1 ? first : nil }
}
