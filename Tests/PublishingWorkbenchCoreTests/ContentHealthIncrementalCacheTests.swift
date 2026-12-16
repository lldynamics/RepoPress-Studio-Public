import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

final class ContentHealthIncrementalCacheTests: XCTestCase {
  func testLargeSitePreflightIndexVisitsEachRowOnceAndPreservesDraftOrder() {
    let ids = (0..<512).map { _ in UUID() }
    var audit = SiteLinkAuditReport(references: [], items: [])
    for pass in 0..<3 {
      for (offset, id) in ids.enumerated() {
        audit.items.append(
          SiteLinkAuditItem(
            draftID: id, draftTitle: "Article", target: "/missing", anchorText: "Link",
            severity: .warning, message: "\(pass)", kind: .brokenInternal))
        if pass < 2 {
          audit.references.append(
            SiteLinkReference(
              sourceDraftID: id, sourceTitle: "Article", anchorText: "Link", target: "/old",
              syntax: .markdown, targetUTF16Range: NSRange(location: pass * 10, length: 4),
              resolvedDraftID: ids[(offset + 1) % ids.count],
              resolution: pass == 0 ? .validInternal : .pendingSlugRedirect))
        }
      }
    }
    var visits = 0
    _ = SiteLinkPreflightIndex(audit, includeRedirects: false) { visits += 1 }
    XCTAssertEqual(visits, audit.items.count)
    visits = 0
    let index = SiteLinkPreflightIndex(audit) { visits += 1 }
    XCTAssertEqual(visits, audit.items.count + audit.references.count)
    let expectedItemCount = audit.items.count
    // A later probe can mutate its own report without invalidating the offsets.
    audit.items.removeAll()
    audit.references.removeAll()
    var projectedItemCount = 0
    for (offset, id) in ids.enumerated() {
      let scoped = index.preflightReport(for: id)
      projectedItemCount += scoped.items.count
      XCTAssertEqual(scoped.items.map(\.message), ["0", "1", "2"])
      XCTAssertTrue(scoped.items.allSatisfy { $0.draftID == id })
      XCTAssertEqual(scoped.references.map(\.resolution), [.pendingSlugRedirect])
      XCTAssertEqual(
        scoped.references.first?.sourceDraftID, ids[(offset + ids.count - 1) % ids.count])
    }
    XCTAssertEqual(projectedItemCount, expectedItemCount)
  }

