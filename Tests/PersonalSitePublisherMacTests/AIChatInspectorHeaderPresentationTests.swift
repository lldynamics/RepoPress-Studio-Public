import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class AIChatInspectorHeaderPresentationTests: XCTestCase {
  func testQuickSwitchCollapsesGradesThatResolveToTheSameModel() {
    let candidates = [
      AIChatInspectorModelGradeCandidate(grade: .fast, title: "Fast", model: "same-model"),
      AIChatInspectorModelGradeCandidate(grade: .standard, title: "Standard", model: "same-model"),
      AIChatInspectorModelGradeCandidate(
        grade: .highQuality, title: "Quality", model: "same-model"),
    ]
    let result = AIChatQuickSwitchPresentation.distinctCandidates(candidates)
    XCTAssertEqual(result.count, 1)
    XCTAssertEqual(result.first?.grade, .standard)
    XCTAssertEqual(result.first?.model, "same-model")
    XCTAssertEqual(
      AIChatQuickSwitchPresentation.distinctCandidates([
        .init(grade: .standard, title: "Standard", model: "")
      ]), [])
  }

  func testQuickSwitchKeepsDistinctModelsAndSearchesCustomEntry() {
    let candidates = [
      AIChatInspectorModelGradeCandidate(grade: .fast, title: "Fast", model: "chat-model"),
      AIChatInspectorModelGradeCandidate(grade: .standard, title: "Standard", model: "chat-model"),
      AIChatInspectorModelGradeCandidate(
        grade: .highQuality, title: "Quality", model: "reason-model"),
    ]
    XCTAssertEqual(
      AIChatQuickSwitchPresentation.distinctCandidates(candidates).map(\.model),
      ["chat-model", "reason-model"])
    XCTAssertTrue(AIChatQuickSwitchPresentation.matchesCustomModel("custom", selectedModel: ""))
    XCTAssertTrue(
      AIChatQuickSwitchPresentation.matchesCustomModel("SPECIAL", selectedModel: "special-model"))
    XCTAssertFalse(
      AIChatQuickSwitchPresentation.matchesCustomModel("not-found", selectedModel: "special-model"))
  }

  func testConversationTitleUsesTrimmedTitleOrNewConversationFallback() {
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.conversationTitle("  发布方案讨论  "),
      "发布方案讨论"
    )
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.conversationTitle(" \n "),
      "新对话"
    )
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.conversationTitle(nil),
      "新对话"
    )
  }

  func testSiteContextNamesWritingDraftInsteadOfTheVisibleWorkspaceArticle() {
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.contextTitle(for: .site),
      "写作草稿"
    )
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.contextTitle(for: .general),
      "通用聊天"
    )
  }

  func testSiteContextSummaryNamesTheCurrentArticleAndDefaultWorkbenchContext() {
    let summary = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .site,
      draftTitle: "  发布方案  ",
      selectedReferences: []
    )

    XCTAssertEqual(summary.title, "写作草稿：发布方案")
    XCTAssertEqual(summary.detail, "正在使用：发布方案；默认包含站点和发布工作台上下文。")
  }

  func testContextSummaryShowsExplicitReferencesWhenSelected() {
    let reference = AIContextReference.currentSelection(
      draftID: UUID(),
      range: NSRange(location: 0, length: 12),
      characterCount: 12
    )

    let summary = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .site,
      draftTitle: "发布方案",
      selectedReferences: [reference]
    )

    XCTAssertEqual(summary.title, "写作草稿：发布方案")
    XCTAssertTrue(summary.detail.contains("当前选区"))
    XCTAssertTrue(summary.detail.contains("12"))
  }

  func testSiteContextKeepsCompleteDraftNameAndHandlesMissingAndUntitledDrafts() {
    let title = String(repeating: "长标题需要完整说明真实写作上下文", count: 20)
    let summary = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .site, draftTitle: title, selectedReferences: []
    )
    XCTAssertEqual(summary.title, "写作草稿：" + title)
    XCTAssertTrue(summary.detail.contains(title))

    let missing = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .site, draftTitle: nil, selectedReferences: []
    )
    XCTAssertEqual(missing.title, "未选择写作草稿")
    XCTAssertFalse(missing.detail.contains("正在使用"))

    let untitled = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .site, draftTitle: "  \n ", selectedReferences: []
    )
    XCTAssertEqual(untitled.title, "写作草稿：未命名草稿")
  }

  func testGeneralContextSummaryMakesArticleBoundaryExplicit() {
    let summary = AIChatInspectorHeaderPresentation.contextSummary(
      mode: .general,
      draftTitle: "发布方案",
      selectedReferences: []
    )

    XCTAssertEqual(summary.title, "通用聊天")
    XCTAssertEqual(summary.detail, "不读取当前文章正文、仓库状态或发布检查。")
  }

  func testCustomProviderUsesFriendlyCustomAPITitle() {
    let custom = AIProviderConfig(preset: .custom)

    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.providerTitle(for: custom),
      "自定义 API"
    )
  }

  func testModelSummaryKeepsFullModelOutsideCompactHeader() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.com/v1",
      model: "custom-review-model"
    )

    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.modelSummary(
        for: config,
        activeModel: "custom-review-model"
      ),
      "自定义 API · custom-review-model"
    )
  }

  func testCompactModelTitleKeepsModelIdentityWithoutRepeatingProvider() {
    let config = AIProviderConfig(preset: .custom)

    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.compactModelTitle(
        for: config,
        activeModel: "  custom-review-model  "
      ),
      "custom-review-model"
    )
    XCTAssertEqual(
      AIChatInspectorHeaderPresentation.compactModelTitle(for: config, activeModel: " \n "),
      "选择模型"
    )
  }

  func testRetiredAccountAlwaysShowsDisabledStateWithoutOfferingRuntimeReadiness() {
    for config in [
      AIProviderConfig(
        preset: .codexAppServer, baseURL: "https://api.example.invalid/v1", model: "old-model"),
      AIProviderConfig(
        preset: .custom, baseURL: "http://127.0.0.1/__repopress_codex_app_server__",
        model: "old-model", requiresAPIKey: false),
    ] {
      XCTAssertEqual(
        AIChatConnectionStatusPresentation.readiness(
          for: config, hasToken: true, hasDraft: true),
        .retiredAccount)
      XCTAssertEqual(
        AIChatInspectorHeaderPresentation.modelSummary(for: config, activeModel: "old-model"),
        AIConnectionEntryPresentation.legacyTitle)
      XCTAssertFalse(AIChatConnectionReadiness.retiredAccount.isReady)
      XCTAssertEqual(
        AIChatConnectionReadiness.retiredAccount.detail, AIConnectionEntryPresentation.legacyMessage
      )
    }
  }

  func testAPIConnectionReadinessRemainsIndependentOfRetiredAccounts() {
    let apiConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.example.com/v1",
      model: "review-model",
      requiresAPIKey: false
    )
    XCTAssertTrue(
      AIChatConnectionStatusPresentation.readiness(
        for: apiConfig,
        hasToken: false,
        hasDraft: true
      ).isReady
    )
  }

  func testQuickSwitchSheetBuildsFastStandardAndHighQualityCandidates() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.example.com/v1",
      model: "custom-model"
    )

    let candidates = AIChatInspectorHeaderPresentation.modelGradeCandidates(
      for: config,
      currentModel: "custom-review-model"
    )

    XCTAssertEqual(candidates.map(\.grade), [.fast, .standard, .highQuality])
    XCTAssertEqual(candidates.map(\.title), ["快速", "标准", "高质量"])
  }

  func testQuickSwitchSheetShowsCustomModelInputOnlyForEditableSelection() {
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.com/v1",
      model: "site-default"
    )
    let standard = AIChatModelSelectionPresentationService.presentation(
      grade: .standard,
      selectedModel: "custom-review-model",
      config: config
    )
    let custom = AIChatModelSelectionPresentationService.presentation(
      grade: .custom,
      selectedModel: "custom-review-model",
      config: config
    )

    XCTAssertFalse(
      AIChatInspectorHeaderPresentation.showsCustomModelInput(selection: standard)
    )
    XCTAssertTrue(
      AIChatInspectorHeaderPresentation.showsCustomModelInput(selection: custom)
    )
    XCTAssertFalse(
      AIChatInspectorHeaderPresentation.showsCustomModelInput(selection: nil)
    )
  }

  func testReasoningControlOnlyAppearsForSupportedProviderAndDraft() {
    for preference in AIProviderReasoningPreference.allCases {
      for hasDraft in [false, true] {
        let deepSeek = AIProviderConfig(
          preset: .deepSeek,
          advancedSettings: AIProviderAdvancedSettings(reasoningPreference: preference)
        )
        XCTAssertEqual(
          AIChatInspectorHeaderPresentation.supportsSelectableReasoningLevel(
            config: deepSeek,
            hasDraft: hasDraft
          ),
          hasDraft && preference == .automatic,
          "DeepSeek preference \(preference.rawValue), hasDraft=\(hasDraft)"
        )

        let custom = AIProviderConfig(
          preset: .custom,
          baseURL: "https://example.com/v1",
          model: "custom-model",
          advancedSettings: AIProviderAdvancedSettings(reasoningPreference: preference)
        )
        XCTAssertFalse(
          AIChatInspectorHeaderPresentation.supportsSelectableReasoningLevel(
            config: custom,
            hasDraft: hasDraft
          ),
          "Custom preference \(preference.rawValue), hasDraft=\(hasDraft)"
        )
      }
    }
  }

  func testConnectionStatusTurnsYellowWhenEndpointIsMissing() {
    let missingEndpoint = AIProviderConfig(
      preset: .custom,
      baseURL: "",
      model: "custom-model"
    )
    let configuredLocal = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "qwen2.5",
      requiresAPIKey: false
    )
    let customEndpointWithSelectedModel = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.com/v1",
      model: ""
    )

    XCTAssertEqual(
      AIChatConnectionStatusPresentation.readiness(
        for: missingEndpoint,
        hasToken: false,
        hasDraft: true
      ),
      .missingEndpoint
    )
    XCTAssertEqual(
      AIChatConnectionStatusPresentation.summary(
        for: configuredLocal,
        activeModel: "qwen2.5",
        hasDraft: true
      ),
      "Local: qwen2.5"
    )
    XCTAssertTrue(
      AIChatConnectionStatusPresentation.readiness(
        for: configuredLocal,
        hasToken: false,
        hasDraft: true
      ).isReady
    )
    XCTAssertTrue(
      AIChatConnectionStatusPresentation.readiness(
        for: customEndpointWithSelectedModel,
        activeModel: "custom-review-model",
        hasToken: true,
        hasDraft: true
      ).isReady
    )
  }

  func testConnectionBlockerDoesNotRepeatIdenticalTitleAndDetail() {
    XCTAssertFalse(
      AIChatConnectionBlockerPresentation.shouldShowDetail(
        title: "未配置 API Key",
        detail: "未配置 API Key"
      )
    )
    XCTAssertTrue(
      AIChatConnectionBlockerPresentation.shouldShowDetail(
        title: "未配置 Endpoint",
        detail: "未配置 Endpoint / Base URL"
      )
    )
  }
}
