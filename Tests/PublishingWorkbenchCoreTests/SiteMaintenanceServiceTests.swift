import XCTest

@testable import PublishingWorkbenchCore

final class SiteMaintenanceServiceTests: XCTestCase {
  func testReportBuildsTaxonomyStaleArticlesAndLinkAudit() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let now = date(year: 2026, month: 7, day: 6)
    let oldDraftID = UUID(uuidString: "9B12FDF0-BAC6-42B9-87F0-08D00B0838A6")!
    let newDraftID = UUID(uuidString: "9C3A4144-064E-4EA8-8E09-68B8FE292C3F")!
    let privateDraftID = UUID(uuidString: "E3406F03-2E14-4DDC-83DC-AF9295A0B9CC")!

    let old = ArticleDraft(
      id: oldDraftID,
      siteProfileID: profile.id,
      title: "旧文",
      date: date(year: 2025, month: 1, day: 1),
      slug: "old-note",
      tags: ["Swift"],
      categories: [],
      draft: false,
      summary: "旧文摘要",
      bodyMarkdown: "[新文](/posts/new-note/) [缺失](/posts/missing-note/) [go](https://example.com)",
      status: .published,
      updatedAt: date(year: 2025, month: 12, day: 1)
    )
    let newer = ArticleDraft(
      id: newDraftID,
      siteProfileID: profile.id,
      title: "新文",
      date: date(year: 2026, month: 6, day: 15),
      slug: "new-note",
      tags: ["Swift", "Mac"],
      categories: ["Tech"],
      draft: false,
      summary: "新文摘要",
      bodyMarkdown: "正文",
      status: .ready,
      updatedAt: date(year: 2026, month: 6, day: 20)
    )
    let privateDraft = ArticleDraft(
      id: privateDraftID,
      siteProfileID: profile.id,
      title: "私密",
      date: date(year: 2026, month: 6, day: 20),
      slug: "private",
      tags: [],
      categories: [],
      visibility: .private,
      bodyMarkdown: "私密正文"
    )

    let report = SiteMaintenanceService(calendar: utcCalendar).report(
      drafts: [old, newer, privateDraft],
      profile: profile,
      releaseRecords: [],
      now: now
    )