  func testIndexedLinkEvidenceMatchesSingleIssueChecksAndRefreshesOnCacheHits() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Renamed", slug: "renamed",
      pendingSlugRedirectPaths: ["/old/"])
    let other = ArticleDraft(siteProfileID: profile.id, title: "Other", slug: "other")
    let dead = SiteLinkAuditItem(
      draftID: draft.id, draftTitle: draft.title, target: "https://example.com", anchorText: "Link",
      severity: .warning, message: "Gone", kind: .externalDead, statusCode: 404,
      finalTarget: "https://example.com/moved")
    var advisory = dead
    advisory.kind = .advisory
    var foreign = dead
    foreign.draftID = other.id
    foreign.statusCode = 403
    var broken = dead
    broken.kind = .brokenInternal
    broken.target = "/missing/"
    let reference = SiteLinkReference(
      sourceDraftID: other.id, sourceTitle: other.title, anchorText: "Old", target: "/old/",
      syntax: .markdown, targetUTF16Range: NSRange(location: 0, length: 5),
      resolvedDraftID: draft.id, resolution: .pendingSlugRedirect)
    var audit = SiteLinkAuditReport(
      references: [reference], items: [dead, advisory, foreign, broken, dead])
    let scoped = SiteLinkPreflightIndex(audit) {}.preflightReport(for: draft.id)
    let projected = ContentHealthSuppressionPolicy.linkIssues(for: draft, report: scoped)
    let expected = audit.preflightIssues(for: draft).map {
      ContentHealthSuppressionPolicy.linkIssue($0, draftID: draft.id, report: audit)
    }
    XCTAssertEqual(projected.count, 4)
    XCTAssertEqual(projected.count, expected.count)
    for (var issue, original) in zip(projected, expected) {
      issue.id = original.id
      XCTAssertEqual(issue, original)
    }

    let service = ContentHealthReportService()
    func report() -> ContentHealthReport {
      service.report(
        drafts: [draft, other], profile: profile, sitePreflightIssues: [], presentations: [:],
        linkAuditReport: audit)
    }
    let initial = report()
    XCTAssertEqual(initial.slugChangeImpacts[draft.id]?.references, [reference])
    let previous = try XCTUnwrap(projected.first?.fingerprintContext)
    audit.items[0].statusCode = 410
    audit.references.removeAll()
    let refreshed = report()
    XCTAssertEqual(service.cacheStatistics.hitCount, 2)
    XCTAssertEqual(refreshed.slugChangeImpacts[draft.id]?.references, [])
    let issues = try XCTUnwrap(refreshed.draftSummaries.first).issues
      .filter { $0.category == .unreachableExternalLink }
    XCTAssertEqual(issues.count, 2)
    let current = try XCTUnwrap(issues.first?.fingerprintContext)
    XCTAssertNotEqual(current, previous)
    XCTAssertEqual(issues.last?.fingerprintContext, current)
  }

  func testLinkIndexStopsWhenCancelledDuringEitherPass() {
    let report = SiteLinkAuditReport(
      references: [
        SiteLinkReference(
          sourceDraftID: UUID(), sourceTitle: "Draft", anchorText: "Link", target: "/missing",
          syntax: .markdown, targetUTF16Range: NSRange(location: 0, length: 8),
          resolution: .brokenInternal)
      ],
      items: [
        SiteLinkAuditItem(
          draftID: UUID(), draftTitle: "Draft", target: "/missing", anchorText: "Link",
          severity: .warning, message: "Missing", kind: .brokenInternal)
      ])
    for stop in 1...2 {
      var visits = 0
      XCTAssertThrowsError(
        try SiteLinkPreflightIndex(report) {
          visits += 1
          if visits == stop { throw CancellationError() }
        }
      ) { XCTAssertTrue($0 is CancellationError) }
      XCTAssertEqual(visits, stop)
    }
  }

  func testSourceChangeInvalidatesLinkedTranslationSummary() throws {
    let profile = SiteProfile.defaultProfile
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "原稿",
      slug: "source",
      bodyMarkdown: String(repeating: "原稿正文。", count: 20)
    )
    let translation = try AITranslationDraftPlanningService.plan(
      source: source,
      profile: profile,
      targetLanguageCode: "en",
      translatedTitle: "Source",
      translatedSummary: "",
      translatedBodyMarkdown: String(repeating: "Translated body. ", count: 12)
    ).translatedDraft
    let service = ContentHealthReportService(cache: ContentHealthReportCache())

    let initial = service.report(
      drafts: [source, translation],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertFalse(
      initial.draftSummaries.first(where: { $0.draftID == translation.id })?.issues.contains {
        $0.title == "译文已过期"
      } ?? false
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 2)

    var changedSource = source
    changedSource.bodyMarkdown += "原稿新增一段。"
    let changed = service.report(
      drafts: [changedSource, translation],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertTrue(
      changed.draftSummaries.first(where: { $0.draftID == translation.id })?.issues.contains {
        $0.title == "译文已过期"
      } ?? false
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 4)
  }

  func testUnchangedDraftsHitAndOnlyChangedDraftMisses() {
    let profile = SiteProfile.defaultProfile
    let firstDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "First",
      slug: "first",
      bodyMarkdown: String(repeating: "First body. ", count: 12)
    )
    let secondDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Second",
      slug: "second",
      bodyMarkdown: String(repeating: "Second body. ", count: 12)
    )
    let cache = ContentHealthReportCache()
    let service = ContentHealthReportService(cache: cache)

    _ = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 2)
    XCTAssertEqual(service.cacheStatistics.hitCount, 0)
    XCTAssertEqual(service.cacheStatistics.entryCount, 2)

    _ = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 2)
    XCTAssertEqual(service.cacheStatistics.hitCount, 2)

    var changedDraft = firstDraft
    changedDraft.bodyMarkdown += "A changed paragraph."
    _ = service.report(
      drafts: [changedDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 3)
    XCTAssertEqual(service.cacheStatistics.hitCount, 3)
    XCTAssertEqual(service.cacheStatistics.entryCount, 2)
  }

  func testSharedCacheDoesNotCrossServiceNamespaces() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Namespace",
      slug: "namespace",
      bodyMarkdown: String(repeating: "Namespace body. ", count: 12)
    )
    let cache = ContentHealthReportCache()
    let firstService = ContentHealthReportService(cache: cache)
    let secondService = ContentHealthReportService(cache: cache)

    _ = firstService.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])
    _ = secondService.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])

    // Statistics belong to the explicitly shared cache, so both namespace
    // misses are visible from either service while no cross-service hit occurs.
    XCTAssertEqual(firstService.cacheStatistics.missCount, 2)
    XCTAssertEqual(secondService.cacheStatistics.missCount, 2)
    XCTAssertEqual(secondService.cacheStatistics.hitCount, 0)
  }

  func testDuplicateStateChangeInvalidatesAffectedArticles() {
    let profile = SiteProfile.defaultProfile
    let firstDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "First",
      slug: "first",
      bodyMarkdown: String(repeating: "First body. ", count: 12)
    )
    let secondDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Second",
      slug: "second",
      bodyMarkdown: String(repeating: "Second body. ", count: 12)
    )
    let service = ContentHealthReportService(cache: ContentHealthReportCache())

    _ = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )

    var duplicateDraft = secondDraft
    duplicateDraft.title = firstDraft.title
    _ = service.report(
      drafts: [firstDraft, duplicateDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )

    XCTAssertEqual(service.cacheStatistics.missCount, 4)
    XCTAssertEqual(service.cacheStatistics.hitCount, 0)
  }

  func testProfileAndPresentationChangesInvalidateExpectedArticles() {
    let profile = SiteProfile.defaultProfile
    let firstDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "First",
      slug: "First",
      bodyMarkdown: String(repeating: "First body. ", count: 12)
    )
    let secondDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Second",
      slug: "second",
      bodyMarkdown: String(repeating: "Second body. ", count: 12)
    )
    let service = ContentHealthReportService(cache: ContentHealthReportCache())

    _ = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )

    let presentation = [
      firstDraft.id: ContentHealthDraftPresentation(
        title: "Renamed in presentation",
        markdownPath: profile.markdownPath(for: firstDraft)
      )
    ]
    let presentationReport = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: presentation
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 3)
    XCTAssertEqual(service.cacheStatistics.hitCount, 1)
    XCTAssertEqual(presentationReport.draftSummaries.first?.draftTitle, "Renamed in presentation")

    var changedProfile = profile
    changedProfile.slugValidationRule = .disabled
    _ = service.report(
      drafts: [firstDraft, secondDraft],
      profile: changedProfile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertEqual(service.cacheStatistics.missCount, 5)
    XCTAssertEqual(service.cacheStatistics.hitCount, 1)
  }

  func testResourceMetadataChangeInvalidatesArticle() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ContentHealthIncrementalCache-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let sourceURL = directory.appendingPathComponent("hero.jpg")
    try Data(repeating: 1, count: 4_096).write(to: sourceURL)
    let profile = SiteProfile.defaultProfile
    let attachment = DraftAttachment(
      originalFilename: "hero.jpg",
      relativePublishPath: "/images/hero.jpg",
      repositoryPath: "static/images/hero.jpg",
      altText: "Hero",
      sourceFilePath: sourceURL.path
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Image",
      slug: "image",
      bodyMarkdown: String(repeating: "Image body. ", count: 12),
      attachments: [attachment]
    )
    let service = ContentHealthReportService(cache: ContentHealthReportCache())

    _ = service.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])
    _ = service.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])
    XCTAssertEqual(service.cacheStatistics.missCount, 1)
    XCTAssertEqual(service.cacheStatistics.hitCount, 1)

    try Data(repeating: 2, count: 8_192).write(to: sourceURL)
    _ = service.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])
    XCTAssertEqual(service.cacheStatistics.missCount, 2)
    XCTAssertEqual(service.cacheStatistics.hitCount, 1)
  }

  func testUnreadableResourceFallsBackToFullRecomputation() {
    let profile = SiteProfile.defaultProfile
    let attachment = DraftAttachment(
      originalFilename: "missing.jpg",
      relativePublishPath: "/images/missing.jpg",
      repositoryPath: "static/images/missing.jpg",
      altText: "Missing",
      sourceFilePath: "/definitely/missing/content-health.jpg"
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Missing image",
      slug: "missing-image",
      bodyMarkdown: String(repeating: "Missing image body. ", count: 12),
      attachments: [attachment]
    )
    let service = ContentHealthReportService(cache: ContentHealthReportCache())

    _ = service.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])
    _ = service.report(
      drafts: [draft], profile: profile, sitePreflightIssues: [], presentations: [:])

    XCTAssertEqual(service.cacheStatistics.entryCount, 0)
    XCTAssertEqual(service.cacheStatistics.missCount, 2)
    XCTAssertEqual(service.cacheStatistics.uncacheableCount, 2)
  }

  func testDeletedDraftIsPrunedAndAsyncReportReusesSyncSummary() async throws {
    let profile = SiteProfile.defaultProfile
    let firstDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "First",
      slug: "first",
      bodyMarkdown: String(repeating: "First body. ", count: 12)
    )
    let secondDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Second",
      slug: "second",
      bodyMarkdown: String(repeating: "Second body. ", count: 12)
    )
    let service = ContentHealthReportService(cache: ContentHealthReportCache())
    let synchronous = service.report(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    let asynchronous = try await service.reportAsync(
      drafts: [firstDraft, secondDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )

    XCTAssertEqual(synchronous.draftSummaries, asynchronous.draftSummaries)
    XCTAssertEqual(service.cacheStatistics.hitCount, 2)

    _ = service.report(
      drafts: [firstDraft],
      profile: profile,
      sitePreflightIssues: [],
      presentations: [:]
    )
    XCTAssertEqual(service.cacheStatistics.entryCount, 1)
  }
}

