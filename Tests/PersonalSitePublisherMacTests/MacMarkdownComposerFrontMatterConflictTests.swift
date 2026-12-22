import AppKit
import Combine
import PublishingDomainContracts
import PublishingMarkdownCore
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class MacMarkdownComposerFrontMatterConflictTests: XCTestCase {
  func testInvalidFrontMatterRecoveryRejectsMetadataChangedInAnotherWindow() throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MacMarkdownComposerFrontMatterConflict-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let original = try XCTUnwrap(store.selectedDraft)
    let recoveryMetadataRevision = original.editorMetadataRevision

    var secondWindowDraft = original
    secondWindowDraft.tags = ["another-window"]
    XCTAssertTrue(store.updateDraftFromEditor(secondWindowDraft))

    let current = try XCTUnwrap(store.draft(for: original.id))
    XCTAssertNotEqual(current.editorMetadataRevision, recoveryMetadataRevision)
    XCTAssertFalse(
      MacMarkdownFrontMatterRecoveryConflictPolicy.hasMatchingMetadataRevision(
        baseline: recoveryMetadataRevision,
        current: current.editorMetadataRevision
      )
    )
    XCTAssertFalse(
      MacMarkdownFrontMatterRecoveryConflictPolicy.hasMatchingMetadataRevision(
        baseline: nil,
        current: current.editorMetadataRevision
      )
    )
  }
}

@MainActor
final class MarkdownArticleHeaderMetadataTests: XCTestCase {
  func testNoticeRespectsOwnershipThemeResolutionAndSitePreference() {
    var profile = SiteProfile.defaultProfile
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Title", bodyMarkdown: "# Title\nBody")
    func shows(_ resolved: Bool?, conflict: Bool = false) -> Bool {
      MarkdownDuplicateTitleNoticePolicy.shouldShow(
        draft: draft, profile: profile, body: draft.bodyMarkdown,
        hasFrontMatterIssue: conflict, resolvedWarning: resolved)
    }
    XCTAssertFalse(shows(nil), "Wait for automatic theme inspection.")
    XCTAssertTrue(shows(true))
    XCTAssertFalse(shows(false), "A theme that needs body H1 should not warn.")
    XCTAssertFalse(shows(true, conflict: true))
    profile.warnsWhenBodyH1DuplicatesTitle = false
    XCTAssertFalse(shows(true))
    profile.warnsWhenBodyH1DuplicatesTitle = true
    XCTAssertFalse(shows(false))
    XCTAssertTrue(shows(true))
    draft.assignToGeneralDraft(editingProfileID: profile.id)
    XCTAssertFalse(shows(true))
    draft = ArticleDraft(siteProfileID: UUID(), title: "Title", bodyMarkdown: "# Title")
    XCTAssertFalse(shows(true))
  }

  func testSiteArticlesOfferDraftAndReadyWithoutInventingPublishedState() {
    var draft = ArticleDraft(siteProfileID: UUID(), title: "Site article", draft: true)
    XCTAssertEqual(ArticleStatePicker.availableStates(for: draft), [.draft, .ready])
    XCTAssertTrue(draft.setArticleState(.ready))
    XCTAssertEqual(ArticleStatePicker.availableStates(for: draft), [.draft, .ready])
    draft.status = .published
    XCTAssertEqual(ArticleStatePicker.availableStates(for: draft), [.draft, .ready, .published])
    XCTAssertTrue(draft.setArticleState(.draft))
    XCTAssertEqual(ArticleStatePicker.availableStates(for: draft), [.draft, .ready])
    draft.assignToGeneralDraft()
    XCTAssertEqual(ArticleStatePicker.availableStates(for: draft), [.localOnly])
  }

  func testBoundArticleUsesItsOwnerAndPreservesEveryLifecycleStatus() {
    let profile = SiteProfile(name: "Owner", localRepositoryRootPath: "/tmp/header-owner")
    for status in DraftStatus.allCases {
      let draft = ArticleDraft(
        siteProfileID: profile.id, title: "Article", draft: status == .draft, status: status,
        repositoryPath: "content/posts/article.md"
      )
      let metadata = MarkdownArticleHeaderMetadata(draft: draft, profile: profile)
      XCTAssertEqual(metadata.status, status)
      XCTAssertEqual(metadata.statusTitle, draft.articleState.displayName)
      XCTAssertEqual(metadata.relativePath, "content/posts/article.md")
      XCTAssertEqual(metadata.fileURL?.path, "/tmp/header-owner/content/posts/article.md")
    }
  }

  func testUnboundSiteArticleKeepsProposedPathWithoutFinderTarget() {
    let profile = SiteProfile(name: "Owner", localRepositoryRootPath: "/tmp/header-owner")
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Article", slug: "article")
    let metadata = MarkdownArticleHeaderMetadata(draft: draft, profile: profile)
    XCTAssertEqual(metadata.relativePath, profile.markdownPath(for: draft))
    XCTAssertNil(metadata.fileURL)
  }

