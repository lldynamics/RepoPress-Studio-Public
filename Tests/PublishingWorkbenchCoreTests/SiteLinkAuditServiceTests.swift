import PublishingDomainContracts
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

final class SiteLinkAuditServiceTests: XCTestCase {
  func testRelativeRoutesHandleUnicodeAndMalformedPercentEncodingWithoutCrashing() {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .vitePress
    profile.contentRoot = "docs"
    profile.markdownPathPattern = "docs/{slug}.md"
    for prefix in ["中文", "[draft]", "bad%ZZ", "emoji😀"] {
      let sibling = ArticleDraft(
        siteProfileID: profile.id, title: "Sibling", slug: "\(prefix)/sibling", bodyMarkdown: ""
      )
      let child = ArticleDraft(
        siteProfileID: profile.id, title: "Child", slug: "\(prefix)/source/child", bodyMarkdown: ""
      )
      let source = ArticleDraft(
        siteProfileID: profile.id, title: "Source", slug: "\(prefix)/source",
        bodyMarkdown: "[sibling](../sibling/) [child](./child/) [missing](../missing-page/)"
      )
      let report = SiteLinkAuditService().report(
        drafts: [source, sibling, child], profile: profile
      )
      XCTAssertEqual(report.references.count, 3, prefix)
      XCTAssertEqual(report.references[0].resolvedDraftID, sibling.id, prefix)
      XCTAssertEqual(report.references[0].resolution, .validInternal, prefix)
      XCTAssertEqual(report.references[1].resolvedDraftID, child.id, prefix)
      XCTAssertEqual(report.references[1].resolution, .validInternal, prefix)
      XCTAssertNil(report.references[2].resolvedDraftID, prefix)
    }
  }

