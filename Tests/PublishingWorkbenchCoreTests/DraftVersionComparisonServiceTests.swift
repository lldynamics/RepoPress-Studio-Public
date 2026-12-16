import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingTestSupport
import XCTest

@testable import PublishingWorkbenchCore

final class DraftVersionComparisonServiceTests: XCTestCase {
  private let service = DraftVersionComparisonService()
  private let profileID = UUID()

  func testTranslationKeyOnlyChangeCanBeComparedAndRestored() {
    let previous = ArticleDraft(siteProfileID: profileID, title: "原稿")
    var current = previous
    current.translationKey = "shared-hugo-key"
    current.publishReminderAt = Date(timeIntervalSince1970: 4_000)
    let comparison = service.compare(previous: previous, current: current)
    XCTAssertTrue(comparison.hasChanges)
    XCTAssertEqual(comparison.fieldChanges.map(\.field), [.translationKey])
    let restored = service.restoringContent(from: previous, into: current)
    XCTAssertNil(restored.translationKey)
    XCTAssertEqual(restored.publishReminderAt, current.publishReminderAt)
    var older = previous
    older.translationKey = "older-key"
    XCTAssertEqual(service.restoringContent(from: older, into: current).translationKey, "older-key")
  }

  func testComparisonReportsMetadataAndAlignedBodyChanges() {
    let previous = ArticleDraft(
      siteProfileID: profileID,
      title: "旧标题",
      slug: "old-title",
      tags: ["Swift"],
      summary: "旧摘要",
      bodyMarkdown: "# 标题\n\n第一段\n保留段落\n结尾"
    )
    var current = previous
    current.title = "新标题"
    current.tags = ["Swift", "macOS"]
    current.bodyMarkdown = "# 标题\n\n第一段已更新\n保留段落\n新增段落\n结尾"

    let comparison = service.compare(previous: previous, current: current)

    XCTAssertEqual(comparison.fieldChanges.map(\.field), [.title, .tags])
    XCTAssertEqual(comparison.removedLineCount, 1)
    XCTAssertEqual(comparison.addedLineCount, 2)
    XCTAssertTrue(
      comparison.bodyLineDiffs.contains {
        $0.kind == .removed && $0.text == "第一段"
      })
    XCTAssertTrue(
      comparison.bodyLineDiffs.contains {
        $0.kind == .added && $0.text == "第一段已更新"
      })
    XCTAssertTrue(
      comparison.bodyLineDiffs.contains {
        $0.kind == .unchanged && $0.text == "保留段落"
      })
  }

  func testComparisonCollapsesDistantUnchangedLines() {
    let originalLines = (1...30).map { "第 \($0) 行" }
    var updatedLines = originalLines
    updatedLines[15] = "第 16 行已更新"
    let previous = ArticleDraft(
      siteProfileID: profileID,
      title: "文章",
      bodyMarkdown: originalLines.joined(separator: "\n")
    )
    let current = ArticleDraft(
      siteProfileID: profileID,
      title: "文章",
      bodyMarkdown: updatedLines.joined(separator: "\n")
    )

    let comparison = service.compare(previous: previous, current: current, contextLineCount: 2)

    XCTAssertEqual(comparison.bodyLineDiffs.first?.kind, .skipped)
    XCTAssertEqual(comparison.bodyLineDiffs.last?.kind, .skipped)
    XCTAssertEqual(comparison.removedLineCount, 1)
    XCTAssertEqual(comparison.addedLineCount, 1)
  }

  func testEquivalentDraftsProduceNoChanges() {
    let draft = ArticleDraft(
      siteProfileID: profileID,
      title: "相同",
      bodyMarkdown: "相同正文"
    )

    let comparison = service.compare(previous: draft, current: draft)

    XCTAssertFalse(comparison.hasChanges)
    XCTAssertTrue(comparison.fieldChanges.isEmpty)
    XCTAssertTrue(comparison.bodyLineDiffs.isEmpty)
  }

  func testRestoreAppliesEditableContentButPreservesRepositoryAndPublicationTracking() {
    let attachment = DraftAttachment(
      originalFilename: "old.png",
      relativePublishPath: "/images/old.png",
      repositoryPath: "static/images/old.png"
    )
    let snapshotDate = Date(timeIntervalSince1970: 1_000)
    let currentCreatedAt = Date(timeIntervalSince1970: 2_000)
    let restoredAt = Date(timeIntervalSince1970: 3_000)
    let snapshot = ArticleDraft(
      id: UUID(),
      siteProfileID: UUID(),
      title: "旧标题",
      date: snapshotDate,
      slug: "old-title",
      tags: ["旧标签"],
      visibility: .private,
      summary: "旧摘要",
      coverAttachmentID: attachment.id,
      bodyMarkdown: "旧正文",
      attachments: [attachment],
      status: .draft,
      repositoryPath: "content/old.md",
      repositorySHA: "old-sha"
    )
    let current = ArticleDraft(
      siteProfileID: profileID,
      title: "当前标题",
      slug: "current-title",
      bodyMarkdown: "当前正文",
      status: .published,
      createdAt: currentCreatedAt,
      repositoryPath: "content/current.md",
      repositorySHA: "current-sha"
    )

    let restored = service.restoringContent(
      from: snapshot,
      into: current,
      restoredAt: restoredAt
    )

    XCTAssertEqual(restored.id, current.id)
    XCTAssertEqual(restored.siteProfileID, current.siteProfileID)
    XCTAssertEqual(restored.createdAt, currentCreatedAt)
    XCTAssertEqual(restored.status, .published)
    XCTAssertEqual(restored.repositoryPath, "content/current.md")
    XCTAssertEqual(restored.repositorySHA, "current-sha")
    XCTAssertEqual(restored.title, "旧标题")
    XCTAssertEqual(restored.date, snapshotDate)
    XCTAssertEqual(restored.bodyMarkdown, "旧正文")
    XCTAssertEqual(restored.attachments, [attachment])
    XCTAssertEqual(restored.coverAttachmentID, attachment.id)
    XCTAssertEqual(restored.updatedAt, restoredAt)
  }

  func testRestoreDropsCoverReferenceMissingFromSnapshotAttachments() {
    let snapshot = ArticleDraft(
      siteProfileID: profileID,
      title: "旧文章",
      coverAttachmentID: UUID(),
      bodyMarkdown: "旧正文"
    )
    let current = ArticleDraft(siteProfileID: profileID, title: "当前文章", bodyMarkdown: "当前正文")

    let restored = service.restoringContent(from: snapshot, into: current)

    XCTAssertNil(restored.coverAttachmentID)
  }
}

final class WritingCalendarServiceTests: XCTestCase {
  private let profile = SiteProfile.defaultProfile
  private let utc = TimeZone.gmt

  func testDateEvidenceInvalidatesListGroupingWithoutChangingRepositoryOrEditorMetadata() {
    let original = makeDraft(body: "Synthetic", day: "2026-10-02")
    var changed = original
    changed.articleDateIsTrusted = false
    XCTAssertNotEqual(changed.listMetadataProjection, original.listMetadataProjection)
    XCTAssertFalse(changed.hasSameListMetadata(as: original))
    XCTAssertEqual(changed.metadataProjection, original.metadataProjection)
    XCTAssertEqual(changed.repositoryContentFingerprint, original.repositoryContentFingerprint)
  }