  func testGeneralDraftDoesNotInventAPathInTheActiveSite() {
    let profile = SiteProfile(name: "Active", localRepositoryRootPath: "/tmp/header-active")
    let draft = ArticleDraft(siteProfileID: profile.id, scope: .general, title: "General")
    let metadata = MarkdownArticleHeaderMetadata(draft: draft, profile: profile)
    XCTAssertTrue(metadata.isGeneralDraft)
    XCTAssertEqual(metadata.statusTitle, ArticleState.localOnly.displayName)
    XCTAssertNil(metadata.relativePath)
    XCTAssertNil(metadata.fileURL)
  }

  func testMismatchedOrMissingOwnerCannotRevealAnotherSiteFile() {
    let profile = SiteProfile(name: "Other", localRepositoryRootPath: "/tmp/header-other")
    let draft = ArticleDraft(siteProfileID: UUID(), title: "Article", repositoryPath: "post.md")
    for owner in [profile, nil] {
      let metadata = MarkdownArticleHeaderMetadata(draft: draft, profile: owner)
      XCTAssertNil(metadata.relativePath)
      XCTAssertNil(metadata.fileURL)
    }
  }

  func testPathsCannotEscapeRepositoryRoot() {
    let profile = SiteProfile(name: "Owner", localRepositoryRootPath: "/tmp/header-owner")
    for path in ["../private.md", "/tmp/private.md", "content/../../private.md", "."] {
      let draft = ArticleDraft(siteProfileID: profile.id, title: "Article", repositoryPath: path)
      XCTAssertNil(MarkdownArticleHeaderMetadata(draft: draft, profile: profile).fileURL, path)
    }
  }

  func testPathMenuKeepsEveryParentReachableForLongAndShortPaths() {
    XCTAssertEqual(
      InteractiveBreadcrumbView.parentPaths(for: "content/posts/2026/10/article.md"),
      ["content", "content/posts", "content/posts/2026", "content/posts/2026/10"]
    )
    XCTAssertEqual(InteractiveBreadcrumbView.parentPaths(for: "article.md"), [])
    XCTAssertEqual(InteractiveBreadcrumbView.parentPaths(for: ""), [])
  }

  func testSwitchingArticlesDoesNotDropMetadataMatchingThePreviousArticle() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let first = ArticleDraft(siteProfileID: store.activeProfileID, scope: .general, title: "First")
    var second = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Second", status: .ready
    )
    store.publishingStore.documents.drafts = [first, second]
    let state = MarkdownArticleHeaderMetadataState(store: store, draftID: first.id)
    state.trackDraft(second.id)
    XCTAssertEqual(state.value.status, .ready)
    let updated = expectation(description: "current article metadata replaces the old projection")
    let observation = state.$value.dropFirst().sink { value in
      if value.status == .draft { updated.fulfill() }
    }
    second.status = .draft
    store.publishingStore.documents.drafts = [first, second]
    await fulfillment(of: [updated], timeout: 1)
    XCTAssertEqual(state.value.status, .draft)
    withExtendedLifetime(observation) {}
  }

  func testHeaderObservationIgnoresBodyEditsAndTracksStatusChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    var draft = try XCTUnwrap(store.selectedDraft)
    let state = MarkdownArticleHeaderMetadataState(store: store, draftID: draft.id)
    var changes = 0
    let subscription = state.objectWillChange.sink { changes += 1 }
    let bodyQuiet = expectation(description: "body-only mutation does not redraw header metadata")
    bodyQuiet.isInverted = true
    let bodyObservation = state.objectWillChange.sink { bodyQuiet.fulfill() }
    draft.bodyMarkdown += "\nNew body"
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    await fulfillment(of: [bodyQuiet], timeout: 0.1)
    bodyObservation.cancel()
    XCTAssertEqual(changes, 0)
    draft = try XCTUnwrap(store.draft(for: draft.id))
    let updated = expectation(description: "committed article status is observed")
    let statusObservation = state.$value.dropFirst().sink { value in
      if value.status == .ready { updated.fulfill() }
    }
    draft.status = .ready
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    await fulfillment(of: [updated], timeout: 1)
    XCTAssertEqual(state.value.status, .ready)
    withExtendedLifetime(statusObservation) {}
    XCTAssertEqual(changes, 1)
    state.trackDraft(UUID())
    XCTAssertNil(state.value.relativePath)
    XCTAssertNil(state.value.fileURL)
    withExtendedLifetime(subscription) {}
  }
}

final class MarkdownMetadataEditingTests: XCTestCase {
  func testDateEditChangesOnlyDateAndPreservesBodyAndRevision() {
    let opening = makeDraft()
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    let updated = MarkdownMetadataEdit.date(date).applying(
      to: opening, openingSnapshot: opening)

    XCTAssertEqual(updated?.date, date)
    XCTAssertEqual(updated?.tags, opening.tags)
    XCTAssertEqual(updated?.categories, opening.categories)
    XCTAssertEqual(updated?.draft, opening.draft)
    assertPreservedFields(updated, from: opening)
  }

