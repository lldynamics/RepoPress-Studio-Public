import PublishingAICore
import PublishingCoreSupport
import XCTest

@testable import PublishingWorkbenchCore

final class AIContextEnvelopeTests: XCTestCase {
  func testGeneralEnvelopeNeverIncludesImplicitArticleContext() {
    let reference = AIContextReference(
      kind: .specifiedArticle,
      resourceID: UUID().uuidString,
      displayName: "用户明确选择的文章",
      characterCount: 20
    )
    let envelope = AIContextEnvelope.general(
      explicitContextReferences: [reference],
      explicitContextPrompt: "<explicit_specified_article>用户明确选择的内容</explicit_specified_article>"
    )

    XCTAssertFalse(envelope.includesImplicitArticleContext)
    XCTAssertEqual(envelope.explicitContextReferences, [reference])
    XCTAssertEqual(envelope.transmissionSummary.items.count, 1)
  }

  func testGenericTransportMessagesContainOnlyGeneralAndExplicitContext() {
    let service = AIPublishingAssistantService()
    let request = AIChatRequest(
      messages: [
        AIPublishingChatMessage(role: .user, content: "如何学习 Swift？")
      ],
      context: .general(
        explicitContextPrompt: "<explicit_knowledge_entry>用户明确选择的资料</explicit_knowledge_entry>"
      )
    )

    let messages = service.chatMessages(for: request)
    let payload = messages.compactMap { message in
      if case .text(let text) = message.content { return text }
      return nil
    }.joined(separator: "\n")

    XCTAssertTrue(payload.contains("通用 AI 对话助手"))
    XCTAssertTrue(payload.contains("用户明确选择的资料"))
    XCTAssertFalse(payload.contains("当前 Mac 工作台上下文"))
    XCTAssertFalse(payload.contains("正文节选"))
  }
}

extension AIContextEnvelopeTests {
  func testActionRecipesCoverAllActions() {
    let selection: Set<AIPublishingActionKind> = [
      .sharpenOpeningSelection, .rewriteSelection, .polishSelection, .expandSelection,
      .continueAfterSelection, .condenseSelection, .removeRedundancySelection, .checklistSelection,
      .comparisonTableSelection, .explainSelection, .simplifySelection, .summarizeSelection,
      .translateSelectionToChinese, .translateSelectionToEnglish, .draftBilingualRewrite,
      .fixSelectionGrammar, .rewriteSelectionReaderFriendly, .rewriteSelectionFormal,
      .rewriteSelectionCasual, .rewriteSelectionTechnical,
    ]
    let publishingReview: Set<AIPublishingActionKind> = [
      .publishingReadiness, .privacyReview, .flagUnsupportedClaims, .auditLinkQuality,
      .auditImagePrivacy, .reviewSSGCompatibility, .reviewReaderClarity, .reviewTechnicalAccuracy,
      .pullRequestDescription,
    ]
    for kind in AIPublishingActionKind.allCases {
      let expected: AIPublishingActionContextRecipe =
        selection.contains(kind)
        ? .selection
        : publishingReview.contains(kind) ? .publishingReview : .articleBody
      XCTAssertEqual(kind.contextRecipe, expected, kind.rawValue)
      XCTAssertEqual(
        kind.contextRecipe.requiresPublishingArtifacts, publishingReview.contains(kind))
      XCTAssertEqual(kind.contextRecipe.sendsArticleBody, !selection.contains(kind))
      XCTAssertEqual(kind.contextRecipe.sendsKnowledgeContext, !selection.contains(kind))
      let expectedFocus: AIArticleBodyWindowFocus =
        [.continueArticle, .draftConclusion].contains(kind) ? .tail : .outline
      XCTAssertEqual(kind.bodyWindowFocus, expectedFocus, kind.rawValue)
    }
    XCTAssertLessThan(AIPublishingActionContextRecipe.selection, .articleBody)
    XCTAssertLessThan(AIPublishingActionContextRecipe.articleBody, .publishingReview)
  }