// MARK: - Repeated paragraph review and snapshot invalidation

@MainActor
final class ContentHealthParagraphRepairTests: XCTestCase {
  private let paragraph = "📝 Café 这是一段足够长的待复核正文。\r\n第二行保留原文。"

  private func preview(_ store: WorkbenchStore) async throws -> ContentHealthParagraphRepair {
    let result = await store.reviewRepeatedParagraphs(
      in: Set(store.drafts.map(\.id)), profileID: store.activeProfileID,
      expectedVersion: store.contentHealthSnapshotVersion)
    return try XCTUnwrap(result)
  }

  func testSelectedRepeatsAcrossArticlesPreserveBytesAndRecoveryVersionsAfterReopening()
    async throws
  {
    let url = try TestWorkbenchFactory.temporaryPersistenceURL()
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let twice = paragraph + "\r\n\r\n" + paragraph
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "First", tags: ["Tag"],
      bodyMarkdown: twice + "\r\n\r\n" + paragraph + "\r\n")
    let second = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Second",
      bodyMarkdown: "Intro\n\n" + twice + "\n\nLast")
    let untouched = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Keep", bodyMarkdown: twice)
    store.setDrafts([first, second, untouched])
    let plan = try await preview(store)
    let a = try XCTUnwrap(plan.articles.first { $0.id == first.id })
    let b = try XCTUnwrap(plan.articles.first { $0.id == second.id })
    XCTAssertEqual(a.removals.map(\.line), [4, 7])
    XCTAssertEqual(a.removals.map(\.paragraph), [paragraph, paragraph])
    XCTAssertEqual(store.draft(for: first.id)?.bodyMarkdown, first.bodyMarkdown)
    XCTAssertTrue(store.draftVersions.isEmpty)
    let selection = Set([try XCTUnwrap(a.removals.last).id, try XCTUnwrap(b.removals.first).id])
    XCTAssertEqual(
      store.applyRepeatedParagraphRepair(plan, selected: selection),
      .applied(articles: 2, paragraphs: 2))
    XCTAssertEqual(store.applyRepeatedParagraphRepair(plan, selected: selection), .stale)
    let reopened = try TestWorkbenchFactory.makeStore(fileURL: url)
    let saved = try XCTUnwrap(reopened.draft(for: first.id))
    XCTAssertEqual(Array(saved.bodyMarkdown.utf8), Array((twice + "\r\n").utf8))
    XCTAssertEqual(saved.tags, ["Tag"])
    XCTAssertEqual(
      reopened.draft(for: second.id)?.bodyMarkdown, "Intro\n\n" + paragraph + "\n\nLast")
    XCTAssertEqual(reopened.draft(for: untouched.id)?.bodyMarkdown, twice)
    for draft in [first, second] {
      let version = try XCTUnwrap(reopened.versions(for: draft.id).first)
      XCTAssertEqual(Array(version.draft.bodyMarkdown.utf8), Array(draft.bodyMarkdown.utf8))
    }
    XCTAssertTrue(reopened.versions(for: untouched.id).isEmpty)
  }

  func testReviewExcludesMaskedOffSiteConflictExamplesAndWhitespaceDifferences() async throws {
    let store = try TestWorkbenchFactory.makeStore()
    store.updatePrivacySettings(.init(masksPrivateContent: true))
    let site = store.activeProfileID
    let twice = paragraph + "\n\n" + paragraph
    let allowed = ArticleDraft(siteProfileID: site, title: "Allowed", bodyMarkdown: twice)
    let local = ArticleDraft(
      siteProfileID: site, scope: .general, title: "Local", bodyMarkdown: twice)
    let hidden = ArticleDraft(
      siteProfileID: site, title: "Private", visibility: .private, bodyMarkdown: twice)
    let other = ArticleDraft(siteProfileID: UUID(), title: "Other", bodyMarkdown: twice)
    let excluded = [
      "<<<<<<< HEAD\nA\n=======\nB\n>>>>>>> branch\n\n" + twice,
      "~~~md\n" + twice + "\n~~~", "<!--\n" + twice + "\n-->",
      paragraph + "  \n\n" + paragraph,
      paragraph + "\n\n" + paragraph.decomposedStringWithCanonicalMapping,
    ].map { ArticleDraft(siteProfileID: site, title: "Skip", bodyMarkdown: $0) }
    store.setDrafts([allowed, local, hidden, other] + excluded)
    let plan = try await preview(store)
    XCTAssertEqual(plan.articles.map(\.id), [allowed.id])
    XCTAssertEqual(store.applyRepeatedParagraphRepair(plan, selected: [UUID()]), .stale)
    XCTAssertTrue(store.draftVersions.isEmpty)
  }

  func testOnePendingEditRejectsTheBatchBeforeVersionsOrWrites() async throws {
    let store = try TestWorkbenchFactory.makeStore()
    let twice = paragraph + "\n\n" + paragraph
    let drafts = ["First", "Second"].map {
      ArticleDraft(siteProfileID: store.activeProfileID, title: $0, bodyMarkdown: twice)
    }
    store.setDrafts(drafts)
    let plan = try await preview(store)
    let selected = Set(plan.articles.flatMap { $0.removals.map(\.id) })
    XCTAssertEqual(selected.count, 2)
    let id = drafts[1].id
    let buffer = store.draftBodyEditorBuffer(for: id)
    let staged = try XCTUnwrap(store.stageDraftBody("新输入", for: id, baseRevision: buffer.revision))
    XCTAssertTrue(staged.wasAccepted)
    XCTAssertEqual(store.applyRepeatedParagraphRepair(plan, selected: selected), .stale)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: id), staged.buffer)
    XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, twice)
    XCTAssertTrue(store.draftVersions.isEmpty)
  }

  func testMaskOrSiteChangedAfterPreviewCannotWrite() async throws {
    let store = try TestWorkbenchFactory.makeStore()
    store.updatePrivacySettings(.init(masksPrivateContent: false))
    let hidden = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Hidden", visibility: .private,
      bodyMarkdown: paragraph + "\n\n" + paragraph)
    store.setDrafts([hidden])
    let plan = try await preview(store)
    let selection = Set(plan.articles.flatMap { $0.removals.map(\.id) })
    XCTAssertEqual(selection.count, 1)
    store.updatePrivacySettings(.init(masksPrivateContent: true))
    XCTAssertEqual(store.applyRepeatedParagraphRepair(plan, selected: selection), .stale)
    store.updatePrivacySettings(.init(masksPrivateContent: false))
    _ = store.createProfile(named: "Second site")
    XCTAssertEqual(store.applyRepeatedParagraphRepair(plan, selected: selection), .stale)
    XCTAssertEqual(store.draft(for: hidden.id)?.bodyMarkdown, hidden.bodyMarkdown)
    XCTAssertTrue(store.versions(for: hidden.id).isEmpty)
  }
}