  func testResolvesRelativeMarkdownRoutesAliasesAndPendingSlugRoutes() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .vitePress
    profile.contentRoot = "docs"
    profile.markdownPathPattern = "docs/{slug}.md"
    let target = ArticleDraft(
      siteProfileID: profile.id,
      title: "Target Note",
      slug: "target",
      aliases: ["/kept-alias/"],
      pendingSlugRedirectPaths: ["/old-target/"]
    )
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "guide/source",
      bodyMarkdown: "[relative](../target.md) [alias](/kept-alias/) [old](/old-target/)"
    )

    let report = SiteLinkAuditService().report(drafts: [source, target], profile: profile)

    XCTAssertEqual(report.references.count, 3)
    XCTAssertEqual(report.references[0].resolvedDraftID, target.id)
    XCTAssertEqual(report.references[0].resolution, .validInternal)
    XCTAssertEqual(report.references[1].resolution, .validInternal)
    XCTAssertEqual(report.references[2].resolution, .pendingSlugRedirect)
    XCTAssertEqual(report.items.filter { $0.kind == .slugRedirectReference }.count, 1)
  }

  func testScansWikiAutolinksAndBareURLsWhileIgnoringCodeAndImages() throws {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let target = ArticleDraft(
      siteProfileID: profile.id,
      title: "Wiki Target",
      slug: "wiki-target"
    )
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: """
        [[Wiki Target#part|label]]
        <https://example.com/docs>
        https://example.org/raw
        ![image](/missing.png)
        `[[Missing Inline Code]]`
        ```md
        [missing](/inside-code/)
        ```
        """
    )

    let report = SiteLinkAuditService().report(drafts: [source, target], profile: profile)

    XCTAssertEqual(report.references.count, 3)
    XCTAssertEqual(report.references.first?.syntax, .wiki)
    XCTAssertEqual(report.references.first?.resolvedDraftID, target.id)
    XCTAssertEqual(report.references.filter { $0.resolution == .external }.count, 2)
    XCTAssertFalse(report.items.contains { $0.target.contains("inside-code") })
    XCTAssertFalse(report.items.contains { $0.target.contains("missing.png") })
  }

  func testAuditKeepsCodeExamplesLiteralAndLocalWikiFragmentsOutOfTheEditableRange() {
    let profile = SiteProfile.defaultProfile
    let body = """
      😀 [[#小节|跳转]] [[Old?view=1#详情|old]] [外链](https://example.org?q=1)
      ~~~~md
      ~~~~ still inside
      [example](/must-stay/)
      ~~~~
      ``outer ` inner`` then `[example](/inline/)`
      [real](/visible/)
      """
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "Source", slug: "source", bodyMarkdown: body)
    let references = SiteLinkAuditService().report(drafts: [source], profile: profile).references
    XCTAssertEqual(
      references.map(\.target), ["#小节", "Old?view=1#详情", "https://example.org?q=1", "/visible/"])
    XCTAssertEqual(references.first?.resolution, .sameDocument)
    XCTAssertEqual(
      references.map { (body as NSString).substring(with: $0.targetUTF16Range) },
      ["", "Old", "https://example.org", "/visible/"])
  }

  func testDestinationRangeCoversOnlyPathAndPreservesFragment() throws {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let target = ArticleDraft(siteProfileID: profile.id, title: "Old", slug: "new")
    var changedTarget = target
    changedTarget.pendingSlugRedirectPaths = ["/old/"]
    let body = "Read [the old page](/old/#details) now."
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: body
    )

    let reference = try XCTUnwrap(
      SiteLinkAuditService().report(drafts: [source, changedTarget], profile: profile)
        .references.first
    )

    XCTAssertEqual((body as NSString).substring(with: reference.targetUTF16Range), "/old/")
    XCTAssertEqual(reference.target, "/old/#details")
    XCTAssertEqual(reference.resolution, .pendingSlugRedirect)
  }

  func testAsyncAuditOnlyProbesTheSelectedSiteAndPreservesDuplicateInputProvenance() async throws {
    let profile = SiteProfile.defaultProfile
    let first = ArticleDraft(
      siteProfileID: profile.id, title: "First", slug: "first",
      bodyMarkdown: "[page](https://first.example/)")
    var second = first
    second.title = "Second"
    second.bodyMarkdown = "[page](https://second.example/)"
    let other = ArticleDraft(
      siteProfileID: UUID(), title: "Other", slug: "other",
      bodyMarkdown: "[page](https://other.example/)")
    let service = SiteLinkAuditService(
      externalProbe: SiteExternalLinkProbe { url in
        XCTAssertNotEqual(url.host, "other.example")
        return SiteExternalLinkProbeResult(url: url, statusCode: 404)
      })
    let report = try await service.reportAsync(drafts: [first, second, other], profile: profile)
    XCTAssertEqual(
      report.items.filter { $0.kind == .externalDead }.map(\.draftTitle).sorted(),
      ["First", "Second"])
    XCTAssertEqual(
      ArticleBacklinksGraphService().report(drafts: [first, first, other], profile: profile)
        .totalArticleCount, 1)
  }

  func testCancellationDuringFinalProbeDiscardsItsReport() async {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Test", slug: "test",
      bodyMarkdown: "[page](https://example.org/)")
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let service = SiteLinkAuditService(
      externalProbe: SiteExternalLinkProbe { url in
        started.continuation.finish()
        for await _ in release.stream { break }
        return SiteExternalLinkProbeResult(url: url, statusCode: 404)
      })
    let task = Task { try await service.reportAsync(drafts: [draft], profile: profile) }
    for await _ in started.stream { break }
    task.cancel()
    release.continuation.finish()
    switch await task.result {
    case .success: XCTFail("Cancelled link audit returned a report")
    case .failure(let error): XCTAssertTrue(error is CancellationError)
    }
  }

  func testAsyncExternalProbeDistinguishesConfirmedDeadFromTemporaryFailure() async throws {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let source = ArticleDraft(
      siteProfileID: profile.id,
      title: "External",
      slug: "external",
      bodyMarkdown: "[gone](https://example.com/gone) [slow](https://example.org/slow)"
    )
    let service = SiteLinkAuditService(
      externalProbe: SiteExternalLinkProbe { url in
        if url.host == "example.com" {
          return SiteExternalLinkProbeResult(url: url, statusCode: 404, finalURL: url)
        }
        return SiteExternalLinkProbeResult(url: url, failureMessage: "timeout")
      }
    )

    let report = try await service.reportAsync(drafts: [source], profile: profile)

    XCTAssertTrue(
      report.items.contains {
        $0.target.contains("gone") && $0.kind == .externalDead && $0.severity == .error
      })
    XCTAssertTrue(
      report.items.contains {
        $0.target.contains("slow") && $0.kind == .externalUnverified && $0.severity == .warning
      })
  }
}

