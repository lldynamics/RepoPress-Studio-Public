import Foundation
import XCTest

@testable import PublishingWorkbenchCore

final class AIPublishingSelectionEditPreviewTests: XCTestCase {
  private let nonBodyActions: [(AIPublishingResultDestination, [AIPublishingActionKind])] = [
    (
      .articleInfo,
      [
        .suggestTitles, .suggestSlug, .suggestSummary, .suggestTags, .titleSummaryTags,
        .draftFrontMatterPack, .draftBilingualMetadata,
      ]
    ),
    (
      .report,
      [
        .publishingReadiness, .privacyReview, .flagUnsupportedClaims, .auditLinkQuality,
        .auditImagePrivacy, .reviewSSGCompatibility, .reviewReaderClarity,
        .reviewTechnicalAccuracy, .reviewContentGaps, .reviewSEOReadability,
        .draftSourceChecklist, .compareWritingAngles, .draftOpeningHooks, .reorganizeStructure,
        .suggestInternalLinks, .suggestSeriesPlan, .draftContentRefreshPlan,
      ]
    ),
    (
      .externalCopy,
      [
        .pullRequestDescription, .draftUpdateNote, .draftSocialShare, .draftPublishAssetPack,
        .draftPullQuotes, .draftPublishNote, .draftNewsletterSummary, .draftCoverImagePrompt,
        .draftCrossPlatformAnnouncement, .draftShortVideoScript, .draftCommentReply,
        .draftImageAltCaptions,
      ]
    ),
  ]

  func testEveryActionHasExpectedResultDestination() {
    for (destination, kinds) in nonBodyActions {
      for kind in kinds {
        XCTAssertEqual(kind.resultDestination, destination, kind.rawValue)
      }
    }
    let nonBodyKinds = Set(nonBodyActions.flatMap { $0.1 })
    for kind in AIPublishingActionKind.allCases where !nonBodyKinds.contains(kind) {
      XCTAssertEqual(kind.resultDestination, .bodyEdit, kind.rawValue)
    }
  }

