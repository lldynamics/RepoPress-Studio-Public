import XCTest

@testable import PublishingWorkbenchCore

final class WorkspaceModelsTests: XCTestCase {
  func testRetiredStarterRouteDecodesToExistingSiteWithoutReappearingInNavigation() throws {
    let decoded = try JSONDecoder().decode(
      WorkspaceSection.self, from: Data("\"siteStarter\"".utf8))
    XCTAssertEqual(decoded, .sync)
    XCTAssertNil(WorkspaceSection(rawValue: "siteStarter"))
    XCTAssertEqual(try JSONEncoder().encode(decoded), Data("\"sync\"".utf8))
    XCTAssertThrowsError(
      try JSONDecoder().decode(WorkspaceSection.self, from: Data("\"unknown-route\"".utf8)))
  }

  func testWorkspaceSectionsExposeStableCommandNumberShortcuts() {
    XCTAssertEqual(
      WorkspaceSection.allCases.map(\.displayNameLocalizationKey),
      [
        "workspace.writing", "workspace.library", "workspace.rss",
        "workspace.sync", "workspace.images", "workspace.contentHealth",
      ]
    )
    XCTAssertEqual(
      WorkspaceSection.allCases.map { String($0.keyboardShortcutKey) },
      ["1", "2", "3", "4", "6", "5"])
    XCTAssertEqual(
      WorkspaceSection.allCases.map(\.keyboardShortcutLabel),
      ["⌘1", "⌘2", "⌘3", "⌘4", "⌘6", "⌘5"])
    XCTAssertEqual(
      WorkspaceSection.allCases.map(\.localizationKey),
      [
        "workspace.writing",
        "workspace.library",
        "workspace.rss",
        "workspace.sync",
        "workspace.images",
        "workspace.contentHealth",
      ]
    )
    XCTAssertEqual(
      Set(WorkspaceSection.allCases.map(\.keyboardShortcutKey)).count,
      WorkspaceSection.allCases.count)
    XCTAssertEqual(
      WorkspaceSection.allCases.map(\.detailLocalizationKey),
      [
        "workspace.writing.detail", "workspace.library.detail", "workspace.rss.detail",
        "workspace.sync.detail", "workspace.images.detail",
        "workspace.contentHealth.detail",
      ]
    )
  }