final class SiteUnpublishImpactServiceTests: XCTestCase {
  func testPreviewResolvesTargetAliasesAndRepeatedLinksButExcludesSelfOtherSiteAndGeneralDraft() {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .vitePress
    profile.contentRoot = "docs"
    profile.markdownPathPattern = "docs/{slug}.md"
    let target = ArticleDraft(
      siteProfileID: profile.id, title: "目标", slug: "target", aliases: ["/old-target/"],
      draft: false, bodyMarkdown: "[自身](/target/)", status: .published)
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "来源", slug: "source", draft: false,
      bodyMarkdown: "[当前](/target/) [别名](/old-target/)", status: .published)
    let privateSource = ArticleDraft(
      siteProfileID: profile.id, title: "私密来源", slug: "private", draft: false, visibility: .private,
      bodyMarkdown: "[目标](/target/)", status: .published)
    let unpublishedSource = ArticleDraft(
      siteProfileID: profile.id, title: "编辑中来源", slug: "editing", bodyMarkdown: "[目标](/target/)",
      status: .draft)
    let otherSite = ArticleDraft(
      siteProfileID: UUID(), title: "其他站点", slug: "other", draft: false,
      bodyMarkdown: "[目标](/target/)", status: .published)
    let general = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "通用草稿", slug: "general",
      bodyMarkdown: "[目标](/target/)", status: .draft)

    let preview = SiteUnpublishImpactService().preview(
      target: target,
      drafts: [target, source, privateSource, unpublishedSource, otherSite, general],
      profile: profile)

    XCTAssertEqual(preview.sourceArticleCount, 3)
    XCTAssertEqual(preview.referenceCount, 4)
    XCTAssertEqual(
      Set(preview.sources.map(\.sourceDraftID)),
      Set([source.id, privateSource.id, unpublishedSource.id])
    )
    XCTAssertEqual(Set(preview.sources.map(\.id)).count, preview.referenceCount)
  }

  func testSnapshotInvalidatesForCandidateInputChangesButIgnoresOrdering() {
    let profile = SiteProfile.defaultProfile
    let target = ArticleDraft(
      siteProfileID: profile.id, title: "目标", slug: "target", draft: false, bodyMarkdown: "# 目标",
      status: .published)
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "来源", slug: "source", draft: false,
      bodyMarkdown: "[目标](/target/)", status: .published)
    let preview = SiteUnpublishImpactService().preview(
      target: target, drafts: [target, source], profile: profile)

    XCTAssertTrue(
      preview.remainsValid(target: target, sources: [source, target], profile: profile))
    var editedSource = source
    editedSource.aliases = ["/new-source/"]
    XCTAssertFalse(
      preview.remainsValid(target: target, sources: [target, editedSource], profile: profile))
    let added = ArticleDraft(siteProfileID: profile.id, title: "新增", slug: "new")
    XCTAssertFalse(
      preview.remainsValid(target: target, sources: [target, source, added], profile: profile))
    var changedProfile = profile
    changedProfile.repositoryPublishStrategy = .direct
    XCTAssertFalse(
      preview.remainsValid(target: target, sources: [target, source], profile: changedProfile))
    var movedTarget = target
    movedTarget.assignToSite(UUID())
    XCTAssertFalse(
      preview.remainsValid(target: movedTarget, sources: [movedTarget, source], profile: profile))
  }

  func testSnapshotInvalidatesWhenTargetIsRemovedOrSourceBodyChanges() {
    let profile = SiteProfile.defaultProfile
    let target = ArticleDraft(
      siteProfileID: profile.id, title: "目标", slug: "target", draft: false, bodyMarkdown: "# 目标",
      status: .published)
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "来源", slug: "source", draft: false,
      bodyMarkdown: "[目标](/target/)", status: .published)
    let preview = SiteUnpublishImpactService().preview(
      target: target, drafts: [target, source], profile: profile)

    XCTAssertFalse(preview.remainsValid(target: target, sources: [source], profile: profile))
    var editedSource = source
    editedSource.bodyMarkdown += "\n变化"
    XCTAssertFalse(
      preview.remainsValid(target: target, sources: [target, editedSource], profile: profile))
  }
}