  func testTagsCategoriesAndDraftEditsChangeOnlyTheirField() {
    let opening = makeDraft()

    let tags = MarkdownMetadataEdit.tags(["swift", "macOS"]).applying(
      to: opening, openingSnapshot: opening)
    XCTAssertEqual(tags?.tags, ["swift", "macOS"])
    XCTAssertEqual(tags?.categories, opening.categories)
    XCTAssertEqual(tags?.draft, opening.draft)
    assertPreservedFields(tags, from: opening)

    let categories = MarkdownMetadataEdit.categories(["notes"]).applying(
      to: opening, openingSnapshot: opening)
    XCTAssertEqual(categories?.categories, ["notes"])
    XCTAssertEqual(categories?.tags, opening.tags)
    XCTAssertEqual(categories?.draft, opening.draft)
    assertPreservedFields(categories, from: opening)

    let draft = MarkdownMetadataEdit.draft(false).applying(
      to: opening, openingSnapshot: opening)
    XCTAssertEqual(draft?.draft, false)
    XCTAssertEqual(draft?.tags, opening.tags)
    XCTAssertEqual(draft?.categories, opening.categories)
    assertPreservedFields(draft, from: opening)
  }

  func testCurrentBodyMayDifferWithoutInvalidatingMetadataSnapshot() {
    let opening = makeDraft()
    var current = opening
    current.bodyMarkdown = "Changed body"
    current.markBodyUpdated(at: opening.updatedAt.addingTimeInterval(60))

    let updated = MarkdownMetadataEdit.tags(["new"]).applying(
      to: current, openingSnapshot: opening)

    XCTAssertEqual(updated?.bodyMarkdown, current.bodyMarkdown)
    XCTAssertEqual(updated?.tags, ["new"])
    XCTAssertEqual(updated?.editorMetadataRevision, opening.editorMetadataRevision)
  }

  func testMetadataProjectionDriftAtSameRevisionIsRejected() {
    let opening = makeDraft()
    var current = opening
    current.title = "Changed title"

    XCTAssertNil(
      MarkdownMetadataEdit.date(Date()).applying(to: current, openingSnapshot: opening))
  }

  func testCrossDraftAndNewerMetadataRevisionAreRejected() {
    let opening = makeDraft()
    let otherDraft = makeDraft()
    XCTAssertNil(
      MarkdownMetadataEdit.tags(["new"]).applying(to: otherDraft, openingSnapshot: opening))

    var newer = opening
    newer.tags = ["remote"]
    newer.markMetadataUpdated(replacing: opening)
    XCTAssertGreaterThan(newer.editorMetadataRevision, opening.editorMetadataRevision)
    XCTAssertNil(
      MarkdownMetadataEdit.tags(["local"]).applying(to: newer, openingSnapshot: opening))
  }

  private func makeDraft() -> ArticleDraft {
    ArticleDraft(
      siteProfileID: UUID(), title: "Original", date: Date(timeIntervalSince1970: 1_700_000_000),
      slug: "original", tags: ["initial"], categories: ["writing"], draft: true,
      summary: "Summary", bodyMarkdown: "Original body")
  }

  private func assertPreservedFields(_ updated: ArticleDraft?, from opening: ArticleDraft) {
    XCTAssertEqual(updated?.id, opening.id)
    XCTAssertEqual(updated?.bodyMarkdown, opening.bodyMarkdown)
    XCTAssertEqual(updated?.summary, opening.summary)
    XCTAssertEqual(updated?.importedFrontMatter, opening.importedFrontMatter)
    XCTAssertEqual(updated?.editorMetadataRevision, opening.editorMetadataRevision)
  }
}

