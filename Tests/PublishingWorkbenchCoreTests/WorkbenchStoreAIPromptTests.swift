import Combine
import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchStoreAIPromptTests: XCTestCase {
  func testAIEntryOpensInspectorAssistantBesideWritingWorkspace() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    XCTAssertFalse(store.isAIPublishingAssistantPresented)
    store.setInspectorPresented(false)

    _ = store.openAIChatWorkspace(for: draft.id)

    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertTrue(store.isInspectorPresented)
    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertEqual(store.selectedDraftID, draft.id)
    XCTAssertEqual(store.aiChatDraftID, draft.id)
    XCTAssertEqual(store.aiChatContextMode, .site)

    store.selectSection(.contentHealth)

    XCTAssertFalse(store.isAIPublishingAssistantPresented)

    XCTAssertTrue(store.openAIChatWorkspace(for: draft.id))
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertEqual(store.selectedSection, .writing)

    store.selectDraft(nil)

    XCTAssertFalse(store.isAIPublishingAssistantPresented)
  }

  func testAIEntryWithoutSelectedDraftSelectsEditableDraftAndOpensInspector() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let expectedDraftID = try XCTUnwrap(store.drafts.first?.id)
    store.selectDraft(nil)

    XCTAssertNil(store.selectedDraftID)

    XCTAssertTrue(store.openAIChatWorkspace(for: nil))
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertTrue(store.isInspectorPresented)
    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertEqual(store.selectedDraftID, expectedDraftID)
    XCTAssertEqual(store.aiChatDraftID, expectedDraftID)
  }

  func testAIEntryCanCarryQuickPromptIntoInspectorAssistant() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    _ = store.openAIChatWorkspace(for: draft.id, quickPrompt: .frontMatterPack)

    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertEqual(store.selectedDraftID, draft.id)
    XCTAssertEqual(store.aiChatDraftID, draft.id)
    XCTAssertEqual(store.pendingAIQuickPrompt, .frontMatterPack)
    XCTAssertEqual(store.consumePendingAIQuickPrompt(), .frontMatterPack)
    XCTAssertNil(store.pendingAIQuickPrompt)
    XCTAssertNil(store.consumePendingAIQuickPrompt())
  }

  func testAIChatCustomPromptsPersistAndCanBeDeleted() async throws {
    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    let saved = try XCTUnwrap(
      store.saveAIChatCustomPrompt(
        title: "发布前检查",
        prompt: "帮我按发布前清单检查当前文章。"
      )
    )

    XCTAssertEqual(store.aiChatCustomPrompts.map(\.id), [saved.id])
    XCTAssertEqual(store.aiChatCustomPrompts.first?.title, "发布前检查")
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    XCTAssertEqual(reloaded.aiChatCustomPrompts.map(\.id), [saved.id])

    reloaded.deleteAIChatCustomPrompt(saved.id)

    XCTAssertTrue(reloaded.aiChatCustomPrompts.isEmpty)
    XCTAssertEqual(reloaded.aiChatMessage, "已删除自定义提示。")
  }

  func testAIChatBranchCreatesNewConversationAndPreservesOriginal() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    let first = AIPublishingChatMessage(role: .user, content: "第一问")
    let second = AIPublishingChatMessage(role: .assistant, content: "第一答")
    let third = AIPublishingChatMessage(role: .user, content: "第二问")
    let fourth = AIPublishingChatMessage(role: .assistant, content: "第二答")
    store.setAIChatMessages([first, second, third, fourth])

    let branch = try XCTUnwrap(
      store.branchAIChatConversation(after: second.id, draft: draft)
    )
    let conversations = store.aiStore.aiChatConversations(for: draft.id)
    let original = try XCTUnwrap(
      conversations.first { $0.id != branch.id }
    )

    XCTAssertEqual(conversations.count, 2)
    XCTAssertEqual(original.messages.map(\.id), [first.id, second.id, third.id, fourth.id])
    XCTAssertEqual(branch.messages.map(\.id), [first.id, second.id])
    XCTAssertEqual(store.aiStore.activeAIChatConversationID(for: draft.id), branch.id)
    XCTAssertEqual(store.aiChatMessages.map(\.id), [first.id, second.id])
    XCTAssertEqual(store.aiChatMessage, "已从所选消息创建分支。")
  }

  func testAIChatConversationManagementSelectsRenamesArchivesAndDeletes() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let firstMessage = AIPublishingChatMessage(role: .user, content: "第一条对话")

    store.prepareAIChat(for: draft)
    store.setAIChatMessages([firstMessage])
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    XCTAssertTrue(
      store.aiStore.renameAIChatConversation(
        try XCTUnwrap(store.aiStore.activeAIChatConversationID(for: draft.id)),
        title: "第一条"
      )
    )
    let firstConversationID = try XCTUnwrap(
      store.aiStore.activeAIChatConversationID(for: draft.id)
    )
    let secondConversation = try XCTUnwrap(
      store.startNewAIChatConversation(draft: draft)
    )

    XCTAssertTrue(
      store.renameAIChatConversation(secondConversation.id, title: "第二条")
    )
    XCTAssertTrue(store.selectAIChatConversation(firstConversationID))
    XCTAssertEqual(store.aiChatMessages.map(\.id), [firstMessage.id])

    XCTAssertTrue(store.archiveAIChatConversation(firstConversationID))
    XCTAssertEqual(
      store.aiStore.activeAIChatConversationID(for: draft.id),
      secondConversation.id
    )
    XCTAssertEqual(store.aiChatConversationTitle, "第二条")
    XCTAssertEqual(store.aiStore.aiChatConversations(for: draft.id).count, 1)
    XCTAssertEqual(
      store.aiStore.aiChatConversations(for: draft.id, includingArchived: true).count,
      2
    )

    XCTAssertTrue(store.restoreAIChatConversation(firstConversationID))
    XCTAssertEqual(
      store.aiStore.activeAIChatConversationID(for: draft.id),
      firstConversationID
    )
    XCTAssertEqual(store.aiChatConversationTitle, "第一条")
    XCTAssertEqual(store.aiStore.aiChatConversations(for: draft.id).count, 2)

    XCTAssertTrue(store.archiveAIChatConversation(firstConversationID))
    XCTAssertTrue(store.deleteAIChatConversation(firstConversationID))
    XCTAssertEqual(
      store.aiStore.aiChatConversations(for: draft.id, includingArchived: true).map(\.id),
      [secondConversation.id]
    )
  }

  func testAIChatContextModePersistsWithActiveConversation() async throws {
    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    store.prepareAIChat(for: draft)
    store.setAIChatContextMode(.general)
    XCTAssertEqual(store.aiStore.aiChatConversations(for: draft.id).count, 1)
    XCTAssertTrue(store.flushPendingChanges())

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let conversation = try XCTUnwrap(
      reloaded.aiStore.aiChatConversations(for: draft.id).first
    )

    XCTAssertEqual(conversation.contextMode, .general)
    reloaded.prepareAIChat(for: draft)
    XCTAssertEqual(reloaded.aiChatContextMode, .general)
  }

  func testSelectingChatDraftPreparesItsActiveConversationBeforeChangingConfiguration() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraft = ArticleDraft(
      siteProfileID: firstDraft.siteProfileID,
      title: "第二篇文章",
      slug: "second-ai-conversation",
      bodyMarkdown: "第二篇文章正文"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)
    store.prepareAIChat(for: firstDraft)
    store.setAIChatCustomModel("first-model")

    store.ai.selectChatDraft(secondDraft.id)
    store.setAIChatCustomModel("second-model")

    XCTAssertEqual(store.selectedDraftID, secondDraft.id)
    XCTAssertEqual(store.aiChatDraftID, secondDraft.id)
    XCTAssertEqual(
      store.aiStore.aiChatConversations(for: firstDraft.id).first?.selectedModel,
      "first-model"
    )
    XCTAssertEqual(
      store.aiStore.aiChatConversations(for: secondDraft.id).first?.selectedModel,
      "second-model"
    )
  }

  func testAIChatModelSelectionUsesMobileModelCandidatesAndDefaultReset() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    _ = store.openAIChatWorkspace(for: draft.id)
    store.setAIChatModelGrade(.highQuality)
    store.setAIChatReasoningLevel(.quick)

    XCTAssertEqual(store.aiChatModelGrade, .highQuality)
    XCTAssertEqual(store.aiChatSelectedModel, "")
    XCTAssertEqual(store.aiChatReasoningLevel, .quick)

    store.setAIChatCustomModel("custom-chat-model")

    XCTAssertEqual(store.aiChatModelGrade, .custom)
    XCTAssertEqual(store.aiChatSelectedModel, "custom-chat-model")

    store.resetAIChatModelToProfileDefault()

    XCTAssertEqual(store.aiChatModelGrade, .standard)
    XCTAssertEqual(store.aiChatSelectedModel, "")
  }

  func testCopiedPublishingPromptIncludesSameMacWorkflowContextAsAIActions() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    let prompt = store.publishingAIPrompt(for: draft)

    XCTAssertTrue(prompt.contains("发布准备建议"))
    XCTAssertTrue(prompt.contains("Mac 发布上下文："))
    XCTAssertTrue(prompt.contains("本地 diff："))
    XCTAssertTrue(prompt.contains("本地预览："))
    XCTAssertTrue(prompt.contains("图片检查："))
    XCTAssertTrue(prompt.contains("PR/MR 描述草稿"))
  }

  func testBackgroundPublishingPromptMatchesMacWorkflowContext() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.bodyMarkdown = "这篇文章的正文用于验证后台发布提示保留文章内容。"
    store.updateDraft(draft)

    let prompt = await store.publishingAIPromptInBackground(for: draft)

    XCTAssertTrue(prompt.contains("发布准备建议"))
    XCTAssertTrue(prompt.contains("Mac 发布上下文："))
    XCTAssertTrue(prompt.contains("本地 diff："))
    XCTAssertTrue(prompt.contains("图片检查："))
    XCTAssertTrue(prompt.contains("正文"))
    XCTAssertTrue(prompt.contains(draft.bodyMarkdown))
  }

  func testCopiedPublishingPromptIncludesRemoteSamePathRisk() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var profile = store.activeProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"
    store.updateActiveProfile(profile)

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "AI Remote Risk",
      slug: "ai-remote-risk",
      draft: false,
      bodyMarkdown:
        "This body is intentionally long enough so the AI prompt test focuses on remote same-path publishing risk."
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.setRepositoryReport(
      RepositoryScanReport(
        rootPath: rootURL.path,
        detectedKind: profile.siteKind,
        expectedKind: profile.siteKind,
        hasGitDirectory: true,
        contentRootExists: true,
        assetRootExists: true,
        markdownFileCount: 0,
        imageFileCount: 0,
        changedFiles: [],
        remoteChangedFiles: [
          RepositoryChangedFile(
            status: "M", path: "content/posts/ai-remote-risk.md", kind: .modified)
        ],
        preflightIssues: []
      ))

    let prompt = store.publishingAIPrompt(for: draft)

    XCTAssertTrue(prompt.contains("远端同路径变更"))
    XCTAssertTrue(prompt.contains("content/posts/ai-remote-risk.md"))
  }

  func testQuickPromptLibraryCoversMobilePublishingCapabilityGroups() {
    let sections = AIPublishingQuickPrompt.capabilitySections
    let sectionGroups = Set(sections.map(\.group))
    let sectionPrompts = Set(sections.flatMap(\.prompts))

    XCTAssertGreaterThanOrEqual(AIPublishingQuickPrompt.allCases.count, 45)
    XCTAssertEqual(sectionGroups, Set(AIPublishingQuickPromptGroup.allCases))
    XCTAssertEqual(sectionPrompts, Set(AIPublishingQuickPrompt.allCases))
    XCTAssertTrue(AIPublishingQuickPrompt.allCases.contains(.slugIdeas))
    XCTAssertTrue(AIPublishingQuickPrompt.allCases.contains(.tagIdeas))
    XCTAssertTrue(AIPublishingQuickPrompt.allCases.contains(.publishNote))
    XCTAssertTrue(AIPublishingQuickPrompt.allCases.contains(.crossPlatformAnnouncement))
    XCTAssertTrue(AIPublishingQuickPrompt.allCases.contains(.shortVideoScript))
    XCTAssertTrue(sections.allSatisfy { !$0.prompts.isEmpty })
    XCTAssertEqual(
      Set(AIPublishingQuickPrompt.featuredCapabilitySections.flatMap(\.prompts)),
      Set(AIPublishingQuickPrompt.primaryPrompts)
    )
    XCTAssertEqual(AIPublishingQuickPrompt.inspectorPrompts, AIPublishingQuickPrompt.primaryPrompts)
  }

  func testWritingDashboardPromptsMirrorMobileAIEntryActions() {
    XCTAssertEqual(
      AIPublishingQuickPrompt.writingDashboardPrompts,
      [
        .continueWriting,
        .tone,
        .translateChinese,
        .translateEnglish,
        .frontMatterPack,
        .publishReview,
        .sourceChecklist,
      ]
    )
  }

  func testDefaultAICapabilitiesStayLimitedToEightStableChoices() {
    XCTAssertEqual(
      AIPublishingDefaultCapability.allCases,
      [
        .continueWriting,
        .rewrite,
        .condense,
        .translate,
        .generateMetadata,
        .publishingCheck,
        .citeKnowledge,
        .askAnything,
      ]
    )
    XCTAssertEqual(
      AIPublishingDefaultCapability.defaultActionKinds,
      [
        .continueArticle,
        .rewriteSelection,
        .condenseSelection,
        .translateSelectionToChinese,
        .translateSelectionToEnglish,
        .draftFrontMatterPack,
        .publishingReadiness,
        .draftReferencesSection,
      ]
    )
    XCTAssertFalse(AIPublishingQuickPrompt.morePrompts.contains(.continueWriting))
    XCTAssertTrue(AIPublishingQuickPrompt.morePrompts.contains(.outline))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.pullRequestDescription))
  }

  func testQuickPromptsPreservePublishingSafetyBoundaries() {
    XCTAssertTrue(AIPublishingQuickPrompt.internalLinks.prompt.contains("不要编造不存在的真实路径"))
    XCTAssertTrue(AIPublishingQuickPrompt.factBoundary.prompt.contains("不要联网核验"))
    XCTAssertTrue(AIPublishingQuickPrompt.sourceChecklist.prompt.contains("不要编造真实链接"))
    XCTAssertTrue(AIPublishingQuickPrompt.imagePrivacy.prompt.contains("不要假装看到了图片内容"))
    XCTAssertTrue(AIPublishingQuickPrompt.slugIdeas.prompt.contains("kebab-case"))
    XCTAssertTrue(AIPublishingQuickPrompt.tagIdeas.prompt.contains("3 到 8"))
    XCTAssertTrue(AIPublishingQuickPrompt.publishNote.prompt.contains("commit message"))
    XCTAssertTrue(AIPublishingQuickPrompt.crossPlatformAnnouncement.prompt.contains("RSS 摘要"))
    XCTAssertTrue(AIPublishingQuickPrompt.shortVideoScript.prompt.contains("15 秒"))
    XCTAssertTrue(AIPublishingQuickPrompt.ssgChecklist.prompt.contains("Hexo"))
    XCTAssertTrue(AIPublishingQuickPrompt.ssgChecklist.prompt.contains("Hugo"))
    XCTAssertTrue(AIPublishingQuickPrompt.ssgChecklist.prompt.contains("Zola"))
    XCTAssertTrue(AIPublishingQuickPrompt.ssgChecklist.prompt.contains("Astro"))
    XCTAssertTrue(AIPublishingQuickPrompt.ssgChecklist.prompt.contains("Jekyll"))
  }

  func testChatQuickActionsUsePredictableOutputContracts() {
    XCTAssertEqual(
      AIPublishingChatQuickAction.allCases.map(\.displayName),
      ["润色建议", "标签建议", "生成摘要", "校对文章", "英文摘要"]
    )
    XCTAssertEqual(
      Set(AIPublishingChatQuickAction.allCases.map(\.systemImage)).count,
      AIPublishingChatQuickAction.allCases.count
    )

    XCTAssertTrue(AIPublishingChatQuickAction.polishSuggestions.prompt.contains("不要重写整篇文章"))
    XCTAssertTrue(AIPublishingChatQuickAction.tagSuggestions.prompt.contains("只返回一行逗号分隔的标签"))
    XCTAssertTrue(AIPublishingChatQuickAction.summary.prompt.contains("只返回摘要正文"))
    XCTAssertTrue(AIPublishingChatQuickAction.summary.prompt.contains("当前内容不足，无法生成有效摘要"))
    XCTAssertTrue(AIPublishingChatQuickAction.proofread.prompt.contains("只列出明确发现的问题"))
    XCTAssertTrue(AIPublishingChatQuickAction.englishSummary.prompt.contains("不要翻译整篇正文"))

    let combinedPrompts = AIPublishingChatQuickAction.allCases.map(\.prompt).joined(separator: "\n")
    XCTAssertFalse(combinedPrompts.contains("吸睛"))
    XCTAssertFalse(combinedPrompts.contains("高光段落"))
  }

  func testPromptLibraryExposesMobileInspiredEditorActionsAcrossGroups() {
    XCTAssertGreaterThanOrEqual(AIPublishingActionKind.promptLibraryActions.count, 40)
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftFullArticle))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftOpening))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.sharpenOpeningSelection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.expandOutlineToDraft))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftReaderQuestions))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftTransitionSection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftExampleSection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftTutorialVersion))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftChecklistSection))
    XCTAssertTrue(
      AIPublishingActionKind.promptLibraryActions.contains(.draftTroubleshootingSection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftCodeExample))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftGlossary))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftReferencesSection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftInterviewQA))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.reorganizeStructure))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftCounterpointSection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftCaseStudySection))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftBilingualRewrite))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.suggestTitles))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.suggestSlug))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.suggestSummary))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.suggestTags))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftFrontMatterPack))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftBilingualMetadata))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftSourceChecklist))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.flagUnsupportedClaims))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.auditLinkQuality))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.auditImagePrivacy))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.reviewSSGCompatibility))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.reviewReaderClarity))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.reviewTechnicalAccuracy))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftImageAltCaptions))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftContentRefreshPlan))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftNewsletterSummary))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftPublishNote))
    XCTAssertTrue(
      AIPublishingActionKind.promptLibraryActions.contains(.draftCrossPlatformAnnouncement))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftShortVideoScript))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftUpdateNote))
    XCTAssertTrue(AIPublishingActionKind.promptLibraryActions.contains(.draftCommentReply))

    let groups = Set(AIPublishingActionKind.promptLibraryActions.map(\.promptLibraryGroup))

    XCTAssertEqual(groups, Set(AIPublishingQuickPromptGroup.allCases))

    let distributionSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .distribution,
      searchText: "素材"
    )
    XCTAssertTrue(
      visiblePromptLibraryActions(distributionSnapshot).contains(.draftPublishAssetPack)
    )

    let writingSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .writing,
      searchText: "故障排查"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(writingSnapshot),
      [.draftTroubleshootingSection]
    )

    let glossarySnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .writing,
      searchText: "术语表"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(glossarySnapshot),
      [.draftGlossary]
    )

    let structureSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .writing,
      searchText: "结构重排"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(structureSnapshot),
      [.reorganizeStructure]
    )

    let bilingualRewriteSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .editing,
      searchText: "中英文两个版本"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(bilingualRewriteSnapshot),
      [.draftBilingualRewrite]
    )

    let maintenanceSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .maintenance,
      searchText: "旧文"
    )
    XCTAssertTrue(
      visiblePromptLibraryActions(maintenanceSnapshot).contains(.draftContentRefreshPlan)
    )

    let publishingSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .publishing,
      searchText: "中英"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(publishingSnapshot),
      [.draftBilingualMetadata]
    )

    let frontMatterSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .publishing,
      searchText: "Front Matter 套餐"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(frontMatterSnapshot),
      [.draftFrontMatterPack]
    )

    let factBoundarySnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .publishing,
      searchText: "事实边界"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(factBoundarySnapshot),
      [.flagUnsupportedClaims]
    )

    let imagePrivacySnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .publishing,
      searchText: "图片隐私"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(imagePrivacySnapshot),
      [.auditImagePrivacy]
    )

    let ssgSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .publishing,
      searchText: "Jekyll"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(ssgSnapshot),
      [.reviewSSGCompatibility]
    )

    let newsletterSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .distribution,
      searchText: "一句话导读"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(newsletterSnapshot),
      [.draftNewsletterSummary]
    )

    let crossPlatformSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .distribution,
      searchText: "跨平台发布摘要"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(crossPlatformSnapshot),
      [.draftCrossPlatformAnnouncement]
    )

    let commentReplySnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .maintenance,
      searchText: "评论回复"
    )
    XCTAssertEqual(
      visiblePromptLibraryActions(commentReplySnapshot),
      [.draftCommentReply]
    )
  }

  func testPromptLibraryRecommendationsFollowDraftAndSelectionContext() {
    let bodyDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: "发布工作台",
      summary: "把文章发布流程收束到桌面端。",
      bodyMarkdown: "正文已经有足够内容，可以继续写、补摘要并做发布前检查。"
    )

    let bodyRecommendation = AIPublishingActionRecommendationService.recommendation(
      draft: bodyDraft)
    XCTAssertEqual(
      bodyRecommendation.actions,
      [
        .continueArticle,
        .draftFrontMatterPack,
        .publishingReadiness,
        .draftReferencesSection,
      ]
    )
    XCTAssertEqual(bodyRecommendation.preferredScope, .all)

    let selectedTextRecommendation = AIPublishingActionRecommendationService.recommendation(
      selectedText: "这段文字需要改写。",
      draft: bodyDraft
    )
    XCTAssertEqual(
      selectedTextRecommendation.actions,
      AIPublishingWritingActionCatalog.selectedTextRecommendedEditorActions.map(\.kind)
    )
    XCTAssertEqual(selectedTextRecommendation.preferredScope, .editing)

    let seedDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: "只有标题",
      summary: "先从标题和摘要扩展。",
      bodyMarkdown: "   "
    )
    XCTAssertEqual(
      AIPublishingActionRecommendationService.recommendation(draft: seedDraft).actions,
      [.draftFrontMatterPack, .publishingReadiness]
    )

    let emptyDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: " ",
      summary: " ",
      bodyMarkdown: "\n"
    )
    XCTAssertEqual(
      AIPublishingActionRecommendationService.recommendation(draft: emptyDraft).actions,
      []
    )
  }

  func testPromptLibrarySnapshotPromotesRecommendedActionsAndWorkflowGuides() {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "AI 工作流",
      summary: "验证推荐动作。",
      bodyMarkdown: "正文已经存在，应该优先展示续写、摘要、标题和发布检查。"
    )

    let snapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .all,
      searchText: "",
      draft: draft
    )

    XCTAssertEqual(snapshot.recommendation?.title, "推荐动作")
    XCTAssertTrue(snapshot.recommendation?.actions.contains(.continueArticle) == true)
    XCTAssertTrue(snapshot.recommendation?.actions.contains(.publishingReadiness) == true)
    XCTAssertEqual(
      snapshot.recommendedWorkflowGuides.map(\.id),
      ["idea-to-draft", "selection-rewrite", "publish-readiness", "distribution-pack"]
    )
    XCTAssertFalse(snapshot.editorActionSections.flatMap(\.actions).contains(.continueArticle))
    XCTAssertFalse(snapshot.workflowGuides.map(\.id).contains("idea-to-draft"))
    let compactActionKinds = Set(snapshot.editorActionSections.flatMap(\.actions))
    XCTAssertFalse(compactActionKinds.contains(.polishSelection))
    XCTAssertFalse(compactActionKinds.contains(.draftOpeningHooks))

    let editingSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .editing,
      searchText: "",
      selectedText: "需要润色的选区",
      draft: draft
    )
    XCTAssertEqual(
      editingSnapshot.recommendation?.actions,
      AIPublishingWritingActionCatalog.selectedTextRecommendedEditorActions.map(\.kind)
    )
    XCTAssertEqual(
      editingSnapshot.recommendedWorkflowGuides.map(\.id),
      ["selection-rewrite", "selection-to-structure", "bilingual-release-kit"]
    )
    XCTAssertFalse(
      editingSnapshot.editorActionSections.flatMap(\.actions).contains(.polishSelection))

    let searchSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .all,
      searchText: "pullRequestDescription",
      draft: draft
    )
    XCTAssertNil(searchSnapshot.recommendation)
    XCTAssertTrue(searchSnapshot.recommendedWorkflowGuides.isEmpty)
    XCTAssertEqual(
      searchSnapshot.editorActionSections.flatMap(\.actions), [.pullRequestDescription])

    let legacySearchSnapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: .editing,
      searchText: "polishSelection",
      draft: draft
    )
    XCTAssertEqual(legacySearchSnapshot.editorActionSections.flatMap(\.actions), [.polishSelection])
  }

  func testWritingActionCatalogFeedsMacEditorEntryPoints() {
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.selectionActions.map(\.kind).contains(.rewriteSelection)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.selectionActions.map(\.kind).contains(.draftBilingualRewrite)
    )
    XCTAssertFalse(
      AIPublishingWritingActionCatalog.selectionActions.map(\.kind).contains(.polishSelection)
    )
    XCTAssertFalse(
      AIPublishingWritingActionCatalog.selectionActions.map(\.kind).contains(
        .sharpenOpeningSelection)
    )
    XCTAssertFalse(
      AIPublishingWritingActionCatalog.selectionActions.map(\.kind).contains(
        .rewriteSelectionReaderFriendly)
    )
    XCTAssertTrue(
      AIPublishingActionKind.promptLibraryActions.contains(.sharpenOpeningSelection)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftFullArticle)
    )
    XCTAssertFalse(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftOpeningHooks)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.expandOutlineToDraft)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftChecklistSection)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftCodeExample)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftGlossary)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.reorganizeStructure)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.writingActions.map(\.kind).contains(.draftReferencesSection)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(.reviewSEOReadability)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(.suggestTitles)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(.draftFrontMatterPack)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(
        .draftBilingualMetadata)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(
        .flagUnsupportedClaims)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(.auditImagePrivacy)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.publishingActions.map(\.kind).contains(
        .reviewTechnicalAccuracy)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.distributionActions.map(\.kind).contains(
        .draftPublishAssetPack)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.distributionActions.map(\.kind).contains(
        .draftNewsletterSummary)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.distributionActions.map(\.kind).contains(.draftPublishNote)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.distributionActions.map(\.kind).contains(
        .draftCrossPlatformAnnouncement)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.distributionActions.map(\.kind).contains(
        .draftShortVideoScript)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.maintenanceActions.map(\.kind).contains(
        .draftContentRefreshPlan)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.maintenanceActions.map(\.kind).contains(.draftUpdateNote)
    )
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.maintenanceActions.map(\.kind).contains(.draftCommentReply)
    )

    let articleActionKinds = Set(AIPublishingWritingActionCatalog.articleActions.map(\.kind))

    XCTAssertTrue(
      articleActionKinds.isSuperset(
        of: Set(AIPublishingWritingActionCatalog.writingActions.map(\.kind))))
    XCTAssertTrue(
      articleActionKinds.isSuperset(
        of: Set(AIPublishingWritingActionCatalog.publishingActions.map(\.kind))))
    XCTAssertTrue(
      articleActionKinds.isSuperset(
        of: Set(AIPublishingWritingActionCatalog.distributionActions.map(\.kind))))
    XCTAssertTrue(
      articleActionKinds.isSuperset(
        of: Set(AIPublishingWritingActionCatalog.maintenanceActions.map(\.kind))))
    XCTAssertTrue(
      AIPublishingWritingActionCatalog.articleActions.allSatisfy { !$0.systemImage.isEmpty })
  }

  func testApplyAIMetadataSuggestionUpdatesCurrentDraftFields() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    installAIMetadataSuggestionForApplicationTest(
      AIPublishingMetadataSuggestion(
        titles: ["  AI 生成标题  "], slugs: ["  AI Generated Slug.md  "],
        summary: "  这是一段 AI 生成的摘要，用于检查写回行为。  ",
        tags: ["#SwiftUI", "AI，发布"]), draft: draft, store: store)

    var updated = try XCTUnwrap(
      store.applyAIMetadataSuggestion(field: .title, value: "  AI 生成标题  ", draft: draft)
    )
    XCTAssertEqual(updated.title, "AI 生成标题")
    XCTAssertEqual(store.drafts.first { $0.id == draft.id }?.title, "AI 生成标题")
    XCTAssertEqual(store.aiActionMessage, "已应用 AI 标题建议。")

    updated = try XCTUnwrap(
      store.applyAIMetadataSuggestion(
        field: .slug, value: "  AI Generated Slug.md  ", draft: updated)
    )
    XCTAssertEqual(updated.slug, "ai-generated-slug")

    updated = try XCTUnwrap(
      store.applyAIMetadataSuggestion(
        field: .summary, value: "  这是一段 AI 生成的摘要，用于检查写回行为。  ", draft: updated)
    )
    XCTAssertEqual(updated.summary, "这是一段 AI 生成的摘要，用于检查写回行为。")

    updated = try XCTUnwrap(
      store.applyAIMetadataSuggestion(
        field: .tags,
        value: " #SwiftUI, AI，SwiftUI、发布 ",
        draft: updated
      )
    )
    XCTAssertEqual(updated.tags, ["SwiftUI", "AI", "发布"])
  }

  func testApplyAIMetadataSuggestionRejectsEmptyValues() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)

    XCTAssertNil(store.applyAIMetadataSuggestion(field: .summary, value: "   ", draft: draft))
    XCTAssertEqual(store.drafts.first { $0.id == draft.id }?.summary, draft.summary)
    XCTAssertEqual(store.aiActionMessage, "AI 摘要建议为空，未应用。")
  }

  func testApplyAllAIMetadataSuggestionsUpdatesChangedFields() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let suggestion = AIPublishingMetadataSuggestion(
      titles: ["  AI 批量标题  ", "备用标题"],
      slugs: ["  AI Batch Slug.markdown  "],
      summary: "  AI 批量摘要  ",
      tags: ["#SwiftUI", "AI，发布", "SwiftUI"]
    )

    installAIMetadataSuggestionForApplicationTest(suggestion, draft: draft, store: store)

    let updated = try XCTUnwrap(
      store.aiStore.applyAIMetadataSuggestion(suggestion, draft: draft)
    )

    XCTAssertEqual(updated.title, "AI 批量标题")
    XCTAssertEqual(updated.slug, "ai-batch-slug")
    XCTAssertEqual(updated.summary, "AI 批量摘要")
    XCTAssertEqual(updated.tags, ["SwiftUI", "AI", "发布"])
    XCTAssertEqual(
      store.aiActionMessage,
      "已应用 AI 元数据建议：标题、Slug、摘要、Tags。"
    )
  }

  func testApplyAllAIMetadataSuggestionsSkipsUnchangedFields() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let suggestion = AIPublishingMetadataSuggestion(
      titles: [draft.title],
      slugs: [draft.slug],
      summary: draft.summary,
      tags: draft.tags
    )

    installAIMetadataSuggestionForApplicationTest(suggestion, draft: draft, store: store)

    XCTAssertNil(store.aiStore.applyAIMetadataSuggestion(suggestion, draft: draft))
    XCTAssertEqual(
      store.aiActionMessage,
      "AI 元数据建议没有可应用的新内容。"
    )
  }

  func testMetadataActionSuggestionFactoryParsesGranularAndFrontMatterActions() {
    XCTAssertTrue(AIPublishingActionKind.suggestTitles.producesMetadataSuggestion)
    XCTAssertTrue(AIPublishingActionKind.suggestSlug.producesMetadataSuggestion)
    XCTAssertTrue(AIPublishingActionKind.suggestSummary.producesMetadataSuggestion)
    XCTAssertTrue(AIPublishingActionKind.suggestTags.producesMetadataSuggestion)
    XCTAssertTrue(AIPublishingActionKind.draftFrontMatterPack.producesMetadataSuggestion)
    XCTAssertTrue(AIPublishingActionKind.draftBilingualMetadata.producesMetadataSuggestion)
    XCTAssertFalse(AIPublishingActionKind.continueArticle.producesMetadataSuggestion)
    XCTAssertFalse(AIPublishingActionKind.publishingReadiness.producesMetadataSuggestion)

    let titleSuggestion = AIPublishingMetadataActionSuggestionFactory.suggestion(
      from: AIPublishingActionResult(
        kind: .suggestTitles,
        content: """
          1. “Mac AI 发布助手”
          - Mac AI 发布助手
          - 用 AI 检查个人网站文章
          """
      )
    )
    XCTAssertEqual(titleSuggestion?.titles, ["Mac AI 发布助手", "用 AI 检查个人网站文章"])
    XCTAssertTrue(titleSuggestion?.slugs.isEmpty == true)

    let slugSuggestion = AIPublishingMetadataActionSuggestionFactory.suggestion(
      from: AIPublishingActionResult(
        kind: .suggestSlug,
        content: """
          - Mac AI Publishing Assistant.md
          - personal-site-ai-review.markdown
          """
      )
    )
    XCTAssertEqual(
      slugSuggestion?.slugs, ["mac-ai-publishing-assistant", "personal-site-ai-review"])

    let summarySuggestion = AIPublishingMetadataActionSuggestionFactory.suggestion(
      from: AIPublishingActionResult(
        kind: .suggestSummary,
        content: "“用 Mac 版发布控制台生成可落地的标题、路径、摘要和标签建议，发布前仍由作者确认。”"
      )
    )
    XCTAssertEqual(
      summarySuggestion?.summary,
      "用 Mac 版发布控制台生成可落地的标题、路径、摘要和标签建议，发布前仍由作者确认"
    )

    let tagSuggestion = AIPublishingMetadataActionSuggestionFactory.suggestion(
      from: AIPublishingActionResult(
        kind: .suggestTags,
        content: "#Mac，AI, Publishing; AI"
      )
    )
    XCTAssertEqual(tagSuggestion?.tags, ["Mac", "AI", "Publishing"])

    let frontMatterPackSuggestion = AIPublishingMetadataActionSuggestionFactory.suggestion(
      from: AIPublishingActionResult(
        kind: .draftFrontMatterPack,
        content: """
          ## Front Matter 套餐
          ### 标题候选 3 个
          - Mac AI 发布助手
          - 用 AI 检查个人网站文章

          ### slug 候选 3 个
          - mac-ai-publishing-assistant
          - personal-site-ai-review

          ### summary/description 候选 2 条
          - 用 Mac 版发布控制台生成可落地的标题、路径、摘要和标签建议，发布前仍由作者确认。

          ### tags 候选 5 到 8 个
          - Mac
          - AI
          - Publishing
          """
      )
    )
    XCTAssertEqual(frontMatterPackSuggestion?.titles.first, "Mac AI 发布助手")
    XCTAssertEqual(frontMatterPackSuggestion?.slugs.first, "mac-ai-publishing-assistant")
    XCTAssertEqual(
      frontMatterPackSuggestion?.summary,
      "用 Mac 版发布控制台生成可落地的标题、路径、摘要和标签建议，发布前仍由作者确认"
    )
    XCTAssertEqual(frontMatterPackSuggestion?.tags, ["Mac", "AI", "Publishing"])
  }

  func testActionAvailabilityUsesMobileContextRequirements() {
    let emptyDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: " ",
      summary: " ",
      bodyMarkdown: "\n"
    )
    let titleOnlyDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: "只有标题",
      summary: " ",
      bodyMarkdown: "\n"
    )
    let bodyDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: " ",
      summary: " ",
      bodyMarkdown: "正文内容可以作为 AI 上下文。"
    )

    XCTAssertFalse(AIPublishingActionAvailabilityService.canRun(.polishSelection, draft: bodyDraft))
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(
        .polishSelection,
        selectedText: "选中的正文",
        draft: emptyDraft
      )
    )

    XCTAssertFalse(
      AIPublishingActionAvailabilityService.canRun(.continueArticle, draft: titleOnlyDraft))
    XCTAssertTrue(AIPublishingActionAvailabilityService.canRun(.continueArticle, draft: bodyDraft))
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(
        .continueArticle,
        selectedText: "选中的续写种子",
        draft: emptyDraft
      )
    )

    XCTAssertFalse(
      AIPublishingActionAvailabilityService.canRun(.draftArticleFAQ, draft: titleOnlyDraft))
    XCTAssertTrue(AIPublishingActionAvailabilityService.canRun(.draftArticleFAQ, draft: bodyDraft))

    XCTAssertFalse(AIPublishingActionAvailabilityService.canRun(.draftOpening, draft: emptyDraft))
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(.draftOpening, draft: titleOnlyDraft))
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(.suggestTitles, draft: titleOnlyDraft))
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(.publishingReadiness, draft: titleOnlyDraft))

    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .polishSelection,
        draft: bodyDraft
      ),
      AIPublishingActionAvailabilityPresentation(
        isEnabled: false,
        unavailableReason: "需要先选择正文"
      )
    )
    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .continueArticle,
        draft: titleOnlyDraft
      ).unavailableReason,
      "需要选择正文或补充文章正文"
    )
    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .draftArticleFAQ,
        draft: titleOnlyDraft
      ).unavailableReason,
      "需要先补充文章正文"
    )
    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .suggestTitles,
        draft: titleOnlyDraft,
        isAIEnabled: false
      ),
      AIPublishingActionAvailabilityPresentation(
        isEnabled: false,
        unavailableReason: "需要先启用 AI"
      )
    )
    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .suggestTitles,
        draft: titleOnlyDraft,
        activeAction: .suggestTitles
      ),
      AIPublishingActionAvailabilityPresentation(
        isEnabled: false,
        unavailableReason: "AI 正在处理"
      )
    )
    XCTAssertEqual(
      AIPublishingActionAvailabilityService.presentation(
        for: .suggestTitles,
        draft: titleOnlyDraft
      ),
      AIPublishingActionAvailabilityPresentation(isEnabled: true)
    )
  }

  func testActionAvailabilityPreservesWhitespaceSemanticsForLongBodies() {
    let whitespaceDraft = ArticleDraft(
      siteProfileID: UUID(),
      title: "\t\n",
      summary: " \r\n",
      bodyMarkdown: String(repeating: " \t\n", count: 40_000)
    )
    var bodyDraft = whitespaceDraft
    bodyDraft.bodyMarkdown = "正文" + whitespaceDraft.bodyMarkdown

    XCTAssertFalse(
      AIPublishingActionAvailabilityService.canRun(.continueArticle, draft: whitespaceDraft)
    )
    XCTAssertTrue(
      AIPublishingActionAvailabilityService.canRun(.continueArticle, draft: bodyDraft)
    )
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }

  private func visiblePromptLibraryActions(
    _ snapshot: AIPublishingPromptLibrarySnapshot
  ) -> [AIPublishingActionKind] {
    snapshot.spotlightActionSections.flatMap(\.actions)
      + snapshot.editorActionSections.flatMap(\.actions)
  }
}