final class SiteBrokenLinkReviewTests: XCTestCase {
  private var profile: SiteProfile {
    var value = SiteProfile.defaultProfile
    value.markdownPathPattern = "content/posts/{slug}.md"
    return value
  }

  private func fixtures() -> [ArticleDraft] {
    [
      ArticleDraft(
        siteProfileID: profile.id, title: "Source", slug: "source",
        bodyMarkdown: "😀 [one](/missing/#part) and [two](/missing/#part) `[/missing/]`"),
      ArticleDraft(siteProfileID: profile.id, title: "Target", slug: "target"),
    ]
  }

  private func review(_ drafts: [ArticleDraft]) throws -> SiteBrokenLinkReview {
    guard
      let result = SiteBrokenLinkReviewService().prepare(
        sourceID: drafts[0].id, replacementID: drafts[1].id, brokenTarget: "/missing/#part",
        sourceRevision: 7, replacementRevision: 3, drafts: drafts, profile: profile)
    else { throw NSError(domain: "SyntheticReviewRejected", code: 1) }
    return result
  }

  func testConfirmationPreservesUnicodeFragmentLabelAndCodeWithoutMutatingInputs() throws {
    let drafts = fixtures()
    let proposal = try review(drafts)
    let plan = try XCTUnwrap(
      SiteBrokenLinkReviewService().confirm(
        proposal, sourceRevision: 7, replacementRevision: 3,
        drafts: Array(drafts.reversed()), profile: profile))
    XCTAssertEqual(plan.replacedCount, 2)
    XCTAssertEqual(plan.expectedBodyRevision, 7)
    XCTAssertEqual(plan.expectedBody, drafts[0].bodyMarkdown)
    XCTAssertEqual(
      plan.proposedBody,
      "😀 [one](/posts/target/#part) and [two](/posts/target/#part) `[/missing/]`")
    XCTAssertTrue(drafts[0].bodyMarkdown.contains("/missing/"))
  }

  func testRejectsSourceAndReplacementRevisionChangesEvenWithIdenticalBody() throws {
    let drafts = fixtures()
    let proposal = try review(drafts)
    for pair: (UInt64, UInt64) in [(8, 3), (7, 4)] {
      XCTAssertNil(
        SiteBrokenLinkReviewService().confirm(
          proposal, sourceRevision: pair.0, replacementRevision: pair.1,
          drafts: drafts, profile: profile))
    }
  }

  func testRejectsPrivacySiteBodyAndRouteChangesAfterReview() throws {
    let original = fixtures()
    let proposal = try review(original)
    let mutations: [(inout ArticleDraft) -> Void] = [
      { $0.visibility = .private }, { $0.assignToSite(UUID()) },
      { $0.bodyMarkdown += " changed" }, { $0.slug += "-changed" },
      { $0.updatedAt = $0.updatedAt.addingTimeInterval(1) },
    ]
    for index in original.indices {
      for mutate in mutations {
        var changed = original
        mutate(&changed[index])
        XCTAssertNil(
          SiteBrokenLinkReviewService().confirm(
            proposal, sourceRevision: 7, replacementRevision: 3,
            drafts: changed, profile: profile))
      }
    }
  }

  func testRejectsMissingDuplicateForeignPrivateOrSelfCandidates() throws {
    let original = fixtures()
    for index in original.indices {
      var drafts = original
      drafts[index].visibility = .private
      XCTAssertThrowsError(try review(drafts))
      drafts = original
      drafts[index].assignToSite(UUID())
      XCTAssertThrowsError(try review(drafts))
    }
    XCTAssertThrowsError(try review(original + [original[1]]))
    XCTAssertNil(
      SiteBrokenLinkReviewService().prepare(
        sourceID: original[0].id, replacementID: original[0].id, brokenTarget: "/missing/#part",
        sourceRevision: 7, replacementRevision: 3, drafts: original, profile: profile))
    XCTAssertNil(
      SiteBrokenLinkReviewService().confirm(
        try review(original), sourceRevision: 7, replacementRevision: 3,
        drafts: [original[0]], profile: profile))
  }