  func testModelTaskRecipesCoverAllTaskKinds() {
    for kind in AIModelTaskKind.allCases {
      let expected: AIPublishingActionContextRecipe
      switch kind {
      case .textEditing:
        expected = .selection
      case .prePublishReview:
        expected = .publishingReview
      case .chat, .articleContextChat, .metadataRepair, .titleRewrite, .articleStructure,
        .articleRelations, .imageAltCaption, .publishCopy, .batchMetadataRepair:
        expected = .articleBody
      }
      XCTAssertEqual(kind.actionContextRecipe, expected, kind.rawValue)
    }
  }

  func testSelectedVariantsAndConvergedActionsUseTheirActualRecipe() {
    for kind: AIPublishingActionKind in [.titleSummaryTags, .privacyReview] {
      XCTAssertEqual(makeAction(kind, selectedText: "Explicit selection").contextRecipe, .selection)
      XCTAssertEqual(makeAction(kind, selectedText: " \n ").contextRecipe, kind.contextRecipe)
    }

    var action = makeAction(.privacyReview, selectedText: "Explicit selection")
    action.convergence = .contentReview(AIPublishingReviewConfiguration())
    XCTAssertEqual(action.contextRecipe, .publishingReview)
    action.convergence = .rewriteSelection(AIPublishingRewriteConfiguration())
    XCTAssertEqual(action.contextRecipe, .selection)
    action.convergence = .publishAssetPack(AIPublishingAssetPackConfiguration())
    XCTAssertEqual(action.contextRecipe, .articleBody)
  }

  func testWholeBodyAndTinyLimitsRespectTheActualTokenizer() {
    let tokenizer = LocalBPETokenizer(model: "gpt-4o")
    let service = AIArticleBodyWindowService(tokenizer: tokenizer)
    let body = "## Current title\n\n" + String(repeating: "一个 🧑🏽‍💻 例子和 e\u{301} 的说明。\n", count: 300)
    let bodyTokens = tokenizer.tokenCount(body)
    for maximum in [-1, 0, 1, 8, 32, 100, bodyTokens, Int.max] {
      let window = service.window(for: body, focus: .outline, maximumTokens: maximum)
      XCTAssertLessThanOrEqual(tokenizer.tokenCount(window.text), max(0, maximum))
      XCTAssertEqual(window.isTruncated, maximum < bodyTokens)
      if maximum >= bodyTokens { XCTAssertEqual(window.text, body) }
      if maximum == 100 { XCTAssertTrue(window.text.contains("未全文发送")) }
    }
    XCTAssertEqual(
      service.window(for: "", focus: .tail, maximumTokens: Int.min),
      AIArticleBodyWindow(text: "", isTruncated: false)
    )
  }

  func testOutlineRetainsHeadingsAndSectionOpeningsWithoutUnsentParagraphs() {
    let tokenizer = LocalBPETokenizer(model: "private-small-model")
    let service = AIArticleBodyWindowService(tokenizer: tokenizer)
    let sections = (1...8).map { section in
      "## Section \(section)\n\n"
        + "Opening \(section) identifies the subject. Read the setup first.\n\n"
        + String(repeating: "An ordinary line adds supporting explanation. ", count: 60)
        + "\n\nHidden detail \(section) belongs to the discarded middle."
    }
    let window = service.window(
      for: sections.joined(separator: "\n\n"), focus: .outline, maximumTokens: 1_200)
    XCTAssertTrue(window.isTruncated)
    XCTAssertLessThanOrEqual(tokenizer.tokenCount(window.text), 1_200)
    XCTAssertTrue(window.text.contains("未全文发送"))
    XCTAssertTrue(window.text.contains("分段摘录"))
    for section in 1...8 {
      XCTAssertTrue(window.text.contains("## Section \(section)\n"))
      XCTAssertTrue(window.text.contains("Opening \(section) identifies the subject."))
    }
    XCTAssertFalse(window.text.contains("discarded middle"))
    XCTAssertTrue(window.text.contains(AIArticleBodyWindowService.omissionMarker))
  }