@MainActor
final class WorkbenchStoreAIQuickPromptDeliveryTests: XCTestCase {
  func testOrdinaryOpenPreservesGeneralContextForSameAndDifferentDrafts() throws {
    let store = makeStore()
    let first = try XCTUnwrap(store.selectedDraft)
    let second = ArticleDraft(siteProfileID: first.siteProfileID, title: "第二篇")
    store.setDrafts([first, second])
    store.prepareAIChat(for: first)
    store.setAIChatContextMode(.general)
    let general = try XCTUnwrap(store.ai.startNewGeneralChatConversation())

    XCTAssertTrue(store.ai.openChatWorkspace(for: first.id))
    XCTAssertEqual(store.aiChatContextMode, .general)
    XCTAssertTrue(store.ai.openChatWorkspace(for: second.id))
    XCTAssertEqual(store.aiChatDraftID, second.id)
    XCTAssertEqual(store.aiChatContextMode, .general)
    XCTAssertEqual(store.ai.activeGeneralChatConversationID, general.id)
    XCTAssertNil(store.pendingAIQuickPromptRequest)
  }

  func testArticleQuickPromptSwitchesSameDraftFromGeneralAndFreezesArticleConversation() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    store.prepareAIChat(for: draft)
    store.setAIChatContextMode(.general)
    let general = try XCTUnwrap(store.ai.startNewGeneralChatConversation())