  func testRejectsProfileChangesAndNewRouteCollisions() throws {
    let drafts = fixtures()
    let proposal = try review(drafts)
    var changed = profile
    changed.markdownPathPattern = "docs/{slug}.md"
    XCTAssertNil(
      SiteBrokenLinkReviewService().confirm(
        proposal, sourceRevision: 7, replacementRevision: 3, drafts: drafts, profile: changed))
    let collision = ArticleDraft(siteProfileID: profile.id, title: "Other", slug: "target")
    XCTAssertNil(
      SiteBrokenLinkReviewService().confirm(
        proposal, sourceRevision: 7, replacementRevision: 3,
        drafts: drafts + [collision], profile: profile))
  }

  func testDoesNotRewriteValidOrExternalTargets() {
    let drafts = fixtures()
    for target in ["https://example.invalid/", "/posts/target/"] {
      var changed = drafts
      changed[0].bodyMarkdown = "[link](\(target))"
      XCTAssertNil(
        SiteBrokenLinkReviewService().prepare(
          sourceID: changed[0].id, replacementID: changed[1].id, brokenTarget: target,
          sourceRevision: 7, replacementRevision: 3, drafts: changed, profile: profile))
    }
  }
}

@MainActor
final class SiteBrokenLinkStoreReviewTests: XCTestCase {
  private func fixture() throws -> (WorkbenchStore, WorkbenchPersistence, [ArticleDraft]) {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "BrokenLinkReview")
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let drafts = [
      ArticleDraft(
        siteProfileID: profile.id, title: "Source", slug: "source",
        bodyMarkdown: "[link](/missing/)"),
      ArticleDraft(siteProfileID: profile.id, title: "Target", slug: "target"),
    ]
    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id,
      drafts: drafts, releaseRecords: [])
    let store = WorkbenchStore(
      persistence: persistence,
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    return (store, persistence, drafts)
  }

  private func review(_ store: WorkbenchStore, _ drafts: [ArticleDraft]) throws
    -> SiteBrokenLinkReview
  {
    try XCTUnwrap(
      store.prepareBrokenLinkReview(
        sourceID: drafts[0].id,
        replacementID: drafts[1].id, brokenTarget: "/missing/"))
  }

  func testCommitSavesSnapshotRecoveryVersionAndSynchronizesEditorBuffer() throws {
    let (store, persistence, drafts) = try fixture()
    let proposal = try review(store, drafts)
    XCTAssertTrue(store.applyBrokenLinkReview(proposal))
    let saved = try XCTUnwrap(persistence.load())
    XCTAssertEqual(
      saved.drafts.first(where: { $0.id == drafts[0].id })?.bodyMarkdown,
      "[link](/posts/target/)")
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: drafts[0].id).bodyMarkdown,
      "[link](/posts/target/)")
    XCTAssertFalse(store.versions(for: drafts[0].id).isEmpty)
    XCTAssertFalse(store.applyBrokenLinkReview(proposal), "A consumed review must not replay")
  }

  func testPendingEditsOnEitherArticleRejectWithoutFlushing() throws {
    for index in 0...1 {
      let (store, _, drafts) = try fixture()
      let proposal = try review(store, drafts)
      _ = store.stageDraftBody("Pending synthetic edit", for: drafts[index].id, baseRevision: 0)
      XCTAssertFalse(store.applyBrokenLinkReview(proposal))
      XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, drafts[0].bodyMarkdown)
      XCTAssertTrue(store.draftBodyEditorBuffer(for: drafts[index].id).isDirty)
    }
  }

  func testQueuedBackgroundSnapshotCannotOverwriteConfirmedRepair() async throws {
    let (store, persistence, drafts) = try fixture()
    let proposal = try review(store, drafts)
    let older = persistence.snapshotInput(from: store)
    store.persistenceStore.saveImmediately(input: older)
    store.persistenceStore.saveImmediately(input: older)
    XCTAssertTrue(store.applyBrokenLinkReview(proposal))
    await store.persistenceStore.waitForCurrentBackgroundSave()
    let saved = try XCTUnwrap(persistence.load())
    XCTAssertEqual(
      saved.drafts.first(where: { $0.id == drafts[0].id })?.bodyMarkdown,
      "[link](/posts/target/)")
    XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, "[link](/posts/target/)")
  }

  func testPersistenceFailureDoesNotInstallProposalOrRecoveryVersion() throws {
    let (store, persistence, drafts) = try fixture()
    let proposal = try review(store, drafts)
    try FileManager.default.createDirectory(
      at: persistence.fileURL, withIntermediateDirectories: false)
    let versions = store.versions(for: drafts[0].id)
    XCTAssertFalse(store.applyBrokenLinkReview(proposal))
    XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, drafts[0].bodyMarkdown)
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: drafts[0].id).bodyMarkdown, drafts[0].bodyMarkdown)
    XCTAssertEqual(store.versions(for: drafts[0].id), versions)
  }

  func testPrivateOrReassignedCandidateRejectsAtCommit() throws {
    for privacy in [true, false] {
      let (store, _, drafts) = try fixture()
      let proposal = try review(store, drafts)
      var target = drafts[1]
      if privacy { target.visibility = .private } else { target.assignToSite(UUID()) }
      store.updateDraft(target)
      XCTAssertFalse(store.applyBrokenLinkReview(proposal))
      XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, drafts[0].bodyMarkdown)
    }
  }
}