  func testCalendarShowsEveryDayWithoutInventingHistoricalWritingChanges() {
    let value = report([])
    XCTAssertEqual(value.days.count, 31)
    XCTAssertTrue(value.writingChanges.isEmpty)
  }

  func testArchiveShowsCurrentTotalWithoutInventingHistoricalIncrements() throws {
    let draft = makeDraft(body: "中文 hello world", day: "2026-10-02")
    let value = report([draft])
    let archived = try day("2026-10-02", in: value)
    XCTAssertEqual(archived.archivedArticles.map(\.id), [draft.id])
    XCTAssertEqual(archived.archivedCurrentWritingUnits, 4)
    XCTAssertTrue(value.writingChanges.isEmpty)
  }

  func testFileMtimeFallbackIsUndatedEvenWhenPublishedFlagIsSet() {
    var draft = makeDraft(body: "历史正文", day: "2026-10-02")
    draft.importedFrontMatter = .init(rawBlock: "---\ntitle: Legacy\n---", syntax: .yaml)
    draft.repositoryPath = "posts/legacy.md"
    draft.articleDateIsTrusted = nil
    draft.createdAt = date("2026-10-02T00:00:00Z")
    draft.updatedAt = date("2026-10-20T00:00:00Z")
    draft.status = .published
    let value = report([draft])
    XCTAssertEqual(value.undatedArticleCount, 1)
    XCTAssertTrue(value.rangeArticles.isEmpty)
  }

  func testImportedSourceDateAndDatedPathAreAcceptedWithoutReadingFiles() throws {
    var source = makeDraft(body: "Source", day: "2026-10-02")
    source.importedFrontMatter = .init(rawBlock: "---\ndate: 2026-10-02\n---", syntax: .yaml)
    source.repositoryPath = "posts/article.md"
    source.articleDateIsTrusted = nil
    var path = makeDraft(body: "Path", day: "2026-10-03")
    path.importedFrontMatter = .init(rawBlock: "", syntax: .yaml)
    path.repositoryPath = "posts/2026-10-03-article.md"
    path.articleDateIsTrusted = nil
    let value = report([source, path])
    XCTAssertEqual(value.undatedArticleCount, 0)
    XCTAssertEqual(try day("2026-10-02", in: value).archivedArticles.map(\.id), [source.id])
    XCTAssertEqual(try day("2026-10-03", in: value).archivedArticles.map(\.id), [path.id])
  }

  func testNativeEvidenceSurvivesProjectBindingAndDetachedLegacyStaysUnknown() throws {
    XCTAssertEqual(ArticleDraft.empty(profile: profile).articleDateIsTrusted, true)
    XCTAssertEqual(
      ArticleDraft.emptyGeneralDraft(editingProfile: profile).articleDateIsTrusted, true)
    var native = makeDraft(body: "Native", day: "2026-10-02")
    native.recordProjectFile(
      profile: profile, repositoryPath: "posts/native.md", renderedContentDigest: "synthetic")
    XCTAssertEqual(
      try day("2026-10-02", in: report([native])).archivedArticles.map(\.id), [native.id])
    native.articleDateIsTrusted = nil
    native.detachFromRepository()
    XCTAssertEqual(report([native]).undatedArticleCount, 1)
  }

  func testRepositoryRefreshPreservesObservationsWithoutRecordingImports() throws {
    var existing = makeDraft(body: "Before", day: "2026-10-02")
    existing.repositoryPath = "posts/article.md"
    existing.writingActivity = [.init(dayKey: "2026-10-05", netWritingUnits: 4, bodySaveCount: 1)]
    var imported = makeDraft(body: "远端正文替换", day: "2026-10-03")
    imported.repositoryPath = existing.repositoryPath
    imported.articleDateIsTrusted = false
    let plan = LocalContentImportMergeService().makePlan(
      existingDrafts: [existing],
      result: .init(importedDrafts: [imported], skippedPaths: []))
    let refreshed = try XCTUnwrap(plan.drafts.first)
    XCTAssertEqual(refreshed.id, existing.id)
    XCTAssertEqual(refreshed.writingActivity, existing.writingActivity)
    XCTAssertEqual(refreshed.articleDateIsTrusted, false)
    XCTAssertEqual(refreshed.bodyMarkdown, imported.bodyMarkdown)
  }

  func testRealInsertionDeletionAndReplacementRecordsRemainSeparateAtZeroNet() throws {
    var draft = makeDraft(body: "你好", day: "2026-10-02")
    var previous = draft
    draft.bodyMarkdown = "你好世界"
    draft.recordLocalBodySave(replacing: previous, at: date("2026-10-05T09:00:00Z"), timeZone: utc)
    previous = draft
    draft.bodyMarkdown = "你好"
    draft.recordLocalBodySave(replacing: previous, at: date("2026-10-05T10:00:00Z"), timeZone: utc)
    previous = draft
    draft.bodyMarkdown = "再见"
    draft.recordLocalBodySave(replacing: previous, at: date("2026-10-05T11:00:00Z"), timeZone: utc)
    let saved = try XCTUnwrap(draft.writingActivity?.first)
    XCTAssertEqual(saved.netWritingUnits, 0)
    XCTAssertEqual(saved.addedWritingUnits, 4)
    XCTAssertEqual(saved.removedWritingUnits, 4)
    XCTAssertEqual(saved.bodySaveCount, 3)
    XCTAssertEqual(
      try day("2026-10-02", in: report([draft])).archivedArticles.map(\.id), [draft.id])
    XCTAssertTrue(try day("2026-10-05", in: report([draft])).archivedArticles.isEmpty)
  }

  func testSaveCivilDayDoesNotMovePublicationDateOrChangeWithViewerTimezone() throws {
    let original = makeDraft(body: "一", day: "2026-10-02")
    var draft = original
    draft.bodyMarkdown = "一二"
    draft.recordLocalBodySave(
      replacing: original, at: date("2026-10-05T23:30:00Z"),
      timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")))
    let value = report([draft])
    XCTAssertEqual(value.writingChanges.first?.dayKey, "2026-10-06")
    XCTAssertEqual(value.writingChanges.first?.addedWritingUnits, 1)
    XCTAssertEqual(try day("2026-10-02", in: value).archivedArticles.map(\.id), [draft.id])
    XCTAssertTrue(try day("2026-10-06", in: value).archivedArticles.isEmpty)
  }

  func testMetadataOnlySaveRetainsLiveLedgerWithoutInventingActivity() {
    var original = makeDraft(body: "一", day: "2026-10-02")
    original.writingActivity = [.init(dayKey: "2026-10-05", netWritingUnits: 3, bodySaveCount: 1)]
    var edited = original
    edited.writingActivity = nil
    edited.title = "Metadata only"
    edited.recordLocalBodySave(replacing: original, at: date("2026-10-06T09:00:00Z"), timeZone: utc)
    XCTAssertEqual(edited.writingActivity, original.writingActivity)
  }

  func testLegacyNetOnlyDataCannotBecomeSeparateInsertionsAndDeletions() throws {
    var draft = makeDraft(body: "你好", day: "2026-10-02")
    let legacyData = try JSONEncoder().encode(draft)
    let fingerprint = draft.repositoryContentFingerprint
    let metadata = draft.metadataProjection
    draft.writingActivity = [.init(dayKey: "2026-10-05", netWritingUnits: -2, bodySaveCount: 2)]
    let restored = try JSONDecoder().decode(ArticleDraft.self, from: JSONEncoder().encode(draft))
    XCTAssertEqual(restored.writingActivity, draft.writingActivity)
    XCTAssertEqual(restored.repositoryContentFingerprint, fingerprint)
    XCTAssertEqual(restored.metadataProjection, metadata)
    XCTAssertNil(report([restored]).writingChanges.first?.addedWritingUnits)
    XCTAssertNil(report([restored]).writingChanges.first?.removedWritingUnits)
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
    legacy.removeValue(forKey: "articleDateIsTrusted")
    let decoded = try JSONDecoder().decode(
      ArticleDraft.self, from: JSONSerialization.data(withJSONObject: legacy))
    XCTAssertNil(decoded.articleDateIsTrusted)
    XCTAssertEqual(report([decoded]).undatedArticleCount, 1)
  }

  func testOlderArticlesRemainQueryableAndRangeIncludesBothBoundaryDates() throws {
    let older = makeDraft(body: "Older", day: "2026-09-30")
    let first = makeDraft(body: "First", day: "2026-10-01")
    let last = makeDraft(body: "Last", day: "2026-10-02")
    let excluded = makeDraft(body: "Excluded", day: "2026-10-03")
    let value = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"),
      drafts: [older, first, last, excluded], profile: profile, scope: .site(profile.id),
      rangeStart: date("2026-09-30T15:00:00Z"), rangeEnd: date("2026-10-02T01:00:00Z"),
      timeZone: utc)
    XCTAssertEqual(Set(value.rangeArticles.map(\.id)), [older.id, first.id, last.id])
    XCTAssertEqual(try day("2026-10-02", in: value).archivedArticles.map(\.id), [last.id])
    XCTAssertFalse(try day("2026-10-03", in: value).isInRange)
    let september = WritingCalendarService().report(
      month: date("2026-09-01T00:00:00Z"),
      drafts: [older], profile: profile, scope: .site(profile.id), timeZone: utc)
    XCTAssertEqual(try day("2026-09-30", in: september).archivedArticles.map(\.id), [older.id])
  }

