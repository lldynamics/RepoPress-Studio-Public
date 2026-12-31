import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore

public enum PrivateRemoteAIError: LocalizedError, Equatable, Sendable {
  case privateDraftRequiresLocalModel
  case localHistoryRequiresLocalModel

  public var errorDescription: String? {
    switch self {
    case .localHistoryRequiresLocalModel:
      return CoreL10n.text("此对话含私密文章或已失效的引用，请使用本机模型，或新建对话后使用远端服务。")
    case .privateDraftRequiresLocalModel:
      return CoreL10n.text("私密文章默认禁止发送到远端 AI 服务；请改用本机模型，或先调整文章可见性。")
    }
  }
}

extension WorkbenchAIStore {
  @discardableResult
  public func applyAIMetadataSuggestion(
    field: AIPublishingMetadataField,
    value: String,
    draft: ArticleDraft
  ) -> ArticleDraft? {
    let suggestion: AIPublishingMetadataSuggestion
    switch field {
    case .title:
      suggestion = AIPublishingMetadataSuggestion(titles: [value])
    case .slug:
      suggestion = AIPublishingMetadataSuggestion(slugs: [value])
    case .summary:
      suggestion = AIPublishingMetadataSuggestion(summary: value)
    case .tags:
      suggestion = AIPublishingMetadataSuggestion(
        tags: AIPublishingMetadataSuggestionParser.parseTagCandidates(value))
    }
    guard let updated = applyAIMetadataSuggestion(suggestion, draft: draft) else {
      if value.trimmedForPublishing.isEmpty {
        aiActionMessage = "AI \(field.displayName)建议为空，未应用。"
      }
      return nil
    }
    aiActionMessage = "已应用 AI \(field.displayName)建议。"
    return updated
  }

  @discardableResult
  public func applyAIMetadataSuggestion(
    _ suggestion: AIPublishingMetadataSuggestion,
    draft: ArticleDraft
  ) -> ArticleDraft? {
    guard
      let currentDraft = currentDraftForAIMetadataApplication(
        suggestion,
        requestedDraft: draft
      )
    else {
      return nil
    }
    guard
      let application = AIPublishingMetadataApplicationRecord.applying(
        suggestion, to: currentDraft
      )
    else {
      if suggestion.summary?.trimmedForPublishing.isEmpty == true,
        suggestion.titles.isEmpty,
        suggestion.slugs.isEmpty,
        suggestion.tags.isEmpty
      {
        aiActionMessage = "AI 摘要建议为空，未应用。"
      } else {
        aiActionMessage = "AI 元数据建议没有可应用的新内容。"
      }
      return nil
    }

    var updated = application.draft
    updated.updatedAt = Date()
    store.updateDraft(updated)
    consumeAIMetadataSuggestion(suggestion, for: updated)
    aiMetadataApplicationRecords.insert(application.record, at: 0)
    aiActionMessage =
      "已应用 AI 元数据建议：\(application.record.fields.map(\.displayName).joined(separator: "、"))。"
    refreshSEOSocialPreview(
      for: updated,
      message: "AI 元数据变更后，SEO 社交预览已同步刷新。"
    )
    store.save()
    return updated
  }