final class ArticleBacklinksGraphServiceTests: XCTestCase {
  func testComputesIncomingOutgoingBrokenAndOrphanArticles() {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .hugo

    var leaf = ArticleDraft.empty(profile: profile)
    leaf.title = "Leaf Article"
    leaf.slug = "leaf-article"
    leaf.bodyMarkdown = "No links here."

    let leafRoute = SiteArticleURLResolver().relativeWebPath(
      from: profile.markdownPath(for: leaf),
      profile: profile,
      permalink: leaf.permalink
    )

    var hub = ArticleDraft.empty(profile: profile)
    hub.title = "Hub Article"
    hub.slug = "hub-article"
    hub.bodyMarkdown = "See [Leaf](\(leafRoute)) and [Missing](/posts/missing-page/)."

    var orphan = ArticleDraft.empty(profile: profile)
    orphan.title = "Isolated Note"
    orphan.slug = "isolated-note"
    orphan.bodyMarkdown = "Standalone content."

    var privateDraft = ArticleDraft.empty(profile: profile)
    privateDraft.title = "Private Journal"
    privateDraft.slug = "private-journal"
    privateDraft.visibility = .private
    privateDraft.bodyMarkdown = "Links to [Leaf](\(leafRoute))."

    let service = ArticleBacklinksGraphService()
    let fullReport = service.report(
      drafts: [hub, leaf, orphan, privateDraft],
      profile: profile,
      includePrivateArticles: true
    )

    XCTAssertEqual(fullReport.totalArticleCount, 4)
    XCTAssertEqual(fullReport.totalInternalLinkCount, 2)

    let leafSummary = fullReport.summary(for: leaf.id)
    XCTAssertEqual(leafSummary?.incomingLinks.count, 2)
    XCTAssertEqual(leafSummary?.isOrphan, false)
    XCTAssertEqual(leafSummary?.isIsolated, false)

    let hubSummary = fullReport.summary(for: hub.id)
    XCTAssertEqual(hubSummary?.outgoingLinks.count, 1)
    XCTAssertEqual(hubSummary?.brokenOutgoingLinks.count, 1)
    XCTAssertEqual(hubSummary?.isOrphan, true)
    XCTAssertEqual(hubSummary?.isIsolated, false)

    let orphanSummary = fullReport.summary(for: orphan.id)
    XCTAssertEqual(orphanSummary?.isOrphan, true)
    XCTAssertEqual(orphanSummary?.isIsolated, true)
    XCTAssertTrue(fullReport.orphanArticles.contains(where: { $0.draftID == orphan.id }))

    let publicOnlySummary = service.summary(
      for: leaf.id,
      drafts: [hub, leaf, orphan, privateDraft],
      profile: profile,
      includePrivateArticles: false
    )
    XCTAssertEqual(publicOnlySummary?.incomingLinks.count, 1)
    XCTAssertEqual(publicOnlySummary?.incomingLinks.first?.sourceDraftID, hub.id)
  }
}