@MainActor
final class MarkdownImageConversionSynchronizationTests: XCTestCase {
  func testMountedComposerSynchronizesWebPBodyAttachmentAndCoverFrontMatter() async throws {
    let fixture = try makeMountedFixture(includeCover: true)
    defer {
      fixture.window.orderOut(nil)
      try? FileManager.default.removeItem(at: fixture.root)
    }
    let textView = try await mountedTextView(in: fixture.window)
    await drainMainRunLoopUpdates()

    var converted = fixture.draft
    converted.bodyMarkdown = fixture.updatedBody
    converted.attachments[0].originalFilename = "封面.webp"
    converted.attachments[0].relativePublishPath = "/封面.webp"
    converted.attachments[0].repositoryPath = "static/封面.webp"

    XCTAssertTrue(fixture.store.applyImageBatchDraftUpdates([converted.id: converted]))
    await drainMainRunLoopUpdates()
    try await waitUntil {
      textView.string.contains(fixture.updatedBody)
        && fixture.store.draftBodyEditorBuffer(for: converted.id).bodyMarkdown
          == fixture.updatedBody
    }
    await drainMainRunLoopUpdates()

    let stored = try XCTUnwrap(fixture.store.draft(for: converted.id))
    let buffer = fixture.store.draftBodyEditorBuffer(for: converted.id)
    XCTAssertEqual(textView.string, fixture.document(for: stored))
    XCTAssertEqual(buffer.bodyMarkdown, fixture.updatedBody)
    XCTAssertEqual(stored.bodyMarkdown, fixture.updatedBody)
    XCTAssertEqual(stored.attachments.first?.relativePublishPath, "/封面.webp")
    XCTAssertTrue(textView.string.contains("/封面.webp"))
    XCTAssertFalse(textView.string.contains("/封面.jpg"))
    XCTAssertFalse(buffer.bodyMarkdown.contains("/封面.jpg"))
    XCTAssertTrue(textView.string.contains("封面.webp"))
    // The mounted editor can finish updating before the queued snapshot is on disk.
    await fixture.store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fixture.persistenceURL),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.draft(for: converted.id)?.bodyMarkdown, fixture.updatedBody)
    XCTAssertEqual(
      reloaded.draft(for: converted.id)?.attachments.first?.relativePublishPath, "/封面.webp")
  }

  func testMountedComposerSynchronizesInlineWebPWithoutInventingCoverFrontMatter() async throws {
    let fixture = try makeMountedFixture(includeCover: false)
    defer {
      fixture.window.orderOut(nil)
      try? FileManager.default.removeItem(at: fixture.root)
    }
    let textView = try await mountedTextView(in: fixture.window)
    await drainMainRunLoopUpdates()

    var converted = fixture.draft
    converted.bodyMarkdown = fixture.updatedBody
    converted.attachments[0].originalFilename = "插图.webp"
    converted.attachments[0].relativePublishPath = "/插图.webp"
    converted.attachments[0].repositoryPath = "static/插图.webp"

    XCTAssertTrue(fixture.store.applyImageBatchDraftUpdates([converted.id: converted]))
    await drainMainRunLoopUpdates()
    try await waitUntil {
      textView.string.contains(fixture.updatedBody)
        && fixture.store.draftBodyEditorBuffer(for: converted.id).bodyMarkdown
          == fixture.updatedBody
    }
    await drainMainRunLoopUpdates()

    let stored = try XCTUnwrap(fixture.store.draft(for: converted.id))
    XCTAssertEqual(textView.string, fixture.document(for: stored))
    XCTAssertEqual(stored.coverAttachmentID, nil)
    XCTAssertFalse(textView.string.contains("cover:"))
    XCTAssertTrue(textView.string.contains("/插图.webp"))
    XCTAssertFalse(textView.string.contains("/插图.jpg"))
    await fixture.store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fixture.persistenceURL),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.draft(for: converted.id)?.bodyMarkdown, fixture.updatedBody)
    XCTAssertEqual(
      reloaded.draft(for: converted.id)?.attachments.first?.relativePublishPath, "/插图.webp")
  }

  private struct MountedFixture {
    let store: WorkbenchStore
    let window: NSWindow
    let root: URL
    let persistenceURL: URL
    let draft: ArticleDraft
    let updatedBody: String

    @MainActor
    func document(for draft: ArticleDraft) -> String {
      MarkdownFrontMatterEditingService().renderDocument(
        draft: draft,
        profile: store.profile(for: draft),
        bodyMarkdown: draft.bodyMarkdown
      )
    }
  }

  private func makeMountedFixture(includeCover: Bool) throws -> MountedFixture {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("MountedWebP-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let persistenceURL = root.appendingPathComponent("workbench.json")
    let sourceFileURL = root.appendingPathComponent(includeCover ? "封面.jpg" : "插图.jpg")
    try Data("synthetic-image-source".utf8).write(to: sourceFileURL)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let attachment = DraftAttachment(
      originalFilename: includeCover ? "封面.jpg" : "插图.jpg",
      relativePublishPath: includeCover ? "/封面.jpg" : "/插图.jpg",
      repositoryPath: includeCover ? "static/封面.jpg" : "static/插图.jpg",
      altText: includeCover ? "中文封面" : "中文插图",
      sourceFilePath: sourceFileURL.path
    )
    let source = MarkdownImageSource(
      reference: attachment.relativePublishPath,
      altText: attachment.altText,
      widthPercent: 50,
      alignment: .center
    ).rendered()
    let updatedReference = includeCover ? "/封面.webp" : "/插图.webp"
    let updatedBody =
      source.replacingOccurrences(of: attachment.relativePublishPath, with: updatedReference)
      + "\n\n\n"
    var draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      scope: includeCover ? .general : .site(store.activeProfileID),
      title: "中文图片同步",
      slug: "webp-sync",
      bodyMarkdown: source + "\n\n\n",
      attachments: [attachment]
    )
    draft.coverAttachmentID = includeCover ? attachment.id : nil
    let frontMatterService = MarkdownFrontMatterEditingService()
    let generatedFrontMatter = frontMatterService.render(
      draft: draft, profile: store.profile(for: draft))
    let frontMatterDocument =
      includeCover
      ? String(generatedFrontMatter.dropLast(3))
        + "\n[extra]\nog_preview_img = \"/封面.jpg\"\n+++\n\n"
      : generatedFrontMatter + "\n\n"
    let frontMatterResult = MarkdownFrontMatterEditingService().applying(
      frontMatterDocument, to: draft, profile: store.profile(for: draft))
    XCTAssertTrue(frontMatterResult.isValid)
    draft = frontMatterResult.draft
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    var boundDraft = draft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          _ = store.updateDraftFromEditor(updated)
        }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    return MountedFixture(
      store: store, window: window, root: root, persistenceURL: persistenceURL,
      draft: draft, updatedBody: updatedBody)
  }

  private func mountedTextView(in window: NSWindow) async throws -> DroppableMarkdownTextView {
    for _ in 0..<200 {
      if let textView = findTextView(in: window.contentView) { return textView }
      await Task.yield()
    }
    throw NSError(
      domain: "MarkdownImageConversionSynchronizationTests",
      code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "Mounted Composer did not install its native text view."
      ]
    )
  }

  private func findTextView(in view: NSView?) -> DroppableMarkdownTextView? {
    guard let view else { return nil }
    if let textView = view as? DroppableMarkdownTextView { return textView }
    for subview in view.subviews {
      if let textView = findTextView(in: subview) { return textView }
    }
    return nil
  }

  private func waitUntil(
    _ predicate: @escaping @MainActor () -> Bool
  ) async throws {
    for _ in 0..<300 {
      if predicate() { return }
      await Task.yield()
    }
    XCTFail("Timed out waiting for mounted composer synchronization")
  }

  private func drainMainRunLoopUpdates() async {
    await MainRunLoopUpdateDeferral.waitForNextDefaultModeCycle()
    await MainRunLoopUpdateDeferral.waitForNextDefaultModeCycle()
  }
}

