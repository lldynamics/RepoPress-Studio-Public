import Combine
import Foundation
import PublishingAICore
import PublishingCoreSupport
import PublishingKnowledgeCore
import PublishingTestSupport
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class ArticleInfoAssistControllerTests: XCTestCase {
  func testPickerAndPreviewDefaultToEmptyFieldsAndPreserveTagBoundaries() {
    let draft = ArticleDraft(
      siteProfileID: UUID(), title: "Original title", slug: "original-slug",
      tags: ["Swift, macOS"])
    let requestedFields = Set(AIPublishingMetadataField.allCases)
    let picker = ArticleInfoReviewProjection.options(
      for: draft, fields: requestedFields, explicitlyRequestedField: nil)

    XCTAssertEqual(picker.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(picker.first { $0.field == .tags }?.value, ["Swift, macOS"])

    let response = AIPublishingActionResult(kind: .draftFrontMatterPack, content: "")
    let retained = AIPublishingMetadataSuggestion(
      titles: ["First title", "Second title"], slugs: ["first-slug", "second-slug"],
      summary: "A generated summary.", tags: ["Swift", "macOS"])
    let review = ArticleInfoReviewProjection.fields(
      for: response, retainedSuggestion: retained, baseline: draft,
      requestedFields: requestedFields, explicitlyRequestedField: nil)

    XCTAssertEqual(review.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(
      review.first { $0.field == .slug }?.candidates, [["first-slug"], ["second-slug"]])
    XCTAssertEqual(review.first { $0.field == .tags }?.originalValue, ["Swift, macOS"])
    XCTAssertEqual(review.first { $0.field == .tags }?.candidates, [["Swift", "macOS"]])
    XCTAssertEqual(
      ArticleInfoReviewProjection.selectedSuggestion(from: review).summary, "A generated summary.")
    XCTAssertTrue(ArticleInfoReviewProjection.selectedSuggestion(from: review).tags.isEmpty)
  }

  func testExplicitRequestForExistingSummaryPreselectsOnlySummary() {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "Original", summary: "Existing summary")
    let options = ArticleInfoReviewProjection.options(
      for: draft, fields: [.summary], explicitlyRequestedField: .summary)
    let fields = ArticleInfoReviewProjection.fields(
      for: .init(kind: .draftFrontMatterPack, content: ""),
      retainedSuggestion: .init(titles: ["Unrequested title"], summary: "New summary"),
      baseline: draft, requestedFields: [.summary], explicitlyRequestedField: .summary)

    XCTAssertEqual(options.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(fields.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(fields.first?.originalValue, ["Existing summary"])
  }

  func testStructuredPreviewRequiresRetainedSuggestionAndCompleteResponse() {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "Old title")
    let text = "Title: A new title\nSummary: A new article summary."
    let complete = AIPublishingActionResult(kind: .draftFrontMatterPack, content: text)
    let truncated = AIPublishingActionResult(
      kind: .draftFrontMatterPack, content: text, isTruncated: true)
    let retained = AIPublishingMetadataSuggestion(
      titles: ["A new title"], summary: "A new article summary.")

    for (result, suggestion) in [(complete, nil), (truncated, retained)] {
      XCTAssertTrue(
        ArticleInfoReviewProjection.fields(
          for: result, retainedSuggestion: suggestion, baseline: draft,
          requestedFields: [.title, .summary], explicitlyRequestedField: nil
        ).isEmpty)
    }
  }

  func testControllerRoutesConfirmedFieldsAndUndoThroughPersistedStore() async throws {
    let summary = "A reviewed summary for this article"
    let fixture = try Fixture(
      transport: .init(contents: [
        """
        ## Title
        First proposed title
        Second proposed title
        ## Summary
        \(summary)
        ## Tags
        Ignored tags
        """
      ]))
    defer { fixture.tearDown() }
    let (store, draft) = (fixture.store, fixture.first)
    let controller = ArticleInfoAssistController()
    try generate(controller, draft: draft, fields: [.title, .summary], fixture: fixture)
    await waitFor { !controller.isGenerating }
    let review = try XCTUnwrap(review(from: controller))
    var fields = review.fields
    XCTAssertEqual(fields.map(\.field), [.title, .summary])
    XCTAssertEqual(fields.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(store.draft(for: draft.id)?.summary, draft.summary)

    let titleIndex = try XCTUnwrap(fields.firstIndex { $0.field == .title })
    fields[titleIndex].isSelected = true
    fields[titleIndex].candidateIndex = 1
    let result = controller.apply(fields, review: review, store: store) { $0 == draft.id }
    let recordID = try XCTUnwrap(result.undoRecordID)
    let persisted = try XCTUnwrap(fixture.persistence.load()?.drafts.first { $0.id == draft.id })
    XCTAssertEqual(persisted.title, "Second proposed title")
    XCTAssertEqual(persisted.summary, summary)
    XCTAssertEqual(persisted.tags, draft.tags)
    XCTAssertEqual(persisted.bodyMarkdown, draft.bodyMarkdown)

    var edited = try XCTUnwrap(store.draft(for: draft.id))
    edited.title = "Writer's subsequent edit"
    store.updateDraft(edited)

    var restoredDraftID: UUID?
    let restored = controller.undo(
      recordID, review: review, store: store, isCurrentDraft: { $0 == draft.id },
      onRestored: { restoredDraftID = $0 })
    XCTAssertEqual(restoredDraftID, draft.id)
    XCTAssertNil(restored.undoRecordID)
    let afterUndo = try XCTUnwrap(fixture.persistence.load()?.drafts.first { $0.id == draft.id })
    XCTAssertEqual(afterUndo.title, edited.title)
    XCTAssertEqual(afterUndo.summary, draft.summary)
    XCTAssertEqual(afterUndo.tags, draft.tags)
  }

  func testClosingRequestAndSwitchingDraftKeepsOnlyReplacementReview() async throws {
    let transport = ArticleInfoFixtureTransport(
      contents: ["## Summary\nFirst article returned late.", "## Summary\nOnly second article."],
      waitsBeforeFirstResponse: true)
    let fixture = try Fixture(transport: transport)
    defer { fixture.tearDown() }
    let controller = ArticleInfoAssistController()
    let selection = CurrentValueSubject<UUID?, Never>(fixture.first.id)

    try generate(
      controller, draft: fixture.first, fields: [.summary], fixture: fixture, selection: selection)
    await waitFor { await transport.requestCount == 1 }
    controller.cancel()
    XCTAssertNil(controller.presentation)

    selection.send(fixture.second.id)
    try generate(
      controller, draft: fixture.second, fields: [.summary], fixture: fixture, selection: selection)
    await waitFor { !controller.isGenerating }
    await transport.releaseFirstResponse()
    await waitFor { await transport.responseCount == 2 }

    let review = try XCTUnwrap(review(from: controller))
    XCTAssertEqual(review.baseline.id, fixture.second.id)
    XCTAssertEqual(review.fields.first?.selectedValue, ["Only second article"])
    XCTAssertNil(fixture.store.aiMetadataSuggestion(for: fixture.first.id))

    selection.send(fixture.first.id)
    XCTAssertNil(controller.presentation)
    let feedback = controller.apply(
      review.fields, review: review, store: fixture.store
    ) { selection.value == $0 }
    XCTAssertNil(feedback.undoRecordID)
    XCTAssertEqual(fixture.store.draft(for: fixture.second.id)?.summary, fixture.second.summary)
  }

  func testPublishFieldReviewRefreshesOnlyOwnedDraftOnApplyAndUndo() async throws {
    let summary = "A reviewed summary for this article"
    let fixture = try Fixture(
      transport: .init(contents: ["## Title\nIgnored title\n## Summary\n\(summary)"]))
    defer { fixture.tearDown() }
    let (store, draft) = (fixture.store, fixture.first)
    store.selectDraft(fixture.second.id)
    let window = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draft.id)
    let session = WorkspacePublishSession()
    session.observeWindow(window, profileChanges: store.publishing.activeProfileChanges)

    let owner = try await generatePublishReview(session: session, window: window, fixture: fixture)
    let review = try XCTUnwrap(review(from: owner.controller))
    XCTAssertEqual(review.fields.map(\.field), [.summary])
    XCTAssertEqual(review.fields.filter(\.isSelected).map(\.field), [.summary])
    XCTAssertEqual(store.draft(for: draft.id)?.summary, draft.summary)
    XCTAssertFalse(session.isRefreshingChecks)

    let isCurrent: (UUID) -> Bool = {
      session.ownsFieldReview(owner, draftID: $0, window: window, store: store, manualRepairID: nil)
    }
    let onChanged: (UUID) -> Void = {
      session.refreshFieldReview(
        owner, draftID: $0, window: window, store: store, currentManualRepairID: { nil })
    }
    var unselected = review.fields
    unselected[0].isSelected = false
    let noChange = owner.controller.apply(
      unselected, review: review, store: store, onApplied: onChanged, isCurrentDraft: isCurrent)
    XCTAssertNil(noChange.undoRecordID)
    XCTAssertFalse(session.isRefreshingChecks)

    let applied = owner.controller.apply(
      review.fields, review: review, store: store, onApplied: onChanged, isCurrentDraft: isCurrent)
    let recordID = try XCTUnwrap(applied.undoRecordID)
    XCTAssertTrue(session.isRefreshingChecks)
    await session.waitUntilIdle()
    XCTAssertEqual(store.cachedPreflightResult(for: draft.id)?.context.draftID, draft.id)
    XCTAssertEqual(store.cachedPublishPreview(for: draft.id)?.publishPackage.draftSummary, summary)
    XCTAssertEqual(store.selectedDraftID, fixture.second.id)
    XCTAssertEqual(store.draft(for: draft.id)?.title, draft.title)

    _ = owner.controller.undo(
      recordID, review: review, store: store, isCurrentDraft: isCurrent, onRestored: onChanged)
    XCTAssertTrue(session.isRefreshingChecks)
    await session.waitUntilIdle()
    XCTAssertEqual(store.cachedPreflightResult(for: draft.id)?.context.draftID, draft.id)
    let restoredPreview = try XCTUnwrap(store.cachedPublishPreview(for: draft.id))
    XCTAssertNil(restoredPreview.publishPackage.draftSummary)
    XCTAssertEqual(store.selectedDraftID, fixture.second.id)
    XCTAssertEqual(store.draft(for: fixture.second.id)?.summary, fixture.second.summary)
  }

  func testPublishFieldReviewRejectsStaleDraftWindowSiteAndRepair() async throws {
    let fixture = try Fixture(
      transport: .init(contents: Array(repeating: "## Summary\nA proposed summary.", count: 4)))
    defer { fixture.tearDown() }
    let (store, draft) = (fixture.store, fixture.first)
    let session = WorkspacePublishSession()
    let window = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draft.id)
    session.observeWindow(window, profileChanges: store.publishing.activeProfileChanges)
    let profileID = store.activeProfileID
    let repairID = UUID()

    let invalidations: [() -> UUID?] = [
      {
        window.selectDraft(fixture.second.id) { _ in }
        window.selectDraft(draft.id) { _ in }
        return repairID
      },
      {
        window.restoreStorageIfNeeded(
          windowIDRawValue: UUID().uuidString, selectedSectionRawValue: "",
          fallbackSection: .writing, fallbackDraftID: draft.id)
        return repairID
      },
      {
        store.selectProfile(fixture.otherProfileID)
        store.selectProfile(profileID)
        return repairID
      },
      { UUID() },
    ]
    for invalidate in invalidations {
      let owner = try await generatePublishReview(
        session: session, window: window, fixture: fixture, manualRepairID: repairID)
      let review = try XCTUnwrap(review(from: owner.controller))
      let currentRepair = invalidate()
      let feedback = owner.controller.apply(
        review.fields, review: review, store: store,
        onApplied: { _ in XCTFail("A stale review cannot apply changes") },
        isCurrentDraft: {
          session.ownsFieldReview(
            owner, draftID: $0, window: window, store: store, manualRepairID: currentRepair)
        })
      XCTAssertNil(feedback.undoRecordID)
      session.refreshFieldReview(
        owner, draftID: draft.id, window: window, store: store,
        currentManualRepairID: { currentRepair })
      XCTAssertFalse(session.isRefreshingChecks)
      XCTAssertEqual(store.draft(for: draft.id)?.summary, draft.summary)
    }
  }

  func testSameSiteEmissionKeepsReviewUntilActualSiteSwitch() throws {
    let fixture = try Fixture(transport: .init(contents: []))
    defer { fixture.tearDown() }
    let store = fixture.store
    let profileID = store.activeProfileID
    let controller = ArticleInfoAssistController()
    controller.presentPicker(for: fixture.first, store: store, fields: [.summary])
    store.selectProfile(profileID)
    XCTAssertNotNil(controller.presentation)

    store.selectProfile(fixture.otherProfileID)
    store.selectProfile(profileID)
    XCTAssertNil(controller.presentation)
  }

  func testPublishFieldReviewOnlyDismissesExpectedOwnerAndItsRefresh() throws {
    let fixture = try Fixture(transport: .init(contents: []))
    defer { fixture.tearDown() }
    let (store, draftID) = (fixture.store, fixture.first.id)
    let window = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    let session = WorkspacePublishSession()
    func presentReview() throws -> WorkspacePublishSession.FieldReview {
      session.presentFieldReview(
        draftID: draftID, target: .metadata(field: "summary"), window: window,
        store: store, manualRepairID: nil, isCompact: true)
      return try XCTUnwrap(session.fieldReview)
    }
    let oldOwner = try presentReview()
    let owner = try presentReview()
    session.refreshFieldReview(
      owner, draftID: draftID, window: window, store: store, currentManualRepairID: { nil })
    session.dismissFieldReview(oldOwner.id)
    XCTAssertEqual(session.fieldReview?.id, owner.id)
    XCTAssertTrue(session.isRefreshingChecks)

    session.dismissFieldReview(owner.id)
    XCTAssertNil(session.fieldReview)
    XCTAssertNil(owner.controller.presentation)
    XCTAssertFalse(session.isRefreshingChecks)
  }

  func testDraftRefreshJoinsSupersedingScopedPreflight() async throws {
    let fixture = try Fixture(transport: .init(contents: []))
    defer { fixture.tearDown() }
    let (store, draftID) = (fixture.store, fixture.first.id)
    let wordCount = AsyncStream<Void>.makeStream()
    store.draftWordCountRefreshTasks[draftID] = Task {
      for await _ in wordCount.stream {}
    }
    defer { wordCount.continuation.finish() }

    let window = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    let session = WorkspacePublishSession()
    let currentContext: @MainActor () -> WorkspacePublishSession.Context? = {
      session.context(window: window, store: store, target: .article(draftID))
    }
    let context = try XCTUnwrap(currentContext())
    let repairID = UUID()
    var completed = false
    XCTAssertTrue(
      session.refreshDraftChecks(
        context: context, repairID: repairID, store: store, currentContext: currentContext,
        currentRepairID: { repairID }, onResult: { completed = true }))

    let calculations = store.publishingStore.publishSession
    await waitFor { calculations.draftPreflightRefreshTasks[draftID] != nil }
    let original = try XCTUnwrap(calculations.draftPreflightRefreshTasks[draftID])
    let replacement = Task { await store.runPreflight(for: draftID) }
    await waitFor {
      guard let current = calculations.draftPreflightRefreshTasks[draftID] else { return false }
      return current.generation != original.generation
    }
    wordCount.continuation.finish()
    let result = await replacement.value
    await session.waitUntilIdle()
    XCTAssertNotNil(result)
    XCTAssertEqual(store.cachedPublishPreview(for: draftID)?.context.draftID, draftID)
    XCTAssertTrue(completed)
  }

  private func generatePublishReview(
    session: WorkspacePublishSession,
    window: WorkspaceWindowSession,
    fixture: Fixture,
    manualRepairID: UUID? = nil
  ) async throws -> WorkspacePublishSession.FieldReview {
    let store = fixture.store
    session.presentFieldReview(
      draftID: fixture.first.id, target: .metadata(field: "summary"), window: window,
      store: store, manualRepairID: manualRepairID, isCompact: false)
    let owner = try XCTUnwrap(session.fieldReview)
    let currentPicker: ArticleInfoPicker? =
      if case .picker(let picker) = owner.controller.presentation { picker } else { nil }
    let picker = try XCTUnwrap(currentPicker)
    XCTAssertEqual(picker.fields.map(\.field), [.summary])
    XCTAssertEqual(picker.fields.filter(\.isSelected).map(\.field), [.summary])
    owner.controller.generate(picker, selectedIDs: ["summary", "title"], store: store) {
      session.ownsFieldReview(
        owner, draftID: $0, window: window, store: store, manualRepairID: manualRepairID)
    }
    await waitFor { !owner.controller.isGenerating }
    return owner
  }

  private func generate(
    _ controller: ArticleInfoAssistController,
    draft: ArticleDraft,
    fields: Set<AIPublishingMetadataField>,
    fixture: Fixture,
    selection: CurrentValueSubject<UUID?, Never>? = nil
  ) throws {
    controller.presentPicker(
      for: draft, store: fixture.store, fields: fields, explicitSingleField: true,
      draftChanges: selection?.eraseToAnyPublisher())
    let currentPicker: ArticleInfoPicker? =
      if case .picker(let picker) = controller.presentation { picker } else { nil }
    let picker = try XCTUnwrap(currentPicker)
    controller.generate(picker, selectedIDs: Set(picker.fields.map(\.id)), store: fixture.store) {
      if let selection { return selection.value == $0 }
      return draft.id == $0
    }
    XCTAssertTrue(controller.isGenerating)
  }

  private func review(from controller: ArticleInfoAssistController) -> ArticleInfoReview? {
    if case .review(let review) = controller.presentation { return review }
    return nil
  }

  private func waitFor(
    file: StaticString = #filePath,
    line: UInt = #line,
    _ isReady: () async -> Bool
  ) async {
    let timeout = ContinuousClock.now.advanced(by: .seconds(4))
    while ContinuousClock.now < timeout {
      if await isReady() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for article information.", file: file, line: line)
  }

  @MainActor
  private struct Fixture {
    let directory: URL
    let persistence: WorkbenchPersistence
    let store: WorkbenchStore
    let first: ArticleDraft
    let second: ArticleDraft
    let otherProfileID: UUID

    init(transport: ArticleInfoFixtureTransport) throws {
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ArticleInfoAssist-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      persistence = WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workspace.json"))
      var profile = SiteProfile.defaultProfile
      profile.aiProviderConfig = AIProviderConfig(
        preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: "article-info-fixture",
        requiresAPIKey: false)
      first = ArticleDraft(
        siteProfileID: profile.id, title: "Original title", slug: "original-slug", tags: ["Swift"],
        bodyMarkdown: "The first article includes a short original body.")
      second = ArticleDraft(
        siteProfileID: profile.id, title: "Second original title", slug: "second-original-slug",
        bodyMarkdown: "The second article has separate metadata.")
      var otherProfile = SiteProfile.defaultProfile
      otherProfile.id = UUID()
      otherProfileID = otherProfile.id
      let snapshot = WorkbenchSnapshot(
        profiles: [profile, otherProfile], activeProfileID: profile.id, drafts: [first, second],
        releaseRecords: [])
      store = WorkbenchStore(
        persistence: persistence,
        initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
        safeMode: true,
        knowledgeLibraryService: KnowledgeLibraryService(
          rootURL: directory.appendingPathComponent("knowledge")),
        knowledgeStartsAutomaticServices: false,
        keychainTokenStore: .inMemoryAI(),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
        aiPublishingAssistantService: AIPublishingAssistantService(
          client: AIChatCompletionClient(transport: transport))
      )
    }

    func tearDown() { try? FileManager.default.removeItem(at: directory) }
  }
}

private actor ArticleInfoFixtureTransport: AIChatTransport {
  private let contents: [String]
  private let waitsBeforeFirstResponse: Bool
  private var firstResponseReleased = false
  private var firstResponse: CheckedContinuation<Void, Never>?
  private(set) var requestCount = 0
  private(set) var responseCount = 0

  init(contents: [String], waitsBeforeFirstResponse: Bool = false) {
    self.contents = contents
    self.waitsBeforeFirstResponse = waitsBeforeFirstResponse
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let index = requestCount
    requestCount += 1
    guard contents.indices.contains(index), let url = request.url else {
      throw URLError(.badServerResponse)
    }
    if index == 0 && waitsBeforeFirstResponse && !firstResponseReleased {
      await withCheckedContinuation { firstResponse = $0 }
    }
    responseCount += 1
    let payload = try JSONSerialization.data(withJSONObject: [
      "model": "article-info-fixture",
      "choices": [["message": ["role": "assistant", "content": contents[index]]]],
    ])
    let response = try XCTUnwrap(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (payload, response)
  }

  func releaseFirstResponse() {
    firstResponseReleased = true
    firstResponse?.resume()
    firstResponse = nil
  }
}