  func testTwoLocalSaveDaysDoNotCombineOnTheLaterPublicationDate() throws {
    let original = makeDraft(body: "", day: "2026-10-31")
    var draft = original
    draft.bodyMarkdown = String(repeating: "中", count: 1_000)
    draft.recordLocalBodySave(replacing: original, at: date("2026-10-29T10:00:00Z"), timeZone: utc)
    let first = draft
    draft.bodyMarkdown += String(repeating: "中", count: 1_000)
    draft.recordLocalBodySave(replacing: first, at: date("2026-10-30T10:00:00Z"), timeZone: utc)
    let value = report([draft])
    XCTAssertEqual(value.writingChanges.map(\.addedWritingUnits), [1_000, 1_000])
    XCTAssertEqual(value.writingChanges.map(\.dayKey), ["2026-10-29", "2026-10-30"])
    XCTAssertEqual(try day("2026-10-31", in: value).archivedArticles.count, 1)
    XCTAssertTrue(try day("2026-10-29", in: value).archivedArticles.isEmpty)
  }

  func testMaskScopeAndBuiltInGuidesApplyToArchiveAndIndependentStatistics() throws {
    let visible = makeDraft(body: "Visible", day: "2026-10-02")
    var hidden = makeDraft(body: "Hidden", day: "2026-10-02")
    hidden.visibility = .private
    hidden.writingActivity = [.init(dayKey: "2026-10-02", netWritingUnits: 50, bodySaveCount: 1)]
    var other = makeDraft(body: "Other", day: "2026-10-02")
    other.assignToSite(UUID())
    var guide = makeDraft(body: "Guide", day: "2026-10-02")
    guide.softwareGuideID = "getting-started"
    let value = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"),
      drafts: [visible, hidden, other, guide], profile: profile, scope: .site(profile.id),
      maskedDraftIDs: [hidden.id], timeZone: utc)
    XCTAssertEqual(value.rangeArticles.map(\.id), [visible.id])
    XCTAssertTrue(value.writingChanges.isEmpty)
  }

  func testDayCellShowsGrossEditsWhenNoArticlesWerePublishedThatDay() throws {
    var draft = makeDraft(body: "一二", day: "2026-10-02")
    let original = draft
    draft.bodyMarkdown = "一二三四"
    draft.recordLocalBodySave(replacing: original, at: date("2026-10-05T09:00:00Z"), timeZone: utc)
    let expanded = draft
    draft.bodyMarkdown = "一二"
    draft.recordLocalBodySave(replacing: expanded, at: date("2026-10-05T10:00:00Z"), timeZone: utc)

    let value = report([draft])
    let editedDay = try day("2026-10-05", in: value)
    XCTAssertTrue(editedDay.archivedArticles.isEmpty)
    XCTAssertEqual(editedDay.observedAddedWritingUnits, 2)
    XCTAssertEqual(editedDay.observedRemovedWritingUnits, 2)
    XCTAssertTrue(editedDay.hasPositiveObservedWritingActivity)
    XCTAssertFalse(editedDay.hasUnquantifiedEditingActivity)
    XCTAssertEqual(try day("2026-10-02", in: value).archivedArticles.map(\.id), [draft.id])
    XCTAssertNil(try day("2026-10-02", in: value).observedAddedWritingUnits)
    XCTAssertEqual(value.writingChanges.first?.netWritingUnits, 0)
  }

  func testDayCellIncludesOutOfPublicationRangeAndUndatedArticleEdits() throws {
    var outside = makeDraft(body: "Outside publication range", day: "2026-09-30")
    outside.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 5, bodySaveCount: 1,
        addedWritingUnits: 8, removedWritingUnits: 3)
    ]
    var undated = makeDraft(body: "No trusted publication date", day: "2026-10-05")
    undated.articleDateIsTrusted = false
    undated.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: -2, bodySaveCount: 1,
        addedWritingUnits: 1, removedWritingUnits: 3)
    ]
    let value = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: [outside, undated], profile: profile,
      scope: .site(profile.id), rangeStart: date("2026-10-05T00:00:00Z"),
      rangeEnd: date("2026-10-05T23:59:59Z"), timeZone: utc)

    let editedDay = try day("2026-10-05", in: value)
    XCTAssertEqual(editedDay.observedAddedWritingUnits, 9)
    XCTAssertEqual(editedDay.observedRemovedWritingUnits, 6)
    XCTAssertTrue(editedDay.archivedArticles.isEmpty)
    XCTAssertTrue(value.rangeArticles.isEmpty)
    XCTAssertEqual(value.undatedArticleCount, 1)
    // The bottom report still describes selected publication-date articles.
    XCTAssertTrue(value.writingChanges.isEmpty)
  }

  func testDayCellMarksLegacyPartialAndInvalidGrossRecordsWithoutInventingTotals() throws {
    var draft = makeDraft(body: "Synthetic", day: "2026-10-02")
    draft.writingActivity = [
      .init(dayKey: "2026-10-05", netWritingUnits: 100, bodySaveCount: 1),
      .init(
        dayKey: "2026-10-06", netWritingUnits: 2, bodySaveCount: 1,
        addedWritingUnits: 4, removedWritingUnits: 2),
      .init(
        dayKey: "2026-10-06", netWritingUnits: 100, bodySaveCount: 1,
        addedWritingUnits: 100, removedWritingUnits: nil),
      .init(
        dayKey: "2026-10-06", netWritingUnits: -3, bodySaveCount: 1,
        addedWritingUnits: -1, removedWritingUnits: 2),
    ]
    let value = report([draft])
    let legacy = try day("2026-10-05", in: value)
    XCTAssertNil(legacy.observedAddedWritingUnits)
    XCTAssertNil(legacy.observedRemovedWritingUnits)
    XCTAssertTrue(legacy.hasUnquantifiedEditingActivity)
    XCTAssertFalse(legacy.hasPositiveObservedWritingActivity)
    let mixed = try day("2026-10-06", in: value)
    XCTAssertEqual(mixed.observedAddedWritingUnits, 4)
    XCTAssertEqual(mixed.observedRemovedWritingUnits, 2)
    XCTAssertTrue(mixed.hasUnquantifiedEditingActivity)
    XCTAssertTrue(mixed.hasPositiveObservedWritingActivity)
  }

  func testDayCellScopeMaskGuideAndUUIDDeduplicationApplyBeforeEditingAggregation() throws {
    var visible = makeDraft(body: "Visible", day: "2026-10-02")
    visible.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 1, bodySaveCount: 1,
        addedWritingUnits: 2, removedWritingUnits: 1)
    ]
    var hidden = visible
    hidden.id = UUID()
    hidden.visibility = .private
    var other = visible
    other.id = UUID()
    other.assignToSite(UUID())
    var guide = visible
    guide.id = UUID()
    guide.softwareGuideID = "synthetic-guide"
    var general = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "General", date: visible.date,
      articleDateIsTrusted: true)
    general.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 4, bodySaveCount: 1,
        addedWritingUnits: 7, removedWritingUnits: 3)
    ]
    let drafts = [visible, visible, hidden, other, guide, general, general]
    let site = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: drafts, profile: profile,
      scope: .site(profile.id), maskedDraftIDs: [hidden.id], timeZone: utc)
    XCTAssertEqual(try day("2026-10-05", in: site).observedAddedWritingUnits, 2)
    XCTAssertEqual(try day("2026-10-05", in: site).observedRemovedWritingUnits, 1)
    let local = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: drafts, profile: profile,
      scope: .general, maskedDraftIDs: [hidden.id], timeZone: utc)
    XCTAssertEqual(try day("2026-10-05", in: local).observedAddedWritingUnits, 7)
    XCTAssertEqual(try day("2026-10-05", in: local).observedRemovedWritingUnits, 3)
  }

  func testDayCellUsesRecordedCivilDayAndKeepsOutsideRangeCellsDisabled() throws {
    let original = makeDraft(body: "一", day: "2026-10-02")
    var draft = original
    draft.bodyMarkdown = "一二三"
    draft.recordLocalBodySave(
      replacing: original, at: date("2026-10-05T23:30:00Z"),
      timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")))
    draft.writingActivity?.append(contentsOf: [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 9, bodySaveCount: 1,
        addedWritingUnits: 9, removedWritingUnits: 0),
      .init(
        dayKey: "2026-10-07", netWritingUnits: 9, bodySaveCount: 1,
        addedWritingUnits: 9, removedWritingUnits: 0),
      .init(
        dayKey: "2026-09-30", netWritingUnits: 9, bodySaveCount: 1,
        addedWritingUnits: 9, removedWritingUnits: 0),
      .init(
        dayKey: "2026-11-01", netWritingUnits: 9, bodySaveCount: 1,
        addedWritingUnits: 9, removedWritingUnits: 0),
    ])
    let value = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: [draft], profile: profile,
      scope: .site(profile.id), rangeStart: date("2026-10-06T00:00:00Z"),
      rangeEnd: date("2026-10-06T23:59:59Z"), timeZone: utc)
    XCTAssertEqual(try day("2026-10-06", in: value).observedAddedWritingUnits, 2)
    XCTAssertEqual(try day("2026-10-06", in: value).observedRemovedWritingUnits, 0)
    XCTAssertEqual(value.days.compactMap(\.observedAddedWritingUnits), [2])
    for key in ["2026-10-05", "2026-10-07"] {
      let disabled = try day(key, in: value)
      XCTAssertFalse(disabled.isInRange)
      XCTAssertNil(disabled.observedAddedWritingUnits)
      XCTAssertFalse(disabled.hasPositiveObservedWritingActivity)
    }
  }

  func testDayCellDistinguishesKnownZeroMissingAndPositiveGrossActivity() throws {
    var draft = makeDraft(body: "Synthetic", day: "2026-10-02")
    draft.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 0, bodySaveCount: 1,
        addedWritingUnits: 0, removedWritingUnits: 0),
      .init(
        dayKey: "2026-10-06", netWritingUnits: -4, bodySaveCount: 1,
        addedWritingUnits: 0, removedWritingUnits: 4),
      .init(
        dayKey: "2026-10-07", netWritingUnits: 100, bodySaveCount: 0,
        addedWritingUnits: 100, removedWritingUnits: 0),
      .init(
        dayKey: "2026-10-07", netWritingUnits: 100, bodySaveCount: -1,
        addedWritingUnits: 100, removedWritingUnits: 0),
    ]
    let value = report([draft])
    let zero = try day("2026-10-05", in: value)
    XCTAssertEqual(zero.observedAddedWritingUnits, 0)
    XCTAssertEqual(zero.observedRemovedWritingUnits, 0)
    XCTAssertFalse(zero.hasPositiveObservedWritingActivity)
    XCTAssertFalse(zero.hasUnquantifiedEditingActivity)
    let removed = try day("2026-10-06", in: value)
    XCTAssertEqual(removed.observedAddedWritingUnits, 0)
    XCTAssertEqual(removed.observedRemovedWritingUnits, 4)
    XCTAssertTrue(removed.hasPositiveObservedWritingActivity)
    let noSave = try day("2026-10-07", in: value)
    XCTAssertNil(noSave.observedAddedWritingUnits)
    XCTAssertNil(noSave.observedRemovedWritingUnits)
    XCTAssertFalse(noSave.hasUnquantifiedEditingActivity)
    XCTAssertNil(try day("2026-10-08", in: value).observedAddedWritingUnits)
  }

  func testDayCellOverflowSkipsWholeRecordAndPreservesKnownSubtotals() throws {
    var draft = makeDraft(body: "Outside publication range", day: "2026-09-30")
    draft.writingActivity = [
      .init(
        dayKey: "2026-10-05", netWritingUnits: 0, bodySaveCount: 1,
        addedWritingUnits: Int.max, removedWritingUnits: 2),
      .init(
        dayKey: "2026-10-05", netWritingUnits: 0, bodySaveCount: 1,
        addedWritingUnits: 1, removedWritingUnits: 3),
      .init(
        dayKey: "2026-10-06", netWritingUnits: 0, bodySaveCount: 1,
        addedWritingUnits: 2, removedWritingUnits: Int.max),
      .init(
        dayKey: "2026-10-06", netWritingUnits: 0, bodySaveCount: 1,
        addedWritingUnits: 3, removedWritingUnits: 1),
    ]
    let value = WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: [draft], profile: profile,
      scope: .site(profile.id), rangeStart: date("2026-10-05T00:00:00Z"),
      rangeEnd: date("2026-10-06T23:59:59Z"), timeZone: utc)
    let addedOverflow = try day("2026-10-05", in: value)
    XCTAssertEqual(addedOverflow.observedAddedWritingUnits, Int.max)
    XCTAssertEqual(addedOverflow.observedRemovedWritingUnits, 2)
    XCTAssertTrue(addedOverflow.hasUnquantifiedEditingActivity)
    let removedOverflow = try day("2026-10-06", in: value)
    XCTAssertEqual(removedOverflow.observedAddedWritingUnits, 2)
    XCTAssertEqual(removedOverflow.observedRemovedWritingUnits, Int.max)
    XCTAssertTrue(removedOverflow.hasUnquantifiedEditingActivity)
    XCTAssertTrue(value.rangeArticles.isEmpty)
    XCTAssertTrue(value.writingChanges.isEmpty)
  }

  private func report(_ drafts: [ArticleDraft]) -> WritingCalendarMonth {
    WritingCalendarService().report(
      month: date("2026-10-01T00:00:00Z"), drafts: drafts,
      profile: profile, scope: .site(profile.id), timeZone: utc)
  }

  private func makeDraft(body: String, day: String) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic", date: date(day + "T00:00:00Z"),
      articleDateIsTrusted: true, bodyMarkdown: body, createdAt: date("2026-10-31T12:00:00Z"))
  }

  private func day(_ key: String, in report: WritingCalendarMonth) throws -> WritingCalendarDay {
    try XCTUnwrap(report.days.first { $0.dayKey == key })
  }

  private func date(_ value: String) -> Date {
    guard let parsed = ISO8601DateFormatter().date(from: value) else {
      XCTFail("Invalid synthetic date fixture")
      return .distantPast
    }
    return parsed
  }
}