@MainActor
final class MarkdownMetadataPillsInteractionTests: XCTestCase {
  func testEachPillAppliesItsOpeningSnapshotAndNormalizesTaxonomy() async throws {
    let draft = ArticleDraft(
      siteProfileID: UUID(), title: "独立元数据测试", tags: ["old"], categories: [],
      draft: false, visibility: .private)
    var dates: [(ArticleDraft, Date)] = []
    var tags: [(ArticleDraft, [String])] = []
    var categories: [(ArticleDraft, [String])] = []
    var statuses: [(ArticleDraft, Bool, ArticleVisibility)] = []
    let ui = EditorAccessibilityFixture(
      MarkdownMetadataPills(
        draft: draft,
        onApplyDate: {
          dates.append(($0, $1))
          return true
        },
        onApplyTags: {
          tags.append(($0, $1))
          return true
        },
        onApplyCategories: {
          categories.append(($0, $1))
          return true
        },
        onApplyDraft: {
          statuses.append(($0, $1, $2))
          return true
        }),
      width: 850, height: 300)
    defer { ui.tearDown() }
    for field in ["发布时间", "标签", "分类", "草稿"] {
      try ui.press(label: "编辑" + field)
      try await ui.wait { ui.element(label: "应用", includePopovers: true) != nil }
      if field == "标签" || field == "分类" {
        let input = try XCTUnwrap(
          ui.elements(includePopovers: true).first {
            $0.accessibilityLabel() == field
              && ($0.accessibilityRole() == .textField || $0.accessibilityRole() == .textArea)
          })
        input.setAccessibilityValue(" Swift ， swift,  iOS  , , \nmacOS ")
        await Task.yield()
      }
      if field == "草稿" {
        try ui.press(label: "标记为草稿", includePopovers: true)
      }
      try ui.press(label: "应用", includePopovers: true)
      try await ui.wait { ui.element(label: "应用", includePopovers: true) == nil }
    }
    XCTAssertEqual(dates.count, 1)
    XCTAssertEqual(dates.first?.0.id, draft.id)
    XCTAssertEqual(dates.first?.1, draft.date)
    XCTAssertEqual(tags.first?.0.editorMetadataRevision, draft.editorMetadataRevision)
    XCTAssertEqual(tags.first?.1, ["Swift", "iOS", "macOS"])
    XCTAssertEqual(categories.first?.1, ["Swift", "iOS", "macOS"])
    XCTAssertEqual(statuses.first?.0.id, draft.id)
    XCTAssertEqual(statuses.first?.1, true)
    XCTAssertEqual(statuses.first?.2, .private)
  }