  @discardableResult
  public func performAIAction(
    _ kind: AIPublishingActionKind,
    draft: ArticleDraft,
    selectedText: String? = nil,
    convergence: AIPublishingActionConvergence? = nil
  ) async -> AIPublishingActionResult? {
    guard !Task.isCancelled else { return nil }
    let effectiveKind = convergence?.canonicalActionKind ?? kind
    let actionName = convergence?.displayName ?? effectiveKind.displayName
    let lane: AIGenerationLane =
      effectiveKind.producesMetadataSuggestion
      ? .metadata(draft.id) : .action
    let generation = beginPublishingAIRequest(lane)
    let authorization = bindNonStreamingAuthorization(
      lane, profile: store.profile(for: store.draft(for: draft.id) ?? draft)
    )
    let knowledgePolicy = aiChatKnowledgePolicy
    defer { finishAIRequest(lane, generation: generation) }
    do {
      let result = try await awaitAIRequest(lane, generation: generation) {
        [self]
        () async throws -> AIPublishingActionResult? in
        guard let baseline = await prepareDraftOperationBaseline(for: draft.id) else {
          if canPresentAIRequest(lane, generation: generation) {
            aiActionMessage = "找不到要执行 AI 操作的文章。"
          }
          return nil
        }
        try checkAIRequest(lane, generation: generation)
        guard !baseline.draft.isPrivate || authorization.config.isLocalEndpoint else {
          throw PrivateRemoteAIError.privateDraftRequiresLocalModel
        }
        let profile = store.profile(for: baseline.draft)
        bindAIRequest(lane, baseline: baseline, profile: profile)
        let token = try aiChatAvailableAPIKey(for: profile)
        try checkNonStreamingAuthorization(
          authorization, apiKey: token, lane: lane, generation: generation
        )
        var request = AIPublishingActionRequest(
          kind: effectiveKind,
          draft: baseline.draft,
          profile: profile,
          convergence: convergence,
          selectedText: selectedText
        )
        let recipe = request.contextRecipe
        if recipe.requiresPublishingArtifacts {
          let artifacts = await store.aiPublishingRequestArtifacts(for: baseline.draft)
          try checkAIRequest(lane, generation: generation)
          request.draft = artifacts.draft
          request.profile = artifacts.profile
          request.preflightIssues = artifacts.preflightIssues
          request.publishPackage = artifacts.publishPackage
          request.remoteReviewDraft = artifacts.remoteReviewDraft
          request.workflowContext = artifacts.workflowContext
        }
        let knowledgeContext =
          request.sendsKnowledgeContext
          ? await store.knowledgeContext(
            query: knowledgeQuery(
              draft: request.draft,
              selectedText: selectedText,
              instruction: actionName
            ),
            policy: knowledgePolicy
          ) : nil
        try checkAIRequest(lane, generation: generation)
        try await checkPublishingKnowledgeAuthorization(
          knowledgeContext, policy: knowledgePolicy, lane: lane, generation: generation
        )
        request.knowledgeContext = knowledgeContext
        let assistant = aiPublishingAssistantService.authorizingNonStreamingRequests {
          @MainActor [weak self] in
          guard let self else { throw CancellationError() }
          try await self.checkPublishingKnowledgeAuthorization(
            knowledgeContext, policy: knowledgePolicy, lane: lane, generation: generation
          )
          try self.checkNonStreamingAuthorization(
            authorization, apiKey: token, lane: lane, generation: generation
          )
        }
        return try await assistant.perform(
          request,
          config: authorization.config,
          apiKey: token
        )
      }
      guard var result else { return nil }
      recordNonChatUsage(
        modelID: result.model.nilIfEmpty ?? authorization.config.normalizedModel,
        config: authorization.config,
        operationKind: effectiveKind.producesMetadataSuggestion ? .metadataSuggestion : .other,
        tokenUsage: result.tokenUsage,
        fallbackPromptText: draft.bodyMarkdown,
        fallbackCompletionText: result.content
      )
      if let parsed = AIPublishingMetadataActionSuggestionFactory.suggestion(from: result),
        effectiveKind.producesMetadataSuggestion
      {
        let suggestion = convergence?.filteringMetadataSuggestion(parsed) ?? parsed
        if suggestion.hasSuggestions {
          let reviewID = UUID()
          guard
            installAIMetadataSuggestion(
              suggestion, for: draft.id, generation: generation, reviewID: reviewID
            )
          else { return nil }
          result.metadataSuggestionReviewID = reviewID
        }
      }
      if canPresentAIRequest(lane, generation: generation) {
        aiActionResult = result
        aiActionMessage =
          result.isTruncated
          ? AIPublishingTruncationNotice.actionCompleted
          : CoreL10n.text("AI 操作已完成。")
      }
      return result
    } catch {
      if !(error is CancellationError), canPresentAIRequest(lane, generation: generation) {
        store.setAIActionFailureMessage(
          CoreL10n.format("AI 操作失败：%@", error.localizedDescription)
        )
      }
      return nil
    }
  }