@MainActor
final class WritingCalendarStoreTests: XCTestCase {
  func testEditorBodySaveRecordsOnceAndMetadataSaveRetainsTheLiveLedger() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "WritingCalendarSave")
    store.createGeneralDraft()
    let original = try XCTUnwrap(store.selectedDraft)
    var edited = original
    edited.bodyMarkdown = "你好世界"
    store.updateDraft(edited)
    let saved = try XCTUnwrap(store.draft(for: original.id))
    XCTAssertEqual(saved.writingActivity?.first?.netWritingUnits, 4)
    XCTAssertEqual(saved.writingActivity?.first?.bodySaveCount, 1)
    var metadataOnly = saved
    metadataOnly.writingActivity = nil
    metadataOnly.title = "Synthetic metadata update"
    store.updateDraft(metadataOnly)
    XCTAssertEqual(store.draft(for: original.id)?.writingActivity, saved.writingActivity)
  }

  func testAcceptedEditorBufferIsRecordedOnFlushAndRejectedBufferIsNotRecorded() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "WritingCalendarBuffer")
    store.createGeneralDraft()
    let original = try XCTUnwrap(store.selectedDraft)
    let buffer = store.draftBodyEditorBuffer(for: original.id)
    _ = store.stageDraftBody("一二三", for: original.id, baseRevision: buffer.revision)
    let rejected = store.stageDraftBody("错误覆盖", for: original.id, baseRevision: buffer.revision)
    XCTAssertEqual(rejected?.wasAccepted, false)
    store.flushDraftBodyEditorBuffers()
    let saved = try XCTUnwrap(store.draft(for: original.id))
    XCTAssertEqual(saved.bodyMarkdown, "一二三")
    XCTAssertEqual(saved.writingActivity?.first?.netWritingUnits, 3)
    XCTAssertEqual(saved.writingActivity?.first?.bodySaveCount, 1)
  }

  func testCopyClearsHistoryWhileMoveRetainsIt() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "WritingCalendarCopy")
    let target = store.createProfile(named: "Synthetic target")
    store.createGeneralDraft()
    var source = try XCTUnwrap(store.selectedDraft)
    source.bodyMarkdown = "本机正文"
    store.updateDraft(source)
    source = try XCTUnwrap(store.draft(for: source.id))
    XCTAssertNotNil(source.writingActivity)
    let copied = try XCTUnwrap(store.copyDraft(source.id, toProfileID: target.id))
    XCTAssertNil(copied.writingActivity)
    let moveTarget = store.createProfile(named: "Synthetic move target")
    let plan = store.draftOwnershipTransferPlan(
      draftIDs: [source.id], operation: .moveToSite, targetProfileID: moveTarget.id)
    XCTAssertNotNil(store.applyDraftOwnershipTransfer(plan))
    XCTAssertEqual(store.draft(for: source.id)?.siteProfileID, moveTarget.id)
    XCTAssertEqual(store.draft(for: source.id)?.writingActivity, source.writingActivity)
  }

  func testAnExplicitDateEditPromotesAnUnprovenLegacyDate() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "WritingCalendarDateEdit")
    store.createGeneralDraft()
    let original = try XCTUnwrap(store.selectedDraft)
    var legacy = original
    legacy.articleDateIsTrusted = false
    store.publishingStore.drafts = [legacy]
    var edited = legacy
    edited.date = legacy.date.addingTimeInterval(-86_400)
    store.updateDraft(edited)
    XCTAssertEqual(store.draft(for: original.id)?.articleDateIsTrusted, true)
    XCTAssertNil(store.draft(for: original.id)?.writingActivity)
  }
}

