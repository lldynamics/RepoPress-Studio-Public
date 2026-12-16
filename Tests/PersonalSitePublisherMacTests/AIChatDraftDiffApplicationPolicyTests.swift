import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class AIChatDraftDiffApplicationPolicyTests: XCTestCase {
  func testAcceptsUnchangedSourceDraft() {
    let original = makeDraft()
    var updated = original
    updated.bodyMarkdown = "修改后的正文"
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: updated,
      citations: [],
      applicationKind: .structuredEdit
    )

    XCTAssertTrue(
      AIChatDraftDiffApplicationPolicy.canApply(
        currentDraft: original,
        preview: preview
      )
    )
  }

  func testRejectsBodyChangeAfterPreviewOpened() {
    let original = makeDraft()
    var updated = original
    updated.bodyMarkdown = "修改后的正文"
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: updated,
      citations: []
    )
    var current = original
    current.bodyMarkdown = "用户的新正文"

    XCTAssertFalse(
      AIChatDraftDiffApplicationPolicy.canApply(
        currentDraft: current,
        preview: preview
      )
    )
  }

  func testRejectsMetadataChangeAfterPreviewOpened() {
    let original = makeDraft()
    var updated = original
    updated.bodyMarkdown = "修改后的正文"
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: updated,
      citations: []
    )
    var current = original
    current.summary = "用户刚更新的摘要"

    XCTAssertFalse(
      AIChatDraftDiffApplicationPolicy.canApply(
        currentDraft: current,
        preview: preview
      )
    )
  }

  func testAppliesPreviewToCurrentDraftWithoutRevertingGoalOrGeneralFolder() throws {
    var original = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      scope: .general,
      generalDraftFolderName: "旧文件夹",
      title: "测试",
      slug: "test",
      bodyMarkdown: "原始正文",
      targetWordCount: 800
    )
    var proposed = original
    proposed.bodyMarkdown = "AI 修改后的正文"
    proposed.summary = "AI 摘要"
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: proposed,
      citations: [],
      applicationKind: .structuredEdit
    )

    // A second window changes settings while the preview remains open.
    original.targetWordCount = 1_200
    original.setGeneralDraftFolderName("新文件夹")
    let applied = try XCTUnwrap(
      AIChatDraftDiffApplicationPolicy.appliedDraft(currentDraft: original, preview: preview)
    )

    XCTAssertEqual(applied.bodyMarkdown, "AI 修改后的正文")
    XCTAssertEqual(applied.summary, "AI 摘要")
    XCTAssertEqual(applied.targetWordCount, 1_200)
    XCTAssertEqual(applied.generalDraftFolderName, "新文件夹")
    XCTAssertEqual(applied.scope, original.scope)
    XCTAssertEqual(applied.id, original.id)
  }

  func testRejectsPreviewWithUnrepresentedMetadataChange() {
    let original = makeDraft()
    var proposed = original
    proposed.categories = ["不在当前差异面板显示"]
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: proposed,
      citations: []
    )

    XCTAssertNil(
      AIChatDraftDiffApplicationPolicy.appliedDraft(currentDraft: original, preview: preview)
    )
  }

  func testStagedBodyInAnotherWindowBlocksDiffBeforeStoreWrite() throws {
    let store = makeStore()
    let original = try XCTUnwrap(store.selectedDraft)
    var proposed = original
    proposed.bodyMarkdown = "AI 的旧正文修改"
    let preview = AIChatDraftDiffPreview(
      originalDraft: original,
      updatedDraft: proposed,
      citations: []
    )
    let buffer = store.draftBodyEditorBuffer(for: original.id)
    let staged = try XCTUnwrap(
      store.stageDraftBody(
        "另一窗口尚未提交的正文",
        for: original.id,
        baseRevision: buffer.revision
      )
    )
    XCTAssertTrue(staged.wasAccepted)
    XCTAssertTrue(store.draftBodyEditorBuffer(for: original.id).isDirty)
    XCTAssertEqual(store.draft(for: original.id)?.bodyMarkdown, original.bodyMarkdown)

    // This is the same acceptance gate used by the inspector before it writes
    // a draft or records citation backlinks.
    let applied = AIChatDraftDiffApplicationPolicy.appliedDraft(
      in: store.ai,
      draftID: original.id,
      preview: preview
    )

    XCTAssertNil(applied)
    XCTAssertEqual(store.draft(for: original.id)?.bodyMarkdown, original.bodyMarkdown)
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: original.id).bodyMarkdown,
      "另一窗口尚未提交的正文"
    )
  }

  private func makeStore() -> WorkbenchStore {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIChatDraftDiffApplication-\(UUID().uuidString).json")
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
  }

  private func makeDraft() -> ArticleDraft {
    ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "测试",
      slug: "test",
      bodyMarkdown: "原始正文"
    )
  }
  func testInlineContinuationDoesNotOfferTruncatedTextForAcceptance() {
    let partial = AIPublishingActionResult(
      kind: .continueAfterSelection, content: "Partial continuation", isTruncated: true)
    XCTAssertNil(MarkdownInlineAICompletionPolicy.continuation(from: partial))
    XCTAssertNil(MarkdownInlineAICompletionPolicy.continuation(from: nil))
    let complete = AIPublishingActionResult(
      kind: .continueAfterSelection, content: "Complete continuation")
    XCTAssertEqual(
      MarkdownInlineAICompletionPolicy.continuation(from: complete), "Complete continuation")
  }

  func testNonBodyPreviewsOfferCopyOfTheOriginalResult() {
    let response = "    Generated text [K1]\n"
    let kinds: [AIPublishingActionKind] = [.privacyReview, .draftSocialShare, .titleSummaryTags]
    for kind in kinds {
      let preview = makeSelectionEditPreview(kind: kind, response: response)
      let presentation = SelectionEditPreviewPresentation(preview: preview)
      XCTAssertEqual(presentation.primaryAction, .copy(text: response), kind.rawValue)
    }
  }

  func testTruncatedReadOnlyCopyIncludesTheVisibleWarning() {
    var preview = makeSelectionEditPreview(kind: .privacyReview, response: "Partial report")
    preview.isTruncated = true
    let presentation = SelectionEditPreviewPresentation(preview: preview)

    XCTAssertEqual(presentation.statusNotice, AIPublishingTruncationNotice.marker)
    XCTAssertEqual(
      presentation.primaryAction,
      .copy(text: AIPublishingTruncationNotice.marker + "\n\nPartial report")
    )
  }

  func testBodyPreviewExplainsUnchangedResultAndDisablesApply() {
    var preview = makeSelectionEditPreview(kind: .rewriteSelection, response: "  原始正文\n")
    let unchanged = SelectionEditPreviewPresentation(preview: preview)

    XCTAssertEqual(unchanged.primaryAction, .apply(isEnabled: false))
    XCTAssertEqual(
      unchanged.statusNotice,
      AIPublishingSelectionEditPreviewApplyError.unchangedReplacement.localizedDescription
    )

    preview.replacementText = "改写后的正文"
    let changed = SelectionEditPreviewPresentation(preview: preview)
    XCTAssertEqual(changed.primaryAction, .apply(isEnabled: true))
    XCTAssertNil(changed.statusNotice)
    XCTAssertTrue(changed.supportsWordDiff)
    XCTAssertNotNil(changed.diffStatsLabel)
  }

  func testReviewUsesOnlyApplicableReplacementAndMatchesTheTrimmedPreview() {
    var preview = makeSelectionEditPreview(kind: .rewriteSelection, response: "  16GB  ")
    let presentation = SelectionEditPreviewPresentation(preview: preview)
    XCTAssertEqual(
      presentation.rewriteReview, AIRewriteReview(before: preview.originalText, after: "16GB"))
    XCTAssertEqual(presentation.primaryAction, .apply(isEnabled: true))
    preview.application = .insertAfterRange
    XCTAssertNil(SelectionEditPreviewPresentation(preview: preview).rewriteReview)
    preview.application = .replaceRange
    preview.isTruncated = true
    XCTAssertNil(SelectionEditPreviewPresentation(preview: preview).rewriteReview)
    preview.isTruncated = false
    preview.kind = .privacyReview
    XCTAssertNil(SelectionEditPreviewPresentation(preview: preview).rewriteReview)
  }

  func testWholeBodyReviewDistinguishesReplacementFromAppend() {
    let original = makeDraft()
    var updated = original
    updated.bodyMarkdown += "\n\n16GB"
    let append = AIChatDraftDiffPreview(
      originalDraft: original, updatedDraft: updated, citations: [])
    XCTAssertNil(append.rewriteReview)
    updated.bodyMarkdown = "16GB"
    let replacement = AIChatDraftDiffPreview(
      originalDraft: original, updatedDraft: updated, citations: [],
      applicationKind: .structuredEdit)
    XCTAssertEqual(
      replacement.rewriteReview, AIRewriteReview(before: original.bodyMarkdown, after: "16GB"))
  }

  func testSelectionReviewOpensComparisonWithoutApplyingChanges() async throws {
    var preview = makeSelectionEditPreview(kind: .rewriteSelection, response: "32GB")
    preview.sourceBodyMarkdown = "16GB"
    preview.originalText = "16GB"
    preview.range = NSRange(location: 0, length: 4)
    var didApply = false
    let panel = SelectionEditPreviewPanel(
      preview: preview, onApply: { _ in didApply = true }, onDiscard: {})
    let ui = EditorAccessibilityFixture(panel, width: 720, height: 490)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "ai-rewrite-review-details") != nil }
    XCTAssertTrue(
      ui.element(identifier: "ai-selection-preview-apply")?.isAccessibilityEnabled() == true)
    try ui.press(identifier: "ai-rewrite-review-details")
    try await ui.wait {
      ui.element(identifier: "ai-rewrite-review-comparison", includePopovers: true) != nil
    }
    XCTAssertFalse(didApply)
  }

  func testSelectionEditPreviewPanelAndContextBudgetBarExposeControls() async throws {
    let preview = AIPublishingSelectionEditPreview(
      draftID: UUID(),
      sourceBodyMarkdown: "这一段原始说明文字比较啰嗦，读起来不够顺畅。",
      kind: .rewriteSelection,
      range: NSRange(location: 0, length: 22),
      originalText: "这一段原始说明文字比较啰嗦，读起来不够顺畅。",
      replacementText: "这段说明精炼顺畅。"
    )
    var triggeredRefinement: AIPublishingSelectionQuickRefinement?
    var appliedPreview: AIPublishingSelectionEditPreview?

    let panel = SelectionEditPreviewPanel(
      preview: preview,
      onApply: { appliedPreview = $0 },
      onRefine: { _, refinement in triggeredRefinement = refinement },
      onDiscard: {}
    )
    let panelFixture = EditorAccessibilityFixture(panel, width: 720, height: 380)
    defer { panelFixture.tearDown() }

    try await panelFixture.wait {
      panelFixture.element(identifier: "ai-selection-preview-shorter") != nil
    }
    XCTAssertNotNil(panelFixture.element(identifier: "ai-selection-preview-word-diff"))
    XCTAssertNotNil(panelFixture.element(identifier: "ai-selection-preview-regenerate"))
    XCTAssertNotNil(panelFixture.element(identifier: "ai-selection-preview-conversational"))
    XCTAssertNotNil(panelFixture.element(identifier: "ai-selection-preview-followup-input"))

    try panelFixture.press(identifier: "ai-selection-preview-shorter")
    XCTAssertEqual(triggeredRefinement, .shorter)

    try panelFixture.press(identifier: "ai-selection-preview-apply")
    XCTAssertEqual(appliedPreview?.id, preview.id)

    let estimate = AIChatContextBudgetEstimate(
      modelName: "gpt-4o",
      estimatedPromptTokens: 4_200,
      promptTokenLimit: 120_000,
      contextWindow: 128_000,
      outputTokenReserve: 4_096,
      usageFraction: 0.035,
      isTruncated: true,
      truncationBadges: ["正文节选", "@资料截断"],
      activeSourceCount: 3
    )
    let budgetBar = AIChatContextBudgetBar(
      estimate: estimate,
      loadPreview: {
        AIChatContextInjectionPreview(estimate: estimate, segments: [])
      }
    )
    let budgetFixture = EditorAccessibilityFixture(budgetBar, width: 420, height: 60)
    defer { budgetFixture.tearDown() }

    try await budgetFixture.wait {
      budgetFixture.element(identifier: "ai-assistant-context-preview-trigger") != nil
    }
    XCTAssertNotNil(
      budgetFixture.element(identifier: "ai-assistant-context-budget-truncated-badge"))
  }

  private func makeSelectionEditPreview(
    kind: AIPublishingActionKind,
    response: String
  ) -> AIPublishingSelectionEditPreview {
    let draft = makeDraft()
    let body = draft.bodyMarkdown
    return AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: body,
      kind: kind,
      range: NSRange(location: 0, length: body.utf16.count),
      originalText: body,
      replacementText: response
    )
  }
}