    XCTAssertTrue(
      store.ai.openChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )

    let request = try XCTUnwrap(store.ai.pendingQuickPromptRequest)
    XCTAssertEqual(store.aiChatContextMode, .site)
    XCTAssertEqual(store.aiChatDraftID, draft.id)
    XCTAssertEqual(request.ownerWindowID, owner)
    XCTAssertEqual(request.draftID, draft.id)
    XCTAssertEqual(request.conversationID, store.ai.activeChatConversationID(for: draft.id))
    XCTAssertNotEqual(request.conversationID, general.id)
    let article = try XCTUnwrap(store.aiStore.activeAIChatConversation(for: draft.id))
    XCTAssertEqual(article.scope, .draft(draft.id))
    XCTAssertEqual(article.contextMode, .site)
  }

  func testArticleQuickPromptSwitchesToRequestedDraftAndSiteContext() throws {
    let store = makeStore()
    let first = try XCTUnwrap(store.selectedDraft)
    let second = ArticleDraft(siteProfileID: first.siteProfileID, title: "目标文章")
    store.setDrafts([first, second])
    store.prepareAIChat(for: second)
    store.setAIChatContextMode(.general)
    store.prepareAIChat(for: first)
    store.setAIChatContextMode(.general)

    XCTAssertTrue(store.openAIChatWorkspace(for: second.id, quickPrompt: .frontMatterPack))

    XCTAssertEqual(store.aiChatContextMode, .site)
    XCTAssertEqual(store.aiChatDraftID, second.id)
    XCTAssertEqual(store.pendingAIQuickPromptRequest?.draftID, second.id)
    XCTAssertEqual(
      store.aiStore.activeAIChatConversation(for: second.id)?.contextMode,
      .site
    )
  }

  func testWindowOwnedRequestRejectsOtherWindowDraftConversationAndLegacyConsumption() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    store.prepareAIChat(for: draft)
    _ = try XCTUnwrap(store.startNewAIChatConversation(draft: draft))
    XCTAssertTrue(
      store.openAIChatWorkspace(
        for: draft.id, quickPrompt: .frontMatterPack, ownerWindowID: owner
      )
    )
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)

    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: UUID(), draftID: draft.id, conversationID: request.conversationID
      )
    )
    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: UUID(), conversationID: request.conversationID
      )
    )
    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: UUID()
      )
    )
    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: nil
      )
    )
    XCTAssertNil(store.consumePendingAIQuickPrompt())
    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)

    XCTAssertEqual(
      store.ai.consumePendingQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: request.conversationID
      ),
      .frontMatterPack
    )
    XCTAssertNil(store.pendingAIQuickPromptRequest)
    XCTAssertNil(
      store.ai.consumePendingQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: request.conversationID
      )
    )
  }

  func testNewConversationRequestRequiresNilConversationIdentity() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)
    XCTAssertNil(request.conversationID)
    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: draft.id
      )
    )
    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)
    XCTAssertEqual(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: nil
      ),
      .outline
    )
  }

  func testStandaloneRequestCannotBeConsumedByAWindow() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertTrue(store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline))
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)

    XCTAssertNil(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: UUID(), draftID: draft.id, conversationID: request.conversationID
      )
    )
    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)
    XCTAssertEqual(store.consumePendingAIQuickPrompt(), .outline)
  }

  func testOrdinaryOpenInAnotherWindowPreservesPendingRequest() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)

    XCTAssertTrue(store.openAIChatWorkspace(for: draft.id, ownerWindowID: UUID()))

    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)
    XCTAssertEqual(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: request.conversationID
      ),
      .outline
    )
  }

  func testChangedConversationCannotConsumeAnOldRequestEvenWithStaleCallerIdentity() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)
    let newConversation = try XCTUnwrap(store.startNewAIChatConversation(draft: draft))

    for conversationID in [request.conversationID, newConversation.id] {
      XCTAssertNil(
        store.consumePendingAIQuickPrompt(
          ownerWindowID: owner, draftID: draft.id, conversationID: conversationID
        )
      )
    }
    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)
  }

  func testGeneralModeCannotConsumeAnArticlePrompt() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    _ = try XCTUnwrap(store.startNewAIChatConversation(draft: draft))
    XCTAssertTrue(store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline))
    let request = try XCTUnwrap(store.pendingAIQuickPromptRequest)

    store.setAIChatContextMode(.general)

    XCTAssertNil(store.consumePendingAIQuickPrompt())
    XCTAssertEqual(store.pendingAIQuickPromptRequest, request)
    store.setAIChatContextMode(.site)
    XCTAssertEqual(store.consumePendingAIQuickPrompt(), .outline)
  }

  func testRepeatedTemplateGetsNewDeliveryIdentityAndPublishesBothRequests() throws {
    let store = makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    let facade = WorkbenchAIChatFeatureFacade(store: store, draftID: draft.id)
    var publishedIDs: [UUID] = []
    var facadeChanges = 0
    let requestObservation = store.aiWorkspaceStore.publisher(for: \.pendingAIQuickPromptRequest)
      .compactMap { $0?.id }
      .sink { publishedIDs.append($0) }
    let facadeObservation = facade.objectWillChange.sink { facadeChanges += 1 }

    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let first = try XCTUnwrap(store.pendingAIQuickPromptRequest)
    let changesBeforeSecondRequest = facadeChanges
    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let second = try XCTUnwrap(store.pendingAIQuickPromptRequest)

    XCTAssertNotEqual(first.id, second.id)
    XCTAssertEqual(first.prompt, second.prompt)
    XCTAssertEqual(publishedIDs, [first.id, second.id])
    XCTAssertGreaterThan(facadeChanges, changesBeforeSecondRequest)
    XCTAssertEqual(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: second.conversationID
      ),
      .outline
    )
    XCTAssertTrue(
      store.openAIChatWorkspace(for: draft.id, quickPrompt: .outline, ownerWindowID: owner)
    )
    let third = try XCTUnwrap(store.pendingAIQuickPromptRequest)
    XCTAssertNotEqual(third.id, second.id)
    XCTAssertEqual(
      store.consumePendingAIQuickPrompt(
        ownerWindowID: owner, draftID: draft.id, conversationID: third.conversationID
      ),
      .outline
    )
    withExtendedLifetime((requestObservation, facadeObservation)) {}
  }

  func testPrepareGeneralAIChatWorkspacePreservesSectionAndCreatesOrReusesConversation() throws {
    let store = makeStore()
    store.selectSection(.rss)
    store.setInspectorPresented(false)

    let firstConversationID = try XCTUnwrap(store.prepareGeneralAIChatWorkspace())
    XCTAssertEqual(store.selectedSection, .rss)
    XCTAssertEqual(store.aiChatContextMode, .general)
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertTrue(store.isInspectorPresented)
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversationID, firstConversationID)

    let reusedConversationID = store.prepareGeneralAIChatWorkspace()
    XCTAssertEqual(reusedConversationID, firstConversationID)
    XCTAssertEqual(store.selectedSection, .rss)
  }

  private func makeStore() -> WorkbenchStore {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ai-quick-prompt-\(UUID().uuidString).json")
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
  }
}