@MainActor
final class WritingCalendarPropagationTests: XCTestCase {
  private let savedAt = Date(timeIntervalSince1970: 1_791_158_400)

  func testOldDraftJSONWithoutCalendarFieldsDecodesAsUnknown() throws {
    let draft = draftWithHistory()
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
    object.removeValue(forKey: "articleDateIsTrusted")
    object.removeValue(forKey: "writingActivity")
    let decoded = try JSONDecoder().decode(
      ArticleDraft.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(decoded.articleDateIsTrusted)
    XCTAssertNil(decoded.writingActivity)
  }

  func testOverflowRemainsUnknownAndStoredCountersKeepLegacyIntShape() throws {
    let cases: [(Int, Int, Int, Int, String)] = [
      (Int.max, 1, Int.max, 0, "中文"),
      (Int.min, 1, 0, Int.max, ""),
      (0, Int.max, 0, 0, "中文"),
      (0, 1, Int.max, Int.max, "字"),
      (0, 0, 0, 0, "中文"),
      (0, -1, 0, 0, "中文"),
    ]
    for (net, saves, added, removed, body) in cases {
      var previous = draftWithHistory()
      previous.writingActivity = [
        .init(
          dayKey: dayKey, netWritingUnits: net, bodySaveCount: saves,
          addedWritingUnits: added, removedWritingUnits: removed)
      ]
      var changed = previous
      changed.bodyMarkdown = body
      changed.recordLocalBodySave(replacing: previous, at: savedAt, timeZone: .gmt)
      let day = try XCTUnwrap(changed.writingActivity?.first)
      XCTAssertGreaterThan(day.bodySaveCount, 0)
      if net == Int.max { XCTAssertEqual(day.netWritingUnits, Int.max) }
      if net == Int.min { XCTAssertEqual(day.netWritingUnits, Int.min) }
      if saves == Int.max { XCTAssertEqual(day.bodySaveCount, Int.max) }
      if saves <= 0 { XCTAssertEqual(day.bodySaveCount, 1) }
      XCTAssertNil(day.addedWritingUnits)
      XCTAssertNil(day.removedWritingUnits)
      let projected = WritingCalendarChange(article: article(for: changed), activity: day)
      XCTAssertNil(projected.netWritingUnits)
      XCTAssertNil(projected.addedWritingUnits)

      // A subsequent ordinary save must not turn incomplete evidence into a total.
      let incomplete = changed
      changed.bodyMarkdown += "文"
      changed.recordLocalBodySave(replacing: incomplete, at: savedAt, timeZone: .gmt)
      XCTAssertNil(changed.writingActivity?.first?.addedWritingUnits)
      XCTAssertNil(changed.writingActivity?.first?.removedWritingUnits)
      let data = try JSONEncoder().encode(try XCTUnwrap(changed.writingActivity?.first))
      let legacy = try JSONDecoder().decode(LegacyDay.self, from: data)
      XCTAssertGreaterThan(legacy.bodySaveCount, 0)
      XCTAssertNil(legacy.addedWritingUnits)
      XCTAssertNil(legacy.removedWritingUnits)
    }
  }

  func testArchiveTotalOverflowIsUnknownWithoutWrappingOrSaturation() {
    var day = WritingCalendarDay(dayKey: dayKey, date: savedAt, isInRange: true)
    day.archivedArticles = [article(count: Int.max), article(count: 1)]
    XCTAssertNil(day.archivedCurrentWritingUnits)
    day.archivedArticles = [article(count: -1)]
    XCTAssertNil(day.archivedCurrentWritingUnits)
    day.archivedArticles = [article(count: 3), article(count: 4)]
    XCTAssertEqual(day.archivedCurrentWritingUnits, 7)
  }

  func testPersistenceAndFullBackupRoundTripPreserveDateEvidenceAndLedger() throws {
    let root = try temporaryRoot()
    let profile = SiteProfile.defaultProfile
    let draft = draftWithHistory(profile: profile)
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    _ = try persistence.save(snapshot)
    let loaded = try persistence.loadPrimarySnapshot()
    XCTAssertEqual(loaded.drafts.first?.writingActivity, draft.writingActivity)
    XCTAssertEqual(loaded.drafts.first?.articleDateIsTrusted, true)

    let archive = root.appendingPathComponent("synthetic.psworkspacebackup")
    _ = try WorkspaceBackupService().createBackup(
      at: archive, snapshot: loaded, knowledgeRootURL: root.appendingPathComponent("knowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    let backup = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: Data(
        contentsOf: archive.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath)))
    XCTAssertEqual(backup.drafts.first?.writingActivity, draft.writingActivity)
    XCTAssertEqual(backup.drafts.first?.articleDateIsTrusted, true)
  }