  func testTailRetainsTheOriginalEndingAndIgnoresHeadingsInLongerFences() {
    let tokenizer = LocalBPETokenizer(model: "private-small-model")
    let service = AIArticleBodyWindowService(tokenizer: tokenizer)
    let ending = "Ending is preserved with a 🧑🏽‍💻 and cafe\u{301}."
    let body = [
      "##\tActual opener",
      "Beginning to omit.",
      "````markdown",
      "```",
      "## False heading hidden inside the longer fence",
      "~~~~",
      String(repeating: "code payload inside fence ", count: 300),
      "````",
      "    ## Indented code is not a heading",
      "## Closing",
      ending,
    ].joined(separator: "\r\n")
    let window = service.window(for: body, focus: .tail, maximumTokens: 720)
    XCTAssertTrue(window.isTruncated)
    XCTAssertLessThanOrEqual(tokenizer.tokenCount(window.text), 720)
    XCTAssertTrue(window.text.contains("未全文发送"))
    XCTAssertTrue(window.text.contains("正文末尾"))
    XCTAssertTrue(window.text.contains("##\tActual opener"))
    XCTAssertFalse(window.text.contains("False heading"))
    XCTAssertFalse(window.text.contains("Beginning to omit."))
    XCTAssertTrue(window.text.hasSuffix(ending))
  }

  func testHeadingHeavyBodyStillLeavesSpaceForTheLastParagraph() {
    let tokenizer = LocalBPETokenizer(model: "private-small-model")
    let service = AIArticleBodyWindowService(tokenizer: tokenizer)
    let ending = "Last line survives."
    let body = (1...3_000).map { "## Heading \($0)" }.joined(separator: "\n") + "\n\n" + ending
    let window = service.window(for: body, focus: .tail, maximumTokens: 460)

    XCTAssertLessThanOrEqual(tokenizer.tokenCount(window.text), 460)
    XCTAssertTrue(window.isTruncated)
    XCTAssertTrue(window.text.contains("未全文发送"))
    XCTAssertTrue(window.text.hasSuffix(ending))
    XCTAssertFalse(window.text.contains("## Heading 1500"))
  }

  func testPromptBudgetIncludesInputCapOutputReserveAndAttachments() {
    let unlimitedInput = AIChatRequestTokenBudget(
      model: "private-small-model", contextWindow: 2_000)
    let limitedInput = AIChatRequestTokenBudget(
      model: "private-small-model",
      modelLimits: AIModelTokenLimits(
        contextWindow: 2_000, maxInputTokens: 550, maxOutputTokens: 400)
    )
    XCTAssertEqual(
      AIPublishingPromptBudget(budget: unlimitedInput, requestedOutputTokens: 500).promptTokenLimit,
      1_372
    )
    let withSystem = AIPublishingPromptBudget(
      budget: limitedInput,
      requestedOutputTokens: Int.max,
      appendedSystemPrompt: "system"
    )
    XCTAssertEqual(
      withSystem.promptTokenLimit, 550 - 6 - AIPublishingPromptBudget.messageOverheadTokens)
    let image = AIChatMessage(
      role: "user",
      content: .parts([.imageURL("https://example.test/photo.png")])
    )
    XCTAssertEqual(withSystem.remainingTokens(afterMessages: [image]), 0)
  }