  /// RSS reuses the editor assistant's client, model routing, consent, and
  /// credential path. It is a presentation-specific result, not a second AI
  /// completion service.
  public func translateRSSArticle(
    _ article: RSSArticle,
    target: RSSArticleTranslationTarget
  ) async throws -> RSSArticleTranslationResult {

    try Task.checkCancellation()
    let lane = AIGenerationLane.rssTranslation(UUID())
    let generation = beginAIRequest(lane, updatesPresentation: false)
    let profile = store.activeProfile
    let authorization = bindNonStreamingAuthorization(lane, profile: profile)
    defer { finishAIRequest(lane, generation: generation) }
    return try await awaitAIRequest(lane, generation: generation) { [self] in
      let apiKey = try aiChatAvailableAPIKey(for: profile)
      let assistant = aiPublishingAssistantService.authorizingNonStreamingRequests {
        @MainActor [weak self] in
        guard let self else { throw CancellationError() }
        try self.checkNonStreamingAuthorization(
          authorization, apiKey: apiKey, lane: lane, generation: generation
        )
      }
      let translated = try await assistant.translateRSSArticle(
        article: article,
        target: target,
        config: authorization.config,
        apiKey: apiKey
      )
      recordNonChatUsage(
        modelID: translated.model.nilIfEmpty ?? authorization.config.normalizedModel,
        config: authorization.config,
        operationKind: .translation,
        tokenUsage: nil,
        fallbackPromptText: article.title + "\n" + article.readableSummary,
        fallbackCompletionText: translated.translatedTitle + "\n" + translated.translatedContentHTML
      )
      return translated
    }
  }

  @discardableResult
  public func performAIAction(
    _ convergence: AIPublishingActionConvergence,
    draft: ArticleDraft,
    selectedText: String? = nil
  ) async -> AIPublishingActionResult? {
    await performAIAction(
      convergence.canonicalActionKind,
      draft: draft,
      selectedText: selectedText,
      convergence: convergence
    )
  }

  @discardableResult
  public func sendMaintenanceActionToAI(_ item: MaintenanceActionItem) async
    -> AIPublishingChatMessage?
  {
    guard
      let draft = item.draftID.flatMap({ id in store.draft(for: id) })
        ?? store.selectedDraft
    else {
      aiChatMessage = "找不到维护行动对应的文章。"
      return nil
    }
    guard openAIChatWorkspace(for: draft.id) else { return nil }
    let prompt = AIPublishingChatPromptTemplateService.maintenanceActionPrompt(
      for: item,
      draft: draft,
      profile: store.profile(for: draft)
    )
    return await sendAIChatMessage(prompt, draft: draft)
  }

  @discardableResult
  public func sendReleaseRecoveryPackageToAI(for entry: ReleaseLedgerEntry) async
    -> AIPublishingChatMessage?
  {
    guard
      let draft = entry.record.draftID.flatMap({ id in store.draft(for: id) })
        ?? store.selectedDraft
    else {
      aiChatMessage = "找不到发布恢复记录对应的文章。"
      return nil
    }
    guard openAIChatWorkspace(for: draft.id) else { return nil }
    let prompt = AIPublishingChatPromptTemplateService.releaseRecoveryPrompt(
      for: entry,
      package: entry.recoveryPackage,
      draft: draft,
      profile: store.profile(for: draft)
    )
    return await sendAIChatMessage(prompt, draft: draft)
  }
}