  func testSelectiveArticleRestoreKeepsTrustedDateButCreatesNoCopiedHistory() throws {
    let root = try temporaryRoot()
    let profile = SiteProfile.defaultProfile
    let original = draftWithHistory(profile: profile)
    let archive = root.appendingPathComponent("synthetic.psworkspacebackup")
    let service = WorkspaceBackupService()
    _ = try service.createBackup(
      at: archive,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [original], releaseRecords: []),
      knowledgeRootURL: root.appendingPathComponent("knowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    let preview = try service.inspectArticlesForRestore(at: archive)
    let prepared = try service.prepareArticleRestore(
      preview: preview, selectedDraftIDs: [original.id], editingProfileID: profile.id,
      attachmentRootURL: root.appendingPathComponent("attachments"))
    let restored = try XCTUnwrap(prepared.drafts.first)
    XCTAssertNotEqual(restored.id, original.id)
    XCTAssertEqual(restored.date, original.date)
    XCTAssertEqual(restored.articleDateIsTrusted, true)
    XCTAssertNil(restored.writingActivity)
  }

  func testTranslationPreservesTrustedDateWithoutCopyingSourceActivity() throws {
    let source = draftWithHistory()
    let plan = try AITranslationDraftPlanningService.plan(
      source: source, targetLanguageCode: "en", translatedTitle: "Synthetic translation",
      translatedSummary: "", translatedBodyMarkdown: "Translated words")
    let translated = try AITranslationDraftPlanningService.materialize(plan, currentSource: source)
    XCTAssertNotEqual(translated.id, source.id)
    XCTAssertEqual(translated.date, source.date)
    XCTAssertEqual(translated.articleDateIsTrusted, source.articleDateIsTrusted)
    XCTAssertNil(translated.writingActivity)
  }

  func testRepositoryRefreshRetainsLedgerAndDoesNotCountImportedBody() throws {
    let root = try temporaryRoot()
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let importer = LocalContentImportService(isContentIndexEnabled: false)
    let document = "---\ntitle: Synthetic\ndate: 2026-10-05\n---\n\nOriginal body"
    var original = try importer.parseProjectDocument(
      document, repositoryPath: "content/posts/synthetic.md", rootURL: root, profile: profile)
    original.writingActivity = draftWithHistory().writingActivity
    let incoming = try importer.parseProjectDocument(
      document.replacingOccurrences(of: "Original body", with: "Imported replacement"),
      repositoryPath: "content/posts/synthetic.md", rootURL: root, profile: profile)
    let plan = LocalContentImportMergeService().makePlan(
      existingDrafts: [original], result: .init(importedDrafts: [incoming], skippedPaths: []))
    let merged = try XCTUnwrap(plan.drafts.first)
    XCTAssertEqual(merged.id, original.id)
    XCTAssertEqual(merged.writingActivity, original.writingActivity)
    XCTAssertEqual(merged.articleDateIsTrusted, true)
    XCTAssertTrue(merged.bodyMarkdown.contains("Imported replacement"))
  }

  func testVersionRestoreKeepsCurrentLedgerAndCountsTheNewBodyDifference() throws {
    var current = draftWithHistory()
    current.bodyMarkdown = "中文"
    var historical = current
    historical.bodyMarkdown = "中"
    historical.articleDateIsTrusted = false
    historical.writingActivity = nil
    var restored = DraftVersionComparisonService().restoringContent(from: historical, into: current)
    restored.recordLocalBodySave(replacing: current, at: savedAt, timeZone: .gmt)
    XCTAssertEqual(restored.articleDateIsTrusted, false)
    XCTAssertEqual(restored.writingActivity?.first?.bodySaveCount, 2)
    XCTAssertEqual(restored.writingActivity?.first?.addedWritingUnits, 1)
    XCTAssertEqual(restored.writingActivity?.first?.removedWritingUnits, 1)
  }

  func testProjectConflictRetainsOriginalLedgerAndClearsRecoveryCopy() async throws {
    let root = try temporaryRoot()
    let repository = root.appendingPathComponent("repository")
    try FileManager.default.createDirectory(
      at: repository.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let store = try TestWorkbenchFactory.makeStore(
      fileURL: root.appendingPathComponent("app/workbench.json"))
    store.updateActiveProfile {
      $0.localRepositoryRootPath = repository.path
      $0.markdownPathPattern = "content/posts/{slug}.md"
    }
    await store.waitForPendingSave()
    store.createDraft()
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.slug = "synthetic"
    draft.bodyMarkdown = "Original body"
    store.updateDraft(draft)
    let wrote = await store.writeSiteDraftToProject(draftID: draft.id)
    XCTAssertTrue(wrote)
    await store.waitForPendingSiteDraftFileWrites()
    draft = try XCTUnwrap(store.draft(for: draft.id))
    var external = draft
    external.bodyMarkdown = "External body"
    let document = FrontMatterRenderer().renderDocument(
      draft: external, profile: store.activeProfile)
    try document.write(
      to: repository.appendingPathComponent(try XCTUnwrap(draft.repositoryPath)),
      atomically: true, encoding: .utf8)
    draft.bodyMarkdown = "Local body"
    store.updateDraft(draft)
    let review = try await store.prepareProjectFileConflictReview(draftID: draft.id)
    XCTAssertNotNil(review.draft.writingActivity)
    try await store.resolveProjectFileConflict(review, resolution: .keepBoth)
    XCTAssertEqual(store.draft(for: draft.id)?.writingActivity, review.draft.writingActivity)
    let recovery = try XCTUnwrap(store.drafts.first { $0.id != draft.id })
    XCTAssertNil(recovery.writingActivity)
    XCTAssertEqual(recovery.articleDateIsTrusted, review.draft.articleDateIsTrusted)
    await store.waitForPendingSave()
  }

  private var dayKey: String { WritingCalendarDate.dayKey(for: savedAt, timeZone: .gmt) }

  private func draftWithHistory(profile: SiteProfile = .defaultProfile) -> ArticleDraft {
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic", date: savedAt,
      articleDateIsTrusted: true, bodyMarkdown: "中")
    draft.writingActivity = [
      .init(
        dayKey: dayKey, netWritingUnits: 1, bodySaveCount: 1,
        addedWritingUnits: 1, removedWritingUnits: 0)
    ]
    return draft
  }

  private func article(for draft: ArticleDraft) -> WritingCalendarArticle {
    WritingCalendarArticle(
      id: draft.id, title: draft.title, currentWritingUnits: draft.wordCount,
      publicationDate: draft.date)
  }

  private func article(count: Int) -> WritingCalendarArticle {
    WritingCalendarArticle(
      id: UUID(), title: "Synthetic", currentWritingUnits: count, publicationDate: savedAt)
  }

  private func temporaryRoot() throws -> URL {
    let root = TestTemporaryDirectory.rootURL
      .appendingPathComponent("calendar-propagation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  /// Matches the mandatory numeric fields consumed by existing clients.
  private struct LegacyDay: Decodable {
    let netWritingUnits: Int
    let bodySaveCount: Int
    let addedWritingUnits: Int?
    let removedWritingUnits: Int?
  }
}

@MainActor
final class DraftVersionPartialRestoreTests: XCTestCase {
  func testMergeSuggestionRequiresConfirmationAndSavesExactRollbackWithLatestEdits() throws {
    let url = try TestWorkbenchFactory.temporaryPersistenceURL(prefix: "SuggestedMerge")
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let old = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Old",
      bodyMarkdown: "开头\r\n补回 Cafe\u{301} 👩🏽‍💻\r\n结尾\r\n")
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    var current = old
    current.title = "New"
    current.tags = ["current"]
    current.bodyMarkdown = "开头\r\n结尾\r\n"
    store.setDrafts([current])
    store.publishingStore.draftVersions = [source]
    let suggestions = compare(source, current).suggestedMergeRowIDs
    XCTAssertEqual(suggestions, [1])
    let earlier = try makePlan(store: store, source: source, fields: [], rowIDs: suggestions)
    XCTAssertEqual(store.draft(for: old.id)?.bodyMarkdown, current.bodyMarkdown)
    let live = current.bodyMarkdown + "最新输入\r\n"
    let pending = try XCTUnwrap(store.stageDraftBody(live, for: old.id, baseRevision: 0))
    XCTAssertEqual(store.restoreDraftSelection(earlier), .stale)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: old.id), pending.buffer)
    XCTAssertEqual(store.draftVersions, [source])

    var refreshed = current
    refreshed.bodyMarkdown = live
    let plan = try makePlan(
      store: store, source: source, fields: [],
      rowIDs: compare(source, refreshed).suggestedMergeRowIDs)
    XCTAssertEqual(store.restoreDraftSelection(plan), .restored)
    let saved = try XCTUnwrap(try WorkbenchPersistence(fileURL: url).load())
    let merged = try XCTUnwrap(saved.drafts.first { $0.id == old.id })
    XCTAssertEqual(Array(merged.bodyMarkdown.utf8), Array((old.bodyMarkdown + "最新输入\r\n").utf8))
    XCTAssertEqual(merged.title, current.title)
    XCTAssertEqual(merged.tags, current.tags)
    let rollback = try XCTUnwrap(saved.draftVersions.first { $0.reason == .beforeRestore })
    XCTAssertEqual(Array(rollback.draft.bodyMarkdown.utf8), Array(live.utf8))
  }