  func testApplySelectionEditPreviewRejectsEveryNonBodyActionInAllModes() {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: "Selected"
    )
    let applications: [AIPublishingSelectionEditApplication] = [
      .replaceRange, .insertAfterRange, .insertAtRange,
    ]
    for (destination, kinds) in nonBodyActions {
      for kind in kinds {
        for application in applications {
          let preview = AIPublishingSelectionEditPreview(
            draftID: draft.id,
            sourceBodyMarkdown: draft.bodyMarkdown,
            kind: kind,
            range: NSRange(location: 0, length: 8),
            originalText: "Selected",
            replacementText: "Result",
            application: application
          )
          XCTAssertEqual(preview.destination, destination)
          XCTAssertFalse(preview.canApply, kind.rawValue)
          XCTAssertThrowsError(
            try AIPublishingSelectionEditPreviewService.apply(preview, to: draft), kind.rawValue
          ) {
            XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .notBodyEdit)
          }
        }
      }
    }
  }

  func testSelectionEditPreviewExposesModelSummary() {
    let draftID = UUID()
    let citation = KnowledgeCitation(
      id: "preview-citation",
      documentID: UUID(),
      chunkID: UUID(),
      title: "本地资料",
      excerpt: "引用片段"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draftID,
      sourceBodyMarkdown: "text",
      kind: .polishSelection,
      range: NSRange(location: 0, length: 4),
      originalText: "text",
      replacementText: "polished text",
      providerName: "DeepSeek",
      model: "deepseek-v4-pro",
      knowledgeCitations: [citation]
    )
    let legacyPreview = AIPublishingSelectionEditPreview(
      draftID: draftID,
      sourceBodyMarkdown: "text",
      kind: .polishSelection,
      range: NSRange(location: 0, length: 4),
      originalText: "text",
      replacementText: "polished text"
    )

    XCTAssertEqual(preview.modelSummary, "DeepSeek · deepseek-v4-pro")
    XCTAssertEqual(preview.knowledgeCitations, [citation])
    XCTAssertNil(legacyPreview.modelSummary)
    XCTAssertTrue(legacyPreview.knowledgeCitations.isEmpty)
  }

  func testApplySelectionEditPreviewReplacesOriginalRange() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "Before selected text after"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .polishSelection,
      range: NSRange(location: 7, length: 13),
      originalText: "selected text",
      replacementText: "polished text"
    )

    let updated = try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)

    XCTAssertEqual(preview.destination, .bodyEdit)
    XCTAssertTrue(preview.canApply)
    XCTAssertEqual(updated.bodyMarkdown, "Before polished text after")
  }

  func testApplySelectionEditPreviewRejectsUnchangedReplacement() {
    let examples: [(original: String, replacement: String)] = [
      ("selected text", " \nselected text  \n"),
      ("e\u{0301}", "\u{00E9}"),
    ]
    for (original, replacement) in examples {
      let draft = ArticleDraft(
        siteProfileID: SiteProfile.defaultProfile.id,
        title: "Preview",
        bodyMarkdown: original
      )
      let preview = AIPublishingSelectionEditPreview(
        draftID: draft.id,
        sourceBodyMarkdown: original,
        kind: .polishSelection,
        range: NSRange(location: 0, length: original.utf16.count),
        originalText: original,
        replacementText: replacement
      )

      XCTAssertTrue(preview.isUnchangedReplacement)
      XCTAssertFalse(preview.canApply)
      XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)) {
        XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .unchangedReplacement)
      }
    }
  }

  func testApplySelectionEditPreviewPreservesRealWhitespaceChange() throws {
    let original = "selected text\u{00A0}"
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: original
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: original,
      kind: .polishSelection,
      range: NSRange(location: 0, length: original.utf16.count),
      originalText: original,
      replacementText: "selected text"
    )

    XCTAssertFalse(preview.isUnchangedReplacement)
    XCTAssertTrue(preview.canApply)
    let updated = try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)
    XCTAssertEqual(updated.bodyMarkdown, "selected text")
  }

  func testApplySelectionEditPreviewRejectsTruncationInAllModes() {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: "Before selected text after")
    let applications: [AIPublishingSelectionEditApplication] = [
      .replaceRange, .insertAfterRange, .insertAtRange,
    ]
    for application in applications {
      let preview = AIPublishingSelectionEditPreview(
        draftID: draft.id, sourceBodyMarkdown: draft.bodyMarkdown, kind: .polishSelection,
        range: NSRange(location: 7, length: 13), originalText: "selected text",
        replacementText: "partial text", application: application, isTruncated: true)
      XCTAssertEqual(preview.trimmedReplacementText, "partial text")
      XCTAssertFalse(preview.canApply)
      XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)) {
        XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .truncatedResult)
      }
    }
  }

  func testApplySelectionEditPreviewInsertsAfterOriginalRange() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "Before selected text\nAfter"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .continueAfterSelection,
      range: NSRange(location: 7, length: 13),
      originalText: "selected text",
      replacementText: "continued paragraph",
      application: .insertAfterRange
    )

    let updated = try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)

    XCTAssertEqual(updated.bodyMarkdown, "Before selected text\n\ncontinued paragraph\nAfter")
  }

  func testApplySelectionEditPreviewInsertsAtCollapsedRange() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "After"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .continueAfterSelection,
      range: NSRange(location: 0, length: 0),
      originalText: "",
      replacementText: "Intro",
      application: .insertAtRange
    )

    let updated = try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)

    XCTAssertEqual(updated.bodyMarkdown, "Intro\nAfter")
  }

  func testApplySelectionEditPreviewInsertsTextEqualToOriginalSelection() throws {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: "Selected"
    )
    let examples: [(AIPublishingSelectionEditApplication, String)] = [
      (.insertAfterRange, "Selected\n\nSelected"),
      (.insertAtRange, "Selected\nSelected"),
    ]
    for (application, result) in examples {
      let preview = AIPublishingSelectionEditPreview(
        draftID: draft.id,
        sourceBodyMarkdown: draft.bodyMarkdown,
        kind: .continueAfterSelection,
        range: NSRange(location: 0, length: 8),
        originalText: "Selected",
        replacementText: "Selected",
        application: application
      )

      XCTAssertFalse(preview.isUnchangedReplacement)
      XCTAssertTrue(preview.canApply)
      let updated = try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)
      XCTAssertEqual(updated.bodyMarkdown, result)
    }
  }

  func testApplySelectionEditPreviewRejectsChangedOriginalText() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "Before changed text after"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .polishSelection,
      range: NSRange(location: 7, length: 13),
      originalText: "selected text",
      replacementText: "polished text"
    )

    XCTAssertThrowsError(
      try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)
    ) { error in
      XCTAssertEqual(error as? AIPublishingSelectionEditPreviewApplyError, .originalTextChanged)
    }
  }

  func testApplySelectionEditPreviewRejectsEmptyReplacement() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "Before selected text after"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .polishSelection,
      range: NSRange(location: 7, length: 13),
      originalText: "selected text",
      replacementText: " \n "
    )

    XCTAssertFalse(preview.canApply)
    XCTAssertThrowsError(
      try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)
    ) { error in
      XCTAssertEqual(error as? AIPublishingSelectionEditPreviewApplyError, .emptyReplacement)
    }
  }

  func testApplySelectionEditPreviewRejectsAnotherDraft() {
    let profile = SiteProfile.defaultProfile
    let sourceDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Source",
      slug: "source",
      bodyMarkdown: "Original"
    )
    let currentDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Current",
      slug: "current",
      bodyMarkdown: "Original"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: sourceDraft.id,
      sourceBodyMarkdown: sourceDraft.bodyMarkdown,
      kind: .continueArticle,
      range: NSRange(location: 8, length: 0),
      originalText: "",
      replacementText: "More",
      application: .insertAtRange
    )

    XCTAssertThrowsError(
      try AIPublishingSelectionEditPreviewService.apply(preview, to: currentDraft)
    ) { error in
      XCTAssertEqual(error as? AIPublishingSelectionEditPreviewApplyError, .draftChanged)
    }
  }

  func testApplySelectionEditPreviewRejectsChangedBodyAtCollapsedRange() {
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Preview",
      slug: "preview",
      bodyMarkdown: "Original"
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .continueArticle,
      range: NSRange(location: 8, length: 0),
      originalText: "",
      replacementText: "More",
      application: .insertAtRange
    )
    draft.bodyMarkdown = "Changed body"

    XCTAssertThrowsError(
      try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)
    ) { error in
      XCTAssertEqual(error as? AIPublishingSelectionEditPreviewApplyError, .sourceBodyChanged)
    }
  }

  func testApplySelectionEditPreviewRejectsCanonicallyEquivalentSourceAndSelectionChanges() {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: "e\u{0301}"
    )
    var preview = AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: "\u{00E9}",
      kind: .polishSelection,
      range: NSRange(location: 0, length: 2),
      originalText: "\u{00E9}",
      replacementText: "Updated"
    )

    XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)) {
      XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .sourceBodyChanged)
    }
    preview.sourceBodyMarkdown = draft.bodyMarkdown
    XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)) {
      XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .originalTextChanged)
    }
  }

  func testApplySelectionEditPreviewRejectsInvalidOrSplitScalarRanges() {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Preview",
      bodyMarkdown: "🙂text"
    )
    let ranges = [
      NSRange(location: NSNotFound, length: 1),
      NSRange(location: 2, length: Int.max),
      NSRange(location: 0, length: 1),
      NSRange(location: 1, length: 0),
    ]
    for range in ranges {
      let preview = AIPublishingSelectionEditPreview(
        draftID: draft.id,
        sourceBodyMarkdown: draft.bodyMarkdown,
        kind: .polishSelection,
        range: range,
        originalText: "",
        replacementText: "Updated"
      )

      XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: draft)) {
        XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .invalidRange)
      }
    }
  }
}