  func testRejectedMetadataEditKeepsEditorOpenUntilCancelled() async throws {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "冲突测试")
    var attempts = 0
    let ui = EditorAccessibilityFixture(
      MarkdownMetadataPills(
        draft: draft,
        onApplyDate: { _, _ in false },
        onApplyTags: { snapshot, _ in
          XCTAssertEqual(snapshot.id, draft.id)
          attempts += 1
          return false
        },
        onApplyCategories: { _, _ in false },
        onApplyDraft: { _, _, _ in false }), width: 850, height: 300)
    defer { ui.tearDown() }
    try ui.press(label: "编辑标签")
    try await ui.wait { ui.element(label: "应用", includePopovers: true) != nil }
    try ui.press(label: "应用", includePopovers: true)
    try await ui.wait {
      ui.elements(includePopovers: true).contains {
        $0.accessibilityValue() as? String == "元数据已变化，未应用此修改。请重新打开后再试。"
          || $0.accessibilityLabel() == "元数据已变化，未应用此修改。请重新打开后再试。"
      }
    }
    XCTAssertEqual(attempts, 1)
    XCTAssertNotNil(ui.element(label: "应用", includePopovers: true))
    try ui.press(label: "取消", includePopovers: true)
    try await ui.wait { ui.element(label: "应用", includePopovers: true) == nil }
  }

  func testDisabledMetadataPillsCannotOpenAnEditor() {
    let ui = EditorAccessibilityFixture(
      MarkdownMetadataPills(
        draft: ArticleDraft(siteProfileID: UUID(), title: "不可编辑"), isEnabled: false,
        onApplyDate: { _, _ in
          XCTFail("Disabled date edit")
          return false
        },
        onApplyTags: { _, _ in
          XCTFail("Disabled tags edit")
          return false
        },
        onApplyCategories: { _, _ in
          XCTFail("Disabled categories edit")
          return false
        },
        onApplyDraft: { _, _, _ in
          XCTFail("Disabled status edit")
          return false
        }),
      width: 850, height: 300)
    defer { ui.tearDown() }
    for field in ["发布时间", "标签", "分类", "草稿"] {
      XCTAssertEqual(ui.element(label: "编辑" + field)?.isAccessibilityEnabled(), false)
    }
    XCTAssertNil(ui.element(label: "应用", includePopovers: true))
  }
}

