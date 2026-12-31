import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class SlugReferenceUpdateReviewTests: XCTestCase {
  @MainActor
  func testBatchRollbackReversesPartialWritesWithoutOverwritingNewEdits() {
    for competingEdit in [false, true] {
      let first = UUID()
      let second = UUID()
      let third = UUID()
      let changes = [first, second, third].map {
        MarkdownBatchBodyTransaction.Change(id: $0, title: "test", before: "after", after: "before")
      }
      var bodies = Dictionary(
        uniqueKeysWithValues: changes.map {
          (
            $0.id,
            DraftBodyEditorBuffer(
              draftID: $0.id, bodyMarkdown: "after", revision: 7, isDirty: false)
          )
        })
      let outcome = MarkdownBatchBodyTransaction.perform(
        changes,
        revisionMatching: {
          bodies[$0]?.bodyMarkdown == $1 ? bodies[$0]?.revision : nil
        },
        write: { id, text, revision in
          if id == second {
            if competingEdit {
              bodies[first]?.revision += 1
              bodies[first]?.bodyMarkdown = "newer"
            }
            return nil
          }
          XCTAssertEqual(bodies[id]?.revision, revision)
          bodies[id]?.bodyMarkdown = text
          bodies[id]?.revision += 1
          return bodies[id]?.revision
        })
      XCTAssertFalse(outcome.completed)
      XCTAssertEqual(
        outcome.states, [competingEdit ? .needsReview : .restored, .conflict, .pending])
      XCTAssertEqual(bodies[first]?.bodyMarkdown, competingEdit ? "newer" : "after")
      XCTAssertEqual(bodies[second]?.bodyMarkdown, "after")
      XCTAssertEqual(bodies[third]?.bodyMarkdown, "after")
    }
  }

  @MainActor
  func testReopenedResultUsesTheOriginalLinkRangesAndRejectsLaterEdits() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func open() -> WorkbenchStore {
      WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment())
    }
    let original = open()
    let target = ArticleDraft(
      siteProfileID: original.activeProfileID, title: "Target", slug: "new",
      pendingSlugRedirectPaths: ["/very-long-old/"], permalink: "/new/")
    let source = ArticleDraft(
      siteProfileID: original.activeProfileID, title: "Source", slug: "source",
      bodyMarkdown: "🍊[one](/very-long-old/) [two](/very-long-old/#anchor)")
    original.setDrafts([target, source])
    XCTAssertTrue(original.updateReferencesForPendingSlugChange(draftID: target.id).wasApplied)
    await original.waitForPendingSave()
    let store = open()
    let result = SlugReferenceUpdateResult.reviewSavedBatch(in: store)
    let receipt = try XCTUnwrap(result.availableUndo)
    XCTAssertTrue(result.isVisible(in: store))
    let article = try XCTUnwrap(result.review?.articles.first)
    XCTAssertEqual(article.changes.map(\.oldTarget), ["/very-long-old/", "/very-long-old/"])
    var edited = try XCTUnwrap(store.draft(for: source.id))
    edited.bodyMarkdown = "Local text"
    store.updateDraft(edited)
    XCTAssertEqual(result.undoing(receipt, in: store).undoOutcome?.wasApplied, false)
    XCTAssertNil(SlugReferenceUpdateResult.reviewSavedBatch(in: store).availableUndo)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, "Local text")
    await store.waitForPendingSave()
  }

  @MainActor
  func testResultOffersUndoOnlyForItsVisibleUnconsumedBatch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let target = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Target", slug: "new",
      pendingSlugRedirectPaths: ["/old/"], permalink: "/new/")
    var source = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Source", slug: "source",
      bodyMarkdown: "[link](/old/)")
    store.setDrafts([target, source])
    let review = try XCTUnwrap(SlugReferenceUpdateReview(store: store, draftID: target.id))
    let application = store.updateReferencesForPendingSlugChange(
      draftID: target.id, expectedImpact: review.impact, expectedTargetSlug: review.targetSlug)
    let result = SlugReferenceUpdateResult(application: application, review: review)
    let receipt = try XCTUnwrap(result.availableUndo)
    XCTAssertTrue(result.isVisible(in: store))
    let undone = result.undoing(receipt, in: store)
    XCTAssertEqual(undone.undoOutcome?.wasApplied, true)
    XCTAssertNil(undone.availableUndo)
    XCTAssertEqual(store.draft(for: source.id)?.bodyMarkdown, source.bodyMarkdown)
    source.visibility = .private
    store.updateDraft(source)
    XCTAssertFalse(result.isVisible(in: store))
    XCTAssertNil(SlugReferenceUpdateReview(store: store, draftID: target.id))
  }

  func testReviewPreservesTheOriginalAuthorityForEverySameSiteURL() throws {
    var profile = SiteProfile.defaultProfile
    profile.deploymentSiteURL = "https://example.test"
    let target = ArticleDraft(
      siteProfileID: profile.id, title: "Destination", slug: "updated",
      pendingSlugRedirectPaths: ["/old/"], permalink: "/new/")
    let source = ArticleDraft(
      siteProfileID: profile.id, title: "Read", slug: "read",
      bodyMarkdown: "📄 <https://EXAMPLE.test:443/old/?a=1#中文> https://example.test/old/#ref.")
    let service = SlugChangeRedirectService()
    let impact = try XCTUnwrap(
      service.impact(target: target, drafts: [target, source], profile: profile))
    let review = try XCTUnwrap(
      SlugReferenceUpdateReview(
        profileID: profile.id, impact: impact, targetSlug: target.slug,
        sources: [source.id: (source, source.bodyMarkdown, "content/read.md")]))
    let article = try XCTUnwrap(review.articles.first)
    XCTAssertEqual(
      article.changes.map(\.oldTarget),
      ["https://EXAMPLE.test:443/old/", "https://example.test/old/"])
    XCTAssertEqual(
      article.changes.map(\.newTarget),
      ["https://EXAMPLE.test:443/new/", "https://example.test/new/"])
    XCTAssertEqual(
      service.replacementBodies(for: impact, target: target, drafts: [target, source])?[source.id],
      "📄 <https://EXAMPLE.test:443/new/?a=1#中文> https://example.test/new/#ref.")
  }

  func testPreviewShowsExactUnicodeTokenRangesAndWikiReplacement() throws {
    let profileID = UUID()
    let targetID = UUID()
    let body = "中文 [link](/old/#section) and [[old#part]]"
    let source = ArticleDraft(
      siteProfileID: profileID, title: "来源", slug: "source",
      bodyMarkdown: body)
    let text = body as NSString
    let markdown = SiteLinkReference(
      sourceDraftID: source.id, sourceTitle: source.title,
      anchorText: "link", target: "/old/#section", syntax: .markdown,
      targetUTF16Range: text.range(of: "/old/"), resolution: .pendingSlugRedirect)
    let wiki = SiteLinkReference(
      sourceDraftID: source.id, sourceTitle: source.title,
      anchorText: "", target: "old#part", syntax: .wiki,
      targetUTF16Range: text.range(of: "old", options: .backwards), resolution: .pendingSlugRedirect
    )
    let impact = SlugChangeImpact(
      targetDraftID: targetID, targetTitle: "Target",
      oldRoutes: ["/old/"], newRoute: "/new/", references: [markdown, wiki],
      conflictingAliasRoutes: [])

    let review = try XCTUnwrap(
      SlugReferenceUpdateReview(
        profileID: profileID, impact: impact,
        targetSlug: "new-slug", sources: [source.id: (source, body, "content/source.md")]))

    XCTAssertEqual(review.articles.count, 1)
    XCTAssertEqual(review.articles[0].changes.map(\.oldTarget), ["/old/", "old"])
    XCTAssertEqual(review.articles[0].changes.map(\.newTarget), ["/new/", "new-slug"])
    XCTAssertEqual(review.articles[0].path, "content/source.md")
  }

  func testPreviewRefusesReferencesMissingTheirSourceDocument() {
    let impact = SlugChangeImpact(
      targetDraftID: UUID(), targetTitle: "Target",
      oldRoutes: ["/old/"], newRoute: "/new/",
      references: [
        SiteLinkReference(
          sourceDraftID: UUID(), sourceTitle: "Missing", anchorText: "",
          target: "/old/", syntax: .markdown, targetUTF16Range: NSRange(location: 0, length: 5),
          resolution: .pendingSlugRedirect)
      ], conflictingAliasRoutes: [])
    XCTAssertNil(
      SlugReferenceUpdateReview(
        profileID: UUID(), impact: impact,
        targetSlug: "new", sources: [:]))
  }

  func testPhase15SlugReviewFilteringBatchRegexAndFilenameAltHelpers() throws {
    let profileID = UUID()
    let targetID = UUID()
    let body = "See [guide](/old-guide/) here"
    let source = ArticleDraft(
      siteProfileID: profileID, title: "Architecture Guide", slug: "arch", bodyMarkdown: body)
    let text = body as NSString
    let ref = SiteLinkReference(
      sourceDraftID: source.id, sourceTitle: source.title,
      anchorText: "guide", target: "/old-guide/", syntax: .markdown,
      targetUTF16Range: text.range(of: "/old-guide/"), resolution: .pendingSlugRedirect
    )
    let impact = SlugChangeImpact(
      targetDraftID: targetID, targetTitle: "Target",
      oldRoutes: ["/old-guide/"], newRoute: "/new-guide/", references: [ref],
      conflictingAliasRoutes: []
    )
    let review = try XCTUnwrap(
      SlugReferenceUpdateReview(
        profileID: profileID, impact: impact, targetSlug: "new-guide",
        sources: [source.id: (source, body, "content/posts/arch.md")]
      )
    )
    XCTAssertEqual(review.filteredArticles(searchText: "arch.md").count, 1)
    XCTAssertTrue(review.filteredArticles(searchText: "nonexistent").isEmpty)
    XCTAssertTrue(review.summaryText.contains("/old-guide/ -> /new-guide/"))

    XCTAssertNil(
      MarkdownBatchReplaceHelper.regexValidationMessage(
        query: "[unclosed", usesRegularExpression: false
      )
    )
    XCTAssertNotNil(
      MarkdownBatchReplaceHelper.regexValidationMessage(
        query: "[unclosed", usesRegularExpression: true
      )
    )
    XCTAssertNil(
      MarkdownBatchReplaceHelper.regexValidationMessage(
        query: "\\bSwift\\b", usesRegularExpression: true
      )
    )

    XCTAssertEqual(
      InsertedImageMetadataDraft.suggestedAltFromFilename("macos_editor-overview.png"),
      "macos editor overview"
    )
  }
}