  func testOnlyInteractivePromptsUseProviderAdvancedSettings() {
    let client = AIChatCompletionClient()
    let config = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "private-small-model",
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(
        systemPrompt: "system", maximumOutputTokens: 2_000)
    )
    let budget = client.requestTokenBudget(for: config)
    let interactive = AIPublishingPromptBudget(
      client: client, config: config, purpose: .interactiveChat)
    let utility = AIPublishingPromptBudget(client: client, config: config, purpose: .utilityTask)
    XCTAssertEqual(
      interactive.promptTokenLimit,
      AIPublishingPromptBudget(
        budget: budget, requestedOutputTokens: 2_000, appendedSystemPrompt: "system"
      ).promptTokenLimit
    )
    XCTAssertEqual(
      utility.promptTokenLimit, AIPublishingPromptBudget(budget: budget).promptTokenLimit)
  }

  func testAnthropicPromptsReserveTheNativeDefaultOutputLimit() {
    let client = AIChatCompletionClient()
    let config = AIProviderConfig(preset: .anthropic, model: "claude-sonnet-4")
    let budget = client.requestTokenBudget(for: config)
    let expected = AIPublishingPromptBudget(budget: budget, requestedOutputTokens: 4_096)
    for purpose: AIProviderRequestPurpose in [.utilityTask, .interactiveChat] {
      XCTAssertEqual(
        AIPublishingPromptBudget(client: client, config: config, purpose: purpose).promptTokenLimit,
        expected.promptTokenLimit
      )
    }
  }

  func testLanguageDetectionUsesProseOutsideFencesAndStripsRedactions() {
    let chinese = "这篇文章介绍出版流程中的预检与内容核对，并说明如何检查最终结果。"
    let english = "The article explains how to review changes before publishing the next revision."
    let englishCode = String(
      repeating: "const englishKeyword = arbitraryStringValue;\n", count: 500)
    let source =
      chinese + "\n\n~~~~python\n" + englishCode + "\n~~~\n" + englishCode
      + "\n~~~~\n\n" + chinese
    XCTAssertTrue(AIOutputLanguage.detect(source).languageCode?.hasPrefix("zh") == true)
    XCTAssertEqual(AIOutputLanguage.detect(english).languageCode, "en")
    XCTAssertNil(
      AIOutputLanguage.detect(
        """
        `arbitraryIdentifier`
        https://example.test/path-to-resource-with-english-words
        API_KEY=long_alphabetical_value
        [secret removed] [secret removed]
        """
      ).languageCode
    )
  }

  func testActionLanguageUsesOnlyAllowedSourcesAndHonorsExplicitLanguages() throws {
    let english = "The reader follows the project through a series of clearly explained changes."
    let selected = makeAction(.rewriteSelection, selectedText: "AI")
    let language = try XCTUnwrap(AIOutputLanguage.detect(for: selected))
    XCTAssertNil(language.languageCode)
    XCTAssertFalse(language.promptInstruction.contains("本机检测原文主要语言"))
    XCTAssertTrue(
      AIOutputLanguage.detect(for: makeAction(.draftOpening))?.languageCode?.hasPrefix("zh") == true
    )
    let englishSelection = makeAction(.rewriteSelection, selectedText: english)
    XCTAssertEqual(AIOutputLanguage.detect(for: englishSelection)?.languageCode, "en")
    for kind: AIPublishingActionKind in [
      .translateSelectionToChinese, .translateSelectionToEnglish, .draftBilingualRewrite,
      .draftBilingualMetadata,
    ] {
      XCTAssertNil(AIOutputLanguage.detect(for: makeAction(kind, selectedText: english)))
    }
  }

  private func makeAction(
    _ kind: AIPublishingActionKind,
    selectedText: String? = nil
  ) -> AIPublishingActionRequest {
    let profile = SiteProfile.defaultProfile
    return AIPublishingActionRequest(
      kind: kind,
      draft: ArticleDraft(
        siteProfileID: profile.id,
        title: "AI",
        slug: "ai",
        summary: "本文详细讨论文章发布的上下文和输出格式。",
        bodyMarkdown: "这篇长文说明如何发布文章，逐步讨论内容核查、格式与支持的输出选项。"
      ),
      profile: profile,
      selectedText: selectedText
    )
  }

  @MainActor
  func testChatContextBudgetInspectorDetectsBodyReferenceAndHistoryTruncation() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suiteName = "AIContextEnvelopeTests.\(UUID().uuidString)"
    let consentDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer {
      consentDefaults.removePersistentDomain(forName: suiteName)
      do { try FileManager.default.removeItem(at: directory) } catch {}
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: directory.appendingPathComponent("store.json")),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: consentDefaults)
    )
    var longDraft = try XCTUnwrap(store.drafts.first)
    longDraft.title = "超长架构指南"
    longDraft.bodyMarkdown = (1...80).map { index in
      "## 第 \(index) 节\n\n" + String(repeating: "这里是用于验证上下文窗口自动节选与透明预览的正文段落内容。", count: 16)
    }.joined(separator: "\n\n")
    store.updateDraft(longDraft)

    let historyTurns = (1...15).map { turnIndex in
      AIPublishingChatMessage(
        role: .user,
        content: "历史问题 \(turnIndex)" + String(repeating: "SYNTHETIC-HISTORY-", count: 30))
    }
    let conversation = AIConversation(
      scope: .draft(longDraft.id),
      messages: historyTurns
    )
    store.aiStore.aiConversations = [conversation]
    _ = store.ai.selectChatConversation(conversation.id)

    var smallModelConfig = store.ai.chatProviderConfig(for: longDraft)
    smallModelConfig.model = "qwen-8k-local"

    let oversizedKnowledgeRef = AIContextReference.knowledgeEntry(
      documentID: UUID(),
      title: "大型参考手册",
      characterCount: WorkbenchAIStore.explicitKnowledgeCap + 4_500
    )
    let parameters = AIChatContextInspectionParameters(
      mode: .site,
      draft: longDraft,
      conversationID: conversation.id,
      providerConfig: smallModelConfig,
      activeModel: "qwen-8k-local",
      selectedReferences: [oversizedKnowledgeRef],
      knowledgePolicy: .off,
      composerText: "请帮我总结第三节的改动重点"
    )

    let estimate = store.ai.estimateChatContextBudget(parameters)
    XCTAssertTrue(estimate.isTruncated)
    XCTAssertTrue(estimate.truncationBadges.contains("正文节选"))
    XCTAssertTrue(estimate.truncationBadges.contains("@资料截断"))
    XCTAssertTrue(estimate.truncationBadges.contains("历史滑窗"))

    let preview = await store.ai.previewChatInjectedContext(parameters)
    XCTAssertTrue(preview.estimate.isTruncated)
    let articleSegment = try XCTUnwrap(
      preview.segments.first { $0.kind == .implicitArticle }
    )
    XCTAssertTrue(articleSegment.isTruncated)
    XCTAssertLessThan(articleSegment.injectedCharacterCount, articleSegment.sourceCharacterCount)
    XCTAssertTrue(articleSegment.previewSnippet.contains("[…]"))

    let historySegment = try XCTUnwrap(
      preview.segments.first { $0.kind == .conversationHistory }
    )
    XCTAssertTrue(historySegment.isTruncated)
    XCTAssertNotNil(historySegment.truncationNote)
    // Budget preview summarizes history; it is not the approved outbound payload.
    XCTAssertLessThan(historySegment.previewSnippet.count, historySegment.injectedCharacterCount)
    XCTAssertEqual(
      store.aiStore.resolvedInspectionMessages(for: parameters).last?.content,
      historyTurns.last?.content)
  }

  @MainActor
  func testWindowScopedPreviewAndRequestAssemblyRejectOtherWindowSelection() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suiteName = "AIWindowIsolation.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: directory)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: directory.appendingPathComponent("store.json")),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    var draft = try XCTUnwrap(store.drafts.first)
    draft.bodyMarkdown =
      "SYNTHETIC selection\n\n## First\n\nFirst synthetic paragraph.\n\n## Second\n\nSecond synthetic paragraph."
    store.updateDraft(draft)
    let paragraphs = AIPublishingChatDraftParagraphParser.extract(from: draft.bodyMarkdown)
    let first = try XCTUnwrap(paragraphs.first)
    let last = try XCTUnwrap(paragraphs.last)
    let conversationA = AIConversation(
      scope: .draft(draft.id),
      messages: [AIPublishingChatMessage(role: .user, content: "SYNTHETIC A")],
      contextMode: .site, knowledgePolicy: .off, focusedParagraphID: first.id)
    let conversationB = AIConversation(
      scope: .draft(draft.id),
      messages: [AIPublishingChatMessage(role: .user, content: "SYNTHETIC B")],
      contextMode: .site, knowledgePolicy: .off, focusedParagraphID: last.id)
    store.aiStore.aiConversations = [conversationA, conversationB]
    _ = store.ai.selectChatConversation(conversationB.id)
    let windowA = UUID()
    let windowB = UUID()
    func select(in window: UUID) {
      store.updateActiveEditorSelection(
        draftID: draft.id, windowID: window, selectedRange: NSRange(location: 0, length: 9),
        selectedText: "SYNTHETIC", bodyUTF16Count: draft.bodyMarkdown.utf16.count)
    }
    select(in: windowB)
    let parameters = AIChatContextInspectionParameters(
      mode: .site, draft: draft, conversationID: conversationA.id,
      providerConfig: store.ai.chatProviderConfig(for: draft), selectedReferences: [],
      knowledgePolicy: .off, composerText: "Synthetic question", windowID: windowA)
    let preview = await store.ai.previewChatInjectedContext(parameters)
    XCTAssertFalse(preview.segments.contains { $0.kind == .editorSelection })
    XCTAssertEqual(
      store.aiStore.resolvedFocusedParagraph(for: draft, conversationID: conversationA.id)?.id,
      first.id)
    XCTAssertEqual(
      store.aiStore.resolvedInspectionMessages(for: parameters).map(\.content), ["SYNTHETIC A"])
    let identity = AIChatConversationIdentity(draftID: draft.id, conversationID: conversationA.id)
    let initial = await store.aiStore.assembledAIChatRequest(
      for: draft, conversationIdentity: identity, privacyService: AIOutboundPayloadPrivacyService(),
      knowledgeContextAssembly: .frozen(knowledgeContext: nil, explicitContextPrompt: nil),
      originatingWindowID: windowA)
    XCTAssertNil(initial.editorSelection)
    XCTAssertEqual(initial.focusedParagraph?.id, first.id)

    select(in: windowA)
    let matching = await store.aiStore.assembledAIChatRequest(
      for: draft, conversationIdentity: identity, privacyService: AIOutboundPayloadPrivacyService(),
      knowledgeContextAssembly: .frozen(knowledgeContext: nil, explicitContextPrompt: nil),
      originatingWindowID: windowA)
    XCTAssertEqual(matching.editorSelection?.selectedText, "SYNTHETIC")
    XCTAssertNil(store.aiStore.validatedEditorSelection(for: draft, windowID: nil))
    // The authorization refresh path uses this same frozenKnowledge assembly mode.
    select(in: windowB)
    let refreshed = await store.aiStore.assembledAIChatRequest(
      for: draft, conversationIdentity: identity, privacyService: AIOutboundPayloadPrivacyService(),
      knowledgeContextAssembly: .frozenKnowledge(nil), originatingWindowID: windowA)
    XCTAssertNil(refreshed.editorSelection)
    XCTAssertEqual(refreshed.focusedParagraph?.id, first.id)

    var stale = parameters
    stale.conversationID = UUID()
    XCTAssertTrue(store.aiStore.resolvedInspectionMessages(for: stale).isEmpty)
    XCTAssertNil(
      store.aiStore.resolvedFocusedParagraph(for: draft, conversationID: stale.conversationID))
  }
}