@MainActor
final class MarkdownComposerOutlineIntegrationTests: XCTestCase {
  private func mountComposer(
    body: String, analysisClock: any Clock<Duration> = ContinuousClock()
  ) async throws -> (
    EditorAccessibilityFixture, MarkdownComposerEditorSessionState, WorkbenchStore, ArticleDraft,
    UserDefaults
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MountedComposerOutline-\(UUID().uuidString)", isDirectory: true)
    let suite = "MountedComposerOutline-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { @MainActor in
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    defaults.set(false, forKey: "workspace.markdownOutlinePinned")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Mounted outline",
      bodyMarkdown: body)
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    let document = MarkdownFrontMatterEditingService().renderDocument(
      draft: draft, profile: store.profile(for: draft), bodyMarkdown: buffer.bodyMarkdown)
    let session = MarkdownComposerEditorSessionState(
      editorBody: buffer.bodyMarkdown, editorDocument: document,
      selectedRange: NSRange(location: 0, length: 0),
      isFindReplacePresented: false, findQuery: "", replacementText: "",
      isFindCaseSensitive: false, isFindWholeWord: false, isFindRegularExpression: false,
      findMatchSnapshot: .empty, editorScrollRestorationUpdate: nil, editorScrollProgress: 0,
      editorBodyRevision: buffer.revision, analysisClock: analysisClock)
    var fallback = draft
    let router = WorkspaceSceneCommandRouter()
    let ui = EditorAccessibilityFixture(
      MacMarkdownComposerView(
        draft: Binding(
          get: { store.draft(for: draft.id) ?? fallback },
          set: {
            fallback = $0
            _ = store.updateDraftFromEditor($0)
          }),
        store: store, editorSessionState: session
      ).environmentObject(router).defaultAppStorage(defaults), width: 1100, height: 800)
    addTeardownBlock { @MainActor in ui.tearDown() }
    try await ui.wait { session.commandTarget.coordinator?.textView != nil }
    return (ui, session, store, draft, defaults)
  }

  func testVisibleOutlineWaitsForLatestNativeEditBeforeRefreshing() async throws {
    let clock = ManualClock()
    let body = "## Start\nParagraph\n\n## End\n"
    let (ui, session, _, _, _) = try await mountComposer(body: body, analysisClock: clock)
    let view = try XCTUnwrap(session.commandTarget.coordinator?.textView)
    let label = "2 级标题：Start"
    // Let deferred mount restoration schedule its background diagnostics first.
    try await ui.wait { clock.pendingSleepCount == 1 }
    try ui.press(identifier: "markdown-outline-button")
    try await ui.wait { ui.element(label: label)?.isAccessibilityEnabled() == true }
    try ui.press(label: "固定大纲")
    try await ui.wait {
      ui.element(identifier: "markdown-outline-dock") != nil
        && ui.element(label: label)?.isAccessibilityEnabled() == true
        && clock.pendingSleepCount == 0
    }
    let location = NSMaxRange((view.string as NSString).range(of: "## Start"))
    view.insertText("甲", replacementRange: NSRange(location: location, length: 0))
    try await ui.wait {
      session.editorBody.hasPrefix("## Start甲") && clock.pendingSleepCount == 1
        && ui.element(label: label)?.isAccessibilityEnabled() == false
    }
    clock.advance(by: .milliseconds(159))
    XCTAssertEqual(clock.pendingSleepCount, 1)

    // Wake the previous request while AppKit is ahead of the published body.
    view.insertText("乙", replacementRange: NSRange(location: location + 1, length: 0))
    XCTAssertTrue(session.liveBodyMarkdown.hasPrefix("## Start甲乙"))
    XCTAssertTrue(session.editorBody.hasPrefix("## Start甲\n"))
    clock.advance(by: .milliseconds(1))
    XCTAssertEqual(clock.pendingSleepCount, 0)
    try await ui.wait {
      session.editorBody.hasPrefix("## Start甲乙") && clock.pendingSleepCount == 1
    }
    XCTAssertNil(ui.element(label: label + "甲"))
    XCTAssertEqual(ui.element(label: label)?.isAccessibilityEnabled(), false)
    clock.advance(by: .milliseconds(159))
    XCTAssertEqual(clock.pendingSleepCount, 1)
    clock.advance(by: .milliseconds(1))
    try await ui.wait { ui.element(label: label + "甲乙")?.isAccessibilityEnabled() == true }
    try ui.press(label: "2 级标题：End")
    let expected = (session.editorBody as NSString).range(of: "## End").location
    try await ui.wait { session.selectedRange.location == expected }
  }

  func testClosingOutlineDuringDelayRestoresBackgroundCadence() async throws {
    let clock = ManualClock()
    let (ui, session, _, _, _) = try await mountComposer(
      body: "## First\nFirst body\n\n## Last\n", analysisClock: clock)
    try await ui.wait { clock.pendingSleepCount == 1 }
    clock.advance(by: .milliseconds(1_199))
    XCTAssertEqual(clock.pendingSleepCount, 1)
    try ui.press(identifier: "markdown-outline-button")
    try await ui.wait {
      ui.element(label: "2 级标题：First")?.isAccessibilityEnabled() == true
        && clock.pendingSleepCount == 0
    }
    let view = try XCTUnwrap(session.commandTarget.coordinator?.textView)
    let location = NSMaxRange((view.string as NSString).range(of: "## First"))
    view.insertText("X", replacementRange: NSRange(location: location, length: 0))
    try await ui.wait {
      session.editorBody.hasPrefix("## FirstX") && clock.pendingSleepCount == 1
    }
    try ui.press(label: "关闭文章大纲")
    try await ui.wait { ui.element(identifier: "markdown-outline-dock") == nil }
    clock.advance(by: .milliseconds(160))
    try await ui.wait { clock.pendingSleepCount == 1 }
    clock.advance(by: .milliseconds(1_039))
    XCTAssertEqual(clock.pendingSleepCount, 1)
    clock.advance(by: .milliseconds(1))
    XCTAssertEqual(clock.pendingSleepCount, 0)
    let first = try XCTUnwrap(MarkdownOutlineService().outline(in: session.editorBody).first)
    let marker = "markdown-outline-minimap-\(first.id)"
    try await ui.wait {
      ui.element(identifier: marker)?.isAccessibilityEnabled() == true
    }
  }

  func testTransientNativeInputReturningToBoundBodyKeepsOutlineRefresh() async throws {
    let clock = ManualClock()
    let (ui, session, _, _, _) = try await mountComposer(
      body: "## Title\nBody\n", analysisClock: clock)
    try await ui.wait { clock.pendingSleepCount == 1 }
    try ui.press(identifier: "markdown-outline-button")
    try await ui.wait { ui.element(label: "2 级标题：Title")?.isAccessibilityEnabled() == true }
    let view = try XCTUnwrap(session.commandTarget.coordinator?.textView)
    let location = NSMaxRange((view.string as NSString).range(of: "## Title"))
    view.insertText("A", replacementRange: NSRange(location: location, length: 0))
    try await ui.wait {
      session.editorBody.hasPrefix("## TitleA") && clock.pendingSleepCount == 1
    }
    view.insertText("B", replacementRange: NSRange(location: location + 1, length: 0))
    clock.advance(by: .milliseconds(160))
    await Task.yield()
    XCTAssertTrue(session.liveBodyMarkdown.hasPrefix("## TitleAB"))
    view.insertText("", replacementRange: NSRange(location: location + 1, length: 1))
    XCTAssertEqual(session.liveBodyMarkdown, session.editorBody)
    try await ui.wait { ui.element(label: "2 级标题：TitleA")?.isAccessibilityEnabled() == true }
    XCTAssertEqual(clock.pendingSleepCount, 0)
  }

  func testPinnedOutlineTracksContinuousTypingAndNavigatesToUpdatedHeading() async throws {
    let measure = ProcessInfo.processInfo.environment["REPOPRESS_MEASURE_PINNED_OUTLINE"] == "1"
    let paragraph = String(repeating: "一段正文，带有 Markdown 和 emoji 🌲。\n", count: measure ? 50 : 6)
    let body = (0..<(measure ? 160 : 20)).map { "## Chapter \($0)\n\(paragraph)" }
      .joined(separator: "\n")
    let (ui, session, store, draft, _) = try await mountComposer(body: body)
    let textView = try XCTUnwrap(session.commandTarget.coordinator?.textView)
    let label = "2 级标题：Chapter 0"
    let opened = ContinuousClock.now
    try ui.press(identifier: "markdown-outline-button")
    try await ui.wait(timeout: .seconds(30)) {
      ui.element(label: label)?.isAccessibilityEnabled() == true
    }
    try ui.press(label: "固定大纲")
    try await ui.wait(timeout: .seconds(30)) {
      ui.element(identifier: "markdown-outline-dock") != nil
        && ui.element(label: label)?.isAccessibilityEnabled() == true
    }
    let pinned = ContinuousClock.now
    let initialTitle = "## Chapter 0"
    let suffix = String(body.dropFirst(initialTitle.count))
    var title = initialTitle
    var starts: [ContinuousClock.Instant] = []
    var inserts: [Duration] = []
    var checks: [Duration] = []
    let input = measure ? "持续输入测试大纲刷新状态" : "持续输入测试"
    for character in input {
      let location = NSMaxRange((textView.string as NSString).range(of: title))
      guard location != NSNotFound else { return XCTFail("Missing edited heading") }
      starts.append(.now)
      textView.insertText(
        String(character), replacementRange: NSRange(location: location, length: 0))
      let inserted = ContinuousClock.now
      inserts.append(starts[starts.count - 1].duration(to: inserted))
      title.append(character)
      XCTAssertTrue(textView.string.hasSuffix(title + suffix))
      checks.append(inserted.duration(to: .now))
      try await Task.sleep(for: .milliseconds(120))
      XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, title + suffix)
    }
    let updated = title + suffix
    try await ui.wait(timeout: .seconds(30)) { session.editorBody == updated }
    let committed = ContinuousClock.now
    try await ui.wait(timeout: .seconds(30)) {
      session.editorBody == updated
        && ui.element(label: label + input)?.isAccessibilityEnabled() == true
    }
    if measure {
      let ready = ContinuousClock.now
      let gaps = zip(starts, starts.dropFirst()).map { $0.duration(to: $1) }
      print("Pinned outline utf16=\(body.utf16.count) openAndPin=\(opened.duration(to: pinned))")
      print("Pinned outline editStartIntervals=\(gaps)")
      print("Pinned outline inserts=\(inserts)")
      print("Pinned outline documentChecks=\(checks)")
      let last = try XCTUnwrap(starts.last)
      print("Pinned outline lastToBody=\(last.duration(to: committed))")
      print("Pinned outline bodyToOutline=\(committed.duration(to: ready))")
    }
    try ui.press(label: "2 级标题：Chapter 1")
    let target = (updated as NSString).range(of: "## Chapter 1\n").location
    try await ui.wait { session.selectedRange.location == target }
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, updated)
    XCTAssertTrue(session.editorDocument.hasSuffix(updated))
  }

  func testMountedComposerPinsSelectsAndClosesOutlineThenAppliesMetadata() async throws {
    let body = "## First\nFirst section body\n\n### Child\nChild body\n\n## Last\nLast section body"
    let (ui, session, store, draft, defaults) = try await mountComposer(body: body)
    try ui.press(identifier: "markdown-outline-button")
    let items = MarkdownOutlineService().outline(in: body)
    let rowLabel = String(localized: "\(items[2].level) 级标题：\(items[2].title)")
    try await ui.wait(timeout: .seconds(5)) {
      ui.element(label: rowLabel)?.isAccessibilityEnabled() == true
    }
    try ui.press(label: "固定大纲")
    try await ui.wait { ui.element(identifier: "markdown-outline-dock") != nil }
    XCTAssertTrue(defaults.bool(forKey: "workspace.markdownOutlinePinned"))
    try await ui.wait { ui.element(label: rowLabel)?.isAccessibilityEnabled() == true }
    try ui.press(label: rowLabel)
    try await ui.wait { session.selectedRange.location == items[2].headingLocation }
    XCTAssertEqual(session.selectedRange.length, 0)
    XCTAssertEqual(session.editorBody, body)
    XCTAssertTrue(session.editorDocument.hasSuffix(body))
    try ui.press(label: "关闭文章大纲")
    try await ui.wait { ui.element(identifier: "markdown-outline-dock") == nil }
    XCTAssertFalse(defaults.bool(forKey: "workspace.markdownOutlinePinned"))
    try await ui.wait { ui.element(identifier: "markdown-outline-minimap-\(items[0].id)") != nil }
    try ui.press(identifier: "markdown-outline-minimap-\(items[0].id)")
    try await ui.wait { session.selectedRange.location == items[0].headingLocation }

    try ui.press(label: "编辑标签")
    try await ui.wait { ui.element(label: "应用", includePopovers: true) != nil }
    let field = try XCTUnwrap(
      ui.elements(includePopovers: true).first {
        $0.accessibilityLabel() == "标签"
          && ($0.accessibilityRole() == .textField || $0.accessibilityRole() == .textArea)
      })
    field.setAccessibilityValue("Swift, 大纲")
    await Task.yield()
    try ui.press(label: "应用", includePopovers: true)
    try await ui.wait { store.draft(for: draft.id)?.tags == ["Swift", "大纲"] }
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, body)
    XCTAssertEqual(session.editorBody, body)
  }
}