extension WorkbenchStoreAIPromptTests {
  func testPromptCatalogExposesEachActionInItsOwnScopeAndAllActions() {
    let catalog = AIPublishingActionKind.promptLibraryActions
    XCTAssertEqual(Set(catalog), Set(AIPublishingActionKind.allCases))
    XCTAssertEqual(catalog.count, Set(catalog).count)
    for action in catalog {
      XCTAssertFalse(
        action.promptLibraryDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        action.rawValue)
      XCTAssertFalse(action.promptLibrarySystemImage.isEmpty, action.rawValue)
      let scopes = AIPublishingPromptLibraryScope.allCases.filter { $0.contains(action) }
      XCTAssertEqual(
        Set(scopes), [.all, action.promptLibraryGroup.promptLibraryScope], action.rawValue)
    }

    XCTAssertEqual(AIPublishingActionKind.draftOpening.promptLibraryGroup, .writing)
    XCTAssertEqual(AIPublishingActionKind.sharpenOpeningSelection.promptLibraryGroup, .editing)
    XCTAssertEqual(AIPublishingActionKind.privacyReview.promptLibraryGroup, .publishing)
    XCTAssertEqual(AIPublishingActionKind.draftNewsletterSummary.promptLibraryGroup, .distribution)
    XCTAssertEqual(AIPublishingActionKind.draftUpdateNote.promptLibraryGroup, .maintenance)
  }
}