  func testWorkspaceNavigationPresentationCentralizesSurfacePolicies() {
    XCTAssertEqual(WorkspaceNavigationPresentation.defaultSection, .writing)
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandMenuItems.map(\.section),
      [.writing, .library, .rss, .sync, .contentHealth, .images]
    )
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandMenuItems.map(\.displayNameLocalizationKey),
      [
        "workspace.writing", "workspace.library", "workspace.rss", "workspace.sync",
        "workspace.contentHealth", "workspace.images",
      ]
    )
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandMenuItems.map(\.keyboardShortcutLabel),
      ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6"]
    )
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandPaletteSections,
      [.writing, .library, .rss, .sync, .contentHealth, .images]
    )
  }

  func testWorkspaceAreasGroupStableAtomicRoutesWithoutChangingTheirPersistenceIDs() {
    XCTAssertEqual(WorkspaceArea.allCases, [.writing, .resources, .site])
    XCTAssertEqual(WorkspaceNavigationPresentation.primaryAreas, WorkspaceArea.allCases)
    XCTAssertEqual(WorkspaceArea.writing.sections, [.writing])
    XCTAssertEqual(WorkspaceArea.resources.sections, [.library, .rss])
    XCTAssertEqual(WorkspaceArea.site.sections, [.sync, .contentHealth, .images])
    XCTAssertEqual(WorkspaceArea.writing.defaultSection, .writing)
    XCTAssertEqual(WorkspaceArea.resources.defaultSection, .library)
    XCTAssertEqual(WorkspaceArea.site.defaultSection, .sync)
    XCTAssertEqual(WorkspaceArea.area(for: .rss), .resources)
    XCTAssertEqual(WorkspaceArea.area(for: .images), .site)
    XCTAssertEqual(WorkspaceArea.area(for: .writing), .writing)
    let groupedSections = WorkspaceArea.allCases.flatMap(\.sections)
    XCTAssertEqual(Set(groupedSections), Set(WorkspaceSection.allCases))
    XCTAssertEqual(groupedSections.count, WorkspaceSection.allCases.count)
    XCTAssertEqual(WorkspaceSection.writing.rawValue, "writing")
    XCTAssertEqual(WorkspaceSection.sync.rawValue, "sync")
  }

  func testCommandPaletteUsesCanonicalWorkspaceAllowlist() {
    let sections = WorkspaceNavigationPresentation.commandPaletteSections

    XCTAssertEqual(sections, WorkspaceVisibilityPolicy.commandPaletteSections)
    XCTAssertEqual(Set(sections).count, sections.count)
    XCTAssertTrue(sections.contains(.images))
    XCTAssertEqual(sections, WorkspaceVisibilityPolicy.commandMenuPrimarySections)
  }

  func testEveryWorkspaceSectionHasAnExplicitCenterSurfaceRoute() {
    XCTAssertEqual(
      WorkspaceSection.allCases.map(\.centerSurface),
      [.editor, .knowledgeLibrary, .rssReader, .repository, .images, .contentHealth]
    )
    XCTAssertEqual(
      WorkspaceSection.allCases.filter(\.requiresEditableDraftForCenterSurface),
      [.writing]
    )
    XCTAssertEqual(
      Set(WorkspaceSection.allCases.map(\.centerSurface)), Set(WorkspaceCenterSurface.allCases))
  }

  func testEveryWorkspaceSectionHasAnExplicitInspectorRoute() {
    XCTAssertEqual(
      WorkspaceSection.allCases.map { WorkspaceInspectorPresentation.route(for: $0) },
      [
        .articleMetadata,
        .knowledgeLibrary,
        .rssLibrary,
        .repository,
        .articleImages,
        .articleChecks,
      ]
    )
  }

  func testInspectorRouteHandlesAssistantAndParentWorkspaceSubpages() {
    XCTAssertEqual(
      WorkspaceInspectorPresentation.route(for: .writing, isAIAssistantPresented: true),
      .aiAssistant
    )
    XCTAssertFalse(
      WorkspaceInspectorPresentation.supportsInspector(
        for: .sync, isRepositoryHistoryPresented: true)
    )
    XCTAssertFalse(
      WorkspaceInspectorPresentation.supportsInspector(
        for: .contentHealth, isMaintenancePresented: true)
    )
    XCTAssertTrue(WorkspaceInspectorPresentation.supportsInspector(for: .library))
    XCTAssertTrue(WorkspaceInspectorPresentation.supportsInspector(for: .rss))
  }

  func testInspectorPresentationPreservesExplicitRequestAcrossResponsiveLayoutChanges() {
    XCTAssertTrue(
      WorkspaceInspectorPresentation.isPresented(
        requested: true,
        supportsInspector: true,
        isFocusMode: false
      )
    )
    XCTAssertFalse(
      WorkspaceInspectorPresentation.isPresented(
        requested: true,
        supportsInspector: true,
        isFocusMode: true
      )
    )
    XCTAssertFalse(
      WorkspaceInspectorPresentation.isPresented(
        requested: true,
        supportsInspector: false,
        isFocusMode: false
      )
    )
    XCTAssertFalse(
      WorkspaceInspectorPresentation.isPresented(
        requested: false,
        supportsInspector: true,
        isFocusMode: false
      )
    )
  }

  func testSiteProfileDecodesMissingAIWritingStyleWithDefault() throws {
    let encoded = try JSONEncoder.workbench.encode(SiteProfile.defaultProfile)
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    )
    object.removeValue(forKey: "aiWritingStyle")
    let legacyData = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder.workbench.decode(SiteProfile.self, from: legacyData)

    XCTAssertEqual(decoded.resolvedAIWritingStyle.preset, .technicalNote)
    XCTAssertTrue(decoded.aiWritingStylePromptInstructions.contains("准确、结构清晰"))
    XCTAssertTrue(decoded.aiWritingStylePromptInstructions.contains("技术对象、关键步骤和适用边界"))
  }

  func testAIWritingStylePresetAppliesMobileDefaults() {
    var style = AIWritingStyleConfig()

    style.applyPreset(.technicalNote)

    XCTAssertEqual(style.preset, .technicalNote)
    XCTAssertTrue(style.promptInstructions.contains("准确、结构清晰"))
    XCTAssertTrue(style.promptInstructions.contains("技术对象、关键步骤和适用边界"))
  }

  func testAIChatModelCatalogMapsOpenAICompatibleGradesForTaskKinds() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini",
      requiresAPIKey: true
    )

    XCTAssertEqual(
      AIChatModelCatalog.config(for: .prePublishReview, baseConfig: config).normalizedRequestModel,
      "gpt-4.1-mini"
    )
    XCTAssertEqual(
      AIChatModelCatalog.config(for: .batchMetadataRepair, baseConfig: config)
        .normalizedRequestModel,
      "gpt-4.1-mini"
    )
    XCTAssertEqual(
      AIChatModelCatalog.config(for: .textEditing, baseConfig: config).normalizedRequestModel,
      "gpt-4.1-mini"
    )
    XCTAssertEqual(AIModelTaskKind.prePublishReview.preferredGrade, .highQuality)
    XCTAssertEqual(AIModelTaskKind.batchMetadataRepair.preferredGrade, .fast)
  }

  func testAIChatModelCatalogBuildsUniqueCandidates() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )

    XCTAssertEqual(
      AIChatModelCatalog.modelCandidates(activeModel: " custom-model ", config: config),
      ["custom-model"]
    )
  }

  func testAIChatModelSelectionPresentationMirrorsMobileModelMenu() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini",
      requiresAPIKey: true
    )

    let standard = AIChatModelSelectionPresentationService.presentation(
      grade: .standard,
      selectedModel: "",
      config: config
    )

    XCTAssertEqual(standard.activeModel, "gpt-4.1-mini")
    XCTAssertEqual(standard.defaultModel, "gpt-4.1-mini")
    XCTAssertEqual(standard.modelCandidates, ["gpt-4.1-mini"])
    XCTAssertFalse(standard.canEditCustomModel)

    let custom = AIChatModelSelectionPresentationService.presentation(
      grade: .custom,
      selectedModel: "  custom-chat-model  ",
      config: config
    )

    XCTAssertEqual(custom.activeModel, "custom-chat-model")
    XCTAssertEqual(custom.defaultModel, "gpt-4.1-mini")
    XCTAssertEqual(custom.modelCandidates, ["custom-chat-model", "gpt-4.1-mini"])
    XCTAssertTrue(custom.canEditCustomModel)
  }

  func testAIProviderConfigRequiresCurrentVisionProbeForImageInput() {
    let customConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "vision-model",
      requiresAPIKey: true
    )
    XCTAssertEqual(customConfig.capabilitySupport(for: .visionInput), .unknown)
    XCTAssertFalse(customConfig.supportsImageInput)

    var openAICompatibleConfig = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: "https://api.openai.com/v1",
      model: "unprobed-model",
      requiresAPIKey: true
    )
    XCTAssertEqual(openAICompatibleConfig.capabilitySupport(for: .visionInput), .unknown)
    XCTAssertFalse(openAICompatibleConfig.supportsImageInput)

    // A legacy selection resolves to the vision-capable replacement only on
    // the official endpoint. A gateway with the same model name needs a probe.
    openAICompatibleConfig.model = "gpt-4.1-mini"
    XCTAssertEqual(openAICompatibleConfig.normalizedModel, "gpt-6-luna")
    XCTAssertEqual(openAICompatibleConfig.capabilitySupport(for: .visionInput), .supported)
    XCTAssertTrue(openAICompatibleConfig.supportsImageInput)
    openAICompatibleConfig.baseURL = "https://gateway.example/v1"
    XCTAssertEqual(openAICompatibleConfig.normalizedModel, "gpt-4.1-mini")
    XCTAssertEqual(openAICompatibleConfig.capabilitySupport(for: .visionInput), .unknown)
    XCTAssertFalse(openAICompatibleConfig.supportsImageInput)

    let localConfig = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "llava",
      requiresAPIKey: false
    )
    XCTAssertEqual(localConfig.capabilitySupport(for: .visionInput), .unknown)
    XCTAssertFalse(localConfig.supportsImageInput)

    let deepSeekConfig = AIProviderConfig(
      preset: .deepSeek,
      baseURL: AIProviderPreset.deepSeek.defaultBaseURL,
      model: AIProviderPreset.deepSeek.defaultModel,
      requiresAPIKey: true
    )
    XCTAssertEqual(deepSeekConfig.capabilitySupport(for: .visionInput), .unsupported)
    XCTAssertFalse(deepSeekConfig.supportsImageInput)

    var probedConfig = customConfig
    let now = Date()
    probedConfig.capabilityProbeEvidence = [
      .visionInput: AIProviderCapabilityProbeEvidence(
        key: AIProviderCapabilityCacheKey(config: probedConfig),
        capability: .visionInput,
        outcome: .supported,
        observedAt: now,
        expiresAt: now.addingTimeInterval(60)
      )
    ]
    XCTAssertEqual(probedConfig.capabilitySupport(for: .visionInput, at: now), .supported)
    XCTAssertTrue(probedConfig.supportsImageInput)
    XCTAssertEqual(
      AIProviderConfig(preset: .custom).normalizedDisplayName,
      AIProviderPreset.custom.displayName
    )
  }

  func testRemoteRepositoryPreviewBlocksReadOnlyAccessCheck() {
    let preview = RemoteRepositoryPublishPreview(
      provider: .github,
      repositoryName: "owner/site",
      mode: .directCommit,
      branchName: "main",
      targetBranch: "main",
      changedPaths: ["content/posts/read-only.md"],
      hasToken: true,
      accessCheck: RemoteRepositoryAccessCheck(
        provider: .github,
        repositoryName: "owner/site",
        apiBaseURL: RepositoryProvider.github.defaultBaseURL,
        defaultBranch: "main",
        canRead: true,
        canWrite: false,
        message: "GitHub Token 可读取仓库，但未确认写入权限。"
      ),
      blockingIssues: [],
      warningIssues: []
    )

    XCTAssertEqual(preview.accessSummary, CoreL10n.text("Token 可读但未确认写入"))
    XCTAssertEqual(preview.readiness, .blocked)
    XCTAssertFalse(preview.canPublish)
    XCTAssertTrue(preview.checklistMarkdown.contains("- 状态：\(CoreL10n.text("已阻塞"))"))
    XCTAssertTrue(preview.checklistMarkdown.contains("- 权限检查端点：https://api.github.com"))
    XCTAssertTrue(preview.checklistMarkdown.contains("- [ ] 已确认 Token 对 owner/site 具备内容写入权限"))
  }

  func testRemoteRepositoryPreviewDistinguishesTokenAccessFailureFromMissingToken() {
    let preview = RemoteRepositoryPublishPreview(
      provider: .github,
      repositoryName: "owner/site",
      mode: .directCommit,
      branchName: "main",
      targetBranch: "main",
      changedPaths: ["content/posts/keychain-failure.md"],
      hasToken: true,
      tokenAccessFailureMessage: "Keychain interaction is not allowed",
      blockingIssues: [],
      warningIssues: []
    )

    XCTAssertFalse(preview.hasToken)
    XCTAssertEqual(preview.readiness, .blocked)
    XCTAssertFalse(preview.canPublish)
    XCTAssertEqual(
      preview.accessSummary,
      CoreL10n.format(
        "仓库 Token 状态读取失败：%@",
        "Keychain interaction is not allowed"
      )
    )
    XCTAssertFalse(preview.accessSummary.contains(CoreL10n.text("未保存 Token")))
    XCTAssertTrue(preview.checklistMarkdown.contains("- Token：\(CoreL10n.text("读取失败"))"))
    XCTAssertTrue(
      preview.checklistMarkdown.contains(
        "- [ ] GitHub Token 状态读取失败：Keychain interaction is not allowed"
      )
    )
  }

  func testRemoteRepositoryPreviewDecodesLegacyPayloadAsUnknownRemoteRisk() throws {
    let preview = RemoteRepositoryPublishPreview(
      provider: .github,
      repositoryName: "owner/site",
      mode: .directCommit,
      branchName: "main",
      targetBranch: "main",
      changedPaths: ["content/posts/legacy.md"],
      remoteRiskState: .clean,
      hasToken: true,
      blockingIssues: [],
      warningIssues: []
    )
    let encoded = try JSONEncoder().encode(preview)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "remoteRiskState")
    let legacyData = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder().decode(RemoteRepositoryPublishPreview.self, from: legacyData)

    XCTAssertEqual(decoded.remoteRiskState, .unknown)
  }

  func testInspectorPresentationTemporarilyHidesWhenLayoutCannotFitInspector() {
    XCTAssertFalse(
      WorkspaceInspectorPresentation.isPresented(
        requested: true,
        supportsInspector: true,
        isFocusMode: false,
        allowsInspector: false
      )
    )
    XCTAssertTrue(
      WorkspaceInspectorPresentation.isPresented(
        requested: true,
        supportsInspector: true,
        isFocusMode: false,
        allowsInspector: true
      )
    )
  }
}