    XCTAssertEqual(report.draftCount, 3)
    XCTAssertEqual(report.publicDraftCount, 2)
    XCTAssertEqual(report.privateDraftCount, 1)
    XCTAssertEqual(report.readyCount, 1)
    XCTAssertEqual(report.tagSummary.missingCount, 1)
    XCTAssertEqual(report.categorySummary.missingCount, 2)
    XCTAssertEqual(report.tagSummary.entries.first?.name, "Swift")
    XCTAssertEqual(report.tagSummary.entries.first?.count, 2)
    XCTAssertEqual(report.staleArticles.map(\.draftID), [oldDraftID])
    XCTAssertEqual(report.relationSuggestions.count, 1)
    XCTAssertEqual(report.relationSuggestions.first?.sourceDraftID, newDraftID)
    XCTAssertEqual(report.relationSuggestions.first?.targetDraftID, oldDraftID)
    XCTAssertEqual(report.relationSuggestions.first?.sharedLabels, ["Swift"])
    XCTAssertEqual(report.linkAuditItems.count, 2)
    XCTAssertTrue(
      report.linkAuditItems.contains {
        $0.target == "/posts/missing-note/" && $0.severity == .warning
      })
    XCTAssertTrue(
      report.linkAuditItems.contains { $0.target == "https://example.com" && $0.severity == .info })
    XCTAssertEqual(report.actionItems.first?.kind, .staleArticle)
    XCTAssertEqual(report.actionItems.first?.priority, .high)
    XCTAssertEqual(report.actionItems.first?.draftID, oldDraftID)
    XCTAssertTrue(report.actionItems.contains { $0.kind == .linkAudit && $0.draftID == oldDraftID })
    XCTAssertTrue(report.actionItems.contains { $0.kind == .taxonomy && $0.title == "补齐缺失标签" })
    XCTAssertTrue(
      report.actionItems.contains { $0.kind == .relationSuggestion && $0.priority == .low })
    XCTAssertEqual(report.healthSummary.level, .urgent)
    XCTAssertLessThan(report.healthSummary.score, 45)
    XCTAssertTrue(report.healthSummary.drivers.contains { $0.contains("高优先级维护项") })
    XCTAssertTrue(report.healthSummary.drivers.contains { $0.contains("链接风险") })
    XCTAssertTrue(report.healthSummary.nextAction.contains("复查旧文：旧文"))
  }

  func testReportBuildsStableMaintenanceHealthSummaryAcrossPublicationGap() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let now = date(year: 2026, month: 7, day: 6)
    let first = ArticleDraft(
      siteProfileID: profile.id,
      title: "近期维护",
      date: date(year: 2026, month: 5, day: 2),
      slug: "recent-maintenance",
      tags: ["维护"],
      categories: ["工具"],
      draft: false,
      summary: "近期维护摘要",
      bodyMarkdown: "正文里链接到 [维护复盘](/posts/maintenance-review/)。",
      status: .published,
      updatedAt: date(year: 2026, month: 7, day: 3)
    )
    let second = ArticleDraft(
      siteProfileID: profile.id,
      title: "维护复盘",
      date: date(year: 2026, month: 5, day: 4),
      slug: "maintenance-review",
      tags: ["维护"],
      categories: ["工具"],
      draft: false,
      summary: "维护复盘摘要",
      bodyMarkdown: "正文里链接到 [近期维护](/posts/recent-maintenance/)。",
      status: .published,
      updatedAt: date(year: 2026, month: 7, day: 4)
    )

    let report = SiteMaintenanceService(calendar: utcCalendar).report(
      drafts: [first, second],
      profile: profile,
      releaseRecords: [
        ReleaseRecord(
          kind: .remoteDirectCommit,
          title: "线上提交：近期维护",
          summary: "GitHub · main",
          siteProfileID: profile.id,
          createdAt: date(year: 2026, month: 7, day: 3)
        )
      ],
      now: now
    )

    XCTAssertEqual(report.healthSummary.level, .stable)
    XCTAssertEqual(report.healthSummary.score, 100)
    XCTAssertTrue(
      report.healthSummary.drivers.contains(CoreL10n.text("分类和链接审计未发现阻断项"))
    )
    XCTAssertEqual(report.healthSummary.nextAction, "保持当前维护节奏，发布后继续记录操作日志。")
  }

  func testMaintenanceActionItemClipboardMarkdownIncludesTaskChecklist() {
    let item = MaintenanceActionItem(
      id: "link-test",
      kind: .linkAudit,
      priority: .high,
      title: "修复空链接：旧文",
      summary: "链接目标为空。",
      detail: "/missing-page/",
      draftID: UUID(),
      targetPath: "/missing-page/",
      systemImage: "xmark.octagon"
    )

    let markdown = item.clipboardMarkdown

    XCTAssertTrue(markdown.contains("# 维护任务：修复空链接：旧文"))
    XCTAssertTrue(markdown.contains("- 类型：链接审计"))
    XCTAssertTrue(markdown.contains("- 优先级：高"))
    XCTAssertTrue(markdown.contains("- 目标路径：/missing-page/"))
    XCTAssertTrue(markdown.contains("## 处理清单"))
    XCTAssertTrue(markdown.contains("确认链接目标是否仍然有效"))
  }

  func testReportSuggestsInternalLinksFromSharedTaxonomy() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let sourceID = UUID(uuidString: "76A794A0-852C-4D7A-B472-AFDABCA1B0B3")!
    let targetID = UUID(uuidString: "8E6B7E40-00A7-4B99-8385-EA02614BA520")!
    let alreadyLinkedID = UUID(uuidString: "60776684-9831-4586-AEF9-C3BF8943F4E0")!
    let unpublishedTargetID = UUID(uuidString: "88E96C5A-F9D4-46CB-9647-E6428F05290C")!

    let source = ArticleDraft(
      id: sourceID,
      siteProfileID: profile.id,
      title: "Mac 发布流程",
      date: date(year: 2026, month: 7, day: 1),
      slug: "mac-publish-flow",
      tags: ["Swift", "发布"],
      categories: ["工具"],
      draft: false,
      bodyMarkdown: "正文里已经链接了 [清单](/release-checklist/)。",
      status: .ready
    )
    let target = ArticleDraft(
      id: targetID,
      siteProfileID: profile.id,
      title: "SwiftUI 工作台",
      date: date(year: 2026, month: 6, day: 20),
      slug: "swiftui-workbench",
      tags: ["Swift"],
      categories: ["工具"],
      draft: false,
      bodyMarkdown: "正文",
      status: .published
    )
    let alreadyLinked = ArticleDraft(
      id: alreadyLinkedID,
      siteProfileID: profile.id,
      title: "发布清单",
      date: date(year: 2026, month: 6, day: 18),
      slug: "release-checklist",
      tags: ["发布"],
      categories: ["工具"],
      draft: false,
      bodyMarkdown: "正文",
      status: .published
    )
    let unpublishedTarget = ArticleDraft(
      id: unpublishedTargetID,
      siteProfileID: profile.id,
      title: "未上线 Swift 文章",
      date: date(year: 2026, month: 6, day: 22),
      slug: "unpublished-swift",
      tags: ["Swift"],
      categories: ["工具"],
      draft: false,
      bodyMarkdown: "正文",
      status: .ready
    )

    let report = SiteMaintenanceService().report(
      drafts: [source, target, alreadyLinked, unpublishedTarget],
      profile: profile,
      releaseRecords: [],
      now: date(year: 2026, month: 7, day: 6)
    )

    XCTAssertTrue(
      report.relationSuggestions.contains {
        $0.sourceDraftID == sourceID
          && $0.targetDraftID == targetID
          && $0.targetPath == "/swiftui-workbench/"
          && $0.sharedLabels == ["Swift", "工具"]
      })
    XCTAssertFalse(
      report.relationSuggestions.contains {
        $0.sourceDraftID == sourceID && $0.targetDraftID == alreadyLinkedID
      })
    XCTAssertFalse(
      report.relationSuggestions.contains {
        $0.sourceDraftID == sourceID && $0.targetDraftID == unpublishedTargetID
      })
  }

  func testReportIncludesRecentReleaseRecordsAsOperationLog() {
    let profile = SiteProfile.defaultProfile
    let record = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上提交：维护测试",
      summary: "GitHub · main · 1 个文件",
      siteProfileID: profile.id,
      createdAt: date(year: 2026, month: 7, day: 1)
    )

    let report = SiteMaintenanceService().report(
      drafts: [],
      profile: profile,
      releaseRecords: [record],
      now: date(year: 2026, month: 7, day: 6)
    )

    XCTAssertEqual(report.operationLogEntries.count, 1)
    XCTAssertEqual(report.operationLogEntries.first?.id, record.id)
    XCTAssertEqual(
      report.operationLogEntries.first?.systemImage,
      ReleaseRecordKind.remoteDirectCommit.systemImage)
  }

  func testReportIncludesRecordedMaintenanceOperationsInOperationLog() {
    let profile = SiteProfile.defaultProfile
    let maintenanceRecord = MaintenanceOperationRecord(
      profileID: profile.id,
      actionKind: .linkAudit,
      actionTitle: "修复链接：旧文",
      summary: "已确认缺失内链并补充目标页面。",
      targetPath: "content/posts/old.md",
      createdAt: date(year: 2026, month: 7, day: 5)
    )
    let releaseRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上提交：维护测试",
      summary: "GitHub · main · 1 个文件",
      siteProfileID: profile.id,
      createdAt: date(year: 2026, month: 7, day: 1)
    )

    let report = SiteMaintenanceService().report(
      drafts: [],
      profile: profile,
      releaseRecords: [releaseRecord],
      maintenanceOperationRecords: [maintenanceRecord],
      now: date(year: 2026, month: 7, day: 6)
    )

    XCTAssertEqual(report.operationLogEntries.map(\.id), [maintenanceRecord.id, releaseRecord.id])
    XCTAssertEqual(report.operationLogEntries.first?.title, "维护处理：修复链接：旧文")
    XCTAssertEqual(
      report.operationLogEntries.first?.systemImage, MaintenanceActionKind.linkAudit.systemImage)
    XCTAssertEqual(report.operationLogEntries.first?.summary, "已确认缺失内链并补充目标页面。")
    XCTAssertEqual(report.operationLogEntries.last?.title, "线上提交：维护测试")
  }

  @MainActor
  func testStoreRecordsMaintenanceOperationAndPersistsItAcrossReloads() async throws {
    let url = try temporaryPersistenceURL()
    let profile = SiteProfile.defaultProfile
    _ = try WorkbenchPersistence(fileURL: url).save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [],
        releaseRecords: []
      )
    )

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let item = MaintenanceActionItem(
      id: "link-old",
      kind: .linkAudit,
      priority: .high,
      title: "修复链接：旧文",
      summary: "缺失内链需要处理。",
      detail: "/missing-page/",
      draftID: nil,
      targetPath: "content/posts/old.md",
      systemImage: MaintenanceActionKind.linkAudit.systemImage
    )

    let record = store.recordMaintenanceOperation(for: item, summary: "已修复缺失内链。")

    XCTAssertEqual(store.publishActionMessage, "已记录维护操作。")
    XCTAssertEqual(store.maintenanceOperationRecords.first?.id, record.id)
    await store.refreshSiteMaintenanceSnapshot(force: true)
    let report = try XCTUnwrap(store.siteMaintenanceSnapshot?.report)
    XCTAssertTrue(report.operationLogEntries.contains { $0.id == record.id })

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(reloaded.maintenanceOperationRecords.contains { $0.id == record.id })
    await reloaded.refreshSiteMaintenanceSnapshot(force: true)
    let reloadedReport = try XCTUnwrap(reloaded.siteMaintenanceSnapshot?.report)
    XCTAssertTrue(
      reloadedReport.operationLogEntries.contains {
        $0.title == "维护处理：修复链接：旧文" && $0.summary == "已修复缺失内链。"
      })
  }

  @MainActor
  func testManualArticleDateEditSurvivesMaintenanceRefreshAndReload() async throws {
    let url = try temporaryPersistenceURL()
    let profile = SiteProfile.defaultProfile
    let draftID = UUID(uuidString: "45AFB1C2-F2BB-4C03-8E1D-BC8892865F21")!
    let oldDate = date(year: 2020, month: 1, day: 1)
    let futureDate = date(year: 2099, month: 11, day: 18)
    let readyDraft = ArticleDraft(
      id: draftID,
      siteProfileID: profile.id,
      title: "手动日期文章",
      date: oldDate,
      slug: "manual-article-date",
      tags: ["维护"],
      categories: ["工具"],
      bodyMarkdown: "正文",
      status: .ready,
      updatedAt: oldDate
    )
    let futureDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "未来日期文章",
      date: futureDate,
      slug: "future-article-date",
      tags: ["维护"],
      categories: ["工具"],
      bodyMarkdown: "未来正文",
      status: .ready,
      updatedAt: oldDate
    )
    _ = try WorkbenchPersistence(fileURL: url).save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [readyDraft, futureDraft],
        releaseRecords: []
      )
    )

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    await store.refreshSiteMaintenanceSnapshot(force: true)
    XCTAssertNotNil(store.siteMaintenanceSnapshot)
    XCTAssertEqual(store.drafts.first { $0.id == draftID }?.date, oldDate)
    XCTAssertEqual(store.drafts.first { $0.id == futureDraft.id }?.date, futureDate)

    let editedDate = date(year: 2026, month: 12, day: 31)
    var editedDraft = try XCTUnwrap(store.drafts.first { $0.id == draftID })
    editedDraft.date = editedDate
    store.updateDraft(editedDraft)
    await store.refreshSiteMaintenanceSnapshot(force: true)
    XCTAssertEqual(store.drafts.first { $0.id == draftID }?.date, editedDate)
    XCTAssertEqual(store.drafts.first { $0.id == draftID }?.bodyMarkdown, "正文")

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.drafts.first { $0.id == draftID }?.date, editedDate)
    XCTAssertEqual(reloaded.drafts.first { $0.id == futureDraft.id }?.date, futureDate)
  }

  func testOperationLogIsScopedToCurrentProfileAndKeepsLegacyRecords() {
    let profile = SiteProfile.defaultProfile
    let otherProfileID = UUID()
    let currentRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "当前站点发布",
      summary: "GitHub · main · 1 个文件",
      siteProfileID: profile.id,
      createdAt: date(year: 2026, month: 7, day: 3)
    )
    let legacyRecord = ReleaseRecord(
      kind: .directCommit,
      title: "旧版无站点记录",
      summary: "本地 · main · 1 个文件",
      siteProfileID: nil,
      createdAt: date(year: 2026, month: 7, day: 4)
    )
    let otherRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "其他站点发布",
      summary: "GitLab · main · 1 个文件",
      siteProfileID: otherProfileID,
      createdAt: date(year: 2026, month: 7, day: 1)
    )

    let report = SiteMaintenanceService().report(
      drafts: [],
      profile: profile,
      releaseRecords: [otherRecord, currentRecord, legacyRecord],
      now: date(year: 2026, month: 7, day: 6)
    )

    XCTAssertEqual(report.operationLogEntries.map(\.id), [legacyRecord.id, currentRecord.id])
    let titles = report.operationLogEntries.map(\.title)
    XCTAssertTrue(titles.contains("当前站点发布"))
    XCTAssertTrue(titles.contains("旧版无站点记录"))
    XCTAssertFalse(titles.contains("其他站点发布"))
  }

  func testLegacySnapshotDecodesWithEmptyMaintenanceOperationRecords() throws {
    let profile = SiteProfile.defaultProfile
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [],
        releaseRecords: [],
        maintenanceOperationRecords: [
          MaintenanceOperationRecord(
            profileID: profile.id,
            actionKind: .taxonomy,
            actionTitle: "补齐缺失标签",
            summary: "已补齐。"
          )
        ]
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "maintenanceOperationRecords")
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertTrue(snapshot.maintenanceOperationRecords.isEmpty)
  }

  func testRelationSuggestionScanHandlesBroadTagsFoldingNonASCIIAndNoSlashBodies() throws {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let baseDate = date(year: 2026, month: 6, day: 1)

    let publishedTargets: [ArticleDraft] = (0..<7).map { index in
      let slug: String
      if index == 5 {
        slug = "café-notes"
      } else if index == 6 {
        slug = "文章-测试"
      } else {
        slug = "target-\(index)"
      }
      let tags = index == 5 ? ["Swîft", "Architecture"] : ["Swift"]
      return ArticleDraft(
        siteProfileID: profile.id,
        title: "Target \(index)",
        date: baseDate,
        slug: slug,
        tags: tags,
        categories: ["Engineering"],
        draft: false,
        bodyMarkdown: "Published target body \(index).",
        status: .published,
        updatedAt: baseDate
      )
    }

    let sourceWithLinks = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source With Links",
      date: baseDate,
      slug: "source-with-links",
      tags: ["swift"],
      categories: ["engineering"],
      draft: false,
      bodyMarkdown:
        "Already links [zero](/posts/target-0/), "
        + "[café](/posts/cafÉ-notes/), and [cjk](/posts/文章-测试/).",
      status: .ready,
      updatedAt: baseDate
    )

    let sourceWithoutSlashes = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source Without Slashes",
      date: baseDate,
      slug: "source-no-slash",
      tags: ["SWIFT"],
      categories: [],
      draft: false,
      bodyMarkdown: "Plain body with shared tag and zero slash characters.",
      status: .ready,
      updatedAt: baseDate
    )

    let scan = SiteMaintenanceService(calendar: utcCalendar).relationSuggestionScan(
      drafts: publishedTargets + [sourceWithLinks, sourceWithoutSlashes],
      profile: profile
    )

    let linkedSuggestions = scan.suggestions
      .filter { $0.sourceDraftID == sourceWithLinks.id }
      .map(\.targetDraftID)
    XCTAssertFalse(linkedSuggestions.contains(publishedTargets[0].id))
    XCTAssertFalse(linkedSuggestions.contains(publishedTargets[5].id))
    XCTAssertFalse(linkedSuggestions.contains(publishedTargets[6].id))
    XCTAssertEqual(Set(linkedSuggestions), Set(publishedTargets[1...4].map(\.id)))

    let noSlashSuggestions = scan.suggestions
      .filter { $0.sourceDraftID == sourceWithoutSlashes.id }
      .map(\.targetDraftID)
    XCTAssertEqual(Set(noSlashSuggestions), Set(publishedTargets.map(\.id)))
  }

  private func date(year: Int, month: Int, day: Int) -> Date {
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = year
    components.month = month
    components.day = day
    return components.date!
  }

  private var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SiteMaintenanceServiceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }
}