  func testRestoreSelectedLinesAndFieldsPersistsLiveRollbackWithoutTouchingOtherEditors() throws {
    let url = try TestWorkbenchFactory.temporaryPersistenceURL(prefix: "DraftPartialRestore")
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let old = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Old title",
      slug: "old-slug", tags: ["old", "literal、tag"], summary: "Old summary",
      bodyMarkdown: "intro\nold 👩🏽‍💻\nkeep\nend")
    var draft = old
    draft.title = "New title"
    draft.slug = "new-slug"
    draft.summary = "New summary"
    draft.tags = ["new"]
    draft.visibility = .private
    draft.bodyMarkdown = "original disk text"
    let other = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Other", bodyMarkdown: "other")
    store.setDrafts([draft, other])
    store.setSelectedDraftID(other.id)
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    store.publishingStore.draftVersions = [source]
    let live = "intro\nnew 👩🏽‍💻\nkeep\nnew end"
    let staged = try XCTUnwrap(store.stageDraftBody(live, for: draft.id, baseRevision: 0))
    let stagedOther = try XCTUnwrap(
      store.stageDraftBody("other edit", for: other.id, baseRevision: 0))
    let plan = try makePlan(store: store, source: source, fields: [.title, .tags], rowIDs: [1])

    XCTAssertEqual(store.restoreDraftSelection(plan), .restored)
    let updated = try XCTUnwrap(store.draft(for: draft.id))
    XCTAssertEqual(updated.bodyMarkdown, "intro\nold 👩🏽‍💻\nkeep\nnew end")
    XCTAssertEqual(updated.title, old.title)
    XCTAssertEqual(updated.tags, old.tags)
    XCTAssertEqual(updated.summary, draft.summary)
    XCTAssertEqual(updated.visibility, .private)
    XCTAssertEqual(updated.slug, draft.slug)
    XCTAssertEqual(store.selectedDraftID, other.id)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: other.id), stagedOther.buffer)
    XCTAssertEqual(store.draft(for: other.id)?.bodyMarkdown, "other")
    XCTAssertTrue(store.hasUnsavedChanges)
    let restoredBuffer = store.draftBodyEditorBuffer(for: draft.id)
    XCTAssertGreaterThan(restoredBuffer.revision, staged.buffer.revision)
    XCTAssertEqual(restoredBuffer.bodyMarkdown, updated.bodyMarkdown)
    XCTAssertFalse(restoredBuffer.isDirty)
    XCTAssertNil(store.draftRecoveryRecords[draft.id])
    XCTAssertNotNil(store.draftRecoveryRecords[other.id])
    XCTAssertEqual(store.restoreDraftSelection(plan), .stale)

    let saved = try XCTUnwrap(try WorkbenchPersistence(fileURL: url).load())
    XCTAssertEqual(
      saved.drafts.first(where: { $0.id == draft.id })?.bodyMarkdown, updated.bodyMarkdown)
    let rollback = try XCTUnwrap(saved.draftVersions.first(where: { $0.reason == .beforeRestore }))
    XCTAssertEqual(rollback.draft.bodyMarkdown, live)
    XCTAssertEqual(rollback.draft.title, draft.title)
    XCTAssertEqual(rollback.draft.tags, draft.tags)
  }

  func testMetadataOnlyRestorePreservesRepositoryVisibilityAndOtherMetadata() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "RestoreSummary")
    let current = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "New", slug: "new",
      tags: ["Current"], summary: "New summary", bodyMarkdown: "Keep this body",
      status: .published, repositoryPath: "content/new.md", repositorySHA: "new-sha")
    store.setDrafts([current])
    var old = current
    old.title = "Old"
    old.summary = ""
    old.bodyMarkdown = "Old body"
    old.repositoryPath = "old.md"
    old.repositorySHA = "old-sha"
    old.status = .draft
    old.visibility = .private
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    store.publishingStore.draftVersions = [source]
    let original = try XCTUnwrap(store.draft(for: current.id))
    let plan = try makePlan(store: store, source: source, fields: [.summary], rowIDs: [])
    XCTAssertEqual(store.restoreDraftSelection(plan), .restored)
    let restored = try XCTUnwrap(store.draft(for: current.id))
    XCTAssertEqual(restored.summary, "")
    XCTAssertEqual(restored.title, current.title)
    XCTAssertEqual(restored.bodyMarkdown, current.bodyMarkdown)
    XCTAssertEqual(restored.repositoryPath, original.repositoryPath)
    XCTAssertEqual(restored.repositorySHA, original.repositorySHA)
    XCTAssertEqual(restored.status, original.status)
    XCTAssertEqual(restored.visibility, original.visibility)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: current.id).revision, 0)
  }

  func testInsertionDeletionRepeatedLinesEndingsAndUnicodePreserveUnselectedBytes() throws {
    let original = ArticleDraft(
      siteProfileID: UUID(), title: "Test",
      bodyMarkdown: "A\r\nremoved\r\nB\r\né\r\nA\r\nC\r\n")
    var current = original
    current.bodyMarkdown = "A\r\nB\r\ne\u{301}\r\nA\r\nadded\r\nC\r\nkeep\r\n"
    let source = DraftVersionSnapshot(draft: original, reason: .manual)
    let comparison = compare(source, current)
    let selected = comparison.alignedBodyRows.filter {
      $0.previous?.text == "removed\r" || $0.current?.text == "added\r"
    }
    XCTAssertEqual(selected.count, 2)
    let plan = try XCTUnwrap(
      DraftVersionPartialRestore(
        source: source, current: current, bodyRevision: 0, comparison: comparison, fields: [],
        rowIDs: Set(selected.map(\.id))))
    let restored = plan.applying(to: current)
    XCTAssertEqual(
      Array(restored.bodyMarkdown.utf8),
      Array("A\r\nremoved\r\nB\r\ne\u{301}\r\nA\r\nC\r\nkeep\r\n".utf8))
  }

  func testStaleInputsRejectWithoutMutatingDraftOrVersionLedger() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "PartialRestoreStale")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "New", bodyMarkdown: "current")
    store.setDrafts([draft])
    var old = draft
    old.title = "Old"
    old.bodyMarkdown = "old"
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    store.publishingStore.draftVersions = [source]
    let plan = try makePlan(store: store, source: source, fields: [.title], rowIDs: [0])
    store.publishingStore.draftVersions = []
    XCTAssertEqual(store.restoreDraftSelection(plan), .stale)
    store.publishingStore.draftVersions = [source]
    var later = draft
    later.summary = "Changed by another editor"
    store.updateDraft(later)
    XCTAssertEqual(store.restoreDraftSelection(plan), .stale)
    let nextPlan = try makePlan(store: store, source: source, fields: [.title], rowIDs: [])
    let staged = try XCTUnwrap(store.stageDraftBody("new typing", for: draft.id, baseRevision: 0))
    let priorVersions = store.draftVersions
    XCTAssertEqual(store.restoreDraftSelection(nextPlan), .stale)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id), staged.buffer)
    XCTAssertEqual(store.draft(for: draft.id)?.summary, later.summary)
    XCTAssertEqual(store.draftVersions, priorVersions)
    store.persistenceStore.protectWritesForUnrecoverableSnapshot(message: "Fixture")
    XCTAssertEqual(store.restoreDraftSelection(nextPlan), .unavailable)
  }

  func testRejectsUnsupportedEmptyUnchangedAndUnrelatedSelections() {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "New", bodyMarkdown: "same\nchanged")
    var old = draft
    old.bodyMarkdown = "same\nold"
    old.slug = "previous"
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    let comparison = compare(source, draft)
    func plan(
      _ fields: Set<DraftVersionEditableField>, _ ids: Set<Int>, current: ArticleDraft
    ) -> DraftVersionPartialRestore? {
      DraftVersionPartialRestore(
        source: source, current: current, bodyRevision: 0, comparison: comparison, fields: fields,
        rowIDs: ids)
    }
    XCTAssertNil(plan([], [], current: draft))
    XCTAssertNil(plan([.slug], [], current: draft))
    XCTAssertNil(plan([.title], [], current: draft))
    XCTAssertNil(plan([], [0], current: draft))
    XCTAssertNil(plan([], [100], current: draft))
    XCTAssertNil(plan([], [1], current: old))
    XCTAssertNil(plan([], [1], current: ArticleDraft(siteProfileID: UUID(), title: "Other")))

    let mismatched = DraftVersionComparison(
      fieldChanges: [.init(field: .title, previousValue: "Unrelated", currentValue: "New")],
      bodyLineDiffs: [], addedLineCount: 0, removedLineCount: 0)
    XCTAssertNil(
      DraftVersionPartialRestore(
        source: source, current: draft, bodyRevision: 0, comparison: mismatched, fields: [.title],
        rowIDs: []))
  }

  func testWriteFailureDoesNotInstallRestoreOrClearTypedText() throws {
    let url = try TestWorkbenchFactory.temporaryPersistenceURL(prefix: "PartialRestoreFailure")
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "New", bodyMarkdown: "current")
    var old = draft
    old.bodyMarkdown = "old"
    let source = DraftVersionSnapshot(draft: old, reason: .manual)
    store.setDrafts([draft])
    store.publishingStore.draftVersions = [source]
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let staged = try XCTUnwrap(store.stageDraftBody("typed", for: draft.id, baseRevision: 0))
    let plan = try makePlan(store: store, source: source, fields: [], rowIDs: [0])
    let lock = url.deletingPathExtension().appendingPathExtension("store.lock")
    try FileManager.default.removeItem(at: lock)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: lock) }
    XCTAssertEqual(store.restoreDraftSelection(plan), .saveFailed)
    XCTAssertEqual(store.draft(for: draft.id)?.bodyMarkdown, "current")
    XCTAssertEqual(store.draftVersions, [source])
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id), staged.buffer)
    XCTAssertNotNil(store.draftRecoveryRecords[draft.id])
  }

  private func compare(_ source: DraftVersionSnapshot, _ draft: ArticleDraft)
    -> DraftVersionComparison
  {
    DraftVersionComparisonService().compare(
      previous: source.draft, current: draft, includeAlignedBodyRows: true)
  }

  private func makePlan(
    store: WorkbenchStore, source: DraftVersionSnapshot, fields: Set<DraftVersionEditableField>,
    rowIDs: Set<Int>
  ) throws -> DraftVersionPartialRestore {
    let buffer = store.draftBodyEditorBuffer(for: source.draftID)
    var draft = try XCTUnwrap(store.draft(for: source.draftID))
    draft.bodyMarkdown = buffer.bodyMarkdown
    return try XCTUnwrap(
      DraftVersionPartialRestore(
        source: source, current: draft, bodyRevision: buffer.revision,
        comparison: compare(source, draft), fields: fields, rowIDs: rowIDs))
  }
}