final class AIChatSelectionPreviewTests: XCTestCase {
  private func draft(_ body: String = "🙂Selected") -> ArticleDraft {
    ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id, title: "Synthetic", bodyMarkdown: body)
  }

  func testReplyRequiresConfirmationAndKeepsCurrentApplyGuards() throws {
    let original = draft()
    let message = AIPublishingChatMessage(role: .assistant, content: "Updated", model: "synthetic")
    let preview = try XCTUnwrap(
      AIPublishingSelectionEditPreviewService.chatReplyPreview(
        for: message, renderedContent: message.content, draft: original,
        range: NSRange(location: 2, length: 8)))
    XCTAssertEqual(original.bodyMarkdown, "🙂Selected")
    XCTAssertEqual(preview.originalText, "Selected")
    XCTAssertEqual(preview.model, "synthetic")
    XCTAssertTrue(preview.canApply)
    XCTAssertEqual(
      try AIPublishingSelectionEditPreviewService.apply(preview, to: original)
        .bodyMarkdown, "🙂Updated")
    var changed = original
    changed.bodyMarkdown += "!"
    XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: changed)) {
      XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .sourceBodyChanged)
    }
  }

  func testRejectedRepliesAndMalformedUTF16Ranges() {
    let original = draft()
    let valid = AIPublishingChatMessage(role: .assistant, content: "Updated")
    let rejected = [
      AIPublishingChatMessage(role: .user, content: "Updated"),
      AIPublishingChatMessage(role: .assistant, content: "Updated", allowsDraftAppend: false),
      AIPublishingChatMessage(role: .assistant, content: "Updated", isTruncated: true),
      AIPublishingChatMessage(role: .assistant, content: "  "),
    ]
    for message in rejected {
      XCTAssertNil(
        AIPublishingSelectionEditPreviewService.chatReplyPreview(
          for: message, renderedContent: "Updated", draft: original,
          range: NSRange(location: 2, length: 8)))
    }
    for range in [
      NSRange(location: NSNotFound, length: 1),
      NSRange(location: 2, length: Int.max), NSRange(location: 0, length: 1),
      NSRange(location: 1, length: 1), NSRange(location: 2, length: 0),
    ] {
      XCTAssertNil(
        AIPublishingSelectionEditPreviewService.chatReplyPreview(
          for: valid, renderedContent: valid.content, draft: original, range: range))
    }
  }

  func testNoOpCannotApplyAndEmptyRenderingCannotPreview() throws {
    let original = draft()
    let message = AIPublishingChatMessage(role: .assistant, content: "Selected")
    let range = NSRange(location: 2, length: 8)
    let preview = try XCTUnwrap(
      AIPublishingSelectionEditPreviewService.chatReplyPreview(
        for: message, renderedContent: message.content, draft: original, range: range))
    XCTAssertFalse(preview.canApply)
    XCTAssertThrowsError(try AIPublishingSelectionEditPreviewService.apply(preview, to: original)) {
      XCTAssertEqual($0 as? AIPublishingSelectionEditPreviewApplyError, .unchangedReplacement)
    }
    XCTAssertNil(
      AIPublishingSelectionEditPreviewService.chatReplyPreview(
        for: message, renderedContent: "  ", draft: original, range: range))
  }

  func testQuickRefinementsPreserveStyleAndCandidateContextInPrompt() throws {
    let sourceDraft = draft()
    let initialConvergence = AIPublishingActionConvergence.rewriteSelection(
      AIPublishingRewriteConfiguration(operation: .polish, style: .technical)
    )
    let preview = AIPublishingSelectionEditPreview(
      draftID: sourceDraft.id,
      sourceBodyMarkdown: sourceDraft.bodyMarkdown,
      kind: .rewriteSelection,
      convergence: initialConvergence,
      range: NSRange(location: 2, length: 8),
      originalText: "Selected",
      replacementText: "Refined technical candidate sentence for engineering readers."
    )

    XCTAssertTrue(preview.canRefineSelection)
    XCTAssertEqual(preview.refinementConvergence(for: .regenerate), initialConvergence)

    let shorter = try XCTUnwrap(preview.refinementConvergence(for: .shorter))
    if case .rewriteSelection(let config) = shorter {
      XCTAssertEqual(config.operation, .condense)
      XCTAssertEqual(config.style, .technical)
      XCTAssertEqual(
        config.previousCandidate,
        "Refined technical candidate sentence for engineering readers."
      )
      XCTAssertNotNil(config.customInstruction)
    } else {
      XCTFail("Expected rewriteSelection convergence")
    }

    let conversational = try XCTUnwrap(preview.refinementConvergence(for: .moreConversational))
    if case .rewriteSelection(let config) = conversational {
      XCTAssertEqual(config.operation, .polish)
      XCTAssertEqual(config.style, .casual)
      XCTAssertNotNil(config.previousCandidate)
    } else {
      XCTFail("Expected rewriteSelection convergence")
    }

    XCTAssertNil(preview.refinementConvergence(for: .custom("   ")))
    let custom = try XCTUnwrap(preview.refinementConvergence(for: .custom("保留术语并缩短一半")))
    let request = AIPublishingActionRequest(
      kind: .rewriteSelection,
      draft: sourceDraft,
      profile: .defaultProfile,
      convergence: custom,
      selectedText: "原始中文选区内容"
    )
    let prompt = AIPublishingAssistantService().prompt(for: request)
    XCTAssertTrue(prompt.contains("保留术语并缩短一半"))
    XCTAssertTrue(prompt.contains("当前 AI 候选稿"))
    XCTAssertEqual(AIOutputLanguage.detect(for: request)?.languageCode, "en")
  }
}