final class ArticleLinkRecommendationTests: XCTestCase {
  private var profile: SiteProfile {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    profile.deploymentSiteURL = "https://example.com"
    return profile
  }

  private func article(_ slug: String, title: String? = nil) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: profile.id, title: title ?? slug, slug: slug, tags: ["Swift"],
      draft: false, status: .published)
  }

  private func recommendations(
    _ source: ArticleDraft, _ others: [ArticleDraft], body: String = ""
  ) throws -> [ArticleLinkRecommendation] {
    try SiteMaintenanceService().articleLinkRecommendations(
      sourceID: source.id, body: body, drafts: [source] + others, profile: profile)
  }

  func testDraftUsesSharedLabelsAndLiveTitleOrAliasMentionsWithoutCodeExamples() throws {
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "新草稿", slug: "source",
      tags: [" Swift ", "SWIFT"], categories: ["Café"], bodyMarkdown: "旧正文")
    var strongest = article("guide", title: "部署指南")
    strongest.categories = ["cafe"]
    var alias = article("pipeline", title: "构建工具")
    alias.tags = []
    alias.aliases = ["构建流水线"]
    var code = article("code", title: "指令示例")
    code.tags = []
    let tagOnly = article("notes")
    let results = try recommendations(
      source, [code, alias, tagOnly, strongest],
      body: "部署指南与构建流水线。\n\n`指令示例`\n\n```\n指令示例\n```")
    XCTAssertEqual(results.map(\.id), [strongest.id, tagOnly.id, alias.id])
    XCTAssertEqual(results.first?.sharedLabels, ["Swift", "Café"])
    XCTAssertEqual(results.first?.mentionedName, "部署指南")
    XCTAssertEqual(results.last?.mentionedName, "构建流水线")
    XCTAssertNil(results.first { $0.id == tagOnly.id }?.mentionedName)
  }

  func testExcludesCurrentArticleOtherSitesUnpublishedPrivateAndInvalidOrAmbiguousRoutes() throws {
    let source = article("source")
    var hidden = article("hidden")
    hidden.visibility = .private
    var privatePath = article("archived")
    privatePath.repositoryPath = "Private/archived.md"
    var foreign = article("foreign")
    foreign.assignToSite(UUID())
    var local = article("local")
    local.assignToGeneralDraft()
    var pending = article("pending")
    pending.status = .ready
    var draft = article("draft")
    draft.draft = true
    var unsafe = article("invalid")
    unsafe.permalink = "/posts/%2e%2e/"
    var external = article("external")
    external.permalink = "https://example.org/another-site/"
    var root = article("root")
    root.permalink = "/"
    let eligible = article("eligible")
    let others = [
      hidden, privatePath, foreign, local, pending, draft, unsafe, external, root,
      article("", title: "没有路径"), article("duplicate"), article("duplicate"), eligible,
    ]
    XCTAssertEqual(try recommendations(source, others).map(\.id), [eligible.id])
    for excluded in [hidden, privatePath, local, foreign] {
      XCTAssertTrue(try recommendations(excluded, [eligible]).isEmpty)
    }
  }

  func testSuppressesExistingLinksByRouteAliasWikiZolaSourceAndReference() throws {
    let source = article("source")
    var target = article("target", title: "目标文章")
    target.aliases = ["/old/", "曾用标题"]
    for markdown in [
      "[link](/posts/target/#part)", "[link](target.md)", "[link](@/posts/target.md#part)",
      "[link](/old/)", "[[曾用标题|别名]]", "[[目标文章#小节]]",
      "[link][ref]\n\n[ref]: /posts/target/", "<a href=\"/posts/target/\">link</a>",
      "[link](https://example.com/posts/target/?preview=1)",
    ] {
      XCTAssertTrue(try recommendations(source, [target], body: markdown).isEmpty, markdown)
    }
    for notLinked in [
      "`[link](/posts/target/)`", "![img](/posts/target/)", "https://elsewhere.com/posts/target/",
    ] {
      XCTAssertEqual(try recommendations(source, [target], body: notLinked).map(\.id), [target.id])
    }
  }

  func testCopiedMarkdownEscapesTitleAndRouteAndDisappearsOncePasted() throws {
    let source = article("source")
    var target = article("target", title: "读 [示例]\n与指南")
    target.permalink = "/notes/指引 (2)/"
    let result = try XCTUnwrap(recommendations(source, [target]).first)
    XCTAssertTrue(result.markdownLink.hasPrefix("[读 &#91;示例&#93; 与指南](/notes/"))
    XCTAssertTrue(result.markdownLink.hasSuffix("%20%282%29/)"))
    XCTAssertTrue(try recommendations(source, [target], body: result.markdownLink).isEmpty)
  }

  func testLimitAndTieOrderAreIndependentOfDraftListOrder() throws {
    let source = article("source")
    let targets = (1...7).map { article("target-\($0)") }
    let result = try recommendations(source, targets)
    XCTAssertEqual(result.map(\.id), targets.prefix(5).map(\.id))
    XCTAssertEqual(result, try recommendations(source, Array(targets.reversed())))
  }

  @MainActor
  func testLiveBufferIsReadWithoutCommittingAndOldActionsExpireSynchronously() async throws {
    let store = try TestWorkbenchFactory.makeStore()
    var source = article("source")
    var target = article("target", title: "构建指南")
    source.assignToSite(store.activeProfileID)
    target.assignToSite(store.activeProfileID)
    source.tags = []
    source.bodyMarkdown = "磁盘正文"
    store.setDrafts([source, target])
    let controller = ArticleLinkRecommendationController(store: store, sourceID: source.id)
    let staged = try XCTUnwrap(
      store.stageDraftBody(
        "参见构建指南。", for: source.id, baseRevision: 0, notifyEditorObservers: false))
    await controller.refresh()
    let item = try XCTUnwrap(controller.suggestions?.first)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, "磁盘正文")
    XCTAssertEqual(store.draftBodyEditorBuffer(for: source.id), staged.buffer)
    XCTAssertEqual(controller.validatedSuggestion(item, selectedDraftID: source.id), item)
    XCTAssertNil(controller.validatedSuggestion(item, selectedDraftID: target.id))

    store.stageDraftBody(
      item.markdownLink, for: source.id, baseRevision: staged.buffer.revision,
      notifyEditorObservers: false)
    XCTAssertNil(controller.validatedSuggestion(item, selectedDraftID: source.id))
    await controller.refresh()
    XCTAssertEqual(controller.suggestions, [])
  }

  @MainActor
  func testTargetPrivacyAndProfileChangesInvalidateRecommendations() async throws {
    let store = try TestWorkbenchFactory.makeStore()
    var source = article("source")
    var target = article("target")
    source.assignToSite(store.activeProfileID)
    target.assignToSite(store.activeProfileID)
    store.setDrafts([source, target])
    let controller = ArticleLinkRecommendationController(store: store, sourceID: source.id)
    await controller.refresh()
    let item = try XCTUnwrap(controller.suggestions?.first)
    target.visibility = .private
    store.setDrafts([source, target])
    XCTAssertNil(controller.validatedSuggestion(item, selectedDraftID: source.id))
    await controller.refresh()
    XCTAssertEqual(controller.suggestions, [])
    target.visibility = .public
    store.setDrafts([source, target])
    await controller.refresh()
    XCTAssertEqual(controller.suggestions, [item])
    _ = store.createProfile(named: "其他站点")
    XCTAssertNil(controller.validatedSuggestion(item, selectedDraftID: source.id))
    await controller.refresh()
    XCTAssertEqual(controller.suggestions, [])
  }
}
